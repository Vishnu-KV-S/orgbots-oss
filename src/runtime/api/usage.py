"""`/v1/usage` — how many tokens the organization's bots have used, and on what.

Read from the usage ledger (`persistence.repositories.usage`), which the model gateway
writes one row into per call: the tokens the provider reported (uncached input, output,
cache reads and cache writes) and what the call cost.

**Who sees what.** An admin (or the one person of a runtime without members) sees the
whole organization: every bot, and the calls no bot made — departments' actors, deleted
bots — under "other". Anyone else sees the bots they can see (`domain.members.can_see`)
and totals summed over those alone, so the page never shows a number made of work they
may not look at.
"""

from __future__ import annotations

import datetime as dt
import uuid
from typing import Any
from uuid import UUID

from fastapi import APIRouter, HTTPException, Query, Request

from runtime.api.bots import _bot_or_404, _organization, _uow
from runtime.api.identity import current_member
from runtime.domain.levels import level_of
from runtime.domain.members import can_see
from runtime.persistence.repositories.bots import BotRow
from runtime.persistence.repositories.usage import UsageTotals

router = APIRouter(prefix="/v1/usage", tags=["usage"])

MAX_DAYS = 366


def _since(days: int) -> dt.datetime | None:
    """`days` back from now, at midnight UTC; 0 for all time."""
    if days <= 0:
        return None
    today = dt.datetime.now(dt.UTC).replace(hour=0, minute=0, second=0, microsecond=0)
    return today - dt.timedelta(days=days - 1)


def _daily(
    rows: list[tuple[dt.date, UsageTotals]], since: dt.datetime | None
) -> list[dict[str, Any]]:
    """One entry per day from `since` (or the first day with usage) to today, the days
    without usage at zero, so a chart's x axis is time and not just the busy days."""
    found = dict(rows)
    if not found and since is None:
        return []
    first = since.date() if since is not None else min(found)
    last = dt.datetime.now(dt.UTC).date()
    if found:
        last = max(last, max(found))
    out: list[dict[str, Any]] = []
    day = first
    while day <= last:
        out.append({"day": day.isoformat(), **found.get(day, UsageTotals()).view()})
        day += dt.timedelta(days=1)
    return out


def _bot_head(bot: BotRow) -> dict[str, Any]:
    return {
        "bot_id": str(bot.id),
        "name": bot.name,
        "label": bot.label,
        "avatar": bot.avatar,
        "level": level_of(bot),
    }


async def _scope(request: Request) -> tuple[uuid.UUID, list[BotRow], bool]:
    """The organization, the bots the caller may see, and whether they see all of it."""
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request)() as uow:
        bots = [b for b in await uow.bots.list_for(org) if can_see(member, b)]
    return org, bots, member is None or member.is_admin


@router.get("")
async def usage(
    request: Request, days: int = Query(default=30, ge=0, le=MAX_DAYS)
) -> dict[str, Any]:
    """Tokens and spend over the last `days` days (0: all time): the totals, per bot,
    per day and per model."""
    org, bots, everything = await _scope(request)
    since = _since(days)
    async with _uow(request)() as uow:
        by_name = await uow.usage.actor_ids_by_name(org, [b.actor_name for b in bots])
        actors = None if everything else list(by_name.values())
        totals = await uow.usage.totals(org, since=since, actor_ids=actors)
        per_actor = await uow.usage.by_actor(org, since=since, actor_ids=actors)
        daily = await uow.usage.daily(org, since=since, actor_ids=actors)
        models = await uow.usage.by_model(org, since=since, actor_ids=actors)

    bot_by_actor = {by_name[b.actor_name]: b for b in bots if b.actor_name in by_name}
    used = {actor_id: t for actor_id, _, t in per_actor}
    rows: list[dict[str, Any]] = []
    for bot in bots:
        actor_id = by_name.get(bot.actor_name)
        rows.append({**_bot_head(bot), **(used.get(actor_id) or UsageTotals()).view()})
    rows.sort(key=lambda r: (-int(r["cost_cents"]), -int(r["total_tokens"]), str(r["name"])))

    other: list[dict[str, Any]] = []
    if everything:
        for actor_id, actor_name, t in per_actor:
            if actor_id in bot_by_actor:
                continue
            # A label per row, unique: the clients key their rows by it, and every
            # deleted actor would otherwise share "(unattributed)" with the NULL group.
            if actor_name:
                label = actor_name
            elif actor_id is None:
                label = "(unattributed)"
            else:
                label = f"(deleted actor {str(actor_id)[:8]})"
            other.append({"actor": label, **t.view()})

    return {
        "days": days,
        "since": since.isoformat() if since else None,
        "scope": "organization" if everything else "mine",
        "totals": totals.view(),
        "bots": rows,
        "other": other,
        "daily": _daily(daily, since),
        "models": [
            {"provider": provider, "model": model, **t.view()} for provider, model, t in models
        ],
    }


@router.get("/bots/{bot_id}")
async def bot_usage(
    bot_id: UUID, request: Request, days: int = Query(default=30, ge=0, le=MAX_DAYS)
) -> dict[str, Any]:
    """One bot's tokens over the last `days` days: per day, per model, and per activity
    (the call site that spent them — a step of its work, a review, a memory, a look)."""
    bot = await _bot_or_404(request, bot_id)
    org = await _organization(request)
    since = _since(days)
    async with _uow(request)() as uow:
        actor = (await uow.usage.actor_ids_by_name(org, [bot.actor_name])).get(bot.actor_name)
        if actor is None:
            raise HTTPException(status_code=404, detail=f"no bot {bot_id}")
        scope = [actor]
        totals = await uow.usage.totals(org, since=since, actor_ids=scope)
        daily = await uow.usage.daily(org, since=since, actor_ids=scope)
        models = await uow.usage.by_model(org, since=since, actor_ids=scope)
        sites = await uow.usage.by_call_site(org, since=since, actor_ids=scope)
    return {
        **_bot_head(bot),
        "days": days,
        "since": since.isoformat() if since else None,
        "totals": totals.view(),
        "daily": _daily(daily, since),
        "models": [
            {"provider": provider, "model": model, **t.view()} for provider, model, t in models
        ],
        "activities": [
            {"call_site": site, "work_class": work_class, **t.view()}
            for site, work_class, t in sites
        ],
    }
