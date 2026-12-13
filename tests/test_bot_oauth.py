"""Signing in with Google and GitHub, and handing a sign-in to the phone app.

Runs like `test_bot_members` (whose `team` it uses: Acme, with Olive its owner) with
the server's Google and GitHub apps configured. Both providers are fakes behind one
mock transport: Google signs real RS256 ID tokens (`FakeIdP` at Google's issuer), and
GitHub checks the client secret and the PKCE verifier before it says whose token it is.
"""

# ruff: noqa: F811  the fixtures imported from test_bot_members are parameters here

from __future__ import annotations

import base64
import hashlib
import html
import re
import secrets
import uuid
from collections.abc import AsyncIterator
from typing import Any
from urllib.parse import parse_qs, urlparse

import httpx
import pytest_asyncio

from runtime.domain.members import may_join
from runtime.gateway.github_oauth import GitHubOAuth
from runtime.gateway.oidc import OIDCClient
from runtime.runtime.members import GOOGLE_ISSUER, MemberService
from tests.test_bot_members import (  # noqa: F401  fixtures, used by name
    UI,
    FakeIdP,
    Team,
    keys,
    team,
)


class FakeGoogle(FakeIdP):
    issuer = GOOGLE_ISSUER

    def authorize(self, url: str, *, email: str, name: str = "", **extra: Any) -> tuple[str, str]:
        query = {k: v[0] for k, v in parse_qs(urlparse(url).query).items()}
        assert query["client_id"] == "acme-app"
        assert query["redirect_uri"] == f"{UI}/rt/v1/auth/oauth/google/callback"
        code = uuid.uuid4().hex
        self.codes[code] = {
            "nonce": query["nonce"],
            "challenge": query["code_challenge"],
            "email": email,
            "name": name,
            "sign_with": None,
            "extra": extra,
        }
        return code, query["state"]


class FakeGitHub:
    secret = "gh-s3cret"

    def __init__(self) -> None:
        self.codes: dict[str, dict[str, Any]] = {}
        self.tokens: dict[str, dict[str, Any]] = {}

    def handler(self, request: httpx.Request) -> httpx.Response:
        path = request.url.path
        if path == "/login/oauth/access_token":
            form = {k: v[0] for k, v in parse_qs(request.content.decode()).items()}
            if form.get("client_id") != "gh-app" or form.get("client_secret") != self.secret:
                return httpx.Response(200, json={"error": "incorrect_client_credentials"})
            grant = self.codes.pop(form.get("code", ""), None)
            if grant is None:
                return httpx.Response(200, json={"error": "bad_verification_code"})
            digest = hashlib.sha256(form["code_verifier"].encode()).digest()
            if base64.urlsafe_b64encode(digest).rstrip(b"=").decode() != grant["challenge"]:
                return httpx.Response(200, json={"error": "invalid_grant"})
            token = secrets.token_hex(8)
            self.tokens[token] = grant
            return httpx.Response(200, json={"access_token": token, "token_type": "bearer"})
        grant = self.tokens.get(request.headers.get("authorization", "").removeprefix("Bearer "))
        if grant is None:
            return httpx.Response(401)
        if path == "/user":
            return httpx.Response(200, json={"login": "olive-gh", "name": grant["name"]})
        if path == "/user/emails":
            return httpx.Response(
                200,
                json=[
                    {"email": "old@elsewhere.test", "primary": False, "verified": True},
                    {"email": grant["email"], "primary": True, "verified": grant["verified"]},
                ],
            )
        return httpx.Response(404)

    def authorize(
        self, url: str, *, email: str, name: str = "", verified: bool = True
    ) -> tuple[str, str]:
        query = {k: v[0] for k, v in parse_qs(urlparse(url).query).items()}
        assert query["client_id"] == "gh-app" and query["code_challenge_method"] == "S256"
        assert query["redirect_uri"] == f"{UI}/rt/v1/auth/oauth/github/callback"
        code = uuid.uuid4().hex
        self.codes[code] = {
            "challenge": query["code_challenge"],
            "email": email,
            "name": name,
            "verified": verified,
        }
        return code, query["state"]


class Providers:
    def __init__(self, team: Team) -> None:
        self.team = team
        self.google = FakeGoogle()
        self.github = FakeGitHub()

    def handler(self, request: httpx.Request) -> httpx.Response:
        if request.url.host == "accounts.google.com":
            return self.google.handler(request)
        return self.github.handler(request)

    def configure(self, **settings: Any) -> None:
        team = self.team
        configured = team.settings.model_copy(update=settings)
        transport = httpx.MockTransport(self.handler)
        team.app.state.settings = configured
        team.app.state.members = MemberService(
            team.app.state.uow,
            configured,
            oidc=OIDCClient(transport=transport),
            github=GitHubOAuth(transport=transport),
        )

    async def sign_in(
        self,
        provider: str,
        email: str,
        *,
        browser: httpx.AsyncClient | None = None,
        params: dict[str, str] | None = None,
        **kw: Any,
    ) -> tuple[httpx.AsyncClient, httpx.Response]:
        browser = browser or self.team.anonymous()
        started = await browser.get(f"/v1/auth/oauth/{provider}/start", params=params or {})
        assert started.status_code == 303, started.text
        fake = self.google if provider == "google" else self.github
        code, state = fake.authorize(started.headers["location"], email=email, **kw)
        back = await browser.get(
            f"/v1/auth/oauth/{provider}/callback", params={"code": code, "state": state}
        )
        return browser, back


@pytest_asyncio.fixture
async def providers(team: Team, keys: None) -> AsyncIterator[Providers]:
    p = Providers(team)
    p.configure(
        google_client_id="acme-app",
        google_client_secret=p.google.secret,
        github_client_id="gh-app",
        github_client_secret=p.github.secret,
    )
    yield p


def _handoff_link(page: httpx.Response) -> str:
    found = re.search(r'href="([^"]+)"', page.text)
    assert found, page.text
    return html.unescape(found.group(1))


def _error(back: httpx.Response) -> str:
    assert back.status_code == 303 and back.headers["location"].startswith("/signin?error=")
    return parse_qs(urlparse(back.headers["location"]).query)["error"][0]


def test_who_may_join_uninvited() -> None:
    rule = "boss@gmail.com, @acme.test"
    assert may_join("Boss@Gmail.com", rule) and may_join(
        "new@acme.test", rule, hosted_domain="acme.test"
    )
    assert not may_join("new@acme.test", rule), "a domain rule needs the provider's hd"
    assert not may_join("new@acme.test", rule, hosted_domain="other.test")
    assert not may_join("new@notacme.test", rule, hosted_domain="notacme.test")
    assert not may_join("a@b@acme.test", rule, hosted_domain="acme.test")
    assert not may_join("anyone@acme.test", "") and not may_join("x@y.test", " , ")


async def test_the_buttons_are_the_providers_the_server_has_an_app_with(
    team: Team, providers: Providers
) -> None:
    me = (await team.anonymous().get("/v1/auth/me")).json()
    assert me["providers"] == ["google", "github"]
    providers.configure(google_client_id="", github_client_secret="")
    assert (await team.anonymous().get("/v1/auth/me")).json()["providers"] == []
    off = await team.anonymous().get("/v1/auth/oauth/google/start")
    assert "isn't set up on this server" in _error(off)
    nope = await team.anonymous().get("/v1/auth/oauth/myspace/start")
    assert nope.status_code == 404


async def test_google_signs_in_members_and_lets_in_only_who_the_server_allows(
    team: Team, providers: Providers
) -> None:
    olive, back = await providers.sign_in(
        "google", "olive@acme.test", params={"return_to": "/?bot=x"}
    )
    assert back.status_code == 303 and back.headers["location"] == "/?bot=x"
    me = (await olive.get("/v1/auth/me")).json()["member"]
    assert me["email"] == "olive@acme.test" and me["role"] == "owner"

    _, refused = await providers.sign_in("google", "new@acme.test", name="New")
    assert "isn't a member here yet" in _error(refused)

    providers.configure(
        google_client_id="acme-app",
        google_client_secret=providers.google.secret,
        github_client_id="gh-app",
        github_client_secret=providers.github.secret,
        oauth_join="@acme.test",
    )
    _, consumer = await providers.sign_in("google", "new@acme.test", name="New")
    assert "isn't a member here yet" in _error(consumer), "no hd: not the domain's account"
    _, gh = await providers.sign_in("github", "new@acme.test", name="New")
    assert "isn't a member here yet" in _error(gh), "GitHub never joins by domain"
    new, joined = await providers.sign_in("google", "new@acme.test", name="New", hd="acme.test")
    assert joined.headers["location"] == "/"
    me = (await new.get("/v1/auth/me")).json()["member"]
    assert me == {**me, "email": "new@acme.test", "name": "New", "role": "member"}
    _, other = await providers.sign_in("google", "new@other.test")
    assert "isn't a member here yet" in _error(other)


async def test_github_needs_a_verified_primary_email(team: Team, providers: Providers) -> None:
    _, unverified = await providers.sign_in("github", "olive@acme.test", verified=False)
    assert "no verified primary email" in _error(unverified)
    olive, back = await providers.sign_in(
        "github", "olive@acme.test", params={"return_to": "//evil.example/x"}
    )
    assert back.headers["location"] == "/", "never an open redirect"
    assert (await olive.get("/v1/bots")).status_code == 200


async def test_a_sign_in_is_good_once_and_only_for_its_provider(
    team: Team, providers: Providers
) -> None:
    browser = team.anonymous()
    started = await browser.get("/v1/auth/oauth/google/start")
    code, state = providers.google.authorize(started.headers["location"], email="olive@acme.test")
    wrong = await browser.get(
        "/v1/auth/oauth/github/callback", params={"code": code, "state": state}
    )
    assert "expired or was already used" in _error(wrong)
    replay = await browser.get(
        "/v1/auth/oauth/google/callback", params={"code": code, "state": state}
    )
    assert "expired or was already used" in _error(replay), "the wrong callback spent it"
    denied = await browser.get("/v1/auth/oauth/google/callback", params={"error": "access_denied"})
    assert "google said: access_denied" in _error(denied)


async def test_the_phone_app_gets_its_session_only_with_its_secret(
    team: Team, providers: Providers
) -> None:
    verifier = secrets.token_urlsafe(48)
    digest = hashlib.sha256(verifier.encode()).digest()
    challenge = base64.urlsafe_b64encode(digest).rstrip(b"=").decode()
    bad = await team.anonymous().get(
        "/v1/auth/oauth/google/start", params={"app_challenge": "short"}
    )
    assert "not an S256 challenge" in _error(bad)

    _, back = await providers.sign_in(
        "github", "olive@acme.test", params={"app_challenge": challenge}
    )
    assert back.status_code == 200, "a page to tap through, never a silent redirect"
    assert "default-src 'none'" in back.headers["content-security-policy"]
    link = urlparse(_handoff_link(back))
    assert (link.scheme, link.netloc) == ("orgbots", "signin")
    assert "aor_session" not in back.headers.get("set-cookie", ""), "the app is signed in"
    code = parse_qs(link.query)["handoff"][0]

    app = team.anonymous()
    stolen = await app.post(
        "/v1/auth/handoff", json={"code": code, "verifier": secrets.token_urlsafe(48)}
    )
    assert stolen.status_code == 410 and "another app" in stolen.json()["detail"]

    _, back = await providers.sign_in(
        "github", "olive@acme.test", params={"app_challenge": challenge}
    )
    code = parse_qs(urlparse(_handoff_link(back)).query)["handoff"][0]
    got = await app.post("/v1/auth/handoff", json={"code": code, "verifier": verifier})
    assert got.status_code == 200, got.text
    assert got.json()["member"]["email"] == "olive@acme.test"
    session = got.json()["session"]
    phone = team.anonymous()
    phone.cookies.set("aor_session", session)
    assert (await phone.get("/v1/auth/me")).json()["member"]["email"] == "olive@acme.test"
    again = await app.post("/v1/auth/handoff", json={"code": code, "verifier": verifier})
    assert again.status_code == 410
