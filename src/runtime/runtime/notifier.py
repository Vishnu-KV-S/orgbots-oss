"""The notifier — the outbox of notifications becomes pushes to the person's devices.

A bot that replies, asks, parks an approval or wants sign-in details writes a row in
`bot_notifications` in the same transaction as the line in its conversation
(`org.bots.BotService`). This loop sends what is unsent to every subscribed device of
that organization (`gateway.push`) and stamps it; a device whose push service says it
is gone is unsubscribed. A notification older than `STALE` is stamped without being
sent — "your bot replied" two days late is noise, not news.

It runs in the worker beside the dispatcher. A runtime with no subscriptions still
stamps its notifications, so the outbox never grows.

**On an iPhone** (migration 080) a note also carries the agent's name and the person's
badge (how many agents wait on them), and skips anyone who muted that agent. A note
that means an agent is waiting on the person — an approval, a sign-in, a question —
goes to a phone that can show Live Activities as one: started on the Lock Screen and in
the Dynamic Island, or updated if that agent already has one there, with the alert in
it (one buzz, not two). Each round also ends the activities with nothing left to show:
the agent no longer waits, or the turn someone was watching is over.
"""

from __future__ import annotations

import asyncio
import contextlib
import datetime as dt
from dataclasses import dataclass
from typing import Any

from runtime.gateway.fcm import PREFIX as FCM_PREFIX
from runtime.gateway.fcm import apple_time
from runtime.gateway.push import PushSender
from runtime.gateway.vault import VaultUnavailableError
from runtime.observability.logging import get_logger
from runtime.persistence.repositories.push import URGENT_KINDS, LiveTokenRow, NotificationRow
from runtime.persistence.uow import UnitOfWorkFactory

log = get_logger("runtime.notifier")

QUIETABLE = ("reply", "task")
"""Notes a device's level can quiet or hold back: news, not a need."""

TICK_SECONDS = 3.0
STALE = dt.timedelta(hours=12)
END_RETRY = dt.timedelta(hours=1)
"""How long a Live Activity's end is tried again when its push doesn't go."""
START_WAIT = dt.timedelta(minutes=2)
"""How long a card just started is waited for: until the phone sends its token, the
server cannot see it, and starting another would leave two (the older one for good)."""


@dataclass
class NotifyTick:
    sent: int = 0
    pushed: int = 0
    gone: int = 0


class Notifier:
    def __init__(self, uow_factory: UnitOfWorkFactory, sender: PushSender) -> None:
        self._uow = uow_factory
        self._sender = sender
        self._stopping = asyncio.Event()
        self._started: dict[str, dt.datetime] = {}
        """Phones (by endpoint) sent a new Needs you card whose token has not come yet."""

    async def tick(self, now: dt.datetime | None = None) -> NotifyTick:
        moment = now or dt.datetime.now(dt.UTC)
        out = NotifyTick()
        async with self._uow() as uow:
            pending = await uow.push.unsent()
        for note in pending:
            badges: dict[object, int] = {}
            live: dict[object, list[LiveTokenRow]] = {}
            name = ""
            waited = True
            async with self._uow.transaction() as uow:
                if not await uow.push.sent(note.id):
                    continue  # another notifier took it
                devices = (
                    []
                    if moment - note.created_at > STALE
                    else await uow.push.subscriptions(
                        note.organization_id,
                        note.member_id,
                        bot_id=note.bot_id,
                        promotional=note.promotional,
                    )
                )
                if note.kind in QUIETABLE and note.bot_id is not None:
                    waited = await uow.push.person_waiting(note.bot_id, moment)
                phones = [d for d in devices if d.endpoint.startswith(FCM_PREFIX)]
                for member in {d.member_id for d in phones}:
                    badges[member] = await uow.push.waiting(note.organization_id, member)
                if note.bot_id is not None and phones:
                    bot = await uow.bots.get(note.bot_id)
                    name = bot.name if bot is not None else ""
                    if note.kind in URGENT_KINDS:
                        for row in await uow.push.live_tokens([d.id for d in phones], note.bot_id):
                            live.setdefault(row.subscription_id, []).append(row)
            out.sent += 1
            payload: dict[str, Any] = {
                "title": note.title,
                "body": note.body,
                "url": note.url,
                "tag": f"bot-{note.bot_id}" if note.bot_id else note.kind,
                "kind": note.kind,
                # The app puts the agent's face and name on it, and answers it in place.
                "bot_id": str(note.bot_id) if note.bot_id else None,
                "bot_name": name or None,
            }
            for device in devices:
                quiet = False
                if note.kind in QUIETABLE:
                    # The device's level: "needed" hears no news; "waiting" hears it ring
                    # only when the person is waiting on that agent, else silently.
                    if device.level == "needed":
                        continue
                    quiet = device.level == "waiting" and not waited
                waiting_here = badges.get(device.member_id, 0)
                if await self._as_live(
                    device.endpoint,
                    note,
                    name,
                    live.get(device.id, []),
                    more=max(waiting_here - 1, 0),
                ):
                    out.pushed += 1
                    continue
                sent = dict(payload)
                if device.endpoint.startswith(FCM_PREFIX):
                    sent["badge"] = waiting_here
                if quiet:
                    sent["quiet"] = "1"
                try:
                    outcome = await self._sender.send(device, sent)
                except VaultUnavailableError:
                    # A browser's VAPID key is locked away; a phone needs none, so the
                    # note still goes to the member's other devices.
                    log.warning("notifier.no_key", device=str(device.id))
                    continue
                async with self._uow.transaction() as uow:
                    if outcome == "gone":
                        await uow.push.drop(device.id)
                        out.gone += 1
                    else:
                        await uow.push.delivered(device.id, outcome == "ok")
                        out.pushed += outcome == "ok"
        await self._end_finished()
        return out

    async def _as_live(
        self,
        endpoint: str,
        note: NotificationRow,
        name: str,
        tokens: list[LiveTokenRow],
        *,
        more: int = 0,
    ) -> bool:
        """Show an urgent note on this phone's one Needs you card: an update to the card
        already there (whichever agent it showed: the newest need comes first, with how
        many more wait), else a new card. False when the phone has neither token (it gets
        the plain notification) or Apple refused."""
        if note.bot_id is None or not tokens or note.kind not in URGENT_KINDS:
            return False
        state = self._state(note, name, more)
        alert = {"title": note.title, "body": note.body}
        running = next(
            (t for t in tokens if t.kind == "activity" and t.purpose == "needs_you"), None
        )
        now = dt.datetime.now(dt.UTC)
        if running is not None:
            self._started.pop(endpoint, None)
            outcome = await self._sender.fcm.live(
                endpoint, running.token, "update", state=state, alert=alert
            )
            if outcome == "ok":
                if running.bot_id != note.bot_id:
                    async with self._uow.transaction() as uow:
                        await uow.push.show_on_live(running, note.bot_id)
                return True
            if outcome == "failed":
                # The card is still there, only this push didn't go: a plain note now,
                # not a second card.
                return False
            async with self._uow.transaction() as uow:
                await uow.push.drop_live(running)
        start = next((t for t in tokens if t.kind == "start"), None)
        if start is None:
            return False
        if now - self._started.get(endpoint, now - START_WAIT) < START_WAIT:
            # A card went out moments ago and the phone has not said its token yet:
            # a plain notification now, not a second card nobody could end.
            return False
        outcome = await self._sender.fcm.live(
            endpoint,
            start.token,
            "start",
            state=state,
            attributes={"botId": str(note.bot_id), "botName": name, "purpose": "needs_you"},
            alert=alert,
        )
        if outcome == "gone":
            async with self._uow.transaction() as uow:
                await uow.push.drop_live(start)
        if outcome == "ok":
            # Kept only while it matters: a phone that never sends a token is not
            # remembered for good.
            self._started = {e: t for e, t in self._started.items() if now - t < START_WAIT}
            self._started[endpoint] = now
        return outcome == "ok"

    @staticmethod
    def _state(note: NotificationRow, name: str, more: int) -> dict[str, Any]:
        """A Needs you card's content: the agent it shows (the card's own attributes name
        the first one only), what it needs, and how many more agents wait."""
        query = dict(p.split("=", 1) for p in note.url.partition("?")[2].split("&") if "=" in p)
        return {
            "kind": note.kind,
            "title": note.title,
            "body": note.body,
            "pendingId": query.get("pending"),
            "since": apple_time(note.created_at.timestamp()),
            "more": more,
            "botId": str(note.bot_id),
            "botName": name,
        }

    async def _end_finished(self) -> None:
        """Move on or end the Live Activities with nothing left to show: a Needs you card
        whose agent was answered shows the next agent waiting, if any; any other is ended,
        and its token forgotten."""
        async with self._uow() as uow:
            done = await uow.push.finished_activities()
        for row in done:
            if row.purpose == "needs_you" and await self._next_on(row):
                continue
            state = {
                "kind": "done",
                "title": "All set" if row.purpose == "needs_you" else "Done",
                "body": "",
                "pendingId": None,
                "since": apple_time(dt.datetime.now(dt.UTC).timestamp()),
                "more": 0,
            }
            outcome = await self._sender.fcm.live(row.endpoint, row.token, "end", state=state)
            # A push that didn't go is tried again next round, for an hour; an activity
            # Apple no longer knows (or one that long past) is simply forgotten.
            recent = row.updated_at is not None and (
                row.updated_at > dt.datetime.now(dt.UTC) - END_RETRY
            )
            if outcome == "failed" and recent:
                continue
            async with self._uow.transaction() as uow:
                await uow.push.drop_live(row)

    async def _next_on(self, row: LiveTokenRow) -> bool:
        """Show the next agent still waiting on this card's person; False with none."""
        async with self._uow() as uow:
            need = await uow.push.next_need(row.subscription_id, row.bot_id)
            if need is None or need.bot_id is None:
                return False
            bot = await uow.bots.get(need.bot_id)
            waiting = await uow.push.waiting(need.organization_id, need.member_id)
        state = self._state(need, bot.name if bot is not None else "", max(waiting - 1, 0))
        outcome = await self._sender.fcm.live(row.endpoint, row.token, "update", state=state)
        if outcome != "ok":
            return False
        async with self._uow.transaction() as uow:
            await uow.push.show_on_live(row, need.bot_id)
        return True

    async def run_forever(self) -> None:
        while not self._stopping.is_set():
            try:
                await self.tick()
            except Exception:
                log.exception("notifier.tick_failed")
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(self._stopping.wait(), timeout=TICK_SECONDS)

    def stop(self) -> None:
        self._stopping.set()
