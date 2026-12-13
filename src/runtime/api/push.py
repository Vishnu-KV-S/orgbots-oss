"""`/v1/push` — devices that want to hear when a bot needs the person.

The installed app (or any browser where the person turned push on) asks for the
server's VAPID public key, subscribes at its push service with it, and posts the
subscription here. The iOS and Android app posts its Firebase token to `native` instead,
when the server has Firebase credentials (`native` in the key's answer says so). From
then on the worker's notifier pushes to it (`runtime.runtime.notifier`). `test` puts one
notification in the outbox, so a person can see it arrive.

The iPhone app also posts its Live Activity tokens to `live` (Apple's push-to-start token,
and each running activity's), so urgent notes can show as a Live Activity, and keeps
which agents the person muted in `mutes` (migration 080).
"""

from __future__ import annotations

import uuid
from typing import Any, Literal
from urllib.parse import urlparse

from fastapi import APIRouter, HTTPException, Request, status
from pydantic import BaseModel, Field, field_validator

from runtime.api.bots import _bot_or_404, _organization, _settings, _uow
from runtime.api.identity import current_member
from runtime.gateway.fcm import PREFIX as FCM_PREFIX
from runtime.gateway.push import PushSender
from runtime.gateway.vault import VaultUnavailableError

router = APIRouter(prefix="/v1/push", tags=["push"])

PUSH_SERVICES = (
    "fcm.googleapis.com",
    "updates.push.services.mozilla.com",
    "push.apple.com",
    "notify.windows.com",
)
"""The push services browsers subscribe at. The worker POSTs to a subscription's endpoint,
so one that could be any https:// address would be a request to anywhere we chose to let
a member name."""


def push_service(endpoint: str) -> bool:
    host = (urlparse(endpoint).hostname or "").lower()
    return any(host == s or host.endswith("." + s) for s in PUSH_SERVICES)


def _sender(request: Request) -> PushSender:
    sender = getattr(request.app.state, "push", None)
    if sender is None:
        sender = PushSender(_uow(request), _settings(request))
        request.app.state.push = sender
    return sender


class Keys(BaseModel):
    p256dh: str = Field(min_length=10, max_length=200)
    auth: str = Field(min_length=8, max_length=100)


class Subscription(BaseModel):
    endpoint: str = Field(min_length=10, max_length=1_000, pattern="^https://")
    keys: Keys
    device: str = Field(default="", max_length=300)
    """The browser's own user agent. The request's is the UI proxy's, not the device's."""

    @field_validator("endpoint")
    @classmethod
    def _known_service(cls, value: str) -> str:
        if not push_service(value):
            raise ValueError("not a push service's address")
        return value


class NativeDevice(BaseModel):
    token: str = Field(min_length=20, max_length=4_096, pattern=r"^[A-Za-z0-9_:\-.]+$")
    """The app's Firebase registration token."""
    platform: str = Field(pattern="^(ios|android)$")
    device: str = Field(default="", max_length=300)


class LiveTokens(BaseModel):
    token: str = Field(min_length=20, max_length=4_096, pattern=r"^[A-Za-z0-9_:\-.]+$")
    """The phone's Firebase token: which registered device these are for."""
    start_token: str | None = Field(default=None, max_length=400, pattern="^[0-9a-f]+$")
    """Apple's push-to-start token, so the server can begin a Live Activity."""
    bot_id: uuid.UUID | None = None
    purpose: str = Field(default="needs_you", pattern="^(needs_you|working)$")
    activity_token: str | None = Field(default=None, max_length=400, pattern="^[0-9a-f]+$")
    """A running Live Activity's token, to update and end it; names its `bot_id`."""


class Mute(BaseModel):
    muted: bool


class Promotions(BaseModel):
    token: str = Field(min_length=20, max_length=4_096, pattern=r"^[A-Za-z0-9_:\-.]+$")
    """The phone's Firebase token: which registered device this is for."""
    on: bool


class Unsubscribe(BaseModel):
    endpoint: str = Field(min_length=10, max_length=1_000)


@router.get("")
async def push_key(request: Request) -> dict[str, Any]:
    await _organization(request)
    sender = _sender(request)
    try:
        key: str | None = await sender.public_key()
    except VaultUnavailableError as exc:
        # A phone needs no VAPID key: it can still turn notifications on.
        if not sender.fcm.configured:
            raise HTTPException(status_code=503, detail=str(exc).splitlines()[0]) from exc
        key = None
    return {"public_key": key, "native": sender.fcm.configured}


@router.post("/subscribe", status_code=status.HTTP_201_CREATED)
async def subscribe(body: Subscription, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request).transaction() as uow:
        await uow.push.subscribe(
            org,
            body.endpoint,
            body.keys.p256dh,
            body.keys.auth,
            body.device or request.headers.get("user-agent", ""),
            member_id=member.id if member else None,
        )
    return {"subscribed": True}


@router.post("/native", status_code=status.HTTP_201_CREATED)
async def register_native(body: NativeDevice, request: Request) -> dict[str, Any]:
    """The phone app's device. Its endpoint is the token itself, never an address the
    worker would POST to, so it needs no allow-list; the Web Push key columns say what
    it is instead."""
    org = await _organization(request)
    if not _sender(request).fcm.configured:
        raise HTTPException(
            status_code=503,
            detail="This server isn't set up to notify phones (RUNTIME_FCM_CREDENTIALS)",
        )
    member = await current_member(request)
    async with _uow(request).transaction() as uow:
        await uow.push.subscribe(
            org,
            FCM_PREFIX + body.token,
            "native",
            body.platform,
            body.device or body.platform,
            member_id=member.id if member else None,
        )
    return {"subscribed": True}


@router.post("/unsubscribe")
async def unsubscribe(body: Unsubscribe, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request).transaction() as uow:
        await uow.push.unsubscribe(org, body.endpoint, member_id=member.id if member else None)
    return {"subscribed": False}


@router.post("/test", status_code=status.HTTP_202_ACCEPTED)
async def test_push(request: Request) -> dict[str, Any]:
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request).transaction() as uow:
        await uow.push.notify(
            uuid.uuid4(),
            org,
            bot_id=None,
            kind="test",
            title="Notifications are on",
            body="Your bots will tell you here when they reply or need you.",
            url="/",
            member_id=member.id if member else None,
        )
    return {"queued": True}


@router.post("/live")
async def live_tokens(body: LiveTokens, request: Request) -> dict[str, Any]:
    """The phone's Live Activity tokens. Only for the caller's own registered phone, and
    an activity only for an agent they can see."""
    org = await _organization(request)
    member = await current_member(request)
    if body.activity_token and body.bot_id is None:
        raise HTTPException(status_code=422, detail="an activity names its agent")
    if body.bot_id is not None:
        await _bot_or_404(request, body.bot_id)
    async with _uow(request).transaction() as uow:
        device = await uow.push.by_endpoint(org, FCM_PREFIX + body.token)
        if device is None or (member is not None and device.member_id != member.id):
            raise HTTPException(status_code=404, detail="this phone isn't registered")
        if body.start_token:
            await uow.push.save_live_token(device.id, "start", body.start_token)
        if body.activity_token and body.bot_id is not None:
            await uow.push.save_live_token(
                device.id, "activity", body.activity_token, bot_id=body.bot_id, purpose=body.purpose
            )
    return {"saved": True}


@router.get("/mutes")
async def mutes(request: Request) -> dict[str, Any]:
    """The agents the caller muted: no pushes from them."""
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request)() as uow:
        found = await uow.push.muted(org, member.id if member else None)
    return {"muted": [str(b) for b in found]}


@router.put("/mutes/{bot_id}")
async def set_mute(bot_id: uuid.UUID, body: Mute, request: Request) -> dict[str, Any]:
    """Mute an agent's pushes for the caller (or hear them again). Its conversation keeps
    everything; only the phone and browser stay quiet."""
    await _bot_or_404(request, bot_id)
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request).transaction() as uow:
        await uow.push.mute(org, member.id if member else None, bot_id, body.muted)
    return {"bot_id": str(bot_id), "muted": body.muted}


class Level(BaseModel):
    token: str = Field(min_length=20, max_length=4_096, pattern=r"^[A-Za-z0-9_:\-.]+$")
    """The phone's Firebase token: which registered device this is for."""
    level: Literal["all", "waiting", "needed"]
    """all: every reply and need; waiting: replies ring only when the person is waiting
    on that agent; needed: only approvals, sign-ins and questions."""


@router.put("/level")
async def set_level(body: Level, request: Request) -> dict[str, Any]:
    """How much this phone hears (the app's notification settings)."""
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request).transaction() as uow:
        device = await uow.push.by_endpoint(org, FCM_PREFIX + body.token)
        if device is None or (member is not None and device.member_id != member.id):
            raise HTTPException(status_code=404, detail="this phone isn't registered")
        await uow.push.set_level(device.id, body.level)
    return {"level": body.level}


@router.put("/promotions")
async def set_promotions(body: Promotions, request: Request) -> dict[str, Any]:
    """This phone's opt-in to announcements and offers: promotional broadcasts reach only
    devices that turned it on (off until the person does)."""
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request).transaction() as uow:
        device = await uow.push.by_endpoint(org, FCM_PREFIX + body.token)
        if device is None or (member is not None and device.member_id != member.id):
            raise HTTPException(status_code=404, detail="this phone isn't registered")
        await uow.push.set_promotions(device.id, body.on)
    return {"promotions": body.on}
