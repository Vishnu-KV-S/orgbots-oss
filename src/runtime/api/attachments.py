"""Bytes into a team's drive, and back out.

`POST /v1/bots/{bot_id}/files/upload` stores files a person brings in — a message's
attachments (into `/attachments/<date>/` by default) or an upload in the Files pane —
through `TeamDrive.upload`, which names them freely, never over a teammate's file.
The body is JSON with base64 content, not multipart: the UI reaches the API through a
proxy that passes bodies through as text, and a multipart body of a PDF would not
survive that.

`GET /v1/bots/{bot_id}/files/{file_id}/raw` returns a file's bytes — an image the chat
shows, a video or a voice note it plays, a PDF the person downloads — with the stored
media type, as an attachment download unless it is an image, a PDF or media, so a stored
HTML file is never rendered inline as a page of this origin. It answers a `Range`
request with just those bytes (206), which is how a player seeks, and how Safari plays
a video at all.
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import datetime as dt
import os
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Any
from urllib.parse import quote
from uuid import UUID

from fastapi import APIRouter, HTTPException, Query, Request, Response, status
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field

from runtime.api.bots import _bot_or_404, _drive, _file_error, _file_view
from runtime.domain.files import (
    IMAGE_TYPES,
    MAX_ATTACHMENTS,
    MIB,
    PERSON,
    FileError,
    Team,
    check_blob_size,
    name_of,
    team_of,
)
from runtime.org.extract import sniff
from runtime.org.files import TeamDrive
from runtime.persistence.repositories.files import TeamFileRow

router = APIRouter(prefix="/v1/bots", tags=["bots"])


MAX_JSON_FILE_CHARS = 32 * 1024 * 1024
"""About 24 MB decoded. The whole body is held to 40 MiB anyway (`api.limits`)."""


class UploadFile(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    media_type: str = Field(default="", max_length=120)
    data: str = Field(max_length=MAX_JSON_FILE_CHARS, repr=False)
    """The file's bytes, base64. A larger file goes to `upload-raw`, streamed."""


class UploadBody(BaseModel):
    files: list[UploadFile] = Field(min_length=1, max_length=MAX_ATTACHMENTS)
    folder: str | None = Field(default=None, max_length=200)
    """Where to put them. Default: `/attachments/<today>`."""


@router.post("/{bot_id}/files/upload", status_code=status.HTTP_201_CREATED)
async def upload(bot_id: UUID, body: UploadBody, request: Request) -> dict[str, Any]:
    bot = await _bot_or_404(request, bot_id)
    team = team_of(bot)
    folder = body.folder or f"/attachments/{dt.datetime.now(dt.UTC).date().isoformat()}"
    drive = _drive(request)
    stored: list[dict[str, Any]] = []
    for item in body.files:
        try:
            data = base64.b64decode(item.data, validate=True)
        except (binascii.Error, ValueError) as exc:
            raise HTTPException(status_code=422, detail=f"{item.name}: not base64") from exc
        media_type = sniff(item.name, item.media_type, data)
        try:
            change = await drive.upload(team, folder, item.name, data, media_type, editor=PERSON)
        except FileError as exc:
            raise _file_error(exc) from exc
        stored.append(_file_view(change.file))
    return {"files": stored}


@router.post("/{bot_id}/files/upload-raw", status_code=status.HTTP_201_CREATED)
async def upload_raw(
    bot_id: UUID,
    request: Request,
    name: str = Query(min_length=1, max_length=200),
    folder: str | None = Query(default=None, max_length=200),
) -> dict[str, Any]:
    """One file, its bytes as the body — how the web app uploads. Base64 in JSON makes a
    200 MB video a 267 MB string held whole at every hop; this is the bytes, streamed
    through the proxy and refused as soon as they pass the organization's limit."""
    bot = await _bot_or_404(request, bot_id)
    team = team_of(bot)
    drive = _drive(request)
    limit = await drive.max_file_mb(team)
    declared = request.headers.get("content-length", "")
    try:
        # A body declared too large is refused before it waits for, or takes, a slot.
        check_blob_size(name, int(declared) if declared.isdigit() else 0, limit)
    except FileError as exc:
        raise _file_error(exc) from exc
    async with _ORG_UPLOADS.hold(bot.organization_id), _UPLOADS:
        return await _upload_raw(request, drive, team, limit, name, folder)


def _env_int(name: str, default: int) -> int:
    raw = os.environ.get(name, "") or ""
    return max(1, int(raw)) if raw.strip().isdigit() else default


_UPLOADS = asyncio.Semaphore(_env_int("RUNTIME_UPLOADS_AT_ONCE", 4))
"""How many raw uploads one API process holds at once. The drive keeps a file's bytes
whole (up to the organization's `max_file_mb`, at most 1 GB), so without a bound a few
concurrent uploads could take the process's memory; the rest wait their turn."""

UPLOADS_PER_ORGANIZATION = _env_int("RUNTIME_UPLOADS_PER_ORGANIZATION", 2)
"""How many of those one organization may hold. Its further uploads wait for one of its
own to finish, not for the process's, so one organization can never hold every slot."""

UPLOAD_IDLE_SECONDS = 30.0
"""How long an upload may go without sending any bytes before it is given up (408). A
client that opens an upload and then trickles nothing would otherwise hold its slots
for as long as it liked."""


class _OrgSlots:
    """A semaphore for each organization with an upload in flight, dropped when its
    last upload ends so the map holds only organizations uploading now."""

    def __init__(self, each: int) -> None:
        self.each = each
        self._slots: dict[UUID, asyncio.Semaphore] = {}
        self._users: dict[UUID, int] = {}

    @asynccontextmanager
    async def hold(self, organization_id: UUID) -> AsyncIterator[None]:
        slot = self._slots.get(organization_id)
        if slot is None:
            slot = self._slots[organization_id] = asyncio.Semaphore(self.each)
        self._users[organization_id] = self._users.get(organization_id, 0) + 1
        try:
            async with slot:
                yield
        finally:
            self._users[organization_id] -= 1
            if not self._users[organization_id]:
                del self._users[organization_id]
                del self._slots[organization_id]


_ORG_UPLOADS = _OrgSlots(UPLOADS_PER_ORGANIZATION)


async def _body(request: Request) -> AsyncIterator[bytes]:
    """The request body's chunks, as long as each comes within `UPLOAD_IDLE_SECONDS`."""
    chunks = request.stream().__aiter__()
    while True:
        try:
            chunk = await asyncio.wait_for(anext(chunks), UPLOAD_IDLE_SECONDS)
        except StopAsyncIteration:
            return
        except TimeoutError as exc:
            raise HTTPException(
                status_code=status.HTTP_408_REQUEST_TIMEOUT,
                detail=f"the upload sent nothing for {UPLOAD_IDLE_SECONDS:.0f}s; try again",
            ) from exc
        yield chunk


async def _upload_raw(
    request: Request, drive: TeamDrive, team: Team, limit: int, name: str, folder: str | None
) -> dict[str, Any]:
    try:
        chunks: list[bytes] = []
        received = 0
        async for chunk in _body(request):
            received += len(chunk)
            check_blob_size(name, received, limit)
            chunks.append(chunk)
    except FileError as exc:
        raise _file_error(exc) from exc
    data = b"".join(chunks)
    media_type = sniff(name, request.headers.get("content-type", "").split(";")[0], data)
    where = folder or f"/attachments/{dt.datetime.now(dt.UTC).date().isoformat()}"
    try:
        change = await drive.upload(team, where, name, data, media_type, editor=PERSON)
    except FileError as exc:
        raise _file_error(exc) from exc
    return {"files": [_file_view(change.file)]}


CHUNK_BYTES = 4 * MIB
"""How much of a file one read of the database fetches: a whole download is streamed
out this many bytes at a time, never held in memory whole."""

OPEN_RANGE_BYTES = 8 * MIB
"""The most an open-ended range (`bytes=N-`, which is how a player starts and seeks) is
answered with. The player asks again for the next piece as it plays, so it starts at
once instead of waiting on a whole video."""


@router.get("/{bot_id}/files/{file_id}/raw")
async def raw(bot_id: UUID, file_id: UUID, request: Request) -> Response:
    bot = await _bot_or_404(request, bot_id)
    drive = _drive(request)
    try:
        row = await drive.blob_info(team_of(bot), file_id)
    except FileError as exc:
        raise _file_error(exc) from exc
    size = row.bytes if row.blob_sha else len((row.content or "").encode())
    inline = (
        row.media_type in IMAGE_TYPES
        or row.media_type == "application/pdf"
        or (row.blob_sha is not None and row.media_type.startswith(("video/", "audio/")))
    )
    disposition = "inline" if inline else "attachment"
    filename = quote(name_of(row.path))
    # The bytes of a binary file are named by their hash, so the hash is the tag: a
    # player's next range, or a second look, is served from the browser's cache.
    etag = f'"{row.blob_sha or f"{row.id.hex}-v{row.version}"}"'
    headers = {
        "Content-Disposition": f"{disposition}; filename*=UTF-8''{filename}",
        "Cache-Control": "private, max-age=300",
        "X-Content-Type-Options": "nosniff",
        "Accept-Ranges": "bytes",
        "ETag": etag,
    }
    if row.media_type != "application/pdf":
        # A second lock behind the inline list: should a type that runs script ever be
        # served inline, it runs with no origin and can reach nothing. Not on a PDF,
        # which Chrome's viewer will not open under a sandbox.
        headers["Content-Security-Policy"] = (
            "sandbox; default-src 'none'; img-src 'self'; media-src 'self'"
        )
    if etag in [t.strip() for t in request.headers.get("if-none-match", "").split(",")]:
        return Response(status_code=status.HTTP_304_NOT_MODIFIED, headers=headers)
    media_type = row.media_type if row.blob_sha else "text/plain; charset=utf-8"

    wanted = request.headers.get("range")
    if_range = request.headers.get("if-range")
    if wanted and (if_range is None or if_range.strip() == etag):
        span = byte_range(wanted, size)
        if span is None:
            return Response(
                status_code=status.HTTP_416_RANGE_NOT_SATISFIABLE,
                headers={"Content-Range": f"bytes */{size}", "Accept-Ranges": "bytes"},
            )
        start, end = span
        if wanted.strip().endswith("-"):
            end = min(end, start + OPEN_RANGE_BYTES - 1)
        return StreamingResponse(
            _pieces(drive, row, start, end + 1),
            status_code=status.HTTP_206_PARTIAL_CONTENT,
            media_type=media_type,
            headers={
                **headers,
                "Content-Range": f"bytes {start}-{end}/{size}",
                "Content-Length": str(end - start + 1),
            },
        )
    return StreamingResponse(
        _pieces(drive, row, 0, size),
        media_type=media_type,
        headers={**headers, "Content-Length": str(size)},
    )


async def _pieces(
    drive: TeamDrive, row: TeamFileRow, start: int, stop: int
) -> AsyncIterator[bytes]:
    """Bytes `start`..`stop` of a file, a chunk at a time."""
    at = start
    while at < stop:
        piece = await drive.blob_piece(row, at, min(CHUNK_BYTES, stop - at))
        if not piece:
            return
        yield piece
        at += len(piece)


def byte_range(header: str, size: int) -> tuple[int, int] | None:
    """The one byte range a `Range` header asks for, clipped to the file, as inclusive
    (start, end); None when it cannot be satisfied. Several ranges at once — which no
    player asks for — are answered with the first range only."""
    unit, _, spec = header.partition("=")
    if unit.strip().lower() != "bytes" or size == 0:
        return None
    first, _, last = spec.split(",")[0].strip().partition("-")
    try:
        if not first:  # the last N bytes
            n = int(last)
            return (max(0, size - n), size - 1) if n > 0 else None
        start = int(first)
        end = int(last) if last else size - 1
    except ValueError:
        return None
    if start < 0 or start >= size or end < start:
        return None
    return start, min(end, size - 1)
