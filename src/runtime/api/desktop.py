"""The computer's whole desktop, for the people who run it — `/v1/desktop/`.

The desktop (noVNC over the computer's screen, `docker/computer`) shows every bot's
window at once, signed in to whatever each is signed in to, and lets whoever sees it
drive the mouse. The computer publishes it on its own machine only. This proxies it to
a person through the web app instead: the UI rewrites `/desktop/*` here (`ui/proxy.ts`),
WebSocket included, so the session cookie comes along and nothing new is exposed.

**Who and whose.** Each person has a computer of their own
(`runtime.gateway.computers`), the one their private bots work on: the desktop is the
signed-in person's own, and nobody else's is reachable from here. Without members, the
one person, and the organization's computer.

**How.** The computer publishes no port. Its noVNC page comes through `docker exec`, and
the WebSocket is carried to the desktop's VNC screen the same way — this proxy does
what websockify would, WebSocket messages to bytes and back.

**Where from.** The WebSocket must come from a page of this site (`Origin` against the
host the browser addressed, or `RUNTIME_UI_URL`): a browser opens a cross-site socket
without asking, and with the cookie — another site's page must not be able to drive
the desktop of a person who is signed in here.

**For as long as it is open.** A socket is checked again every `RECHECK_S` while it
carries the desktop, and closed (1008) when its session has ended — suspending someone
or signing them out everywhere takes the desktop from them within that time, not when
they next reload.
"""

from __future__ import annotations

import asyncio
import contextlib
import re
from urllib.parse import urlparse

import httpx
from fastapi import APIRouter, HTTPException, Request, Response, WebSocket
from starlette.requests import HTTPConnection

from runtime.api.identity import member_service, members_mode, two_step_missing
from runtime.domain.members import SESSION_COOKIE, own_computer
from runtime.gateway.computers import Computer, ComputerUnavailableError, computers
from runtime.settings import Settings

router = APIRouter(prefix="/v1/desktop", tags=["computer"])

PAGE = "/desktop/vnc.html?autoconnect=1&resize=scale&path=desktop/websockify"
"""Where the UI opens the desktop: noVNC's page, connecting back through this router."""

_FILE = re.compile(r"^[A-Za-z0-9_\-./]{1,200}$")

RECHECK_S = 30.0
"""How often an open desktop socket asks again whether its person may still see it."""


def _settings(conn: HTTPConnection) -> Settings:
    settings: Settings = conn.app.state.settings
    return settings


async def upstream(conn: HTTPConnection) -> Computer:
    """The computer whose desktop this person sees — their own, started if it is
    stopped — and its noVNC as this runtime reaches it."""
    settings = _settings(conn)
    member = getattr(conn.state, "member", None)
    owner = own_computer(member) if member is not None else str(settings.bots_organization_id)
    try:
        return await computers(settings).get(owner)
    except ComputerUnavailableError as exc:
        raise HTTPException(status_code=503, detail=f"the computer: {exc}") from exc


async def may_see_desktop(conn: HTTPConnection) -> bool:
    """The one person without members; with them, anyone signed in — what they see is
    their own computer (`upstream`), never another's."""
    if not members_mode(conn):  # type: ignore[arg-type]
        return True
    member = await member_service(conn).member_for(  # type: ignore[arg-type]
        conn.cookies.get(SESSION_COOKIE, "")
    )
    if member is None:
        return False
    # The desktop shows every browser signed in on their computer: held back, as all
    # but `/v1/auth` is, from an admin who has not turned on two-step sign-in.
    if await two_step_missing(conn, member):  # type: ignore[arg-type]
        return False
    conn.state.member = member
    return True


def _same_site(conn: HTTPConnection) -> bool:
    origin = urlparse(conn.headers.get("origin", "")).netloc.lower()
    if not origin:
        return False
    hosts = {
        conn.headers.get("x-forwarded-host", "").lower(),
        conn.headers.get("host", "").lower(),
        urlparse(_settings(conn).ui_url).netloc.lower(),
    }
    return origin in hosts - {""}


@router.get("/{path:path}")
async def desktop_file(path: str, request: Request) -> Response:
    """noVNC's page and scripts. They are the same for everyone, but only the people
    who may open the desktop get them, so the page never loads for anyone else."""
    if not await may_see_desktop(request):
        raise HTTPException(status_code=403, detail="sign in to see your computer's desktop")
    if not _FILE.match(path) or ".." in path.split("/"):
        raise HTTPException(status_code=404, detail="no such file")
    computer = await upstream(request)
    try:
        async with computer.client(desktop=True, timeout=10.0) as client:
            got = await client.get(f"{computer.desktop_url}/{path}")
    except httpx.TransportError as exc:
        raise HTTPException(
            status_code=503, detail="the computer's desktop is not running"
        ) from exc
    headers = {"cache-control": "no-store"}
    if got.headers.get("content-type"):
        headers["content-type"] = got.headers["content-type"]
    return Response(content=got.content, status_code=got.status_code, headers=headers)


@router.websocket("/websockify")
async def desktop_socket(socket: WebSocket) -> None:
    if not _same_site(socket) or not await may_see_desktop(socket):
        await socket.close(code=1008)
        return
    try:
        computer = await upstream(socket)
    except HTTPException:
        await socket.close(code=1011)
        return
    offered = [p.strip() for p in socket.headers.get("sec-websocket-protocol", "").split(",")]
    try:
        # The screen itself (VNC), through `docker exec`: the computer has no port, and
        # this proxy is what websockify was — WebSocket messages to bytes and back.
        remote = await computer.open_screen()
    except (OSError, ComputerUnavailableError, TimeoutError):
        await socket.close(code=1011)
        return
    await socket.accept(subprotocol="binary" if "binary" in offered else None)

    async def person_to_desktop() -> None:
        while True:
            message = await socket.receive()
            if message["type"] == "websocket.disconnect":
                return
            data = message.get("bytes")
            await remote.write(data if data is not None else message.get("text", "").encode())

    async def desktop_to_person() -> None:
        with contextlib.suppress(RuntimeError, OSError):  # the person went away
            while data := await remote.read(65536):
                await socket.send_bytes(data)

    revoked = False

    async def still_allowed() -> None:
        nonlocal revoked
        while True:
            await asyncio.sleep(RECHECK_S)
            try:
                allowed = await may_see_desktop(socket)
            except Exception:  # a check that cannot answer is a no
                allowed = False
            if not allowed:
                revoked = True
                return

    tasks = [
        asyncio.create_task(person_to_desktop()),
        asyncio.create_task(desktop_to_person()),
        asyncio.create_task(still_allowed()),
    ]
    try:
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for task in tasks:
            task.cancel()
        await remote.close()
        with contextlib.suppress(RuntimeError):
            await socket.close(code=1008 if revoked else 1000)
