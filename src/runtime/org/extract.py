"""What a file is, and the text that can be read out of it.

Used where bytes enter a team drive — a person's attachment, a file a bot saved from the
web — so the drive stores, beside an image's or a PDF's bytes, everything a bot can
read without a vision model: a PDF's text page by page, a Word document's paragraphs, a
presentation's slide text. Extracted once, when the file is stored, and never again:
reading a file is then the same cheap `read_file` it is for a note.

**The bytes are untrusted, and so is this code's input.** Every format here is a
container a hostile sender controls, so each reader is bounded — pages, archive members,
decompressed size — and a file that cannot be read is stored with no text rather than
failing the upload. The type is decided by the bytes' own signature before the name or
the declared type, because both of those are whatever the sender typed.
"""

from __future__ import annotations

import asyncio
import io
import mimetypes
import re
import zipfile
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor

from runtime.domain.files import MAX_FILE_CHARS, MAX_NAME_CHARS, TEXT_TYPES

PDF_PAGES = 200
ZIP_MEMBER_BYTES = 20 * 1024 * 1024
"""The most an Office document's XML may decompress to before reading stops — a
zip bomb is a few kilobytes that inflate to gigabytes."""

READ_SECONDS = 30.0
"""How long reading the text out of one untrusted file may take before it is given up."""

_READERS = ThreadPoolExecutor(max_workers=2, thread_name_prefix="file-text")
"""Threads of their own for reading untrusted files. The event loop's default pool also
looks up host names (`getaddrinfo`), so a few crafted PDFs read there would stall every
connection the process makes; here they can only hold up each other."""


async def read_bounded[T](fn: Callable[..., T], *args: object, seconds: float | None = None) -> T:
    """`fn(*args)` on the file readers' own threads, off the event loop, and given up
    after `seconds` (`READ_SECONDS` unless given) with a `TimeoutError` — counting any
    wait for a free thread. A thread cannot be stopped, so one past its time finishes in
    the background and its answer is dropped; there are only two, so a pile of hostile
    files waits its turn rather than taking more of the process."""
    loop = asyncio.get_running_loop()
    limit = READ_SECONDS if seconds is None else seconds
    return await asyncio.wait_for(loop.run_in_executor(_READERS, fn, *args), limit)


_OFFICE = {
    ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    ".pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
}
_TEXT_SUFFIX = {
    ".md": "text/markdown",
    ".markdown": "text/markdown",
    ".csv": "text/csv",
    ".json": "application/json",
    ".yaml": "application/x-yaml",
    ".yml": "application/x-yaml",
    ".txt": "text/plain",
    ".log": "text/plain",
    ".xml": "application/xml",
    ".html": "text/html",
    ".htm": "text/html",
}
_UNSAFE_NAME = re.compile(r'[\x00-\x1f\x7f:*?"<>|/\\]+')


def safe_name(name: str, fallback: str = "file") -> str:
    """A file name a drive path accepts: no folders, no characters paths refuse, at most
    `MAX_NAME_CHARS`, keeping the extension when it has to be shortened."""
    base = (name or "").replace("\\", "/").rsplit("/", 1)[-1].strip()
    base = _UNSAFE_NAME.sub("-", base).strip(" .-") or fallback
    if len(base) <= MAX_NAME_CHARS:
        return base
    stem, dot, ext = base.rpartition(".")
    if dot and 0 < len(ext) <= 8:
        return stem[: MAX_NAME_CHARS - len(ext) - 1].rstrip(" .-") + "." + ext
    return base[:MAX_NAME_CHARS].rstrip(" .-")


def sniff(name: str, declared: str, data: bytes) -> str:
    """The media type, from the bytes first."""
    head = data[:16]
    if head.startswith(b"%PDF"):
        return "application/pdf"
    if head.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if head.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if head.startswith((b"GIF87a", b"GIF89a")):
        return "image/gif"
    if head.startswith(b"RIFF") and data[8:12] == b"WEBP":
        return "image/webp"
    suffix = "." + name.rsplit(".", 1)[-1].lower() if "." in name else ""
    media = _media(head, suffix)
    if media:
        return media
    if head.startswith(b"PK\x03\x04"):
        return _OFFICE.get(suffix, "application/zip")
    if suffix in _TEXT_SUFFIX:
        return _TEXT_SUFFIX[suffix]
    if declared.startswith("text/") or declared in TEXT_TYPES:
        return declared
    guessed, _ = mimetypes.guess_type(name)
    if guessed and not guessed.startswith(("image/", "application/pdf")):
        return guessed
    return _looks_like_text(data) or "application/octet-stream"


def _media(head: bytes, suffix: str) -> str | None:
    """Video and audio, from their signatures — a download often has no extension, and
    the chat plays a file only when it knows what it is."""
    if head[4:8] == b"ftyp":
        brand = head[8:12]
        if brand.startswith(b"qt"):
            return "video/quicktime"
        if brand in (b"M4A ", b"M4B ", b"M4P ") or suffix in (".m4a", ".m4b"):
            return "audio/mp4"
        return "video/mp4"
    if head.startswith(b"\x1a\x45\xdf\xa3"):
        return {".mkv": "video/x-matroska", ".weba": "audio/webm"}.get(suffix, "video/webm")
    if head.startswith(b"OggS"):
        return "video/ogg" if suffix == ".ogv" else "audio/ogg"
    if head.startswith(b"RIFF") and head[8:12] == b"WAVE":
        return "audio/wav"
    if head.startswith(b"RIFF") and head[8:12] == b"AVI ":
        return "video/x-msvideo"
    if head.startswith(b"fLaC"):
        return "audio/flac"
    if head.startswith(b"ID3"):
        return "audio/mpeg"
    if len(head) > 1 and head[0] == 0xFF and head[1] & 0xF6 == 0xF0:
        return "audio/aac"
    if len(head) > 1 and head[0] == 0xFF and head[1] & 0xE0 == 0xE0:
        return "audio/mpeg"
    return None


def _looks_like_text(data: bytes) -> str | None:
    sample = data[:4096]
    if b"\x00" in sample:
        return None
    try:
        sample.decode("utf-8")
    except UnicodeDecodeError:
        return None
    return "text/plain"


def is_text(media_type: str) -> bool:
    return media_type in TEXT_TYPES or media_type.startswith("text/")


def extract_text(media_type: str, data: bytes) -> str:
    """The text in a binary file, or "" when there is none to read."""
    try:
        if media_type.startswith(("video/", "audio/")):
            return media_facts(data)
        if media_type == "application/pdf":
            text = _pdf(data)
        elif "wordprocessingml" in media_type:
            text = _office(data, r"word/document\.xml", "w:p", "w:t")
        elif "presentationml" in media_type:
            text = _office(data, r"ppt/slides/slide\d+\.xml", "a:p", "a:t")
        elif "spreadsheetml" in media_type:
            text = _office(data, r"xl/sharedStrings\.xml", "si", "t")
        else:
            return ""
    except Exception:
        # A malformed or hostile file stores with no text; it is still the person's file.
        return ""
    text = text.replace("\x00", "").strip()
    return text[:MAX_FILE_CHARS]


# --- how long a video or a recording is ----------------------------------------------------
#
# A bot asked to change the caption of "the showreel" found three posts, none with a file
# name on it, and could not tell which was which: nothing it could read said how long
# each of its files ran, so it guessed. A length is what a person matches a video by.
# It is read here from the container's own header — no decoder, no subprocess — when the
# file is stored, and kept as the file's text, where a listing and `read_file` show it.

MEDIA_BOXES = 4_000
"""Boxes or elements one file's header is searched through before giving up."""


def clock_length(seconds: float) -> str:
    """`6.2` → `0:06`, `3725` → `1:02:05`."""
    whole = round(seconds)
    hours, rest = divmod(whole, 3_600)
    minutes, secs = divmod(rest, 60)
    return f"{hours}:{minutes:02d}:{secs:02d}" if hours else f"{minutes}:{secs:02d}"


def media_facts(data: bytes) -> str:
    """What can be said of a video or audio file without playing it — `0:06 long (6.2
    seconds), 1920x1080` — or "" when its header does not say. Never raises: the bytes
    are whatever a sender made them."""
    try:
        if data[4:8] == b"ftyp":
            length, size = _mp4(data)
        elif data.startswith(b"\x1a\x45\xdf\xa3"):
            length, size = _webm(data), None
        elif data.startswith(b"RIFF") and data[8:12] == b"WAVE":
            length, size = _wav(data), None
        else:
            return ""
    except Exception:
        return ""
    if not length or length <= 0 or length > 400 * 3_600:
        return ""
    said = f"{clock_length(length)} long ({length:.1f} seconds)"
    if size and 0 < size[0] < 100_000 and 0 < size[1] < 100_000:
        said += f", {size[0]}x{size[1]}"
    return said


def _boxes(data: bytes, start: int, end: int) -> list[tuple[bytes, int, int]]:
    """An ISO media file's boxes between two offsets: `(type, body start, body end)`."""
    out: list[tuple[bytes, int, int]] = []
    at = start
    while at + 8 <= end and len(out) < MEDIA_BOXES:
        size = int.from_bytes(data[at : at + 4], "big")
        kind = data[at + 4 : at + 8]
        body = at + 8
        if size == 1:
            size = int.from_bytes(data[at + 8 : at + 16], "big")
            body = at + 16
        elif size == 0:
            size = end - at
        if size < body - at or at + size > end:
            break
        out.append((kind, body, at + size))
        at += size
    return out


def _mp4(data: bytes) -> tuple[float, tuple[int, int] | None]:
    """An MP4 or QuickTime file's length (the movie header) and its picture's size (the
    first track that has one)."""
    moov = next((b for b in _boxes(data, 0, len(data)) if b[0] == b"moov"), None)
    if moov is None:
        return 0.0, None
    length, size = 0.0, None
    for kind, a, b in _boxes(data, moov[1], moov[2]):
        if kind == b"mvhd":
            if data[a] == 1:
                scale = int.from_bytes(data[a + 20 : a + 24], "big")
                ticks = int.from_bytes(data[a + 24 : a + 32], "big")
            else:
                scale = int.from_bytes(data[a + 12 : a + 16], "big")
                ticks = int.from_bytes(data[a + 16 : a + 20], "big")
            length = ticks / scale if scale else 0.0
        elif kind == b"trak" and size is None:
            head = next((x for x in _boxes(data, a, b) if x[0] == b"tkhd"), None)
            if head is not None:
                # Width and height close the track header, as 16.16 fixed-point.
                width = int.from_bytes(data[head[2] - 8 : head[2] - 4], "big") >> 16
                height = int.from_bytes(data[head[2] - 4 : head[2]], "big") >> 16
                if width and height:
                    size = (width, height)
    return length, size


def _wav(data: bytes) -> float:
    rate = 0
    at = 12
    for _ in range(MEDIA_BOXES):
        if at + 8 > len(data):
            break
        kind, size = data[at : at + 4], int.from_bytes(data[at + 4 : at + 8], "little")
        if kind == b"fmt ":
            rate = int.from_bytes(data[at + 16 : at + 20], "little")
        elif kind == b"data":
            return size / rate if rate else 0.0
        at += 8 + size + (size & 1)
    return 0.0


def _vint(data: bytes, at: int, *, keep_marker: bool) -> tuple[int, int]:
    """An EBML variable-length integer at `at`: `(value, bytes it took)`."""
    first = data[at]
    length = 9 - first.bit_length()
    if not 1 <= length <= 8:
        raise ValueError("not an EBML integer")
    value = int.from_bytes(data[at : at + length], "big")
    if not keep_marker:
        value &= (1 << (7 * length)) - 1
    return value, length


def _webm(data: bytes) -> float:
    """A WebM or Matroska file's length: Segment → Info → Duration times TimestampScale.
    A recording made by a browser often leaves the duration out; then there is none."""
    import struct

    segment, info, scale_id, duration_id = 0x18538067, 0x1549A966, 0x2AD7B1, 0x4489
    scale, ticks = 1_000_000, 0.0
    at, end, seen = 0, len(data), 0
    while at < end - 2 and seen < MEDIA_BOXES:
        seen += 1
        ident, n = _vint(data, at, keep_marker=True)
        size, m = _vint(data, at + n, keep_marker=False)
        body = at + n + m
        if ident in (segment, info):
            at = body  # read what is inside it
            continue
        if ident == scale_id:
            scale = int.from_bytes(data[body : body + size], "big")
        elif ident == duration_id:
            raw = data[body : body + size]
            ticks = struct.unpack(">f" if size == 4 else ">d", raw)[0]
            break
        elif ident == 0x1F43B675:  # the first cluster: the header is behind us
            break
        at = body + size
    return ticks * scale / 1_000_000_000


def _pdf(data: bytes) -> str:
    from pypdf import PdfReader

    reader = PdfReader(io.BytesIO(data))
    pages: list[str] = []
    total = 0
    for number, page in enumerate(reader.pages[:PDF_PAGES], 1):
        text = (page.extract_text() or "").strip()
        if text:
            pages.append(f"[page {number}]\n{text}")
            total += len(text)
        if total > MAX_FILE_CHARS:
            break
    return "\n\n".join(pages)


def _office(data: bytes, member: str, block: str, run: str) -> str:
    """Paragraph text out of Office Open XML: `run` elements' text, one line per `block`."""
    wanted = re.compile(member)
    paragraph = re.compile(rf"<{block}[ >].*?</{block}>|<{block}/>", re.S)
    piece = re.compile(rf"<{run}(?: [^>]*)?>([^<]*)</{run}>")
    out: list[str] = []
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        names = sorted((n for n in archive.namelist() if wanted.fullmatch(n)), key=_natural)
        budget = ZIP_MEMBER_BYTES
        for name in names:
            info = archive.getinfo(name)
            if info.file_size > budget:
                break
            budget -= info.file_size
            xml = archive.read(name).decode("utf-8", errors="replace")
            for para in paragraph.findall(xml):
                line = "".join(piece.findall(para))
                if line.strip():
                    out.append(_unescape(line))
    return "\n".join(out)


def _natural(name: str) -> list[object]:
    return [int(p) if p.isdigit() else p for p in re.split(r"(\d+)", name)]


def _unescape(text: str) -> str:
    return (
        text.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", '"')
        .replace("&apos;", "'")
        .replace("&amp;", "&")
    )
