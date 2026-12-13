"""The voice service: realtime voice calls with Orgbots' bots, over WebRTC.

Only Orgbots talks to this service (it listens on the loopback address, and every
call needs `ORGBOTS_VOICE_SECRET`). The phone sends its WebRTC offer to Orgbots
(`POST /v1/bots/{id}/voice/offer`), which checks the caller may talk to the bot and
passes the offer on here with the caller's session headers. The answer goes back the
same way; the audio then flows between the phone and this service directly, or
through a TURN relay (`ice`).

Each call is one Pipecat pipeline:

    phone mic → WebRTC → Silero VAD → Parakeet (speech to text) → Smart Turn decides the
    person finished → the bot (`bridge`: a chat message, the reply as it is written) →
    Kokoro in the call's voice style → WebRTC → phone speaker

Talking while the bot speaks interrupts it; the phone's WebRTC echo cancellation
keeps the bot from hearing itself.
"""

from __future__ import annotations

import asyncio
import hmac
from contextlib import asynccontextmanager
from typing import Any

from fastapi import FastAPI, Header, HTTPException, Request
from loguru import logger
from pipecat.audio.vad.silero import SileroVADAnalyzer
from pipecat.audio.vad.vad_analyzer import VADParams
from pipecat.pipeline.pipeline import Pipeline
from pipecat.pipeline.runner import PipelineRunner
from pipecat.pipeline.task import PipelineParams, PipelineTask
from pipecat.processors.aggregators.llm_context import LLMContext
from pipecat.processors.aggregators.llm_response_universal import LLMUserAggregator, LLMUserAggregatorParams
from pipecat.processors.frameworks.rtvi import RTVIObserverParams
from pipecat.transports.base_transport import TransportParams
from pipecat.transports.smallwebrtc.connection import IceServer, SmallWebRTCConnection
from pipecat.transports.smallwebrtc.request_handler import (
    SmallWebRTCPatchRequest,
    SmallWebRTCRequest,
    SmallWebRTCRequestHandler,
)
from pipecat.transports.smallwebrtc.transport import SmallWebRTCTransport

from orgbots_voice import models
from orgbots_voice.bridge import Caller, OrgbotsBridge, OrgbotsClient
from orgbots_voice.config import Settings
from orgbots_voice.ice import ice_servers
from orgbots_voice.robot import DEFAULT_STYLE, STYLES, style_id
from orgbots_voice.speech import (
    DEFAULT_VOICE,
    VOICES,
    ParakeetSTT,
    StyledKokoroTTS,
    voice_id,
)

FORWARDED = ("cookie", "x-timezone", "x-organization-id", "authorization")
"""The caller's headers the bot is talked to with; nothing else is passed on."""

OUT_RATE = 24_000
"""Kokoro's own rate, so the voice is never resampled on its way out."""


class Calls:
    def __init__(self) -> None:
        self.live: set[asyncio.Task[None]] = set()


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or Settings()
    calls = Calls()
    handler = SmallWebRTCRequestHandler()
    owners: dict[str, str] = {}
    """Each call's owner (`owner`, from Orgbots): only they may renegotiate it or add
    candidates to it."""

    def mine(pc_id: str, owner: str) -> None:
        known = owners.get(pc_id)
        if known is None or not hmac.compare_digest(known, owner):
            raise HTTPException(status_code=404, detail="no such call")

    state: dict[str, Any] = {"ready": False, "error": None}

    @asynccontextmanager
    async def lifespan(_: FastAPI):  # type: ignore[no-untyped-def]
        async def warm() -> None:
            try:
                await asyncio.to_thread(models.load, settings)
                state["ready"] = True
            except Exception as exc:  # noqa: BLE001 - reported by /health; calls are refused meanwhile
                logger.exception("Loading the speech models failed")
                state["error"] = str(exc)

        loader = asyncio.create_task(warm())
        yield
        loader.cancel()
        for task in list(calls.live):
            task.cancel()

    app = FastAPI(title="Orgbots voice", lifespan=lifespan)

    def check(secret: str | None) -> None:
        if settings.secret and not hmac.compare_digest(secret or "", settings.secret):
            raise HTTPException(status_code=403, detail="not Orgbots")

    @app.get("/health")
    async def health() -> dict[str, Any]:
        return {
            "ready": state["ready"],
            "error": state["error"],
            "gpu": models.gpu_available(),
            "calls": len(calls.live),
            "max_calls": settings.max_calls,
        }

    @app.get("/voices")
    async def voices(x_voice_secret: str | None = Header(default=None)) -> dict[str, Any]:
        check(x_voice_secret)
        return {
            "ready": state["ready"],
            "voices": VOICES,
            "default_voice": DEFAULT_VOICE,
            "styles": STYLES,
            "default_style": DEFAULT_STYLE,
            "ice_servers": await ice_servers(settings),
        }

    @app.post("/offer")
    async def offer(request: Request, x_voice_secret: str | None = Header(default=None)) -> dict[str, Any]:
        check(x_voice_secret)
        body = await request.json()
        data = body.get("request_data") or body.get("requestData") or {}
        bot_id = str(data.get("bot_id") or "")
        if not bot_id:
            raise HTTPException(status_code=422, detail="no bot")
        owner = str(data.get("owner") or "")
        if not owner:
            raise HTTPException(status_code=422, detail="no owner")
        if body.get("pc_id"):
            mine(str(body["pc_id"]), owner)
        new_call = not body.get("pc_id") or body.get("restart_pc")
        if new_call:
            if not state["ready"]:
                raise HTTPException(status_code=503, detail="Voice is starting up; try again in a minute.")
            if len(calls.live) >= settings.max_calls:
                raise HTTPException(status_code=503, detail="Too many calls right now; try again soon.")
        headers = {
            k: v
            for k, v in (data.get("headers") or {}).items()
            if k.lower() in FORWARDED and isinstance(v, str)
        }
        caller = Caller(bot_id=bot_id, headers=headers)
        voice = voice_id(data.get("voice"))
        style = style_id(data.get("style"))

        servers = await ice_servers(settings)
        handler.update_ice_servers([IceServer(**s) for s in servers])

        async def started(connection: SmallWebRTCConnection) -> None:
            task = asyncio.create_task(run_call(settings, connection, caller, voice=voice, style=style))
            calls.live.add(task)

            def ended(t: asyncio.Task[None]) -> None:
                calls.live.discard(t)
                owners.pop(connection.pc_id, None)

            task.add_done_callback(ended)

        request_obj = SmallWebRTCRequest(
            sdp=body["sdp"], type=body["type"], pc_id=body.get("pc_id"), restart_pc=body.get("restart_pc")
        )
        answer = await handler.handle_web_request(request=request_obj, webrtc_connection_callback=started)
        if answer and answer.get("pc_id"):
            owners[answer["pc_id"]] = owner
        return dict(answer or {})

    @app.patch("/offer")
    async def candidates(
        request: Request, x_voice_secret: str | None = Header(default=None)
    ) -> dict[str, str]:
        check(x_voice_secret)
        body = await request.json()
        mine(str(body.get("pc_id") or ""), str(body.get("owner") or ""))
        await handler.handle_patch_request(
            SmallWebRTCPatchRequest(
                pc_id=body["pc_id"], candidates=[_candidate(c) for c in body.get("candidates", [])]
            )
        )
        return {"status": "ok"}

    return app


def _candidate(c: dict[str, Any]) -> Any:
    from pipecat.transports.smallwebrtc.request_handler import IceCandidate

    return IceCandidate(
        candidate=c["candidate"],
        sdp_mid=c.get("sdp_mid", c.get("sdpMid", "")),
        sdp_mline_index=int(c.get("sdp_mline_index", c.get("sdpMLineIndex", 0))),
    )


async def run_call(
    settings: Settings, connection: SmallWebRTCConnection, caller: Caller, *, voice: str, style: str
) -> None:
    """One call, from connect to hang-up."""
    shared = models.load(settings)
    transport = SmallWebRTCTransport(
        webrtc_connection=connection,
        params=TransportParams(
            audio_in_enabled=True,
            audio_out_enabled=True,
            audio_out_sample_rate=OUT_RATE,
        ),
    )
    client = OrgbotsClient(settings.api_url, caller)
    bridge = OrgbotsBridge(client)
    user = LLMUserAggregator(
        LLMContext(),
        params=LLMUserAggregatorParams(
            # Quick to hear speech start (so talking over the bot stops it at once);
            # Smart Turn, the default stop strategy, decides when the turn is over.
            vad_analyzer=SileroVADAnalyzer(params=VADParams(start_secs=0.15, stop_secs=0.2)),
        ),
    )
    pipeline = Pipeline(
        [
            transport.input(),
            ParakeetSTT(shared.asr),
            user,
            bridge,
            StyledKokoroTTS(shared.kokoro, voice=voice, style=style),
            transport.output(),
        ]
    )
    task = PipelineTask(
        pipeline,
        params=PipelineParams(enable_metrics=True),
        # How loud the bot and the person are, ten times a second: the phone's bot moves
        # with the voice.
        rtvi_observer_params=RTVIObserverParams(
            bot_audio_level_enabled=True, user_audio_level_enabled=True, audio_level_period_secs=0.1
        ),
        # The bot may work for minutes in silence; the phone hangs up, not the server.
        idle_timeout_secs=None,
    )

    @transport.event_handler("on_client_disconnected")
    async def gone(_transport: Any, _client: Any) -> None:
        await task.cancel()

    logger.info(f"Call started with bot {caller.bot_id} (voice {voice}, style {style})")
    try:
        await PipelineRunner(handle_sigint=False).run(task)
    finally:
        logger.info(f"Call with bot {caller.bot_id} ended after {bridge.turns} turns")


app = create_app()


def main() -> None:
    import uvicorn

    s = Settings()
    uvicorn.run("orgbots_voice.app:app", host=s.host, port=s.port, log_level="info")


if __name__ == "__main__":
    main()
