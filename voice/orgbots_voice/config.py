"""The voice service's settings, all from the environment (`ORGBOTS_VOICE_*`)."""

from __future__ import annotations

import os
from dataclasses import dataclass, field


def _env(name: str, default: str = "") -> str:
    return os.environ.get(f"ORGBOTS_VOICE_{name}", default).strip()


@dataclass(frozen=True)
class Settings:
    host: str = field(default_factory=lambda: _env("HOST", "127.0.0.1"))
    port: int = field(default_factory=lambda: int(_env("PORT", "3200")))

    api_url: str = field(default_factory=lambda: _env("API_URL", "http://127.0.0.1:8000/v1").rstrip("/"))
    """Orgbots' API as the voice service reaches it: the bot is talked to there, with the
    caller's own session, exactly as the chat does."""

    secret: str = field(default_factory=lambda: _env("SECRET"))
    """Shared with Orgbots (`RUNTIME_VOICE_SECRET`): only Orgbots may start a call here."""

    models_dir: str = field(
        default_factory=lambda: _env("MODELS", os.path.expanduser("~/.cache/orgbots-voice"))
    )
    kokoro_precision: str = field(default_factory=lambda: _env("KOKORO_PRECISION"))

    max_calls: int = field(default_factory=lambda: int(_env("MAX_CALLS", "8")))

    stun_urls: str = field(default_factory=lambda: _env("STUN_URLS", "stun:stun.cloudflare.com:3478"))
    """Comma-separated; empty for none."""

    turn_urls: str = field(default_factory=lambda: _env("TURN_URLS"))
    """A TURN server of our own (coturn), comma-separated `turn:`/`turns:` URLs, used
    with `turn_secret` (coturn's `static-auth-secret`)."""
    turn_secret: str = field(default_factory=lambda: _env("TURN_SECRET"))

    cf_turn_key_id: str = field(default_factory=lambda: _env("CF_TURN_KEY_ID"))
    """Cloudflare's TURN service instead: a TURN key's id and API token. It needs no
    port opened on this server at all, since both ends reach Cloudflare."""
    cf_turn_token: str = field(default_factory=lambda: _env("CF_TURN_TOKEN"))

    public_ip: str = field(default_factory=lambda: _env("PUBLIC_IP"))
    """This server's public address, when it has one and UDP reaches it: offered to the
    phone as a direct path (with `udp_ports` open), before any relay."""
    udp_ports: str = field(default_factory=lambda: _env("UDP_PORTS"))
    """`low-high`, the UDP range calls' media may use (open it in the firewall)."""
