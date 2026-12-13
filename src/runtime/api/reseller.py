"""A reseller's panel — `/v1/reseller/{reseller_id}`.

A reseller sells the platform under its own name: its customers are the organizations
that signed up by its link (`{ui_url}/signin?ref=<code>`) or on its domain, on the
reseller's own plans and prices, each of which resells one of the platform's plans and
gives what that plan gives. The reseller earns its commission on what its customers pay;
it can also put a customer on a plan by hand, when it bills them itself.

Its people (`reseller_staff`) open it by their email; owners also manage those people.
Platform admins may open any reseller's panel.
"""

from __future__ import annotations

import uuid
from typing import Any

from fastapi import APIRouter, Request
from pydantic import BaseModel, Field

from runtime.api.identity import current_member, platform_service
from runtime.api.platform import AssignPlanBody, ReasonBody, StaffBody, _forget_suspension, _id, run
from runtime.runtime.platform import reseller_view

router = APIRouter(prefix="/v1/reseller", tags=["reseller"])


class BrandBody(BaseModel):
    name: str | None = Field(default=None, max_length=80)
    contact_email: str | None = Field(default=None, max_length=254)
    domain: str | None = Field(default=None, max_length=253)
    brand: dict[str, Any] | None = None


async def _reseller(request: Request, reseller_id: str, *, owner: bool = False) -> uuid.UUID:
    rid = _id(reseller_id)
    await run(
        platform_service(request).require_reseller(await current_member(request), rid, owner=owner)
    )
    return rid


async def _customer(request: Request, rid: uuid.UUID, org_id: str) -> uuid.UUID:
    oid = _id(org_id)
    await run(platform_service(request).organization(oid, reseller_id=rid))
    return oid


@router.get("/{reseller_id}")
async def home(reseller_id: str, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id)
    service = platform_service(request)
    async with request.app.state.uow() as uow:
        row = await uow.platform.reseller(rid)
    assert row is not None
    ui = request.app.state.settings.ui_url.rstrip("/")
    return {
        "reseller": reseller_view(row),
        "overview": await service.overview(reseller_id=rid),
        "signup_url": f"https://{row.domain}/signin"
        if row.domain
        else f"{ui}/signin?ref={row.code}",
    }


@router.patch("/{reseller_id}")
async def change(reseller_id: str, body: BrandBody, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id, owner=True)
    return await run(
        platform_service(request).save_reseller(
            await current_member(request),
            body.model_dump(exclude_none=True),
            reseller_id=rid,
            limited=True,
        )
    )


# --- customers --------------------------------------------------------------------------------


@router.get("/{reseller_id}/customers")
async def customers(
    reseller_id: str, request: Request, search: str = "", offset: int = 0
) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id)
    rows = await platform_service(request).organizations(
        reseller_id=rid, search=search, offset=max(0, offset)
    )
    return {"customers": rows}


@router.get("/{reseller_id}/customers/{org_id}")
async def customer(reseller_id: str, org_id: str, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id)
    return await run(platform_service(request).organization(_id(org_id), reseller_id=rid))


@router.post("/{reseller_id}/customers/{org_id}/plan")
async def assign(
    reseller_id: str, org_id: str, body: AssignPlanBody, request: Request
) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id)
    oid = await _customer(request, rid, org_id)
    await run(
        platform_service(request).assign_plan(
            await current_member(request),
            oid,
            _id(body.plan_id),
            months=body.months,
            reseller_id=rid,
        )
    )
    return await run(platform_service(request).organization(oid, reseller_id=rid))


@router.post("/{reseller_id}/customers/{org_id}/suspend")
async def suspend(
    reseller_id: str, org_id: str, body: ReasonBody, request: Request
) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id)
    oid = await _customer(request, rid, org_id)
    await run(
        platform_service(request).set_status(
            await current_member(request), oid, suspended=True, reason=body.reason
        )
    )
    _forget_suspension(request, org_id)
    return {"status": "suspended"}


@router.post("/{reseller_id}/customers/{org_id}/restore")
async def restore(reseller_id: str, org_id: str, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id)
    oid = await _customer(request, rid, org_id)
    await run(
        platform_service(request).set_status(await current_member(request), oid, suspended=False)
    )
    _forget_suspension(request, org_id)
    return {"status": "active"}


# --- plans ------------------------------------------------------------------------------------


@router.get("/{reseller_id}/plans")
async def plans(reseller_id: str, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id)
    service = platform_service(request)
    return {
        "plans": await service.plans(reseller_id=rid),
        "base_plans": [p for p in await service.plans() if p["active"]],
    }


@router.post("/{reseller_id}/plans", status_code=201)
async def add_plan(reseller_id: str, body: dict[str, Any], request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id, owner=True)
    return await run(
        platform_service(request).save_plan(await current_member(request), body, reseller_id=rid)
    )


@router.patch("/{reseller_id}/plans/{plan_id}")
async def change_plan(
    reseller_id: str, plan_id: str, body: dict[str, Any], request: Request
) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id, owner=True)
    return await run(
        platform_service(request).save_plan(
            await current_member(request), body, plan_id=_id(plan_id), reseller_id=rid
        )
    )


@router.delete("/{reseller_id}/plans/{plan_id}")
async def delete_plan(reseller_id: str, plan_id: str, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id, owner=True)
    outcome = await run(
        platform_service(request).delete_plan(
            await current_member(request), _id(plan_id), reseller_id=rid
        )
    )
    return {"outcome": outcome}


# --- money and people ---------------------------------------------------------------------------


@router.get("/{reseller_id}/payments")
async def payments(reseller_id: str, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id)
    return {"payments": await platform_service(request).payments(reseller_id=rid)}


@router.get("/{reseller_id}/staff")
async def staff(reseller_id: str, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id)
    return {"staff": await platform_service(request).staff(rid)}


@router.post("/{reseller_id}/staff")
async def add_staff(reseller_id: str, body: StaffBody, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id, owner=True)
    service = platform_service(request)
    await run(service.add_staff(await current_member(request), rid, body.email, body.role))
    return {"staff": await service.staff(rid)}


@router.delete("/{reseller_id}/staff/{email}")
async def remove_staff(reseller_id: str, email: str, request: Request) -> dict[str, Any]:
    rid = await _reseller(request, reseller_id, owner=True)
    service = platform_service(request)
    await run(service.remove_staff(await current_member(request), rid, email))
    return {"staff": await service.staff(rid)}
