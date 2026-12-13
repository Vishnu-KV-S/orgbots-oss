"""The platform panel — `/v1/platform`, for the people who run the runtime itself.

Every organization, person, plan, reseller and payment on a hosted runtime; the one
page of API keys (sign-in, payments, apps, tools) and the platform's own AI keys, which
every customer without a key of their own runs on. Who may open it is
`PlatformService.access`: `Settings.platform_admins` and the admins they add — on a
self-hosted runtime without members, the one person.

`/v1/platform/access` is the exception: any signed-in person may ask what they may
open, which is how the web and phone apps decide whether to show the panels' links.

The rules are `runtime.runtime.platform`; this module translates them to HTTP. No
response carries a secret — only that one is set and its last four characters.
"""

from __future__ import annotations

import uuid
from collections.abc import Awaitable
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel, Field

from runtime.api.identity import current_member, platform_service
from runtime.domain.members import MemberError
from runtime.domain.platform import PLATFORM_ORGANIZATION, PlanLimitError, PlatformError
from runtime.gateway.payments import PaymentError
from runtime.gateway.vault import VaultUnavailableError
from runtime.runtime.platform import BillingService

router = APIRouter(prefix="/v1/platform", tags=["platform"])
access_router = APIRouter(prefix="/v1/platform", tags=["platform"])

PLATFORM = uuid.UUID(PLATFORM_ORGANIZATION)


def http_error(exc: Exception) -> HTTPException:
    """The platform's failures, as the statuses a page acts on."""
    if isinstance(exc, PlanLimitError):
        return HTTPException(status_code=status.HTTP_402_PAYMENT_REQUIRED, detail=str(exc))
    if isinstance(exc, PermissionError):
        return HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    if isinstance(exc, LookupError):
        return HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc).strip("'"))
    if isinstance(exc, VaultUnavailableError):
        return HTTPException(status_code=503, detail=str(exc).splitlines()[0])
    if isinstance(exc, PaymentError):
        return HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc))
    return HTTPException(status_code=422, detail=str(exc))


FAILURES = (
    PlatformError,
    MemberError,
    PermissionError,
    LookupError,
    PaymentError,
    VaultUnavailableError,
    ValueError,
)


async def run[T](call: Awaitable[T]) -> T:
    try:
        return await call
    except FAILURES as exc:
        raise http_error(exc) from exc


async def require_platform_admin(request: Request) -> None:
    await run(platform_service(request).require_admin(await current_member(request)))


async def agent_slot(request: Request, organization_id: uuid.UUID) -> None:
    """402 when the organization's plan has no room for another agent."""
    await run(platform_service(request).check_agent_slot(organization_id))


async def member_slot(request: Request, organization_id: uuid.UUID) -> None:
    """402 when the organization's plan has no room for another person."""
    await run(platform_service(request).check_member_slot(organization_id))


def _id(value: str) -> uuid.UUID:
    try:
        return uuid.UUID(value)
    except ValueError as exc:
        raise HTTPException(status_code=404, detail=f"no {value}") from exc


# --- what may I open? -----------------------------------------------------------------------


@access_router.get("/access")
async def access(request: Request) -> dict[str, Any]:
    service = platform_service(request)
    found = await service.access(await current_member(request))
    return {
        "edition": request.app.state.settings.edition,
        "platform_admin": found.platform_admin,
        "resellers": [
            {"id": str(r.id), "name": r.name, "code": r.code, "role": role}
            for r, role in found.resellers
        ],
    }


# --- bodies ---------------------------------------------------------------------------------


class ReasonBody(BaseModel):
    reason: str = Field(default="", max_length=300)


class ResellerLinkBody(BaseModel):
    reseller_id: str | None = None


class AssignPlanBody(BaseModel):
    plan_id: str
    months: int | None = Field(default=None, ge=1, le=120)


class TokenSavingsBody(BaseModel):
    """The switches to change; one left out keeps its setting."""

    stable_prompt_times: bool | None = None
    cache_friendly_prompts: bool | None = None


class IntegrationsBody(BaseModel):
    values: dict[str, str | None] = Field(repr=False)


class TestBody(BaseModel):
    service: str = Field(pattern="^(stripe|razorpay)$")


class AIKeyBody(BaseModel):
    api_key: str | None = Field(default=None, max_length=2000, repr=False)
    base_url: str | None = Field(default=None, max_length=500)


class AdminBody(BaseModel):
    email: str = Field(min_length=3, max_length=254)


class StaffBody(BaseModel):
    email: str = Field(min_length=3, max_length=254)
    role: str = "owner"


admin = [Depends(require_platform_admin)]


# --- the front page -------------------------------------------------------------------------


@router.get("/overview", dependencies=admin)
async def overview(request: Request) -> dict[str, Any]:
    return await platform_service(request).overview()


# --- organizations and people ------------------------------------------------------------


@router.get("/organizations", dependencies=admin)
async def organizations(request: Request, search: str = "", offset: int = 0) -> dict[str, Any]:
    rows = await platform_service(request).organizations(search=search, offset=max(0, offset))
    return {"organizations": rows}


@router.get("/organizations/{org_id}", dependencies=admin)
async def organization(org_id: str, request: Request) -> dict[str, Any]:
    return await run(platform_service(request).organization(_id(org_id)))


class BroadcastBody(BaseModel):
    title: str = Field(min_length=1, max_length=120)
    body: str = Field(min_length=1, max_length=300)
    organization_id: str | None = None
    """One organization's people only; everyone when left out."""
    promotional: bool = False
    """Offers, upgrades, marketing: only to devices that opted in to promotions."""


@router.post("/broadcast", dependencies=admin)
async def broadcast(body: BroadcastBody, request: Request) -> dict[str, Any]:
    """Notify everyone on the platform (or one organization) on their phones and
    browsers. Platform admins only, and audited."""
    return await run(
        platform_service(request).broadcast(
            await current_member(request),
            title=body.title,
            body=body.body,
            organization_id=_id(body.organization_id) if body.organization_id else None,
            promotional=body.promotional,
        )
    )


@router.post("/organizations/{org_id}/suspend", dependencies=admin)
async def suspend(org_id: str, body: ReasonBody, request: Request) -> dict[str, Any]:
    await run(
        platform_service(request).set_status(
            await current_member(request), _id(org_id), suspended=True, reason=body.reason
        )
    )
    _forget_suspension(request, org_id)
    return {"status": "suspended"}


@router.post("/organizations/{org_id}/restore", dependencies=admin)
async def restore(org_id: str, request: Request) -> dict[str, Any]:
    await run(
        platform_service(request).set_status(
            await current_member(request), _id(org_id), suspended=False
        )
    )
    _forget_suspension(request, org_id)
    return {"status": "active"}


@router.put("/organizations/{org_id}/reseller", dependencies=admin)
async def link_reseller(org_id: str, body: ResellerLinkBody, request: Request) -> dict[str, Any]:
    await run(
        platform_service(request).set_reseller(
            await current_member(request),
            _id(org_id),
            _id(body.reseller_id) if body.reseller_id else None,
        )
    )
    return {"reseller_id": body.reseller_id}


@router.post("/organizations/{org_id}/plan", dependencies=admin)
async def assign_plan(org_id: str, body: AssignPlanBody, request: Request) -> dict[str, Any]:
    await run(
        platform_service(request).assign_plan(
            await current_member(request), _id(org_id), _id(body.plan_id), months=body.months
        )
    )
    return await run(platform_service(request).organization(_id(org_id)))


@router.get("/people", dependencies=admin)
async def people(request: Request, search: str = "") -> dict[str, Any]:
    return {"people": await platform_service(request).people(search)}


def _forget_suspension(request: Request, org_id: str) -> None:
    cache = getattr(request.app.state, "suspensions", None)
    if cache is not None:
        cache.pop(org_id, None)


# --- plans ------------------------------------------------------------------------------------


@router.get("/plans", dependencies=admin)
async def plans(request: Request) -> dict[str, Any]:
    return {"plans": await platform_service(request).plans()}


@router.post("/plans", status_code=201, dependencies=admin)
async def add_plan(body: dict[str, Any], request: Request) -> dict[str, Any]:
    return await run(platform_service(request).save_plan(await current_member(request), body))


@router.patch("/plans/{plan_id}", dependencies=admin)
async def change_plan(plan_id: str, body: dict[str, Any], request: Request) -> dict[str, Any]:
    return await run(
        platform_service(request).save_plan(
            await current_member(request), body, plan_id=_id(plan_id)
        )
    )


@router.delete("/plans/{plan_id}", dependencies=admin)
async def delete_plan(plan_id: str, request: Request) -> dict[str, Any]:
    outcome = await run(
        platform_service(request).delete_plan(await current_member(request), _id(plan_id))
    )
    return {"outcome": outcome}


# --- resellers --------------------------------------------------------------------------------


@router.get("/resellers", dependencies=admin)
async def resellers(request: Request) -> dict[str, Any]:
    return {"resellers": await platform_service(request).resellers()}


@router.post("/resellers", status_code=201, dependencies=admin)
async def add_reseller(body: dict[str, Any], request: Request) -> dict[str, Any]:
    return await run(platform_service(request).save_reseller(await current_member(request), body))


@router.patch("/resellers/{reseller_id}", dependencies=admin)
async def change_reseller(
    reseller_id: str, body: dict[str, Any], request: Request
) -> dict[str, Any]:
    return await run(
        platform_service(request).save_reseller(
            await current_member(request), body, reseller_id=_id(reseller_id)
        )
    )


@router.delete("/resellers/{reseller_id}", dependencies=admin)
async def delete_reseller(reseller_id: str, request: Request) -> dict[str, Any]:
    await run(
        platform_service(request).delete_reseller(await current_member(request), _id(reseller_id))
    )
    return {"deleted": reseller_id}


@router.post("/resellers/{reseller_id}/staff", dependencies=admin)
async def add_staff(reseller_id: str, body: StaffBody, request: Request) -> dict[str, Any]:
    service = platform_service(request)
    await run(
        service.add_staff(await current_member(request), _id(reseller_id), body.email, body.role)
    )
    return {"staff": await service.staff(_id(reseller_id))}


@router.delete("/resellers/{reseller_id}/staff/{email}", dependencies=admin)
async def remove_staff(reseller_id: str, email: str, request: Request) -> dict[str, Any]:
    service = platform_service(request)
    await run(service.remove_staff(await current_member(request), _id(reseller_id), email))
    return {"staff": await service.staff(_id(reseller_id))}


# --- money ------------------------------------------------------------------------------------


@router.get("/payments", dependencies=admin)
async def payments(request: Request) -> dict[str, Any]:
    return {"payments": await platform_service(request).payments()}


# --- token savings -----------------------------------------------------------------------------


@router.get("/token-savings", dependencies=admin)
async def token_savings(request: Request) -> dict[str, Any]:
    """How every bot's prompt is laid out for the providers' caches (`domain.token_savings`)."""
    return (await platform_service(request).token_savings()).view()


@router.put("/token-savings", dependencies=admin)
async def save_token_savings(body: TokenSavingsBody, request: Request) -> dict[str, Any]:
    changes = body.model_dump(exclude_none=True)
    saved = await run(
        platform_service(request).save_token_savings(await current_member(request), changes)
    )
    return saved.view()


# --- the API keys page ------------------------------------------------------------------------


@router.get("/integrations", dependencies=admin)
async def integrations(request: Request) -> dict[str, Any]:
    return await run(platform_service(request).integrations())


@router.put("/integrations", dependencies=admin)
async def save_integrations(body: IntegrationsBody, request: Request) -> dict[str, Any]:
    service = platform_service(request)
    await run(service.save_integrations(await current_member(request), body.values))
    await apply_saved_settings(request)
    return await run(service.integrations())


@router.post("/integrations/test", dependencies=admin)
async def test_integration(body: TestBody, request: Request) -> dict[str, Any]:
    billing: BillingService = BillingService(
        request.app.state.uow, request.app.state.settings, platform=platform_service(request)
    )
    try:
        client = await (billing._stripe() if body.service == "stripe" else billing._razorpay())
        account = await client.check()
    except PaymentError as exc:
        return {"ok": False, "error": str(exc)}
    return {"ok": True, "account": account}


async def apply_saved_settings(request: Request) -> None:
    """Puts the saved values in place of the environment's in this process, at once:
    the sign-in buttons, the connected apps. The services this process keeps on
    `app.state` are handed the new settings where they hold any."""
    state = request.app.state
    base = getattr(state, "base_settings", None) or state.settings
    state.base_settings = base
    overlaid = await platform_service(request).overlaid(base)
    state.settings = overlaid
    for name in ("members", "platform", "billing", "enterprise"):
        service = getattr(state, name, None)
        if service is not None and hasattr(service, "_settings"):
            service._settings = overlaid


# --- the platform's AI keys -------------------------------------------------------------------


@router.get("/ai-keys", dependencies=admin)
async def ai_keys(request: Request) -> dict[str, Any]:
    return await run(platform_service(request).ai_keys(PLATFORM))


@router.put("/ai-keys/{provider}", dependencies=admin)
async def save_ai_key(provider: str, body: AIKeyBody, request: Request) -> dict[str, Any]:
    service = platform_service(request)
    await run(
        service.save_ai_key(
            await current_member(request),
            PLATFORM,
            provider,
            api_key=body.api_key,
            base_url=body.base_url,
        )
    )
    return await run(service.ai_keys(PLATFORM))


@router.delete("/ai-keys/{provider}", dependencies=admin)
async def delete_ai_key(provider: str, request: Request) -> dict[str, Any]:
    service = platform_service(request)
    await run(service.delete_ai_key(await current_member(request), PLATFORM, provider))
    return await run(service.ai_keys(PLATFORM))


@router.post("/ai-keys/{provider}/test", dependencies=admin)
async def test_ai_key(provider: str, body: AIKeyBody, request: Request) -> dict[str, Any]:
    return await run(
        platform_service(request).test_ai_key(
            PLATFORM, provider, api_key=body.api_key, base_url=body.base_url
        )
    )


# --- admins and the trail -------------------------------------------------------------------


@router.get("/admins", dependencies=admin)
async def admins(request: Request) -> dict[str, Any]:
    return {"admins": await platform_service(request).admins()}


@router.post("/admins", dependencies=admin)
async def add_admin(body: AdminBody, request: Request) -> dict[str, Any]:
    service = platform_service(request)
    await run(service.add_admin(await current_member(request), body.email))
    return {"admins": await service.admins()}


@router.delete("/admins/{email}", dependencies=admin)
async def remove_admin(email: str, request: Request) -> dict[str, Any]:
    service = platform_service(request)
    await run(service.remove_admin(await current_member(request), email))
    return {"admins": await service.admins()}


@router.get("/audit", dependencies=admin)
async def audit(request: Request, action: str = "") -> dict[str, Any]:
    async with request.app.state.uow() as uow:
        rows = await uow.org_audit.recent(PLATFORM, action=action[:60], limit=300)
    return {
        "events": [
            {
                "id": r.id,
                "occurred_at": r.occurred_at.isoformat(),
                "actor": r.actor,
                "action": r.action,
                "target": r.target,
                "detail": r.detail,
            }
            for r in rows
        ]
    }
