"""Someone listening to a model call's text as it is written.

A call site that shows its answer while it is being written — a bot's reply growing in
the person's chat — sets `TEXT_SINK` around its `ModelGateway.complete`. A provider that
can stream then streams, and hands each piece of answer text to the sink as it arrives;
the call still returns the whole response at the end, and everything the gateway does
with it (budget, ledger, scrubbing, the schema check) is unchanged.

A context variable rather than a parameter, because the listener is not part of the
call: `ModelRequest` is frozen and journalled, and a callback in it would be neither.
It also means nothing between the call site and the provider has to know.

**What the sink sees is untrusted and unfinished.** It is raw model output before any
check — a sink shows it, never acts on it. A sink that raises is ignored: a preview may
not fail the call it previews.
"""

from __future__ import annotations

from contextvars import ContextVar
from typing import Protocol


class TextSink(Protocol):
    def restart(self) -> None:
        """A new attempt begins (a retry, a repair): forget what was fed so far."""

    async def feed(self, delta: str) -> None:
        """The next piece of the answer's text."""


TEXT_SINK: ContextVar[TextSink | None] = ContextVar("text_sink", default=None)
