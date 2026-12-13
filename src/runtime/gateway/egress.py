"""Where the runtime's own HTTP clients may connect — the public internet, and only that.

A URL a person or a model chose (a connector's address, a page `web.fetch` was handed, a
redirect it followed) is fetched from inside the runtime's network, where the database,
the computer's API and a cloud's metadata service (`169.254.169.254`) all answer. A check
on the hostname is not enough: the name can resolve to a public address when it is
checked and to `127.0.0.1` when it is fetched (DNS rebinding). So the check is made where
the socket is opened — `PublicOnlyBackend` resolves the name itself, refuses unless every
address it resolves to is globally routable, and connects to the address it checked.
TLS still verifies against the hostname: httpcore passes that to the handshake
separately.

`RUNTIME_EGRESS_ALLOW_PRIVATE=true` turns the check off, for a developer whose MCP server
runs on their own machine. It is off by default and should stay off anywhere shared.
"""

from __future__ import annotations

import asyncio
import ipaddress
import socket
from collections.abc import Iterable
from typing import Any
from urllib.parse import urlparse

import httpcore
import httpx


class EgressError(httpx.ConnectError):
    """A connection the runtime refused to open. A `ConnectError`, so a caller that
    already handles "could not reach it" handles this the same way."""


def public_address(address: str) -> bool:
    ip = ipaddress.ip_address(address.split("%", 1)[0])
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None:
        ip = ip.ipv4_mapped
    return ip.is_global and not ip.is_multicast


async def resolve_public(host: str, port: int) -> str:
    """The address to connect to for `host`, or `EgressError`. Every address the name
    resolves to must be public — one private answer among public ones is how a rebinding
    name gets a second try."""
    loop = asyncio.get_running_loop()
    try:
        infos = await loop.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise EgressError(f"could not resolve {host}") from exc
    addresses = [str(info[4][0]) for info in infos]
    if not addresses:
        raise EgressError(f"could not resolve {host}")
    for address in addresses:
        if not public_address(address):
            raise EgressError(f"{host} is not a public address")
    return addresses[0]


class PublicOnlyBackend(httpcore.AsyncNetworkBackend):
    def __init__(self) -> None:
        self._inner = httpcore.AnyIOBackend()

    async def connect_tcp(
        self,
        host: str,
        port: int,
        timeout: float | None = None,  # noqa: ASYNC109  httpcore's interface
        local_address: str | None = None,
        socket_options: Iterable[Any] | None = None,
    ) -> httpcore.AsyncNetworkStream:
        address = await resolve_public(host, port)
        return await self._inner.connect_tcp(
            address,
            port,
            timeout=timeout,
            local_address=local_address,
            socket_options=socket_options,
        )

    async def connect_unix_socket(
        self,
        path: str,
        timeout: float | None = None,  # noqa: ASYNC109  httpcore's interface
        socket_options: Iterable[Any] | None = None,
    ) -> httpcore.AsyncNetworkStream:
        raise EgressError("unix sockets are not reachable from here")

    async def sleep(self, seconds: float) -> None:
        await self._inner.sleep(seconds)


def public_transport(*, allow_private: bool = False) -> httpx.AsyncHTTPTransport:
    """A transport whose connections reach public addresses only. httpx has no
    constructor argument for the network backend, so it is set on the pool it made."""
    transport = httpx.AsyncHTTPTransport()
    if not allow_private:
        transport._pool._network_backend = PublicOnlyBackend()
    return transport


def public_client(*, allow_private: bool = False, **kwargs: Any) -> httpx.AsyncClient:
    """An `AsyncClient` on `public_transport`. `trust_env=False`: a proxy from the
    environment would be one more address the check never sees."""
    return httpx.AsyncClient(
        transport=public_transport(allow_private=allow_private), trust_env=False, **kwargs
    )


def check_url(url: str) -> None:
    """The cheap, early half: an address that is a private IP literal, or a scheme that
    is not http(s), is refused before anything is sent. The backend still checks every
    connection — this only makes the common mistake answer with a clear message."""
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https"):
        raise EgressError("only http:// and https:// addresses are reachable")
    host = parsed.hostname or ""
    if not host:
        raise EgressError("the address has no host")
    try:
        literal = public_address(host)
    except ValueError:
        if host == "localhost" or host.endswith((".localhost", ".internal", ".local")):
            raise EgressError(f"{host} is not a public address") from None
        return
    if not literal:
        raise EgressError(f"{host} is not a public address")
