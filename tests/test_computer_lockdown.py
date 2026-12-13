"""The computer behind locks: its API asks for a token, and its whole desktop reaches a
person only through the runtime's signed-in proxy (`api.desktop`), for owners and admins.

The desktop's upstream is played by two small servers on this machine: an HTTP server
with noVNC's page, and a TCP server that echoes, standing in for the VNC screen the
proxy reaches through `docker exec`. The proxy is the real one, end to end.
"""

from __future__ import annotations

import asyncio
import http.server
import socketserver
import threading
from collections.abc import Iterator
from pathlib import Path
from typing import Any

import httpx
import pytest
from starlette.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from runtime.api.app import create_app as create_runtime
from runtime.computer.app import create_app as create_computer
from runtime.gateway import computers as computers_module
from runtime.gateway.computers import Computer
from tests.conftest import FixedComputers
from tests.test_bot_members import Team, keys, team  # noqa: F401  fixtures

# ruff: noqa: F811  the fixtures imported from test_bot_members are parameters here


async def test_the_computer_asks_every_caller_but_its_health_check_for_its_token(
    tmp_path: Path,
) -> None:
    app = create_computer(tmp_path / "profile", token="s3cret")
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app), base_url="http://computer"
    ) as client:
        assert (await client.get("/screens")).status_code == 401
        wrong = await client.get("/screens", headers={"authorization": "Bearer nope"})
        assert wrong.status_code == 401
        right = await client.get("/screens", headers={"authorization": "Bearer s3cret"})
        assert right.status_code == 200
        assert (await client.post("/reset")).status_code == 401
        assert (await client.get("/healthz")).status_code == 200, "docker's health check"


async def test_the_runtime_sends_the_organizations_token() -> None:
    seen: list[str] = []

    def answer(request: httpx.Request) -> httpx.Response:
        seen.append(request.headers.get("authorization", ""))
        return httpx.Response(200, json={})

    computer = Computer(name="c", token="s3cret", transport=httpx.MockTransport(answer))
    async with computer.client() as client:
        await client.get(f"{computer.url}/screens")
    assert seen == ["Bearer s3cret"]


class _Screen:
    """A TCP connection, standing in for the `docker exec` relay to the VNC screen."""

    def __init__(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        self._reader, self._writer = reader, writer

    async def read(self, max_bytes: int) -> bytes:
        return await self._reader.read(max_bytes)

    async def write(self, data: bytes) -> None:
        self._writer.write(data)
        await self._writer.drain()

    async def close(self) -> None:
        self._writer.close()


@pytest.fixture(scope="module")
def desktop(tmp_path_factory: pytest.TempPathFactory) -> Iterator[Computer]:
    """An organization's computer as the desktop proxy sees it: noVNC's page from a
    small HTTP server, and a screen that echoes (the VNC server's place)."""
    web = tmp_path_factory.mktemp("novnc")
    (web / "vnc.html").write_text("<title>noVNC</title>")
    (web / "app").mkdir()
    (web / "app" / "ui.js").write_text("// ui")

    class Page(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args: Any, **kwargs: Any) -> None:
            super().__init__(*args, directory=str(web), **kwargs)

        def log_message(self, *args: Any) -> None:
            return None

    class Echo(socketserver.BaseRequestHandler):
        def handle(self) -> None:
            while data := self.request.recv(65536):
                self.request.sendall(data)

    pages = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
    echo = socketserver.ThreadingTCPServer(("127.0.0.1", 0), Echo)
    echo.daemon_threads = True
    for server in (pages, echo):
        threading.Thread(target=server.serve_forever, daemon=True).start()
    port = echo.server_address[1]

    async def screen() -> _Screen:
        return _Screen(*await asyncio.open_connection("127.0.0.1", port))

    try:
        yield Computer(
            name="computer",
            token="t",
            desktop_url=f"http://127.0.0.1:{pages.server_address[1]}",
            screen=screen,
        )
    finally:
        pages.shutdown()
        echo.shutdown()


@pytest.fixture
def at_desktop(desktop: Computer, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        computers_module, "override", lambda settings: FixedComputers(settings, desktop)
    )


async def test_each_person_opens_their_own_computers_desktop(
    team: Team, desktop: Computer, monkeypatch: pytest.MonkeyPatch
) -> None:
    made: list[FixedComputers] = []

    def each(settings: Any) -> FixedComputers:
        made.append(FixedComputers(settings, desktop))
        return made[-1]

    monkeypatch.setattr(computers_module, "override", each)
    page = await team.owner.get("/v1/desktop/vnc.html")
    assert page.status_code == 200 and "noVNC" in page.text
    assert (await team.owner.get("/v1/desktop/app/ui.js")).status_code == 200
    assert (await team.owner.get("/v1/desktop/../secrets")).status_code == 404
    olives = {o for m in made for o in m.asked}

    made.clear()
    bob = await team.invite("bob@acme.test", "Bob")
    assert (await bob.get("/v1/desktop/vnc.html")).status_code == 200
    bobs = {o for m in made for o in m.asked}
    # Each asked for their own computer, a member's, and not the other's.
    assert len(olives) == 1 and len(bobs) == 1 and olives != bobs
    assert all(o.startswith("m-") for o in olives | bobs)
    assert (await team.anonymous().get("/v1/desktop/vnc.html")).status_code == 403


@pytest.mark.usefixtures("at_desktop")
def test_the_desktop_socket_is_proxied_only_for_a_page_of_this_site(settings: Any) -> None:
    app = create_runtime(settings.model_copy(update={"ui_url": "https://bots.example.com"}))
    client = TestClient(app)
    same = {"origin": "https://bots.example.com"}
    with client.websocket_connect(
        "/v1/desktop/websockify", headers=same, subprotocols=["binary"]
    ) as socket:
        assert str(socket.accepted_subprotocol) == "binary"
        socket.send_bytes(b"\x00\x01RFB")
        assert socket.receive_bytes() == b"\x00\x01RFB"

    behind_proxy = {"origin": "http://10.0.0.5:3000", "x-forwarded-host": "10.0.0.5:3000"}
    with client.websocket_connect(
        "/v1/desktop/websockify", headers=behind_proxy, subprotocols=["binary"]
    ) as socket:
        socket.send_bytes(b"hi")
        assert socket.receive_bytes() == b"hi"

    for headers in ({"origin": "https://evil.example"}, {}):
        with (
            pytest.raises(WebSocketDisconnect) as closed,
            client.websocket_connect("/v1/desktop/websockify", headers=headers) as socket,
        ):
            socket.receive_bytes()
        assert closed.value.code == 1008
