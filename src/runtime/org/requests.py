"""Requests between agents — every ask a row with a state (`bot_requests`, migration 083).

Before this, an agent's message to another was a chat line and a wake, and several
things made it vanish: the wake waited past its limit and was skipped; the person wrote
to the recipient and superseded the turn working on it; the turn failed; a helper parked
for approval and its answer, given later, went nowhere. In each case the asker had been
told "its answer will come to you later" and nobody ever said otherwise.

Now each ask opens a request, and every one of those paths moves it:

    queued ─wake starts─▶ working ─reply─▶ answered
                            │  ├─hand-off turn ends─▶ owned ─task closed─▶ done
                            │  ├─parks a card───────▶ waiting_person ─▶ working
                            │  ├─person interrupts──▶ queued (again, no hop added)
                            │  └─turn fails─────────▶ failed   (asker told and woken)
    queued ─waited too long─▶ dropped   (asker told and woken)

A request is only ever moved by a conditional update (`RequestRepository.move`), so a
reply and a drop racing each other settle it once. A request that is not finished is
listed in the Agents view; one that was dropped or failed stays in the person's Inbox
until someone deals with it — so nothing between agents can disappear silently.
"""

from __future__ import annotations

import datetime as dt
import uuid
from typing import Any

from runtime.domain.collab import CollabSettings
from runtime.domain.groups import wake_id
from runtime.observability.logging import get_logger
from runtime.org.collab import settings_for
from runtime.persistence.repositories.requests import OPEN_STATES, RequestRow
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory

log = get_logger("runtime.requests")

NOTICE_TASK = "request_notice"
"""`bot_wakes.task` of the wake that tells an asker its request was not done: the turn
it starts is told so in its prompt, rather than "here is the answer"."""

OK_ENDS = frozenset({"replied", "noted", "checking_back"})
"""Turn ends after which the work was done (or there was nothing to do)."""
WAITING_ENDS = frozenset(
    {"awaiting_approval", "awaiting_credentials", "human_needed", "asked_person"}
)
"""Turn ends that wait on the person: the request waits with them."""
STOPPED_ENDS = frozenset({"superseded", "stopped"})
"""Turn ends someone else caused: the request goes back in the queue, not to the bin."""
CONTINUING_ENDS = frozenset({"continuing"})
FAILED_ENDS = frozenset(
    {
        "failed",
        "unavailable",
        "abandoned",
        "blocked",
        "stuck",
        "schema_failure",
        "step_budget",
        "computer_unavailable",
        "human_in_control",
        "bot_deleted",
    }
)


def request_id_for(message_id: uuid.UUID) -> uuid.UUID:
    """One request per message that carries it — a replayed step opens nothing new."""
    return uuid.uuid5(uuid.NAMESPACE_URL, f"botrequest:{message_id}")


def _hours(minutes: int) -> str:
    if minutes < 60:
        return f"{minutes} min"
    hours = minutes / 60
    return f"{hours:.0f} h" if hours == int(hours) else f"{hours:.1f} h"


def _quoted(summary: str) -> str:
    return f" (“{summary[:120]}”)" if summary else ""


def notice_text(state: str, recipient: str, summary: str, *, waited: int, reason: str) -> str:
    """What the asker is told, in its own conversation, when its request was not done."""
    if state == "dropped":
        return (
            f"{recipient} was busy for {_hours(waited)} and didn't take this{_quoted(summary)}. "
            "Retry it, or ask someone else."
        )
    why = f": {reason}" if reason else ""
    return (
        f"{recipient} stopped before finishing this{_quoted(summary)}{why}. "
        "Retry it, or ask someone else."
    )


class RequestService:
    def __init__(self, uow_factory: UnitOfWorkFactory) -> None:
        self._uow = uow_factory

    # --- opening ---------------------------------------------------------------------

    @staticmethod
    async def open(
        uow: UnitOfWork,
        *,
        sender: Any | None,
        recipient: Any,
        kind: str,
        message_id: uuid.UUID | None,
        reply_conversation_id: uuid.UUID | None,
        hops: int,
        task_id: uuid.UUID | None = None,
        summary: str = "",
        request_id: uuid.UUID | None = None,
    ) -> uuid.UUID:
        """Open a request, in the caller's transaction (the one that writes the message
        and its wake). It waits for a busy recipient as long as the *recipient's*
        settings say: the recipient's project decides how long its agents may be kept."""
        rid = request_id or request_id_for(message_id or uuid.uuid4())
        waits = (await settings_for(uow, recipient)).wait_for_busy_minutes
        await uow.requests.add(
            rid,
            organization_id=recipient.organization_id,
            project_id=getattr(sender, "project_id", None) or recipient.project_id,
            from_bot_id=sender.id if sender is not None else None,
            to_bot_id=recipient.id,
            kind=kind,
            task_id=task_id,
            message_id=message_id,
            reply_conversation_id=reply_conversation_id,
            summary=summary,
            hops=hops,
            due_at=dt.datetime.now(dt.UTC) + dt.timedelta(minutes=waits),
        )
        return rid

    # --- moving ------------------------------------------------------------------------

    @staticmethod
    async def started(uow: UnitOfWork, request_id: uuid.UUID, run_id: uuid.UUID | None) -> None:
        await uow.requests.move(
            request_id,
            "working",
            run_id=run_id,
            only_from=("queued", "waiting_person", "working"),
        )

    @staticmethod
    async def answered(uow: UnitOfWork, request_id: uuid.UUID) -> None:
        await uow.requests.move(request_id, "answered", reason="")

    @staticmethod
    async def waiting_person(uow: UnitOfWork, run_id: uuid.UUID, what: str) -> None:
        """The run working on a request parked a card for the person: the request waits
        with it, and says on what."""
        link = await uow.bots.run_link(run_id)
        if link is not None and link.request_id is not None:
            await uow.requests.move(
                link.request_id, "waiting_person", reason=what, only_from=("working",)
            )

    async def run_ended(self, run_id: Any, status: str, reply: str = "") -> RequestRow | None:
        """A turn ended: move the request it was working on, by how it ended.

        Called once per turn from the graph's last node, the failure paths and the
        reaper. Returns the request as it now stands, if the run had one."""
        run = uuid.UUID(str(run_id))
        async with self._uow.transaction() as uow:
            link = await uow.bots.run_link(run)
            if link is None:
                return None
            if status in FAILED_ENDS:
                # What a person can resume from (Continue / Retry, `org.attention`).
                await uow.bots.set_run_outcome(run, _outcome(status))
            if link.request_id is None:
                return None
            request = await uow.requests.get(link.request_id)
            if request is None or request.run_id not in (None, run) or not request.open:
                return request
            if status in CONTINUING_ENDS or request.state == "queued":
                # Carrying on in another run; or already put back in the queue (the
                # person interrupted it): nothing more to move.
                return request
            if (
                status in OK_ENDS
                and reply
                and link.source != "helper"
                and request.kind
                in (
                    "helper",
                    "message",
                )
            ):
                # Nobody is waiting on this run for the answer — a helper that parked for
                # approval and was resumed, or carried on in another run; a request
                # resumed after the person's decision — so it is delivered (D5, D6).
                await self._deliver(uow, request, reply, run)
                return await uow.requests.get(request.id)
            if status in OK_ENDS:
                if request.kind == "helper":
                    # The parent waiting on this run collects the answer itself
                    # (`BotService.helper_answered`).
                    return request
                if request.kind == "handoff":
                    await uow.requests.move(request.id, "owned", reason="")
                else:
                    await uow.requests.move(request.id, "done", reason="")
            elif status in WAITING_ENDS:
                await uow.requests.move(request.id, "waiting_person", only_from=("working",))
            elif status in STOPPED_ENDS:
                await self._requeue(uow, request, "interrupted")
            elif status in FAILED_ENDS:
                await self._give_up(uow, request, "failed", reason=_said(status))
            return await uow.requests.get(request.id)

    async def abandoned(self, run_id: Any) -> RequestRow | None:
        """The reaper gave up on a run (its lease expired too often). Its request is
        tried once more, quietly — a deploy or a crashed worker is not the recipient's
        failure — and fails, telling the asker, only if that try is abandoned too."""
        run = uuid.UUID(str(run_id))
        async with self._uow.transaction() as uow:
            link = await uow.bots.run_link(run)
            if link is None:
                return None
            await uow.bots.set_run_outcome(run, "abandoned")
            if link.request_id is None:
                return None
            request = await uow.requests.get(link.request_id)
            if request is None or not request.open:
                return request
            if request.attempts < 1:
                await self._requeue(uow, request, "restarted")
            else:
                await self._give_up(uow, request, "failed", reason="it stopped unexpectedly")
            return await uow.requests.get(request.id)

    async def interrupt(self, uow: UnitOfWork, bot_id: uuid.UUID) -> RequestRow | None:
        """The person stopped a turn the bot was doing for another agent: its request
        goes back in the queue, so it is done after the person's, not lost."""
        for request in await uow.requests.open_for(bot_id):
            if request.state in ("working", "waiting_person"):
                await self._requeue(uow, request, "interrupted")
                return await uow.requests.get(request.id)
        return None

    async def drop(self, request_id: uuid.UUID, reason: str) -> None:
        async with self._uow.transaction() as uow:
            request = await uow.requests.get(request_id)
            if request is not None and request.open:
                await self._give_up(uow, request, "dropped", reason=reason)

    async def fail(self, request_id: uuid.UUID, reason: str) -> None:
        async with self._uow.transaction() as uow:
            request = await uow.requests.get(request_id)
            if request is not None and request.open:
                await self._give_up(uow, request, "failed", reason=reason)

    async def close_for_task(self, uow: UnitOfWork, task_id: uuid.UUID, state: str) -> None:
        """A task closed: the hand-offs and notices about it are finished too."""
        for request in await uow.requests.working_on_task(task_id):
            await uow.requests.move(request.id, state, reason="task closed")

    @staticmethod
    async def tell_owner(
        uow: UnitOfWork, owner: Any, task: Any | None, text: str, *, key: str
    ) -> uuid.UUID:
        """The person changed a task on the board, or a follow-up is due: the bot is
        told, in its chat, as a message that waits until it is free — never superseding
        the turn it is in, nor expiring a card it is waiting on (E2). `key` makes a
        repeated change one notice. `task` None is a notice about several tasks."""
        # Keyed by the owner too: the same change told to a new owner (a task given to
        # A, then to B) is a new notice, not a replay of A's.
        mid = uuid.uuid5(
            uuid.NAMESPACE_URL, f"tasknotice:{owner.id}:{task.id if task else ''}:{key}"
        )
        payload: dict[str, Any] = {"task_notice": True}
        if task is not None:
            payload.update(task_id=str(task.id), task_number=task.number)
        added = await uow.bots.add_message(
            mid,
            owner.id,
            role="user",
            content=text,
            payload=payload,
            conversation_id=await uow.bots.current_chat(owner.id),
        )
        if not added:
            return request_id_for(mid)
        rid = await RequestService.open(
            uow,
            sender=None,
            recipient=owner,
            kind="task_notice",
            message_id=mid,
            reply_conversation_id=None,
            hops=0,
            task_id=task.id if task is not None else None,
            summary=text,
        )
        await uow.groups.add_wake(
            wake_id("person", mid), owner.id, kind="person", hops=0, message_id=mid, request_id=rid
        )
        return rid

    # --- the person's actions (Agents view, Inbox) -------------------------------------------

    async def retry(self, request_id: uuid.UUID) -> RequestRow:
        async with self._uow.transaction() as uow:
            request = await uow.requests.get(request_id)
            if request is None:
                raise LookupError(str(request_id))
            moved = await uow.requests.move(
                request.id,
                "queued",
                reason="retried",
                only_from=("dropped", "failed", "cancelled"),
            )
            fresh = await uow.requests.get(request.id)
            assert fresh is not None
            if not moved:
                # Still open, answered, or retried already (a second press): another
                # delivery would do the work twice.
                return fresh
            await self._wake_again(uow, fresh)
            await uow.requests.mark(request.id, dismissed_at=dt.datetime.now(dt.UTC))
            return fresh

    async def cancel(self, request_id: uuid.UUID) -> RequestRow:
        async with self._uow.transaction() as uow:
            request = await uow.requests.get(request_id)
            if request is None:
                raise LookupError(str(request_id))
            await self.cancel_in(uow, request)
            got = await uow.requests.get(request.id)
            assert got is not None
            return got

    @staticmethod
    async def cancel_in(
        uow: UnitOfWork, request: RequestRow, *, spare: uuid.UUID | None = None
    ) -> Any:
        """Cancel, and stop the recipient if it is working on this right now (E4).

        Returns the recipient it stopped, or None. `spare` is never stopped: the bot
        whose own step cancels the request, which would otherwise end its own turn when
        it is the one working on the ask."""
        if not await uow.requests.move(request.id, "cancelled", reason="cancelled"):
            await uow.requests.mark(request.id, dismissed_at=dt.datetime.now(dt.UTC))
            return None
        for wake in await uow.groups.queued_for(request.to_bot_id):
            if wake.request_id == request.id:
                await uow.groups.cancel_wake(wake.id, "the request was cancelled")
        recipient = await uow.bots.get(request.to_bot_id)
        if (
            recipient is not None
            and recipient.id != spare
            and request.run_id is not None
            and recipient.last_run_id == request.run_id
        ):
            await uow.bots.set_flags(recipient.id, stop_requested=True)
            return recipient
        return None

    async def dismiss(self, request_id: uuid.UUID) -> None:
        async with self._uow.transaction() as uow:
            await uow.requests.mark(request_id, dismissed_at=dt.datetime.now(dt.UTC))

    async def reassign(self, request_id: uuid.UUID, to: Any) -> uuid.UUID:
        """Ask someone else: the old request is cancelled and the same ask goes to `to`
        as a new one, in `to`'s thread with the asker."""
        async with self._uow.transaction() as uow:
            request = await uow.requests.get(request_id)
            if request is None:
                raise LookupError(str(request_id))
            asked = await uow.bots.get_message(request.message_id) if request.message_id else None
            sender = await uow.bots.get(request.from_bot_id) if request.from_bot_id else None
            await self.cancel_in(uow, request)
            await uow.requests.mark(request.id, dismissed_at=dt.datetime.now(dt.UTC))
            mid = uuid.uuid5(request.id, f"reassign:{to.id}")
            payload = dict(asked.payload if asked else {})
            payload.update(
                {
                    "peer": True,
                    "from_bot_id": str(sender.id) if sender else payload.get("from_bot_id"),
                    "from_bot_name": sender.name if sender else payload.get("from_bot_name"),
                }
            )
            await uow.bots.add_message(
                mid,
                to.id,
                role="user",
                content=asked.content if asked else request.summary,
                payload=payload,
            )
            new = await self.open(
                uow,
                sender=sender,
                recipient=to,
                kind=request.kind,
                message_id=mid,
                reply_conversation_id=request.reply_conversation_id,
                hops=request.hops,
                task_id=request.task_id,
                summary=request.summary,
            )
            await uow.groups.add_wake(
                wake_id("message", mid),
                to.id,
                kind="message",
                hops=request.hops,
                from_bot_id=sender.id if sender else None,
                message_id=mid,
                expects_reply=request.kind == "message",
                handoff=request.kind == "handoff",
                request_id=new,
            )
            return new

    # --- internals ---------------------------------------------------------------------

    async def _deliver(
        self, uow: UnitOfWork, request: RequestRow, reply: str, run_id: uuid.UUID
    ) -> None:
        """An answer nobody collected goes back where it was asked from, and wakes the
        asker — the same as `GroupService.relay_reply` does for a message's answer."""
        if not await uow.requests.move(request.id, "answered", reason="answered later"):
            return
        if request.from_bot_id is None:
            return
        asker = await uow.bots.get(request.from_bot_id)
        recipient = await uow.bots.get(request.to_bot_id)
        if asker is None or recipient is None:
            return
        mid = uuid.uuid5(request.id, f"late:{run_id}")
        await uow.bots.add_message(
            mid,
            asker.id,
            role="user",
            content=reply,
            payload={
                "from_bot_id": str(recipient.id),
                "from_bot_name": recipient.name,
                "peer": True,
                "request_id": str(request.id),
                "late": True,
            },
            run_id=run_id,
            conversation_id=request.reply_conversation_id,
        )
        if request.hops + 1 <= (await settings_for(uow, asker)).max_hops:
            await uow.groups.add_wake(
                wake_id("late", mid),
                asker.id,
                kind="message",
                hops=request.hops + 1,
                from_bot_id=recipient.id,
                message_id=mid,
                expects_reply=False,
            )

    async def _requeue(self, uow: UnitOfWork, request: RequestRow, reason: str) -> None:
        moved = await uow.requests.move(
            request.id,
            "queued",
            reason=reason,
            only_from=OPEN_STATES,
            attempts=request.attempts + 1,
        )
        if moved:
            fresh = await uow.requests.get(request.id)
            assert fresh is not None
            await self._wake_again(uow, fresh)
            log.info("request.requeued", request_id=str(request.id), reason=reason)

    @staticmethod
    async def _wake_again(uow: UnitOfWork, request: RequestRow) -> None:
        """A new delivery of the same request — the same message, the same hops (a
        retry is not one more hand-off)."""
        recipient = await uow.bots.get(request.to_bot_id)
        settings = await settings_for(uow, recipient) if recipient is not None else None
        waits = settings.wait_for_busy_minutes if settings else 360
        await uow.requests.mark(
            request.id, due_at=dt.datetime.now(dt.UTC) + dt.timedelta(minutes=waits)
        )
        await uow.groups.add_wake(
            uuid.uuid5(request.id, f"again:{request.attempts}:{request.updated_at.isoformat()}"),
            request.to_bot_id,
            kind="message",
            hops=request.hops,
            from_bot_id=request.from_bot_id,
            message_id=request.message_id,
            expects_reply=request.kind == "message",
            handoff=request.kind == "handoff",
            request_id=request.id,
        )

    async def _give_up(
        self, uow: UnitOfWork, request: RequestRow, state: str, *, reason: str
    ) -> None:
        """Finish a request as dropped or failed, and tell the asker where it asked from
        — waking it, so it can retry or ask someone else rather than wait forever."""
        if not await uow.requests.move(request.id, state, reason=reason):
            return
        log.info("request.gave_up", request_id=str(request.id), state=state, reason=reason)
        if request.from_bot_id is None:
            return
        asker = await uow.bots.get(request.from_bot_id)
        recipient = await uow.bots.get(request.to_bot_id)
        if asker is None or recipient is None:
            return
        settings: CollabSettings = await settings_for(uow, recipient)
        text = notice_text(
            state,
            recipient.name,
            request.summary,
            waited=settings.wait_for_busy_minutes,
            reason=reason,
        )
        mid = uuid.uuid5(request.id, f"notice:{state}:{request.attempts}")
        await uow.bots.add_message(
            mid,
            asker.id,
            role="user",
            content=text,
            payload={
                "from_bot_id": str(recipient.id),
                "from_bot_name": recipient.name,
                "peer": True,
                "request_id": str(request.id),
                "request_notice": state,
            },
            conversation_id=request.reply_conversation_id,
        )
        await uow.groups.add_wake(
            wake_id("notice", mid),
            asker.id,
            kind="message",
            hops=request.hops,
            from_bot_id=recipient.id,
            message_id=mid,
            expects_reply=False,
            task=NOTICE_TASK,
        )


def _outcome(status: str) -> str:
    if status in ("failed", "unavailable", "abandoned"):
        return "failed" if status != "abandoned" else "abandoned"
    return status


def _said(status: str) -> str:
    return {
        "failed": "something went wrong",
        "unavailable": "something it depends on was not answering",
        "abandoned": "it stopped unexpectedly",
        "blocked": "it stopped making progress",
        "stuck": "it got stuck",
        "schema_failure": "it could not decide what to do",
        "step_budget": "it ran out of steps",
        "computer_unavailable": "its computer was not available",
        "human_in_control": "your person took over its screen",
        "bot_deleted": "it was deleted",
    }.get(status, status)
