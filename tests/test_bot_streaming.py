"""A reply shown while it is being written.

The scanner and the sink are pure. The provider is checked with a stub client: with
someone listening it streams and hands over the answer's text, and without, it does
not. The graph runs on the fakes from `test_bots.py`, with a model that writes its step
in pieces: a reply is published as it grows and cleared when the message lands; a click
publishes nothing.
"""

from __future__ import annotations

import json
import uuid
from dataclasses import dataclass, field
from typing import Any

from runtime.gateway.models import ModelRequest, ModelResponse
from runtime.gateway.providers.anthropic_provider import AnthropicProvider
from runtime.gateway.streaming import TEXT_SINK
from runtime.graphs.bot_agent.live import ReplyDraft, top_strings
from runtime.graphs.registry import get_graph
from tests.test_bots import FakeBots, FakePageGateway, _Bot, _Ctx, _Node, _Org
from tests.test_deepseek_provider import _Block, _Client, _Message

# --- the scanner ---------------------------------------------------------------------------


def test_the_scanner_reads_a_step_that_is_still_being_written() -> None:
    whole = json.dumps(
        {
            "thought": 'Say "done", then stop',
            "plan": ["[x] a", "[>] b"],
            "request": {"goal": "text inside", "must": ["no text"]},
            "action": "reply",
            "text": 'Line one\nIt said "hi" \\o/ — 🎉 ok',
            "importance": 3,
        }
    )
    assert top_strings(whole) == {
        "thought": 'Say "done", then stop',
        "action": "reply",
        "text": 'Line one\nIt said "hi" \\o/ — 🎉 ok',
    }, "only the top level; nested objects and lists are skipped"
    grown = [top_strings(whole[:i]).get("text", "") for i in range(len(whole) + 1)]
    final = 'Line one\nIt said "hi" \\o/ — 🎉 ok'
    assert all(final.startswith(g) for g in grown), "never a broken escape or half an emoji"
    assert grown[-1] == final
    assert top_strings('```json\n{"action": "reply", "text": "Hel') == {
        "action": "reply",
        "text": "Hel",
    }, "a code fence before the object"
    assert top_strings('{"action": "reply", "text": "two\nlines') == {
        "action": "reply",
        "text": "two\nlines",
    }, "a raw line break, as a model off its schema writes"
    assert top_strings('{"act') == {}


@dataclass
class Board:
    puts: list[tuple[str, str]] = field(default_factory=list)
    cleared: int = 0

    async def put(self, bot_id: object, *, run_id: object, step: int, kind: str, text: str) -> None:
        self.puts.append((kind, text))

    async def clear(self, bot_id: object) -> None:
        self.cleared += 1

    async def get(self, bot_id: object) -> dict[str, Any] | None:
        return None


async def _feed(draft: ReplyDraft, text: str, size: int = 7) -> None:
    for i in range(0, len(text), size):
        await draft.feed(text[i : i + size])
    await draft.flush()


async def test_only_a_reply_is_published_and_a_retry_starts_over(monkeypatch: Any) -> None:
    monkeypatch.setattr("runtime.graphs.bot_agent.live.EVERY_S", 0.0)
    board = Board()
    draft = ReplyDraft(board, "b", run_id="r", step=1)
    await _feed(draft, json.dumps({"thought": "click it", "action": "click", "element": 3}))
    assert board.puts == [] and not draft.published

    reply = json.dumps({"thought": "Tell them", "action": "reply", "text": "All three are booked."})
    draft.restart()
    await _feed(draft, reply)
    texts = [t for _, t in board.puts]
    assert texts[-1] == "All three are booked." and len(texts) > 2, "it grows"
    assert all(k == "reply" for k, _ in board.puts)
    await draft.clear()
    await draft.clear()
    assert board.cleared == 1, "cleared once, and only when something was shown"


# --- the provider --------------------------------------------------------------------------


class _Stream:
    """The SDK's `messages.stream(...)`: an async context with `text_stream`."""

    def __init__(self, pieces: list[str], message: Any) -> None:
        self.text_stream = self._pieces(pieces)
        self._message = message

    @staticmethod
    async def _pieces(pieces: list[str]) -> Any:
        for piece in pieces:
            yield piece

    async def __aenter__(self) -> _Stream:
        return self

    async def __aexit__(self, *exc: Any) -> None:
        return None

    async def get_final_message(self) -> Any:
        return self._message


class StreamingClient(_Client):
    def __init__(self, pieces: list[str]) -> None:
        super().__init__(_Message(content=[_Block("text", "".join(pieces))]))
        self.streamed = 0

        def stream(**params: Any) -> _Stream:
            self.streamed += 1
            self.messages.params = params
            return _Stream(pieces, self.messages.reply)

        self.messages.stream = stream  # type: ignore[attr-defined]


@dataclass
class Sink:
    fed: list[str] = field(default_factory=list)
    restarts: int = 0

    def restart(self) -> None:
        self.restarts += 1
        self.fed.clear()

    async def feed(self, delta: str) -> None:
        self.fed.append(delta)


class _Profile:
    provider = "anthropic"
    model = "claude-sonnet-5-5"
    max_output_tokens = 1000
    effort = None
    thinking = False
    web_search = False
    input_cents_per_mtok = 0
    output_cents_per_mtok = 0


def _streaming(pieces: list[str]) -> AnthropicProvider:
    provider = AnthropicProvider(client=StreamingClient(pieces))
    return provider


async def test_the_provider_streams_to_a_listener_and_only_then() -> None:
    pieces = ['{"action": "re', 'ply", "text": "Hi ', 'there"}']
    provider = _streaming(pieces)
    sink = Sink()
    token = TEXT_SINK.set(sink)
    try:
        response = await provider.complete(_Profile(), ModelRequest(prompt="p"))  # type: ignore[arg-type]
    finally:
        TEXT_SINK.reset(token)
    assert sink.fed == pieces and sink.restarts == 1
    assert response.text == "".join(pieces), "the whole answer still comes back"
    assert provider.client.streamed == 1

    quiet = _streaming(pieces)
    await quiet.complete(_Profile(), ModelRequest(prompt="p"))  # type: ignore[arg-type]
    assert quiet.client.streamed == 0, "nobody listening: a plain request"


# --- the graph -----------------------------------------------------------------------------


class WritingModel:
    """Writes each step in pieces to whoever listens, as a streaming provider does."""

    def __init__(self, steps: list[dict[str, Any]]) -> None:
        self._steps = list(steps)
        self.prompts: list[str] = []

    async def complete(self, ctx, req, *, work_class, call_site):  # type: ignore[no-untyped-def]
        text = "NONE" if call_site == "bot_agent.habits" else json.dumps(self._steps.pop(0))
        if call_site != "bot_agent.habits":
            self.prompts.append(req.prompt)
            sink = TEXT_SINK.get()
            if sink is not None:
                sink.restart()
                for i in range(0, len(text), 9):
                    await sink.feed(text[i : i + 9])
        return ModelResponse(
            text=text, provider="fake", model="w", input_tokens=1, output_tokens=1, cost_cents=0
        )


@dataclass
class DraftNode(_Node):
    drafts: Any = None


async def test_a_reply_is_shown_as_it_is_written_and_cleared_when_it_lands(
    monkeypatch: Any,
) -> None:
    monkeypatch.setattr("runtime.graphs.bot_agent.live.EVERY_S", 0.0)
    bot = _Bot(id=uuid.uuid4())
    board = Board()
    steps = [
        {"thought": "Open it", "action": "click", "element": 1},
        {"thought": "Report", "action": "reply", "text": "The order shipped on Monday."},
    ]
    bots = FakeBots(bot)
    node = DraftNode(_Ctx(), FakePageGateway(), WritingModel(steps), _Org(bots), drafts=board)
    graph = get_graph("bot_agent@1")().compile()
    result = await graph.ainvoke(
        {"input": {"bot_id": str(bot.id)}},
        config={"recursion_limit": 60},
        context=node,
    )
    assert result["output"]["status"] == "replied"
    texts = [t for _, t in board.puts]
    assert texts and texts[-1] == "The order shipped on Monday.", "the click published nothing"
    assert all("The order shipped on Monday.".startswith(t) for t in texts)
    assert board.cleared >= 1, "the draft goes once the message is written"
    (reply,) = bots.said("bot")
    assert reply.content == "The order shipped on Monday."


# --- the API -------------------------------------------------------------------------------


async def test_the_api_streams_the_draft_and_says_when_it_is_gone(
    settings: Any, uow_factory: Any, organization_id: Any, monkeypatch: Any
) -> None:
    import asyncio

    import httpx

    from runtime.api.app import create_app
    from runtime.api.bots import ORG_HEADER
    from runtime.events.drafts import Drafts
    from runtime.events.stream import RedisStreams
    from runtime.runtime.run_service import RunService

    monkeypatch.setattr("runtime.api.bots.DRAFT_MAX_S", 1.2)
    streams = RedisStreams(settings)
    app = create_app(settings)
    app.state.settings = settings
    app.state.uow = uow_factory
    app.state.streams = streams
    app.state.service = RunService(uow_factory, settings=settings)
    drafts = Drafts(streams.client, settings.stream_prefix)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={ORG_HEADER: str(organization_id)},
    ) as http:
        bot = (await http.post("/v1/bots", json={"name": "Writer"})).json()
        await drafts.put(bot["id"], run_id="r1", step=4, kind="reply", text="Half a sen")

        async def later() -> None:
            await asyncio.sleep(0.4)
            await drafts.put(bot["id"], run_id="r1", step=4, kind="reply", text="Half a sentence.")
            await asyncio.sleep(0.4)
            await drafts.clear(bot["id"])

        writer = asyncio.create_task(later())
        response = await http.get(f"/v1/bots/{bot['id']}/draft")
        await writer
        missing = await http.get(f"/v1/bots/{uuid.uuid4()}/draft")
    await streams.client.aclose()

    assert response.headers["content-type"].startswith("text/event-stream")
    sent = [
        json.loads(line[6:]) for line in response.text.splitlines() if line.startswith("data: ")
    ]
    assert [d["text"] for d in sent] == ["Half a sen", "Half a sentence.", ""]
    assert sent[0] == {"run_id": "r1", "step": 4, "kind": "reply", "text": "Half a sen"}
    assert missing.status_code == 404
