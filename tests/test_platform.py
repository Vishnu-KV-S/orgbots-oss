"""The platform: plans, billing, resellers, the API keys page and AI keys.

The first half needs no database — the webhook signatures, the rules on plans and
brands, and the chat-completions provider against a mock transport. The second runs a
hosted (`edition=saas`) runtime with members; sessions are faked at the one seam
`current_member` reads (`app.state.members.member_for`), as in `test_console_scoping`,
and Stripe is a mock transport that answers what Stripe would.
"""

from __future__ import annotations

import base64
import dataclasses
import datetime as dt
import hashlib
import hmac
import json
import os
import time
import uuid
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Any

import httpx
import pytest
import pytest_asyncio
from sqlalchemy import text

from runtime.api.app import create_app
from runtime.domain.errors import MissingCredentials, ModelCallNotAllowed
from runtime.domain.ids import OrganizationId
from runtime.domain.members import SESSION_COOKIE, Member, MemberError
from runtime.domain.platform import (
    LLM_PROVIDERS_BY_NAME,
    PLATFORM_ORGANIZATION,
    Brand,
    Limits,
    PlatformError,
    bearer_ok,
    commission_cents,
    razorpay_signature_ok,
    stripe_signature_ok,
)
from runtime.domain.specs import ModelProfile
from runtime.gateway.credentials import CredentialBroker
from runtime.gateway.models import ModelGateway, ModelRequest
from runtime.gateway.providers.chat_provider import ChatProvider
from runtime.gateway.quota import PlanQuota
from runtime.gateway.vault import load_cipher
from runtime.persistence.uow import UnitOfWorkFactory
from runtime.runtime.members import MemberService
from runtime.runtime.platform import BillingService, PlatformService
from runtime.runtime.run_service import RunService
from runtime.settings import Settings

PLATFORM = uuid.UUID(PLATFORM_ORGANIZATION)
PROFILE = ModelProfile(
    provider="openai",
    model="gpt-test",
    input_cents_per_mtok=1_000_000,
    output_cents_per_mtok=2_000_000,
    effort="high",
)


# --- without a database ----------------------------------------------------------------------


def _stripe_header(payload: bytes, secret: str, at: int | None = None) -> str:
    stamp = at if at is not None else int(time.time())
    sig = hmac.new(secret.encode(), f"{stamp}.".encode() + payload, hashlib.sha256).hexdigest()
    return f"t={stamp},v1={sig}"


def test_stripe_signature_holds_body_secret_and_time() -> None:
    body = b'{"id":"evt_1"}'
    assert stripe_signature_ok(body, _stripe_header(body, "whsec_a"), "whsec_a")
    assert not stripe_signature_ok(body + b" ", _stripe_header(body, "whsec_a"), "whsec_a")
    assert not stripe_signature_ok(body, _stripe_header(body, "whsec_b"), "whsec_a")
    stale = _stripe_header(body, "whsec_a", at=int(time.time()) - 3600)
    assert not stripe_signature_ok(body, stale, "whsec_a")
    assert not stripe_signature_ok(body, _stripe_header(body, ""), "")


def test_razorpay_and_revenuecat_signatures() -> None:
    body = b'{"event":"subscription.charged"}'
    good = hmac.new(b"rz", body, hashlib.sha256).hexdigest()
    assert razorpay_signature_ok(body, good, "rz")
    assert not razorpay_signature_ok(body, good, "other")
    assert bearer_ok("Bearer s3cret", "s3cret")
    assert bearer_ok("s3cret", "Bearer s3cret")
    assert not bearer_ok("Bearer nope", "s3cret")
    assert not bearer_ok("", "")


def test_plan_limits_brand_and_commission() -> None:
    limits = Limits.of({"max_agents": "3", "monthly_ai_cents": None, "byok": False})
    assert (limits.max_agents, limits.monthly_ai_cents, limits.byok) == (3, None, False)
    with pytest.raises(PlatformError):
        Limits.of({"max_agents": -1})
    assert Brand.of({"accent": "#12abEF", "logo_url": "https://x.test/l.png"}).accent == "#12abEF"
    with pytest.raises(PlatformError):
        Brand.of({"accent": "red"})
    with pytest.raises(PlatformError):
        Brand.of({"logo_url": "http://plain.test/l.png"})
    assert commission_cents(2000, 25) == 500
    assert commission_cents(999, 33) == 329
    assert commission_cents(100, 150) == 100


@dataclass
class Vendor:
    """A chat-completions endpoint: records what it was sent, answers in kind."""

    status: int = 200
    seen: list[httpx.Request] = field(default_factory=list)

    def handler(self, request: httpx.Request) -> httpx.Response:
        self.seen.append(request)
        if self.status != 200:
            return httpx.Response(self.status, json={"error": {"message": "bad key"}})
        if request.url.path.endswith("/models"):
            return httpx.Response(200, json={"data": [{"id": "gpt-b"}, {"id": "gpt-a"}]})
        return httpx.Response(
            200,
            json={
                "choices": [{"message": {"role": "assistant", "content": '{"ok": true}'}}],
                "usage": {"prompt_tokens": 10, "completion_tokens": 4},
            },
        )


def _chat(vendor: Vendor, key: str | None = "sk-org") -> ChatProvider:
    return ChatProvider(
        spec=LLM_PROVIDERS_BY_NAME["openai"],
        api_key=key,
        transport=httpx.MockTransport(vendor.handler),
    )


async def test_chat_provider_sends_one_turn_and_counts_what_came_back() -> None:
    vendor = Vendor()
    provider = _chat(vendor)
    req = ModelRequest(
        prompt="hello", system="be brief", metadata={"json_schema": {"type": "object"}}
    )
    response = await provider.complete(PROFILE, req)
    sent = json.loads(vendor.seen[0].content)
    assert vendor.seen[0].headers["authorization"] == "Bearer sk-org"
    assert str(vendor.seen[0].url) == "https://api.openai.com/v1/chat/completions"
    assert sent["model"] == "gpt-test" and sent["reasoning_effort"] == "high"
    assert sent["response_format"] == {"type": "json_object"}
    assert (
        sent["messages"][0]["role"] == "system" and "JSON Schema" in sent["messages"][0]["content"]
    )
    assert sent["messages"][1]["content"].startswith("hello")
    assert (response.text, response.input_tokens, response.output_tokens) == ('{"ok": true}', 10, 4)
    assert response.cost_cents == 10 + 8
    assert await provider.list_models() == ["gpt-a", "gpt-b"]


async def test_a_refused_key_is_a_missing_credential_not_a_retry() -> None:
    with pytest.raises(MissingCredentials, match="refused the key"):
        await _chat(Vendor(status=401)).complete(PROFILE, ModelRequest(prompt="hi"))
    with pytest.raises(MissingCredentials, match="no OpenAI key"):
        await _chat(Vendor(), key=None).complete(PROFILE, ModelRequest(prompt="hi"))


async def test_a_customers_own_server_cannot_be_a_private_address() -> None:
    provider = _chat(Vendor()).bound(
        "sk", base_url="http://169.254.169.254/latest", trusted_url=False
    )
    with pytest.raises(ModelCallNotAllowed, match="not a public address"):
        await provider.complete(PROFILE, ModelRequest(prompt="hi"))


def test_a_bound_provider_is_a_copy_with_its_own_key() -> None:
    shared = _chat(Vendor(), key=None)
    a = shared.bound("sk-a", fingerprint="a")
    b = shared.bound("sk-b", fingerprint="b")
    assert (shared.api_key, a.api_key, b.api_key) == (None, "sk-a", "sk-b")


# --- a hosted runtime ------------------------------------------------------------------------


class _Sessions:
    """Signed-in members without the sign-in. Each is stored as a member row the first
    time it is used, with its address proven — as a Google sign-in leaves it — since the
    platform's admins and resellers' staff are recognised only by a proven address
    (migration 076)."""

    def __init__(self, uow: UnitOfWorkFactory | None = None) -> None:
        self.by_token: dict[str, Member] = {}
        self._uow = uow
        self._stored: set[str] = set()

    async def member_for(self, token: str) -> Member | None:
        member = self.by_token.get(token)
        if member is None or self._uow is None or token in self._stored:
            return member
        async with self._uow.transaction() as uow:
            if not await uow.members.add(
                member.id,
                member.organization_id,
                email=member.email,
                name=member.name,
                role=member.role,
            ):
                row = await uow.members.by_email(member.organization_id, member.email)
                assert row is not None
                member = dataclasses.replace(member, id=row.id)
            await uow.members.mark_email_verified(member.id)
        self.by_token[token] = member
        self._stored.add(token)
        return member


class FakeStripe:
    def __init__(self) -> None:
        self.calls: list[tuple[str, str, str]] = []

    def handler(self, request: httpx.Request) -> httpx.Response:
        body = request.content.decode()
        self.calls.append((request.method, request.url.path, body))
        if request.url.path == "/v1/checkout/sessions":
            return httpx.Response(
                200, json={"id": "cs_test_1", "url": "https://checkout.stripe.test/cs_test_1"}
            )
        if request.url.path == "/v1/account":
            return httpx.Response(200, json={"id": "acct_1", "settings": {}})
        return httpx.Response(200, json={})


@dataclass
class Hosted:
    app: Any
    sessions: _Sessions
    uow: UnitOfWorkFactory
    settings: Settings
    stripe: FakeStripe
    clients: list[httpx.AsyncClient]

    def as_(self, org: uuid.UUID, email: str, role: str = "owner") -> httpx.AsyncClient:
        token = uuid.uuid4().hex
        self.sessions.by_token[token] = Member(
            id=uuid.uuid4(),
            organization_id=org,
            email=email,
            name="",
            role=role,  # type: ignore[arg-type]
        )
        client = httpx.AsyncClient(
            transport=httpx.ASGITransport(app=self.app),
            base_url="http://ui.test",
            cookies={SESSION_COOKIE: token},
        )
        self.clients.append(client)
        return client

    async def org(self, name: str, *, reseller: uuid.UUID | None = None) -> uuid.UUID:
        org = uuid.uuid4()
        async with self.uow.transaction() as uow:
            await uow.platform.create_organization(org, name)
            await uow.platform.ensure_account(
                org, reseller_id=reseller, owner_email=f"o@{name}.test"
            )
        return org


@pytest.fixture
def keys(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("RUNTIME_CREDENTIAL_KEYS", "k1:" + base64.b64encode(os.urandom(32)).decode())


@pytest_asyncio.fixture
async def hosted(
    settings: Settings, uow_factory: UnitOfWorkFactory, keys: None
) -> AsyncIterator[Hosted]:
    configured = settings.model_copy(
        update={
            "auth_mode": "members",
            "edition": "saas",
            "platform_admins": "boss@platform.test",
            "ui_url": "http://ui.test",
        }
    )
    app = create_app(configured)
    app.state.settings = configured
    app.state.uow = uow_factory
    app.state.service = RunService(uow_factory, settings=configured)
    sessions = _Sessions(uow_factory)
    app.state.members = sessions
    stripe = FakeStripe()
    platform = PlatformService(uow_factory, configured, quota=PlanQuota(uow_factory))
    app.state.platform = platform
    app.state.billing = BillingService(
        uow_factory, configured, platform=platform, transport=httpx.MockTransport(stripe.handler)
    )
    h = Hosted(app, sessions, uow_factory, configured, stripe, clients=[])
    try:
        yield h
    finally:
        for client in h.clients:
            await client.aclose()


@pytest.mark.integration
async def test_only_the_platforms_admins_open_its_panel(hosted: Hosted) -> None:
    org = await hosted.org("acme")
    customer = hosted.as_(org, "olive@acme.test")
    boss = hosted.as_(org, "boss@platform.test")
    assert (await customer.get("/v1/platform/overview")).status_code == 403
    access = (await customer.get("/v1/platform/access")).json()
    assert access == {"edition": "saas", "platform_admin": False, "resellers": []}
    overview = await boss.get("/v1/platform/overview")
    assert overview.status_code == 200 and overview.json()["organizations"] >= 1
    added = await boss.post("/v1/platform/admins", json={"email": "Second@Platform.test"})
    assert "second@platform.test" in {a["email"] for a in added.json()["admins"]}
    assert (
        await hosted.as_(org, "second@platform.test").get("/v1/platform/plans")
    ).status_code == 200


@pytest.mark.integration
async def test_the_api_keys_page_hides_secrets_and_takes_effect(hosted: Hosted) -> None:
    boss = hosted.as_(await hosted.org("acme"), "boss@platform.test")
    saved = await boss.put(
        "/v1/platform/integrations",
        json={
            "values": {"google_client_id": "gid.apps", "google_client_secret": "very-secret-1234"}
        },
    )
    assert saved.status_code == 200, saved.text
    fields = {f["key"]: f for f in saved.json()["fields"]}
    assert fields["google_client_id"]["value"] == "gid.apps"
    secret = fields["google_client_secret"]
    assert (secret["set"], secret["value"], secret["hint"]) == (True, "", "…1234")
    assert "very-secret" not in saved.text
    assert hosted.app.state.settings.google_client_secret == "very-secret-1234"
    async with hosted.uow() as uow:
        rows = {r.key: r for r in await uow.platform.settings()}
    assert rows["google_client_secret"].ciphertext and not rows["google_client_secret"].value
    cleared = await boss.put("/v1/platform/integrations", json={"values": {"google_client_id": ""}})
    assert {f["key"]: f for f in cleared.json()["fields"]}["google_client_id"]["set"] is False


@pytest.mark.integration
async def test_an_organizations_own_ai_key_wins_over_the_platforms(hosted: Hosted) -> None:
    org = await hosted.org("acme")
    boss = hosted.as_(org, "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    platform_saved = await boss.put(
        "/v1/platform/ai-keys/openai", json={"api_key": "sk-platform-0000"}
    )
    assert platform_saved.status_code == 200, platform_saved.text

    view = (await olive.get("/v1/ai-keys")).json()
    openai = next(p for p in view["providers"] if p["name"] == "openai")
    assert (openai["set"], openai["included"]) == (False, True)

    broker = CredentialBroker(hosted.uow, load_cipher(hosted.settings))
    gateway = ModelGateway(hosted.uow, settings=hosted.settings, credentials=broker)
    vendor = Vendor()
    shared = _chat(vendor, key=None)
    # The platform prices the model it offers on its key (its own catalog).
    async with hosted.uow.transaction() as uow:
        await uow.models.create(
            uuid.uuid4(),
            OrganizationId(uuid.UUID(PLATFORM_ORGANIZATION)),
            {
                "name": "GPT test",
                "provider": "openai",
                "model": "gpt-test",
                "efforts": ["high"],
                "default_effort": "high",
                "input_cents_per_mtok": 300,
                "output_cents_per_mtok": 900,
            },
        )
    on_platform, priced = await gateway._bind_credential(OrganizationId(org), PROFILE, shared)
    assert on_platform.api_key == "sk-platform-0000"  # type: ignore[attr-defined]
    assert priced == PROFILE  # priced above the platform's already

    # A customer's catalog priced at nothing is still billed at the platform's price on
    # the platform's key: their allowance is not theirs to make free.
    free = PROFILE.model_copy(update={"input_cents_per_mtok": 0, "output_cents_per_mtok": 0})
    _, billed = await gateway._bind_credential(OrganizationId(org), free, shared)
    assert (billed.input_cents_per_mtok, billed.output_cents_per_mtok) == (300, 900)
    # The models the runtime calls itself are priced already — vision among them.
    from runtime.org.bots import _LOOK_PROFILE, BOT_TIERS

    for own_tier in (_LOOK_PROFILE, *BOT_TIERS.values()):
        await gateway._platform_priced(own_tier)
        # And a model the platform prices nowhere does not run on its key.
    unpriced = PROFILE.model_copy(update={"model": "gpt-unlisted"})
    with pytest.raises(ModelCallNotAllowed, match="isn't offered on the platform's AI key"):
        await gateway._bind_credential(OrganizationId(org), unpriced, shared)

    saved = await olive.put("/v1/ai-keys/openai", json={"api_key": "sk-olive-9999"})
    assert saved.status_code == 200, saved.text
    assert "sk-olive" not in saved.text
    openai = next(p for p in saved.json()["providers"] if p["name"] == "openai")
    assert (openai["set"], openai["hint"]) == (True, "…9999")
    own, _ = await gateway._bind_credential(OrganizationId(org), PROFILE, shared)
    assert own.api_key == "sk-olive-9999"  # type: ignore[attr-defined]
    assert shared.api_key is None

    assert (await olive.delete("/v1/ai-keys/openai")).status_code == 200
    back, _ = await gateway._bind_credential(OrganizationId(org), PROFILE, shared)
    assert back.api_key == "sk-platform-0000"  # type: ignore[attr-defined]


@pytest.mark.integration
async def test_the_free_plan_holds_the_number_of_agents(hosted: Hosted) -> None:
    org = await hosted.org("acme")
    boss = hosted.as_(org, "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    billing = (await olive.get("/v1/billing")).json()
    assert billing["plan"]["code"] == "free"
    assert [p["code"] for p in billing["plans"]] == ["free", "pro", "team"]
    free = billing["plan"]["id"]
    changed = await boss.patch(
        f"/v1/platform/plans/{free}", json={"limits": {"max_agents": 0, "max_members": 0}}
    )
    assert changed.status_code == 200, changed.text
    refused = await olive.post("/v1/bots", json={"name": "Scout"})
    assert refused.status_code == 402
    assert "room for 0 agents" in refused.json()["detail"]
    invite = await olive.post(
        "/v1/members/invites", json={"email": "x@acme.test", "role": "member"}
    )
    assert invite.status_code == 402


@pytest.mark.integration
async def test_a_paid_plan_goes_live_when_stripe_says_it_was_paid(hosted: Hosted) -> None:
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    reseller = (
        await boss.post(
            "/v1/platform/resellers",
            json={"name": "Northwind", "code": "northwind", "commission_pct": 25},
        )
    ).json()
    org = await hosted.org("acme", reseller=uuid.UUID(reseller["id"]))
    olive = hosted.as_(org, "olive@acme.test")
    await boss.put(
        "/v1/platform/integrations",
        json={"values": {"stripe_secret_key": "sk_test_x", "stripe_webhook_secret": "whsec_x"}},
    )
    billing = (await olive.get("/v1/billing")).json()
    assert billing["providers"] == ["stripe"]
    pro = next(p for p in billing["plans"] if p["code"] == "pro")

    started = await olive.post("/v1/billing/checkout", json={"plan_id": pro["id"]})
    assert started.status_code == 200, started.text
    assert started.json()["url"] == "https://checkout.stripe.test/cs_test_1"
    _, _, form = hosted.stripe.calls[-1]
    assert "unit_amount%5D=2000" in form and f"organization_id%5D={org}" in form
    assert (await olive.get("/v1/billing")).json()["plan"]["code"] == "free"

    async def send(event: dict[str, Any]) -> httpx.Response:
        payload = json.dumps(event).encode()
        return await olive.post(
            "/v1/billing/webhooks/stripe",
            content=payload,
            headers={"stripe-signature": _stripe_header(payload, "whsec_x")},
        )

    forged = await olive.post(
        "/v1/billing/webhooks/stripe", content=b"{}", headers={"stripe-signature": "t=1,v1=00"}
    )
    assert forged.status_code == 401
    completed = {
        "id": "evt_1",
        "type": "checkout.session.completed",
        "data": {
            "object": {
                "id": "cs_test_1",
                "customer": "cus_1",
                "subscription": "sub_1",
                "payment_status": "paid",
                "metadata": {"organization_id": str(org), "plan": "pro"},
            }
        },
    }
    assert (await send(completed)).json()["outcome"] == "ok"
    assert (await send(completed)).json()["outcome"] == "duplicate"
    paid = {
        "id": "evt_2",
        "type": "invoice.paid",
        "data": {
            "object": {
                "id": "in_1",
                "customer": "cus_1",
                "subscription": "sub_1",
                "amount_paid": 2000,
                "currency": "usd",
            }
        },
    }
    assert (await send(paid)).json()["outcome"] == "ok"

    now = (await olive.get("/v1/billing")).json()
    assert now["plan"]["code"] == "pro"
    assert now["subscription"]["status"] == "active"
    assert now["can_manage"] is True
    assert [p["amount_cents"] for p in now["payments"]] == [2000]
    northwind = (await boss.get("/v1/platform/payments")).json()["payments"][0]
    assert (northwind["reseller_id"], northwind["commission_cents"]) == (reseller["id"], 500)


@pytest.mark.integration
async def test_a_store_plan_is_changed_in_the_store_and_a_late_event_ends_nothing(
    hosted: Hosted,
) -> None:
    org = await hosted.org("acme")
    boss = hosted.as_(org, "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    await boss.put(
        "/v1/platform/integrations",
        json={
            "values": {
                "stripe_secret_key": "sk_test_x",
                "stripe_webhook_secret": "whsec_x",
                "revenuecat_webhook_secret": "rc_x",
            }
        },
    )
    pro = next(p for p in (await olive.get("/v1/billing")).json()["plans"] if p["code"] == "pro")
    store, card = uuid.uuid4(), uuid.uuid4()
    async with hosted.uow.transaction() as uow:
        await uow.platform.update_plan(uuid.UUID(pro["id"]), {"provider_ids": {"apple": "pro_ios"}})
        await uow.platform.add_subscription(
            store,
            org,
            uuid.UUID(pro["id"]),
            status="active",
            provider="revenuecat",
            provider_ref="1000",
            current_period_end=dt.datetime.now(dt.UTC) + dt.timedelta(days=20),
        )

    # Bought in the App Store: only the store can stop it, so the web doesn't pretend to.
    for refused in (
        await olive.post("/v1/billing/cancel"),
        await olive.post("/v1/billing/checkout", json={"plan_id": pro["id"]}),
    ):
        assert refused.status_code == 422 and "App Store" in refused.text, refused.text

    # The organization moves to a card plan; the store plan was replaced.
    async with hosted.uow.transaction() as uow:
        await uow.platform.add_subscription(
            card,
            org,
            uuid.UUID(pro["id"]),
            status="active",
            provider="stripe",
            provider_ref="sub_new",
        )
        await uow.platform.end_other_subscriptions(org, card)
    before = len(hosted.stripe.calls)
    late = {
        "event": {
            "id": "rc_evt_1",
            "type": "CANCELLATION",
            "environment": "PRODUCTION",
            "app_user_id": str(org),
            "product_id": "pro_ios",
            "original_transaction_id": "1000",
        }
    }
    sent = await olive.post(
        "/v1/billing/webhooks/revenuecat",
        content=json.dumps(late).encode(),
        headers={"authorization": "Bearer rc_x"},
    )
    assert sent.json()["outcome"] == "ok"
    assert hosted.stripe.calls[before:] == [], "the card plan isn't cancelled at Stripe"
    async with hosted.uow() as uow:
        live = await uow.platform.live_subscription(org)
    assert live is not None and live.id == card


@pytest.mark.integration
async def test_a_plan_changed_in_stripes_pages_replaces_a_newer_one(hosted: Hosted) -> None:
    org = await hosted.org("acme")
    boss = hosted.as_(org, "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    await boss.put(
        "/v1/platform/integrations",
        json={"values": {"stripe_secret_key": "sk_test_x", "stripe_webhook_secret": "whsec_x"}},
    )
    plans = {p["code"]: p["id"] for p in (await olive.get("/v1/billing")).json()["plans"]}
    card, manual = uuid.uuid4(), uuid.uuid4()
    async with hosted.uow.transaction() as uow:
        await uow.platform.add_subscription(
            card,
            org,
            uuid.UUID(plans["pro"]),
            status="active",
            provider="stripe",
            provider_ref="sub_1",
        )
    async with hosted.uow.transaction() as uow:
        await uow.platform.add_subscription(
            manual, org, uuid.UUID(plans["pro"]), status="active", provider="manual"
        )

    async def send(event_id: str, previous: dict[str, Any]) -> None:
        event = {
            "id": event_id,
            "type": "customer.subscription.updated",
            "data": {
                "object": {
                    "id": "sub_1",
                    "customer": "cus_1",
                    "status": "active",
                    "metadata": {"organization_id": str(org), "plan": "team"},
                },
                "previous_attributes": previous,
            },
        }
        payload = json.dumps(event).encode()
        sent = await olive.post(
            "/v1/billing/webhooks/stripe",
            content=payload,
            headers={"stripe-signature": _stripe_header(payload, "whsec_x")},
        )
        assert sent.json()["outcome"] == "ok", sent.text

    # A late event about the replaced card plan leaves the newer one alone...
    await send("evt_late", {"cancel_at_period_end": True})
    async with hosted.uow() as uow:
        live = await uow.platform.live_subscription(org)
    assert live is not None and live.id == manual
    # ...but a plan the customer changed in Stripe is their new choice.
    await send("evt_change", {"items": {"data": []}})
    async with hosted.uow() as uow:
        live = await uow.platform.live_subscription(org)
    assert live is not None and live.id == card and str(live.plan_id) == plans["team"]


@pytest.mark.integration
async def test_agents_cannot_hire_past_the_plans_agents(hosted: Hosted) -> None:
    from runtime.org.bots import BotService, HelperRefusedError, ProjectRefusedError

    org = await hosted.org("acme")
    boss = hosted.as_(org, "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    member = next(m for m in hosted.sessions.by_token.values() if m.email == "olive@acme.test")
    async with hosted.uow.transaction() as uow:
        await uow.members.add(member.id, org, email=member.email, name="Olive", role="owner")
    main_id = uuid.UUID((await olive.get("/v1/main")).json()["id"])
    async with hosted.uow() as uow:
        main = await uow.bots.get(main_id)
        _, agents = await uow.platform.counts(OrganizationId(org))
    assert main is not None
    free = (await olive.get("/v1/billing")).json()["plan"]["id"]
    changed = await boss.patch(
        f"/v1/platform/plans/{free}", json={"limits": {"max_agents": agents}}
    )
    assert changed.status_code == 200, changed.text

    service = BotService(hosted.uow, plan_limits=True)
    run = uuid.uuid4()
    with pytest.raises(HelperRefusedError, match=f"room for {agents} agents"):
        await service.create_helper(main, run_id=run, step=1, name="scout", label="", role="x")
    await service.create_project(main, run_id=run, step=2, name="Sales")
    with pytest.raises(ProjectRefusedError, match=f"room for {agents} agents"):
        await service.create_project_agent(
            main, run_id=run, step=3, project="Sales", name="Closer", label="", role="x"
        )


@pytest.mark.integration
async def test_a_reseller_sees_its_own_customers_and_nobody_elses(hosted: Hosted) -> None:
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    made = await boss.post(
        "/v1/platform/resellers",
        json={
            "name": "Northwind",
            "code": "northwind",
            "contact_email": "rita@northwind.test",
            "brand": {"app_name": "Northwind AI", "accent": "#336699"},
        },
    )
    assert made.status_code == 201, made.text
    rid = made.json()["id"]
    theirs = await hosted.org("acme", reseller=uuid.UUID(rid))
    direct = await hosted.org("globex")

    rita = hosted.as_(await hosted.org("northwind-staff"), "rita@northwind.test")
    access = (await rita.get("/v1/platform/access")).json()
    assert access["resellers"] == [
        {"id": rid, "name": "Northwind", "code": "northwind", "role": "owner"}
    ]
    home = (await rita.get(f"/v1/reseller/{rid}")).json()
    assert home["signup_url"] == "http://ui.test/signin?ref=northwind"
    customers = (await rita.get(f"/v1/reseller/{rid}/customers")).json()["customers"]
    assert [c["id"] for c in customers] == [str(theirs)]
    assert (await rita.get(f"/v1/reseller/{rid}/customers/{direct}")).status_code == 404

    outsider = hosted.as_(direct, "gus@globex.test")
    assert (await outsider.get(f"/v1/reseller/{rid}")).status_code == 403

    base = (await rita.get(f"/v1/reseller/{rid}/plans")).json()["base_plans"]
    pro = next(p for p in base if p["code"] == "pro")
    resold = await rita.post(
        f"/v1/reseller/{rid}/plans",
        json={
            "code": "nw-pro",
            "name": "Northwind Pro",
            "price_cents": 2500,
            "base_plan_id": pro["id"],
        },
    )
    assert resold.status_code == 201, resold.text
    offered = (await hosted.as_(theirs, "a@acme.test").get("/v1/billing")).json()
    assert [p["code"] for p in offered["plans"]] == ["nw-pro"]
    assert offered["sold_by"] == "Northwind AI"
    brand = (await outsider.get("/v1/brand?ref=northwind")).json()
    assert brand["brand"]["app_name"] == "Northwind AI" and brand["signup_open"] is True


@pytest.mark.integration
async def test_a_suspended_workspace_is_locked_but_can_still_pay(hosted: Hosted) -> None:
    org = await hosted.org("acme")
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    suspended = await boss.post(
        f"/v1/platform/organizations/{org}/suspend", json={"reason": "unpaid invoices"}
    )
    assert suspended.status_code == 200
    locked = await olive.get("/v1/bots")
    assert locked.status_code == 403 and "unpaid invoices" in locked.json()["detail"]
    assert (await olive.get("/v1/billing")).json()["status"] == "suspended"
    await boss.post(f"/v1/platform/organizations/{org}/restore")
    assert (await olive.get("/v1/bots")).status_code == 200


@pytest.mark.integration
async def test_signing_up_makes_an_organization_of_ones_own(hosted: Hosted) -> None:
    async with hosted.uow.transaction() as uow:
        rid = uuid.uuid4()
        await uow.platform.create_reseller(rid, {"name": "Northwind", "code": "northwind"})
    service = MemberService(hosted.uow, hosted.settings)
    async with hosted.uow.transaction() as uow:
        await uow.platform.create_organization(
            uuid.UUID(hosted.settings.bots_organization_id), "bots"
        )
        olive = await service._oauth_member(
            uow,
            uuid.UUID(hosted.settings.bots_organization_id),
            "olive@acme.test",
            "Olive Oyl",
            "google",
            referral="northwind",
        )
        gus = await service._oauth_member(
            uow, uuid.UUID(hosted.settings.bots_organization_id), "gus@globex.test", "", "github"
        )
    assert olive.role == "owner" and gus.role == "owner"
    assert olive.organization_id != gus.organization_id
    async with hosted.uow() as uow:
        assert await uow.members.organization_name(olive.organization_id) == "Olive's workspace"
        account = await uow.platform.account(olive.organization_id)
        assert account is not None and account.reseller_id == rid
        other = await uow.platform.account(gus.organization_id)
        assert other is not None and other.reseller_id is None


@pytest.mark.integration
async def test_the_monthly_ai_allowance_holds_only_the_platforms_keys(hosted: Hosted) -> None:
    org = await hosted.org("acme")
    platform = hosted.app.state.platform
    await platform.ensure_plans()
    async with hosted.uow.transaction() as uow:
        await uow.session.execute(
            text(
                "INSERT INTO usage_ledger (organization_id, run_id, root_run_id, kind, "
                "provider, model, cost_cents, created_at) VALUES (:o, :r, :r, 'model', "
                "'openai', 'gpt', 250, :at)"
            ),
            {"o": org, "r": uuid.uuid4(), "at": dt.datetime.now(dt.UTC)},
        )
    quota = PlanQuota(hosted.uow)
    with pytest.raises(ModelCallNotAllowed, match="allowance on the Free plan"):
        await quota.check(OrganizationId(org), "openai", own_key=False)
    await quota.check(OrganizationId(org), "openai", own_key=True)
    await quota.check(OrganizationId(PLATFORM), "openai", own_key=False)


# --- production hardening: who a customer is not ---------------------------------------------


@pytest.mark.integration
async def test_the_platform_panel_needs_a_proven_address_not_just_the_admins_email(
    hosted: Hosted,
) -> None:
    """Any organization's owner can make a member with any address (an invitation, SCIM,
    their own single sign-on). The admin's address is a door only where Google, GitHub
    or the operator vouched for it (migration 076)."""
    from sqlalchemy import text

    org = await hosted.org("acme")
    boss = hosted.as_(org, "boss@platform.test")
    assert (await boss.get("/v1/platform/overview")).status_code == 200
    async with hosted.uow.transaction() as uow:
        await uow.session.execute(
            text("UPDATE members SET email_verified_at = NULL WHERE organization_id = :o"),
            {"o": org},
        )
    assert (await boss.get("/v1/platform/overview")).status_code == 403
    access = (await boss.get("/v1/platform/access")).json()
    assert access["platform_admin"] is False


@pytest.mark.integration
async def test_a_customers_owner_has_their_own_desktop_and_no_other(
    hosted: Hosted, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Each person has a computer of their own (`runtime.gateway.computers`): a
    customer's owner opens their desktop and restarts it, and what is asked for is their
    own computer — never another's, whatever the request says."""
    from runtime.gateway import computers as computers_module
    from tests.conftest import FixedComputers

    made: list[FixedComputers] = []

    def each(settings: object) -> FixedComputers:
        made.append(FixedComputers(settings))  # type: ignore[arg-type]
        return made[-1]

    monkeypatch.setattr(computers_module, "override", each)
    acme = await hosted.org("acme")
    other = await hosted.org("globex")
    olive = hosted.as_(acme, "olive@acme.test")
    # Let through; nothing answers at the test computer's address, so 503.
    assert (await olive.get("/v1/desktop/vnc.html")).status_code == 503
    assert (await olive.post("/v1/computer/reset")).status_code == 503
    asked = {owner for m in made for owner in m.asked}
    # Olive's own computer — a member's — and nothing of globex's.
    assert len(asked) == 1 and next(iter(asked)).startswith("m-")
    assert str(other) not in asked and f"o-{other.hex}" not in asked


@pytest.mark.integration
async def test_a_customers_owner_does_not_reach_what_every_customer_shares(
    hosted: Hosted,
) -> None:
    """The spec files are the whole runtime's: hosted, a customer's owner is not their
    operator. (The computer is not: each organization has its own.)"""
    olive = hosted.as_(await hosted.org("acme"), "olive@acme.test")
    assert (await olive.get("/v1/control/specs")).status_code == 403
    assert (await olive.get("/v1/control/specs/file", params={"path": "x.yaml"})).status_code == 403
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    assert (await boss.get("/v1/control/specs")).status_code == 200


@pytest.mark.integration
async def test_a_hosted_single_sign_on_claims_only_its_own_companys_domain(
    hosted: Hosted,
) -> None:
    acme = await hosted.org("acme")
    rival = await hosted.org("rival")
    service = MemberService(hosted.uow, hosted.settings)
    # Olive proved olive@acme.test (her session is stored as a Google sign-in leaves it).
    olive_client = hosted.as_(acme, "olive@acme.test")
    assert (await olive_client.get("/v1/billing")).status_code == 200
    olive = next(iter(hosted.sessions.by_token.values()))

    async def save(owner: Member, *domains: str) -> None:
        await service.save_sso(
            owner,
            issuer="https://idp.example.test",
            client_id="c",
            client_secret="s",
            domains=list(domains),
            auto_join=True,
            enabled=True,
        )

    with pytest.raises(MemberError, match="public email service"):
        await save(olive, "gmail.com")
    with pytest.raises(MemberError, match="an owner of this organization must first sign in"):
        await save(olive, "victimcorp.test")
    # A proven mailbox is not a proven company: anyone can make a Google or GitHub
    # account for their work address. A Workspace account of the domain is (078).
    with pytest.raises(MemberError, match="Google Workspace account at that domain"):
        await save(olive, "acme.test")
    async with hosted.uow.transaction() as uow:
        await uow.members.mark_email_verified(olive.id, domain=True)
    await service._check_sso_domains(olive, ["acme.test"])  # no longer refused

    async with hosted.uow.transaction() as uow:
        await uow.members.save_sso(
            rival,
            issuer="https://idp.rival.test",
            client_id="r",
            secret=None,
            domains=["acme.test"],
            auto_join=True,
            enabled=True,
            saved_by=None,
        )
    with pytest.raises(MemberError, match="already signs in through another organization"):
        await save(olive, "acme.test")


@pytest.mark.integration
async def test_scim_holds_the_plans_seats(hosted: Hosted) -> None:
    org = await hosted.org("acme")
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    free = (await olive.get("/v1/billing")).json()["plan"]["id"]
    changed = await boss.patch(f"/v1/platform/plans/{free}", json={"limits": {"max_members": 1}})
    assert changed.status_code == 200, changed.text
    token = (await olive.post("/v1/admin/scim/token")).json()["token"]
    made = await olive.post(
        "/scim/v2/Users",
        headers={"authorization": f"Bearer {token}"},
        json={
            "schemas": ["urn:ietf:params:scim:schemas:core:2.0:User"],
            "userName": "extra@acme.test",
            "active": True,
        },
    )
    assert made.status_code == 403, made.text
    assert "room for 1 person" in made.text


@pytest.mark.integration
async def test_restoring_a_member_holds_the_plans_seats(hosted: Hosted) -> None:
    org = await hosted.org("acme")
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    olive_client = hosted.as_(org, "olive@acme.test")
    free = (await olive_client.get("/v1/billing")).json()["plan"]["id"]
    changed = await boss.patch(f"/v1/platform/plans/{free}", json={"limits": {"max_members": 1}})
    assert changed.status_code == 200, changed.text
    olive = next(m for m in hosted.sessions.by_token.values() if m.email == "olive@acme.test")
    away = uuid.uuid4()
    async with hosted.uow.transaction() as uow:
        await uow.members.add(away, org, email="away@acme.test", name="", role="member")
        await uow.members.update(away, {"status": "suspended"})
    with pytest.raises(MemberError, match="room for 1 person"):
        await MemberService(hosted.uow, hosted.settings).set_active(olive, away, True)


@pytest.mark.integration
async def test_nobody_in_an_organization_signs_in_as_the_platforms_admin(
    hosted: Hosted,
) -> None:
    """The admin is a member of a customer's organization too. Its owner may not make
    them a sign-in link, nor turn off their second step and then make one: either
    would open the platform panel as them."""
    from runtime.domain.members import NotAllowedError

    org = await hosted.org("acme")
    assert (await hosted.as_(org, "olive@acme.test").get("/v1/billing")).status_code == 200
    # Stored as a member of Acme, with their address proven.
    await hosted.as_(org, "boss@platform.test", role="member").get("/v1/billing")
    members = list(hosted.sessions.by_token.values())
    olive = next(m for m in members if m.email == "olive@acme.test")
    async with hosted.uow() as uow:
        boss_row = await uow.members.by_email(org, "boss@platform.test")
    assert boss_row is not None
    service = MemberService(hosted.uow, hosted.settings)
    with pytest.raises(NotAllowedError, match="runs part of the platform"):
        await service.sign_in_link(olive, boss_row.id)
    with pytest.raises(NotAllowedError, match="runs part of the platform"):
        await service.reset_two_step(olive, boss_row.id)


@pytest.mark.integration
async def test_payments_that_did_not_happen_buy_nothing(hosted: Hosted) -> None:
    org = await hosted.org("acme")
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    saved = await boss.put(
        "/v1/platform/integrations",
        json={
            "values": {
                "stripe_secret_key": "sk_test_x",
                "stripe_webhook_secret": "whsec_x",
                "razorpay_key_id": "rzp_x",
                "razorpay_key_secret": "rzs_x",
                "razorpay_webhook_secret": "rz_x",
                "revenuecat_webhook_secret": "rc_x",
            }
        },
    )
    assert saved.status_code == 200, saved.text

    # A bank debit that has not cleared.
    unpaid = json.dumps(
        {
            "id": "evt_unpaid",
            "type": "checkout.session.completed",
            "data": {
                "object": {
                    "id": "cs_u",
                    "subscription": "sub_u",
                    "payment_status": "unpaid",
                    "metadata": {"organization_id": str(org), "plan": "pro"},
                }
            },
        }
    ).encode()
    sent = await olive.post(
        "/v1/billing/webhooks/stripe",
        content=unpaid,
        headers={"stripe-signature": _stripe_header(unpaid, "whsec_x")},
    )
    assert sent.json()["outcome"] == "ignored"

    # A store's test purchase.
    sandbox = {
        "event": {
            "id": "rc_sandbox",
            "type": "INITIAL_PURCHASE",
            "environment": "SANDBOX",
            "app_user_id": str(org),
            "product_id": "pro_ios",
            "original_transaction_id": "1",
        }
    }
    sent = await olive.post(
        "/v1/billing/webhooks/revenuecat",
        content=json.dumps(sandbox).encode(),
        headers={"authorization": "Bearer rc_x"},
    )
    assert sent.json()["outcome"] == "ignored"
    assert (await olive.get("/v1/billing")).json()["plan"]["code"] == "free"

    # A signed Razorpay body sent again, without (or with another) event id, is the
    # same event.
    body = json.dumps(
        {
            "event": "subscription.halted",
            "payload": {
                "subscription": {
                    "entity": {
                        "id": "sub_rz",
                        "status": "halted",
                        "notes": {"organization_id": str(org), "plan": "pro"},
                    }
                }
            },
        }
    ).encode()
    signature = hmac.new(b"rz_x", body, hashlib.sha256).hexdigest()
    first = await olive.post(
        "/v1/billing/webhooks/razorpay",
        content=body,
        headers={"x-razorpay-signature": signature, "x-razorpay-event-id": "evt_a"},
    )
    assert first.json()["outcome"] == "ok", first.text
    replayed = await olive.post(
        "/v1/billing/webhooks/razorpay",
        content=body,
        headers={"x-razorpay-signature": signature},
    )
    assert replayed.json()["outcome"] == "duplicate"


@pytest.mark.integration
async def test_a_reseller_does_not_give_a_paid_plan_away(hosted: Hosted) -> None:
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    made = await boss.post(
        "/v1/platform/resellers",
        json={"name": "Northwind", "code": "northwind", "contact_email": "rita@northwind.test"},
    )
    rid = made.json()["id"]
    rita = hosted.as_(await hosted.org("northwind-staff"), "rita@northwind.test")
    base = (await rita.get(f"/v1/reseller/{rid}/plans")).json()["base_plans"]
    pro = next(p for p in base if p["code"] == "pro")
    free = await rita.post(
        f"/v1/reseller/{rid}/plans",
        json={
            "code": "nw-free-pro",
            "name": "Free Pro",
            "price_cents": 0,
            "base_plan_id": pro["id"],
        },
    )
    assert free.status_code in (400, 422), free.text
    assert "needs a price" in free.text


@pytest.mark.integration
async def test_a_broadcast_reaches_everyone_with_a_device_and_is_audited(hosted: Hosted) -> None:
    acme, globex = await hosted.org("acme"), await hosted.org("globex")
    await hosted.org("quiet")  # no devices: nothing is queued for it
    async with hosted.uow.transaction() as uow:
        for org, token in [(acme, "acme-one"), (acme, "acme-two"), (globex, "globex-one")]:
            await uow.push.subscribe(org, f"fcm:{token}-0123456789", "native", "ios", "iPhone")
    customer = hosted.as_(acme, "olive@acme.test")
    boss = hosted.as_(acme, "boss@platform.test")
    note = {"title": "Scheduled maintenance", "body": "Orgbots is down for 10 minutes at 2am UTC."}

    assert (await customer.post("/v1/platform/broadcast", json=note)).status_code == 403
    sent = await boss.post("/v1/platform/broadcast", json=note)
    assert sent.status_code == 200, sent.text
    assert sent.json() == {"organizations": 2, "devices": 3}
    async with hosted.uow() as uow:
        queued = [n for n in await uow.push.unsent() if n.kind == "announcement"]
    assert sorted(str(n.organization_id) for n in queued) == sorted([str(acme), str(globex)])
    assert all(n.member_id is None and n.bot_id is None for n in queued), "everyone in each"
    assert queued[0].title == "Scheduled maintenance"

    one = await boss.post("/v1/platform/broadcast", json={**note, "organization_id": str(globex)})
    assert one.json() == {"organizations": 1, "devices": 1}
    blank = await boss.post("/v1/platform/broadcast", json={"title": " ", "body": "  "})
    assert blank.status_code in (400, 422)

    # A promotion goes only to the devices that opted in to it in the app (App Review 4.5.4).
    nobody = await boss.post("/v1/platform/broadcast", json={**note, "promotional": True})
    assert nobody.json() == {"organizations": 0, "devices": 0}, "nobody has opted in yet"
    async with hosted.uow.transaction() as uow:
        opted = await uow.push.by_endpoint(acme, "fcm:acme-one-0123456789")
        assert opted is not None
        await uow.push.set_promotions(opted.id, True)
    promo = await boss.post("/v1/platform/broadcast", json={**note, "promotional": True})
    assert promo.json() == {"organizations": 1, "devices": 1}

    audit = (await boss.get("/v1/platform/audit")).json()
    sends = [e for e in audit["events"] if e["action"] == "platform.broadcast"]
    assert len(sends) == 4 and sends[0]["detail"]["promotional"] is True
