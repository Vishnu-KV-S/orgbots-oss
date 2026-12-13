"""Which collaboration settings a bot works under (`domain.collab`).

1. A **project agent** works under its project's settings.
2. A **main agent and its helpers** work under the main agent's own.
3. Anyone else — a person's own bot — under the defaults.

Each over the organization's defaults, held to its ceilings. A request between two
scopes (a main agent asking a project agent) uses the *recipient's* settings for how long
it waits and what the person hears, and the *sender's* for how much it may send: each side
is governed by whoever is answerable for it.
"""

from __future__ import annotations

import datetime as dt
import uuid
from dataclasses import dataclass
from typing import Any

from runtime.domain.collab import CollabSettings, Source, resolve
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory


@dataclass(frozen=True, slots=True)
class Scope:
    """Where a bot's settings are kept."""

    kind: str
    """`project`, `main` or `personal`."""
    id: uuid.UUID | None
    """The project's id, or the main agent's; None for personal."""


async def scope_of(uow: UnitOfWork, bot: Any) -> Scope:
    if getattr(bot, "project_id", None) is not None:
        return Scope("project", bot.project_id)
    if getattr(bot, "parent_bot_id", None) is not None:
        # A helper is made with kind "bot": it works under whatever the top of its
        # helper tree works under — a main agent's settings, or its project's.
        top = await uow.bots.get(await uow.bots.top_of(bot.id))
        if top is not None and top.id != bot.id:
            return await scope_of(uow, top)
    if getattr(bot, "kind", "bot") == "main":
        return Scope("main", bot.id)
    return Scope("personal", None)


async def stored(uow: UnitOfWork, scope: Scope) -> dict[str, Any]:
    if scope.kind == "project" and scope.id is not None:
        project = await uow.projects.get(scope.id)
        return dict((project.settings if project else None) or {})
    if scope.kind == "main" and scope.id is not None:
        main = await uow.bots.get(scope.id)
        return dict(main.settings if main else {})
    return {}


async def settings_for(uow: UnitOfWork, bot: Any) -> CollabSettings:
    """The settings `bot` works under, inside a unit of work the caller holds."""
    found, _ = await settings_with_sources(uow, bot)
    return found


async def settings_with_sources(
    uow: UnitOfWork, bot: Any
) -> tuple[CollabSettings, dict[str, Source]]:
    scope = await scope_of(uow, bot)
    org = await uow.policies.collab(bot.organization_id)
    return resolve(await stored(uow, scope), org)


class CollabService:
    def __init__(self, uow_factory: UnitOfWorkFactory) -> None:
        self._uow = uow_factory

    async def for_bot(self, bot: Any) -> CollabSettings:
        async with self._uow() as uow:
            return await settings_for(uow, bot)


async def scope_bots(uow: UnitOfWork, bot: Any) -> list[Any]:
    """Every live bot that works under the same settings as `bot`."""
    scope = await scope_of(uow, bot)
    if scope.kind == "project" and scope.id is not None:
        return list(await uow.bots.in_project(scope.id))
    if scope.kind == "main" and scope.id is not None:
        ids = [scope.id, *await uow.bots.descendants(scope.id)]
        return list(await uow.bots.get_many(ids))
    return [bot]


@dataclass(frozen=True, slots=True)
class Spend:
    """What a scope's agents spent, in cents, against its budget (L7)."""

    today: int
    month: int
    daily_cap: int | None
    monthly_cap: int | None

    def share(self) -> float:
        """The larger of the two fractions used; 0 when no budget is set."""
        # A budget of 0 is set, not absent: it holds everything (100%).
        parts = [
            spent / cap if cap > 0 else 1.0
            for spent, cap in ((self.today, self.daily_cap), (self.month, self.monthly_cap))
            if cap is not None
        ]
        return max(parts, default=0.0)

    @property
    def warn(self) -> bool:
        return self.share() >= 0.8

    @property
    def held(self) -> bool:
        return self.share() >= 1.0


async def spend_of(uow: UnitOfWork, bot: Any, *, now: dt.datetime | None = None) -> Spend:
    """The scope's spend today and this month (UTC), metered from the usage records the
    gateway writes for every model call (`usage_ledger`). Zero work when no budget is
    set, which is the default."""
    settings = await settings_for(uow, bot)
    if settings.budget_daily_cents is None and settings.budget_monthly_cents is None:
        return Spend(0, 0, None, None)
    moment = now or dt.datetime.now(dt.UTC)
    names = [b.actor_name for b in await scope_bots(uow, bot)]
    actors = list((await uow.usage.actor_ids_by_name(bot.organization_id, names)).values())
    day = moment.replace(hour=0, minute=0, second=0, microsecond=0)
    month = day.replace(day=1)
    today = await uow.usage.totals(bot.organization_id, since=day, actor_ids=actors)
    this_month = await uow.usage.totals(bot.organization_id, since=month, actor_ids=actors)
    return Spend(
        today=today.cost_cents,
        month=this_month.cost_cents,
        daily_cap=settings.budget_daily_cents,
        monthly_cap=settings.budget_monthly_cents,
    )
