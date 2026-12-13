"""LangGraph 1.2's node policies and drain, as the runtime uses them.

- A transient fault in a node is retried; anything else is not (`graphs.policies`).
- A drained run stops at a node boundary, goes back to the queue without counting a
  lease expiry, and the next claim resumes it there — the node that already ran is
  not run again.
- A terminal run's checkpoints are deleted.
- `bot_agent@1`'s `_recover` tells the person when a pass's retries ran out, and
  re-raises anything that is not transient.
"""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Any, TypedDict

import pytest
import pytest_asyncio
from langgraph.errors import NodeError, NodeTimeoutError
from langgraph.graph import END, START, StateGraph
from langgraph.runtime import Runtime as LangGraphRuntime
from sqlalchemy import text

from runtime.domain.enums import RunStatus
from runtime.domain.errors import BudgetExceeded, TransientFault
from runtime.domain.ids import OrganizationId
from runtime.graphs.bot_agent.graph import _recover
from runtime.graphs.policies import compile_graph, retryable
from runtime.graphs.registry import NodeRuntime
from runtime.settings import Settings
from tests.conftest_runtime import Runtime, build_runtime


class _S(TypedDict, total=False):
    input: dict[str, Any]
    output: dict[str, Any]


def test_only_transient_faults_are_retryable() -> None:
    assert retryable(TransientFault("overloaded"))
    assert retryable(NodeTimeoutError("step", 901.0, kind="run", run_timeout=900.0))
    assert not retryable(BudgetExceeded("spent"))
    assert not retryable(ValueError("bug"))


async def test_a_transient_fault_is_retried_and_a_bug_is_not(settings: Settings) -> None:
    calls = {"flaky": 0, "buggy": 0}

    async def flaky(state: _S) -> dict[str, Any]:
        calls["flaky"] += 1
        if calls["flaky"] < 3:
            raise TransientFault("provider overloaded")
        return {"output": {"ok": True}}

    async def buggy(state: _S) -> dict[str, Any]:
        calls["buggy"] += 1
        raise ValueError("a bug")

    fast = settings.model_copy(update={"node_max_attempts": 3})

    def one(node: Any) -> Any:
        graph: StateGraph[_S, Any, Any, Any] = StateGraph(_S)
        graph.add_node("n", node)
        graph.add_edge(START, "n")
        graph.add_edge("n", END)
        return graph

    # The policy's backoff starts at a second; the second retry waits ~2s more.
    result = await compile_graph(one(flaky), fast, None).ainvoke({"input": {}})
    assert result["output"] == {"ok": True}
    assert calls["flaky"] == 3

    with pytest.raises(ValueError, match="a bug"):
        await compile_graph(one(buggy), fast, None).ainvoke({"input": {}})
    assert calls["buggy"] == 1, "a bug is not a transient fault; it must not be retried"


# --- drain, resume and checkpoint cleanup, against the real executor --------------------


@pytest_asyncio.fixture
async def rt(settings: Settings, organization_id: OrganizationId) -> AsyncIterator[Runtime]:
    async for runtime in build_runtime(settings, organization_id):
        yield runtime


def _draining_graph(rt: Runtime, ran: dict[str, int]) -> Any:
    """`first` asks the executor to drain — as SIGTERM does — then finishes its own
    work; `second` must only run after the run is claimed again."""

    async def first(state: _S) -> dict[str, Any]:
        ran["first"] += 1
        rt.worker.executor.drain("shutdown")
        return {}

    async def second(state: _S) -> dict[str, Any]:
        ran["second"] += 1
        return {"output": {"echo": state["input"].get("message")}}

    graph: StateGraph[_S, Any, Any, Any] = StateGraph(_S)
    graph.add_node("first", first)
    graph.add_node("second", second)
    graph.add_edge(START, "first")
    graph.add_edge("first", "second")
    graph.add_edge("second", END)
    return graph


async def _checkpoint_rows(rt: Runtime, thread_id: str) -> int:
    async with rt.uow() as uow:
        return int(
            (
                await uow.session.execute(
                    text("SELECT count(*) FROM lg.checkpoints WHERE thread_id = :t"),
                    {"t": thread_id},
                )
            ).scalar_one()
        )


@pytest.mark.integration
async def test_a_drained_run_is_requeued_and_resumes_where_it_stopped(rt: Runtime) -> None:
    ran = {"first": 0, "second": 0}
    executor = rt.worker.executor
    executor._compiled["echo_agent@1"] = compile_graph(
        _draining_graph(rt, ran), rt.settings, executor._checkpointer
    )
    started = await rt.start("echo-agent", f"drain-{uuid.uuid4()}", {"message": "hi"})

    first = await rt.worker.run_one(started.run_id)
    assert first is not None
    assert first.status is RunStatus.QUEUED, "a drained run goes back to the queue"
    async with rt.uow() as uow:
        row = await uow.runs.get(started.run_id)
        events = await uow.outbox.events_for_run(started.run_id)
    assert row is not None
    assert row.status == RunStatus.QUEUED.value
    assert row.worker_id is None
    assert row.lease_expiries == 0, "a drain is not a lease expiry"
    assert any(e["topic"] == "run.queued" and e["payload"].get("drained") for e in events)
    assert ran == {"first": 1, "second": 0}
    assert await _checkpoint_rows(rt, str(started.run_id)) > 0

    second = await rt.worker.run_one(started.run_id)
    assert second is not None
    assert second.status is RunStatus.SUCCESS
    assert second.output == {"echo": "hi"}
    assert ran == {"first": 1, "second": 1}, "the resumed run must not redo `first`"
    assert await _checkpoint_rows(rt, str(started.run_id)) == 0, (
        "a terminal run's checkpoints are deleted"
    )


@pytest.mark.integration
async def test_checkpoints_are_kept_when_cleanup_is_off(rt: Runtime) -> None:
    executor = rt.worker.executor
    executor._settings = rt.settings.model_copy(update={"delete_checkpoints_on_finish": False})
    started = await rt.start("echo-agent", f"keep-{uuid.uuid4()}", {"message": "hi"})
    outcome = await rt.worker.run_one(started.run_id)
    assert outcome is not None
    assert outcome.status is RunStatus.SUCCESS
    assert await _checkpoint_rows(rt, str(started.run_id)) > 0


# --- bot_agent@1's error handler --------------------------------------------------------


@dataclass
class _Bots:
    said: list[dict[str, Any]] = field(default_factory=list)
    ended: list[bool] = field(default_factory=list)
    closed: int = 0

    async def close_steering(self, bot_id: uuid.UUID) -> None:
        self.closed += 1

    async def record(self, bot_id: uuid.UUID, **kw: Any) -> uuid.UUID:
        self.said.append(kw)
        return uuid.uuid4()

    async def end_turn(
        self, bot_id: uuid.UUID, *, needs_attention: bool = False, unread: bool = True
    ) -> None:
        self.ended.append(needs_attention)

    async def run_ended(self, run_id: Any, status: str) -> None:
        self.statuses.append(status)

    bot: Any = None
    statuses: list[str] = field(default_factory=list)
    retries: list[dict[str, Any]] = field(default_factory=list)

    async def get(self, bot_id: uuid.UUID) -> Any:
        return self.bot

    async def collab(self, bot: Any) -> Any:
        from runtime.domain.collab import DEFAULTS

        return DEFAULTS

    async def retry_later(self, bot_id: uuid.UUID, **kw: Any) -> None:
        self.retries.append(kw)


@dataclass
class _Org:
    bots: _Bots


@dataclass
class _Ctx:
    run_id: uuid.UUID = field(default_factory=uuid.uuid4)


@dataclass
class _Node:
    org: _Org
    ctx: _Ctx = field(default_factory=_Ctx)


def _runtime(bots: _Bots) -> NodeRuntime:
    return LangGraphRuntime(context=_Node(_Org(bots)))


async def test_recover_tells_the_person_when_retries_ran_out() -> None:
    bots = _Bots()
    state = {"input": {"bot_id": str(uuid.uuid4())}, "n": 4}
    command = await _recover(
        state, _runtime(bots), NodeError(node="step", error=TransientFault("model overloaded"))
    )
    assert command.goto == END
    assert command.update["done"] is True
    assert command.update["output"]["status"] == "unavailable"
    assert bots.closed == 1
    assert bots.ended == [True], "the turn ends waiting for the person"
    assert len(bots.said) == 1
    assert bots.said[0]["kind"] == "failed"
    assert bots.said[0]["step"] == 4
    said = bots.said[0]["content"]
    assert "not answering" in said and "carry on" in said
    assert "model overloaded" not in said, "the exception's text goes to the log, not the chat"


async def test_recover_reraises_what_is_not_transient() -> None:
    bots = _Bots()
    state = {"input": {"bot_id": str(uuid.uuid4())}, "n": 1}
    with pytest.raises(BudgetExceeded):
        await _recover(state, _runtime(bots), NodeError(node="step", error=BudgetExceeded("x")))
    assert bots.said == [], "`_step` already reported it; nothing more is said"


async def test_an_outage_is_retried_by_itself_before_the_person_is_asked() -> None:
    """L2: 5 min, 15 min, 1 h, 3 h — then the person, as before."""
    bots = _Bots(bot=object())
    state = {"input": {"bot_id": str(uuid.uuid4())}, "n": 2}
    command = await _recover(
        state, _runtime(bots), NodeError(node="step", error=TransientFault("overloaded"))
    )
    assert command.update["output"] == {"status": "retrying", "steps": 2, "in_minutes": 5}
    assert bots.retries[0]["minutes"] == 5 and bots.retries[0]["attempt"] == 1
    assert bots.ended == [False] and bots.statuses == ["continuing"]
    assert "try again in 5 min" in bots.said[0]["content"]

    last = _Bots(bot=object())
    tired = {"input": {"bot_id": str(uuid.uuid4()), "outage_attempt": 4}, "n": 2}
    command = await _recover(
        tired, _runtime(last), NodeError(node="step", error=TransientFault("overloaded"))
    )
    assert command.update["output"]["status"] == "unavailable"
    assert last.retries == [] and last.ended == [True] and last.statuses == ["unavailable"]
