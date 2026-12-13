"""A hosted organization's plan, held at the model gateway.

On a SaaS runtime (`Settings.edition`) every model call an organization makes on the
platform's keys counts against its plan's monthly AI allowance, and a suspended
organization makes none at all. Checked here rather than in the API because the calls
that spend are the worker's: a bot carrying on with a long task never passes through
an API route again.

A call on the organization's **own** key is not counted and not refused for the
allowance — they pay their vendor themselves — but a suspended organization is refused
on any key.

Cached per organization for `TTL_SECONDS`: the allowance is a soft line, and one indexed
SUM per model call would be the busiest query in the database. An organization can
therefore overrun its allowance by what it spends in that window, which at worst is a
few cents.
"""

from __future__ import annotations

import datetime as dt
import time
import uuid
from dataclasses import dataclass

from runtime.domain.errors import ModelCallNotAllowed
from runtime.domain.ids import OrganizationId
from runtime.domain.platform import PLATFORM_ORGANIZATION, Limits, month_start
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory

TTL_SECONDS = 30.0


@dataclass(frozen=True, slots=True)
class PlanState:
    suspended: bool
    reason: str
    limits: Limits
    plan_name: str
    spent_cents: int


async def plan_state(uow: UnitOfWork, organization_id: uuid.UUID) -> PlanState:
    """What an organization's plan gives it and what it has used this month on the
    platform's keys — the providers it has its own key for are left out."""
    own_keys = await uow.platform.own_key_providers(organization_id)
    account = await uow.platform.account(organization_id)
    plan = await uow.platform.effective_plan(organization_id)
    limits = Limits.of(plan.limits) if plan else Limits(monthly_ai_cents=0)
    year, month = month_start()
    since = dt.datetime(year, month, 1, tzinfo=dt.UTC)
    spent = await uow.platform.month_ai_cents(organization_id, since, own_keys=own_keys)
    return PlanState(
        suspended=account is not None and account.status == "suspended",
        reason=account.suspended_reason if account else "",
        limits=limits,
        plan_name=plan.name if plan else "no plan",
        spent_cents=spent,
    )


class PlanQuota:
    def __init__(self, uow_factory: UnitOfWorkFactory) -> None:
        self._uow = uow_factory
        self._cache: dict[str, tuple[float, PlanState]] = {}

    async def check(self, organization_id: OrganizationId, provider: str, *, own_key: bool) -> None:
        if str(organization_id) == PLATFORM_ORGANIZATION:
            return
        state = await self._state(organization_id)
        if state.suspended:
            raise ModelCallNotAllowed(
                "this workspace is suspended"
                + (f": {state.reason}" if state.reason else "")
                + ". Contact support to restore it."
            )
        if own_key:
            return
        allowance = state.limits.monthly_ai_cents
        if allowance is not None and state.spent_cents >= allowance:
            raise ModelCallNotAllowed(
                f"this month's AI allowance on the {state.plan_name} plan "
                f"(${allowance / 100:.2f}) is used up. Upgrade under Settings → Billing, "
                "or add your own AI key under Settings → AI providers."
            )

    async def _state(self, organization_id: OrganizationId) -> PlanState:
        key = f"{organization_id}:"
        now = time.monotonic()
        hit = self._cache.get(key)
        if hit is not None and hit[0] > now:
            return hit[1]
        async with self._uow() as uow:
            state = await plan_state(uow, uuid.UUID(str(organization_id)))
        self._cache[key] = (now + TTL_SECONDS, state)
        if len(self._cache) > 10_000:
            self._cache.clear()
        return state

    def forget(self, organization_id: uuid.UUID | str) -> None:
        """Drops what is cached for an organization — after its plan or status changes,
        in the process that changed it."""
        prefix = f"{organization_id}:"
        for key in [k for k in self._cache if k.startswith(prefix)]:
            del self._cache[key]
