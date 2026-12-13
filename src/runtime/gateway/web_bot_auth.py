"""The bots' signed key list, made by the runtime itself.

Every computer signs with one Ed25519 key whose seed the runtime derives from its own
secret (`computers.signing_seed`). The runtime can therefore publish the key list
without asking a computer for it. That matters because computers sleep when idle: a
site (Cloudflare) refreshing the list must get it while every computer is stopped, and
a public address must not cost a Docker call per request.

The format is `runtime.computer.webbotauth.Signer.directory`'s, byte for byte. The
runtime may not import the computer (.importlinter), so the two are kept equal by
test_web_bot_auth.py instead.
"""

from __future__ import annotations

import base64
import hashlib
import json
import secrets
import time
from urllib.parse import urlsplit

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

DIRECTORY_TAG = "http-message-signatures-directory"
DIRECTORY_TYPE = "application/http-message-signatures-directory+json"
DIRECTORY_TTL_S = 300
LABEL = "sig1"
_DEFAULT_PORTS = {"http": 80, "https": 443}


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _authority(url: str) -> str | None:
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


def signed_directory(
    seed_hex: str, agent: str, *, now: float | None = None, nonce: str | None = None
) -> tuple[bytes, dict[str, str]]:
    """The key list for the key with this hex seed, published as `agent` (https://),
    and the headers that sign it over `("@authority";req)`."""
    if not agent.startswith("https://"):
        raise ValueError("the signature agent must be an https:// address")
    key = Ed25519PrivateKey.from_private_bytes(bytes.fromhex(seed_hex)[:32])
    raw = key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    jwk = {"kty": "OKP", "crv": "Ed25519", "x": _b64url(raw)}
    canonical = json.dumps({"crv": "Ed25519", "kty": "OKP", "x": jwk["x"]}, separators=(",", ":"))
    keyid = _b64url(hashlib.sha256(canonical.encode()).digest())
    created = int(time.time() if now is None else now)
    nonce = nonce or base64.b64encode(secrets.token_bytes(64)).decode("ascii")
    params = (
        f'("@authority";req);created={created};keyid="{keyid}";alg="ed25519";'
        f'expires={created + DIRECTORY_TTL_S};nonce="{nonce}";tag="{DIRECTORY_TAG}"'
    )
    base = f'"@authority";req: {_authority(agent.rstrip("/"))}\n"@signature-params": {params}'
    signature = base64.b64encode(key.sign(base.encode())).decode("ascii")
    return json.dumps({"keys": [jwk]}).encode(), {
        "content-type": DIRECTORY_TYPE,
        "cache-control": f"max-age={DIRECTORY_TTL_S}",
        "signature-input": f"{LABEL}={params}",
        "signature": f"{LABEL}=:{signature}:",
    }
