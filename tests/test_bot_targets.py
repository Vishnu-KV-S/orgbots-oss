"""Knowing the target before changing it.

A bot asked to change the caption of "the showreel" found three posts on a Page, none
with a file name on it. Nothing it could read said how long its own files ran, its
command to measure them looked for a drive file in the sandbox and then in two folders it
made up, and the record of what it had posted went back twenty hours. So it guessed —
and opened a post whose caption somebody else had written, to type over it.

Four things, each tested here: a video's length is read when it is stored and shown where
files and pages are listed; a command that misses a drive file is told where the file is;
the bot's own posts stay in view for a month; and typing over writing that is not its own
is held back once, then its person's to decide — shown both texts.
"""

from __future__ import annotations

import datetime as dt
import http.server
import io
import os
import struct
import threading
import uuid
import wave
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import httpx
import pytest
import pytest_asyncio

from runtime.computer.snapshot import render
from runtime.domain import ledger
from runtime.domain.files import PERSON, describe, render_listing, team_of
from runtime.org.extract import clock_length, extract_text, media_facts
from runtime.org.files import TeamDrive
from runtime.runtime.bootstrap import Registrar
from tests.test_bots import FakeBots, ScriptedModel, _Bot, _Ctx, _Node, _Org, _Result, _turn

# --- how long a video is -------------------------------------------------------------------


def _box(kind: bytes, body: bytes) -> bytes:
    return struct.pack(">I", 8 + len(body)) + kind + body


def mp4(seconds: float, width: int = 1920, height: int = 1080) -> bytes:
    """The smallest file that says how long it is: a movie header and one track's."""
    scale = 1_000
    mvhd = struct.pack(">IIIII", 0, 0, 0, scale, round(seconds * scale)) + bytes(80)
    tkhd = bytes(76) + struct.pack(">II", width << 16, height << 16)
    moov = _box(b"moov", _box(b"mvhd", mvhd) + _box(b"trak", _box(b"tkhd", tkhd)))
    return _box(b"ftyp", b"isom\x00\x00\x02\x00isomiso2") + _box(b"mdat", bytes(64)) + moov


def wav(seconds: float) -> bytes:
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(8_000)
        w.writeframes(bytes(2 * round(8_000 * seconds)))
    return out.getvalue()


def webm(seconds: float) -> bytes:
    def el(ident: bytes, body: bytes) -> bytes:
        return ident + bytes([0x80 | len(body)]) + body

    info = el(b"\x2a\xd7\xb1", (1_000_000).to_bytes(3, "big")) + el(
        b"\x44\x89", struct.pack(">f", seconds * 1_000)
    )
    segment = b"\x18\x53\x80\x67" + b"\x01\xff\xff\xff\xff\xff\xff\xff"
    return el(b"\x1a\x45\xdf\xa3", b"\x42\x82\x84webm") + segment + el(b"\x15\x49\xa9\x66", info)


def test_a_videos_length_is_read_from_its_header() -> None:
    assert media_facts(mp4(6.2)) == "0:06 long (6.2 seconds), 1920x1080"
    assert media_facts(mp4(3725, 1080, 1920)) == "1:02:05 long (3725.0 seconds), 1080x1920"
    assert media_facts(wav(2.5)) == "0:02 long (2.5 seconds)"
    assert media_facts(webm(42.0)) == "0:42 long (42.0 seconds)"
    assert clock_length(59.6) == "1:00"
    assert extract_text("video/mp4", mp4(6.2)).startswith("0:06 long")


@pytest.mark.parametrize(
    "junk",
    [
        b"",
        b"\x00\x00\x00\x18ftypisom",
        b"\x00\x00\x00\x08ftyp" + b"\xff" * 64,
        b"\x1a\x45\xdf\xa3" + b"\xff" * 40,
        b"\x1a\x45\xdf\xa3\x00\x00\x00",
        b"RIFF\x00\x00\x00\x00WAVEdata\xff\xff\xff\xff",
        mp4(6.2)[:60],
        _box(b"ftyp", b"isom") + _box(b"moov", _box(b"mvhd", bytes(20))),
    ],
)
def test_a_file_that_does_not_say_or_lies_has_no_length_and_raises_nothing(junk: bytes) -> None:
    assert media_facts(junk) == ""


@dataclass
class _File:
    path: str
    media_type: str = "video/mp4"
    bytes: int = 12_600_000
    chars: int = 34
    version: int = 1
    locked: bool = False
    blob_sha: str | None = "sha"
    facts: str = ""
    content: str | None = None
    updated_by_kind: str = "person"
    updated_by_bot_id: uuid.UUID | None = None
    updated_by_name: str = "you"
    updated_at: dt.datetime = field(default_factory=lambda: dt.datetime.now(dt.UTC))


def test_a_listing_says_how_long_each_video_runs() -> None:
    now = dt.datetime.now(dt.UTC)
    known = _File("/content/showreel.mp4", facts="0:42 long (42.0 seconds), 1920x1080")
    assert "video, 12.0 MB, 0:42 long (42.0 seconds), 1920x1080, v1" in describe(known, None, now)
    older = _File("/content/old.mp4", chars=0)
    assert "length not known: read_file measures it" in describe(older, None, now)
    listing = render_listing([known, older], folder="/content", viewer=None, now=now)
    assert "chars of text" not in listing, "a length is not 'text read out of it'"


@pytest_asyncio.fixture
async def org(uow_factory: Any, organization_id: Any) -> Any:
    await Registrar(uow_factory).ensure_organization(organization_id, "targets")
    return organization_id


async def test_a_stored_video_carries_its_length_into_every_listing(
    uow_factory: Any, org: Any
) -> None:
    drive = TeamDrive(uow_factory)
    bot = _Bot(id=uuid.uuid4(), organization_id=org)
    team = team_of(bot)
    await drive.upload(team, "/content", "showreel.mp4", mp4(42.0), "video/mp4", editor=PERSON)
    await drive.upload(team, "/content", "teaser.mp4", mp4(6.2), "video/mp4", editor=PERSON)
    await drive.create(team, "/content/notes.md", "captions to write", editor=PERSON)
    rows = {f.path: f for f in await drive.listing(team, "/content")}
    assert rows["/content/showreel.mp4"].facts == "0:42 long (42.0 seconds), 1920x1080"
    assert rows["/content/teaser.mp4"].facts.startswith("0:06 long")
    assert rows["/content/notes.md"].facts == "", "a note's text is not its 'facts'"
    listing = render_listing(
        list(rows.values()), folder="/content", viewer=None, now=dt.datetime.now(dt.UTC)
    )
    assert "showreel.mp4 (video" in listing and "0:42 long" in listing and "0:06 long" in listing


# --- the page says what it holds -----------------------------------------------------------


def test_a_page_listing_shows_a_videos_length_and_an_editors_text() -> None:
    listing = render(
        {
            "url": "https://facebook.com/page",
            "elements": [
                {"id": 1, "tag": "video", "label": "", "near": "2 days ago", "duration": 6.2},
                {
                    "id": 2,
                    "tag": "div",
                    "role": "textbox",
                    "label": "Caption",
                    "value": "Real-time motion graphics",
                    "holds": 240,
                    "in_view": True,
                },
            ],
        }
    )
    assert "[1] video '' (beside '2 days ago') (0:06 long)" in listing
    assert "value='Real-time motion graphics'… (240 characters)" in listing


def _chrome() -> str | None:
    for path in (
        os.environ.get("COMPUTER_CHROMIUM_PATH", ""),
        "/usr/bin/google-chrome",
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    ):
        if path and os.path.exists(path):
            return path
    return None


CAPTION = "Real-time motion graphics for live shows, built for the stage and the stream"

POSTS = f"""<!doctype html><title>Posts</title>
<video src="/clip.wav" preload="auto" controls width=320 height=40></video>
<div contenteditable role=textbox aria-label="Caption">{CAPTION} — and a great deal more
 of it, so that it runs well past what a listing shows of a field.</div>
<textarea aria-label="Notes">short</textarea>
<input aria-label="Title" value="A one-line title that is fairly long, as titles go">"""


@pytest.mark.skipif(_chrome() is None, reason="no Chrome")
async def test_the_computer_lists_what_a_video_and_an_editor_hold(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import asyncio

    from runtime.computer.app import create_app

    monkeypatch.setenv("COMPUTER_CHROMIUM_PATH", str(_chrome()))

    class Site(http.server.BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            body, kind = POSTS.encode(), "text/html; charset=utf-8"
            if self.path == "/clip.wav":
                body, kind = wav(2.5), "audio/wav"
            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args: Any) -> None:
            return None

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    app = create_app(tmp_path / "profile", workspace=tmp_path / "ws")
    await app.state.computer.start()
    try:
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://computer"
        ) as http_:
            url = f"http://127.0.0.1:{server.server_address[1]}/"
            await http_.post("/screens/s/act", json={"action": {"type": "navigate", "url": url}})
            page: dict[str, Any] = {}
            for _ in range(20):
                page = (await http_.post("/screens/s/observe", json={})).json()
                if any(e.get("duration") for e in page["snapshot"]["elements"]):
                    break
                await asyncio.sleep(0.25)
    finally:
        await app.state.computer.stop()
        server.shutdown()

    by_label = {e.get("label", ""): e for e in page["snapshot"]["elements"]}
    video = next(e for e in page["snapshot"]["elements"] if e["tag"] == "video")
    assert video["duration"] == 2.5 and "(0:02 long)" in page["rendered"]
    caption = by_label["Caption"]
    assert caption["value"].startswith(CAPTION) and len(caption["value"]) == 80
    assert caption["holds"] > 100
    assert by_label["Notes"]["holds"] == 5
    assert "holds" not in by_label["Title"], "a one-line input is not somebody's writing"


# --- a command that looks for a drive file in the sandbox ----------------------------------


@dataclass
class Sandbox:
    """A sandbox that has nothing in it, and a page nobody is looking at."""

    calls: list[dict[str, Any]] = field(default_factory=list)

    async def execute(self, ctx: Any, call: Any) -> _Result:
        self.calls.append({"tool": call.tool, **call.args})
        if call.tool == "terminal.run@1":
            name = call.args["command"].split()[-1]
            return _Result(
                {
                    "ok": True,
                    "exit_code": 1,
                    "stdout": "",
                    "stderr": f"{name}: No such file or directory\n",
                    "seconds": 0.1,
                    "mode": "sandbox",
                }
            )
        return _Result({"ok": True, "url": "about:blank", "rendered": "", "elements": []})


@dataclass
class Shelf:
    """A drive with two videos in it."""

    files: list[_File] = field(
        default_factory=lambda: [_File("/content/showreel.mp4"), _File("/content/teaser.mp4")]
    )

    async def summary(self, team: Any, limit: int) -> tuple[int, list[Any]]:
        return 0, []

    async def listing(self, team: Any, folder: str = "/") -> list[_File]:
        return self.files


DONE = {"thought": "Done", "action": "reply", "text": "Done."}


async def test_a_command_that_misses_a_drive_file_is_told_where_the_file_is() -> None:
    bot = _Bot(id=uuid.uuid4())
    probe = {
        "thought": "Measure it",
        "action": "run_command",
        "text": "ffprobe -v error -show_entries format=duration /workspace/content/showreel.mp4",
    }
    other = {"thought": "List", "action": "run_command", "text": "ls /workspace/missing.csv"}
    model = ScriptedModel([probe, other, DONE])
    await _turn(_Node(_Ctx(), Sandbox(), model, _Org(FakeBots(bot), files=Shelf())), bot.id)
    told = model.prompts[1]
    assert "NOTE: /content/showreel.mp4 is in your team drive, which the sandbox cannot see" in told
    assert "copy_file: path = /content/showreel.mp4, to = /workspace/" in told
    assert "the file is in your team drive, not the sandbox" in told, "on the step's line too"
    assert "missing.csv is in your team drive" not in model.prompts[2]
    assert (
        "NOTE:" not in model.prompts[2].split("ls /workspace/missing.csv", 1)[1].split("ffprobe")[0]
    )


# --- its own work, for a month -------------------------------------------------------------

NOW = dt.datetime(2026, 12, 12, 12, 0, tzinfo=dt.UTC)


def _sent(days_ago: float, *given: ledger.Given, site: str = "facebook.com") -> ledger.Entry:
    return ledger.Entry(
        kind="sent",
        at=NOW - dt.timedelta(days=days_ago),
        site=site,
        path="/page",
        control="Post",
        given=given,
    )


SHOWREEL = ledger.given_file("/content/showreel.mp4", sha="aa")
ITS_CAPTION = ledger.given_text("Our 2026 showreel: twelve months of live shows in a minute")
assert ITS_CAPTION is not None


def test_last_weeks_posts_stay_in_view_and_are_not_held_against_a_repeat() -> None:
    entries = [
        _sent(6, SHOWREEL, ITS_CAPTION),
        _sent(0.01, ledger.given_file("/c/b.mp4", sha="bb")),
    ]
    lines = ledger.render(entries, NOW)
    head = lines.index(ledger.EARLIER_HEAD)
    assert "showreel.mp4" in lines[head + 1] and "6 days ago" in lines[head + 1]
    assert "Our 2026 showreel" in lines[head + 1]
    assert ledger.LEDGER_HEAD in lines and "b.mp4" in lines[-1]
    # A post from last week is the bot's own, and still not a repeat of anything.
    again = ledger.repeat(
        entries, site="facebook.com", path="/page", control="Post", given=(SHOWREEL,), now=NOW
    )
    assert again is None
    assert ledger.render([_sent(6, SHOWREEL)], NOW)[0] == ledger.EARLIER_HEAD


def test_text_is_the_bots_own_by_how_it_starts_on_that_site() -> None:
    entries = [_sent(6, SHOWREEL, ITS_CAPTION)]
    mine = "Our 2026 showreel: twelve months of live shows in a minute — watch it now"
    assert ledger.own_text(entries, "facebook.com", mine)
    assert not ledger.own_text(entries, "facebook.com", CAPTION)
    assert not ledger.own_text(entries, "instagram.com", mine), "another site, another record"
    assert ledger.own_text([], "facebook.com", "Too short"), "too short to be anybody's"


EDITOR = {"id": 3, "tag": "div", "role": "textbox", "label": "Caption", "value": CAPTION[:80]}
EDITOR_FULL = {**EDITOR, "holds": len(CAPTION)}


def test_only_a_step_that_takes_out_real_writing_replaces_anything() -> None:
    typed = {"type": "type", "element": 3, "text": "New caption"}
    assert ledger.replaces(typed, EDITOR_FULL) == CAPTION[:80]
    assert ledger.replaces({**typed, "replace": False}, EDITOR_FULL) == ""
    assert ledger.replaces({"type": "paste", "element": 3}, EDITOR_FULL) == ""
    assert ledger.replaces({"type": "paste", "element": 3, "replace": True}, EDITOR_FULL)
    assert ledger.replaces(typed, EDITOR) == "", "a one-line input is not somebody's writing"
    search = {**EDITOR_FULL, "role": "searchbox"}
    assert ledger.replaces(typed, search) == ""
    assert ledger.replaces(typed, {**EDITOR_FULL, "value": "short", "holds": 5}) == ""
    assert ledger.replaces({"type": "click", "element": 3}, EDITOR_FULL) == ""


def test_a_paste_is_written_down_with_its_words_only_when_they_are_all_the_field_holds() -> None:
    written = ledger.entry(
        "given",
        site="facebook.com",
        given=ledger.gives({"type": "paste", "element": 3}, EDITOR_FULL),
    )
    alone = ledger.pasted(written, {"text": "New caption", "chars": 11, "only": True}, fresh=False)
    assert alone["given"][0]["show"] == "New caption"
    mixed = {"text": CAPTION[:40] + " New caption", "chars": 52}
    assert ledger.pasted(written, mixed, fresh=False)["given"][0]["show"] == "(pasted)"
    assert ledger.pasted(written, mixed, fresh=True)["given"][0]["show"].startswith("Real-time")
    assert ledger.pasted(written, None, fresh=True) == written


# --- typing over somebody else's words -----------------------------------------------------


@dataclass
class PostEditor:
    """A post's edit box, holding a caption — and counting what is typed into it."""

    held: str = CAPTION
    typed: list[dict[str, Any]] = field(default_factory=list)

    def _page(self) -> dict[str, Any]:
        return {
            "ok": True,
            "url": "https://www.facebook.com/page/posts/1/edit",
            "title": "Edit post",
            "controller": "bot",
            "rendered": f"[3] div(role=textbox) 'Caption' value={self.held[:80]!r}",
            "elements": [
                {
                    "id": 3,
                    "tag": "div",
                    "role": "textbox",
                    "label": "Caption",
                    "value": self.held[:80],
                    "holds": len(self.held),
                }
            ],
        }

    async def execute(self, ctx: Any, call: Any) -> _Result:
        if call.tool == "browser.act@1":
            action = call.args["action"]
            self.typed.append(action)
            if action.get("replace") is False:
                self.held += action["text"]
            else:
                self.held = action["text"]
            return _Result({**self._page(), "field": {"text": self.held[:160], "chars": 99}})
        return _Result(self._page())


NEW = "Our 2026 showreel: a year of live shows"
TYPE_OVER = {"thought": "Replace the caption", "action": "type", "element": 3, "text": NEW}


async def test_typing_over_text_it_did_not_write_is_held_back_then_its_persons_to_decide() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    page = PostEditor()
    model = ScriptedModel([TYPE_OVER, TYPE_OVER])
    out = await _turn(_Node(_Ctx(), page, model, _Org(bots)), bot.id, screen=True)

    assert page.typed == [], "nothing was typed, either time"
    told = model.prompts[1]
    assert "NOT DONE: this field holds text you did not write" in told
    assert "Real-time motion graphics for live shows" in told
    assert out["status"] == "awaiting_approval"
    (card,) = bots.said("approval")
    assert card.payload["action"]["replaces"] == CAPTION[:80]
    assert card.payload["action"]["text"] == NEW, "both texts are on the card"
    ((pid, pending),) = bots.pendings.items()
    assert "replaces text the bot did not write" in pending.reason

    # Their yes does exactly that step.
    pending.status = "allowed"
    await _turn(
        _Node(_Ctx(), page, ScriptedModel([DONE]), _Org(bots)),
        bot.id,
        screen=True,
        resume_pending_id=str(pid),
    )
    assert [a["text"] for a in page.typed] == [NEW] and page.held == NEW


async def test_its_own_caption_and_adding_to_a_text_need_nobodys_say() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    page = PostEditor(held="")
    first = {**TYPE_OVER, "text": NEW}
    fix = {**TYPE_OVER, "text": NEW + ", in sixty seconds"}
    model = ScriptedModel([first, fix, DONE])
    out = await _turn(_Node(_Ctx(), page, model, _Org(bots)), bot.id, screen=True)
    assert out["status"] == "replied" and len(page.typed) == 2, "its own words, changed freely"

    theirs = PostEditor()
    add = {**TYPE_OVER, "text": " #showreel", "replace": False}
    out = await _turn(
        _Node(_Ctx(), theirs, ScriptedModel([add, DONE]), _Org(FakeBots(_Bot(id=bot.id)))),
        bot.id,
        screen=True,
    )
    assert out["status"] == "replied" and theirs.held == CAPTION + " #showreel"


def test_a_busy_day_of_typing_does_not_push_last_weeks_posts_out_of_the_record() -> None:
    posted = (
        NOW - dt.timedelta(days=6),
        ledger.entry("sent", site="facebook.com", control="Post", given=[ITS_CAPTION]),
    )
    typed = [
        (
            NOW - dt.timedelta(minutes=i),
            ledger.entry(
                "given",
                site="facebook.com",
                given=[ledger.given_text(f"draft number {i} of the newsletter intro")],
            ),
        )
        for i in range(ledger.KEEP * 3)
    ]
    entries = ledger.read([posted, *typed])
    assert sum(e.kind == "given" for e in entries) == ledger.KEEP
    assert entries[0].kind == "sent", "last week's post is still there"
    mine = "Our 2026 showreel: twelve months of live shows in a minute — watch it now"
    assert ledger.own_text(entries, "facebook.com", mine)
