"""Payment providers — Stripe and Razorpay, spoken over HTTPS.

The platform sells subscriptions through whichever of the two its admin has keys for
(`domain.platform.INTEGRATIONS`): Stripe for cards worldwide, Razorpay for India (UPI,
cards, netbanking). Both host the payment page themselves, so no card number ever
reaches this runtime; what comes back is a webhook (`runtime.platform.BillingService`)
saying a subscription started, renewed, failed or ended.

Plain REST, no SDK: the handful of calls made here are stable, and a vendor SDK per
provider would be a dependency each for four requests. Every failure is a
`PaymentError` carrying the provider's own message, which is what a platform admin
needs to fix a key or a plan.

In-app purchases (Apple, Google) do not come through here: the app buys through the
store and RevenueCat tells the runtime (`/v1/billing/webhooks/revenuecat`).
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any
from urllib.parse import urlencode

import httpx

STRIPE_API = "https://api.stripe.com/v1"
RAZORPAY_API = "https://api.razorpay.com/v1"
TIMEOUT = httpx.Timeout(30.0, connect=10.0)


class PaymentError(Exception):
    """A payment provider refused, or could not be reached. The message says why."""


@dataclass(frozen=True, slots=True)
class Checkout:
    url: str
    ref: str
    """The provider's id for what was started — a Stripe checkout session, a Razorpay
    subscription."""


def _form(data: dict[str, Any], prefix: str = "") -> list[tuple[str, str]]:
    """Stripe's form encoding: nested keys as `a[b][c]`, lists as `a[0]`."""
    out: list[tuple[str, str]] = []
    for key, value in data.items():
        name = f"{prefix}[{key}]" if prefix else str(key)
        if value is None:
            continue
        if isinstance(value, dict):
            out.extend(_form(value, name))
        elif isinstance(value, list):
            for i, item in enumerate(value):
                if isinstance(item, dict):
                    out.extend(_form(item, f"{name}[{i}]"))
                else:
                    out.append((f"{name}[{i}]", str(item)))
        elif isinstance(value, bool):
            out.append((name, "true" if value else "false"))
        else:
            out.append((name, str(value)))
    return out


def _message(response: httpx.Response) -> str:
    try:
        data = response.json()
    except ValueError:
        return response.text[:300] or response.reason_phrase
    error = data.get("error") if isinstance(data, dict) else None
    if isinstance(error, dict):
        return str(error.get("description") or error.get("message") or error)[:300]
    return str(data)[:300]


class Stripe:
    def __init__(self, secret_key: str, *, transport: httpx.AsyncBaseTransport | None = None):
        if not secret_key:
            raise PaymentError("Stripe isn't set up: add its secret key on the API keys page")
        self._key = secret_key
        self._transport = transport

    async def _call(self, method: str, path: str, data: dict[str, Any] | None = None) -> Any:
        async with httpx.AsyncClient(transport=self._transport, timeout=TIMEOUT) as client:
            try:
                encoded = urlencode(_form(data or {}))
                response = await client.request(
                    method,
                    f"{STRIPE_API}{path}" + (f"?{encoded}" if method == "GET" and encoded else ""),
                    content=encoded if method != "GET" else None,
                    headers={"content-type": "application/x-www-form-urlencoded"},
                    auth=(self._key, ""),
                )
            except httpx.HTTPError as exc:
                raise PaymentError(f"couldn't reach Stripe: {exc}") from exc
        if response.status_code >= 400:
            raise PaymentError(f"Stripe: {_message(response)}")
        return response.json()

    async def checkout(
        self,
        *,
        organization_id: str,
        plan_code: str,
        plan_name: str,
        amount_cents: int,
        currency: str,
        interval: str,
        email: str,
        customer_id: str | None,
        success_url: str,
        cancel_url: str,
        trial_days: int = 0,
    ) -> Checkout:
        """A hosted checkout page for a subscription. The price is given inline, so a
        plan needs no price object made in Stripe first — and a price change applies to
        the next checkout without anyone touching the dashboard."""
        metadata = {"organization_id": organization_id, "plan": plan_code}
        data: dict[str, Any] = {
            "mode": "subscription",
            "success_url": success_url,
            "cancel_url": cancel_url,
            "client_reference_id": organization_id,
            "metadata": metadata,
            "allow_promotion_codes": True,
            "line_items": [
                {
                    "quantity": 1,
                    "price_data": {
                        "currency": currency,
                        "unit_amount": amount_cents,
                        "recurring": {"interval": interval},
                        "product_data": {"name": plan_name},
                    },
                }
            ],
            "subscription_data": {
                "metadata": metadata,
                "trial_period_days": trial_days or None,
            },
        }
        if customer_id:
            data["customer"] = customer_id
        elif email:
            data["customer_email"] = email
        session = await self._call("POST", "/checkout/sessions", data)
        return Checkout(url=session["url"], ref=session["id"])

    async def portal(self, customer_id: str, return_url: str) -> str:
        """Stripe's own page for changing a card, seeing invoices and cancelling."""
        session = await self._call(
            "POST", "/billing_portal/sessions", {"customer": customer_id, "return_url": return_url}
        )
        return str(session["url"])

    async def cancel(self, subscription_id: str, *, at_period_end: bool = True) -> None:
        if at_period_end:
            await self._call(
                "POST", f"/subscriptions/{subscription_id}", {"cancel_at_period_end": True}
            )
        else:
            await self._call("DELETE", f"/subscriptions/{subscription_id}")

    async def subscription(self, subscription_id: str) -> dict[str, Any]:
        return dict(await self._call("GET", f"/subscriptions/{subscription_id}"))

    async def check(self) -> str:
        """Whether the key works; the account's name if it does."""
        account = await self._call("GET", "/account")
        settings = account.get("settings") or {}
        return str((settings.get("dashboard") or {}).get("display_name") or account.get("id"))


class Razorpay:
    def __init__(
        self, key_id: str, key_secret: str, *, transport: httpx.AsyncBaseTransport | None = None
    ):
        if not key_id or not key_secret:
            raise PaymentError(
                "Razorpay isn't set up: add its key ID and secret on the API keys page"
            )
        self._auth = (key_id, key_secret)
        self._transport = transport

    async def _call(self, method: str, path: str, body: dict[str, Any] | None = None) -> Any:
        async with httpx.AsyncClient(transport=self._transport, timeout=TIMEOUT) as client:
            try:
                response = await client.request(
                    method, f"{RAZORPAY_API}{path}", json=body, auth=self._auth
                )
            except httpx.HTTPError as exc:
                raise PaymentError(f"couldn't reach Razorpay: {exc}") from exc
        if response.status_code >= 400:
            raise PaymentError(f"Razorpay: {_message(response)}")
        return response.json()

    async def plan(self, *, name: str, amount_cents: int, currency: str, interval: str) -> str:
        """A Razorpay plan for a price — Razorpay subscribes to plans, not to prices."""
        created = await self._call(
            "POST",
            "/plans",
            {
                "period": "yearly" if interval == "year" else "monthly",
                "interval": 1,
                "item": {"name": name, "amount": amount_cents, "currency": currency.upper()},
            },
        )
        return str(created["id"])

    async def checkout(
        self, *, razorpay_plan_id: str, interval: str, notes: dict[str, str]
    ) -> Checkout:
        """A subscription and its hosted payment link."""
        created = await self._call(
            "POST",
            "/subscriptions",
            {
                "plan_id": razorpay_plan_id,
                # Razorpay needs an end: ten years of monthly charges, or ten yearly.
                "total_count": 10 if interval == "year" else 120,
                "quantity": 1,
                "customer_notify": 1,
                "notes": notes,
            },
        )
        return Checkout(url=str(created["short_url"]), ref=str(created["id"]))

    async def cancel(self, subscription_id: str, *, at_period_end: bool = True) -> None:
        await self._call(
            "POST",
            f"/subscriptions/{subscription_id}/cancel",
            {"cancel_at_cycle_end": 1 if at_period_end else 0},
        )

    async def check(self) -> str:
        await self._call("GET", "/plans?count=1")
        return self._auth[0]
