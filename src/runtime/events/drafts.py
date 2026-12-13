"""Replies as they are being written — the live draft a person watches grow.

A bot's reply is the `text` of its last step, and that step comes out of the model a
few tokens at a time. While it does, the worker keeps what has been written so far
under one key per bot, and the API reads it back to the person's screen as it grows
(`api.bots` `/draft`). The finished message is written to Postgres as always; the draft
is only a view of it on the way.

**Redis is an accelerator here, as everywhere.** A draft lives `TTL_S` seconds after
its last word and is cleared once the message lands. A wipe loses nothing but the
animation, and every failure to read or write one is swallowed: a reply is never held
up, and never lost, because its preview could not be shown.
"""

from __future__ import annotations

import json
import time
from typing import Any

from redis.asyncio import Redis

from runtime.observability.logging import get_logger

log = get_logger("events.drafts")

TTL_S = 30
"""A draft nobody has added to in this long is gone — a worker that died mid-reply
leaves nothing behind for long."""


class Drafts:
    def __init__(self, client: Redis, prefix: str) -> None:
        self._client = client
        self._prefix = prefix

    def key(self, bot_id: object) -> str:
        return f"{self._prefix}:draft:{bot_id}"

    async def put(self, bot_id: object, *, run_id: object, step: int, kind: str, text: str) -> None:
        payload = {
            "run_id": str(run_id),
            "step": step,
            "kind": kind,
            "text": text,
            "at": time.time(),
        }
        try:
            await self._client.set(self.key(bot_id), json.dumps(payload), ex=TTL_S)
        except Exception as exc:  # an accelerator: never fail the reply for it
            log.warning("draft.put_failed", bot_id=str(bot_id), error=str(exc)[:200])

    async def clear(self, bot_id: object) -> None:
        try:
            await self._client.delete(self.key(bot_id))
        except Exception as exc:
            log.warning("draft.clear_failed", bot_id=str(bot_id), error=str(exc)[:200])

    async def get(self, bot_id: object) -> dict[str, Any] | None:
        try:
            raw = await self._client.get(self.key(bot_id))
        except Exception as exc:
            log.warning("draft.get_failed", bot_id=str(bot_id), error=str(exc)[:200])
            return None
        if not raw:
            return None
        try:
            found = json.loads(raw)
        except ValueError:
            return None
        return found if isinstance(found, dict) else None
