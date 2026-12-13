"""The runtime's way into an organization's computer: through Docker, never a port.

An organization's computer publishes no port at all. A published port is reachable from
any other container at the computer's address (Docker 28+ routes published ports from
other networks), and Docker Desktop makes that traffic look like its own port forward —
so a port is a door every other organization's container could knock on. Unpublished,
the computer's network has nothing another network can reach.

The runtime reaches it the way OpenMausBot reaches its desktops: `docker exec`. Each
connection is `socat - TCP:127.0.0.1:<port>` run inside the computer, its stdin and
stdout carried over the Docker socket (the Engine API's hijacked `exec/start`). Only
something that holds the Docker socket — the runtime — can open one.

- `ExecBackend` is an httpcore network backend whose every "TCP connection" is such an
  exec: `transport(...)` turns it into an httpx transport, so the computer's HTTP API
  (and its MJPEG stream) is called with httpx as before.
- `open_raw` is one such connection as a byte stream: the desktop's VNC screen, which
  the API's desktop proxy carries to a person's noVNC.

The target is a loopback port, or a Unix socket's path inside the container (the shell's
service: `socat - UNIX-CONNECT:<path>`).

Docker multiplexes an exec's stdout and stderr on one stream (no TTY: 8-byte headers,
`[stream, 0, 0, 0, size]`); stdout is the computer's answer, stderr is dropped.
"""

# ruff: noqa: ASYNC109  httpcore's backend and stream interfaces take `timeout`

from __future__ import annotations

import asyncio
import contextlib
import json
import os
import ssl
import struct
from collections.abc import Iterable
from typing import Any

import httpcore
import httpx

EXEC_USER = "computer"


class LinkError(OSError):
    """The computer could not be reached through Docker."""


class ExecStream:
    """One `docker exec` relay's stdin and stdout, as a byte stream."""

    def __init__(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        self._reader = reader
        self._writer = writer
        self._buffer = b""
        self._closed = False

    async def _frame(self) -> bytes:
        """The next stdout payload; b"" at the end."""
        while True:
            try:
                header = await self._reader.readexactly(8)
            except asyncio.IncompleteReadError:
                return b""
            kind, size = header[0], struct.unpack(">I", header[4:])[0]
            try:
                payload = await self._reader.readexactly(size) if size else b""
            except asyncio.IncompleteReadError:
                return b""
            if kind == 1 and payload:
                return payload

    async def read(self, max_bytes: int) -> bytes:
        if not self._buffer:
            self._buffer = await self._frame()
        out, self._buffer = self._buffer[:max_bytes], self._buffer[max_bytes:]
        return out

    async def write(self, data: bytes) -> None:
        self._writer.write(data)
        await self._writer.drain()

    def ended(self) -> bool:
        """Whether the other end closed (or sent something unasked) while idle: a
        connection httpcore must not reuse."""
        return self._reader.at_eof() or bool(self._buffer)

    async def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        self._writer.close()
        with contextlib.suppress(OSError):
            await self._writer.wait_closed()


async def _docker_request(
    socket: str, method: str, path: str, body: dict[str, Any]
) -> tuple[int, asyncio.StreamReader, asyncio.StreamWriter]:
    reader, writer = await asyncio.open_unix_connection(socket)
    payload = json.dumps(body).encode()
    head = (
        f"{method} {path} HTTP/1.1\r\nHost: docker\r\nContent-Type: application/json\r\n"
        f"Content-Length: {len(payload)}\r\n"
    )
    if path.endswith("/start"):
        head += "Connection: Upgrade\r\nUpgrade: tcp\r\n"
    writer.write(head.encode() + b"\r\n" + payload)
    await writer.drain()
    status_line = await reader.readline()
    try:
        status = int(status_line.split()[1])
    except (IndexError, ValueError) as exc:
        writer.close()
        raise LinkError(f"Docker answered {status_line[:80]!r}") from exc
    while await reader.readline() not in (b"\r\n", b"\n", b""):
        pass
    return status, reader, writer


def _address(target: int | str) -> str:
    """socat's address for a loopback port, or a Unix socket's path."""
    if isinstance(target, int):
        return f"TCP:127.0.0.1:{target}"
    if not target.startswith("/") or "," in target or ":" in target:
        raise ValueError(f"not a socket path: {target!r}")
    return f"UNIX-CONNECT:{target}"


async def open_raw(
    socket: str, container: str, port: int | str, *, wait_s: float = 15.0
) -> ExecStream:
    """A byte stream to `127.0.0.1:port` — or the Unix socket at `port`, a path —
    inside `container`, through `docker exec`."""
    address = _address(port)

    async def opened() -> ExecStream:
        async with httpx.AsyncClient(
            transport=httpx.AsyncHTTPTransport(uds=socket), base_url="http://docker"
        ) as docker:
            made = await docker.post(
                f"/containers/{container}/exec",
                json={
                    "AttachStdin": True,
                    "AttachStdout": True,
                    "AttachStderr": True,
                    "Tty": False,
                    "User": EXEC_USER,
                    # -t 0.1: gone as soon as the computer closes its side, so
                    # an idle connection it closed reads as ended (`ExecStream.ended`)
                    # rather than lingering to be reused.
                    "Cmd": ["socat", "-t", "0.1", "-", address],
                },
            )
        if made.status_code != 201:
            raise LinkError(f"{container}: exec refused ({made.status_code}): {made.text[:200]}")
        exec_id = made.json()["Id"]
        status, reader, writer = await _docker_request(
            socket, "POST", f"/exec/{exec_id}/start", {"Detach": False, "Tty": False}
        )
        if status not in (101, 200):
            writer.close()
            raise LinkError(f"{container}: exec did not start ({status})")
        return ExecStream(reader, writer)

    try:
        return await asyncio.wait_for(opened(), wait_s)
    except (TimeoutError, OSError, httpx.TransportError) as exc:
        if isinstance(exc, LinkError):
            raise
        raise LinkError(f"{container}: {type(exc).__name__}: {exc}") from exc


class _Stream(httpcore.AsyncNetworkStream):
    def __init__(self, stream: ExecStream) -> None:
        self._stream = stream

    async def read(self, max_bytes: int, timeout: float | None = None) -> bytes:
        try:
            return await asyncio.wait_for(self._stream.read(max_bytes), timeout)
        except TimeoutError as exc:
            raise httpcore.ReadTimeout(str(exc)) from exc
        except OSError as exc:
            raise httpcore.ReadError(str(exc)) from exc

    async def write(self, buffer: bytes, timeout: float | None = None) -> None:
        try:
            await asyncio.wait_for(self._stream.write(buffer), timeout)
        except TimeoutError as exc:
            raise httpcore.WriteTimeout(str(exc)) from exc
        except OSError as exc:
            raise httpcore.WriteError(str(exc)) from exc

    async def aclose(self) -> None:
        await self._stream.close()

    async def start_tls(
        self,
        ssl_context: ssl.SSLContext,
        server_hostname: str | None = None,
        timeout: float | None = None,
    ) -> httpcore.AsyncNetworkStream:
        raise httpcore.ConnectError("the computer is reached over plain HTTP, inside Docker")

    def get_extra_info(self, info: str) -> Any:
        # httpcore asks whether an idle connection is readable: if so, the server closed
        # it (or broke protocol), and it is dropped rather than reused.
        if info == "is_readable":
            return self._stream.ended()
        return None


class ExecBackend(httpcore.AsyncNetworkBackend):
    """Every connection httpcore opens is a `docker exec` relay to `port` in `container`,
    whatever host the URL names."""

    def __init__(self, socket: str, container: str, port: int | str) -> None:
        self.socket = socket
        self.container = container
        self.port = port

    async def connect_tcp(
        self,
        host: str,
        port: int,
        timeout: float | None = None,
        local_address: str | None = None,
        socket_options: Iterable[Any] | None = None,
    ) -> httpcore.AsyncNetworkStream:
        try:
            stream = await open_raw(self.socket, self.container, self.port, wait_s=timeout or 15)
        except LinkError as exc:
            raise httpcore.ConnectError(str(exc)) from exc
        return _Stream(stream)

    async def connect_unix_socket(
        self,
        path: str,
        timeout: float | None = None,
        socket_options: Iterable[Any] | None = None,
    ) -> httpcore.AsyncNetworkStream:
        raise httpcore.ConnectError("not used")

    async def sleep(self, seconds: float) -> None:
        await asyncio.sleep(seconds)


class SharedTransport(httpx.AsyncBaseTransport):
    """A transport many short-lived clients share — `async with httpx.AsyncClient(...)`
    closes its transport on the way out; this keeps its pool (and so its relays) open."""

    def __init__(self, inner: httpx.AsyncHTTPTransport) -> None:
        self.inner = inner

    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        return await self.inner.handle_async_request(request)

    async def aclose(self) -> None:
        return None

    async def close_for_good(self) -> None:
        await self.inner.aclose()


def transport(socket: str, container: str, port: int | str) -> SharedTransport:
    """An httpx transport to `port` (or the Unix socket at that path) inside `container`."""
    inner = httpx.AsyncHTTPTransport()
    # httpx builds its pool with the default backend; this one opens exec relays instead.
    inner._pool = httpcore.AsyncConnectionPool(
        network_backend=ExecBackend(socket, container, port),
        max_connections=16,
        # Under uvicorn's own keep-alive (5 s), so a connection is never reused just as
        # the computer closes it.
        keepalive_expiry=4.0,
    )
    return SharedTransport(inner)


def docker_socket(configured: str) -> str:
    """The configured socket, or — when that is the default and missing, as on a Mac
    whose Docker Desktop did not link /var/run — Docker Desktop's own."""
    socket = os.path.expanduser(configured)
    if socket == "/var/run/docker.sock" and not os.path.exists(socket):
        desktop = os.path.expanduser("~/.docker/run/docker.sock")
        if os.path.exists(desktop):
            return desktop
    return socket
