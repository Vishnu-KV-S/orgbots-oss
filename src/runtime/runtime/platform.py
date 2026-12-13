"""The platform — plans, billing, resellers and the platform's API keys.

`domain.platform` says what each of these is; this module holds the rules that touch
the tables (migration 074) and the outside world (`gateway.payments`). Three services:

- **`PlatformService`** — who runs the platform and who resells it, the one page of API
  keys, AI keys (the platform's and each organization's own), plans, organizations'
  accounts, and what a plan lets an organization do.
- **`BillingService`** — checkout, the customer portal, cancelling, and the payment
  providers' webhooks, which are the only thing that ever makes a paid plan live.

Every change a person makes is recorded in the audit trail of the organization it
concerns — the platform's own (`PLATFORM_ORGANIZATION`) for a platform-wide one.
"""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import uuid
from dataclasses import dataclass
from typing import Any

from runtime.domain.errors import MissingCredentials
from runtime.domain.ids import OrganizationId
from runtime.domain.members import Member, clean_email
from runtime.domain.platform import (
    DEFAULT_PLANS,
    FREE_PLAN_CODE,
    INTEGRATION_GROUPS,
    INTEGRATIONS,
    INTEGRATIONS_BY_KEY,
    LLM_PROVIDERS,
    LLM_PROVIDERS_BY_NAME,
    PLATFORM_ORGANIZATION,
    UNLIMITED,
    Brand,
    Limits,
    PlanLimitError,
    PlatformError,
    bearer_ok,
    check_base_url,
    check_code,
    clean_domain,
    commission_cents,
    key_hint,
    month_start,
    razorpay_signature_ok,
    stripe_signature_ok,
)
from runtime.domain.token_savings import SETTING_KEYS, TokenSavings
from runtime.gateway.credentials import CredentialBroker
from runtime.gateway.payments import PaymentError, Razorpay, Stripe
from runtime.gateway.providers import _provider_for
from runtime.gateway.quota import PlanQuota
from runtime.gateway.vault import load_cipher
from runtime.observability.logging import get_logger
from runtime.org.audit import record
from runtime.persistence.repositories.platform import (
    AccountRow,
    PlanRow,
    ResellerRow,
    SubscriptionRow,
)
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory
from runtime.settings import Settings

log = get_logger("runtime.platform")

PLATFORM = uuid.UUID(PLATFORM_ORGANIZATION)


def _aad(key: str) -> bytes:
    return f"platform:{key}".encode()


def _month_start() -> dt.datetime:
    year, month = month_start()
    return dt.datetime(year, month, 1, tzinfo=dt.UTC)


async def _platform_record(uow: UnitOfWork, action: str, **kw: Any) -> None:
    """A line in the platform's own audit trail. Its organization row is the
    migration's; one restored without it gets it back rather than losing the line."""
    await uow.platform.create_organization(PLATFORM, "Platform")
    await record(uow, PLATFORM, action, **kw)


def _who(member: Member | None) -> str:
    return member.email if member else "the operator"


# --- views ----------------------------------------------------------------------------------


def plan_view(plan: PlanRow) -> dict[str, Any]:
    return {
        "id": str(plan.id),
        "reseller_id": str(plan.reseller_id) if plan.reseller_id else None,
        "base_plan_id": str(plan.base_plan_id) if plan.base_plan_id else None,
        "code": plan.code,
        "name": plan.name,
        "description": plan.description,
        "price_cents": plan.price_cents,
        "yearly_price_cents": plan.yearly_price_cents,
        "currency": plan.currency,
        "trial_days": plan.trial_days,
        "limits": Limits.of(plan.limits).as_dict() if plan.limits else {},
        "features": plan.features,
        "public": plan.public,
        "active": plan.active,
        "position": plan.position,
        "provider_ids": {k: v for k, v in plan.provider_ids.items() if k in ("apple", "google")},
    }


def reseller_view(r: ResellerRow) -> dict[str, Any]:
    return {
        "id": str(r.id),
        "name": r.name,
        "code": r.code,
        "status": r.status,
        "contact_email": r.contact_email,
        "domain": r.domain or "",
        "brand": Brand.of(r.brand).as_dict(),
        "commission_pct": r.commission_pct,
        "notes": r.notes,
        "created_at": r.created_at.isoformat(),
    }


def subscription_view(s: SubscriptionRow, plan: PlanRow | None = None) -> dict[str, Any]:
    return {
        "id": str(s.id),
        "plan_id": str(s.plan_id),
        "plan": plan.name if plan else None,
        "status": s.status,
        "interval": s.interval,
        "provider": s.provider,
        "current_period_end": s.current_period_end.isoformat() if s.current_period_end else None,
        "cancel_at_period_end": s.cancel_at_period_end,
        "created_at": s.created_at.isoformat(),
    }


@dataclass(frozen=True, slots=True)
class Access:
    """What the signed-in person may open besides their own organization."""

    platform_admin: bool
    resellers: tuple[tuple[ResellerRow, str], ...]


class PlatformService:
    def __init__(
        self,
        uow_factory: UnitOfWorkFactory,
        settings: Settings,
        *,
        quota: PlanQuota | None = None,
    ) -> None:
        self._uow = uow_factory
        self._settings = settings
        self._quota = quota

    @property
    def saas(self) -> bool:
        return self._settings.edition == "saas"

    def _need_saas(self) -> None:
        if not self.saas:
            raise PlatformError(
                "plans, billing and resellers are for a hosted runtime "
                "(RUNTIME_EDITION=saas); a self-hosted one has every feature already"
            )

    def _forget(self, organization_id: uuid.UUID) -> None:
        if self._quota is not None:
            self._quota.forget(organization_id)

    # --- who may open what ---------------------------------------------------------------

    def _bootstrap_admins(self) -> set[str]:
        return {e.strip().lower() for e in self._settings.platform_admins.split(",") if e.strip()}

    async def access(self, member: Member | None) -> Access:
        if member is None:
            # One person, no sign-in: they run the platform, and resell nothing.
            return Access(platform_admin=True, resellers=())
        email = member.email.lower()
        async with self._uow() as uow:
            # Admins and reseller staff are named by email, so the address must be one
            # Google, GitHub or the operator vouched for: any organization's owner can
            # make a member with any address (an invitation, SCIM, their own single
            # sign-on) and sign in as it (migration 076).
            row = await uow.members.get(member.id)
            if row is None or row.email_verified_at is None or row.email.lower() != email:
                return Access(platform_admin=False, resellers=())
            admin = email in self._bootstrap_admins() or await uow.platform.is_admin(email)
            resellers = await uow.platform.resellers_of(email) if self.saas else []
        return Access(platform_admin=admin, resellers=tuple(resellers))

    async def require_admin(self, member: Member | None) -> None:
        if not (await self.access(member)).platform_admin:
            raise PermissionError("the platform panel is for the platform's admins")

    async def require_reseller(
        self, member: Member | None, reseller_id: uuid.UUID, *, owner: bool = False
    ) -> ResellerRow:
        """The reseller, if `member` works for it (or runs the platform)."""
        self._need_saas()
        access = await self.access(member)
        async with self._uow() as uow:
            reseller = await uow.platform.reseller(reseller_id)
        if reseller is None:
            raise LookupError(f"no reseller {reseller_id}")
        if access.platform_admin:
            return reseller
        for row, role in access.resellers:
            if row.id == reseller_id:
                if owner and role != "owner":
                    raise PermissionError("only the reseller's owners can do this")
                if row.status != "active":
                    raise PermissionError("this reseller account is suspended")
                return reseller
        raise PermissionError("this reseller panel isn't yours")

    async def admins(self) -> list[dict[str, Any]]:
        async with self._uow() as uow:
            saved = await uow.platform.admins()
        out = [
            {"email": e, "added_by": "settings", "created_at": None, "removable": False}
            for e in sorted(self._bootstrap_admins())
        ]
        known = {a["email"] for a in out}
        out += [
            {"email": e, "added_by": by, "created_at": at.isoformat(), "removable": True}
            for e, by, at in saved
            if e not in known
        ]
        return out

    async def add_admin(self, member: Member | None, email: str) -> None:
        email = clean_email(email)
        async with self._uow.transaction() as uow:
            await uow.platform.add_admin(email, _who(member))
            await _platform_record(uow, "platform.admin_added", actor=member, target=email)

    async def remove_admin(self, member: Member | None, email: str) -> None:
        email = clean_email(email)
        if member is not None and member.email.lower() == email:
            raise PlatformError("you can't remove yourself; ask another admin")
        async with self._uow.transaction() as uow:
            if not await uow.platform.remove_admin(email):
                raise LookupError(f"{email} isn't a platform admin here")
            await _platform_record(uow, "platform.admin_removed", actor=member, target=email)

    # --- token savings --------------------------------------------------------------------

    async def token_savings(self) -> TokenSavings:
        """The platform's token-saving switches (`domain.token_savings`); on unless saved off."""
        async with self._uow() as uow:
            saved = {row.key: row.value for row in await uow.platform.settings()}
        return TokenSavings.from_settings(saved)

    async def save_token_savings(
        self, member: Member | None, changes: dict[str, bool]
    ) -> TokenSavings:
        """Turn switches on or off; a switch not named keeps its setting. Each change is a
        line in the platform's audit trail. Bots pick it up within seconds
        (`org.token_savings.TTL_SECONDS`)."""
        unknown = [k for k in changes if k not in SETTING_KEYS]
        if unknown:
            raise PlatformError(f"no such switch: {', '.join(sorted(unknown))}")
        before = await self.token_savings()
        async with self._uow.transaction() as uow:
            for name, on in changes.items():
                if getattr(before, name) == on:
                    continue
                await uow.platform.put_setting(
                    SETTING_KEYS[name], value="on" if on else "off", by=_who(member)
                )
                await _platform_record(
                    uow,
                    "platform.token_saving_on" if on else "platform.token_saving_off",
                    actor=member,
                    target=name,
                )
        return await self.token_savings()

    # --- the API keys page ---------------------------------------------------------------

    def _help(self, text: str) -> str:
        ui = self._settings.ui_url.rstrip("/")
        public = (self._settings.public_url or ui + "/rt").rstrip("/")
        return text.replace("{ui_url}", ui).replace("{public_url}", public)

    async def integrations(self) -> dict[str, Any]:
        """Every value on the API keys page: whether it is set, and where from. A secret
        is never shown — only its last four characters."""
        async with self._uow() as uow:
            saved = {row.key: row for row in await uow.platform.settings()}
        fields = []
        for item in INTEGRATIONS:
            row = saved.get(item.key)
            env = getattr(self._settings, item.setting, None) if item.setting else None
            if row is not None:
                source, hint = "saved", row.hint
                value = row.value if not item.secret else ""
            elif env:
                source = "environment"
                hint = key_hint(str(env)) if item.secret else ""
                value = "" if item.secret else str(env)
            else:
                source, hint, value = "unset", "", ""
            fields.append(
                {
                    "key": item.key,
                    "label": item.label,
                    "group": item.group,
                    "secret": item.secret,
                    "help": self._help(item.help),
                    "placeholder": item.placeholder,
                    "applies": item.applies,
                    "source": source,
                    "set": source != "unset",
                    "hint": hint,
                    "value": value,
                    "updated_at": row.updated_at.isoformat() if row else None,
                    "updated_by": row.updated_by if row else "",
                }
            )
        return {
            "groups": [{"key": k, "label": label} for k, label in INTEGRATION_GROUPS],
            "fields": fields,
        }

    async def save_integrations(self, member: Member | None, values: dict[str, str | None]) -> None:
        """Saves the values given; an empty one clears what was saved (the environment's,
        if any, then shows through again)."""
        unknown = [k for k in values if k not in INTEGRATIONS_BY_KEY]
        if unknown:
            raise PlatformError(f"no such setting: {', '.join(sorted(unknown))}")
        cipher = None
        async with self._uow.transaction() as uow:
            for key, raw in values.items():
                item = INTEGRATIONS_BY_KEY[key]
                value = (raw or "").strip()
                if not value:
                    await uow.platform.delete_setting(key)
                    await _platform_record(uow, "platform.key_cleared", actor=member, target=key)
                    continue
                if len(value) > 40_000:
                    raise PlatformError(f"{item.label} is too long")
                if key == "billing_currency":
                    value = _currency(value)
                if item.secret:
                    cipher = cipher or load_cipher(self._settings)
                    sealed = cipher.encrypt(value, aad=_aad(key))
                    await uow.platform.put_setting(
                        key, sealed=sealed, hint=key_hint(value), by=_who(member)
                    )
                else:
                    await uow.platform.put_setting(key, value=value, by=_who(member))
                await _platform_record(uow, "platform.key_set", actor=member, target=key)

    async def values(self) -> dict[str, str]:
        """Every saved value, opened — for this process's own use, never a response."""
        async with self._uow() as uow:
            rows = await uow.platform.settings()
        out: dict[str, str] = {}
        cipher = None
        for row in rows:
            if row.ciphertext is not None and row.nonce is not None and row.key_id:
                try:
                    cipher = cipher or load_cipher(self._settings)
                    out[row.key] = cipher.decrypt(
                        row.key_id, row.nonce, row.ciphertext, aad=_aad(row.key)
                    )
                except Exception as exc:
                    log.warning("platform.key_unreadable", key=row.key, error=str(exc)[:200])
            else:
                out[row.key] = row.value
        return out

    async def value(self, key: str) -> str:
        """A key's value: the saved one, else the environment's, else empty."""
        saved = (await self.values()).get(key)
        if saved:
            return saved
        item = INTEGRATIONS_BY_KEY.get(key)
        env = getattr(self._settings, item.setting, None) if item and item.setting else None
        return str(env or "")

    async def overlaid(self, base: Settings) -> Settings:
        """`base` with the saved values in place of the environment's, for the settings
        the API keys page fills in."""
        try:
            saved = await self.values()
        except Exception as exc:
            log.warning("platform.overlay_skipped", error=str(exc)[:200])
            return base
        update = {
            item.setting: saved[item.key]
            for item in INTEGRATIONS
            if item.setting and saved.get(item.key)
        }
        return base.model_copy(update=update) if update else base

    # --- AI keys -------------------------------------------------------------------------

    def _broker(self) -> CredentialBroker:
        return CredentialBroker(self._uow, load_cipher(self._settings))

    async def ai_keys(self, organization_id: uuid.UUID) -> dict[str, Any]:
        """Every AI provider, and whether `organization_id` — or, for a customer, the
        platform — has a key for it."""
        broker = self._broker()
        org = OrganizationId(organization_id)
        platform = OrganizationId(PLATFORM)
        own_scope = organization_id == PLATFORM
        out = []
        for spec in LLM_PROVIDERS:
            mine = await broker.try_fetch_optional(org, spec.credential)
            url = await broker.try_fetch_optional(org, spec.url_credential)
            included = False
            if not own_scope:
                included = await broker.try_fetch_optional(platform, spec.credential) is not None
            out.append(
                {
                    "name": spec.name,
                    "label": spec.label,
                    "protocol": spec.protocol,
                    "signup_url": spec.signup_url,
                    "key_hint": spec.key_hint,
                    "needs_key": spec.auth != "none",
                    "custom_url": spec.custom_url,
                    "default_url": spec.base_url,
                    "suggested": list(spec.suggested),
                    "efforts": list(spec.efforts),
                    "set": mine is not None,
                    "hint": key_hint(mine.secret) if mine else "",
                    "base_url": url.secret if url else "",
                    "included": included,
                }
            )
        return {"providers": out}

    async def save_ai_key(
        self,
        member: Member | None,
        organization_id: uuid.UUID,
        provider: str,
        *,
        api_key: str | None,
        base_url: str | None,
    ) -> None:
        spec = LLM_PROVIDERS_BY_NAME.get(provider)
        if spec is None:
            raise PlatformError(f"no AI provider {provider!r}")
        if organization_id != PLATFORM and self.saas:
            limits = await self.limits(organization_id)
            if not limits.byok:
                raise PlanLimitError(
                    "your plan doesn't include your own AI keys; upgrade to add one"
                )
        broker = self._broker()
        org = OrganizationId(organization_id)
        by = _who(member)
        if organization_id == PLATFORM:
            # The migration makes its row; a database restored without it gets it back.
            async with self._uow.transaction() as uow:
                await uow.platform.create_organization(PLATFORM, "Platform")
        if api_key is not None:
            key = api_key.strip()
            if not key or len(key) > 2000:
                raise PlatformError("paste the whole key")
            await broker.put(
                org, name=spec.credential, provider=spec.name, secret=key, rotated_by=by
            )
        if base_url is not None:
            if not spec.custom_url:
                raise PlatformError(f"{spec.label}'s address is fixed")
            url = check_base_url(base_url)
            await broker.put(
                org, name=spec.url_credential, provider=spec.name, secret=url, rotated_by=by
            )
        async with self._uow.transaction() as uow:
            await record(uow, organization_id, "ai_key.set", actor=member, target=spec.name)
        self._forget(organization_id)

    async def delete_ai_key(
        self, member: Member | None, organization_id: uuid.UUID, provider: str
    ) -> None:
        spec = LLM_PROVIDERS_BY_NAME.get(provider)
        if spec is None:
            raise PlatformError(f"no AI provider {provider!r}")
        async with self._uow.transaction() as uow:
            gone = await uow.credentials.retire(organization_id, spec.credential, by=_who(member))
            gone += await uow.credentials.retire(
                organization_id, spec.url_credential, by=_who(member)
            )
            if not gone:
                raise LookupError(f"no {spec.label} key is saved")
            await record(uow, organization_id, "ai_key.removed", actor=member, target=spec.name)
        self._forget(organization_id)

    async def test_ai_key(
        self,
        organization_id: uuid.UUID,
        provider: str,
        *,
        api_key: str | None = None,
        base_url: str | None = None,
    ) -> dict[str, Any]:
        """Whether a key works — the one given, else the one saved — and the models it
        can use."""
        spec = LLM_PROVIDERS_BY_NAME.get(provider)
        if spec is None:
            raise PlatformError(f"no AI provider {provider!r}")
        broker = self._broker()
        org = OrganizationId(organization_id)
        if api_key is None:
            saved = await broker.try_fetch_optional(org, spec.credential)
            api_key = saved.secret if saved else None
        if base_url is None and spec.custom_url:
            saved_url = await broker.try_fetch_optional(org, spec.url_credential)
            base_url = saved_url.secret if saved_url else None
        if base_url:
            base_url = check_base_url(base_url)
        if not api_key and spec.auth != "none":
            raise PlatformError(f"no {spec.label} key to test")
        client: Any = _provider_for(spec)
        trusted = not self.saas or organization_id == PLATFORM
        client = client.bound(
            api_key or None, fingerprint="test", base_url=base_url, trusted_url=trusted
        )
        try:
            models = await client.list_models()
        except MissingCredentials as exc:
            return {"ok": False, "error": str(exc), "models": []}
        except Exception as exc:
            return {"ok": False, "error": str(exc)[:300], "models": []}
        return {"ok": True, "error": "", "models": models[:300]}

    # --- plans ---------------------------------------------------------------------------

    async def ensure_plans(self) -> None:
        async with self._uow.transaction() as uow:
            if await uow.platform.any_plans():
                return
            currency = "usd"
            for i, seed in enumerate(DEFAULT_PLANS):
                await uow.platform.create_plan(
                    uuid.uuid4(), None, {**seed, "position": i, "currency": currency}
                )

    async def plans(self, reseller_id: uuid.UUID | None = None) -> list[dict[str, Any]]:
        await self.ensure_plans()
        async with self._uow() as uow:
            rows = await uow.platform.plans(reseller_id=reseller_id)
        return [plan_view(p) for p in rows]

    async def save_plan(
        self,
        member: Member | None,
        fields: dict[str, Any],
        *,
        plan_id: uuid.UUID | None = None,
        reseller_id: uuid.UUID | None = None,
    ) -> dict[str, Any]:
        self._need_saas()
        await self.ensure_plans()
        clean = _plan_fields(fields, reseller=reseller_id is not None)
        async with self._uow.transaction() as uow:
            base: PlanRow | None = None
            if reseller_id is not None and "base_plan_id" in clean:
                base = await uow.platform.plan(clean["base_plan_id"])
                if base is None or base.reseller_id is not None:
                    raise PlatformError("a reseller's plan resells one of the platform's plans")
            if plan_id is None:
                if reseller_id is not None and "base_plan_id" not in clean:
                    raise PlatformError("choose which platform plan this one resells")
                if "code" not in clean or "name" not in clean:
                    raise PlatformError("a plan needs a code and a name")
                if await uow.platform.plan_by_code(clean["code"], reseller_id):
                    raise PlatformError(f"there's already a plan {clean['code']!r}")
                if "currency" not in clean:
                    # A resold plan is priced in its platform plan's currency.
                    clean["currency"] = base.currency if base else await self._currency()
                plan_id = uuid.uuid4()
                await uow.platform.create_plan(plan_id, reseller_id, clean)
                action = "plan.added"
            else:
                current = await uow.platform.plan(plan_id)
                if current is None or current.reseller_id != reseller_id:
                    raise LookupError(f"no plan {plan_id}")
                if (
                    current.code == FREE_PLAN_CODE
                    and clean.get("code", FREE_PLAN_CODE) != FREE_PLAN_CODE
                ):
                    raise PlatformError("the free plan's code stays 'free'")
                if (
                    "code" in clean
                    and clean["code"] != current.code
                    and await uow.platform.plan_by_code(clean["code"], reseller_id)
                ):
                    raise PlatformError(f"there's already a plan {clean['code']!r}")
                await uow.platform.update_plan(plan_id, clean)
                action = "plan.changed"
            plan = await uow.platform.plan(plan_id)
            assert plan is not None
            if reseller_id is not None:
                await _check_resold(uow, plan)
            await _platform_record(
                uow,
                action,
                actor=member,
                target=plan.name,
                detail={"plan_id": str(plan_id), "reseller_id": str(reseller_id or "")},
            )
        return plan_view(plan)

    async def delete_plan(
        self, member: Member | None, plan_id: uuid.UUID, *, reseller_id: uuid.UUID | None = None
    ) -> str:
        """Deletes a plan nobody was ever on; one in use is retired (inactive) instead,
        so its subscribers keep it until they change. Returns which."""
        self._need_saas()
        async with self._uow.transaction() as uow:
            plan = await uow.platform.plan(plan_id)
            if plan is None or plan.reseller_id != reseller_id:
                raise LookupError(f"no plan {plan_id}")
            if plan.code == FREE_PLAN_CODE and reseller_id is None:
                raise PlatformError("the free plan is where everyone without one lands; edit it")
            if await uow.platform.plan_in_use(plan_id):
                await uow.platform.update_plan(plan_id, {"active": False, "public": False})
                outcome = "retired"
            else:
                await uow.platform.delete_plan(plan_id)
                outcome = "deleted"
            await _platform_record(uow, f"plan.{outcome}", actor=member, target=plan.name)
        return outcome

    async def _currency(self) -> str:
        return _currency(await self.value("billing_currency") or "usd")

    # --- accounts ------------------------------------------------------------------------

    async def limits(self, organization_id: uuid.UUID) -> Limits:
        if not self.saas:
            return UNLIMITED
        await self.ensure_plans()
        async with self._uow() as uow:
            plan = await uow.platform.effective_plan(organization_id)
        return Limits.of(plan.limits) if plan else Limits(monthly_ai_cents=0)

    async def check_agent_slot(self, organization_id: uuid.UUID) -> None:
        """Refuses one more agent past the plan's."""
        if not self.saas:
            return
        limits = await self.limits(organization_id)
        if limits.max_agents is None:
            return
        async with self._uow() as uow:
            _, agents = await uow.platform.counts(organization_id)
        if agents >= limits.max_agents:
            raise PlanLimitError(
                f"your plan has room for {limits.max_agents} agents; upgrade under "
                "Settings → Billing to add more"
            )

    async def check_member_slot(self, organization_id: uuid.UUID) -> None:
        if not self.saas:
            return
        limits = await self.limits(organization_id)
        if limits.max_members is None:
            return
        async with self._uow() as uow:
            members, _ = await uow.platform.counts(organization_id)
        if members >= limits.max_members:
            raise PlanLimitError(
                f"your plan has room for {limits.max_members} "
                f"{'person' if limits.max_members == 1 else 'people'}; upgrade under "
                "Settings → Billing to invite more"
            )

    async def status(self, organization_id: uuid.UUID) -> AccountRow | None:
        async with self._uow() as uow:
            return await uow.platform.account(organization_id)

    async def broadcast(
        self,
        member: Member | None,
        *,
        title: str,
        body: str,
        organization_id: uuid.UUID | None = None,
        promotional: bool = False,
    ) -> dict[str, int]:
        """A notification from the platform to everyone with a device that can hear it —
        every organization, or one — on their phones and browsers, through the same outbox
        a bot's notes go through (`runtime.runtime.notifier`). Recorded in the platform's
        audit log with how far it went. A `promotional` one (offers, upgrades, marketing)
        reaches only the devices that opted in to promotions in the app (App Review 4.5.4)."""
        title, body = title.strip()[:120], body.strip()[:300]
        if not title or not body:
            raise PlatformError("a broadcast needs a title and a message")
        async with self._uow.transaction() as uow:
            if organization_id is not None and not await uow.platform.organization_exists(
                organization_id
            ):
                raise LookupError(f"no organization {organization_id}")
            organizations, devices = await uow.push.reach(organization_id, promotional=promotional)
            for org in organizations:
                await uow.push.notify(
                    uuid.uuid4(),
                    org,
                    bot_id=None,
                    kind="announcement",
                    title=title,
                    body=body,
                    url="/",
                    promotional=promotional,
                )
            await _platform_record(
                uow,
                "platform.broadcast",
                actor=member,
                actor_label="platform",
                detail={
                    "title": title,
                    "organization_id": str(organization_id) if organization_id else None,
                    "organizations": len(organizations),
                    "devices": devices,
                    "promotional": promotional,
                },
            )
        return {"organizations": len(organizations), "devices": devices}

    async def set_status(
        self,
        member: Member | None,
        organization_id: uuid.UUID,
        *,
        suspended: bool,
        reason: str = "",
    ) -> None:
        self._need_saas()
        if organization_id == PLATFORM:
            raise PlatformError("the platform's own organization can't be suspended")
        async with self._uow.transaction() as uow:
            if not await uow.platform.organization_exists(organization_id):
                raise LookupError(f"no organization {organization_id}")
            await uow.platform.set_status(
                organization_id, "suspended" if suspended else "active", reason.strip()[:300]
            )
            await record(
                uow,
                organization_id,
                "account.suspended" if suspended else "account.restored",
                actor=member,
                actor_label="platform",
                detail={"reason": reason[:300]} if reason else None,
            )
        self._forget(organization_id)

    async def set_reseller(
        self, member: Member | None, organization_id: uuid.UUID, reseller_id: uuid.UUID | None
    ) -> None:
        self._need_saas()
        async with self._uow.transaction() as uow:
            if reseller_id is not None and await uow.platform.reseller(reseller_id) is None:
                raise LookupError(f"no reseller {reseller_id}")
            await uow.platform.set_reseller(organization_id, reseller_id)
            await record(
                uow,
                organization_id,
                "account.reseller_changed",
                actor=member,
                detail={"reseller_id": str(reseller_id) if reseller_id else None},
            )

    async def assign_plan(
        self,
        member: Member | None,
        organization_id: uuid.UUID,
        plan_id: uuid.UUID,
        *,
        months: int | None = None,
        reseller_id: uuid.UUID | None = None,
    ) -> None:
        """Puts an organization on a plan by hand — a deal made outside the payment
        providers, or a reseller billing their customer themselves. `months` None is
        until changed."""
        self._need_saas()
        end = dt.datetime.now(dt.UTC) + dt.timedelta(days=31 * months) if months else None
        async with self._uow.transaction() as uow:
            plan = await uow.platform.plan(plan_id)
            if plan is None or (
                reseller_id is not None and plan.reseller_id not in (reseller_id, None)
            ):
                raise LookupError(f"no plan {plan_id}")
            if reseller_id is not None:
                account = await uow.platform.account(organization_id)
                if account is None or account.reseller_id != reseller_id:
                    raise LookupError(f"no customer {organization_id}")
            sub_id = uuid.uuid4()
            await uow.platform.add_subscription(
                sub_id,
                organization_id,
                plan_id,
                status="active",
                provider="manual",
                current_period_end=end,
            )
            ended = await uow.platform.end_other_subscriptions(organization_id, sub_id)
            await record(
                uow,
                organization_id,
                "billing.plan_assigned",
                actor=member,
                target=plan.name,
                detail={"months": months},
            )
        self._forget(organization_id)
        await BillingService(self._uow, self._settings, platform=self).cancel_at_providers(ended)

    async def usage(self, organization_id: uuid.UUID) -> dict[str, Any]:
        await self.ensure_plans()
        async with self._uow() as uow:
            plan = await uow.platform.effective_plan(organization_id) if self.saas else None
            members, agents = await uow.platform.counts(organization_id)
            own = await uow.platform.own_key_providers(organization_id)
            spent = await uow.platform.month_ai_cents(organization_id, _month_start(), own_keys=own)
            total = await uow.platform.month_ai_cents(organization_id, _month_start())
        limits = (
            (Limits.of(plan.limits) if plan else Limits(monthly_ai_cents=0))
            if self.saas
            else UNLIMITED
        )
        return {
            "agents": agents,
            "members": members,
            "ai_cents": spent,
            "ai_cents_all_keys": total,
            "own_keys": list(own),
            "limits": limits.as_dict(),
            "month_start": _month_start().date().isoformat(),
        }

    # --- sign-up ------------------------------------------------------------------------

    async def reseller_for(self, *, code: str = "", host: str = "") -> ResellerRow | None:
        if not self.saas:
            return None
        host = host.split(":", 1)[0].lower()
        async with self._uow() as uow:
            found = await uow.platform.reseller_by(code=code.strip().lower()) if code else None
            if found is None and host:
                found = await uow.platform.reseller_by(domain=host)
        return found if found is not None and found.status == "active" else None

    async def brand(self, *, code: str = "", host: str = "") -> dict[str, Any]:
        """How the sign-in page and the app look for a visitor: the reseller's brand
        when they came by its link or domain, else the platform's."""
        reseller = await self.reseller_for(code=code, host=host)
        out: dict[str, Any] = {
            "edition": self._settings.edition,
            "signup_open": self.saas and self._settings.signup_open,
            "reseller": None,
            "brand": Brand().as_dict(),
        }
        if reseller is not None:
            out["reseller"] = {"code": reseller.code, "name": reseller.name}
            out["brand"] = Brand.of(reseller.brand).as_dict()
        return out

    # --- resellers -----------------------------------------------------------------------

    async def resellers(self) -> list[dict[str, Any]]:
        async with self._uow() as uow:
            rows = await uow.platform.resellers()
            out = []
            for r in rows:
                view = reseller_view(r)
                view["staff"] = [
                    {"email": e, "role": role} for e, role, _ in await uow.platform.staff(r.id)
                ]
                out.append(view)
        return out

    async def save_reseller(
        self,
        member: Member | None,
        fields: dict[str, Any],
        *,
        reseller_id: uuid.UUID | None = None,
        limited: bool = False,
    ) -> dict[str, Any]:
        """Creates or changes a reseller. `limited` is the reseller editing itself: its
        brand, domain and contact — not its commission, code or status."""
        self._need_saas()
        clean = _reseller_fields(fields)
        if limited:
            clean = {
                k: v for k, v in clean.items() if k in ("brand", "domain", "contact_email", "name")
            }
        async with self._uow.transaction() as uow:
            if "code" in clean:
                other = await uow.platform.reseller_by(code=clean["code"])
                if other is not None and other.id != reseller_id:
                    raise PlatformError(f"the link code {clean['code']!r} is taken")
            if clean.get("domain"):
                other = await uow.platform.reseller_by(domain=clean["domain"])
                if other is not None and other.id != reseller_id:
                    raise PlatformError(f"{clean['domain']} is another reseller's")
            if reseller_id is None:
                if "name" not in clean or "code" not in clean:
                    raise PlatformError("a reseller needs a name and a link code")
                reseller_id = uuid.uuid4()
                await uow.platform.create_reseller(reseller_id, clean)
                if clean.get("contact_email"):
                    await uow.platform.add_staff(reseller_id, clean["contact_email"], "owner")
                action = "reseller.added"
            else:
                if await uow.platform.reseller(reseller_id) is None:
                    raise LookupError(f"no reseller {reseller_id}")
                await uow.platform.update_reseller(reseller_id, clean)
                action = "reseller.changed"
            row = await uow.platform.reseller(reseller_id)
            assert row is not None
            await _platform_record(uow, action, actor=member, target=row.name)
        return reseller_view(row)

    async def delete_reseller(self, member: Member | None, reseller_id: uuid.UUID) -> None:
        self._need_saas()
        async with self._uow.transaction() as uow:
            row = await uow.platform.reseller(reseller_id)
            if row is None:
                raise LookupError(f"no reseller {reseller_id}")
            await uow.platform.delete_reseller(reseller_id)
            await _platform_record(uow, "reseller.removed", actor=member, target=row.name)

    async def staff(self, reseller_id: uuid.UUID) -> list[dict[str, Any]]:
        async with self._uow() as uow:
            rows = await uow.platform.staff(reseller_id)
        return [{"email": e, "role": r, "created_at": at.isoformat()} for e, r, at in rows]

    async def add_staff(
        self, member: Member | None, reseller_id: uuid.UUID, email: str, role: str
    ) -> None:
        if role not in ("owner", "staff"):
            raise PlatformError("a reseller's people are owners or staff")
        email = clean_email(email)
        async with self._uow.transaction() as uow:
            await uow.platform.add_staff(reseller_id, email, role)
            await _platform_record(
                uow,
                "reseller.staff_added",
                actor=member,
                target=email,
                detail={"reseller_id": str(reseller_id), "role": role},
            )

    async def remove_staff(self, member: Member | None, reseller_id: uuid.UUID, email: str) -> None:
        email = clean_email(email)
        async with self._uow.transaction() as uow:
            owners = [e for e, r, _ in await uow.platform.staff(reseller_id) if r == "owner"]
            if owners == [email]:
                raise PlatformError("a reseller keeps at least one owner")
            if not await uow.platform.remove_staff(reseller_id, email):
                raise LookupError(f"{email} doesn't work for this reseller")
            await _platform_record(
                uow,
                "reseller.staff_removed",
                actor=member,
                target=email,
                detail={"reseller_id": str(reseller_id)},
            )

    # --- panels' numbers -------------------------------------------------------------------

    async def overview(self, reseller_id: uuid.UUID | None = None) -> dict[str, Any]:
        async with self._uow() as uow:
            out = await uow.platform.overview(
                since=_month_start(), reseller_id=reseller_id, exclude=(PLATFORM,)
            )
            if reseller_id is None:
                out["resellers"] = len(await uow.platform.resellers())
                out["usage_by_model"] = await uow.platform.usage_by_model(since=_month_start())
        out["edition"] = self._settings.edition
        return out

    async def organizations(
        self, *, reseller_id: uuid.UUID | None = None, search: str = "", offset: int = 0
    ) -> list[dict[str, Any]]:
        async with self._uow() as uow:
            rows = await uow.platform.organizations(
                since=_month_start(),
                reseller_id=reseller_id,
                search=search[:100],
                offset=offset,
                exclude=(PLATFORM,),
            )
        return [
            {
                "id": str(o.id),
                "name": o.name,
                "created_at": o.created_at.isoformat(),
                "status": o.status,
                "reseller_id": str(o.reseller_id) if o.reseller_id else None,
                "owner_email": o.owner_email,
                "members": o.members,
                "agents": o.agents,
                "plan": o.plan_name or "Free",
                "plan_code": o.plan_code or FREE_PLAN_CODE,
                "subscription_status": o.subscription_status,
                "month_ai_cents": o.month_ai_cents,
            }
            for o in rows
        ]

    async def organization(
        self, organization_id: uuid.UUID, *, reseller_id: uuid.UUID | None = None
    ) -> dict[str, Any]:
        async with self._uow() as uow:
            account = await uow.platform.account(organization_id)
            if reseller_id is not None and (account is None or account.reseller_id != reseller_id):
                raise LookupError(f"no customer {organization_id}")
            name = await uow.members.organization_name(organization_id)
            if not name and not await uow.platform.organization_exists(organization_id):
                raise LookupError(f"no organization {organization_id}")
            people = await uow.platform.members_of(organization_id)
            subs = await uow.platform.subscriptions(organization_id)
            plans = {s.plan_id: await uow.platform.plan(s.plan_id) for s in subs}
            payments = await uow.platform.payments(organization_id=organization_id, limit=50)
            models = await uow.platform.usage_by_model(
                since=_month_start(), organization_id=organization_id
            )
        return {
            "id": str(organization_id),
            "name": name,
            "status": account.status if account else "active",
            "suspended_reason": account.suspended_reason if account else "",
            "reseller_id": str(account.reseller_id) if account and account.reseller_id else None,
            "signup_source": account.signup_source if account else "",
            "members": [
                {**p, "id": str(p["id"]), "created_at": p["created_at"].isoformat()} for p in people
            ],
            "subscriptions": [subscription_view(s, plans.get(s.plan_id)) for s in subs],
            "payments": [_payment_view(p) for p in payments],
            "usage": await self.usage(organization_id),
            "usage_by_model": models,
        }

    async def payments(
        self, *, reseller_id: uuid.UUID | None = None, limit: int = 200
    ) -> list[dict[str, Any]]:
        async with self._uow() as uow:
            rows = await uow.platform.payments(reseller_id=reseller_id, limit=limit)
        return [_payment_view(p) for p in rows]

    async def people(self, search: str = "") -> list[dict[str, Any]]:
        async with self._uow() as uow:
            rows = await uow.platform.people(search=search[:100])
        return [
            {
                **r,
                "id": str(r["id"]),
                "organization_id": str(r["organization_id"]),
                "created_at": r["created_at"].isoformat(),
            }
            for r in rows
            if r["organization_id"] != PLATFORM
        ]


def _payment_view(p: Any) -> dict[str, Any]:
    return {
        "id": str(p.id),
        "organization_id": str(p.organization_id),
        "organization": p.organization,
        "reseller_id": str(p.reseller_id) if p.reseller_id else None,
        "reseller": p.reseller,
        "provider": p.provider,
        "amount_cents": p.amount_cents,
        "currency": p.currency,
        "status": p.status,
        "commission_cents": p.commission_cents,
        "description": p.description,
        "occurred_at": p.occurred_at.isoformat(),
    }


def _currency(value: str) -> str:
    code = value.strip().lower()
    if len(code) != 3 or not code.isalpha():
        raise PlatformError("a currency is three letters, like usd or inr")
    return code


def _plan_fields(raw: dict[str, Any], *, reseller: bool) -> dict[str, Any]:
    out: dict[str, Any] = {}
    if "code" in raw:
        out["code"] = check_code(str(raw["code"]), "plan code")
    if "name" in raw:
        name = str(raw["name"]).strip()
        if not name or len(name) > 60:
            raise PlatformError("a plan's name is 1 to 60 characters")
        out["name"] = name
    if "description" in raw:
        out["description"] = str(raw["description"] or "").strip()[:300]
    for key in ("price_cents", "yearly_price_cents", "trial_days", "position"):
        if key in raw and raw[key] is not None:
            n = int(raw[key])
            if n < 0 or n > 100_000_000:
                raise PlatformError(f"{key} is out of range")
            out[key] = n
    if out.get("trial_days", 0) > 365:
        raise PlatformError("a trial is at most a year")
    if raw.get("currency"):
        out["currency"] = _currency(str(raw["currency"]))
    for key in ("public", "active"):
        if key in raw and raw[key] is not None:
            out[key] = bool(raw[key])
    if "features" in raw:
        features = raw["features"] or []
        if not isinstance(features, list) or len(features) > 20:
            raise PlatformError("features are a list of up to 20 lines")
        out["features"] = [str(f).strip()[:80] for f in features if str(f).strip()]
    if "provider_ids" in raw and isinstance(raw["provider_ids"], dict):
        out["provider_ids"] = {
            k: str(v).strip()[:120]
            for k, v in raw["provider_ids"].items()
            if k in ("apple", "google") and v
        }
    if raw.get("base_plan_id"):
        out["base_plan_id"] = uuid.UUID(str(raw["base_plan_id"]))
    if "limits" in raw:
        if reseller:
            raise PlatformError("a reseller's plan gives what the platform plan it resells gives")
        out["limits"] = Limits.of(raw["limits"]).as_dict()
    return out


def _reseller_fields(raw: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    if "name" in raw:
        name = str(raw["name"]).strip()
        if not name or len(name) > 80:
            raise PlatformError("a reseller's name is 1 to 80 characters")
        out["name"] = name
    if "code" in raw:
        out["code"] = check_code(str(raw["code"]), "link code")
    if "status" in raw:
        if raw["status"] not in ("active", "suspended"):
            raise PlatformError("a reseller is active or suspended")
        out["status"] = raw["status"]
    if "contact_email" in raw:
        out["contact_email"] = clean_email(raw["contact_email"]) if raw["contact_email"] else ""
    if "domain" in raw:
        out["domain"] = clean_domain(str(raw["domain"] or "")) or None
    if "brand" in raw:
        out["brand"] = Brand.of(raw["brand"]).as_dict()
    if "commission_pct" in raw:
        pct = int(raw["commission_pct"])
        if not 0 <= pct <= 100:
            raise PlatformError("a commission is 0 to 100 percent")
        out["commission_pct"] = pct
    if "notes" in raw:
        out["notes"] = str(raw["notes"] or "")[:2000]
    return out


# --- sign-up --------------------------------------------------------------------------------


async def provision_organization(
    uow: UnitOfWork,
    *,
    email: str,
    name: str,
    reseller_id: uuid.UUID | None,
    source: str,
) -> uuid.UUID:
    """A new customer's own organization, made in the sign-up's transaction. They become
    its owner (the caller adds them); it starts on the free plan, as everyone without a
    subscription is."""
    organization_id = uuid.uuid4()
    first = (name or email.split("@", 1)[0]).strip().split(" ")[0][:40] or "My"
    await uow.platform.create_organization(organization_id, f"{first}'s workspace")
    await uow.platform.ensure_account(
        organization_id, reseller_id=reseller_id, owner_email=email, signup_source=source
    )
    return organization_id


# --- billing --------------------------------------------------------------------------------


STRIPE_STATUS = {
    "active": "active",
    "trialing": "trialing",
    "past_due": "past_due",
    "unpaid": "past_due",
    "canceled": "canceled",
    "incomplete": "pending",
    "incomplete_expired": "expired",
    "paused": "canceled",
}

RAZORPAY_STATUS = {
    # A mandate authorized, nothing charged yet — checkouts here have no trial, so this
    # is Stripe's `incomplete`: the plan goes live on `active`, once the charge clears.
    "created": "pending",
    "authenticated": "pending",
    "active": "active",
    "pending": "past_due",
    "halted": "past_due",
    "cancelled": "canceled",
    "completed": "expired",
    "expired": "expired",
    "paused": "canceled",
}


class BillingService:
    def __init__(
        self,
        uow_factory: UnitOfWorkFactory,
        settings: Settings,
        *,
        platform: PlatformService | None = None,
        transport: Any = None,
    ) -> None:
        self._uow = uow_factory
        self._settings = settings
        self._platform = platform or PlatformService(uow_factory, settings)
        self._transport = transport

    async def _stripe(self) -> Stripe:
        return Stripe(await self._platform.value("stripe_secret_key"), transport=self._transport)

    async def _razorpay(self) -> Razorpay:
        return Razorpay(
            await self._platform.value("razorpay_key_id"),
            await self._platform.value("razorpay_key_secret"),
            transport=self._transport,
        )

    async def providers(self) -> list[str]:
        values = await self._platform.values()
        out = []
        if values.get("stripe_secret_key"):
            out.append("stripe")
        if values.get("razorpay_key_id") and values.get("razorpay_key_secret"):
            out.append("razorpay")
        return out

    async def _offered(self, uow: UnitOfWork, account: AccountRow | None) -> list[PlanRow]:
        """The plans an organization may choose: its reseller's, if it is a reseller's
        customer and the reseller has any, else the platform's."""
        if account is not None and account.reseller_id is not None:
            own = await uow.platform.plans(reseller_id=account.reseller_id, include_inactive=False)
            if own:
                return [p for p in own if p.public]
        return [p for p in await uow.platform.plans(include_inactive=False) if p.public]

    async def view(self, organization_id: uuid.UUID) -> dict[str, Any]:
        """The organization's Billing page."""
        platform = self._platform
        await platform.ensure_plans()
        values = await platform.values()
        async with self._uow() as uow:
            account = await uow.platform.account(organization_id)
            plan = await uow.platform.effective_plan(organization_id)
            live = await uow.platform.live_subscription(organization_id)
            offered = await self._offered(uow, account)
            payments = await uow.platform.payments(organization_id=organization_id, limit=24)
            reseller = (
                await uow.platform.reseller(account.reseller_id)
                if account and account.reseller_id
                else None
            )
        return {
            "edition": self._settings.edition,
            "plan": plan_view(plan) if plan else None,
            "subscription": subscription_view(live, plan) if live else None,
            "plans": [plan_view(p) for p in offered],
            "providers": await self.providers(),
            "usage": await platform.usage(organization_id),
            "payments": [_payment_view(p) for p in payments],
            "can_manage": bool(account and account.customer_ids.get("stripe")),
            "status": account.status if account else "active",
            "suspended_reason": account.suspended_reason if account else "",
            "sold_by": Brand.of(reseller.brand).app_name or reseller.name if reseller else None,
            "app_store": {
                "ios_key": values.get("revenuecat_ios_key", ""),
                "android_key": values.get("revenuecat_android_key", ""),
                "products": {
                    p.code: {k: v for k, v in p.provider_ids.items() if k in ("apple", "google")}
                    for p in offered
                },
            },
        }

    async def checkout(
        self,
        member: Member | None,
        organization_id: uuid.UUID,
        plan_id: uuid.UUID,
        *,
        interval: str = "month",
        provider: str | None = None,
        return_url: str = "",
    ) -> dict[str, Any]:
        """Starts a change of plan: a free plan takes effect at once; a paid one returns
        the payment provider's page to send the person to. The plan goes live only when
        the provider's webhook says it was paid."""
        self._platform._need_saas()
        if interval not in ("month", "year"):
            raise PlatformError("a plan is paid monthly or yearly")
        async with self._uow() as uow:
            account = await uow.platform.account(organization_id)
            offered = {p.id: p for p in await self._offered(uow, account)}
        plan = offered.get(plan_id)
        if plan is None:
            raise LookupError("that plan isn't offered to you")
        amount = plan.yearly_price_cents if interval == "year" else plan.price_cents
        if interval == "year" and not amount and plan.price_cents:
            raise PlatformError(f"{plan.name} isn't sold yearly")
        async with self._uow() as uow:
            live = await uow.platform.live_subscription(organization_id)
        _not_in_store(live)
        if amount == 0:
            if live is not None and live.provider != "manual" and live.current_period_end:
                # Down to a free plan from a paid one: what was paid for runs out first.
                await self.cancel(member, organization_id)
                return {"done": True, "url": None, "at_period_end": True}
            await self._activate_free(member, organization_id, plan)
            return {"done": True, "url": None}
        available = await self.providers()
        if not available:
            raise PlatformError("payments aren't set up yet; the platform's admin adds them")
        chosen = provider or available[0]
        if chosen not in available:
            raise PlatformError(f"{chosen} isn't set up here")
        back = (return_url or self._settings.ui_url.rstrip("/") + "/?settings=billing")[:500]
        sub_id = uuid.uuid4()
        if chosen == "stripe":
            async with self._uow() as uow:
                history = await uow.platform.subscriptions(organization_id)
            # One free trial an organization: a new checkout started just before a trial
            # ends would otherwise start another, and ending the old one at once would
            # leave the card never charged.
            trialed = any(h.provider in PAID_PROVIDERS and _went_live(h) for h in history)
            stripe = await self._stripe()
            checkout = await stripe.checkout(
                organization_id=str(organization_id),
                plan_code=plan.code,
                plan_name=plan.name,
                amount_cents=amount,
                currency=plan.currency,
                interval=interval,
                email=member.email if member else (account.owner_email if account else ""),
                customer_id=(account.customer_ids.get("stripe") if account else None),
                success_url=_with_query(back, "billing=done"),
                cancel_url=_with_query(back, "billing=cancelled"),
                trial_days=0 if trialed else plan.trial_days,
            )
        else:
            razorpay = await self._razorpay()
            cache_key = f"razorpay:{interval}:{plan.currency}:{amount}"
            rp_plan = plan.provider_ids.get(cache_key)
            if not rp_plan:
                rp_plan = await razorpay.plan(
                    name=plan.name, amount_cents=amount, currency=plan.currency, interval=interval
                )
                async with self._uow.transaction() as uow:
                    await uow.platform.update_plan(
                        plan.id, {"provider_ids": {**plan.provider_ids, cache_key: rp_plan}}
                    )
            checkout = await razorpay.checkout(
                razorpay_plan_id=rp_plan,
                interval=interval,
                notes={"organization_id": str(organization_id), "plan": plan.code},
            )
        async with self._uow.transaction() as uow:
            await uow.platform.ensure_account(organization_id)
            await uow.platform.add_subscription(
                sub_id,
                organization_id,
                plan.id,
                status="pending",
                provider=chosen,
                provider_ref=checkout.ref,
                interval=interval,
            )
            await record(
                uow,
                organization_id,
                "billing.checkout_started",
                actor=member,
                target=plan.name,
                detail={"provider": chosen, "interval": interval},
            )
        return {"done": False, "url": checkout.url}

    async def _activate_free(
        self, member: Member | None, organization_id: uuid.UUID, plan: PlanRow
    ) -> None:
        async with self._uow.transaction() as uow:
            sub_id = uuid.uuid4()
            await uow.platform.ensure_account(organization_id)
            await uow.platform.add_subscription(
                sub_id, organization_id, plan.id, status="active", provider="manual"
            )
            ended = await uow.platform.end_other_subscriptions(organization_id, sub_id)
            await record(
                uow, organization_id, "billing.plan_changed", actor=member, target=plan.name
            )
        self._platform._forget(organization_id)
        await self.cancel_at_providers(ended)

    async def portal(self, organization_id: uuid.UUID, return_url: str = "") -> str:
        async with self._uow() as uow:
            account = await uow.platform.account(organization_id)
        customer = account.customer_ids.get("stripe") if account else None
        if not customer:
            raise PlatformError("there's no card on file to manage")
        stripe = await self._stripe()
        return await stripe.portal(
            customer, return_url or self._settings.ui_url.rstrip("/") + "/?settings=billing"
        )

    async def cancel(self, member: Member | None, organization_id: uuid.UUID) -> None:
        """Cancels the paid plan at the end of what was paid for."""
        async with self._uow() as uow:
            live = await uow.platform.live_subscription(organization_id)
        if live is None:
            raise PlatformError("you're on the free plan already")
        _not_in_store(live)
        if live.provider in ("stripe", "razorpay") and live.provider_ref:
            client = await (self._stripe() if live.provider == "stripe" else self._razorpay())
            await client.cancel(live.provider_ref, at_period_end=True)
        async with self._uow.transaction() as uow:
            if live.provider == "manual" or live.current_period_end is None:
                await uow.platform.update_subscription(live.id, status="canceled")
            else:
                await uow.platform.update_subscription(live.id, cancel_at_period_end=True)
            await record(uow, organization_id, "billing.cancelled", actor=member)
        self._platform._forget(organization_id)

    async def cancel_at_providers(self, subs: list[SubscriptionRow]) -> None:
        """Stops billing for subscriptions a newer one replaced. Best-effort: a failure
        is logged for the platform's admin, and the replaced plan is already over here."""
        for sub in subs:
            if sub.provider not in ("stripe", "razorpay") or not sub.provider_ref:
                continue
            if sub.provider_ref.startswith("cs_"):
                continue  # a checkout never finished; there is nothing to cancel
            try:
                client = await (self._stripe() if sub.provider == "stripe" else self._razorpay())
                await client.cancel(sub.provider_ref, at_period_end=False)
            except PaymentError as exc:
                log.warning("billing.cancel_failed", provider=sub.provider, error=str(exc)[:200])

    # --- webhooks ----------------------------------------------------------------------

    async def _live(
        self,
        uow: UnitOfWork,
        organization_id: uuid.UUID,
        plan: PlanRow,
        *,
        provider: str,
        ref: str,
        status: str,
        interval: str = "month",
        period_end: dt.datetime | None = None,
        cancel_at_period_end: bool | None = None,
        pending_ref: str = "",
        revive: bool = False,
    ) -> tuple[SubscriptionRow, list[SubscriptionRow]]:
        """The provider's subscription `ref`, in `status` — found by its ref, or by the
        checkout that started it (`pending_ref`), else made. An event about a plan a newer
        one replaced — late, or out of order — leaves both alone, unless it is a new
        purchase (`revive`)."""
        sub = await uow.platform.subscription_by_ref(provider, ref)
        if sub is None and pending_ref:
            sub = await uow.platform.subscription_by_ref(provider, pending_ref)
        if sub is not None and sub.organization_id != organization_id:
            # A subscription belongs to the organization that bought it; an event naming
            # another one (a store's transfer or restore names whom the app said) must
            # not move it, nor end the other organization's plans.
            log.warning("billing.foreign_subscription", provider=provider, ref=ref[:64])
            raise ForeignSubscriptionError(ref)
        if sub is not None and not revive and status in ("trialing", "active", "past_due"):
            newer = await uow.platform.live_subscription(organization_id)
            if newer is not None and newer.id != sub.id and newer.created_at > sub.created_at:
                log.info("billing.stale_event", provider=provider, ref=ref[:64])
                return sub, []
        fields: dict[str, Any] = {"status": status, "plan_id": plan.id, "interval": interval}
        if period_end is not None:
            fields["current_period_end"] = period_end
        if cancel_at_period_end is not None:
            fields["cancel_at_period_end"] = cancel_at_period_end
        if sub is None:
            sub_id = uuid.uuid4()
            await uow.platform.ensure_account(organization_id)
            await uow.platform.add_subscription(
                sub_id,
                organization_id,
                plan.id,
                status=status,
                provider=provider,
                provider_ref=ref,
                interval=interval,
                current_period_end=period_end,
            )
        else:
            sub_id = sub.id
            if sub.provider_ref != ref:
                fields["provider_ref"] = ref
            await uow.platform.update_subscription(sub_id, **fields)
        ended: list[SubscriptionRow] = []
        if status in ("trialing", "active", "past_due"):
            ended = await uow.platform.end_other_subscriptions(organization_id, sub_id)
        found = await uow.platform.subscription(sub_id)
        assert found is not None
        return found, ended

    async def _plan_for(
        self, uow: UnitOfWork, organization_id: uuid.UUID, code: str
    ) -> PlanRow | None:
        account = await uow.platform.account(organization_id)
        if account is not None and account.reseller_id is not None:
            found = await uow.platform.plan_by_code(code, account.reseller_id)
            if found is not None:
                return found
        return await uow.platform.plan_by_code(code)

    async def _pay(
        self,
        uow: UnitOfWork,
        organization_id: uuid.UUID,
        *,
        provider: str,
        ref: str,
        amount_cents: int,
        currency: str,
        subscription_id: uuid.UUID | None,
        description: str,
    ) -> None:
        account = await uow.platform.account(organization_id)
        reseller = (
            await uow.platform.reseller(account.reseller_id)
            if account and account.reseller_id
            else None
        )
        added = await uow.platform.add_payment(
            organization_id,
            provider=provider,
            provider_ref=ref,
            amount_cents=amount_cents,
            currency=currency,
            subscription_id=subscription_id,
            reseller_id=reseller.id if reseller else None,
            commission_cents=commission_cents(amount_cents, reseller.commission_pct)
            if reseller
            else 0,
            description=description,
        )
        if added:
            await record(
                uow,
                organization_id,
                "billing.paid",
                actor_label=provider,
                detail={"amount_cents": amount_cents, "currency": currency},
            )

    async def stripe_webhook(self, payload: bytes, signature: str) -> str:
        secret = await self._platform.value("stripe_webhook_secret")
        if not stripe_signature_ok(payload, signature, secret):
            raise PermissionError("the Stripe signature doesn't match")
        event = json.loads(payload)
        kind = str(event.get("type", ""))
        obj = (event.get("data") or {}).get("object") or {}
        previous = (event.get("data") or {}).get("previous_attributes") or {}
        ended: list[SubscriptionRow] = []
        touched: uuid.UUID | None = None
        async with self._uow.transaction() as uow:
            if await uow.platform.seen_event("stripe", str(event.get("id", ""))):
                return "duplicate"
            if kind == "checkout.session.completed":
                org = _uuid(
                    (obj.get("metadata") or {}).get("organization_id")
                    or obj.get("client_reference_id")
                )
                if org is None:
                    return "ignored"
                if obj.get("customer"):
                    await uow.platform.set_customer_id(org, "stripe", str(obj["customer"]))
                plan = await self._plan_for(
                    uow, org, str((obj.get("metadata") or {}).get("plan", ""))
                )
                if plan is None or not obj.get("subscription"):
                    return "ignored"
                if obj.get("payment_status") not in ("paid", "no_payment_required"):
                    # A bank debit that has not cleared: the subscription's own events
                    # say when it is paid (or that it failed).
                    log.info("billing.checkout_unpaid", status=str(obj.get("payment_status")))
                    return "ignored"
                _, ended = await self._live(
                    uow,
                    org,
                    plan,
                    provider="stripe",
                    ref=str(obj["subscription"]),
                    status="trialing" if plan.trial_days else "active",
                    pending_ref=str(obj.get("id", "")),
                    revive=True,
                )
                touched = org
            elif kind.startswith("customer.subscription."):
                meta = obj.get("metadata") or {}
                org = _uuid(meta.get("organization_id"))
                if org is None and obj.get("customer"):
                    org = await uow.platform.organization_by_customer(
                        "stripe", str(obj["customer"])
                    )
                if org is None:
                    return "ignored"
                plan = await self._plan_for(uow, org, str(meta.get("plan", "")))
                if plan is None:
                    existing = await uow.platform.subscription_by_ref("stripe", str(obj.get("id")))
                    plan = await uow.platform.plan(existing.plan_id) if existing else None
                if plan is None:
                    return "ignored"
                status = STRIPE_STATUS.get(str(obj.get("status")), "past_due")
                if kind == "customer.subscription.deleted":
                    status = "canceled"
                item = ((obj.get("items") or {}).get("data") or [{}])[0]
                end = obj.get("current_period_end") or item.get("current_period_end")
                interval = ((item.get("price") or {}).get("recurring") or {}).get(
                    "interval", "month"
                )
                _, ended = await self._live(
                    uow,
                    org,
                    plan,
                    provider="stripe",
                    ref=str(obj.get("id")),
                    status=status,
                    interval="year" if interval == "year" else "month",
                    period_end=_epoch(end),
                    cancel_at_period_end=bool(obj.get("cancel_at_period_end")),
                    # A plan changed in Stripe's own pages is a new choice by the
                    # customer, not a late event about a replaced plan.
                    revive=kind == "customer.subscription.updated"
                    and bool({"items", "plan"} & set(previous)),
                )
                touched = org
            elif kind == "invoice.paid":
                org = None
                if obj.get("customer"):
                    org = await uow.platform.organization_by_customer(
                        "stripe", str(obj["customer"])
                    )
                sub_ref = obj.get("subscription") or (
                    ((obj.get("parent") or {}).get("subscription_details") or {}).get(
                        "subscription"
                    )
                )
                sub = (
                    await uow.platform.subscription_by_ref("stripe", str(sub_ref))
                    if sub_ref
                    else None
                )
                org = org or (sub.organization_id if sub else None)
                if org is None or not obj.get("amount_paid"):
                    return "ignored"
                await self._pay(
                    uow,
                    org,
                    provider="stripe",
                    ref=str(obj.get("id")),
                    amount_cents=int(obj["amount_paid"]),
                    currency=str(obj.get("currency", "usd")),
                    subscription_id=sub.id if sub else None,
                    description=str(obj.get("number") or "Subscription"),
                )
                touched = org
            else:
                return "ignored"
        if touched:
            self._platform._forget(touched)
        await self.cancel_at_providers(ended)
        return "ok"

    async def razorpay_webhook(self, payload: bytes, signature: str, event_id: str) -> str:
        secret = await self._platform.value("razorpay_webhook_secret")
        if not razorpay_signature_ok(payload, signature, secret):
            raise PermissionError("the Razorpay signature doesn't match")
        event = json.loads(payload)
        kind = str(event.get("event", ""))
        entity = ((event.get("payload") or {}).get("subscription") or {}).get("entity") or {}
        payment = ((event.get("payload") or {}).get("payment") or {}).get("entity") or {}
        if not kind.startswith("subscription.") or not entity:
            return "ignored"
        notes = entity.get("notes") or {}
        ended: list[SubscriptionRow] = []
        # Razorpay signs the body but not its event id header, and puts no time in the
        # signature: a signed body sent again is the same event, whatever header it
        # comes with — so the body's digest is the id when there is none, and counts too.
        digest = "sha256:" + hashlib.sha256(payload).hexdigest()
        async with self._uow.transaction() as uow:
            if await uow.platform.seen_event("razorpay", digest):
                return "duplicate"
            if event_id and await uow.platform.seen_event("razorpay", event_id):
                return "duplicate"
            org = _uuid(notes.get("organization_id"))
            existing = await uow.platform.subscription_by_ref("razorpay", str(entity.get("id")))
            if org is None and existing is not None:
                org = existing.organization_id
            if org is None:
                return "ignored"
            plan = await self._plan_for(uow, org, str(notes.get("plan", "")))
            if plan is None and existing is not None:
                plan = await uow.platform.plan(existing.plan_id)
            if plan is None:
                return "ignored"
            status = RAZORPAY_STATUS.get(str(entity.get("status")), "past_due")
            if status == "past_due" and not _razorpay_charged(entity, existing):
                # Behind on a payment it never made: a first charge that failed, which
                # buys nothing, as Stripe's `incomplete` does.
                status = "pending"
            if status == "pending" and existing is not None and existing.status in LIVE:
                # A late `authenticated` after the charge cleared changes nothing.
                status = existing.status
            interval = existing.interval if existing else "month"
            sub, ended = await self._live(
                uow,
                org,
                plan,
                provider="razorpay",
                ref=str(entity.get("id")),
                status=status,
                interval=interval,
                period_end=_epoch(entity.get("current_end")),
            )
            if kind == "subscription.charged" and payment.get("id"):
                await self._pay(
                    uow,
                    org,
                    provider="razorpay",
                    ref=str(payment["id"]),
                    amount_cents=int(payment.get("amount") or 0),
                    currency=str(payment.get("currency") or plan.currency),
                    subscription_id=sub.id,
                    description=plan.name,
                )
        self._platform._forget(org)
        await self.cancel_at_providers(ended)
        return "ok"

    async def revenuecat_webhook(self, payload: bytes, authorization: str) -> str:
        secret = await self._platform.value("revenuecat_webhook_secret")
        if not bearer_ok(authorization, secret):
            raise PermissionError("the RevenueCat authorization doesn't match")
        event = (json.loads(payload) or {}).get("event") or {}
        kind = str(event.get("type", ""))
        if (
            str(event.get("environment", "")).upper() != "PRODUCTION"
            and not self._settings.revenuecat_allow_sandbox
        ):
            # A TestFlight or Play test purchase costs nothing; it buys no plan here.
            return "ignored"
        org = _uuid(event.get("app_user_id"))
        if org is None:
            return "ignored"
        async with self._uow.transaction() as uow:
            if await uow.platform.seen_event("revenuecat", str(event.get("id", ""))):
                return "duplicate"
            if not await uow.platform.organization_exists(org):
                return "ignored"
            plan = await uow.platform.plan_by_product(str(event.get("product_id", "")))
            ref = str(event.get("original_transaction_id") or event.get("transaction_id") or "")
            if plan is None or not ref:
                return "ignored"
            status = {
                "INITIAL_PURCHASE": "active",
                "RENEWAL": "active",
                "PRODUCT_CHANGE": "active",
                "UNCANCELLATION": "active",
                "NON_RENEWING_PURCHASE": "active",
                "CANCELLATION": "active",
                "BILLING_ISSUE": "past_due",
                "EXPIRATION": "expired",
            }.get(kind)
            if status is None:
                return "ignored"
            if event.get("period_type") == "TRIAL" and status == "active":
                status = "trialing"
            sub, ended = await self._live(
                uow,
                org,
                plan,
                provider="revenuecat",
                ref=ref,
                status=status,
                period_end=_epoch_ms(event.get("expiration_at_ms")),
                cancel_at_period_end=kind == "CANCELLATION",
                revive=kind in ("INITIAL_PURCHASE", "PRODUCT_CHANGE", "UNCANCELLATION"),
            )
            price = event.get("price_in_purchased_currency") or event.get("price")
            if kind in ("INITIAL_PURCHASE", "RENEWAL", "NON_RENEWING_PURCHASE") and price:
                await self._pay(
                    uow,
                    org,
                    provider="revenuecat",
                    ref=str(event.get("transaction_id") or event.get("id")),
                    amount_cents=round(float(price) * 100),
                    currency=str(event.get("currency") or "usd"),
                    subscription_id=sub.id,
                    description=f"{plan.name} ({str(event.get('store', '')).lower()})",
                )
        self._platform._forget(org)
        await self.cancel_at_providers(ended)
        return "ok"


PAID_PROVIDERS = frozenset({"stripe", "razorpay", "revenuecat"})
LIVE = frozenset({"trialing", "active", "past_due"})
"""The statuses a subscription gives its plan in (`live_subscription`)."""


def _razorpay_charged(entity: dict[str, Any], existing: SubscriptionRow | None) -> bool:
    """Whether a Razorpay subscription was ever paid for: it counts its charges, and one
    already live here was."""
    try:
        paid = int(entity.get("paid_count") or 0)
    except (TypeError, ValueError):
        paid = 0
    return paid > 0 or (existing is not None and existing.status in LIVE)


def _went_live(sub: SubscriptionRow) -> bool:
    """Whether a subscription ever gave its plan — trial or paid — rather than being a
    checkout that was started and abandoned (and later swept up as `canceled` by
    `end_other_subscriptions`). A provider gives a period only once a subscription has
    started, and a Stripe checkout's `cs_` ref is replaced by its subscription's when
    the checkout completes."""
    if sub.status in LIVE or sub.current_period_end is not None:
        return True
    return (
        sub.provider == "stripe"
        and bool(sub.provider_ref)
        and not sub.provider_ref.startswith("cs_")
    )


class ForeignSubscriptionError(Exception):
    """A provider's event names a subscription another organization holds."""


async def _check_resold(uow: UnitOfWork, plan: PlanRow) -> None:
    """A reseller's plan resells one the platform offers — public and on sale — at its
    own price, which is never below the platform's own for that plan, in the same
    currency. The customer gets the platform's plan, AI allowance and all, and pays the
    platform; the reseller earns its commission on top. A copy priced at a cent would
    give a paid plan away as surely as a free one."""
    base = await uow.platform.plan(plan.base_plan_id) if plan.base_plan_id else None
    if base is None or base.reseller_id is not None or not base.public or not base.active:
        raise PlatformError("a reseller's plan resells one of the platform's public plans")
    paid = base.price_cents > 0 or base.yearly_price_cents > 0
    if not paid:
        return
    if plan.currency != base.currency:
        raise PlatformError(
            f"{base.name} is sold in {base.currency.upper()}; a plan reselling it is too"
        )
    if plan.price_cents <= 0:
        # A monthly checkout at nothing puts the organization on the plan at once.
        raise PlatformError(f"{base.name} is a paid plan; reselling it needs a price")
    monthly = base.price_cents or -(-base.yearly_price_cents // 12)
    if plan.price_cents < monthly:
        raise PlatformError(
            f"{base.name} is {_money(monthly, base.currency)} a month; a plan "
            "reselling it costs at least that"
        )
    if plan.yearly_price_cents > 0:
        # Not sold yearly by the platform: a year is still at least twelve months of it.
        floor = base.yearly_price_cents or base.price_cents * 12
        if plan.yearly_price_cents < floor:
            raise PlatformError(
                f"{base.name} is {_money(floor, base.currency)} a year; a plan reselling "
                "it costs at least that"
            )


def _money(cents: int, currency: str) -> str:
    return f"{cents / 100:,.2f} {currency.upper()}"


def _not_in_store(live: SubscriptionRow | None) -> None:
    """A plan bought in the App Store or Google Play is billed by the store, and only the
    store can stop or change it; ending it here would leave the store charging."""
    if live is not None and live.provider == "revenuecat":
        raise PlatformError(
            "this plan was bought in the App Store or Google Play — cancel or change it "
            "in the store's subscription settings first"
        )


def _uuid(value: Any) -> uuid.UUID | None:
    try:
        return uuid.UUID(str(value)) if value else None
    except ValueError:
        return None


def _epoch(value: Any) -> dt.datetime | None:
    try:
        return dt.datetime.fromtimestamp(int(value), dt.UTC) if value else None
    except (TypeError, ValueError):
        return None


def _epoch_ms(value: Any) -> dt.datetime | None:
    try:
        return dt.datetime.fromtimestamp(int(value) / 1000, dt.UTC) if value else None
    except (TypeError, ValueError):
        return None


def _with_query(url: str, query: str) -> str:
    return url + ("&" if "?" in url else "?") + query
