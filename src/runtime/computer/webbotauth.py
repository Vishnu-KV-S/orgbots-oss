"""Web Bot Auth — the bots' browser says who it is, with a signature on every request.

Cloudflare (and any site that reads the standard) can tell a signed agent from an
anonymous bot: each request carries `Signature-Agent` (where this agent's keys are
published), and an HTTP message signature (RFC 9421) over the request's authority and
that header, made with an Ed25519 key. The operator registers the key list's address
with Cloudflare once (README); sites that allow signed agents then let the bots in
instead of challenging them. Nothing here hides that the browser is automated — the
point is the opposite.

The formats are Cloudflare's (developers.cloudflare.com/bots/reference/bot-verification/
web-bot-auth): `Signature-Agent` is a quoted string, not the later drafts' dictionary;
the covered components are `("@authority" "signature-agent")` with no parameters; the
signature's parameters are `created`, `keyid` (the key's JWK thumbprint, RFC 8037),
`alg`, `expires`, `nonce` and `tag="web-bot-auth"`. The key list is a JWK set served
as `application/http-message-signatures-directory+json`, itself signed over
`("@authority";req)` with `tag="http-message-signatures-directory"`.

The private key never leaves the computer: it is made on first use beside the browser
profiles, and the runtime asks the computer for the signed key list it publishes.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
import time
from pathlib import Path
from urllib.parse import urlsplit

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

REQUEST_TAG = "web-bot-auth"
DIRECTORY_TAG = "http-message-signatures-directory"
DIRECTORY_TYPE = "application/http-message-signatures-directory+json"
DIRECTORY_PATH = "/.well-known/http-message-signatures-directory"
REQUEST_TTL_S = 60
"""How long a request's signature holds — "a minute is often sufficient" (Cloudflare)."""
DIRECTORY_TTL_S = 300
LABEL = "sig1"
_DEFAULT_PORTS = {"http": 80, "https": 443}


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def authority(url: str) -> str | None:
    """`@authority` (RFC 9421 §2.2.3): the host, lowercased, with the port only when it
    is not the scheme's own. None for a URL that is not http(s) — nothing to sign."""
    parts = urlsplit(url)
    if parts.scheme not in _DEFAULT_PORTS or not parts.hostname:
        return None
    host = parts.hostname.lower()
    if ":" in host:
        host = f"[{host}]"
    port = parts.port
    if port is not None and port != _DEFAULT_PORTS[parts.scheme]:
        return f"{host}:{port}"
    return host


class Signer:
    def __init__(self, key: Ed25519PrivateKey, agent: str) -> None:
        if not agent.startswith("https://"):
            raise ValueError("the signature agent must be an https:// address")
        self._key = key
        self.agent = agent.rstrip("/")
        raw = key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        self.jwk = {"kty": "OKP", "crv": "Ed25519", "x": b64url(raw)}
        canonical = json.dumps(
            {"crv": "Ed25519", "kty": "OKP", "x": self.jwk["x"]}, separators=(",", ":")
        )
        self.keyid = b64url(hashlib.sha256(canonical.encode()).digest())
        """The JWK SHA-256 thumbprint (RFC 7638, RFC 8037 §A.3)."""

    @classmethod
    def from_seed(cls, seed: bytes, agent: str) -> Signer:
        """The key whose 32-byte seed is given."""
        if len(seed) < 32:
            raise ValueError("an Ed25519 seed is 32 bytes")
        return cls(Ed25519PrivateKey.from_private_bytes(seed[:32]), agent)

    @classmethod
    def from_file(cls, path: Path, agent: str) -> Signer:
        """The key at `path` (its 32-byte seed), made there first if there is none."""
        if not path.exists():
            path.parent.mkdir(parents=True, exist_ok=True)
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "wb") as out:
                out.write(secrets.token_bytes(32))
        return cls(Ed25519PrivateKey.from_private_bytes(path.read_bytes()[:32]), agent)

    def _sign(self, base: str) -> str:
        return base64.b64encode(self._key.sign(base.encode())).decode("ascii")

    def _params(self, components: str, tag: str, created: int, ttl: int, nonce: str) -> str:
        return (
            f'({components});created={created};keyid="{self.keyid}";alg="ed25519";'
            f'expires={created + ttl};nonce="{nonce}";tag="{tag}"'
        )

    def request_headers(
        self, url: str, *, now: float | None = None, nonce: str | None = None
    ) -> dict[str, str]:
        """The three headers for a request to `url`; none for one that is not http(s)."""
        where = authority(url)
        if where is None:
            return {}
        agent = f'"{self.agent}"'
        params = self._params(
            '"@authority" "signature-agent"',
            REQUEST_TAG,
            int(time.time() if now is None else now),
            REQUEST_TTL_S,
            nonce or base64.b64encode(secrets.token_bytes(64)).decode("ascii"),
        )
        base = f'"@authority": {where}\n"signature-agent": {agent}\n"@signature-params": {params}'
        return {
            "signature-agent": agent,
            "signature-input": f"{LABEL}={params}",
            "signature": f"{LABEL}=:{self._sign(base)}:",
        }

    def directory(
        self, *, now: float | None = None, nonce: str | None = None
    ) -> tuple[bytes, dict[str, str]]:
        """The key list this agent publishes at `DIRECTORY_PATH`, and its headers — the
        response signed over `("@authority";req)`, the agent's own host."""
        body = json.dumps({"keys": [self.jwk]}).encode()
        params = self._params(
            '"@authority";req',
            DIRECTORY_TAG,
            int(time.time() if now is None else now),
            DIRECTORY_TTL_S,
            nonce or base64.b64encode(secrets.token_bytes(64)).decode("ascii"),
        )
        where = authority(self.agent)
        base = f'"@authority";req: {where}\n"@signature-params": {params}'
        return body, {
            "content-type": DIRECTORY_TYPE,
            "cache-control": f"max-age={DIRECTORY_TTL_S}",
            "signature-input": f"{LABEL}={params}",
            "signature": f"{LABEL}=:{self._sign(base)}:",
        }
