"""The platform's tables (migration 074): its API keys, admins, resellers, plans, and
each organization's account, subscriptions and payments.

Rows only. Which plan an organization is on, what that lets it do, and who may change
any of it are `runtime.runtime.platform`'s."""

from __future__ import annotations

import datetime as dt
import json
import uuid
from dataclasses import dataclass
from decimal import Decimal
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

# --- rows ---------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class SettingRow:
    key: str
    value: str
    key_id: str | None
    nonce: bytes | None
    ciphertext: bytes | None
    hint: str
    updated_by: str
    updated_at: dt.datetime


@dataclass(frozen=True, slots=True)
class ResellerRow:
    id: uuid.UUID
    name: str
    code: str
    status: str
    contact_email: str
    domain: str | None
    brand: dict[str, Any]
    commission_pct: int
    notes: str
    created_at: dt.datetime


@dataclass(frozen=True, slots=True)
class PlanRow:
    id: uuid.UUID
    reseller_id: uuid.UUID | None
    base_plan_id: uuid.UUID | None
    code: str
    name: str
    description: str
    price_cents: int
    yearly_price_cents: int
    currency: str
    trial_days: int
    limits: dict[str, Any]
    features: list[str]
    public: bool
    active: bool
    position: int
    provider_ids: dict[str, Any]


@dataclass(frozen=True, slots=True)
class AccountRow:
    organization_id: uuid.UUID
    reseller_id: uuid.UUID | None
    status: str
    suspended_reason: str
    owner_email: str
    signup_source: str
    customer_ids: dict[str, Any]
    created_at: dt.datetime


@dataclass(frozen=True, slots=True)
class SubscriptionRow:
    id: uuid.UUID
    organization_id: uuid.UUID
    plan_id: uuid.UUID
    status: str
    interval: str
    provider: str
    provider_ref: str
    current_period_end: dt.datetime | None
    cancel_at_period_end: bool
    created_at: dt.datetime
    updated_at: dt.datetime


@dataclass(frozen=True, slots=True)
class PaymentRow:
    id: uuid.UUID
    organization_id: uuid.UUID
    subscription_id: uuid.UUID | None
    reseller_id: uuid.UUID | None
    provider: str
    provider_ref: str
    amount_cents: int
    currency: str
    status: str
    commission_cents: int
    description: str
    occurred_at: dt.datetime
    organization: str = ""
    reseller: str = ""


@dataclass(frozen=True, slots=True)
class OrgSummary:
    """One organization as the platform and reseller panels list it."""

    id: uuid.UUID
    name: str
    created_at: dt.datetime
    status: str
    reseller_id: uuid.UUID | None
    owner_email: str
    members: int
    agents: int
    plan_code: str | None
    plan_name: str | None
    subscription_status: str | None
    month_ai_cents: int


_RESELLER = (
    "id, name, code, status, contact_email, domain, brand, commission_pct, notes, created_at"
)
_PLAN = (
    "id, reseller_id, base_plan_id, code, name, description, price_cents, yearly_price_cents, "
    "currency, trial_days, limits, features, public, active, position, provider_ids"
)
_ACCOUNT = (
    "organization_id, reseller_id, status, suspended_reason, owner_email, signup_source, "
    "customer_ids, created_at"
)
_SUB = (
    "id, organization_id, plan_id, status, interval, provider, provider_ref, "
    "current_period_end, cancel_at_period_end, created_at, updated_at"
)
_PAYMENT = (
    "id, organization_id, subscription_id, reseller_id, provider, provider_ref, amount_cents, "
    "currency, status, commission_cents, description, occurred_at"
)

PLAN_FIELDS = frozenset(
    {
        "code",
        "name",
        "description",
        "price_cents",
        "yearly_price_cents",
        "currency",
        "trial_days",
        "limits",
        "features",
        "public",
        "active",
        "position",
        "provider_ids",
        "base_plan_id",
    }
)
RESELLER_FIELDS = frozenset(
    {"name", "code", "status", "contact_email", "domain", "brand", "commission_pct", "notes"}
)
_JSON = frozenset({"limits", "features", "provider_ids", "brand", "customer_ids"})


def _reseller(r: Any) -> ResellerRow:
    return ResellerRow(
        id=r.id,
        name=r.name,
        code=r.code,
        status=r.status,
        contact_email=r.contact_email,
        domain=r.domain,
        brand=dict(r.brand or {}),
        commission_pct=int(r.commission_pct),
        notes=r.notes,
        created_at=r.created_at,
    )


def _plan(r: Any) -> PlanRow:
    return PlanRow(
        id=r.id,
        reseller_id=r.reseller_id,
        base_plan_id=r.base_plan_id,
        code=r.code,
        name=r.name,
        description=r.description,
        price_cents=int(r.price_cents),
        yearly_price_cents=int(r.yearly_price_cents),
        currency=r.currency,
        trial_days=int(r.trial_days),
        limits=dict(r.limits or {}),
        features=list(r.features or []),
        public=bool(r.public),
        active=bool(r.active),
        position=int(r.position),
        provider_ids=dict(r.provider_ids or {}),
    )


def _account(r: Any) -> AccountRow:
    return AccountRow(
        organization_id=r.organization_id,
        reseller_id=r.reseller_id,
        status=r.status,
        suspended_reason=r.suspended_reason,
        owner_email=r.owner_email,
        signup_source=r.signup_source,
        customer_ids=dict(r.customer_ids or {}),
        created_at=r.created_at,
    )


def _sub(r: Any) -> SubscriptionRow:
    return SubscriptionRow(
        id=r.id,
        organization_id=r.organization_id,
        plan_id=r.plan_id,
        status=r.status,
        interval=r.interval,
        provider=r.provider,
        provider_ref=r.provider_ref,
        current_period_end=r.current_period_end,
        cancel_at_period_end=bool(r.cancel_at_period_end),
        created_at=r.created_at,
        updated_at=r.updated_at,
    )


def _payment(r: Any) -> PaymentRow:
    return PaymentRow(
        id=r.id,
        organization_id=r.organization_id,
        subscription_id=r.subscription_id,
        reseller_id=r.reseller_id,
        provider=r.provider,
        provider_ref=r.provider_ref,
        amount_cents=int(r.amount_cents),
        currency=r.currency,
        status=r.status,
        commission_cents=int(r.commission_cents),
        description=r.description,
        occurred_at=r.occurred_at,
        organization=getattr(r, "organization", "") or "",
        reseller=getattr(r, "reseller", "") or "",
    )


def _as_dict(row: Any) -> dict[str, Any]:
    return {name: getattr(row, name) for name in row.__slots__}


def _bind(values: dict[str, Any]) -> dict[str, Any]:
    return {k: json.dumps(v) if k in _JSON else v for k, v in values.items()}


def _cast(name: str) -> str:
    return f"CAST(:{name} AS jsonb)" if name in _JSON else f":{name}"


class PlatformRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    # --- the API keys page ---------------------------------------------------------------

    async def settings(self) -> list[SettingRow]:
        rows = await self._s.execute(
            text(
                "SELECT key, value, key_id, nonce, ciphertext, hint, updated_by, updated_at "
                "FROM platform_settings ORDER BY key"
            )
        )
        return [SettingRow(**r._mapping) for r in rows]

    async def put_setting(
        self,
        key: str,
        *,
        value: str = "",
        sealed: tuple[str, bytes, bytes] | None = None,
        hint: str = "",
        by: str = "",
    ) -> None:
        key_id, nonce, ciphertext = sealed if sealed else (None, None, None)
        await self._s.execute(
            text(
                "INSERT INTO platform_settings "
                "(key, value, key_id, nonce, ciphertext, hint, updated_by, updated_at) "
                "VALUES (:key, :value, :key_id, :nonce, :ct, :hint, :by, now()) "
                "ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, "
                "key_id = EXCLUDED.key_id, nonce = EXCLUDED.nonce, "
                "ciphertext = EXCLUDED.ciphertext, hint = EXCLUDED.hint, "
                "updated_by = EXCLUDED.updated_by, updated_at = now()"
            ),
            {
                "key": key,
                "value": value,
                "key_id": key_id,
                "nonce": nonce,
                "ct": ciphertext,
                "hint": hint,
                "by": by,
            },
        )

    async def delete_setting(self, key: str) -> bool:
        result = await self._s.execute(
            text("DELETE FROM platform_settings WHERE key = :key"), {"key": key}
        )
        return bool(result.rowcount)  # type: ignore[attr-defined]

    # --- platform admins -----------------------------------------------------------------

    async def admins(self) -> list[tuple[str, str, dt.datetime]]:
        rows = await self._s.execute(
            text("SELECT email, added_by, created_at FROM platform_admins ORDER BY email")
        )
        return [(r.email, r.added_by, r.created_at) for r in rows]

    async def is_admin(self, email: str) -> bool:
        found = await self._s.execute(
            text("SELECT 1 FROM platform_admins WHERE email = :e"), {"e": email}
        )
        return found.first() is not None

    async def add_admin(self, email: str, by: str) -> None:
        await self._s.execute(
            text(
                "INSERT INTO platform_admins (email, added_by) VALUES (:e, :by) "
                "ON CONFLICT (email) DO NOTHING"
            ),
            {"e": email, "by": by},
        )

    async def remove_admin(self, email: str) -> bool:
        result = await self._s.execute(
            text("DELETE FROM platform_admins WHERE email = :e"), {"e": email}
        )
        return bool(result.rowcount)  # type: ignore[attr-defined]

    # --- resellers -----------------------------------------------------------------------

    async def resellers(self) -> list[ResellerRow]:
        rows = await self._s.execute(text(f"SELECT {_RESELLER} FROM resellers ORDER BY name"))
        return [_reseller(r) for r in rows]

    async def reseller(self, reseller_id: uuid.UUID) -> ResellerRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_RESELLER} FROM resellers WHERE id = :id"), {"id": reseller_id}
            )
        ).first()
        return _reseller(row) if row else None

    async def reseller_by(self, *, code: str = "", domain: str = "") -> ResellerRow | None:
        if not code and not domain:
            return None
        column, value = ("code", code) if code else ("domain", domain)
        row = (
            await self._s.execute(
                text(f"SELECT {_RESELLER} FROM resellers WHERE {column} = :v"), {"v": value}
            )
        ).first()
        return _reseller(row) if row else None

    async def resellers_of(self, email: str) -> list[tuple[ResellerRow, str]]:
        """The resellers `email` works for, and as what."""
        rows = await self._s.execute(
            text(
                f"SELECT {', '.join('r.' + c.strip() for c in _RESELLER.split(','))}, s.role "
                "FROM reseller_staff s JOIN resellers r ON r.id = s.reseller_id "
                "WHERE s.email = :e ORDER BY r.name"
            ),
            {"e": email},
        )
        return [(_reseller(r), r.role) for r in rows]

    async def create_reseller(self, reseller_id: uuid.UUID, fields: dict[str, Any]) -> None:
        unknown = set(fields) - RESELLER_FIELDS
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        names = sorted(fields)
        await self._s.execute(
            text(
                f"INSERT INTO resellers (id, {', '.join(names)}) "
                f"VALUES (:id, {', '.join(_cast(n) for n in names)})"
            ),
            {**_bind(fields), "id": reseller_id},
        )

    async def update_reseller(self, reseller_id: uuid.UUID, fields: dict[str, Any]) -> None:
        unknown = set(fields) - RESELLER_FIELDS
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return
        sets = ", ".join(f"{n} = {_cast(n)}" for n in sorted(fields))
        await self._s.execute(
            text(f"UPDATE resellers SET {sets}, updated_at = now() WHERE id = :id"),
            {**_bind(fields), "id": reseller_id},
        )

    async def delete_reseller(self, reseller_id: uuid.UUID) -> None:
        """The reseller's customers become the platform's own; their plans go with it,
        and a customer subscribed to one keeps the platform plan it resold."""
        await self._s.execute(
            text("UPDATE org_accounts SET reseller_id = NULL WHERE reseller_id = :id"),
            {"id": reseller_id},
        )
        await self._s.execute(
            text(
                "UPDATE subscriptions s SET plan_id = p.base_plan_id FROM plans p "
                "WHERE s.plan_id = p.id AND p.reseller_id = :id AND p.base_plan_id IS NOT NULL"
            ),
            {"id": reseller_id},
        )
        await self._s.execute(
            text("UPDATE payments SET reseller_id = NULL WHERE reseller_id = :id"),
            {"id": reseller_id},
        )
        await self._s.execute(text("DELETE FROM resellers WHERE id = :id"), {"id": reseller_id})

    async def staff(self, reseller_id: uuid.UUID) -> list[tuple[str, str, dt.datetime]]:
        rows = await self._s.execute(
            text(
                "SELECT email, role, created_at FROM reseller_staff "
                "WHERE reseller_id = :id ORDER BY role, email"
            ),
            {"id": reseller_id},
        )
        return [(r.email, r.role, r.created_at) for r in rows]

    async def add_staff(self, reseller_id: uuid.UUID, email: str, role: str) -> None:
        await self._s.execute(
            text(
                "INSERT INTO reseller_staff (reseller_id, email, role) VALUES (:id, :e, :role) "
                "ON CONFLICT (reseller_id, email) DO UPDATE SET role = EXCLUDED.role"
            ),
            {"id": reseller_id, "e": email, "role": role},
        )

    async def remove_staff(self, reseller_id: uuid.UUID, email: str) -> bool:
        result = await self._s.execute(
            text("DELETE FROM reseller_staff WHERE reseller_id = :id AND email = :e"),
            {"id": reseller_id, "e": email},
        )
        return bool(result.rowcount)  # type: ignore[attr-defined]

    # --- plans ---------------------------------------------------------------------------

    async def any_plans(self) -> bool:
        found = await self._s.execute(text("SELECT 1 FROM plans WHERE reseller_id IS NULL LIMIT 1"))
        return found.first() is not None

    async def plans(
        self, *, reseller_id: uuid.UUID | None = None, include_inactive: bool = True
    ) -> list[PlanRow]:
        """The platform's plans, or with `reseller_id` that reseller's own."""
        where = "reseller_id = :r" if reseller_id else "reseller_id IS NULL"
        if not include_inactive:
            where += " AND active"
        rows = await self._s.execute(
            text(f"SELECT {_PLAN} FROM plans WHERE {where} ORDER BY position, price_cents, name"),
            {"r": reseller_id},
        )
        return [_plan(r) for r in rows]

    async def plan(self, plan_id: uuid.UUID) -> PlanRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_PLAN} FROM plans WHERE id = :id"), {"id": plan_id}
            )
        ).first()
        return _plan(row) if row else None

    async def plan_by_code(self, code: str, reseller_id: uuid.UUID | None = None) -> PlanRow | None:
        where = "reseller_id = :r" if reseller_id else "reseller_id IS NULL"
        row = (
            await self._s.execute(
                text(f"SELECT {_PLAN} FROM plans WHERE {where} AND code = :c"),
                {"r": reseller_id, "c": code},
            )
        ).first()
        return _plan(row) if row else None

    async def plan_by_product(self, product_id: str) -> PlanRow | None:
        """The plan an app store product buys (`provider_ids.apple` / `.google`)."""
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_PLAN} FROM plans WHERE provider_ids->>'apple' = :p "
                    "OR provider_ids->>'google' = :p ORDER BY reseller_id NULLS FIRST LIMIT 1"
                ),
                {"p": product_id},
            )
        ).first()
        return _plan(row) if row else None

    async def create_plan(
        self, plan_id: uuid.UUID, reseller_id: uuid.UUID | None, fields: dict[str, Any]
    ) -> None:
        unknown = set(fields) - PLAN_FIELDS
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        names = sorted(fields)
        await self._s.execute(
            text(
                f"INSERT INTO plans (id, reseller_id, {', '.join(names)}) "
                f"VALUES (:id, :r, {', '.join(_cast(n) for n in names)})"
            ),
            {**_bind(fields), "id": plan_id, "r": reseller_id},
        )

    async def update_plan(self, plan_id: uuid.UUID, fields: dict[str, Any]) -> None:
        unknown = set(fields) - PLAN_FIELDS
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return
        sets = ", ".join(f"{n} = {_cast(n)}" for n in sorted(fields))
        await self._s.execute(
            text(f"UPDATE plans SET {sets}, updated_at = now() WHERE id = :id"),
            {**_bind(fields), "id": plan_id},
        )

    async def plan_in_use(self, plan_id: uuid.UUID) -> bool:
        found = await self._s.execute(
            text(
                "SELECT 1 FROM subscriptions WHERE plan_id = :id LIMIT 1 "
                "UNION ALL SELECT 1 FROM plans WHERE base_plan_id = :id LIMIT 1"
            ),
            {"id": plan_id},
        )
        return found.first() is not None

    async def delete_plan(self, plan_id: uuid.UUID) -> None:
        await self._s.execute(text("DELETE FROM plans WHERE id = :id"), {"id": plan_id})

    # --- accounts ------------------------------------------------------------------------

    async def account(self, organization_id: uuid.UUID) -> AccountRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_ACCOUNT} FROM org_accounts WHERE organization_id = :o"),
                {"o": organization_id},
            )
        ).first()
        return _account(row) if row else None

    async def ensure_account(
        self,
        organization_id: uuid.UUID,
        *,
        reseller_id: uuid.UUID | None = None,
        owner_email: str = "",
        signup_source: str = "",
    ) -> None:
        await self._s.execute(
            text(
                "INSERT INTO org_accounts "
                "(organization_id, reseller_id, owner_email, signup_source) "
                "VALUES (:o, :r, :e, :src) ON CONFLICT (organization_id) DO NOTHING"
            ),
            {"o": organization_id, "r": reseller_id, "e": owner_email, "src": signup_source},
        )

    async def set_status(self, organization_id: uuid.UUID, status: str, reason: str) -> None:
        await self.ensure_account(organization_id)
        await self._s.execute(
            text(
                "UPDATE org_accounts SET status = :s, suspended_reason = :why, updated_at = now() "
                "WHERE organization_id = :o"
            ),
            {"o": organization_id, "s": status, "why": reason},
        )

    async def set_reseller(self, organization_id: uuid.UUID, reseller_id: uuid.UUID | None) -> None:
        await self.ensure_account(organization_id)
        await self._s.execute(
            text(
                "UPDATE org_accounts SET reseller_id = :r, updated_at = now() "
                "WHERE organization_id = :o"
            ),
            {"o": organization_id, "r": reseller_id},
        )

    async def set_customer_id(self, organization_id: uuid.UUID, provider: str, ref: str) -> None:
        await self.ensure_account(organization_id)
        await self._s.execute(
            text(
                "UPDATE org_accounts SET customer_ids = customer_ids || CAST(:v AS jsonb), "
                "updated_at = now() WHERE organization_id = :o"
            ),
            {"o": organization_id, "v": json.dumps({provider: ref})},
        )

    async def organization_by_customer(self, provider: str, ref: str) -> uuid.UUID | None:
        row = (
            await self._s.execute(
                text("SELECT organization_id FROM org_accounts WHERE customer_ids->>:p = :ref"),
                {"p": provider, "ref": ref},
            )
        ).first()
        return row.organization_id if row else None

    async def organization_exists(self, organization_id: uuid.UUID) -> bool:
        found = await self._s.execute(
            text("SELECT 1 FROM organizations WHERE id = :o"), {"o": organization_id}
        )
        return found.first() is not None

    async def create_organization(self, organization_id: uuid.UUID, name: str) -> None:
        await self._s.execute(
            text("INSERT INTO organizations (id, name) VALUES (:o, :n) ON CONFLICT DO NOTHING"),
            {"o": organization_id, "n": name},
        )

    # --- subscriptions -------------------------------------------------------------------

    async def live_subscription(self, organization_id: uuid.UUID) -> SubscriptionRow | None:
        """The subscription whose plan the organization is on: trialing, paid, or behind
        on a payment for at most three days past the period it paid for. One behind with
        no period at all never paid for one, and gives nothing."""
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_SUB} FROM subscriptions WHERE organization_id = :o "
                    "AND status IN ('trialing', 'active', 'past_due') "
                    "AND NOT (status = 'past_due' AND current_period_end IS NULL) "
                    "AND (current_period_end IS NULL OR current_period_end > now() - "
                    "interval '3 days') ORDER BY created_at DESC LIMIT 1"
                ),
                {"o": organization_id},
            )
        ).first()
        return _sub(row) if row else None

    async def subscriptions(self, organization_id: uuid.UUID) -> list[SubscriptionRow]:
        rows = await self._s.execute(
            text(
                f"SELECT {_SUB} FROM subscriptions WHERE organization_id = :o "
                "ORDER BY created_at DESC LIMIT 50"
            ),
            {"o": organization_id},
        )
        return [_sub(r) for r in rows]

    async def subscription_by_ref(self, provider: str, ref: str) -> SubscriptionRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_SUB} FROM subscriptions WHERE provider = :p AND provider_ref = :r"),
                {"p": provider, "r": ref},
            )
        ).first()
        return _sub(row) if row else None

    async def subscription(self, subscription_id: uuid.UUID) -> SubscriptionRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_SUB} FROM subscriptions WHERE id = :id"), {"id": subscription_id}
            )
        ).first()
        return _sub(row) if row else None

    async def add_subscription(
        self,
        subscription_id: uuid.UUID,
        organization_id: uuid.UUID,
        plan_id: uuid.UUID,
        *,
        status: str,
        provider: str,
        provider_ref: str = "",
        interval: str = "month",
        current_period_end: dt.datetime | None = None,
    ) -> None:
        await self._s.execute(
            text(
                "INSERT INTO subscriptions (id, organization_id, plan_id, status, interval, "
                "provider, provider_ref, current_period_end) "
                "VALUES (:id, :o, :p, :s, :i, :prov, :ref, :end)"
            ),
            {
                "id": subscription_id,
                "o": organization_id,
                "p": plan_id,
                "s": status,
                "i": interval,
                "prov": provider,
                "ref": provider_ref,
                "end": current_period_end,
            },
        )

    async def update_subscription(self, subscription_id: uuid.UUID, **fields: Any) -> None:
        allowed = {
            "status",
            "plan_id",
            "provider_ref",
            "current_period_end",
            "cancel_at_period_end",
            "interval",
        }
        unknown = set(fields) - allowed
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return
        sets = ", ".join(f"{n} = :{n}" for n in sorted(fields))
        await self._s.execute(
            text(f"UPDATE subscriptions SET {sets}, updated_at = now() WHERE id = :id"),
            {**fields, "id": subscription_id},
        )

    async def end_other_subscriptions(
        self, organization_id: uuid.UUID, keep: uuid.UUID, status: str = "canceled"
    ) -> list[SubscriptionRow]:
        """Ends every other live subscription of the organization — one plan at a time —
        and returns them, so a paid one can be cancelled at its provider too."""
        rows = await self._s.execute(
            text(
                f"UPDATE subscriptions SET status = :s, updated_at = now() "
                "WHERE organization_id = :o AND id <> :keep "
                f"AND status IN ('pending', 'trialing', 'active', 'past_due') RETURNING {_SUB}"
            ),
            {"o": organization_id, "keep": keep, "s": status},
        )
        return [_sub(r) for r in rows]

    async def effective_plan(self, organization_id: uuid.UUID) -> PlanRow | None:
        """The plan an organization is on: its live subscription's, else its reseller's
        free plan, else the platform's. A reseller's plan with no limits of its own
        gives the limits of the platform plan it resells."""
        sub = await self.live_subscription(organization_id)
        plan = await self.plan(sub.plan_id) if sub else None
        if plan is None:
            account = await self.account(organization_id)
            if account is not None and account.reseller_id is not None:
                plan = await self.plan_by_code("free", account.reseller_id)
            plan = plan or await self.plan_by_code("free")
        if plan is not None and not plan.limits and plan.base_plan_id is not None:
            base = await self.plan(plan.base_plan_id)
            if base is not None:
                plan = PlanRow(**{**_as_dict(plan), "limits": base.limits})
        return plan

    async def own_key_providers(self, organization_id: uuid.UUID) -> tuple[str, ...]:
        """The AI providers an organization has saved its own key for."""
        rows = await self._s.execute(
            text(
                "SELECT DISTINCT name FROM credentials WHERE organization_id = :o "
                "AND status = 'ACTIVE' AND name LIKE '%\\_api\\_key'"
            ),
            {"o": organization_id},
        )
        return tuple(sorted(r.name.removesuffix("_api_key") for r in rows))

    # --- payments ------------------------------------------------------------------------

    async def add_payment(
        self,
        organization_id: uuid.UUID,
        *,
        provider: str,
        provider_ref: str,
        amount_cents: int,
        currency: str,
        subscription_id: uuid.UUID | None,
        reseller_id: uuid.UUID | None,
        commission_cents: int,
        description: str = "",
        status: str = "paid",
    ) -> bool:
        """False when the payment was already recorded (a provider's retry)."""
        result = await self._s.execute(
            text(
                "INSERT INTO payments (id, organization_id, subscription_id, reseller_id, "
                "provider, provider_ref, amount_cents, currency, status, commission_cents, "
                "description) VALUES (:id, :o, :sub, :r, :p, :ref, :amt, :cur, :st, :com, :d) "
                "ON CONFLICT (provider, provider_ref) DO NOTHING"
            ),
            {
                "id": uuid.uuid4(),
                "o": organization_id,
                "sub": subscription_id,
                "r": reseller_id,
                "p": provider,
                "ref": provider_ref,
                "amt": amount_cents,
                "cur": currency.lower(),
                "st": status,
                "com": commission_cents,
                "d": description[:200],
            },
        )
        return bool(result.rowcount)  # type: ignore[attr-defined]

    async def payments(
        self,
        *,
        organization_id: uuid.UUID | None = None,
        reseller_id: uuid.UUID | None = None,
        limit: int = 100,
    ) -> list[PaymentRow]:
        where, params = ["TRUE"], {"limit": limit}
        if organization_id:
            where.append("p.organization_id = :o")
            params["o"] = organization_id  # type: ignore[assignment]
        if reseller_id:
            where.append("p.reseller_id = :r")
            params["r"] = reseller_id  # type: ignore[assignment]
        columns = ", ".join("p." + c.strip() for c in _PAYMENT.split(","))
        rows = await self._s.execute(
            text(
                f"SELECT {columns}, o.name AS organization, r.name AS reseller "
                "FROM payments p JOIN organizations o ON o.id = p.organization_id "
                "LEFT JOIN resellers r ON r.id = p.reseller_id "
                f"WHERE {' AND '.join(where)} ORDER BY p.occurred_at DESC LIMIT :limit"
            ),
            params,
        )
        return [_payment(r) for r in rows]

    async def seen_event(self, provider: str, event_id: str) -> bool:
        """Records the event; True if it had been recorded already."""
        result = await self._s.execute(
            text(
                "INSERT INTO billing_events (provider, event_id) VALUES (:p, :e) "
                "ON CONFLICT DO NOTHING"
            ),
            {"p": provider, "e": event_id[:200]},
        )
        return not result.rowcount  # type: ignore[attr-defined]

    # --- usage and counts -----------------------------------------------------------------

    async def month_ai_cents(
        self, organization_id: uuid.UUID, since: dt.datetime, *, own_keys: tuple[str, ...] = ()
    ) -> int:
        """AI spent since `since`, leaving out the providers in `own_keys` — the ones the
        organization has its own key for, whose calls it pays its vendor for itself."""
        row = (
            await self._s.execute(
                text(
                    "SELECT COALESCE(SUM(cost_cents), 0) AS c FROM usage_ledger "
                    "WHERE organization_id = :o AND created_at >= :since AND kind = 'model' "
                    "AND COALESCE(provider, '') <> ALL(:own)"
                ),
                {"o": organization_id, "since": since, "own": list(own_keys)},
            )
        ).first()
        return int(row.c) if row else 0

    async def counts(self, organization_id: uuid.UUID) -> tuple[int, int]:
        """(active members, agents) of an organization."""
        row = (
            await self._s.execute(
                text(
                    "SELECT (SELECT count(*) FROM members WHERE organization_id = :o "
                    "AND status = 'active') AS members, "
                    "(SELECT count(*) FROM bots WHERE organization_id = :o "
                    "AND deleted_at IS NULL) AS agents"
                ),
                {"o": organization_id},
            )
        ).first()
        return (int(row.members), int(row.agents)) if row else (0, 0)

    async def organizations(
        self,
        *,
        since: dt.datetime,
        reseller_id: uuid.UUID | None = None,
        search: str = "",
        limit: int = 200,
        offset: int = 0,
        exclude: tuple[uuid.UUID, ...] = (),
    ) -> list[OrgSummary]:
        where = ["o.id <> ALL(:exclude)"]
        params: dict[str, Any] = {
            "since": since,
            "limit": limit,
            "offset": offset,
            "exclude": list(exclude),
        }
        if reseller_id:
            where.append("a.reseller_id = :r")
            params["r"] = reseller_id
        if search:
            where.append(
                "(o.name ILIKE :q OR a.owner_email ILIKE :q OR EXISTS (SELECT 1 FROM members m "
                "WHERE m.organization_id = o.id AND m.email ILIKE :q))"
            )
            params["q"] = f"%{search}%"
        rows = await self._s.execute(
            text(
                "SELECT o.id, o.name, o.created_at, COALESCE(a.status, 'active') AS status, "
                "a.reseller_id, COALESCE(NULLIF(a.owner_email, ''), (SELECT m.email FROM members m "
                "WHERE m.organization_id = o.id AND m.role = 'owner' ORDER BY m.created_at "
                "LIMIT 1), '') AS owner_email, "
                "(SELECT count(*) FROM members m WHERE m.organization_id = o.id "
                "AND m.status = 'active') AS members, "
                "(SELECT count(*) FROM bots b WHERE b.organization_id = o.id "
                "AND b.deleted_at IS NULL) AS agents, "
                "p.code AS plan_code, p.name AS plan_name, s.status AS subscription_status, "
                "(SELECT COALESCE(SUM(u.cost_cents), 0) FROM usage_ledger u "
                "WHERE u.organization_id = o.id AND u.created_at >= :since "
                "AND u.kind = 'model') AS month_ai_cents "
                "FROM organizations o LEFT JOIN org_accounts a ON a.organization_id = o.id "
                "LEFT JOIN LATERAL (SELECT plan_id, status FROM subscriptions x "
                "WHERE x.organization_id = o.id AND x.status IN ('trialing', 'active', "
                "'past_due') AND NOT (x.status = 'past_due' AND x.current_period_end IS NULL) "
                "ORDER BY x.created_at DESC LIMIT 1) s ON TRUE "
                "LEFT JOIN plans p ON p.id = s.plan_id "
                f"WHERE {' AND '.join(where)} ORDER BY o.created_at DESC "
                "LIMIT :limit OFFSET :offset"
            ),
            params,
        )
        return [
            OrgSummary(
                id=r.id,
                name=r.name,
                created_at=r.created_at,
                status=r.status,
                reseller_id=r.reseller_id,
                owner_email=r.owner_email,
                members=int(r.members),
                agents=int(r.agents),
                plan_code=r.plan_code,
                plan_name=r.plan_name,
                subscription_status=r.subscription_status,
                month_ai_cents=int(r.month_ai_cents),
            )
            for r in rows
        ]

    async def overview(
        self,
        *,
        since: dt.datetime,
        reseller_id: uuid.UUID | None = None,
        exclude: tuple[uuid.UUID, ...] = (),
    ) -> dict[str, Any]:
        """The numbers on a panel's front page: customers, people, agents, paying
        organizations, revenue this month and in total, and AI spend this month."""
        scope = "o.id <> ALL(:exclude)"
        params: dict[str, Any] = {"since": since, "exclude": list(exclude)}
        if reseller_id:
            scope += " AND a.reseller_id = :r"
            params["r"] = reseller_id
        orgs = (
            f"SELECT o.id FROM organizations o LEFT JOIN org_accounts a "
            f"ON a.organization_id = o.id WHERE {scope}"
        )
        row = (
            await self._s.execute(
                text(
                    f"WITH scoped AS ({orgs}) SELECT "
                    "(SELECT count(*) FROM scoped) AS organizations, "
                    "(SELECT count(*) FROM scoped s JOIN organizations o ON o.id = s.id "
                    "WHERE o.created_at >= :since) AS new_organizations, "
                    "(SELECT count(*) FROM members m JOIN scoped s ON s.id = m.organization_id "
                    "WHERE m.status = 'active') AS members, "
                    "(SELECT count(*) FROM bots b JOIN scoped s ON s.id = b.organization_id "
                    "WHERE b.deleted_at IS NULL) AS agents, "
                    "(SELECT count(DISTINCT x.organization_id) FROM subscriptions x "
                    "JOIN scoped s ON s.id = x.organization_id JOIN plans p ON p.id = x.plan_id "
                    "WHERE x.status IN ('trialing', 'active', 'past_due') "
                    "AND NOT (x.status = 'past_due' AND x.current_period_end IS NULL) "
                    "AND p.price_cents > 0) "
                    "AS paying, "
                    "(SELECT count(*) FROM org_accounts a JOIN scoped s "
                    "ON s.id = a.organization_id WHERE a.status = 'suspended') AS suspended, "
                    "(SELECT COALESCE(SUM(u.cost_cents), 0) FROM usage_ledger u "
                    "JOIN scoped s ON s.id = u.organization_id WHERE u.created_at >= :since "
                    "AND u.kind = 'model') AS month_ai_cents"
                ),
                params,
            )
        ).first()
        out = dict(row._mapping) if row else {}
        revenue = await self._s.execute(
            text(
                "SELECT currency, "
                "COALESCE(SUM(amount_cents) FILTER (WHERE occurred_at >= :since), 0) AS month, "
                "COALESCE(SUM(amount_cents), 0) AS total, "
                "COALESCE(SUM(commission_cents) FILTER (WHERE occurred_at >= :since), 0) "
                "AS month_commission, COALESCE(SUM(commission_cents), 0) AS total_commission "
                "FROM payments p WHERE status = 'paid'"
                + (" AND reseller_id = :r" if reseller_id else "")
                + " GROUP BY currency ORDER BY currency"
            ),
            params,
        )
        out["revenue"] = [
            {k: (v if k == "currency" else int(v)) for k, v in r._mapping.items()} for r in revenue
        ]
        signups = await self._s.execute(
            text(
                f"WITH scoped AS ({orgs}) SELECT date_trunc('day', o.created_at) AS day, "
                "count(*) AS n FROM organizations o JOIN scoped s ON s.id = o.id "
                "WHERE o.created_at >= now() - interval '30 days' GROUP BY 1 ORDER BY 1"
            ),
            params,
        )
        out["signups"] = [{"day": r.day.date().isoformat(), "count": int(r.n)} for r in signups]
        # Postgres sums come back as Decimal, which JSON would send as a string.
        return {k: (int(v) if isinstance(v, int | Decimal) else v) for k, v in out.items()}

    async def members_of(self, organization_id: uuid.UUID) -> list[dict[str, Any]]:
        rows = await self._s.execute(
            text(
                "SELECT id, email, name, role, status, created_at FROM members "
                "WHERE organization_id = :o ORDER BY created_at"
            ),
            {"o": organization_id},
        )
        return [dict(r._mapping) for r in rows]

    async def people(self, *, search: str = "", limit: int = 200) -> list[dict[str, Any]]:
        params: dict[str, Any] = {"limit": limit}
        where = "TRUE"
        if search:
            where = "(m.email ILIKE :q OR m.name ILIKE :q)"
            params["q"] = f"%{search}%"
        rows = await self._s.execute(
            text(
                "SELECT m.id, m.email, m.name, m.role, m.status, m.created_at, "
                "m.organization_id, o.name AS organization "
                "FROM members m JOIN organizations o ON o.id = m.organization_id "
                f"WHERE {where} ORDER BY m.created_at DESC LIMIT :limit"
            ),
            params,
        )
        return [dict(r._mapping) for r in rows]

    async def usage_by_model(
        self, *, since: dt.datetime, organization_id: uuid.UUID | None = None
    ) -> list[dict[str, Any]]:
        params: dict[str, Any] = {"since": since}
        where = "created_at >= :since AND kind = 'model'"
        if organization_id:
            where += " AND organization_id = :o"
            params["o"] = organization_id
        rows = await self._s.execute(
            text(
                "SELECT COALESCE(provider, '') AS provider, COALESCE(model, '') AS model, "
                "count(*) AS calls, COALESCE(SUM(input_tokens), 0) AS input_tokens, "
                "COALESCE(SUM(output_tokens), 0) AS output_tokens, "
                "COALESCE(SUM(cost_cents), 0) AS cost_cents "
                f"FROM usage_ledger WHERE {where} GROUP BY 1, 2 ORDER BY cost_cents DESC"
            ),
            params,
        )
        return [
            {k: (int(v) if k != "provider" and k != "model" else v) for k, v in r._mapping.items()}
            for r in rows
        ]
