"""The production-hardening checks that need no database: where the runtime's own HTTP
clients may connect, how large a body may be, when the API refuses to start, which push
endpoints and webhook deliveries count."""

from __future__ import annotations

import hashlib
import types
import uuid

import httpx
import pytest
from fastapi import FastAPI, Request

from runtime.api.app import refuse_open_deploy
from runtime.api.limits import BodyLimit
from runtime.api.push import Subscription, push_service
from runtime.api.routines import _delivery
from runtime.domain.routines import EventFacts
from runtime.gateway.egress import (
    EgressError,
    check_url,
    public_address,
    public_client,
    resolve_public,
)
from runtime.settings import Settings

# --- egress ----------------------------------------------------------------------------


@pytest.mark.parametrize(
    "address",
    [
        "127.0.0.1",
        "10.1.2.3",
        "172.16.0.1",
        "192.168.1.1",
        "169.254.169.254",
        "100.64.0.1",
        "0.0.0.0",
        "::1",
        "fe80::1",
        "fd00::1",
        "::ffff:127.0.0.1",
        "224.0.0.1",
    ],
)
def test_private_addresses_are_not_public(address: str) -> None:
    assert not public_address(address)


@pytest.mark.parametrize("address", ["1.1.1.1", "8.8.8.8", "2606:4700:4700::1111"])
def test_public_addresses_are(address: str) -> None:
    assert public_address(address)


@pytest.mark.parametrize(
    "url",
    [
        "http://127.0.0.1:8000/v1/runs",
        "http://169.254.169.254/latest/meta-data/",
        "http://[::1]/",
        "http://localhost:8020/",
        "http://db.internal/",
        "file:///etc/passwd",
        "gopher://example.com/",
    ],
)
def test_check_url_refuses_the_obvious(url: str) -> None:
    with pytest.raises(EgressError):
        check_url(url)


def test_check_url_lets_a_public_name_through_to_the_connection_check() -> None:
    check_url("https://mcp.example.com/sse")


async def test_a_name_resolving_to_loopback_is_refused_where_the_socket_opens() -> None:
    with pytest.raises(EgressError):
        await resolve_public("localhost", 80)


async def test_the_public_client_never_connects_to_loopback() -> None:
    # Nothing need listen there: the refusal comes before the connection is attempted.
    async with public_client(timeout=5.0) as client:
        with pytest.raises(httpx.ConnectError):
            await client.get("http://127.0.0.1:9/")
        with pytest.raises(httpx.ConnectError):
            await client.get("http://localhost:9/")


# --- body limit ------------------------------------------------------------------------


def _limited_app(limit: int) -> FastAPI:
    app = FastAPI()
    app.add_middleware(BodyLimit, limit=limit)

    @app.post("/json")
    async def json_body(body: dict[str, str]) -> dict[str, int]:
        return {"keys": len(body)}

    @app.post("/stream")
    async def streamed(request: Request) -> dict[str, int]:
        size = 0
        async for chunk in request.stream():
            size += len(chunk)
        return {"size": size}

    return app


async def test_a_declared_length_over_the_limit_is_refused_before_reading() -> None:
    transport = httpx.ASGITransport(app=_limited_app(100))
    async with httpx.AsyncClient(transport=transport, base_url="http://t") as client:
        response = await client.post("/json", json={"a": "x" * 500})
        assert response.status_code == 413
        ok = await client.post("/json", json={"a": "b"})
        assert ok.status_code == 200


async def test_an_undeclared_body_is_counted_as_it_arrives() -> None:
    async def chunks():  # type: ignore[no-untyped-def]
        for _ in range(10):
            yield b"x" * 50

    transport = httpx.ASGITransport(app=_limited_app(100))
    async with httpx.AsyncClient(transport=transport, base_url="http://t") as client:
        response = await client.post("/stream", content=chunks())
        assert response.status_code == 413


# --- starting open ---------------------------------------------------------------------


def test_no_sign_in_on_a_public_address_refuses_to_start() -> None:
    with pytest.raises(RuntimeError, match="RUNTIME_AUTH_MODE"):
        refuse_open_deploy(Settings(auth_mode="none", ui_url="https://bots.example.com"))


def test_no_sign_in_on_this_machine_or_when_told_starts() -> None:
    refuse_open_deploy(Settings(auth_mode="none", ui_url="http://localhost:3000"))
    refuse_open_deploy(Settings(auth_mode="none", ui_url="http://127.0.0.1:3000"))
    refuse_open_deploy(
        Settings(auth_mode="none", ui_url="https://bots.example.com", allow_unauthenticated=True)
    )
    refuse_open_deploy(Settings(auth_mode="members", ui_url="https://bots.example.com"))


def test_a_hosted_runtime_starts_only_on_https() -> None:
    """Hosted, the session cookie is Secure only when the UI's address is https, and
    every sign-in's redirect is built from it."""
    with pytest.raises(RuntimeError, match="https://"):
        refuse_open_deploy(
            Settings(edition="saas", auth_mode="members", ui_url="http://bots.example.com")
        )
    refuse_open_deploy(
        Settings(edition="saas", auth_mode="members", ui_url="https://bots.example.com")
    )
    refuse_open_deploy(
        Settings(edition="saas", auth_mode="members", ui_url="http://localhost:3000")
    )


# --- telemetry ---------------------------------------------------------------------------


def test_the_logs_path_goes_on_the_collectors_path_not_after_its_query() -> None:
    from runtime.gateway.otel import logs_url

    assert logs_url("https://otel.example.com") == "https://otel.example.com/v1/logs"
    assert logs_url("https://otel.example.com/v1/logs") == "https://otel.example.com/v1/logs"
    assert (
        logs_url("http://127.0.0.1:8000/anything?x=/v1/logs")
        == "http://127.0.0.1:8000/anything/v1/logs?x=/v1/logs"
    )


async def test_a_hosted_collector_is_on_the_internet_and_never_read_back() -> None:
    from runtime.gateway.otel import OTelError, OTLPSender

    with pytest.raises(OTelError, match="not reachable"):
        await OTLPSender(public_only=True).send("http://127.0.0.1:9/v1/logs", {}, {})

    def answer(_: httpx.Request) -> httpx.Response:
        return httpx.Response(500, text="internal secrets here")

    with pytest.raises(OTelError) as raised:
        await OTLPSender(transport=httpx.MockTransport(answer)).send(
            "https://otel.example.com", {}, {}
        )
    assert "secrets" not in str(raised.value)


# --- push --------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("endpoint", "known"),
    [
        ("https://fcm.googleapis.com/fcm/send/abc", True),
        ("https://updates.push.services.mozilla.com/wpush/v2/abc", True),
        ("https://web.push.apple.com/abc", True),
        ("https://wns2-par02p.notify.windows.com/w/?token=abc", True),
        ("https://169.254.169.254/latest", False),
        ("https://evil.com/fcm.googleapis.com", False),
        ("https://fcm.googleapis.com.evil.com/", False),
    ],
)
def test_push_endpoints_are_push_services(endpoint: str, known: bool) -> None:
    assert push_service(endpoint) is known


def test_a_subscription_elsewhere_is_refused() -> None:
    keys = {"p256dh": "x" * 20, "auth": "y" * 10}
    with pytest.raises(ValueError, match="push service"):
        Subscription.model_validate({"endpoint": "https://example.com/hook", "keys": keys})


# --- webhook replay --------------------------------------------------------------------


def _routine(signed: bool) -> types.SimpleNamespace:
    return types.SimpleNamespace(id=uuid.uuid4(), secret_ciphertext=b"x" if signed else None)


def _facts(delivery: str) -> EventFacts:
    return EventFacts(
        source="github", name="push", delivery=delivery, actor="", text="", url="", raw={}
    )


def test_a_signed_github_delivery_is_keyed_on_its_body_not_its_header() -> None:
    raw = b'{"ref": "main"}'
    digest = hashlib.sha256(raw).hexdigest()[:32]
    first = _delivery("github", _routine(True), _facts("delivery-1"), {}, raw)
    resent = _delivery("github", _routine(True), _facts("delivery-2"), {}, raw)
    assert first == resent == digest


def test_an_unsigned_delivery_keeps_the_senders_id() -> None:
    raw = b"{}"
    assert _delivery("webhook", _routine(False), _facts("d-1"), {}, raw) == "d-1"
