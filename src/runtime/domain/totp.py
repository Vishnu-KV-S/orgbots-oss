"""Two-step sign-in with an authenticator app: time-based one-time codes (RFC 6238).

A member who turns it on scans a secret into an authenticator app (Google
Authenticator, 1Password, Authy, …). From then on every sign-in — a link, single
sign-on, Google or GitHub, the phone app — stops one step short of a session and asks
for the 6-digit code the app shows. The secret is sealed with the credential cipher
(`runtime.runtime.members`), never shown again after it is set up.

The codes are HMAC-SHA1 over the 30-second step since the epoch, as every authenticator
app computes them. One step either side is accepted, for a phone's clock a little off,
and a step once used is not accepted again (`step > last_step`), so a code read over a
shoulder or out of a log is spent.

**Recovery codes** are for a lost phone: ten, each good once, kept only as hashes.

Pure: no I/O.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import secrets
import struct
from urllib.parse import quote, urlencode

STEP_SECONDS = 30
DIGITS = 6
WINDOW = 1
"""Steps either side of now that count: a phone's clock may be off by up to ~30s."""
SECRET_BYTES = 20
"""160 bits, RFC 4226's recommendation for HMAC-SHA1."""
RECOVERY_CODES = 10

MAX_FAILURES = 5
"""Wrong codes in a row before the second step locks for `LOCK_MINUTES` — counted per
member across every sign-in, so starting another one does not buy more guesses."""
LOCK_MINUTES = 15
CHALLENGE_MINUTES = 10
"""How long a sign-in waits for its code."""


def new_secret() -> str:
    """A fresh secret, in the base32 an authenticator app takes."""
    return base64.b32encode(secrets.token_bytes(SECRET_BYTES)).decode().rstrip("=")


def _key(secret: str) -> bytes:
    padded = secret.upper() + "=" * (-len(secret) % 8)
    return base64.b32decode(padded)


def code_at(secret: str, step: int) -> str:
    digest = hmac.new(_key(secret), struct.pack(">Q", step), hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    number = struct.unpack(">I", digest[offset : offset + 4])[0] & 0x7FFFFFFF
    return str(number % 10**DIGITS).zfill(DIGITS)


def step_of(now: float) -> int:
    return int(now // STEP_SECONDS)


def clean_code(code: str) -> str:
    """What a person typed, without the spaces and dashes apps and people put in."""
    return "".join(c for c in code if not c.isspace() and c != "-")


def matching_step(secret: str, code: str, *, now: float, last_step: int | None) -> int | None:
    """The step `code` is good for, or None: one of now's ±`WINDOW`, newer than the last
    one used. Compared in constant time."""
    code = clean_code(code)
    if len(code) != DIGITS or not code.isdigit():
        return None
    current = step_of(now)
    found = None
    for step in range(current - WINDOW, current + WINDOW + 1):
        if hmac.compare_digest(code_at(secret, step), code) and found is None:
            found = step
    if found is None or (last_step is not None and found <= last_step):
        return None
    return found


def otpauth_uri(secret: str, *, account: str, issuer: str) -> str:
    """The `otpauth://` link an authenticator app reads from the QR code."""
    label = quote(f"{issuer}:{account}", safe="@:")
    query = urlencode(
        {
            "secret": secret,
            "issuer": issuer,
            "algorithm": "SHA1",
            "digits": DIGITS,
            "period": STEP_SECONDS,
        }
    )
    return f"otpauth://totp/{label}?{query}"


def new_recovery_codes() -> list[str]:
    """Ten codes like `k7qp-3xmw-h2ra`: 60 bits each, easy to copy by hand."""
    alphabet = "abcdefghjkmnpqrstuvwxyz23456789"
    out = []
    for _ in range(RECOVERY_CODES):
        raw = "".join(secrets.choice(alphabet) for _ in range(12))
        out.append(f"{raw[:4]}-{raw[4:8]}-{raw[8:]}")
    return out


def recovery_hash(code: str) -> bytes:
    return hashlib.sha256(clean_code(code).lower().encode()).digest()


def looks_like_recovery_code(code: str) -> bool:
    return len(clean_code(code)) == 12
