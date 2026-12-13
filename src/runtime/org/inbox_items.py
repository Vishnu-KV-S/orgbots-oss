"""The person's Inbox — everything across their bots that needs them, in one list (B5).

Derived, not stored: each item is read from the thing it stands for — a card, a
question, a stopped turn, a task, a request, a budget — so it clears itself the moment
that thing is resolved, from wherever it was resolved (the chat, the phone, another
tab). The same sources feed `needs_attention` (`org.attention.refresh`), so the badge, the
Inbox and the bot's dot cannot disagree.

An item's id says what it is — `approval:<pending id>`, `request:<id>`, `signin:<site>` —
which is how `act` finds it again without a table of its own.
"""

from __future__ import annotations

import datetime as dt
import uuid
from dataclasses import dataclass, field
from typing import Any

from runtime.org.collab import scope_bots, settings_for, spend_of
from runtime.persistence.uow import UnitOfWork

ALLOWANCE_WARN = 0.8


@dataclass
class Item:
    id: str
    kind: str
    """approval, sign_in, question, stopped, blocked, review, overdue, request, budget,
    allowance."""
    title: str
    bot_id: uuid.UUID | None
    bot_name: str
    since: dt.datetime
    actions: list[str]
    detail: str = ""
    project_id: uuid.UUID | None = None
    project_name: str = ""
    conversation_id: uuid.UUID | None = None
    extra: dict[str, Any] = field(default_factory=dict)

    def view(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "kind": self.kind,
            "title": self.title,
            "detail": self.detail,
            "bot_id": str(self.bot_id) if self.bot_id else None,
            "bot_name": self.bot_name,
            "project_id": str(self.project_id) if self.project_id else None,
            "project_name": self.project_name or None,
            "conversation_id": str(self.conversation_id) if self.conversation_id else None,
            "since": self.since.isoformat(),
            "actions": self.actions,
            **self.extra,
        }


def _who(bot: Any, asker: str | None) -> str:
    return f"{bot.name} (working for {asker})" if asker else str(bot.name)


async def _asker_of(uow: UnitOfWork, run_id: uuid.UUID | None) -> str | None:
    if run_id is None:
        return None
    link = await uow.bots.run_link(run_id)
    if link is None or link.request_id is None:
        return None
    request = await uow.requests.get(link.request_id)
    asker = await uow.bots.get(request.from_bot_id) if request and request.from_bot_id else None
    return asker.name if asker is not None else None


async def items_for(
    uow: UnitOfWork,
    bots: list[Any],
    *,
    now: dt.datetime | None = None,
) -> list[Item]:
    """Every Inbox item for these bots (the ones the person can see), oldest first."""
    moment = now or dt.datetime.now(dt.UTC)
    projects: dict[uuid.UUID, Any] = {}
    for bot in bots:
        if bot.project_id is not None and bot.project_id not in projects:
            found = await uow.projects.get(bot.project_id)
            if found is not None:
                projects[bot.project_id] = found
    items: list[Item] = []
    sign_ins: dict[str, list[tuple[Any, Any]]] = {}

    for bot in bots:
        project = projects.get(bot.project_id) if bot.project_id else None
        where = {
            "project_id": bot.project_id,
            "project_name": project.name if project else "",
        }
        for pending in await uow.bots.live_pending(bot.id):
            asker = await _asker_of(uow, pending.run_id)
            items.append(
                Item(
                    id=f"approval:{pending.id}",
                    kind="approval",
                    title=f"{_who(bot, asker)} needs approval",
                    detail=pending.reason or str(pending.action.get("type", "")),
                    bot_id=bot.id,
                    bot_name=bot.name,
                    since=pending.created_at,
                    actions=["approve", "always", "deny"],
                    conversation_id=await uow.bots.run_conversation(pending.run_id)
                    if pending.run_id
                    else None,
                    **where,
                )
            )
        for asking in await uow.vault.live_requests(bot.id):
            sign_ins.setdefault(asking.host, []).append((bot, asking))
        for said in await uow.bots.waiting_on_person(bot.id):
            if said.payload.get("kind") == "ask_user":
                items.append(
                    Item(
                        id=f"question:{said.id}",
                        kind="question",
                        title=f"{bot.name} has a question",
                        detail=said.content[:300],
                        bot_id=bot.id,
                        bot_name=bot.name,
                        since=said.created_at,
                        actions=["answer", "open"],
                        conversation_id=said.conversation_id,
                        **where,
                    )
                )
            else:
                resume = dict(said.payload.get("resume") or {})
                kind = str(resume.get("kind") or "")
                items.append(
                    Item(
                        id=f"stopped:{said.id}",
                        kind="stopped",
                        title=_stopped_title(bot.name, kind),
                        detail=said.content[:300],
                        bot_id=bot.id,
                        bot_name=bot.name,
                        since=said.created_at,
                        actions=[
                            "continue" if kind in ("budget", "blocked") else "retry",
                            "dismiss",
                        ],
                        conversation_id=said.conversation_id,
                        **where,
                    )
                )

    # One item per site, however many agents wait to sign in to it (L10).
    for host, waiting in sign_ins.items():
        first_bot, first = waiting[0]
        others = len(waiting) - 1
        items.append(
            Item(
                id=f"signin:{host}",
                kind="sign_in",
                title=f"Sign in to {host}"
                + (f" · {len(waiting)} agents waiting" if others else ""),
                detail=first.purpose.replace("_", " "),
                bot_id=first_bot.id,
                bot_name=first_bot.name,
                since=min(r.created_at for _, r in waiting),
                actions=["sign_in", "use_saved"] if others else ["sign_in"],
                extra={"bots": [str(b.id) for b, _ in waiting]},
            )
        )

    # Tasks: blocked, waiting for the person's review, overdue past the lead.
    seen_projects: set[uuid.UUID] = set()
    for bot in bots:
        if bot.project_id is None or bot.project_id in seen_projects:
            continue
        seen_projects.add(bot.project_id)
        project = projects.get(bot.project_id)
        if project is None:
            continue
        settings = await settings_for(uow, bot)
        wait = dt.timedelta(minutes=settings.escalate_after_minutes)
        for task in await uow.projects.tasks(project.id, open_only=True):
            base = {
                "bot_id": task.owner_bot_id,
                "bot_name": next((b.name for b in bots if b.id == task.owner_bot_id), ""),
                "project_id": project.id,
                "project_name": project.name,
                "extra": {"task_number": task.number},
            }
            if task.status == "blocked":
                why = "a review loop" if task.block_reason == "review loop" else "blocked"
                items.append(
                    Item(
                        id=f"task:{task.id}",
                        kind="blocked",
                        title=f'#{task.number} "{task.title}" is {why}',
                        detail=task.notes.splitlines()[-1] if task.notes else "",
                        since=task.updated_at,
                        actions=["open_task"],
                        **base,
                    )
                )
            elif task.status == "review" and settings.task_needs_person_review:
                items.append(
                    Item(
                        id=f"task:{task.id}",
                        kind="review",
                        title=f'#{task.number} "{task.title}" is ready for your review',
                        since=task.updated_at,
                        actions=["open_task"],
                        **base,
                    )
                )
            elif task.escalated_at is not None and task.escalated_at < moment - wait:
                late = "overdue" if task.due_at and task.due_at < moment else "stale"
                items.append(
                    Item(
                        id=f"task:{task.id}",
                        kind="overdue",
                        title=f'#{task.number} "{task.title}" is {late}',
                        detail="Its owner and the lead were reminded and it has not moved.",
                        since=task.escalated_at,
                        actions=["open_task"],
                        **base,
                    )
                )

    # Requests that were dropped or failed and that nobody has dealt with: those a main
    # agent asked (the person's own assistant) or nobody did (the person's task notices).
    by_id = {b.id: b for b in bots}
    mains = [b.id for b in bots if b.kind == "main"]
    for request in await uow.requests.undismissed_problems(mains):
        to = by_id.get(request.to_bot_id) or await uow.bots.get(request.to_bot_id)
        asker = by_id.get(request.from_bot_id) if request.from_bot_id else None
        told = await settings_for(uow, to) if to is not None else None
        if told is None or ("dropped" not in told.notify and told.on_drop != "tell_asker_and_me"):
            continue
        items.append(
            Item(
                id=f"request:{request.id}",
                kind="request",
                title=f"{to.name if to else 'An agent'} {request.state} a request"
                + (f" from {asker.name}" if asker else ""),
                detail=f"“{request.summary}” — {request.state_reason}",
                bot_id=request.to_bot_id,
                bot_name=to.name if to else "",
                since=request.updated_at,
                actions=["retry", "reassign", "dismiss"],
                project_id=request.project_id,
                conversation_id=request.reply_conversation_id,
            )
        )

    # Budgets at 80% and more (L7), daily allowances at 80% (L11): one item per scope.
    scopes_done: set[str] = set()
    for bot in bots:
        if bot.parent_bot_id is not None:
            continue
        key = str(bot.project_id or bot.id)
        if key in scopes_done:
            continue
        scopes_done.add(key)
        spent = await spend_of(uow, bot, now=moment)
        if spent.warn:
            share = round(spent.share() * 100)
            items.append(
                Item(
                    id=f"budget:{key}",
                    kind="budget",
                    title=f"{'Over' if spent.held else 'Near'} budget: {share}% used",
                    detail="Agents' own turns are held until the budget allows them."
                    if spent.held
                    else "At 100% agents stop starting work on their own.",
                    bot_id=bot.id,
                    bot_name=bot.name,
                    since=moment,
                    actions=["open_settings"],
                    project_id=bot.project_id,
                    project_name=projects[bot.project_id].name
                    if bot.project_id in projects
                    else "",
                )
            )
    for bot in bots:
        settings = await settings_for(uow, bot)
        if not settings.daily_bot_messages:
            continue
        used = await uow.groups.sent_today(bot.id)
        if used >= ALLOWANCE_WARN * settings.daily_bot_messages:
            items.append(
                Item(
                    id=f"allowance:{bot.id}",
                    kind="allowance",
                    title=f"{bot.name} has sent {used} of its "
                    f"{settings.daily_bot_messages} messages to other agents today",
                    detail="At the limit it stops coordinating until tomorrow.",
                    bot_id=bot.id,
                    bot_name=bot.name,
                    since=moment,
                    actions=["raise_limit"],
                    project_id=bot.project_id,
                )
            )
    return sorted(items, key=lambda i: i.since)


def _stopped_title(name: str, kind: str) -> str:
    return {
        "budget": f"{name} ran out of steps",
        "blocked": f"{name} stopped making progress",
        "stuck": f"{name} got stuck",
        "schema": f"{name} couldn't decide what to do",
        "outage": f"{name} paused: something it needs was down",
        "failed": f"{name} stopped with an error",
        "abandoned": f"{name} stopped unexpectedly",
        "missed": f"{name} missed a calendar start",
    }.get(kind, f"{name} stopped")


async def visible_bots(uow: UnitOfWork, organization_id: Any, can_see: Any) -> list[Any]:
    return [b for b in await uow.bots.list_for(organization_id) if can_see(b)]


__all__ = ["Item", "items_for", "scope_bots", "visible_bots"]
