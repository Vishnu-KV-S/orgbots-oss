"""The iPhone's notifications (migration 080): agents a person muted stay quiet, the
badge counts the agents waiting on them, and a note that means an agent is waiting
starts — then updates, then ends — a Live Activity on a phone that can show one.

Firebase is a mock (`tests.test_bot_push.Firebase`); Postgres is the test database.
"""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest_asyncio

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from tests.test_bot_push import Firebase, _org, _service_account

PHONE = "phone-token-0123456789abcdef"
"""A phone's Firebase token (they are long; the API wants at least 20 characters)."""


@pytest_asyncio.fixture
async def api(
    settings: Any, uow_factory: Any, organization_id: Any
) -> AsyncIterator[httpx.AsyncClient]:
    from runtime.runtime.run_service import RunService

    app = create_app(settings)
    app.state.settings = settings
    app.state.uow = uow_factory
    app.state.service = RunService(uow_factory, settings=settings)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={ORG_HEADER: str(organization_id)},
    ) as http:
        yield http


def _notifier(uow_factory: Any, settings: Any) -> tuple[Any, Firebase]:
    from runtime.gateway.fcm import FcmSender
    from runtime.gateway.push import PushSender
    from runtime.runtime.notifier import Notifier

    account, public = _service_account()
    firebase = Firebase(public)
    sender = PushSender(uow_factory, settings)
    sender.fcm = FcmSender(account, transport=httpx.MockTransport(firebase))
    return Notifier(uow_factory, sender), firebase


async def _phone(uow_factory: Any, organization_id: Any, token: str = PHONE) -> None:
    async with uow_factory.transaction() as uow:
        await uow.push.subscribe(organization_id, f"fcm:{token}", "native", "ios", "iPhone")


async def _note(
    uow_factory: Any, organization_id: Any, bot_id: str, kind: str, url: str = ""
) -> None:
    async with uow_factory.transaction() as uow:
        await uow.push.notify(
            uuid.uuid4(),
            organization_id,
            bot_id=uuid.UUID(bot_id),
            kind=kind,
            title=f"Scout: {kind}",
            body="Place the order for $40?",
            url=url or f"/?bot={bot_id}",
        )


async def _waiting(uow_factory: Any, bot_id: str, waits: bool) -> None:
    async with uow_factory.transaction() as uow:
        await uow.bots.set_flags(uuid.UUID(bot_id), needs_attention=waits)


async def test_a_muted_agent_is_quiet_and_the_badge_counts_who_waits(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    await _org(uow_factory, organization_id)
    scout = (await api.post("/v1/bots", json={"name": "Scout"})).json()
    writer = (await api.post("/v1/bots", json={"name": "Writer"})).json()
    await _waiting(uow_factory, scout["id"], True)
    await _phone(uow_factory, organization_id)

    muted = await api.put(f"/v1/push/mutes/{writer['id']}", json={"muted": True})
    assert muted.status_code == 200
    assert (await api.get("/v1/push/mutes")).json() == {"muted": [writer["id"]]}

    await _note(uow_factory, organization_id, scout["id"], "reply")
    await _note(uow_factory, organization_id, writer["id"], "reply")
    notifier, firebase = _notifier(uow_factory, settings)
    tick = await notifier.tick()
    assert tick.sent == 2, "both are stamped"
    (message,) = firebase.sent
    assert message["data"]["bot_id"] == scout["id"], "the muted agent stays quiet"
    assert message["data"]["bot_name"] == "Scout", "the app puts the agent's name on it"
    assert message["apns"]["payload"]["aps"]["badge"] == 1, "one agent waits on the person"

    # Heard again once unmuted.
    await api.put(f"/v1/push/mutes/{writer['id']}", json={"muted": False})
    await _note(uow_factory, organization_id, writer["id"], "reply")
    await notifier.tick()
    assert firebase.sent[-1]["data"]["bot_id"] == writer["id"]
    assert (await api.get("/v1/push/mutes")).json() == {"muted": []}


async def test_an_urgent_note_starts_a_live_activity_then_updates_it_and_it_ends(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    await _org(uow_factory, organization_id)
    scout = (await api.post("/v1/bots", json={"name": "Scout"})).json()
    await _phone(uow_factory, organization_id)
    saved = await api.post("/v1/push/live", json={"token": PHONE, "start_token": "ab12"})
    assert saved.status_code == 200, saved.text
    notifier, firebase = _notifier(uow_factory, settings)

    # An approval: the phone shows it as a Live Activity, not a second notification.
    pid = uuid.uuid4()
    await _waiting(uow_factory, scout["id"], True)
    await _note(
        uow_factory, organization_id, scout["id"], "approval", f"/?bot={scout['id']}&pending={pid}"
    )
    await notifier.tick()
    (start,) = firebase.sent
    assert start["apns"]["live_activity_token"] == "ab12"
    aps = start["apns"]["payload"]["aps"]
    assert aps["event"] == "start" and aps["attributes-type"] == "NeedsYouAttributes"
    assert aps["attributes"] == {"botId": scout["id"], "botName": "Scout", "purpose": "needs_you"}
    assert aps["content-state"]["kind"] == "approval"
    assert aps["content-state"]["pendingId"] == str(pid), "Approve and Deny work in place"
    assert aps["alert"]["title"] == "Scout: approval", "one buzz, in the activity"
    assert "notification" not in start

    # The phone reports the activity it made; the next urgent note updates it.
    await api.post(
        "/v1/push/live",
        json={"token": PHONE, "bot_id": scout["id"], "activity_token": "cd34"},
    )
    await _note(uow_factory, organization_id, scout["id"], "question")
    await notifier.tick()
    update = firebase.sent[-1]
    assert update["apns"]["live_activity_token"] == "cd34"
    assert update["apns"]["payload"]["aps"]["event"] == "update"
    assert update["apns"]["payload"]["aps"]["content-state"]["kind"] == "question"

    # A reply isn't urgent: a plain notification, the activity untouched.
    await _note(uow_factory, organization_id, scout["id"], "reply")
    await notifier.tick()
    assert "notification" in firebase.sent[-1]

    # The person answered: nothing waits, so the activity ends, once.
    await _waiting(uow_factory, scout["id"], False)
    sent = len(firebase.sent)
    await notifier.tick()
    end = firebase.sent[-1]
    assert len(firebase.sent) == sent + 1
    assert end["apns"]["live_activity_token"] == "cd34"
    assert end["apns"]["payload"]["aps"]["event"] == "end"
    await notifier.tick()
    assert len(firebase.sent) == sent + 1, "its token is forgotten"


async def test_a_second_need_before_the_phone_reports_its_card_starts_no_second_card(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    """Three approvals in a row once left three cards on the Lock Screen: the phone had
    not yet sent the first card's token, so each need started another, and the server —
    which keeps one card's token — could never end the older ones."""
    await _org(uow_factory, organization_id)
    scout = (await api.post("/v1/bots", json={"name": "Scout"})).json()
    await _phone(uow_factory, organization_id)
    await api.post("/v1/push/live", json={"token": PHONE, "start_token": "ab12"})
    notifier, firebase = _notifier(uow_factory, settings)
    await _waiting(uow_factory, scout["id"], True)

    await _note(uow_factory, organization_id, scout["id"], "approval")
    await notifier.tick()
    await _note(uow_factory, organization_id, scout["id"], "question")
    await notifier.tick()
    events = [m["apns"]["payload"]["aps"].get("event") for m in firebase.sent]
    assert events == ["start", None], "the second goes as a plain notification"
    assert "notification" in firebase.sent[-1]

    # Once the phone has said which card it made, the next need updates that card.
    await api.post(
        "/v1/push/live",
        json={"token": PHONE, "bot_id": scout["id"], "activity_token": "cd34"},
    )
    await _note(uow_factory, organization_id, scout["id"], "approval")
    await notifier.tick()
    assert firebase.sent[-1]["apns"]["live_activity_token"] == "cd34"
    assert firebase.sent[-1]["apns"]["payload"]["aps"]["event"] == "update"


async def test_live_tokens_are_only_for_a_registered_phone(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any
) -> None:
    await _org(uow_factory, organization_id)
    scout = (await api.post("/v1/bots", json={"name": "Scout"})).json()
    unknown = await api.post(
        "/v1/push/live", json={"token": "not-a-registered-phone", "start_token": "ab12"}
    )
    assert unknown.status_code == 404
    await _phone(uow_factory, organization_id)
    nameless = await api.post("/v1/push/live", json={"token": PHONE, "activity_token": "cd34"})
    assert nameless.status_code == 422, "an activity names its agent"
    stranger = await api.post(
        "/v1/push/live",
        json={"token": PHONE, "bot_id": str(uuid.uuid4()), "activity_token": "cd34"},
    )
    assert stranger.status_code == 404, "only an agent the caller can see"
    ok = await api.post(
        "/v1/push/live",
        json={"token": PHONE, "bot_id": scout["id"], "activity_token": "cd34"},
    )
    assert ok.status_code == 200


async def test_a_push_that_does_not_go_never_doubles_or_strands_an_activity(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    await _org(uow_factory, organization_id)
    scout = (await api.post("/v1/bots", json={"name": "Scout"})).json()
    await _phone(uow_factory, organization_id)
    await api.post("/v1/push/live", json={"token": PHONE, "start_token": "ab12"})
    await api.post(
        "/v1/push/live", json={"token": PHONE, "bot_id": scout["id"], "activity_token": "cd34"}
    )
    await _waiting(uow_factory, scout["id"], True)
    notifier, firebase = _notifier(uow_factory, settings)

    # The update doesn't go (Firebase is down for a moment): a plain note, not a second
    # activity started beside the one already on the Lock Screen.
    firebase.send_status = 500
    await _note(uow_factory, organization_id, scout["id"], "question")
    await notifier.tick()
    events = [m["apns"]["payload"]["aps"].get("event") for m in firebase.sent]
    assert "start" not in events
    assert events == ["update", None], "the update, then the plain notification"

    # The end doesn't go either: it is tried again next round, not forgotten.
    await _waiting(uow_factory, scout["id"], False)
    await notifier.tick()
    firebase.send_status = 200
    await notifier.tick()
    ends = [m for m in firebase.sent if m["apns"]["payload"]["aps"].get("event") == "end"]
    assert len(ends) == 2, "tried, failed, tried again"
    await notifier.tick()
    assert len([m for m in firebase.sent if m["apns"]["payload"]["aps"].get("event") == "end"]) == 2


async def test_a_reply_in_a_group_opens_the_group_rather_than_replying(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    await _org(uow_factory, organization_id)
    scout = (await api.post("/v1/bots", json={"name": "Scout"})).json()
    await _phone(uow_factory, organization_id)
    notifier, firebase = _notifier(uow_factory, settings)
    await _note(uow_factory, organization_id, scout["id"], "reply", f"/?group={uuid.uuid4()}")
    await _note(uow_factory, organization_id, scout["id"], "reply")
    await notifier.tick()
    categories = sorted(m["apns"]["payload"]["aps"]["category"] for m in firebase.sent)
    assert categories == ["ORGBOTS_OPEN", "ORGBOTS_REPLY"]


async def test_a_promotion_reaches_only_the_phones_that_opted_in(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    await _org(uow_factory, organization_id)
    await _phone(uow_factory, organization_id)
    other = "other-phone-token-0123456789"
    await _phone(uow_factory, organization_id, other)
    opted = await api.put("/v1/push/promotions", json={"token": other, "on": True})
    assert opted.json() == {"promotions": True}
    stranger = await api.put(
        "/v1/push/promotions", json={"token": "not-a-registered-phone-0000", "on": True}
    )
    assert stranger.status_code == 404
    async with uow_factory.transaction() as uow:
        for promotional in (True, False):
            await uow.push.notify(
                uuid.uuid4(),
                organization_id,
                bot_id=None,
                kind="announcement",
                title="Pro is 20% off" if promotional else "Maintenance at 2am",
                body="…",
                url="/",
                promotional=promotional,
            )
    notifier, firebase = _notifier(uow_factory, settings)
    await notifier.tick()
    got = sorted((m["token"], m["notification"]["title"]) for m in firebase.sent)
    assert got == [
        (other, "Maintenance at 2am"),
        (other, "Pro is 20% off"),
        (PHONE, "Maintenance at 2am"),
    ], "the offer only to the phone that opted in; service notes to everyone"


async def test_the_worker_sends_with_the_firebase_key_saved_on_the_api_keys_page(
    settings: Any, uow_factory: Any, monkeypatch: Any
) -> None:
    """The notifier runs in the worker. A Firebase key saved only on the platform's API
    keys page (not in the environment) must reach it, or every push fails in silence."""
    import base64
    import os

    from runtime.gateway.fcm import FcmSender
    from runtime.runtime.platform import PlatformService
    from runtime.worker.main import with_saved_keys

    # Saved keys are kept encrypted.
    monkeypatch.setenv("RUNTIME_CREDENTIAL_KEYS", "k1:" + base64.b64encode(os.urandom(32)).decode())
    account, _ = _service_account()
    bare = settings.model_copy(update={"fcm_credentials": ""})
    assert FcmSender(bare.fcm_credentials)._account is None
    await PlatformService(uow_factory, bare).save_integrations(None, {"fcm_credentials": account})

    worker = await with_saved_keys(uow_factory, bare)
    assert FcmSender(worker.fcm_credentials)._account is not None


async def test_a_firebase_rejection_is_logged_with_its_reason_and_not_the_token() -> None:
    """When Firebase refuses a push (here: the Apple key missing from the Firebase
    project), the log says why, so a phone that never gets anything can be explained."""
    from structlog.testing import capture_logs

    from runtime.gateway.fcm import FcmSender

    account, _ = _service_account()
    answer = {
        "error": {
            "status": "UNAUTHENTICATED",
            "message": "Auth error from APNS or Web Push Service",
            "details": [{"errorCode": "THIRD_PARTY_AUTH_ERROR"}],
        }
    }

    def reply(request: httpx.Request) -> httpx.Response:
        if "oauth2" in str(request.url):
            return httpx.Response(200, json={"access_token": "t", "expires_in": 3600})
        return httpx.Response(401, json=answer)

    sender = FcmSender(account, transport=httpx.MockTransport(reply))
    with capture_logs() as logs:
        outcome = await sender.send("fcm:" + PHONE, {"title": "Hi", "body": "There"})
    assert outcome == "failed"
    [entry] = [e for e in logs if e["event"] == "fcm.rejected"]
    assert entry["code"] == "THIRD_PARTY_AUTH_ERROR" and entry["status"] == 401
    assert PHONE not in str(entry)


async def test_sending_without_a_firebase_key_is_logged() -> None:
    from structlog.testing import capture_logs

    from runtime.gateway.fcm import FcmSender

    with capture_logs() as logs:
        assert await FcmSender("").send("fcm:" + PHONE, {"title": "Hi"}) == "failed"
    assert any(e["event"] == "fcm.no_credentials" for e in logs)


async def test_a_phones_level_quiets_or_holds_back_news_but_never_a_need(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    """ "waiting": a reply rings only when the person messaged that agent lately, else it
    arrives silently; "needed": no replies at all, approvals still."""
    await _org(uow_factory, organization_id)
    scout = (await api.post("/v1/bots", json={"name": "Scout"})).json()
    await _phone(uow_factory, organization_id)
    notifier, firebase = _notifier(uow_factory, settings)

    assert (await api.put("/v1/push/level", json={"token": PHONE, "level": "waiting"})).json() == {
        "level": "waiting"
    }
    # Nobody messaged Scout: its reply comes, silently.
    await _note(uow_factory, organization_id, scout["id"], "reply")
    await notifier.tick()
    aps = firebase.sent[-1]["apns"]["payload"]["aps"]
    assert aps["interruption-level"] == "passive" and "sound" not in aps

    # The person just wrote to Scout: its answer rings.
    async with uow_factory.transaction() as uow:
        await uow.bots.add_message(uuid.uuid4(), uuid.UUID(scout["id"]), role="user", content="hi")
    await _note(uow_factory, organization_id, scout["id"], "reply")
    await notifier.tick()
    aps = firebase.sent[-1]["apns"]["payload"]["aps"]
    assert aps["interruption-level"] == "active" and aps["sound"] == "default"

    # "needed": replies don't come at all; an approval does, ringing through Focus.
    await api.put("/v1/push/level", json={"token": PHONE, "level": "needed"})
    sent = len(firebase.sent)
    await _note(uow_factory, organization_id, scout["id"], "reply")
    await notifier.tick()
    assert len(firebase.sent) == sent
    await _note(uow_factory, organization_id, scout["id"], "approval")
    await notifier.tick()
    assert firebase.sent[-1]["apns"]["payload"]["aps"]["interruption-level"] == "time-sensitive"

    # Only levels that exist, and only for the caller's own registered phone.
    assert (
        await api.put("/v1/push/level", json={"token": PHONE, "level": "loud"})
    ).status_code == 422
    other = "another-phone-token-0123456789"
    assert (
        await api.put("/v1/push/level", json={"token": other, "level": "all"})
    ).status_code == 404


async def test_one_needs_you_card_shows_each_waiting_agent_in_turn(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    """Several agents waiting make one card, not one each: the newest need with how many
    more wait; answering it moves the card to the next; the last answer ends it."""
    await _org(uow_factory, organization_id)
    scout = (await api.post("/v1/bots", json={"name": "Scout"})).json()
    writer = (await api.post("/v1/bots", json={"name": "Writer"})).json()
    await _phone(uow_factory, organization_id)
    await api.post("/v1/push/live", json={"token": PHONE, "start_token": "ab12"})
    notifier, firebase = _notifier(uow_factory, settings)

    await _waiting(uow_factory, scout["id"], True)
    await _note(
        uow_factory, organization_id, scout["id"], "approval", f"/?bot={scout['id']}&pending=p1"
    )
    await notifier.tick()
    assert firebase.sent[-1]["apns"]["payload"]["aps"]["event"] == "start"
    await api.post(
        "/v1/push/live", json={"token": PHONE, "bot_id": scout["id"], "activity_token": "cd34"}
    )

    # Writer needs the person too: the same card now shows Writer, one more waiting.
    await _waiting(uow_factory, writer["id"], True)
    await _note(
        uow_factory, organization_id, writer["id"], "approval", f"/?bot={writer['id']}&pending=p2"
    )
    await notifier.tick()
    update = firebase.sent[-1]["apns"]
    assert update["live_activity_token"] == "cd34", "the one card, not a second"
    state = update["payload"]["aps"]["content-state"]
    assert (state["botId"], state["botName"], state["more"]) == (writer["id"], "Writer", 1)

    # Writer answered: the card moves to Scout's approval, nobody else waiting.
    await _waiting(uow_factory, writer["id"], False)
    await notifier.tick()
    moved = firebase.sent[-1]["apns"]["payload"]["aps"]
    assert moved["event"] == "update"
    assert (moved["content-state"]["botId"], moved["content-state"]["pendingId"]) == (
        scout["id"],
        "p1",
    )
    assert moved["content-state"]["more"] == 0

    # Scout answered too: the card ends.
    await _waiting(uow_factory, scout["id"], False)
    await notifier.tick()
    assert firebase.sent[-1]["apns"]["payload"]["aps"]["event"] == "end"
