"""Review fixes on the hardening branch: uploads, connector PDFs, and billing.

- A raw upload holds a slot of the process's and one of its organization's, and gives
  both back when its body stalls; a body declared too large never waits for one.
- A connector's PDF is read on threads of its own (not the pool that looks up host
  names) and given up after a while.
- A Razorpay mandate authorized is not a plan paid for; a subscription behind on a
  payment it never made gives nothing.
- A checkout abandoned is not a trial used.
- A reseller's copy of a paid plan costs at least the platform's own, in its currency.

The first half needs no database; the second runs the hosted runtime of `test_platform`
and the API of `test_bot_attachments`.
"""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import threading
import time
import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest
from fastapi import HTTPException

from runtime.api import attachments
from runtime.gateway.native import NativeError, google, microsoft
from runtime.org import extract
from tests.test_bot_attachments import api  # noqa: F401  (a fixture)
from tests.test_platform import Hosted, hosted, keys  # noqa: F401  (fixtures)

# --- without a database ----------------------------------------------------------------------


async def test_one_organization_waits_for_its_own_uploads_not_everyones() -> None:
    slots = attachments._OrgSlots(2)
    a, b = uuid.uuid4(), uuid.uuid4()
    release = asyncio.Event()
    entered: list[str] = []

    async def upload(org: uuid.UUID, label: str) -> None:
        async with slots.hold(org):
            entered.append(label)
            await release.wait()

    held = [asyncio.create_task(upload(a, f"a{i}")) for i in range(3)]
    other = asyncio.create_task(upload(b, "b0"))
    await asyncio.sleep(0.05)
    assert sorted(entered) == ["a0", "a1", "b0"], "a's third waits; b goes in at once"
    release.set()
    await asyncio.gather(*held, other)
    assert "a2" in entered
    assert slots._slots == {} and slots._users == {}, "nothing is kept once idle"


class _Stalled:
    """A request whose body sends one chunk and then nothing."""

    async def stream(self) -> AsyncIterator[bytes]:
        yield b"first"
        await asyncio.sleep(10)
        yield b"never"


async def test_a_stalled_upload_is_given_up(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(attachments, "UPLOAD_IDLE_SECONDS", 0.05)
    got: list[bytes] = []
    with pytest.raises(HTTPException) as caught:
        async for chunk in attachments._body(_Stalled()):  # type: ignore[arg-type]
            got.append(chunk)
    assert got == [b"first"]
    assert caught.value.status_code == 408


async def test_a_slow_pdf_is_read_on_its_own_threads_and_given_up(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    where: list[str] = []

    def slow(_: Any) -> str:
        where.append(threading.current_thread().name)
        time.sleep(0.5)
        return "late"

    with pytest.raises(TimeoutError):
        await extract.read_bounded(slow, b"", seconds=0.05)
    assert where and where[0].startswith("file-text")

    # Both readers busy: the loop's own pool, which resolves host names, is not.
    busy = [asyncio.ensure_future(extract.read_bounded(slow, b"", seconds=2)) for _ in range(2)]
    await asyncio.sleep(0.05)
    started = time.monotonic()
    await asyncio.get_running_loop().run_in_executor(None, lambda: None)
    assert time.monotonic() - started < 0.2
    await asyncio.gather(*busy)


class _Call:
    """A connector call that answers with what it is given, in order."""

    def __init__(self, *answers: Any) -> None:
        self.args = {"file_id": "f1"}
        self._answers = list(answers)

    def need(self, key: str) -> Any:
        return self.args[key]

    def arg(self, key: str, default: Any = None) -> Any:
        return self.args.get(key, default)

    async def api(self, *_: Any, **__: Any) -> Any:
        return self._answers.pop(0)


async def test_a_connector_pdf_that_takes_too_long_is_a_clear_error(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    def slow(_: bytes) -> str:
        time.sleep(0.5)
        return "late"

    monkeypatch.setattr(extract, "READ_SECONDS", 0.05)
    monkeypatch.setattr(google, "pdf_text", slow)
    monkeypatch.setattr(microsoft, "pdf_text", slow)
    drive = _Call({"name": "big.pdf", "mimeType": "application/pdf", "size": "9"}, b"%PDF-1.7")
    with pytest.raises(NativeError, match="took over"):
        await google._drive_read(drive)  # type: ignore[arg-type]
    onedrive = _Call(
        {"name": "big.pdf", "size": 9, "file": {"mimeType": "application/pdf"}}, b"%PDF-1.7"
    )
    with pytest.raises(NativeError, match="took over"):
        await microsoft._drive_read(onedrive)  # type: ignore[arg-type]


# --- uploads through the API ------------------------------------------------------------------


@pytest.mark.integration
async def test_uploads_are_refused_by_size_before_a_slot_and_stalls_release_theirs(
    api: httpx.AsyncClient,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    bot = (await api.post("/v1/bots", json={"name": "Clerk"})).json()
    url = f"/v1/bots/{bot['id']}/files/upload-raw"
    raw_up = {"content-type": "application/octet-stream"}
    assert (await api.put("/v1/admin/policy", json={"max_file_mb": 1})).status_code == 200

    # Every slot of the process taken: a body declared too large is still answered.
    full = asyncio.Semaphore(1)
    await full.acquire()
    monkeypatch.setattr(attachments, "_UPLOADS", full)
    refused = await asyncio.wait_for(
        api.post(
            url, params={"name": "big.bin"}, content=b"\x00" * (2 * 1024 * 1024), headers=raw_up
        ),
        5,
    )
    assert refused.status_code == 422 and "at most 1 MB" in refused.text

    # A body that stops sending is given up, and its slots are free again.
    monkeypatch.setattr(attachments, "_UPLOADS", asyncio.Semaphore(1))
    monkeypatch.setattr(attachments, "_ORG_UPLOADS", attachments._OrgSlots(1))
    monkeypatch.setattr(attachments, "UPLOAD_IDLE_SECONDS", 0.1)

    async def trickle() -> AsyncIterator[bytes]:
        yield b"hello"
        await asyncio.sleep(5)
        yield b"world"

    stalled = await asyncio.wait_for(
        api.post(url, params={"name": "slow.txt"}, content=trickle(), headers=raw_up), 5
    )
    assert stalled.status_code == 408, stalled.text
    fine = await asyncio.wait_for(
        api.post(url, params={"name": "ok.txt"}, content=b"fine", headers=raw_up), 5
    )
    assert fine.status_code == 201, fine.text


# --- billing ----------------------------------------------------------------------------------


async def _razorpay(client: httpx.AsyncClient, event: str, entity: dict[str, Any]) -> str:
    body = json.dumps({"event": event, "payload": {"subscription": {"entity": entity}}}).encode()
    signature = hmac.new(b"rz_x", body, hashlib.sha256).hexdigest()
    sent = await client.post(
        "/v1/billing/webhooks/razorpay",
        content=body,
        headers={"x-razorpay-signature": signature},
    )
    assert sent.status_code == 200, sent.text
    return str(sent.json()["outcome"])


@pytest.mark.integration
async def test_a_razorpay_plan_goes_live_when_charged_not_when_authorized(
    hosted: Hosted,  # noqa: F811
) -> None:
    org = await hosted.org("acme")
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    await boss.put(
        "/v1/platform/integrations",
        json={
            "values": {
                "razorpay_key_id": "rzp_x",
                "razorpay_key_secret": "rzs_x",
                "razorpay_webhook_secret": "rz_x",
            }
        },
    )
    notes = {"organization_id": str(org), "plan": "pro"}

    async def plan() -> str:
        return str((await olive.get("/v1/billing")).json()["plan"]["code"])

    sub = {"id": "sub_rz1", "notes": notes, "paid_count": 0}
    assert await _razorpay(olive, "subscription.authenticated", {**sub, "status": "authenticated"})
    assert await plan() == "free", "a mandate authorized has paid for nothing"
    # A first charge that fails leaves it unpaid — not behind on a plan it never had.
    assert await _razorpay(olive, "subscription.pending", {**sub, "status": "pending"})
    assert await plan() == "free"
    assert await _razorpay(olive, "subscription.halted", {**sub, "status": "halted"})
    assert await plan() == "free"

    end = int(time.time()) + 30 * 86400
    paid = {**sub, "status": "active", "paid_count": 1, "current_end": end}
    assert await _razorpay(olive, "subscription.activated", paid) == "ok"
    assert await plan() == "pro"
    # A late `authenticated` does not undo the charge.
    late = {**sub, "status": "authenticated", "paid_count": 0, "x": 1}
    assert await _razorpay(olive, "subscription.authenticated", late) == "ok"
    assert await plan() == "pro"
    # A renewal that fails after a charge is behind on a plan it had: still live.
    behind = {**paid, "status": "pending", "x": 2}
    assert await _razorpay(olive, "subscription.pending", behind) == "ok"
    assert (await olive.get("/v1/billing")).json()["subscription"]["status"] == "past_due"


@pytest.mark.integration
async def test_behind_on_a_payment_never_made_gives_nothing(hosted: Hosted) -> None:  # noqa: F811
    org = await hosted.org("acme")
    await hosted.app.state.platform.ensure_plans()
    async with hosted.uow.transaction() as uow:
        pro = await uow.platform.plan_by_code("pro")
        assert pro is not None
        await uow.platform.add_subscription(
            uuid.uuid4(), org, pro.id, status="past_due", provider="razorpay", provider_ref="x"
        )
    async with hosted.uow() as uow:
        assert await uow.platform.live_subscription(org) is None


@pytest.mark.integration
async def test_an_abandoned_checkout_does_not_use_up_the_trial(hosted: Hosted) -> None:  # noqa: F811
    org = await hosted.org("acme")
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    olive = hosted.as_(org, "olive@acme.test")
    await boss.put(
        "/v1/platform/integrations",
        json={"values": {"stripe_secret_key": "sk_test_x", "stripe_webhook_secret": "whsec_x"}},
    )
    plans = {p["code"]: p for p in (await olive.get("/v1/billing")).json()["plans"]}
    changed = await boss.patch(f"/v1/platform/plans/{plans['pro']['id']}", json={"trial_days": 14})
    assert changed.status_code == 200, changed.text

    sessions = iter(range(1, 100))

    def each_its_own(request: httpx.Request) -> httpx.Response:
        answer = hosted.stripe.handler(request)
        if request.url.path == "/v1/checkout/sessions":
            n = next(sessions)
            return httpx.Response(200, json={"id": f"cs_{n}", "url": f"https://s.test/{n}"})
        return answer

    hosted.app.state.billing._transport = httpx.MockTransport(each_its_own)

    def offered_trial() -> bool:
        _, path, form = hosted.stripe.calls[-1]
        assert path == "/v1/checkout/sessions"
        return "trial_period_days" in form

    assert (
        await olive.post("/v1/billing/checkout", json={"plan_id": plans["pro"]["id"]})
    ).is_success
    assert offered_trial()
    # Back to free before paying: the checkout is swept up as canceled.
    back = await olive.post("/v1/billing/checkout", json={"plan_id": plans["free"]["id"]})
    assert back.json()["done"] is True
    async with hosted.uow() as uow:
        assert [s.status for s in await uow.platform.subscriptions(org)].count("canceled") == 1
    assert (
        await olive.post("/v1/billing/checkout", json={"plan_id": plans["pro"]["id"]})
    ).is_success
    assert offered_trial(), "the trial was never used"

    # One that did start — a Stripe subscription, since ended — was the trial.
    async with hosted.uow.transaction() as uow:
        await uow.platform.add_subscription(
            uuid.uuid4(),
            org,
            uuid.UUID(plans["pro"]["id"]),
            status="canceled",
            provider="stripe",
            provider_ref="sub_old",
        )
    assert (
        await olive.post("/v1/billing/checkout", json={"plan_id": plans["pro"]["id"]})
    ).is_success
    assert not offered_trial()


@pytest.mark.integration
async def test_a_reseller_sells_a_paid_plan_for_at_least_its_price(hosted: Hosted) -> None:  # noqa: F811
    boss = hosted.as_(await hosted.org("platform-team"), "boss@platform.test")
    made = await boss.post(
        "/v1/platform/resellers",
        json={"name": "Northwind", "code": "northwind", "contact_email": "rita@northwind.test"},
    )
    rid = made.json()["id"]
    rita = hosted.as_(await hosted.org("northwind-staff"), "rita@northwind.test")
    base = (await rita.get(f"/v1/reseller/{rid}/plans")).json()["base_plans"]
    pro = next(p for p in base if p["code"] == "pro")  # 2000 a month, 20000 a year, USD

    async def resell(code: str, **fields: Any) -> httpx.Response:
        return await rita.post(
            f"/v1/reseller/{rid}/plans",
            json={"code": code, "name": code, "base_plan_id": pro["id"], **fields},
        )

    cent = await resell("nw-cent", price_cents=1)
    assert cent.status_code in (400, 422) and "at least" in cent.text
    rupees = await resell("nw-inr", price_cents=500000, currency="inr")
    assert rupees.status_code in (400, 422) and "USD" in rupees.text
    cheap_year = await resell("nw-year", price_cents=2000, yearly_price_cents=100)
    assert cheap_year.status_code in (400, 422) and "a year" in cheap_year.text

    fair = await resell("nw-pro", price_cents=2500, yearly_price_cents=25000)
    assert fair.status_code == 201, fair.text
    assert fair.json()["currency"] == "usd"
    lowered = await rita.patch(
        f"/v1/reseller/{rid}/plans/{fair.json()['id']}", json={"price_cents": 1500}
    )
    assert lowered.status_code in (400, 422)
