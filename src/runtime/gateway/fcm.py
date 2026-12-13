"""Firebase Cloud Messaging — pushes to the phone app.

Browsers subscribe with Web Push (`gateway.push`); the iOS and Android app can't, so it
registers its Firebase token instead, kept in `push_subscriptions` as an `fcm:<token>`
endpoint. Firebase delivers to Android itself and to iPhones through APNs (the APNs key
is uploaded to the Firebase project once, not held here).

**Off unless configured**: `RUNTIME_FCM_CREDENTIALS` is a Firebase service account's
JSON (the file's path or its contents). Its private key signs a short-lived JWT that is
traded at Google for an access token (`firebase.messaging` scope only), cached until
shortly before it expires. The key is read from the environment, like the runtime's
other deployment secrets, and never logged.

Firebase answers a token the app no longer holds (uninstalled, or the app forgot it) with
404 `UNREGISTERED` or 400 `INVALID_ARGUMENT`; that device is `gone` and is unsubscribed.
"""

from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any

import httpx
import jwt

from runtime.observability.logging import get_logger

PREFIX = "fcm:"
"""How a phone's token is stored as a subscription endpoint."""

SCOPE = "https://www.googleapis.com/auth/firebase.messaging"

# How each kind of note is shown on an iPhone: its category (the app's buttons for it —
# reply, approve or deny, open), how much it may interrupt (a card waiting on the person
# breaks through a Focus that allows time-sensitive notes), and its weight in the
# notification summary.
APNS_STYLE: dict[str, tuple[str, str, float]] = {
    "approval": ("ORGBOTS_APPROVAL", "time-sensitive", 1.0),
    "sign_in": ("ORGBOTS_OPEN", "time-sensitive", 0.9),
    "question": ("ORGBOTS_REPLY", "time-sensitive", 0.8),
    "event": ("ORGBOTS_OPEN", "time-sensitive", 0.7),
    "task": ("ORGBOTS_OPEN", "active", 0.6),
    "reply": ("ORGBOTS_REPLY", "active", 0.5),
    "announcement": ("ORGBOTS_OPEN", "active", 0.6),
}

log = get_logger("gateway.fcm")


def apns_aps(
    kind: str, tag: str, badge: int | None = None, *, quiet: bool = False
) -> dict[str, Any]:
    """The `aps` for a note of this kind. `mutable-content` lets the app's notification
    service put the agent's face on it before it shows; `badge` is how many agents wait
    on the person. A `quiet` one goes straight to Notification Centre: no sound, no
    banner, no lighting up the screen (Apple's passive level)."""
    category, level, relevance = APNS_STYLE.get(kind, ("ORGBOTS_OPEN", "active", 0.4))
    if quiet:
        level = "passive"
    aps: dict[str, Any] = {
        "thread-id": tag,
        "category": category,
        "interruption-level": level,
        "relevance-score": relevance,
        "mutable-content": 1,
    }
    if not quiet:
        aps["sound"] = "default"
    if badge is not None:
        aps["badge"] = badge
    return aps


LIVE_ATTRIBUTES = "NeedsYouAttributes"
"""The app's Live Activity type (`Shared/NeedsYouActivity.swift`), named in a start."""

APPLE_EPOCH = 978_307_200
"""2001-01-01 in Unix time: a Live Activity's dates decode as seconds since then."""


def apple_time(unix: float) -> float:
    return unix - APPLE_EPOCH


SEND_URL = "https://fcm.googleapis.com/v1/projects/{project}/messages:send"


def load_credentials(value: str) -> dict[str, Any] | None:
    """The service account, from its JSON or a path to it; None when unset or unusable."""
    value = value.strip()
    if not value:
        return None
    try:
        text = value if value.startswith("{") else Path(value).expanduser().read_text()
        account = json.loads(text)
    except (OSError, ValueError):
        return None
    needed = ("project_id", "client_email", "private_key", "token_uri")
    if not isinstance(account, dict) or not all(account.get(k) for k in needed):
        return None
    return account


class FcmSender:
    def __init__(
        self, credentials: str, *, transport: httpx.AsyncBaseTransport | None = None
    ) -> None:
        self._account = load_credentials(credentials)
        self._transport = transport
        self._token: str | None = None
        self._expires = 0.0
        self._http: httpx.AsyncClient | None = None

    @property
    def configured(self) -> bool:
        return self._account is not None

    async def _access_token(self, http: httpx.AsyncClient) -> str:
        if self._token and time.time() < self._expires - 60:
            return self._token
        account = self._account
        assert account is not None
        now = int(time.time())
        assertion = jwt.encode(
            {
                "iss": account["client_email"],
                "scope": SCOPE,
                "aud": account["token_uri"],
                "iat": now,
                "exp": now + 3600,
            },
            account["private_key"],
            algorithm="RS256",
        )
        response = await http.post(
            account["token_uri"],
            data={
                "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
                "assertion": assertion,
            },
        )
        response.raise_for_status()
        body = response.json()
        self._token = str(body["access_token"])
        self._expires = now + float(body.get("expires_in", 3600))
        return self._token

    async def send(self, endpoint: str, payload: dict[str, Any]) -> str:
        """`ok`, `gone` (the token should be dropped) or `failed`."""
        if self._account is None:
            return _no_key()
        if not endpoint.startswith(PREFIX):
            return "failed"
        tag = str(payload.get("tag") or payload.get("kind") or "orgbots")
        message = {
            "token": endpoint.removeprefix(PREFIX),
            "notification": {"title": payload.get("title", ""), "body": payload.get("body", "")},
            # Data values must be strings. The app opens `url` when the person taps it.
            "data": {k: str(v) for k, v in payload.items() if v is not None},
            # One notification per bot: a newer one replaces the older on the lock screen.
            "android": {
                "priority": "normal" if payload.get("quiet") else "high",
                "notification": {"tag": tag},
            },
            "apns": {
                "headers": {"apns-collapse-id": tag[:64]},
                "payload": {
                    "aps": apns_aps(
                        # A reply in a group is answered in the group: Open, not Reply
                        # (which writes to the agent's own chat).
                        "group"
                        if "group=" in str(payload.get("url") or "")
                        else str(payload.get("kind") or ""),
                        tag,
                        int(payload["badge"]) if payload.get("badge") is not None else None,
                        quiet=bool(payload.get("quiet")),
                    )
                },
            },
        }
        return await self._post(message)

    async def live(
        self,
        endpoint: str,
        token: str,
        event: str,
        *,
        state: dict[str, Any] | None = None,
        attributes: dict[str, Any] | None = None,
        alert: dict[str, str] | None = None,
    ) -> str:
        """A Live Activity pushed through Firebase: `start` (with the phone's push-to-start
        token and the activity's `attributes`), `update` or `end` (with that activity's
        token). `ok`, `gone` (the token or the phone is no longer valid) or `failed`."""
        if self._account is None:
            return _no_key()
        if not endpoint.startswith(PREFIX):
            return "failed"
        now = time.time()
        aps: dict[str, Any] = {"timestamp": int(now), "event": event}
        if state is not None:
            aps["content-state"] = state
        if event == "start":
            aps["attributes-type"] = LIVE_ATTRIBUTES
            aps["attributes"] = attributes or {}
        if event == "end":
            # Gone from the Lock Screen shortly after: long enough to see it is done.
            aps["dismissal-date"] = int(now) + 15
        if alert is not None:
            aps["alert"] = alert
            aps["sound"] = "default"
        message = {
            "token": endpoint.removeprefix(PREFIX),
            "apns": {
                "live_activity_token": token,
                # Start and end can't wait; an update in between may, to stay within
                # Apple's budget for Live Activity pushes.
                "headers": {"apns-priority": "10" if event != "update" or alert else "5"},
                "payload": {"aps": aps},
            },
        }
        return await self._post(message)

    async def _post(self, message: dict[str, Any]) -> str:
        if self._account is None:
            return _no_key()
        # One connection for every phone a note goes to, not a handshake each.
        if self._http is None:
            self._http = httpx.AsyncClient(transport=self._transport, timeout=15)
        try:
            token = await self._access_token(self._http)
            response = await self._http.post(
                SEND_URL.format(project=self._account["project_id"]),
                json={"message": message},
                headers={"authorization": f"Bearer {token}"},
            )
        # A bad key or an odd answer from Google fails this device, not the notifier's
        # whole round: the browsers and other phones still get the note.
        except (httpx.HTTPError, jwt.PyJWTError, ValueError, KeyError, TypeError) as exc:
            log.warning("fcm.send_error", error=type(exc).__name__, detail=str(exc)[:200])
            return "failed"
        if response.status_code == 200:
            return "ok"
        # Only a token Firebase says is unknown is dropped; a 404 for a wrong project
        # would otherwise unsubscribe every phone.
        if "UNREGISTERED" in response.text or (
            response.status_code == 400 and "registration token" in response.text.lower()
        ):
            return "gone"
        # Firebase's reason (never the device's token), e.g. THIRD_PARTY_AUTH_ERROR when
        # the Apple key is missing from the Firebase project.
        log.warning("fcm.rejected", status=response.status_code, **_reason(response))
        return "failed"


def _no_key() -> str:
    """Said aloud: a process without the Firebase key otherwise fails every phone in
    silence (the phone's failures count up, nothing in the logs)."""
    log.warning("fcm.no_credentials", hint="Firebase service account not set")
    return "failed"


def _reason(response: httpx.Response) -> dict[str, str]:
    """The error status, code and message from a Firebase error answer, if it has them."""
    try:
        error = response.json().get("error") or {}
    except ValueError:
        return {"detail": response.text[:200]}
    codes = [
        str(d.get("errorCode"))
        for d in error.get("details") or []
        if isinstance(d, dict) and d.get("errorCode")
    ]
    return {
        "reason": str(error.get("status") or ""),
        "code": ",".join(codes),
        "detail": str(error.get("message") or "")[:200],
    }
