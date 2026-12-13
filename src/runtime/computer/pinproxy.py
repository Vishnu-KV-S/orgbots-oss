"""The browser's way out: a proxy on loopback that connects only to addresses it checked.

Checking a host's addresses and then letting Chrome connect is two lookups, and a name
can answer the first with a public address and the second with 127.0.0.1 (DNS
rebinding) — so the check is only real if the connection goes to the very address that
was checked. Each profile's browser is started with `--proxy-server` set to one of these
(and `<-loopback>`, so loopback goes through it too, not around it). For every
connection Chrome asks for — a `CONNECT host:port` for https and WebSockets, an
absolute-form request for plain http — the proxy resolves the host once, asks `decide`
whether those addresses may be reached, and opens the socket to one of the addresses it
was told about. Chrome never resolves a name itself.

The bytes in between are passed through untouched: TLS ends at the site, not here. Plain
http carries one request per connection, and the response's head says so
(`Connection: close`), so the browser never reuses the socket for another.
"""

from __future__ import annotations

import asyncio
import contextlib
import socket
from collections.abc import Awaitable, Callable

Decide = Callable[[str, list[str]], Awaitable[str | None]]
"""`(host, its addresses)` → why they may not be reached, or None when they may."""

CONNECT_TIMEOUT_S = 15.0


class PinnedProxy:
    def __init__(self, decide: Decide) -> None:
        self._decide = decide
        self._server: asyncio.Server | None = None
        self.port = 0

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    async def start(self) -> None:
        self._server = await asyncio.start_server(self._serve, "127.0.0.1", 0)
        self.port = self._server.sockets[0].getsockname()[1]

    async def close(self) -> None:
        if self._server is not None:
            self._server.close()
            with contextlib.suppress(Exception):
                await self._server.wait_closed()
            self._server = None

    async def _serve(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            await self._handle(reader, writer)
        except (OSError, asyncio.IncompleteReadError, asyncio.LimitOverrunError, ValueError):
            pass
        finally:
            with contextlib.suppress(Exception):
                writer.close()

    async def _handle(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        head = await reader.readuntil(b"\r\n\r\n")  # at most the reader's 64 KiB
        line, _, rest = head.partition(b"\r\n")
        method, target, version = line.decode("latin-1").split(" ", 2)
        body_length = 0
        if method.upper() == "CONNECT":
            host, port = _split_host_port(target, 443)
            forward = b""
        else:
            # Plain http, absolute-form: `GET http://host[:port]/path HTTP/1.1`.
            if not target.lower().startswith("http://"):
                return await _answer(writer, 400, "only absolute http:// requests")
            authority, _, path = target[len("http://") :].partition("/")
            host, port = _split_host_port(authority, 80)
            # One request per connection, so a reused connection cannot carry a request
            # for another host past the check: the server is told to close after it.
            headers = [
                h
                for h in rest.split(b"\r\n")
                if h and not h.lower().startswith((b"proxy-", b"connection:", b"keep-alive:"))
            ]
            # Only this request's own body goes on to the site — never whatever the
            # browser sends next on this connection, which could be for another site,
            # with that site's cookies, should this one ignore `Connection: close`.
            for h in headers:
                name, _, value = h.partition(b":")
                if name.strip().lower() == b"transfer-encoding":
                    return await _answer(writer, 400, "a chunked body over plain http")
                if name.strip().lower() == b"content-length":
                    body_length = int(value.strip())
            forward = (
                f"{method} /{path} {version}\r\n".encode("latin-1")
                + b"".join(h + b"\r\n" for h in headers)
                + b"Connection: close\r\n\r\n"
            )
        addresses = await _resolve(host, port)
        refused = await self._decide(host, addresses) if addresses else "it does not resolve"
        if refused is not None:
            return await _answer(writer, 403, refused)
        upstream = await _connect(addresses, port)
        if upstream is None:
            return await _answer(writer, 502, f"could not connect to {host}")
        up_reader, up_writer = upstream
        try:
            if forward:
                up_writer.write(forward)
                # The browser is told the connection closes after this response, so it
                # never sends a second request down a socket nobody reads any more; and
                # once it closes its end (after the response, or giving up), so does
                # this, whatever the site does with its own.
                sending = asyncio.ensure_future(_send_body(reader, up_writer, body_length))
                answering = asyncio.ensure_future(_answer_once(up_reader, writer))
                await asyncio.wait({sending, answering}, return_when=asyncio.FIRST_COMPLETED)
                for task in (sending, answering):
                    task.cancel()
                    with contextlib.suppress(asyncio.CancelledError):
                        await task
                return
            writer.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            await writer.drain()
            # Done when the site is: its end closing closes the browser's too, as a direct
            # connection would, rather than leaving the browser a half-open socket that a
            # page's next navigation waits behind.
            sending = asyncio.ensure_future(_pipe(reader, up_writer))
            await _pipe(up_reader, writer)
            sending.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await sending
        finally:
            with contextlib.suppress(Exception):
                up_writer.close()


def _split_host_port(authority: str, default: int) -> tuple[str, int]:
    if authority.startswith("["):
        host, _, after = authority[1:].partition("]")
        port = after[1:] if after.startswith(":") else ""
    else:
        host, _, port = authority.rpartition(":") if ":" in authority else (authority, "", "")
    return host.lower().rstrip("."), int(port) if port else default


async def _resolve(host: str, port: int) -> list[str]:
    if not host:
        return []
    try:
        infos = await asyncio.get_running_loop().getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except (OSError, UnicodeError):
        return []
    return list(dict.fromkeys(str(info[4][0]) for info in infos))


async def _connect(
    addresses: list[str], port: int
) -> tuple[asyncio.StreamReader, asyncio.StreamWriter] | None:
    for address in addresses:
        with contextlib.suppress(OSError, TimeoutError):
            return await asyncio.wait_for(asyncio.open_connection(address, port), CONNECT_TIMEOUT_S)
    return None


async def _send_body(
    reader: asyncio.StreamReader, writer: asyncio.StreamWriter, length: int
) -> None:
    """Exactly `length` bytes of a plain-http request's body, and nothing after it:
    whatever the browser sends next is read and dropped, until it closes its end."""
    while length > 0:
        chunk = await reader.read(min(length, 65536))
        if not chunk:
            return
        writer.write(chunk)
        await writer.drain()
        length -= len(chunk)
    while await reader.read(65536):
        pass


_HOP_HEADERS = (b"connection:", b"keep-alive:", b"proxy-connection:")


async def _answer_once(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    """The site's response to the one request, with `Connection: close` in place of
    whatever it said about keeping the connection, then its body as it comes. An interim
    response (`100 Continue`) goes through first, as it is."""
    while True:
        head = await reader.readuntil(b"\r\n\r\n")
        status, _, rest = head.partition(b"\r\n")
        code = status.split(b" ", 2)[1] if status.count(b" ") else b""
        if code.startswith(b"1") and code != b"101":
            writer.write(head)
            continue
        headers = [h for h in rest.split(b"\r\n") if h and not h.lower().startswith(_HOP_HEADERS)]
        writer.write(
            status + b"\r\n" + b"".join(h + b"\r\n" for h in headers) + b"Connection: close\r\n\r\n"
        )
        break
    await writer.drain()
    await _pipe(reader, writer)


async def _pipe(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    try:
        while chunk := await reader.read(64 * 1024):
            writer.write(chunk)
            await writer.drain()
    except (OSError, asyncio.IncompleteReadError):
        pass
    finally:
        with contextlib.suppress(Exception):
            if writer.can_write_eof():
                writer.write_eof()


async def _answer(writer: asyncio.StreamWriter, status: int, reason: str) -> None:
    body = reason.encode()
    writer.write(
        f"HTTP/1.1 {status} {reason[:60]}\r\ncontent-type: text/plain\r\n"
        f"content-length: {len(body)}\r\nconnection: close\r\n\r\n".encode("latin-1", "replace")
        + body
    )
    with contextlib.suppress(OSError):
        await writer.drain()
