"""The call's brain is the bot itself: what the person says goes to Orgbots as a chat
message, and what the bot writes back is spoken.

There is no language model in this service. Each finished turn (the user aggregator's
`LLMContextFrame`) is posted to `POST /bots/{id}/messages` with `voice: true`, with the
caller's own session, the same as the chat's composer does. So the bot answers with
the model and effort chosen for it in the chat, with its own memory, tools and rules,
and every turn of the call is in the conversation afterwards.

The reply is spoken while it is being written. `GET /bots/{id}/draft` streams the
step the bot is writing; each new piece of a run this call started is passed on as
`LLMTextFrame`s, and the TTS service speaks it a sentence at a time. When the message
lands (`GET /bots/{id}/messages`) whatever the draft hadn't covered is spoken, and the
response is closed. A reply that arrives without a draft (a routine's, say, or one
written while the stream was down) is spoken whole when it lands, as the phone did.

Talking over the bot (`InterruptionFrame`) stops it: what it was saying is left in the
conversation, not spoken later.
"""

from __future__ import annotations

import asyncio
import json
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Any

import httpx
from loguru import logger
from pipecat.frames.frames import (
    CancelFrame,
    EndFrame,
    Frame,
    InterruptionFrame,
    LLMContextFrame,
    LLMFullResponseEndFrame,
    LLMFullResponseStartFrame,
    LLMTextFrame,
    StartFrame,
)
from pipecat.processors.frame_processor import FrameDirection, FrameProcessor
from pipecat.processors.frameworks.rtvi.frames import RTVIServerMessageFrame

from orgbots_voice.speech import spoken

SPOKEN_KINDS = frozenset({"reply", "ask_user"})
POLL_S = 0.4
RETRY_S = 1.0


@dataclass
class Caller:
    """Who is calling, as Orgbots knows them: the headers their own requests carry."""

    bot_id: str
    headers: dict[str, str]


class OrgbotsClient:
    """Orgbots' API, called as the caller."""

    def __init__(self, api_url: str, caller: Caller) -> None:
        self._caller = caller
        self._http = httpx.AsyncClient(
            base_url=f"{api_url}/bots/{caller.bot_id}",
            headers=caller.headers,
            timeout=httpx.Timeout(30.0, read=60.0),
        )

    async def close(self) -> None:
        await self._http.aclose()

    async def say(self, text: str) -> dict[str, Any]:
        r = await self._http.post("/messages", json={"text": text, "voice": True})
        r.raise_for_status()
        return dict(r.json())

    async def messages(self, after: int, conversation: str | None) -> dict[str, Any]:
        params: dict[str, Any] = {"after": after}
        if conversation:
            params["conversation"] = conversation
        r = await self._http.get("/messages", params=params)
        r.raise_for_status()
        return dict(r.json())

    async def drafts(self) -> AsyncIterator[dict[str, Any]]:
        """The draft stream's events, reconnecting until cancelled."""
        while True:
            try:
                async with self._http.stream("GET", "/draft", timeout=httpx.Timeout(30.0, read=None)) as r:
                    r.raise_for_status()
                    async for line in r.aiter_lines():
                        if line.startswith("data:"):
                            try:
                                yield json.loads(line[5:])
                            except ValueError:
                                continue
            except (TimeoutError, httpx.HTTPError) as exc:
                logger.debug(f"draft stream dropped: {exc}")
            await asyncio.sleep(RETRY_S)


def speakable(text: str) -> str:
    """What of a reply being written can be spoken yet: up to an unclosed code block
    (it is read as "(code)" once it closes), cleaned as `spoken` cleans it."""
    if text.count("```") % 2:
        text = text[: text.rfind("```")]
    return spoken(text)


@dataclass
class _Step:
    pushed: str = ""
    skipped: bool = False
    done: bool = False


@dataclass
class ReplyState:
    """What of each step's reply has gone to the voice. Kept apart from the frames so
    it can be tested on its own."""

    runs: set[str] = field(default_factory=set)
    steps: dict[tuple[str, int], _Step] = field(default_factory=dict)

    def draft(self, event: dict[str, Any]) -> str:
        """A draft event: the new text to speak, if any."""
        run, step, kind = event.get("run_id"), event.get("step"), event.get("kind")
        if not run or run not in self.runs or kind not in SPOKEN_KINDS or not isinstance(step, int):
            return ""
        state = self.steps.setdefault((run, step), _Step())
        if state.skipped or state.done:
            return ""
        text = speakable(str(event.get("text") or ""))
        if not text.startswith(state.pushed) or len(text) <= len(state.pushed):
            return ""
        new = text[len(state.pushed) :]
        state.pushed = text
        return new

    def landed(self, message: dict[str, Any]) -> str:
        """A bot message landed: what of it is still to be spoken."""
        text = spoken(str(message.get("content") or ""))
        run = message.get("run_id")
        best: _Step | None = None
        for (r, _), state in self.steps.items():
            if r != run or state.done or not text.startswith(state.pushed):
                continue
            if best is None or len(state.pushed) > len(best.pushed):
                best = state
        if best is None:
            return text
        best.done = True
        if best.skipped:
            return ""
        return text[len(best.pushed) :]

    def interrupt(self) -> None:
        """The person talked over the bot: nothing it was saying is resumed."""
        for state in self.steps.values():
            if state.pushed:
                state.skipped = True


class OrgbotsBridge(FrameProcessor):
    def __init__(self, client: OrgbotsClient, **kwargs: Any) -> None:
        super().__init__(**kwargs)
        self._client = client
        self._state = ReplyState()
        self._open = False
        self._after: int | None = None
        self._conversation: str | None = None
        self._working: bool | None = None
        self._tasks: list[asyncio.Task[None]] = []
        self.turns = 0

    async def process_frame(self, frame: Frame, direction: FrameDirection) -> None:
        await super().process_frame(frame, direction)
        if isinstance(frame, LLMContextFrame):
            text = _last_user_text(frame.context.get_messages())
            if text:
                self.turns += 1
                self.create_task(self._say(text))
            return
        if isinstance(frame, StartFrame):
            await self.push_frame(frame, direction)
            self._tasks = [self.create_task(self._follow_drafts()), self.create_task(self._follow_messages())]
            return
        if isinstance(frame, (EndFrame, CancelFrame)):
            for task in self._tasks:
                await self.cancel_task(task)
            self._tasks = []
            await self._client.close()
        elif isinstance(frame, InterruptionFrame):
            self._state.interrupt()
            self._open = False
        await self.push_frame(frame, direction)

    async def _say(self, text: str) -> None:
        try:
            sent = await self._client.say(text)
        except httpx.HTTPStatusError as exc:
            await self._tell({"type": "error", "message": _problem(exc)})
            return
        except httpx.HTTPError as exc:
            await self._tell({"type": "error", "message": f"Couldn't reach the bot: {exc}"})
            return
        if sent.get("run_id"):
            self._state.runs.add(str(sent["run_id"]))
        if not sent.get("admitted", True):
            # Refused: nothing is coming, so the phone goes back to listening.
            await self._tell(
                {
                    "type": "refused",
                    "message": sent.get("refusal_reason") or "The bot can't take that right now.",
                }
            )
            return
        await self._tell({"type": "sent", "text": text})

    async def _follow_drafts(self) -> None:
        async for event in self._client.drafts():
            new = self._state.draft(event)
            if new:
                await self._speak(new)

    async def _follow_messages(self) -> None:
        while True:
            try:
                await self._poll()
            except httpx.HTTPError as exc:
                logger.debug(f"messages poll failed: {exc}")
            await asyncio.sleep(POLL_S)

    async def _poll(self) -> None:
        if self._after is None:
            # What was there before the call isn't read out.
            first = await self._client.messages(0, None)
            self._conversation = first.get("conversation_id")
            seqs = [int(m["seq"]) for m in first.get("messages", [])]
            self._after = max(seqs, default=0)
            await self._set_working(bool(first.get("working")))
            return
        found = await self._client.messages(self._after, self._conversation)
        for message in found.get("messages", []):
            self._after = max(self._after, int(message["seq"]))
            if message.get("role") != "bot":
                continue
            rest = self._state.landed(message)
            if rest:
                await self._speak(rest)
            if self._open:
                await self.push_frame(LLMFullResponseEndFrame())
                self._open = False
        await self._set_working(bool(found.get("working")))

    async def _speak(self, text: str) -> None:
        if not self._open:
            await self.push_frame(LLMFullResponseStartFrame())
            self._open = True
        await self.push_frame(LLMTextFrame(text))

    async def _set_working(self, working: bool) -> None:
        if working != self._working:
            self._working = working
            await self._tell({"type": "working", "working": working})

    async def _tell(self, data: dict[str, Any]) -> None:
        """A message to the phone, beside the audio (RTVI `server-message`)."""
        await self.push_frame(RTVIServerMessageFrame(data={"orgbots": data}))


def _last_user_text(messages: list[Any]) -> str:
    for m in reversed(messages):
        if not isinstance(m, dict) or m.get("role") != "user":
            continue
        content = m.get("content")
        if isinstance(content, str):
            return content.strip()
        if isinstance(content, list):
            return " ".join(p.get("text", "") for p in content if isinstance(p, dict)).strip()
    return ""


def _problem(exc: httpx.HTTPStatusError) -> str:
    try:
        detail = exc.response.json().get("detail")
    except ValueError:
        detail = None
    return str(detail or f"The bot couldn't take that ({exc.response.status_code}).")
