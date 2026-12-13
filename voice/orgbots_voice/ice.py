"""How a call's audio finds its way between the phone and this server (ICE servers).

A phone on mobile data is behind its carrier's NAT and this server may be behind its
own (it is reached through a tunnel), so the two often can't send UDP to each other
directly. A TURN relay that both can reach carries the audio instead:

- **Cloudflare's TURN service** (`CF_TURN_KEY_ID` + `CF_TURN_TOKEN`): nothing to open
  on this server; both ends connect out to Cloudflare. Short-lived credentials are
  minted for each call.
- **A TURN server of our own** (coturn, `TURN_URLS` + `TURN_SECRET`): time-limited
  credentials by coturn's REST scheme (`use-auth-secret`), no API call. Its ports must
  be open to the internet.

STUN (`STUN_URLS`) is always offered too, for the networks that allow a direct path.
The phone and this server get the same list.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import time
from typing import Any

import httpx
from loguru import logger

from orgbots_voice.config import Settings

TTL_S = 6 * 3600
"""A call's credentials last longer than any call (calls are capped at six hours)."""

_cache: tuple[float, list[dict[str, Any]]] | None = None


def _split(value: str) -> list[str]:
    return [u.strip() for u in value.split(",") if u.strip()]


def coturn_credentials(secret: str, ttl: int = TTL_S, now: float | None = None) -> tuple[str, str]:
    """coturn's `use-auth-secret` credentials: `expiry:label`, HMAC-SHA1 of it."""
    expiry = int((now or time.time()) + ttl)
    username = f"{expiry}:orgbots-voice"
    digest = hmac.new(secret.encode(), username.encode(), hashlib.sha1).digest()
    return username, base64.b64encode(digest).decode()


async def ice_servers(settings: Settings) -> list[dict[str, Any]]:
    """The ICE servers for a call, as WebRTC's `RTCIceServer` dictionaries."""
    global _cache
    servers: list[dict[str, Any]] = []
    stun = _split(settings.stun_urls)
    if stun:
        servers.append({"urls": stun})
    if settings.turn_urls and settings.turn_secret:
        username, credential = coturn_credentials(settings.turn_secret)
        servers.append({"urls": _split(settings.turn_urls), "username": username, "credential": credential})
    if settings.cf_turn_key_id and settings.cf_turn_token:
        # Reused while more than half their life is left, so a burst of calls is one API call.
        if _cache is None or _cache[0] < time.time() + TTL_S / 2:
            try:
                _cache = (time.time() + TTL_S, await _cloudflare(settings))
            except httpx.HTTPError as exc:
                logger.warning(f"Cloudflare TURN credentials failed: {exc}")
        if _cache is not None:
            servers.extend(_cache[1])
    return servers


async def _cloudflare(settings: Settings) -> list[dict[str, Any]]:
    url = (
        "https://rtc.live.cloudflare.com/v1/turn/keys/"
        f"{settings.cf_turn_key_id}/credentials/generate-ice-servers"
    )
    async with httpx.AsyncClient(timeout=10) as http:
        r = await http.post(
            url, headers={"Authorization": f"Bearer {settings.cf_turn_token}"}, json={"ttl": TTL_S}
        )
        r.raise_for_status()
        found = r.json().get("iceServers")
    entries = found if isinstance(found, list) else [found] if isinstance(found, dict) else []
    out: list[dict[str, Any]] = []
    for e in entries:
        urls = e.get("urls")
        urls = [urls] if isinstance(urls, str) else list(urls or [])
        # Port 53 is blocked by many networks and browsers; the others cover them.
        urls = [u for u in urls if ":53?" not in u and not u.endswith(":53")]
        if not urls:
            continue
        entry: dict[str, Any] = {"urls": urls}
        if e.get("username"):
            entry["username"] = e["username"]
            entry["credential"] = e.get("credential", "")
        out.append(entry)
    return out
