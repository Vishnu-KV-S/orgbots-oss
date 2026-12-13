"""Reading the usage ledger: tokens and spend, by bot, by day, by model, by activity.

Writes stay where they were (`BudgetRepository.record_usage`, reached only through the
gateways). This is the read side the usage pages need, and it touches no pool table, so
it sits outside `budget-tables-are-private`.

Every query is scoped to one organization and an optional window (`since`), and may be
narrowed to a set of actors — a bot is an actor (`bots.actor_name = actors.name`), and a
person who is not an admin sees only the bots they can see.
"""

from __future__ import annotations

import datetime as dt
import uuid
from dataclasses import dataclass
from typing import Any

from sqlalchemy import bindparam, text
from sqlalchemy.dialects.postgresql import ARRAY, UUID
from sqlalchemy.ext.asyncio import AsyncSession

_SUMS = """
    count(*) FILTER (WHERE u.kind = 'model')            AS calls,
    COALESCE(sum(u.input_tokens), 0)                    AS input_tokens,
    COALESCE(sum(u.output_tokens), 0)                   AS output_tokens,
    COALESCE(sum(u.cache_read_tokens), 0)               AS cache_read_tokens,
    COALESCE(sum(u.cache_write_tokens), 0)              AS cache_write_tokens,
    COALESCE(sum(u.cost_cents), 0)                      AS cost_cents
"""


@dataclass(frozen=True, slots=True)
class UsageTotals:
    calls: int = 0
    input_tokens: int = 0
    output_tokens: int = 0
    cache_read_tokens: int = 0
    cache_write_tokens: int = 0
    cost_cents: int = 0

    @property
    def total_tokens(self) -> int:
        return (
            self.input_tokens
            + self.output_tokens
            + self.cache_read_tokens
            + self.cache_write_tokens
        )

    def view(self) -> dict[str, int | float]:
        prompt = self.input_tokens + self.cache_read_tokens + self.cache_write_tokens
        return {
            "calls": self.calls,
            "input_tokens": self.input_tokens,
            "output_tokens": self.output_tokens,
            "cache_read_tokens": self.cache_read_tokens,
            "cache_write_tokens": self.cache_write_tokens,
            "total_tokens": self.total_tokens,
            "cost_cents": self.cost_cents,
            # The share of prompt tokens a provider's cache served: what the prompt
            # layout's caching is worth, as a number someone can watch.
            "cache_hit_rate": round(self.cache_read_tokens / prompt, 4) if prompt else 0.0,
        }


def _totals(row: Any) -> UsageTotals:
    return UsageTotals(
        calls=int(row.calls or 0),
        input_tokens=int(row.input_tokens or 0),
        output_tokens=int(row.output_tokens or 0),
        cache_read_tokens=int(row.cache_read_tokens or 0),
        cache_write_tokens=int(row.cache_write_tokens or 0),
        cost_cents=int(row.cost_cents or 0),
    )


class UsageRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    @staticmethod
    def _where(
        organization_id: uuid.UUID,
        since: dt.datetime | None,
        actor_ids: list[uuid.UUID] | None,
    ) -> tuple[str, dict[str, Any], list[Any]]:
        where = ["u.organization_id = :org"]
        params: dict[str, Any] = {"org": organization_id}
        binds: list[Any] = []
        if since is not None:
            where.append("u.created_at >= :since")
            params["since"] = since
        if actor_ids is not None:
            where.append("u.actor_id = ANY(:actors)")
            params["actors"] = actor_ids
            binds.append(bindparam("actors", type_=ARRAY(UUID(as_uuid=True))))
        return " AND ".join(where), params, binds

    async def totals(
        self,
        organization_id: uuid.UUID,
        *,
        since: dt.datetime | None = None,
        actor_ids: list[uuid.UUID] | None = None,
    ) -> UsageTotals:
        where, params, binds = self._where(organization_id, since, actor_ids)
        row = (
            await self._s.execute(
                text(f"SELECT {_SUMS} FROM usage_ledger u WHERE {where}").bindparams(*binds),
                params,
            )
        ).one()
        return _totals(row)

    async def by_actor(
        self,
        organization_id: uuid.UUID,
        *,
        since: dt.datetime | None = None,
        actor_ids: list[uuid.UUID] | None = None,
    ) -> list[tuple[uuid.UUID | None, str | None, UsageTotals]]:
        """`(actor_id, actor_name, totals)` per actor, the costliest first. A row with no
        actor (a call whose run is gone) groups under `(None, None, …)`."""
        where, params, binds = self._where(organization_id, since, actor_ids)
        rows = (
            await self._s.execute(
                text(
                    f"SELECT u.actor_id, a.name AS actor_name, {_SUMS} "
                    "FROM usage_ledger u LEFT JOIN actors a ON a.id = u.actor_id "
                    f"WHERE {where} GROUP BY u.actor_id, a.name "
                    "ORDER BY cost_cents DESC, sum(u.input_tokens + u.output_tokens) DESC"
                ).bindparams(*binds),
                params,
            )
        ).all()
        return [(r.actor_id, r.actor_name, _totals(r)) for r in rows]

    async def daily(
        self,
        organization_id: uuid.UUID,
        *,
        since: dt.datetime | None = None,
        actor_ids: list[uuid.UUID] | None = None,
    ) -> list[tuple[dt.date, UsageTotals]]:
        """Per UTC day, oldest first; days with no calls are absent."""
        where, params, binds = self._where(organization_id, since, actor_ids)
        rows = (
            await self._s.execute(
                text(
                    "SELECT (u.created_at AT TIME ZONE 'UTC')::date AS day, "
                    f"{_SUMS} FROM usage_ledger u WHERE {where} GROUP BY 1 ORDER BY 1"
                ).bindparams(*binds),
                params,
            )
        ).all()
        return [(r.day, _totals(r)) for r in rows]

    async def by_model(
        self,
        organization_id: uuid.UUID,
        *,
        since: dt.datetime | None = None,
        actor_ids: list[uuid.UUID] | None = None,
    ) -> list[tuple[str, str, UsageTotals]]:
        where, params, binds = self._where(organization_id, since, actor_ids)
        rows = (
            await self._s.execute(
                text(
                    "SELECT COALESCE(u.provider, '') AS provider, COALESCE(u.model, '') AS model, "
                    f"{_SUMS} FROM usage_ledger u WHERE {where} AND u.kind = 'model' "
                    "GROUP BY 1, 2 ORDER BY cost_cents DESC, input_tokens DESC"
                ).bindparams(*binds),
                params,
            )
        ).all()
        return [(r.provider, r.model, _totals(r)) for r in rows]

    async def by_call_site(
        self,
        organization_id: uuid.UUID,
        *,
        since: dt.datetime | None = None,
        actor_ids: list[uuid.UUID] | None = None,
        limit: int = 20,
    ) -> list[tuple[str, str, UsageTotals]]:
        """`(call_site, work_class, totals)`: what the tokens were spent *on*."""
        where, params, binds = self._where(organization_id, since, actor_ids)
        params["limit"] = limit
        rows = (
            await self._s.execute(
                text(
                    "SELECT COALESCE(u.call_site, u.kind) AS call_site, "
                    "COALESCE(u.work_class, '') AS work_class, "
                    f"{_SUMS} FROM usage_ledger u WHERE {where} "
                    "GROUP BY 1, 2 ORDER BY cost_cents DESC, input_tokens DESC LIMIT :limit"
                ).bindparams(*binds),
                params,
            )
        ).all()
        return [(r.call_site, r.work_class, _totals(r)) for r in rows]

    async def actor_ids_by_name(
        self, organization_id: uuid.UUID, names: list[str]
    ) -> dict[str, uuid.UUID]:
        if not names:
            return {}
        rows = (
            await self._s.execute(
                text("SELECT id, name FROM actors WHERE organization_id = :org AND name = ANY(:n)"),
                {"org": organization_id, "n": names},
            )
        ).all()
        return {r.name: r.id for r in rows}
