"""Push notifications: the outbox a bot writes, the notifier, and real Web Push.

A local HTTP server stands in for a browser's push service, and the test plays the
browser: it makes the subscription's keys and decrypts what arrives, so the encryption
and the VAPID signature are checked for real, not mocked. Postgres is
`runtime_features_test`, never the dev database.
"""

from __future__ import annotations

import base64
import datetime as dt
import http.server
import json
import os
import threading
import uuid
from collections.abc import AsyncIterator, Iterator
from dataclasses import dataclass, field
from typing import Any

import httpx
import pytest
import pytest_asyncio
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from sqlalchemy import text

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.graphs.registry import get_graph
from tests.test_bots import FakeBots, FakePageGateway, ScriptedModel, _Bot, _Ctx, _Node, _Org


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


@pytest.fixture
def keys(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("RUNTIME_CREDENTIAL_KEYS", "k1:" + base64.b64encode(os.urandom(32)).decode())


@dataclass
class PushService:
    """A push service that keeps what it receives and answers with `status`."""

    url: str
    received: list[tuple[dict[str, str], bytes]] = field(default_factory=list)
    status: int = 201


@pytest.fixture
def push_service() -> Iterator[PushService]:
    service = PushService(url="")

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self) -> None:
            body = self.rfile.read(int(self.headers.get("content-length", 0)))
            service.received.append(({k.lower(): v for k, v in self.headers.items()}, body))
            self.send_response(service.status)
            self.end_headers()

        def log_message(self, *args: Any) -> None:
            return None

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    service.url = f"http://127.0.0.1:{server.server_address[1]}/push/abc"
    try:
        yield service
    finally:
        server.shutdown()


def _browser() -> tuple[ec.EllipticCurvePrivateKey, str, bytes, str]:
    """A browser's subscription keys: its private key, p256dh, auth secret, auth."""
    private = ec.generate_private_key(ec.SECP256R1())
    public = private.public_key().public_bytes(
        serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint
    )
    auth = os.urandom(16)
    return private, _b64(public), auth, _b64(auth)


async def _org(uow_factory: Any, organization_id: Any) -> None:
    from runtime.runtime.bootstrap import Registrar

    await Registrar(uow_factory).ensure_organization(organization_id, "push")


async def test_a_push_arrives_encrypted_to_the_browser_and_signed_by_the_server(
    uow_factory: Any, organization_id: Any, settings: Any, keys: None, push_service: PushService
) -> None:
    import http_ece

    from runtime.gateway.push import PushSender
    from runtime.runtime.notifier import Notifier

    await _org(uow_factory, organization_id)
    private, p256dh, auth_secret, auth = _browser()
    async with uow_factory.transaction() as uow:
        await uow.push.subscribe(organization_id, push_service.url, p256dh, auth, "test")
        await uow.push.notify(
            uuid.uuid4(),
            organization_id,
            bot_id=uuid.uuid4(),
            kind="approval",
            title="Scout needs your approval",
            body="Place the order for $40?",
            url="/?bot=x",
        )
    sender = PushSender(uow_factory, settings)
    public = await sender.public_key()
    assert public == await PushSender(uow_factory, settings).public_key(), "made once"
    async with uow_factory() as uow:
        stored = await uow.push.key()
    assert stored is not None and b"-----" not in stored.ciphertext

    tick = await Notifier(uow_factory, sender).tick()
    assert (tick.sent, tick.pushed) == (1, 1)
    ((headers, body),) = push_service.received
    assert headers["content-encoding"] == "aes128gcm"
    assert headers["authorization"].startswith("vapid t=") and public in headers["authorization"]
    plain = http_ece.decrypt(
        body, private_key=private, auth_secret=auth_secret, version="aes128gcm"
    )
    payload = json.loads(plain)
    assert payload["title"] == "Scout needs your approval" and payload["url"] == "/?bot=x"
    assert (await Notifier(uow_factory, sender).tick()).sent == 0, "sent once"


async def test_a_device_the_push_service_has_forgotten_is_unsubscribed(
    uow_factory: Any, organization_id: Any, settings: Any, keys: None, push_service: PushService
) -> None:
    from runtime.gateway.push import PushSender
    from runtime.runtime.notifier import Notifier

    await _org(uow_factory, organization_id)
    _, p256dh, _, auth = _browser()
    push_service.status = 410
    async with uow_factory.transaction() as uow:
        await uow.push.subscribe(organization_id, push_service.url, p256dh, auth, "old phone")
        await uow.push.notify(
            uuid.uuid4(),
            organization_id,
            bot_id=None,
            kind="reply",
            title="Scout",
            body="Done.",
            url="/",
        )
    tick = await Notifier(uow_factory, PushSender(uow_factory, settings)).tick()
    assert tick.gone == 1
    async with uow_factory() as uow:
        assert await uow.push.subscriptions(organization_id) == []


async def test_an_old_notification_is_stamped_not_sent(
    uow_factory: Any, organization_id: Any, settings: Any, keys: None, push_service: PushService
) -> None:
    from runtime.gateway.push import PushSender
    from runtime.runtime.notifier import Notifier

    await _org(uow_factory, organization_id)
    _, p256dh, _, auth = _browser()
    async with uow_factory.transaction() as uow:
        await uow.push.subscribe(organization_id, push_service.url, p256dh, auth, "x")
        await uow.push.notify(
            uuid.uuid4(),
            organization_id,
            bot_id=None,
            kind="reply",
            title="Scout",
            body="Yesterday's news",
            url="/",
        )
    later = dt.datetime.now(dt.UTC) + dt.timedelta(days=1)
    tick = await Notifier(uow_factory, PushSender(uow_factory, settings)).tick(later)
    assert tick.sent == 1 and tick.pushed == 0 and push_service.received == []


# --- what writes a notification -----------------------------------------------------------


async def test_cards_write_notifications_in_the_same_breath(
    uow_factory: Any, organization_id: Any
) -> None:
    from runtime.domain.vault import CredentialField
    from runtime.org.bots import BotService

    await _org(uow_factory, organization_id)
    bot_id = uuid.uuid4()
    async with uow_factory.transaction() as uow:
        await uow.bots.create(bot_id, organization_id, actor_name="bot-p-1", name="Scout")
        bot = await uow.bots.get(bot_id)
    service = BotService(uow_factory)
    run = uuid.uuid4()
    pid = await service.park(
        bot_id,
        run_id=run,
        step=2,
        action={"type": "click"},
        display={},
        reason="spends money",
        thought="Order the mug",
    )
    await service.request_credentials(
        bot,
        run_id=run,
        step=3,
        host="shop.test",
        page_url="https://shop.test/login",
        purpose="sign_in",
        fields=[CredentialField("f0", "password", "Password", (1,))],
        ask={"f0"},
        thought="Need the password",
        saved=[],
        retry=False,
        reason="",
    )
    await service.notify(bot, "reply", "Ordered.", run_id=run, step=4)
    await service.notify(bot, "reply", "Ordered.", run_id=run, step=4)
    async with uow_factory() as uow:
        sent = await uow.push.unsent()
    assert [(n.kind, n.title) for n in sent] == [
        ("approval", "Scout needs your approval"),
        ("sign_in", "Scout needs you to sign in"),
        ("reply", "Scout"),
    ], "one each, even when a step is replayed"
    assert sent[1].body == "shop.test — sign in"
    # The approval's link names the card, so the phone can approve or deny it in place.
    assert sent[0].url == f"/?bot={bot_id}&pending={pid}"


async def test_a_reply_notifies_but_a_helpers_answer_to_its_parent_does_not() -> None:
    reply = {"thought": "Done", "action": "reply", "text": "All done."}
    bots = FakeBots(_Bot(id=uuid.uuid4()))
    graph = get_graph("bot_agent@1")().compile()
    node = _Node(_Ctx(), FakePageGateway(), ScriptedModel([reply]), _Org(bots))
    await graph.ainvoke(
        {"input": {"bot_id": str(bots.bot.id)}},
        config={"recursion_limit": 20},
        context=node,
    )
    assert bots.notified == [("reply", "All done.", "")]

    helper = FakeBots(_Bot(id=uuid.uuid4()))
    node = _Node(_Ctx(), FakePageGateway(), ScriptedModel([reply]), _Org(helper))
    await graph.ainvoke(
        {
            "input": {
                "bot_id": str(helper.bot.id),
                "_delegation": {"objective": "x"},
                "from_bot_name": "Lead",
            }
        },
        config={"recursion_limit": 20},
        context=node,
    )
    assert helper.notified == []


# --- the API ---------------------------------------------------------------------------------


@pytest_asyncio.fixture
async def api(
    settings: Any, uow_factory: Any, organization_id: Any, keys: None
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


async def test_a_device_subscribes_and_can_ask_for_a_test(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any
) -> None:
    key = (await api.get("/v1/push")).json()["public_key"]
    assert len(base64.urlsafe_b64decode(key + "==")) == 65, "an uncompressed P-256 point"
    _, p256dh, _, auth = _browser()
    endpoint = "https://fcm.googleapis.com/fcm/send/abc"
    made = await api.post(
        "/v1/push/subscribe",
        json={"endpoint": endpoint, "keys": {"p256dh": p256dh, "auth": auth}, "device": "Pixel 9"},
    )
    assert made.status_code == 201
    insecure = await api.post(
        "/v1/push/subscribe",
        json={"endpoint": "http://x.test/a", "keys": {"p256dh": p256dh, "auth": auth}},
    )
    assert insecure.status_code == 422
    assert (await api.post("/v1/push/test")).status_code == 202
    async with uow_factory() as uow:
        assert [s.endpoint for s in await uow.push.subscriptions(organization_id)] == [endpoint]
        assert [n.kind for n in await uow.push.unsent()] == ["test"]
    async with uow_factory() as uow:
        device = await uow.session.scalar(
            text("SELECT user_agent FROM push_subscriptions WHERE endpoint = :e"), {"e": endpoint}
        )
    assert device == "Pixel 9", "the browser's own, not the UI proxy's"

    other = await api.post(
        "/v1/push/unsubscribe",
        json={"endpoint": endpoint},
        headers={ORG_HEADER: str(uuid.uuid4())},
    )
    assert other.status_code in (200, 404)
    async with uow_factory() as uow:
        assert len(await uow.push.subscriptions(organization_id)) == 1, "not another org's to drop"
    await api.post("/v1/push/unsubscribe", json={"endpoint": endpoint})
    async with uow_factory() as uow:
        assert await uow.push.subscriptions(organization_id) == []


# --- the phone app, through Firebase -------------------------------------------------------


def _service_account() -> tuple[str, Any]:
    """A Firebase service account's JSON, and its public key to check what it signs."""
    from cryptography.hazmat.primitives.asymmetric import rsa

    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    pem = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ).decode()
    account = {
        "type": "service_account",
        "project_id": "orgbots-test",
        "client_email": "push@orgbots-test.iam.gserviceaccount.com",
        "private_key": pem,
        "token_uri": "https://oauth2.googleapis.com/token",
    }
    return json.dumps(account), key.public_key()


class Firebase:
    """Google's token endpoint and FCM's send, answering `send_status` to every send."""

    def __init__(self, public_key: Any, send_status: int = 200, send_body: str = "{}") -> None:
        self.public_key = public_key
        self.send_status = send_status
        self.send_body = send_body
        self.tokens = 0
        self.sent: list[dict[str, Any]] = []

    def __call__(self, request: httpx.Request) -> httpx.Response:
        import jwt

        if request.url.host == "oauth2.googleapis.com":
            form = dict(httpx.QueryParams(request.content.decode()))
            claims = jwt.decode(
                form["assertion"],
                self.public_key,
                algorithms=["RS256"],
                audience="https://oauth2.googleapis.com/token",
            )
            assert claims["scope"] == "https://www.googleapis.com/auth/firebase.messaging"
            self.tokens += 1
            return httpx.Response(200, json={"access_token": "ya29.t", "expires_in": 3600})
        assert request.url.path == "/v1/projects/orgbots-test/messages:send"
        assert request.headers["authorization"] == "Bearer ya29.t"
        self.sent.append(json.loads(request.content)["message"])
        return httpx.Response(self.send_status, text=self.send_body)


async def _phone(uow_factory: Any, organization_id: Any, token: str) -> None:
    async with uow_factory.transaction() as uow:
        await uow.push.subscribe(organization_id, f"fcm:{token}", "native", "ios", "iPhone")
        await uow.push.notify(
            uuid.uuid4(),
            organization_id,
            bot_id=uuid.uuid4(),
            kind="approval",
            title="Scout needs your approval",
            body="Place the order for $40?",
            url="/?bot=x",
        )


async def test_a_phone_gets_its_push_through_firebase(
    uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    from runtime.gateway.fcm import FcmSender
    from runtime.gateway.push import PushSender
    from runtime.runtime.notifier import Notifier

    await _org(uow_factory, organization_id)
    account, public = _service_account()
    firebase = Firebase(public)
    await _phone(uow_factory, organization_id, "phone-token-1")
    sender = PushSender(uow_factory, settings)
    sender.fcm = FcmSender(account, transport=httpx.MockTransport(firebase))

    tick = await Notifier(uow_factory, sender).tick()
    assert (tick.sent, tick.pushed) == (1, 1), "no VAPID key or vault needed for a phone"
    (message,) = firebase.sent
    assert message["token"] == "phone-token-1"
    assert message["notification"] == {
        "title": "Scout needs your approval",
        "body": "Place the order for $40?",
    }
    assert message["data"]["url"] == "/?bot=x", "the app opens the bot it is about"
    assert all(isinstance(v, str) for v in message["data"].values())
    # On an iPhone: the approval's buttons, breaking through a Focus, first in a summary,
    # and the app's notification service may add the agent's face.
    aps = message["apns"]["payload"]["aps"]
    assert aps["category"] == "ORGBOTS_APPROVAL"
    assert aps["interruption-level"] == "time-sensitive" and aps["relevance-score"] == 1.0
    assert aps["mutable-content"] == 1 and aps["thread-id"] == message["data"]["tag"]

    await _phone(uow_factory, organization_id, "phone-token-1")
    await Notifier(uow_factory, sender).tick()
    assert firebase.tokens == 1, "the access token is reused until it expires"


async def test_a_phone_firebase_has_forgotten_is_unsubscribed(
    uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    from runtime.gateway.fcm import FcmSender
    from runtime.gateway.push import PushSender
    from runtime.runtime.notifier import Notifier

    await _org(uow_factory, organization_id)
    account, public = _service_account()
    firebase = Firebase(
        public,
        404,
        '{"error": {"status": "NOT_FOUND", "details": [{"errorCode": "UNREGISTERED"}]}}',
    )
    await _phone(uow_factory, organization_id, "uninstalled")
    sender = PushSender(uow_factory, settings)
    sender.fcm = FcmSender(account, transport=httpx.MockTransport(firebase))
    assert (await Notifier(uow_factory, sender).tick()).gone == 1
    async with uow_factory() as uow:
        assert await uow.push.subscriptions(organization_id) == []


async def test_a_broken_firebase_fails_its_phones_not_the_round(
    uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    from runtime.gateway.fcm import FcmSender
    from runtime.gateway.push import PushSender
    from runtime.runtime.notifier import Notifier

    await _org(uow_factory, organization_id)
    account, public = _service_account()
    broken = json.dumps({**json.loads(account), "private_key": "not a key"})
    await _phone(uow_factory, organization_id, "phone-token-1")
    sender = PushSender(uow_factory, settings)
    sender.fcm = FcmSender(broken, transport=httpx.MockTransport(Firebase(public)))
    tick = await Notifier(uow_factory, sender).tick()
    assert (tick.sent, tick.pushed, tick.gone) == (1, 0, 0)

    # A 404 that isn't about the token (a wrong project) keeps the phone subscribed.
    firebase = Firebase(public, 404, '{"error": {"status": "NOT_FOUND"}}')
    sender.fcm = FcmSender(account, transport=httpx.MockTransport(firebase))
    await _phone(uow_factory, organization_id, "phone-token-1")
    assert (await Notifier(uow_factory, sender).tick()).gone == 0
    async with uow_factory() as uow:
        assert len(await uow.push.subscriptions(organization_id)) == 1


def test_firebase_is_off_without_a_usable_service_account(tmp_path: Any) -> None:
    from runtime.gateway.fcm import FcmSender

    account, _ = _service_account()
    path = tmp_path / "firebase.json"
    path.write_text(account)
    assert FcmSender(account).configured
    assert FcmSender(str(path)).configured, "a path to the file works too"
    assert not FcmSender("").configured
    assert not FcmSender("/nowhere/firebase.json").configured
    assert not FcmSender('{"project_id": "x"}').configured


async def test_the_app_registers_a_phone_only_when_the_server_can_reach_it(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any
) -> None:
    from runtime.gateway.fcm import FcmSender

    token = "dGVzdC10b2tlbi1mb3ItYS1waG9uZQ:APA91b-x_y"
    assert (await api.get("/v1/push")).json()["native"] is False
    off = await api.post("/v1/push/native", json={"token": token, "platform": "ios"})
    assert off.status_code == 503

    api_app = api._transport.app  # type: ignore[attr-defined]
    account, _ = _service_account()
    await api.get("/v1/push")
    api_app.state.push.fcm = FcmSender(account)
    assert (await api.get("/v1/push")).json()["native"] is True
    bad = await api.post("/v1/push/native", json={"token": "x y", "platform": "ios"})
    assert bad.status_code == 422
    made = await api.post(
        "/v1/push/native", json={"token": token, "platform": "android", "device": "Pixel 9"}
    )
    assert made.status_code == 201
    async with uow_factory() as uow:
        (device,) = await uow.push.subscriptions(organization_id)
    assert (device.endpoint, device.p256dh, device.auth) == (f"fcm:{token}", "native", "android")

    await api.post("/v1/push/unsubscribe", json={"endpoint": f"fcm:{token}"})
    async with uow_factory() as uow:
        assert await uow.push.subscriptions(organization_id) == []
