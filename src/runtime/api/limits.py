"""How large a request body may be, decided before any handler reads one.

FastAPI parses a JSON body whole before the handler runs, so a limit checked inside the
handler comes after the memory is spent: a multi-gigabyte JSON post would take the API
down before `drive.upload` could refuse it. `BodyLimit` refuses on `Content-Length` when
there is one and counts the bytes as they arrive when there is not, answering 413 either
way.

`upload-raw` is the one route with a larger ceiling: it streams a file's bytes and holds
them to the organization's own limit (`files.max_file_mb`) as they come, so here it is
held only to the highest limit an organization can set.
"""

from __future__ import annotations

import json
from typing import Any

from starlette.exceptions import HTTPException
from starlette.types import ASGIApp, Message, Receive, Scope, Send

from runtime.domain.files import MAX_FILE_MB_CEILING

MIB = 1024 * 1024
DEFAULT_LIMIT = 40 * MIB
"""Room for an attachment post's base64 (`attachments.UploadBody`) and nothing like a
file a person would stream instead."""

STREAMED_SUFFIXES = ("/upload-raw",)
STREAMED_LIMIT = MAX_FILE_MB_CEILING * MIB


class BodyLimit:
    def __init__(self, app: ASGIApp, *, limit: int = DEFAULT_LIMIT) -> None:
        self.app = app
        self.limit = limit

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        path: str = scope.get("path", "")
        limit = STREAMED_LIMIT if path.endswith(STREAMED_SUFFIXES) else self.limit
        for name, value in scope.get("headers", []):
            if name == b"content-length":
                try:
                    declared = int(value)
                except ValueError:
                    await _refuse(send, 400, "Content-Length is not a number")
                    return
                if declared > limit:
                    await _refuse(send, 413, "the request body is too large")
                    return

        received = 0
        started = False

        async def counted() -> Message:
            nonlocal received
            message = await receive()
            if message["type"] == "http.request":
                received += len(message.get("body", b""))
                if received > limit:
                    # An HTTPException, because FastAPI turns anything else raised while
                    # it reads a body into "error parsing the body"; this it passes on.
                    raise HTTPException(status_code=413, detail="the request body is too large")
            return message

        async def watched(message: Message) -> None:
            nonlocal started
            if message["type"] == "http.response.start":
                started = True
            await send(message)

        try:
            await self.app(scope, counted, watched)
        except HTTPException as exc:
            # Raised from `counted` by a handler that streams (`upload-raw`) rather than
            # one FastAPI parses for; the exception handlers are inside us by then.
            if exc.status_code != 413 or started:
                raise
            await _refuse(send, 413, "the request body is too large")


async def _refuse(send: Send, status: int, detail: str) -> None:
    body = json.dumps({"detail": detail}).encode()
    headers: list[Any] = [
        (b"content-type", b"application/json"),
        (b"content-length", str(len(body)).encode()),
    ]
    await send({"type": "http.response.start", "status": status, "headers": headers})
    await send({"type": "http.response.body", "body": body})
