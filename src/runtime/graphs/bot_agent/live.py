"""A reply shown while it is being written.

    model text deltas → the step's JSON so far → its `action` and `text` → the draft

A bot's step is one JSON object, and its reply is that object's `text`. While the model
writes the step (`gateway.streaming`), `ReplyDraft` reads the JSON written so far with a
forgiving scanner (`top_strings`) and, once the step says it is a `reply` or an
`ask_user`, publishes the text so far as the bot's draft (`events.drafts`), a few times
a second. Any other step publishes nothing: a click's thought is not a message.

The draft is a preview. The message itself is written as always, from the checked step,
and the draft is cleared when it lands (`clear`) — or when the step turns out not to be
a reply, or fails.
"""

from __future__ import annotations

import json
import re
import time
from typing import Any

SHOWN = frozenset({"reply", "ask_user"})
"""The steps whose `text` is a message to the person."""

EVERY_S = 0.12
"""How often a growing draft is published — smooth to watch, cheap to send."""

_PARTIAL_ESCAPE = re.compile(r"\\(u[0-9a-fA-F]{0,3})?$")
_LONE_HIGH = re.compile(r"\\u[dD][89abAB][0-9a-fA-F]{2}$")


def _decode(raw: str, *, complete: bool) -> str:
    """A JSON string's body (between the quotes), decoded — and for one still being
    written, without the escape it may end in the middle of."""
    if not complete:
        raw = _PARTIAL_ESCAPE.sub("", raw) if _odd_backslashes(raw) else raw
        raw = _LONE_HIGH.sub("", raw)
    try:
        # Not strict: a model that is not held to its schema writes raw line breaks.
        text = json.loads(f'"{raw}"', strict=False)
    except ValueError:
        return ""
    return str(text).encode("utf-16", "surrogatepass").decode("utf-16", "ignore")


def _odd_backslashes(raw: str) -> bool:
    """Whether the body ends inside an escape: a trailing run of backslashes of odd
    length, or one before a `u` and fewer than four hex digits."""
    match = re.search(r"(\\+)(u[0-9a-fA-F]{0,3})?$", raw)
    return match is not None and len(match.group(1)) % 2 == 1


def top_strings(buf: str) -> dict[str, str]:
    """The string-valued fields at the top of a JSON object that may not be finished:
    the complete ones, and the last one as far as it goes. Nested objects and lists
    are skipped; anything before the first `{` (a code fence, a preamble) is ignored."""
    out: dict[str, str] = {}
    start = buf.find("{")
    if start < 0:
        return out
    depth = 0
    key: str | None = None
    expect_key = False
    i, n = start, len(buf)
    while i < n:
        c = buf[i]
        if c == '"':
            j = i + 1
            while j < n:
                if buf[j] == "\\":
                    j += 2
                    continue
                if buf[j] == '"':
                    break
                j += 1
            complete = j < n
            raw = buf[i + 1 : min(j, n)]
            if depth == 1:
                if expect_key:
                    if not complete:
                        return out
                    key, expect_key = _decode(raw, complete=True), False
                elif key is not None:
                    out[key] = _decode(raw, complete=complete)
                    key = None
            i = j + 1
            continue
        if c in "{[":
            depth += 1
            if depth == 1:
                expect_key = True
        elif c in "}]":
            depth -= 1
            if depth <= 0:
                break
        elif c == "," and depth == 1:
            expect_key, key = True, None
        i += 1
    return out


class ReplyDraft:
    """The `TextSink` for one step: publishes its reply as it is written."""

    def __init__(self, drafts: Any, bot_id: object, *, run_id: object, step: int) -> None:
        self._drafts = drafts
        self._bot_id = bot_id
        self._run_id = run_id
        self._step = step
        self._buf = ""
        self._shown = ""
        self._last = 0.0
        self.published = False

    def restart(self) -> None:
        self._buf = ""
        self._shown = ""
        self._last = 0.0

    async def feed(self, delta: str) -> None:
        self._buf += delta
        now = time.monotonic()
        if now - self._last < EVERY_S:
            return
        await self._publish(now)

    async def flush(self) -> None:
        """Publish what is held back by the pacing: the end of the reply."""
        await self._publish(time.monotonic())

    async def _publish(self, now: float) -> None:
        fields = top_strings(self._buf)
        kind = fields.get("action")
        text = fields.get("text", "")
        if kind not in SHOWN or not text.strip() or text == self._shown:
            return
        self._last = now
        self._shown = text
        self.published = True
        await self._drafts.put(
            self._bot_id, run_id=self._run_id, step=self._step, kind=kind, text=text
        )

    async def clear(self) -> None:
        if self.published:
            self.published = False
            await self._drafts.clear(self._bot_id)
