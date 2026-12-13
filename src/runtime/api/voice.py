"""Realtime voice calls with a bot, through the voice service (`voice/`, on the GPU).

The phone (or a browser) opens a WebRTC call with the voice service, but never talks
to it directly: the service listens on the server's loopback address only. Its offer
comes here, where the caller is checked like any other request to the bot, and is
passed on with the caller's session; the answer goes back the same way. Then the
audio flows between the phone and the voice service (through a TURN relay when they
can't reach each other).

The voice service talks to the bot through this API with that same session: a call
turn is `POST /bots/{id}/messages` with `voice: true`, the reply is read from the draft
stream and the conversation. So the bot answers exactly as in the chat, with the model
chosen for it there, and what one caller may not do in the chat they may not do by
voice.

Without `RUNTIME_VOICE_URL` there is no server voice: `GET /voice` says so and the
apps use the phone's own speech, as before.
"""

from __future__ import annotations

import hashlib
from typing import Any
from uuid import UUID

import httpx
from fastapi import APIRouter, HTTPException, Query, Request
from pydantic import BaseModel, Field

from runtime.api.bots import ORG_HEADER, _bot_or_404, _settings
from runtime.domain.members import SESSION_COOKIE

router = APIRouter(prefix="/v1/bots", tags=["voice"])

TIMEOUT = httpx.Timeout(20.0)


class OfferBody(BaseModel):
    sdp: str = Field(min_length=1, max_length=64_000)
    type: str = Field(pattern="^(offer|answer)$")
    pc_id: str | None = Field(default=None, max_length=200)
    restart_pc: bool | None = None
    request_data: dict[str, Any] | None = None
    """The call's choices: `voice` (a Kokoro voice id) and `style` (natural, or a robot)."""


class CandidatesBody(BaseModel):
    pc_id: str = Field(min_length=1, max_length=200)
    candidates: list[dict[str, Any]] = Field(default_factory=list, max_length=64)


def _service(request: Request) -> tuple[str, dict[str, str]]:
    settings = _settings(request)
    if not settings.voice_url:
        raise HTTPException(status_code=404, detail="Voice calls aren't set up on this server.")
    return settings.voice_url.rstrip("/"), {"X-Voice-Secret": settings.voice_secret}


def _caller_headers(request: Request) -> dict[str, str]:
    """What the voice service needs to be this caller towards this API, and no more:
    the session cookie alone, not the browser's other cookies."""
    out: dict[str, str] = {}
    token = request.cookies.get(SESSION_COOKIE)
    if token:
        out["cookie"] = f"{SESSION_COOKIE}={token}"
    for name in ("authorization", "x-timezone", ORG_HEADER.lower()):
        value = request.headers.get(name)
        if value:
            out[name] = value
    return out


def _owner(request: Request, bot_id: UUID) -> str:
    """Who a call belongs to, without saying who: the caller's session and the bot,
    hashed with the voice secret. The voice service lets only the same owner add
    candidates to a call or renegotiate it."""
    who = request.cookies.get(SESSION_COOKIE) or request.headers.get("authorization") or ""
    if not who:
        who = request.headers.get(ORG_HEADER) or "anonymous"
    secret = _settings(request).voice_secret
    return hashlib.sha256(f"{secret}\n{who}\n{bot_id}".encode()).hexdigest()


async def _call(
    method: str, url: str, headers: dict[str, str], body: dict[str, Any] | None = None
) -> Any:
    try:
        async with httpx.AsyncClient(timeout=TIMEOUT) as http:
            r = await http.request(method, url, headers=headers, json=body)
    except httpx.HTTPError as exc:
        raise HTTPException(status_code=503, detail="The voice service isn't answering.") from exc
    if r.status_code >= 400:
        try:
            detail = r.json().get("detail")
        except ValueError:
            detail = None
        status = r.status_code if r.status_code in (422, 503) else 502
        raise HTTPException(
            status_code=status, detail=detail or "The voice service refused the call."
        )
    return r.json()


@router.get("/{bot_id}/voice")
async def voice(bot_id: UUID, request: Request) -> dict[str, Any]:
    """Whether calls go through the server, and with which voices and relays. With no
    voice service, or one still loading its models, `available` is false."""
    await _bot_or_404(request, bot_id)
    settings = _settings(request)
    if not settings.voice_url:
        return {"available": False, "reason": "not_configured"}
    url, headers = _service(request)
    try:
        found = await _call("GET", f"{url}/voices", headers)
    except HTTPException:
        return {"available": False, "reason": "unreachable"}
    return {
        "available": bool(found.get("ready")),
        "reason": None if found.get("ready") else "starting",
        "voices": found.get("voices", []),
        "default_voice": found.get("default_voice"),
        "styles": found.get("styles", []),
        "default_style": found.get("default_style"),
        "ice_servers": found.get("ice_servers", []),
    }


@router.post("/{bot_id}/voice/offer")
async def offer(
    bot_id: UUID,
    body: OfferBody,
    request: Request,
    voice: str | None = Query(default=None, max_length=40),
    style: str | None = Query(default=None, max_length=20),
) -> dict[str, Any]:
    """A WebRTC offer for a call with the bot (Pipecat's SmallWebRTC signalling): the
    answer, and the call's `pc_id` for the candidates and renegotiations that follow.
    The call's voice and style come in `request_data`, or in the query (Pipecat's
    iOS client sends the offer alone)."""
    bot = await _bot_or_404(request, bot_id)
    url, headers = _service(request)
    asked = body.request_data or {}
    data = {
        "bot_id": str(bot.id),
        "headers": _caller_headers(request),
        "voice": asked.get("voice", voice),
        "style": asked.get("style", style),
        "owner": _owner(request, bot.id),
    }
    payload = {
        "sdp": body.sdp,
        "type": body.type,
        "pc_id": body.pc_id,
        "restart_pc": body.restart_pc,
        "request_data": data,
    }
    answer = await _call("POST", f"{url}/offer", headers, payload)
    return dict(answer)


@router.patch("/{bot_id}/voice/offer")
async def candidates(bot_id: UUID, body: CandidatesBody, request: Request) -> dict[str, Any]:
    """The phone's ICE candidates for a call in progress."""
    bot = await _bot_or_404(request, bot_id)
    url, headers = _service(request)
    payload = {**body.model_dump(), "owner": _owner(request, bot.id)}
    return dict(await _call("PATCH", f"{url}/offer", headers, payload))
