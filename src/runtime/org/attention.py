"""One rule for what needs the person — badges, pushes, the Inbox and `needs_attention`
all come from here, so they cannot disagree (docs/plans/agent-collaboration.md §4.5).

Before, `needs_attention` was a flag any turn could clear: a check-in starting after
an `ask_user` erased "waiting for you", and a run the reaper gave up on set nothing at
all — the bot just stopped looking busy. Here the flag is a cache of `needs_you(bot)`,
refreshed when something changes, and cleared only when the things it stands for are
resolved.
"""

from __future__ import annotations

import datetime as dt
import uuid
from typing import Any
from zoneinfo import ZoneInfo

from runtime.domain.bots import message_id
from runtime.domain.collab import CollabSettings, in_quiet_hours
from runtime.observability.logging import get_logger
from runtime.org.collab import scope_of, settings_for
from runtime.org.requests import RequestService
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory

log = get_logger("runtime.attention")

STOPPED_TEXT = (
    "I stopped unexpectedly before finishing this. Press Retry, or tell me what to do next."
)


async def refresh(uow: UnitOfWork, bot_id: uuid.UUID) -> bool:
    """Recompute the bot's `needs_attention` from what is actually waiting on the
    person, store it, and return it."""
    waiting = bool(
        await uow.bots.live_pending(bot_id)
        or await uow.vault.live_requests(bot_id)
        or await uow.bots.waiting_on_person(bot_id)
    )
    await uow.bots.set_flags(bot_id, needs_attention=waiting)
    return waiting


PUSH_KIND = {
    "approval": "needs_you",
    "sign_in": "needs_you",
    "question": "needs_you",
    "task": "blocked",
    "dropped": "dropped",
    "budget": "needs_you",
    "task_done": "task_done",
    "review": "review",
    "overdue": "overdue",
    "routine_failed": "routine_failed",
    "agent_reply": "agent_replies",
}
"""Which `notify` choice (`domain.collab`) lets each kind of push through. A reply in
the person's own chat is not listed: it is what they asked for, and always reaches
them — outside quiet hours and the digest."""


async def may_push(uow: UnitOfWork, bot: Any, kind: str, *, now: dt.datetime | None = None) -> bool:
    """Whether a push of `kind` about `bot` goes to the person's phone now.

    No when the scope's `notify` leaves that kind out; no in its quiet hours (in the
    person's own time zone, migration 075); no when the scope collects a digest
    instead, except a reply the person is waiting for. What is not pushed is still in
    the Inbox — this decides only the phone."""
    settings = await settings_for(uow, bot)
    wanted = PUSH_KIND.get(kind)
    if wanted is not None and wanted not in settings.notify:
        return False
    if (
        settings.digest != "off"
        and kind != "reply"
        # Only a project's digest is ever sent (`TaskWatcher._digests`): anywhere else,
        # holding the push for a digest would mean it never arrives.
        and (await scope_of(uow, bot)).kind == "project"
    ):
        return False
    return not await quiet_now(uow, bot, settings, now=now)


async def quiet_now(
    uow: UnitOfWork, bot: Any, settings: CollabSettings, *, now: dt.datetime | None = None
) -> bool:
    if settings.quiet_hours is None:
        return False
    name = await uow.timezones.get(bot.organization_id, getattr(bot, "owner_member_id", None))
    try:
        zone = ZoneInfo(name) if name else dt.UTC
    except Exception:
        zone = dt.UTC
    local = (now or dt.datetime.now(dt.UTC)).astimezone(zone)
    return in_quiet_hours(settings, local.strftime("%H:%M"))


class AttentionService:
    def __init__(self, uow_factory: UnitOfWorkFactory) -> None:
        self._uow = uow_factory
        self._requests = RequestService(uow_factory)

    async def run_abandoned(self, run_id: Any) -> None:
        """The reaper gave up on a run (C4). Say so in the conversation it was pinned
        to, with a Retry, flag the bot, and move its request (`RequestService.abandoned`:
        retried once, quietly, before anyone is told)."""
        run = uuid.UUID(str(run_id))
        request = await self._requests.abandoned(run)
        async with self._uow.transaction() as uow:
            link = await uow.bots.run_link(run)
            if link is None:
                return
            bot = await uow.bots.get(link.bot_id)
            if bot is None:
                return
            if request is not None and request.state == "queued":
                # Retried on its own: nothing to tell anyone yet.
                await uow.bots.set_run_outcome(run, "abandoned", acknowledged=True)
                return
            await uow.bots.add_message(
                message_id(run, 0, "abandoned"),
                bot.id,
                role="error",
                content=STOPPED_TEXT,
                payload={"resume": {"kind": "abandoned", "run_id": str(run)}},
                run_id=run,
                conversation_id=link.conversation_id,
            )
            await uow.bots.set_flags(bot.id, unread=True)
            await refresh(uow, bot.id)
        log.info("attention.run_abandoned", run_id=str(run), bot_id=str(link.bot_id))
