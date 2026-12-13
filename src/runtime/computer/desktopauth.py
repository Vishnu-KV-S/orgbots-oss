"""Who may open the desktop's WebSocket — the computer's token, and nobody without it.

noVNC (`docker/computer`) is the whole desktop: every bot's window, signed in to whatever
each is signed in to, and a mouse and keyboard for whoever connects. websockify serves
its page on loopback port 6080; the runtime fetches that through `docker exec`, and
carries a person's WebSocket to the VNC screen itself the same way
(`runtime.api.desktop`). Xvnc listens on loopback only. This stands between websockify's
own WebSocket and the screen, for anything on the machine that tries it.

`websockify --auth-plugin runtime.computer.desktopauth.TokenAuth` asks this before it
upgrades a connection: it must carry `Authorization: Bearer <COMPUTER_TOKEN>`, the
computer's own token. Without a token configured every connection is refused,
unless `COMPUTER_ALLOW_NO_TOKEN=1` — the same rule `runtime.computer.main` starts by.

Only the upgrade is checked: noVNC's page and scripts are public files, the same for
everyone. This module runs inside websockify's own Python, so it imports websockify's
error type when it is called and nothing else from anywhere.
"""

from __future__ import annotations

import hmac
import os
from typing import Any


class TokenAuth:
    """A websockify auth plugin: `authenticate` raises unless the bearer token matches."""

    def __init__(self, src: str | None = None) -> None:
        token = os.environ.get("COMPUTER_TOKEN") or os.environ.get("RUNTIME_COMPUTER_TOKEN") or ""
        self._expected = f"Bearer {token}".encode() if token else None
        self._open = not token and os.environ.get("COMPUTER_ALLOW_NO_TOKEN") == "1"

    def allows(self, header: str | None) -> bool:
        if self._expected is None:
            return self._open
        return hmac.compare_digest((header or "").encode(), self._expected)

    def authenticate(self, headers: Any, target_host: Any, target_port: Any) -> None:
        if self.allows(headers.get("Authorization")):
            return
        # websockify's own Python has it; the computer's does not.
        from websockify.auth_plugins import AuthenticationError  # type: ignore[import-not-found]

        raise AuthenticationError(response_code=401, response_msg="the computer's token")
