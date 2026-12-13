"""What every graph node gets by default: retries, a timeout, and nothing else.

Applied by the executor when it compiles a graph (`StateGraph.set_node_defaults`), so a
graph declares what it does and the runtime decides how hard to try. A node that wants
something else passes its own `retry_policy=` or `timeout=` to `add_node`, and that
wins.

**Only a `TransientFault` is retried** — the taxonomy's own word for "retryable;
nothing else is" (`domain.errors`). A schema violation, a refused grant or a spent
budget is a decision, and asking again would only spend the same refusal twice.

**A retried node replays, it does not redo.** Every effect a node causes goes through
the journal under `(run, node, ordinal, args)`, and the ordinals restart with the
attempt, so the second attempt of a step that already clicked gets the recorded click
back instead of clicking again. That is the same property crash recovery rests on,
exercised one node at a time instead of one run at a time.

**The timeout is a backstop, not a budget.** The run's ceilings — model calls, tool
calls, wall clock — bound what a run may spend. This bounds one *attempt* that has
stopped making progress without failing: a stream that never closes, a browser call
that never returns. The lease cannot see that, because the heartbeat is its own task
and keeps beating. A timed-out attempt raises `NodeTimeoutError`, which is retried
like any transient fault.
"""

from __future__ import annotations

from typing import Any

from langgraph.errors import NodeTimeoutError
from langgraph.types import RetryPolicy, TimeoutPolicy

from runtime.domain.errors import TransientFault
from runtime.settings import Settings


def retryable(exc: BaseException) -> bool:
    return isinstance(exc, TransientFault | NodeTimeoutError)


def node_defaults(settings: Settings) -> dict[str, Any]:
    """Keyword arguments for `StateGraph.set_node_defaults`."""
    return {
        "retry_policy": RetryPolicy(
            max_attempts=settings.node_max_attempts,
            initial_interval=1.0,
            max_interval=30.0,
            retry_on=retryable,
        ),
        "timeout": TimeoutPolicy(run_timeout=settings.node_timeout_seconds),
    }


def compile_graph(builder: Any, settings: Settings, checkpointer: Any) -> Any:
    """`builder` is an uncompiled `StateGraph`. Defaults first, so a node's own
    policy still wins over them."""
    return builder.set_node_defaults(**node_defaults(settings)).compile(checkpointer=checkpointer)
