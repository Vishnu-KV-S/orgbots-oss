"""The wake runner — queued deliveries become bot turns when their bot is free.

A message from one bot to another, a group message that named a bot, and a check-in a
bot set itself (`check_back`, held until its `due_at`) are queued (`bot_wakes`) rather
than started: a bot running two turns at once would fight itself
for its screen, and a teammate's message must not supersede the work the person gave
it. So the oldest delivery of each free bot starts (`BotManager.start_wake`), busy
bots keep theirs — "free" is `BotManager.busy`, the same test a routine waits on — and
a delivery that has waited too long is dropped, with the reason on the row. How long is
the recipient's `wait_for_busy_minutes` for a request between agents (its `due_at`),
`MAX_WAIT_HOURS` otherwise. A dropped or failed request tells its asker
(`RequestService.drop`), so nobody waits for an answer that is not coming.

A delivery is claimed with a conditional update before its run starts, so of two
runners exactly one starts it; the run is idempotent on the delivery's id as well.
"""

from __future__ import annotations

import asyncio
import contextlib
import datetime as dt
from dataclasses import dataclass, field

from runtime.domain.groups import MAX_WAIT_HOURS
from runtime.observability.logging import get_logger
from runtime.org.collab import settings_for
from runtime.org.requests import RequestService
from runtime.persistence.repositories.groups import WakeRow
from runtime.persistence.uow import UnitOfWorkFactory
from runtime.runtime.bots import BotManager, BotNotFoundError

log = get_logger("runtime.wakes")

TICK_SECONDS = 5.0
"""Bots waiting on each other feel slow at the routine runner's 20 seconds."""


@dataclass
class WakeTick:
    started: int = 0
    skipped: int = 0
    waiting: list[str] = field(default_factory=list)


class WakeRunner:
    def __init__(
        self, uow_factory: UnitOfWorkFactory, bots: BotManager, *, interval_s: float = TICK_SECONDS
    ) -> None:
        self._uow = uow_factory
        self._bots = bots
        self._interval = interval_s
        self._stopping = asyncio.Event()
        self._requests = RequestService(uow_factory)

    async def tick(self, now: dt.datetime | None = None) -> WakeTick:
        moment = now or dt.datetime.now(dt.UTC)
        out = WakeTick()
        async with self._uow() as uow:
            queued = await uow.groups.queued_wakes()
        seen: set[object] = set()
        for wake in queued:
            if wake.bot_id in seen:
                continue
            seen.add(wake.bot_id)
            await self._start_one(wake, moment, out)
        return out

    async def _skip(self, wake: WakeRow, reason: str, out: WakeTick) -> None:
        async with self._uow.transaction() as uow:
            claimed = await uow.groups.claim_wake(wake.id)
            if claimed:
                await uow.groups.finish_wake(wake.id, status="skipped", run_id=None, detail=reason)
                out.skipped += 1
        if claimed and wake.request_id is not None:
            await self._requests.drop(wake.request_id, reason)

    async def _kept_waiting(self, bot: object, wake: WakeRow, now: dt.datetime) -> bool:
        async with self._uow() as uow:
            limit = (await settings_for(uow, bot)).max_queue_wait_minutes
        return now - wake.created_at > dt.timedelta(minutes=limit)

    async def _waited_too_long(self, wake: WakeRow, now: dt.datetime) -> tuple[bool, str]:
        if wake.request_id is not None:
            async with self._uow() as uow:
                request = await uow.requests.get(wake.request_id)
            if request is not None and request.due_at is not None:
                minutes = int((request.due_at - request.updated_at).total_seconds() // 60)
                hours = f"{minutes // 60} hours" if minutes >= 60 else f"{minutes} minutes"
                return now > request.due_at, hours
        # A check-in has waited only since it fell due, not since it was set.
        late = now - (wake.due_at or wake.created_at) > dt.timedelta(hours=MAX_WAIT_HOURS)
        return late, f"{MAX_WAIT_HOURS} hours"

    async def _start_one(self, wake: WakeRow, now: dt.datetime, out: WakeTick) -> None:
        try:
            bot = await self._bots.get(wake.bot_id)
        except BotNotFoundError:
            await self._skip(wake, "the bot was deleted", out)
            return
        reason = await self._bots.busy(bot, person=wake.kind == "person")
        if (
            reason == "working"
            and wake.kind == "person"
            # The person's own message only: a board notice or an outage retry waits
            # for the bot like any delivery, never superseding its turn (E2).
            and wake.request_id is None
            and not wake.task
            and await self._kept_waiting(bot, wake, now)
        ):
            # L8: the person has waited `max_queue_wait_minutes` behind a turn for
            # another agent — that turn yields (its request re-queued) and theirs starts.
            await self._bots.interrupt(bot.id)
            out.started += 1
            return
        if reason is not None:
            late, waited = await self._waited_too_long(wake, now)
            if late:
                await self._skip(wake, f"{bot.name} was {reason} for {waited}", out)
            else:
                out.waiting.append(f"{bot.name}: {reason}")
            return
        async with self._uow.transaction() as uow:
            if not await uow.groups.claim_wake(wake.id):
                return
        try:
            sent = await self._bots.start_wake(wake)
        except Exception as exc:
            log.exception("wake.start_failed", wake_id=str(wake.id))
            async with self._uow.transaction() as uow:
                await uow.groups.finish_wake(
                    wake.id, status="skipped", run_id=None, detail=f"{type(exc).__name__}: {exc}"
                )
            out.skipped += 1
            if wake.request_id is not None:
                await self._requests.fail(wake.request_id, "it could not start")
            return
        async with self._uow.transaction() as uow:
            await uow.groups.finish_wake(
                wake.id,
                status="started" if sent.admitted else "skipped",
                run_id=sent.run_id,
                detail=sent.refusal_reason or "",
            )
        if sent.admitted:
            out.started += 1
        elif wake.request_id is not None:
            await self._requests.fail(wake.request_id, sent.refusal_reason or "it was refused")

    async def run_forever(self) -> None:
        while not self._stopping.is_set():
            try:
                await self.tick()
            except Exception:
                log.exception("wake.tick_failed")
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(self._stopping.wait(), timeout=self._interval)

    def stop(self) -> None:
        self._stopping.set()
