"""The task watcher — follow-ups that keep a weeks-long project from stalling quietly.

A board task had a due date nothing read, an owner that could go quiet for a week, and
an owner that could be deleted with the task still in its name. A hand-off could be
owned and never finished. Nobody heard of any of it. This ticks beside the wake runner
and walks one ladder for each:

    owner nudged ─(escalate_after_minutes)─▶ lead told ─(again)─▶ person's Inbox

for a task past its `due_at`, a task in `todo`/`doing` untouched for `stale_after_hours`,
and an `owned` hand-off untouched as long (L6). Each rung happens once: the marks on the
row (`nudged_at`, `escalated_at`) say how far up it has gone, and any change to the task
clears them (`ProjectRepository.update_task`).

**Batched** (L5): forty tasks going stale on the same day are one message to each
owner, listing theirs, and at most `max_escalations_per_hour` to a project's lead; the
rest wait for the next hour or the digest. Nudges go as queued messages
(`RequestService.tell_owner`): they wait for a busy bot, never supersede it.

It also sends the daily digest push (`digest` setting) and, once a day, deletes finished
requests and wakes past the organization's `retention_days` (L9). Messages are never
deleted: they are the history.
"""

from __future__ import annotations

import asyncio
import contextlib
import datetime as dt
import uuid
from collections import defaultdict
from dataclasses import dataclass, field
from typing import Any
from zoneinfo import ZoneInfo

from runtime.domain.collab import RETENTION_DAYS, CollabSettings
from runtime.domain.roles import role_of
from runtime.observability.logging import get_logger
from runtime.org.attention import may_push
from runtime.org.collab import settings_for
from runtime.org.requests import RequestService
from runtime.persistence.repositories.projects import TaskRow
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory

log = get_logger("runtime.task_watch")

TICK_SECONDS = 60.0
DIGEST_HOURS = {"morning": 8, "evening": 18}


@dataclass
class WatchTick:
    nudged: list[str] = field(default_factory=list)
    """One entry per owner message sent."""
    escalated: list[str] = field(default_factory=list)
    to_person: list[str] = field(default_factory=list)
    reassigned: list[str] = field(default_factory=list)
    digests: int = 0
    pruned: int = 0


def _late(task: TaskRow, settings: CollabSettings, now: dt.datetime) -> str | None:
    """Why a task needs following up — "overdue" or "stale" — or None."""
    if task.due_at is not None and task.due_at < now:
        return "overdue"
    if (
        settings.stale_after_hours
        and task.status in ("todo", "doing")
        and task.owner_bot_id is not None
        and (task.last_activity_at or task.updated_at)
        < now - dt.timedelta(hours=settings.stale_after_hours)
    ):
        return "stale"
    return None


def _ref(task: TaskRow) -> str:
    return f'#{task.number} "{task.title}"'


class TaskWatcher:
    def __init__(self, uow_factory: UnitOfWorkFactory, *, interval_s: float = TICK_SECONDS) -> None:
        self._uow = uow_factory
        self._interval = interval_s
        self._stopping = asyncio.Event()
        self._pruned_on: dt.date | None = None

    async def tick(self, now: dt.datetime | None = None) -> WatchTick:
        moment = now or dt.datetime.now(dt.UTC)
        out = WatchTick()
        async with self._uow.transaction() as uow:
            tasks = await uow.projects.open_tasks_everywhere()
            by_project: dict[uuid.UUID, list[TaskRow]] = defaultdict(list)
            for task in tasks:
                by_project[task.project_id].append(task)
            for project_id, open_tasks in by_project.items():
                await self._project(uow, project_id, open_tasks, moment, out)
            await self._owned(uow, moment, out)
            await self._digests(uow, moment, out)
        if self._pruned_on != moment.date():
            out.pruned = await self.prune(moment)
            self._pruned_on = moment.date()
        return out

    # --- tasks -------------------------------------------------------------------------

    async def _project(
        self,
        uow: UnitOfWork,
        project_id: uuid.UUID,
        tasks: list[TaskRow],
        now: dt.datetime,
        out: WatchTick,
    ) -> None:
        project = await uow.projects.get(project_id)
        if project is None:
            return
        team = await uow.bots.in_project(project_id)
        if not team:
            return
        live = {b.id: b for b in team}
        settings = await settings_for(uow, team[0])
        lead = next((b for b in team if role_of(b) == "lead"), None)
        above = lead or await uow.bots.main_for(project.organization_id, project.owner_member_id)
        wait = dt.timedelta(minutes=settings.escalate_after_minutes)

        nudge: dict[uuid.UUID, list[tuple[TaskRow, str]]] = defaultdict(list)
        escalate: list[tuple[TaskRow, str]] = []
        for task in tasks:
            if task.owner_bot_id is not None and task.owner_bot_id not in live:
                # Its owner was deleted (bots are soft-deleted, so the id stays): the
                # task goes back to the pool and whoever plans the work is told (E3).
                await uow.projects.update_task(task.id, {"owner_bot_id": None, "status": "todo"})
                out.reassigned.append(_ref(task))
                if above is not None:
                    await RequestService.tell_owner(
                        uow,
                        above,
                        task,
                        f'Task {_ref(task)} in "{project.name}" lost its owner (the agent was '
                        "deleted). It is back in todo: give it to someone.",
                        key="owner_gone",
                    )
                continue
            why = _late(task, settings, now)
            if why is None or task.owner_bot_id is None:
                continue
            if task.nudged_at is None:
                nudge[task.owner_bot_id].append((task, why))
            elif task.escalated_at is None and task.nudged_at < now - wait:
                escalate.append((task, why))
            elif task.escalated_at is not None and task.escalated_at < now - wait:
                await self._to_person(uow, project, team[0], task, why, settings, now, out)

        for owner_id, mine in nudge.items():
            owner = live[owner_id]
            lines = "\n".join(f"- {_ref(t)}: {w}" for t, w in mine)
            await RequestService.tell_owner(
                uow,
                owner,
                mine[0][0] if len(mine) == 1 else None,
                f'Reminder from the "{project.name}" board — these need you:\n{lines}\n'
                "Move each along with update_task, or say what is in the way.",
                key=f"nudge:{now:%Y%m%d%H%M}",
            )
            for task, _ in mine:
                await uow.projects.update_task(task.id, {"nudged_at": now})
            out.nudged.append(owner.name)

        if escalate and above is not None:
            hour_ago = now - dt.timedelta(hours=1)
            recent = sum(1 for t in tasks if t.escalated_at and t.escalated_at > hour_ago)
            room = max(0, settings.max_escalations_per_hour - recent)
            sent, held = escalate[:room], escalate[room:]
            if sent:
                lines = "\n".join(
                    f"- {_ref(t)} ({w}), owner {live[t.owner_bot_id].name}"  # type: ignore[index]
                    for t, w in sent
                )
                await RequestService.tell_owner(
                    uow,
                    above,
                    None,
                    f'Tasks in "{project.name}" whose owners did not move them after a '
                    f"reminder:\n{lines}\nUnblock them, re-plan, or give them to someone else.",
                    key=f"escalate:{project.id}:{now:%Y%m%d%H%M}",
                )
                for task, _ in sent:
                    await uow.projects.update_task(task.id, {"escalated_at": now})
                out.escalated.extend(_ref(t) for t, _ in sent)
            if held:
                log.info("task_watch.escalations_held", project=str(project.id), held=len(held))

    async def _to_person(
        self,
        uow: UnitOfWork,
        project: Any,
        bot: Any,
        task: TaskRow,
        why: str,
        settings: CollabSettings,
        now: dt.datetime,
        out: WatchTick,
    ) -> None:
        """The last rung: the task is an Inbox item (`org.attention`, derived from the
        marks), and — once, and only if the scope's `notify` has `overdue` — a push."""
        key = uuid.uuid5(task.id, f"overdue:{task.escalated_at}")
        if await may_push(uow, bot, "overdue", now=now):
            await uow.push.notify(
                key,
                project.organization_id,
                bot_id=task.owner_bot_id,
                kind="overdue",
                title=f"{project.name}: task #{task.number} is {why}",
                body=task.title[:240],
                url=f"/?project={project.id}",
                member_id=project.owner_member_id,
            )
        out.to_person.append(_ref(task))

    # --- owned hand-offs (L6) ------------------------------------------------------------

    async def _owned(self, uow: UnitOfWork, now: dt.datetime, out: WatchTick) -> None:
        for request in await uow.requests.owned_stale(now - dt.timedelta(hours=1)):
            owner = await uow.bots.get(request.to_bot_id)
            if owner is None:
                continue
            settings = await settings_for(uow, owner)
            if not settings.stale_after_hours:
                continue
            idle = now - request.updated_at
            if idle < dt.timedelta(hours=settings.stale_after_hours):
                continue
            wait = dt.timedelta(minutes=settings.escalate_after_minutes)
            if request.nudged_at is None:
                await RequestService.tell_owner(
                    uow,
                    owner,
                    None,
                    f"You took over this a while ago and it is still open: “{request.summary}”. "
                    "Finish it, or say what is in the way.",
                    key=f"owned:{request.id}",
                )
                await uow.requests.mark(request.id, nudged_at=now)
                out.nudged.append(owner.name)
            elif request.escalated_at is None and request.nudged_at < now - wait:
                asker = await uow.bots.get(request.from_bot_id) if request.from_bot_id else None
                if asker is not None:
                    await RequestService.tell_owner(
                        uow,
                        asker,
                        None,
                        f"{owner.name} took over “{request.summary}” and has not finished it. "
                        "Check on it, or give it to someone else.",
                        key=f"owned-up:{request.id}",
                    )
                await uow.requests.mark(request.id, escalated_at=now)
                out.escalated.append(request.summary[:60])

    # --- the digest -----------------------------------------------------------------------

    async def _digests(self, uow: UnitOfWork, now: dt.datetime, out: WatchTick) -> None:
        """One summary push a day per project that asked for one, at 8:00 or 18:00 in its
        person's time zone — instead of a push for each thing."""
        for org_id, project in await self._digest_projects(uow):
            settings = await settings_for(uow, _ScopeOf(org_id, project.id))
            hour = DIGEST_HOURS.get(settings.digest)
            if hour is None:
                continue
            zone_name = await uow.timezones.get(project.organization_id, project.owner_member_id)
            try:
                local = now.astimezone(ZoneInfo(zone_name) if zone_name else dt.UTC)
            except Exception:
                local = now
            if local.hour != hour:
                continue
            tasks = await uow.projects.tasks(project.id)
            week = now - dt.timedelta(days=7)
            done = sum(1 for t in tasks if t.status == "done" and t.done_at and t.done_at > week)
            blocked = sum(1 for t in tasks if t.status == "blocked")
            review = sum(1 for t in tasks if t.status == "review")
            overdue = sum(
                1
                for t in tasks
                if t.due_at and t.due_at < now and t.status not in ("done", "cancelled")
            )
            await uow.push.notify(
                uuid.uuid5(project.id, f"digest:{local:%Y-%m-%d}:{settings.digest}"),
                org_id,
                bot_id=None,
                kind="digest",
                title=f"{project.name}: today",
                body=f"{done} done this week · {blocked} blocked · {review} in review · "
                f"{overdue} overdue",
                url=f"/?project={project.id}",
                member_id=project.owner_member_id,
            )
            out.digests += 1

    @staticmethod
    async def _digest_projects(uow: UnitOfWork) -> list[tuple[uuid.UUID, Any]]:
        from sqlalchemy import text

        rows = (
            await uow.session.execute(
                text(
                    # The project's own choice, or else its organization's default.
                    "SELECT p.id FROM bot_projects p "
                    "LEFT JOIN org_policies o ON o.organization_id = p.organization_id "
                    "WHERE p.deleted_at IS NULL AND COALESCE(p.settings->>'digest', "
                    "o.collab->'defaults'->>'digest', 'off') <> 'off'"
                )
            )
        ).all()
        found: list[tuple[uuid.UUID, Any]] = []
        for row in rows:
            project = await uow.projects.get(row.id)
            if project is not None:
                found.append((project.organization_id, project))
        return found

    # --- retention (L9) ------------------------------------------------------------------

    async def prune(self, now: dt.datetime) -> int:
        """Delete finished requests and wakes older than the retention period. Open ones
        are kept however old: they are work nobody has finished."""
        from sqlalchemy import text

        gone = 0
        async with self._uow.transaction() as uow:
            rows = (
                await uow.session.execute(text("SELECT organization_id, collab FROM org_policies"))
            ).all()
            kept = {r.organization_id: dict(r.collab or {}) for r in rows}
            for org in (await uow.session.execute(text("SELECT id FROM organizations"))).all():
                days = int(kept.get(org.id, {}).get("retention_days") or RETENTION_DAYS)
                before = now - dt.timedelta(days=days)
                gone += await uow.requests.prune(before, organization_id=org.id)
                gone += await uow.groups.prune_wakes(before, organization_id=org.id)
        return gone

    async def run_forever(self) -> None:
        while not self._stopping.is_set():
            try:
                await self.tick()
            except Exception:
                log.exception("task_watch.tick_failed")
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(self._stopping.wait(), timeout=self._interval)

    def stop(self) -> None:
        self._stopping.set()


@dataclass(frozen=True)
class _ScopeOf:
    """A project, as `settings_for` reads a bot: its organization and project."""

    organization_id: uuid.UUID
    project_id: uuid.UUID
    kind: str = "bot"
    parent_bot_id: None = None
