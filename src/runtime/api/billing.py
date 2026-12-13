"""An organization's billing and its own AI keys, and the payment providers' webhooks.

- `/v1/billing` — the organization's plan, what it has used, the plans it may choose and
  the payments it made; checkout, the card portal and cancelling. Everyone signed in
  reads it; owners and admins change it.
- `/v1/ai-keys` — the organization's own AI keys (`domain.platform.LLM_PROVIDERS`),
  which its bots use in place of the platform's. Owners and admins only; no response
  carries a key, only its last four characters.
- `/v1/billing/webhooks/{stripe|razorpay|revenuecat}` — unauthenticated by session,
  authenticated by each provider's signature (`domain.platform`), and idempotent by
  event id. They are the only way a paid plan goes live.
- `/v1/brand` — public: how the sign-in page looks, for a reseller's link or domain.
"""

from __future__ import annotations

from typing import Any

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, Field

from runtime.api.bots import _organization
from runtime.api.identity import billing_service, current_member, platform_service
from runtime.api.platform import AIKeyBody, _id, run
from runtime.observability.logging import get_logger
from runtime.runtime.platform import ForeignSubscriptionError

log = get_logger("api.billing")

router = APIRouter(prefix="/v1/billing", tags=["billing"])
keys_router = APIRouter(prefix="/v1/ai-keys", tags=["billing"])
webhooks_router = APIRouter(prefix="/v1/billing/webhooks", tags=["billing"])
brand_router = APIRouter(prefix="/v1/brand", tags=["billing"])


async def _admin(request: Request) -> None:
    member = await current_member(request)
    if member is not None and not member.is_admin:
        raise HTTPException(status_code=403, detail="billing is for owners and admins")


class CheckoutBody(BaseModel):
    plan_id: str
    interval: str = Field(default="month", pattern="^(month|year)$")
    provider: str | None = Field(default=None, pattern="^(stripe|razorpay)$")
    return_url: str = Field(default="", max_length=500)


class ReturnBody(BaseModel):
    return_url: str = Field(default="", max_length=500)


def _return_url(request: Request, given: str) -> str:
    """Only back to this runtime's own UI — never an address a request chose."""
    ui = str(request.app.state.settings.ui_url).rstrip("/")
    if given.startswith("/") and not given.startswith("//"):
        return ui + given
    if given.startswith(ui + "/"):
        return given
    return ""


# --- the organization's billing ---------------------------------------------------------------


@router.get("")
async def billing(request: Request) -> dict[str, Any]:
    org = await _organization(request)
    member = await current_member(request)
    out = await billing_service(request).view(org)
    out["can_change"] = member is None or member.is_admin
    return out


@router.post("/checkout")
async def checkout(body: CheckoutBody, request: Request) -> dict[str, Any]:
    await _admin(request)
    org = await _organization(request)
    return await run(
        billing_service(request).checkout(
            await current_member(request),
            org,
            _id(body.plan_id),
            interval=body.interval,
            provider=body.provider,
            return_url=_return_url(request, body.return_url),
        )
    )


@router.post("/portal")
async def portal(body: ReturnBody, request: Request) -> dict[str, Any]:
    await _admin(request)
    org = await _organization(request)
    url = await run(billing_service(request).portal(org, _return_url(request, body.return_url)))
    return {"url": url}


@router.post("/cancel")
async def cancel(request: Request) -> dict[str, Any]:
    await _admin(request)
    org = await _organization(request)
    await run(billing_service(request).cancel(await current_member(request), org))
    return await billing_service(request).view(org)


# --- the organization's own AI keys -----------------------------------------------------------


@keys_router.get("")
async def ai_keys(request: Request) -> dict[str, Any]:
    await _admin(request)
    org = await _organization(request)
    out = await run(platform_service(request).ai_keys(org))
    out["byok"] = (await platform_service(request).limits(org)).byok
    return out


@keys_router.put("/{provider}")
async def save_ai_key(provider: str, body: AIKeyBody, request: Request) -> dict[str, Any]:
    await _admin(request)
    org = await _organization(request)
    service = platform_service(request)
    await run(
        service.save_ai_key(
            await current_member(request),
            org,
            provider,
            api_key=body.api_key,
            base_url=body.base_url,
        )
    )
    return await run(service.ai_keys(org))


@keys_router.delete("/{provider}")
async def delete_ai_key(provider: str, request: Request) -> dict[str, Any]:
    await _admin(request)
    org = await _organization(request)
    service = platform_service(request)
    await run(service.delete_ai_key(await current_member(request), org, provider))
    return await run(service.ai_keys(org))


@keys_router.post("/{provider}/test")
async def test_ai_key(provider: str, body: AIKeyBody, request: Request) -> dict[str, Any]:
    await _admin(request)
    org = await _organization(request)
    return await run(
        platform_service(request).test_ai_key(
            org, provider, api_key=body.api_key, base_url=body.base_url
        )
    )


# --- webhooks ---------------------------------------------------------------------------------


async def _webhook(request: Request, provider: str) -> dict[str, Any]:
    payload = await request.body()
    service = billing_service(request)
    headers = request.headers
    try:
        if provider == "stripe":
            outcome = await service.stripe_webhook(payload, headers.get("stripe-signature", ""))
        elif provider == "razorpay":
            outcome = await service.razorpay_webhook(
                payload,
                headers.get("x-razorpay-signature", ""),
                headers.get("x-razorpay-event-id", ""),
            )
        elif provider == "revenuecat":
            outcome = await service.revenuecat_webhook(payload, headers.get("authorization", ""))
        else:
            raise HTTPException(status_code=404, detail=f"no webhook for {provider!r}")
    except ForeignSubscriptionError:
        # Answered, so the provider does not send it again; nothing was changed.
        outcome = "ignored"
    except PermissionError as exc:
        log.warning("billing.webhook_refused", provider=provider, reason=str(exc))
        raise HTTPException(status_code=401, detail=str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail="not a JSON event") from exc
    log.info("billing.webhook", provider=provider, outcome=outcome)
    return {"received": True, "outcome": outcome}


@webhooks_router.post("/{provider}")
async def webhook(provider: str, request: Request) -> dict[str, Any]:
    return await _webhook(request, provider)


# --- the sign-in page's look ------------------------------------------------------------------


@brand_router.get("")
async def brand(request: Request, ref: str = "") -> dict[str, Any]:
    host = request.headers.get("x-forwarded-host") or request.headers.get("host") or ""
    return await platform_service(request).brand(code=ref[:40], host=host)
