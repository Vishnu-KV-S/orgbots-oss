"""Connectors that sign in, and the ones the runtime speaks itself (migration 072,
`gateway.connect_oauth`, `gateway.native`, the marketplace's new entries)."""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import time
from collections.abc import AsyncIterator, Callable
from typing import Any, ClassVar
from urllib.parse import parse_qs, urlparse

import httpx
import pytest
import pytest_asyncio

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.gateway import connect_oauth as oauth
from runtime.gateway.mcp import Auth, MCPError
from runtime.gateway.native import NativeSession, address_for
from runtime.gateway.native.mail import settings_for

Handler = Callable[[httpx.Request], httpx.Response]


def _session(url: str, token: str, handler: Handler, kind: str = "bearer") -> NativeSession:
    return NativeSession(url, Auth(kind=kind, token=token), transport=httpx.MockTransport(handler))


def _text(result: dict[str, Any]) -> str:
    return result["content"][0]["text"]


# --- built-in connectors ------------------------------------------------------------------


async def test_gmail_searches_reads_and_sends_with_the_persons_token() -> None:
    seen: list[httpx.Request] = []

    def google(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        assert request.headers["authorization"] == "Bearer g-token"
        path = request.url.path
        if path.endswith("/profile"):
            return httpx.Response(200, json={"emailAddress": "me@x.com"})
        if path.endswith("/messages") and request.method == "GET":
            assert request.url.params["q"] == "is:unread from:asha"
            return httpx.Response(200, json={"messages": [{"id": "m1"}]})
        if path.endswith("/messages/m1"):
            body = base64.urlsafe_b64encode(b"Invoice attached.").decode()
            return httpx.Response(
                200,
                json={
                    "id": "m1",
                    "threadId": "t1",
                    "labelIds": ["UNREAD", "INBOX"],
                    "snippet": "Invoice",
                    "payload": {
                        "headers": [
                            {"name": "From", "value": "Asha <asha@x.com>"},
                            {"name": "Subject", "value": "Invoice"},
                            {"name": "Message-ID", "value": "<abc@x.com>"},
                        ],
                        "mimeType": "multipart/mixed",
                        "parts": [
                            {"mimeType": "text/plain", "body": {"data": body}},
                            {"mimeType": "application/pdf", "filename": "inv.pdf", "body": {}},
                        ],
                    },
                },
            )
        if path.endswith("/messages/send"):
            raw = base64.urlsafe_b64decode(json.loads(request.content)["raw"]).decode()
            assert "To: asha@x.com" in raw and "In-Reply-To: <abc@x.com>" in raw
            assert json.loads(request.content)["threadId"] == "t1"
            return httpx.Response(200, json={"id": "sent1"})
        return httpx.Response(404, json={"error": {"message": "no such thing"}})

    async with _session("native://gmail", "g-token", google) as s:
        names = [t["name"] for t in await s.list_tools()]
        assert names == [
            "search_mail",
            "read_mail",
            "send_mail",
            "draft_mail",
            "list_labels",
            "update_mail",
        ]
        read_only = {t["name"]: t["annotations"]["readOnlyHint"] for t in await s.list_tools()}
        assert read_only["search_mail"] and not read_only["send_mail"]
        found = json.loads(
            _text(await s.call_tool("search_mail", {"query": "is:unread from:asha"}))
        )
        assert found[0]["from"] == "Asha <asha@x.com>" and found[0]["unread"]
        mail = json.loads(_text(await s.call_tool("read_mail", {"id": "m1"})))
        assert mail["body"] == "Invoice attached." and mail["attachments"] == ["inv.pdf"]
        sent = await s.call_tool(
            "send_mail",
            {"to": "asha@x.com", "subject": "Re: Invoice", "body": "Thanks!", "reply_to_id": "m1"},
        )
        assert _text(sent) == "sent (id sent1)" and not sent["isError"]
        missing = await s.call_tool("read_mail", {})
        assert missing["isError"] and "`id` is required" in _text(missing)


async def test_a_refused_token_fails_the_connection_where_the_person_is() -> None:
    def google(request: httpx.Request) -> httpx.Response:
        return httpx.Response(401, json={"error": {"message": "Invalid Credentials"}})

    with pytest.raises(MCPError, match="Invalid Credentials"):
        async with _session("native://gmail", "bad", google):
            pass


async def test_slack_says_its_own_errors_and_posts_as_the_person() -> None:
    def slack(request: httpx.Request) -> httpx.Response:
        method = request.url.path.rsplit("/", 1)[-1]
        if method == "auth.test":
            return httpx.Response(200, json={"ok": True})
        if method == "chat.postMessage":
            sent = json.loads(request.content)
            if sent["channel"] == "C-gone":
                return httpx.Response(200, json={"ok": False, "error": "channel_not_found"})
            return httpx.Response(200, json={"ok": True, "ts": "1.2"})
        return httpx.Response(404)

    async with _session("native://slack", "xoxp-1", slack) as s:
        assert (
            _text(await s.call_tool("post_message", {"channel": "C1", "text": "hi"}))
            == "posted (ts 1.2)"
        )
        failed = await s.call_tool("post_message", {"channel": "C-gone", "text": "hi"})
        assert failed["isError"] and "channel_not_found" in _text(failed)


async def test_a_webhook_is_signed_and_never_carries_the_login() -> None:
    secret = "s3cret"
    login = json.dumps({"url": "https://hooks.example.com/abc", "secret": secret})

    def hook(request: httpx.Request) -> httpx.Response:
        assert "authorization" not in request.headers
        expected = hmac.new(secret.encode(), request.content, hashlib.sha256).hexdigest()
        assert request.headers["x-orgbots-signature"] == f"sha256={expected}"
        assert json.loads(request.content) == {"event": "deal.won", "data": {"amount": 5000}}
        return httpx.Response(200, text="ok")

    async with _session("native://webhook", login, hook, kind="login") as s:
        done = json.loads(
            _text(await s.call_tool("send", {"event": "deal.won", "data": {"amount": 5000}}))
        )
        assert done == {"delivered": True, "answer": "ok"}
    assert (
        address_for("native://webhook", Auth("login", token=login))
        == "https://hooks.example.com/abc"
    )
    assert (
        address_for("native://gmail", Auth("bearer", token="x")) == "https://gmail.googleapis.com"
    )


def test_a_mailbox_gets_its_servers_from_its_address() -> None:
    login = settings_for({"email": "team@zoho.in", "password": "app-pw"})
    assert (login["imap_host"], login["smtp_host"], login["smtp_port"]) == (
        "imap.zoho.in",
        "smtp.zoho.in",
        465,
    )
    own = settings_for(
        {
            "email": "a@acme.co",
            "password": "p",
            "imap_host": "mail.acme.co",
            "smtp_host": "mail.acme.co",
            "smtp_port": "587",
        }
    )
    assert own["imap_port"] == 993 and own["smtp_port"] == 587 and own["username"] == "a@acme.co"


async def test_mail_reads_without_marking_read(monkeypatch: pytest.MonkeyPatch) -> None:
    """IMAP, against a stand-in server: a search, and a read that peeks."""
    import imaplib

    commands: list[tuple[str, ...]] = []
    raw = (
        b"From: Ravi <ravi@acme.co>\r\nTo: me@acme.co\r\nSubject: PO 4411\r\n"
        b"Date: Tue, 8 Dec 2026 10:00:00 +0530\r\nMessage-ID: <po@acme.co>\r\n"
        b"Content-Type: text/html\r\n\r\n<p>Please confirm <b>PO 4411</b>.</p>"
    )

    class FakeIMAP:
        def __init__(self, host: str, port: int, **_: Any) -> None:
            assert (host, port) == ("imap.gmail.com", 993)

        def login(self, user: str, password: str) -> None:
            if password != "app-pw":
                raise imaplib.IMAP4.error(b"[AUTHENTICATIONFAILED] Invalid credentials")

        def select(self, folder: str, readonly: bool = True) -> tuple[str, list[bytes]]:
            commands.append(("SELECT", folder, str(readonly)))
            return "OK", [b"1"]

        def uid(self, command: str, *args: Any) -> tuple[str, list[Any]]:
            commands.append((command, *map(str, args)))
            if command == "SEARCH":
                return "OK", [b"7 9"]
            return "OK", [(b"9 (UID 9 FLAGS (\\Flagged))", raw), b")"]

        def logout(self) -> None:
            pass

    monkeypatch.setattr(imaplib, "IMAP4_SSL", FakeIMAP)
    monkeypatch.setattr("runtime.gateway.native.mail._check_hosts", _no_check)
    login = json.dumps({"email": "me@gmail.com", "password": "app-pw"})
    async with NativeSession("native://mail", Auth("login", token=login)) as s:
        found = json.loads(
            _text(
                await s.call_tool("search_mail", {"from": "ravi", "unread_only": True, "limit": 5})
            )
        )
        assert (
            [m["uid"] for m in found] == ["9", "7"] and found[0]["unread"] and found[0]["flagged"]
        )
        assert ("SEARCH", 'FROM "ravi" UNSEEN') in commands
        mail = json.loads(_text(await s.call_tool("read_mail", {"uid": "9"})))
        assert mail["body"] == "Please confirm PO 4411 ." and mail["message_id"] == "<po@acme.co>"
    assert all("PEEK" in c[2] for c in commands if c[0] == "FETCH")
    assert all(c[2] == "True" for c in commands if c[0] == "SELECT")
    with pytest.raises(MCPError, match="app password"):
        async with NativeSession(
            "native://mail",
            Auth("login", token=json.dumps({"email": "me@gmail.com", "password": "x"})),
        ):
            pass


async def _no_check(login: dict[str, Any]) -> None:
    return None


# --- OAuth ---------------------------------------------------------------------------------


class FakeAuthServer:
    """An MCP server that signs in the MCP way: 401 naming its resource metadata, an
    authorization server that registers clients, and tokens that run out."""

    def __init__(self) -> None:
        self.registered: list[dict[str, Any]] = []
        self.token_forms: list[dict[str, list[str]]] = []
        self.issued = 0

    def __call__(self, request: httpx.Request) -> httpx.Response:
        path = request.url.path
        if request.url.host == "mcp.tracker.dev" and path == "/mcp":
            return httpx.Response(
                401,
                headers={
                    "WWW-Authenticate": 'Bearer resource_metadata="https://mcp.tracker.dev/.well-known/oauth-protected-resource/mcp"'
                },
            )
        if path == "/.well-known/oauth-protected-resource/mcp":
            return httpx.Response(
                200,
                json={
                    "resource": "https://mcp.tracker.dev/mcp",
                    "authorization_servers": ["https://auth.tracker.dev"],
                    "scopes_supported": ["read", "write"],
                },
            )
        if (
            request.url.host == "auth.tracker.dev"
            and path == "/.well-known/oauth-authorization-server"
        ):
            return httpx.Response(
                200,
                json={
                    "issuer": "https://auth.tracker.dev",
                    "authorization_endpoint": "https://auth.tracker.dev/authorize",
                    "token_endpoint": "https://auth.tracker.dev/token",
                    "registration_endpoint": "https://auth.tracker.dev/register",
                    "code_challenge_methods_supported": ["S256"],
                },
            )
        if path == "/register":
            self.registered.append(json.loads(request.content))
            return httpx.Response(201, json={"client_id": "client-123"})
        if path == "/token":
            form = parse_qs(request.content.decode())
            self.token_forms.append(form)
            self.issued += 1
            return httpx.Response(
                200,
                json={
                    "access_token": f"access-{self.issued}",
                    "refresh_token": "refresh-1",
                    "expires_in": 3600,
                    "token_type": "Bearer",
                },
            )
        return httpx.Response(404)


async def test_an_mcp_server_is_discovered_registered_and_signed_in_with_pkce() -> None:
    server = FakeAuthServer()
    async with httpx.AsyncClient(transport=httpx.MockTransport(server)) as http:
        endpoints = await oauth.discover("https://mcp.tracker.dev/mcp", http)
        assert endpoints.token_url == "https://auth.tracker.dev/token"
        assert endpoints.resource == "https://mcp.tracker.dev/mcp"
        assert endpoints.scopes == ("read", "write")
        client_id, secret = await oauth.register(endpoints, "https://app.test/cb", http)
        assert (client_id, secret) == ("client-123", "")
        assert server.registered[0]["redirect_uris"] == ["https://app.test/cb"]
        assert server.registered[0]["token_endpoint_auth_method"] == "none"
        verifier, challenge = oauth.pkce()
        link = urlparse(
            oauth.authorize_link(
                endpoints,
                client_id=client_id,
                redirect_uri="https://app.test/cb",
                state="st",
                challenge=challenge,
            )
        )
        q = parse_qs(link.query)
        assert q["code_challenge_method"] == ["S256"] and q["resource"] == [
            "https://mcp.tracker.dev/mcp"
        ]
        assert q["scope"] == ["read write"] and q["state"] == ["st"]
        tokens = await oauth.exchange(
            provider="mcp",
            token_url=endpoints.token_url,
            code="the-code",
            verifier=verifier,
            redirect_uri="https://app.test/cb",
            client_id=client_id,
            client_secret="",
            resource=endpoints.resource,
            http=http,
        )
        assert server.token_forms[0]["code_verifier"] == [verifier]
        assert tokens["access_token"] == "access-1" and not oauth.expiring(tokens)
        assert oauth.expiring({**tokens, "expires_at": time.time() + 30})
        fresh = await oauth.refresh({**tokens, "expires_at": time.time()}, _Settings(), http)
        assert fresh["access_token"] == "access-2" and fresh["refresh_token"] == "refresh-1"
        assert server.token_forms[1]["grant_type"] == ["refresh_token"]


class _Settings:
    ui_url = "https://app.test"
    google_client_id = google_client_secret = ""
    microsoft_client_id = microsoft_client_secret = ""
    slack_client_id = slack_client_secret = ""
    microsoft_tenant = "common"
    egress_allow_private = False


def test_our_providers_ask_for_each_connectors_own_scopes() -> None:
    from runtime.org.marketplace import catalog_connector

    google = catalog_connector("google-calendar")
    assert google is not None and google.connect == "oauth"
    endpoints = oauth.endpoints_for("google", google.scopes, _Settings())  # type: ignore[arg-type]
    link = parse_qs(
        urlparse(
            oauth.authorize_link(
                endpoints, client_id="c", redirect_uri="r", state="s", challenge="x"
            )
        ).query
    )
    assert link["scope"] == ["https://www.googleapis.com/auth/calendar"]
    assert link["access_type"] == ["offline"]
    slack = oauth.endpoints_for("slack", ("chat:write", "search:read"), _Settings())  # type: ignore[arg-type]
    assert "user_scope=chat%3Awrite%2Csearch%3Aread" in oauth.authorize_link(
        slack, client_id="c", redirect_uri="r", state="s", challenge="x"
    )
    teams = oauth.endpoints_for("microsoft", ("Chat.ReadWrite",), _Settings())  # type: ignore[arg-type]
    assert teams.scopes[:2] == ("offline_access", "User.Read")
    assert not oauth.ready("google", _Settings()) and oauth.ready("mcp", _Settings())  # type: ignore[arg-type]


# --- through the API ------------------------------------------------------------------------


class FakeTools:
    """What a connected server lists, for the probe at the end of a sign-in."""

    def __init__(self) -> None:
        self.auths: list[Auth] = []

    def __call__(self, url: str, auth: Auth) -> Any:
        self.auths.append(auth)
        tools = self

        class Session:
            server: ClassVar[dict[str, str]] = {"name": "Tracker"}

            async def __aenter__(self) -> Any:
                if auth.kind == "login" and json.loads(auth.token).get("password") == "wrong":
                    raise MCPError("the mailbox refused the login")
                return self

            async def __aexit__(self, *exc: object) -> None:
                return None

            async def list_tools(self) -> list[dict[str, Any]]:
                return [{"name": "search", "annotations": {"readOnlyHint": True}}]

        del tools
        return Session()


@pytest_asyncio.fixture
async def api(
    settings: Any, uow_factory: Any, organization_id: Any, monkeypatch: pytest.MonkeyPatch
) -> AsyncIterator[tuple[httpx.AsyncClient, FakeAuthServer, FakeTools]]:
    from runtime.runtime.run_service import RunService

    monkeypatch.setenv("RUNTIME_CREDENTIAL_KEYS", "k1:" + base64.b64encode(os.urandom(32)).decode())
    server, tools = FakeAuthServer(), FakeTools()

    def fake_client(_settings: Any) -> httpx.AsyncClient:
        return httpx.AsyncClient(transport=httpx.MockTransport(server))

    monkeypatch.setattr(oauth, "http_client", fake_client)
    monkeypatch.setattr("runtime.gateway.builtin.connectors.http_client", fake_client)
    app = create_app(settings)
    app.state.settings = settings
    app.state.uow = uow_factory
    app.state.service = RunService(uow_factory, settings=settings)
    app.state.mcp_connect = tools
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={ORG_HEADER: str(organization_id)},
    ) as http:
        yield http, server, tools


async def test_connecting_by_signing_in_end_to_end(
    api: tuple[httpx.AsyncClient, FakeAuthServer, FakeTools],
    uow_factory: Any,
    settings: Any,
    organization_id: Any,
) -> None:
    http, _, tools = api
    started = await http.post(
        "/v1/connectors/authorize",
        json={
            "url": "https://mcp.tracker.dev/mcp",
            "title": "Tracker",
            "return_to": "/bots?pane=apps",
        },
    )
    assert started.status_code == 200, started.text
    link = parse_qs(urlparse(started.json()["authorize_url"]).query)
    assert link["redirect_uri"] == [
        f"{settings.ui_url.rstrip('/')}/rt/v1/connectors/oauth/callback"
    ]
    state = link["state"][0]

    # The browser comes back without the organization header — the state carries it.
    back = await http.get(
        "/v1/connectors/oauth/callback",
        params={"code": "c1", "state": state},
        headers={ORG_HEADER: ""},
    )
    assert back.status_code == 303
    assert back.headers["location"] == "/bots?pane=apps&connected=tracker"
    assert tools.auths[-1] == Auth(kind="bearer", token="access-1")
    listed = (await http.get("/v1/connectors")).json()["connectors"]
    (row,) = [c for c in listed if c["name"] == "tracker"]
    assert row["connect"] == "oauth" and row["status"] == "ok" and row["has_token"]

    # A state works once.
    again = await http.get("/v1/connectors/oauth/callback", params={"code": "c1", "state": state})
    assert "connect_error=" in again.headers["location"]
    # A link that tries to send the browser elsewhere is kept in the app.
    evil = await http.post(
        "/v1/connectors/authorize",
        json={"url": "https://mcp.tracker.dev/mcp", "title": "T2", "return_to": "//evil.example"},
    )
    evil_state = parse_qs(urlparse(evil.json()["authorize_url"]).query)["state"][0]
    denied = await http.get(
        "/v1/connectors/oauth/callback", params={"state": evil_state, "error": "access_denied"}
    )
    assert denied.headers["location"].startswith("/?connect_error=T2")

    # A token about to run out is renewed before a call, and the new one kept.
    from runtime.gateway.builtin.connectors import open_secret, seal_secret, usable_auth

    async with uow_factory() as uow:
        stored = await uow.connectors.by_name(organization_id, "tracker")
    assert stored is not None
    tokens = json.loads(open_secret(stored, settings))
    async with uow_factory.transaction() as uow:
        await uow.connectors.update(
            stored.id,
            seal_secret(stored, json.dumps({**tokens, "expires_at": time.time() + 10}), settings),
        )
        stored = await uow.connectors.get(stored.id)
    auth = await usable_auth(stored, settings, uow_factory)
    assert auth == Auth(kind="bearer", token="access-2")
    async with uow_factory() as uow:
        kept = json.loads(open_secret(await uow.connectors.get(stored.id), settings))
    assert kept["access_token"] == "access-2" and not oauth.expiring(kept)


async def test_the_marketplace_says_how_each_app_connects_and_installs_a_mailbox(
    api: tuple[httpx.AsyncClient, FakeAuthServer, FakeTools],
) -> None:
    http, _, tools = api
    market = {
        c["key"]: c for c in (await http.get("/v1/marketplace/connectors")).json()["connectors"]
    }
    assert market["gmail"]["connect"] == "oauth" and market["gmail"]["built_in"]
    assert market["gmail"]["ready"] is False and "Ask your admin" in market["gmail"]["setup"]
    # A person is never shown setting names or the server's own addresses.
    assert "RUNTIME_" not in json.dumps(market) and "localhost" not in json.dumps(market)
    assert market["gmail"]["icon"]["mark"] and market["gmail"]["icon"]["color"] == "#EA4335"
    assert market["slack"]["icon"] == {"mark": None, "color": "#4A154B", "letter": "S"}
    assert market["mail"]["connect"] == "login"
    assert [f["key"] for f in market["mail"]["fields"]][:2] == ["email", "password"]
    assert market["telegram"]["connect"] == "token"

    unready = await http.post("/v1/marketplace/connectors/gmail/authorize", json={})
    assert unready.status_code == 422 and "Ask your admin" in unready.json()["detail"]
    pasted = await http.post("/v1/marketplace/connectors/gmail", json={"token": "x"})
    assert pasted.status_code == 422 and "signing in" in pasted.json()["detail"]

    missing = await http.post(
        "/v1/marketplace/connectors/mail", json={"fields": {"email": "a@zoho.in"}}
    )
    assert missing.status_code == 422 and "App password" in missing.json()["detail"]
    wrong = await http.post(
        "/v1/marketplace/connectors/mail",
        json={"fields": {"email": "a@zoho.in", "password": "wrong"}},
    )
    assert wrong.status_code == 422 and "refused the login" in wrong.json()["detail"]
    made = await http.post(
        "/v1/marketplace/connectors/mail",
        json={"fields": {"email": "a@zoho.in", "password": "app-pw"}},
    )
    assert made.status_code == 201, made.text
    assert made.json()["connect"] == "login" and made.json()["built_in"]
    login = json.loads(tools.auths[-1].token)
    assert tools.auths[-1].kind == "login" and login["imap_host"] == "imap.zoho.in"
    assert "app-pw" not in made.text

    changed = await http.patch(
        f"/v1/connectors/{made.json()['id']}", json={"fields": {"password": "new-pw"}}
    )
    assert changed.status_code == 200, changed.text
    assert json.loads(tools.auths[-1].token)["password"] == "new-pw"
    assert json.loads(tools.auths[-1].token)["email"] == "a@zoho.in"


async def test_a_renewal_without_an_expiry_does_not_renew_on_every_call() -> None:
    def answer(request: httpx.Request) -> httpx.Response:
        return httpx.Response(200, json={"access_token": "new", "token_type": "bearer"})

    tokens = {
        "provider": "mcp",
        "token_url": "https://auth.example/token",
        "client_id": "c",
        "access_token": "old",
        "refresh_token": "r",
        "expires_at": time.time() - 60,
    }
    assert oauth.expiring(tokens)
    async with httpx.AsyncClient(transport=httpx.MockTransport(answer)) as http:
        fresh = await oauth.refresh(tokens, None, http)  # type: ignore[arg-type]
    assert fresh["access_token"] == "new" and fresh["refresh_token"] == "r"
    assert not oauth.expiring(fresh)
    # Nor never again: the renewed token is taken to last the common hour.
    assert fresh["expires_at"] <= time.time() + oauth.ASSUMED_LIFETIME_S
