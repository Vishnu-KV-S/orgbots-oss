"""Who an address, a link or a sign-in makes you — across organizations.

An organization's owner chooses the addresses of its members (an invitation, SCIM, its
own single sign-on), and nobody proved any of them. These are the doors that used to
take such an address at its word: a Google sign-in landing in another organization's
member, an old invitation signing in as whoever joined since, and a "Connect with …"
finished by someone other than whoever started it.
"""

# ruff: noqa: F811  the fixtures imported from other test modules are parameters here

from __future__ import annotations

import base64
import os
import uuid
from collections.abc import AsyncIterator
from typing import Any
from urllib.parse import parse_qs, urlparse

import httpx
import pytest
import pytest_asyncio
from sqlalchemy import text

from runtime.gateway import connect_oauth as oauth
from tests.test_bot_members import (  # noqa: F401  fixtures, used by name
    UI,
    Team,
    keys,
    team,
)
from tests.test_bot_oauth import Providers, _error, providers  # noqa: F401
from tests.test_connector_apps import FakeAuthServer, FakeTools

pytestmark = pytest.mark.integration


async def _rival(team: Team, uow_factory: Any) -> tuple[uuid.UUID, httpx.AsyncClient]:
    """Another organization on the same runtime, and its owner's session."""
    from runtime.runtime.bootstrap import Registrar

    rival = uuid.uuid4()
    await Registrar(uow_factory).ensure_organization(rival, "Rival")
    _, token = await team.service.add_owner(rival, "mallory@rival.test", name="Mallory")
    return rival, await team.sign_in(f"{UI}/signin?link={token}")


# --- Google and GitHub land only on a proven address -------------------------------------


async def test_a_google_sign_in_lands_in_another_organization_only_on_a_proven_address(
    team: Team, providers: Providers, uow_factory: Any
) -> None:
    rival, mallory = await _rival(team, uow_factory)
    # Mallory makes a member with someone else's address in her own organization and
    # signs in as it herself: it has been seen, but nobody proved the address.
    made = await mallory.post("/v1/members/invites", json={"email": "victim@corp.test"})
    assert made.status_code == 201, made.text
    fake = await team.sign_in(made.json()["link"], "Victim")
    assert (await fake.get("/v1/auth/me")).json()["member"]["email"] == "victim@corp.test"
    async with uow_factory() as uow:
        seen = await uow.members.by_email(rival, "victim@corp.test")
    assert seen is not None and seen.last_seen_at is not None, "used: it would have counted"

    _, refused = await providers.sign_in("google", "victim@corp.test")
    assert "isn't a member here yet" in _error(refused), "not into Mallory's organization"

    # A member whose address Google once vouched for is still found there.
    async with uow_factory.transaction() as uow:
        row = await uow.members.by_email(rival, "victim@corp.test")
        assert row is not None and row.email_verified_at is None
        await uow.members.mark_email_verified(row.id)
    browser, back = await providers.sign_in("google", "victim@corp.test")
    assert back.status_code == 303 and not back.headers["location"].startswith("/signin"), (
        back.headers["location"]
    )
    me = (await browser.get("/v1/auth/me")).json()["member"]
    assert me["email"] == "victim@corp.test"


async def test_signing_in_with_google_proves_the_address_and_a_new_one_unproves_it(
    team: Team, providers: Providers, uow_factory: Any
) -> None:
    await providers.sign_in("google", "olive@acme.test")
    async with uow_factory() as uow:
        olive = await uow.members.by_email(team.org, "olive@acme.test")
    assert olive is not None and olive.email_verified_at is not None
    async with uow_factory.transaction() as uow:
        await uow.members.update(olive.id, {"email": "olive@new.test"})
        moved = await uow.members.get(olive.id)
    assert moved is not None and moved.email_verified_at is None


async def test_the_same_address_sent_again_keeps_its_proof(
    team: Team, providers: Providers, uow_factory: Any
) -> None:
    """A SCIM sync sends every member's address each time; an unchanged one is no new
    address, and stays proven."""
    await providers.sign_in("google", "olive@acme.test")
    async with uow_factory.transaction() as uow:
        olive = await uow.members.by_email(team.org, "olive@acme.test")
        assert olive is not None
        await uow.members.update(olive.id, {"email": "Olive@Acme.test", "name": "Olive"})
        again = await uow.members.get(olive.id)
    assert again is not None and again.email_verified_at is not None


# --- an invitation makes a member, once ------------------------------------------------------


async def test_an_old_invitation_does_not_sign_in_as_whoever_joined_since(team: Team) -> None:
    made = await team.owner.post("/v1/members/invites", json={"email": "bob@acme.test"})
    assert made.status_code == 201, made.text
    stale = made.json()["link"].rsplit("link=", 1)[1]
    # Bob joins another way (here, the operator makes him an owner) before using it.
    await team.service.add_owner(team.org, "bob@acme.test", name="Bob")
    used = await team.anonymous().post(f"/v1/auth/links/{stale}", json={"name": ""})
    assert used.status_code >= 400
    assert "already a member" in used.text


# --- "Connect with …" finishes for whoever started it ----------------------------------------


@pytest_asyncio.fixture
async def connecting(
    team: Team, monkeypatch: pytest.MonkeyPatch
) -> AsyncIterator[tuple[Team, FakeTools]]:
    monkeypatch.setenv("RUNTIME_CREDENTIAL_KEYS", "k1:" + base64.b64encode(os.urandom(32)).decode())
    server, tools = FakeAuthServer(), FakeTools()

    def fake_client(_settings: Any) -> httpx.AsyncClient:
        return httpx.AsyncClient(transport=httpx.MockTransport(server))

    monkeypatch.setattr(oauth, "http_client", fake_client)
    monkeypatch.setattr("runtime.gateway.builtin.connectors.http_client", fake_client)
    team.app.state.mcp_connect = tools
    yield team, tools


async def _start(client: httpx.AsyncClient, title: str) -> str:
    started = await client.post(
        "/v1/connectors/authorize",
        json={"url": "https://mcp.tracker.dev/mcp", "title": title, "return_to": "/"},
    )
    assert started.status_code == 200, started.text
    return parse_qs(urlparse(started.json()["authorize_url"]).query)["state"][0]


async def test_a_connect_link_sent_to_someone_else_connects_nothing(
    connecting: tuple[Team, FakeTools],
) -> None:
    team, tools = connecting
    bob = await team.invite("bob@acme.test", "Bob")

    # Olive starts; Bob's browser (signed in as Bob) comes back with the code.
    state = await _start(team.owner, "Tracker")
    back = await bob.get("/v1/connectors/oauth/callback", params={"code": "c1", "state": state})
    assert back.status_code == 303
    assert "started+by+someone+else" in back.headers["location"]
    assert not tools.auths, "no token was traded for"

    # The phone app's way: a browser with no session is sent to the app, and only the
    # member who started finishes it.
    state = await _start(team.owner, "Tracker")
    bare = await team.anonymous().get(
        "/v1/connectors/oauth/callback", params={"code": "c2", "state": state}
    )
    assert bare.status_code == 303
    to_app = urlparse(bare.headers["location"])
    assert (to_app.scheme, to_app.netloc) == ("orgbots", "connected")
    answer = {k: v[0] for k, v in parse_qs(to_app.query).items()}
    assert answer == {"state": state, "code": "c2"}
    foreign = await bob.post("/v1/connectors/oauth/finish", json=answer)
    assert foreign.status_code == 403
    again = await team.owner.post("/v1/connectors/oauth/finish", json=answer)
    assert again.status_code == 410, "Bob's try spent it"

    state = await _start(team.owner, "Tracker")
    bare = await team.anonymous().get(
        "/v1/connectors/oauth/callback", params={"code": "c3", "state": state}
    )
    answer = {k: v[0] for k, v in parse_qs(urlparse(bare.headers["location"]).query).items()}
    done = await team.owner.post("/v1/connectors/oauth/finish", json=answer)
    assert done.status_code == 200, done.text
    assert done.json()["connected"] == "tracker"

    # Started in the phone app: back to the app, even in a browser that is signed in
    # (as the starter, or as anyone else) — the app finishes it under its own session.
    started = await team.owner.post(
        "/v1/connectors/authorize",
        json={"url": "https://mcp.tracker.dev/mcp", "title": "Phone", "app": True},
    )
    state = parse_qs(urlparse(started.json()["authorize_url"]).query)["state"][0]
    for browser in (bob, team.owner):
        back = await browser.get(
            "/v1/connectors/oauth/callback", params={"code": "c5", "state": state}
        )
        assert back.headers["location"].startswith("orgbots://connected?"), back.headers
    done = await team.owner.post("/v1/connectors/oauth/finish", json={"state": state, "code": "c5"})
    assert done.status_code == 200, done.text

    # And in the browser that started it, the callback finishes as before.
    state = await _start(team.owner, "Tracker two")
    own = await team.owner.get(
        "/v1/connectors/oauth/callback", params={"code": "c4", "state": state}
    )
    assert own.status_code == 303 and "connected=" in own.headers["location"]


# --- an address on a member row is not a proof ---------------------------------------------


async def test_a_member_row_records_no_proof_by_itself(team: Team, uow_factory: Any) -> None:
    async with uow_factory.transaction() as uow:
        await uow.session.execute(
            text(
                "INSERT INTO members (id, organization_id, email, name, role) "
                "VALUES (:id, :org, 'made@acme.test', '', 'member')"
            ),
            {"id": uuid.uuid4(), "org": team.org},
        )
        row = await uow.members.by_email(team.org, "made@acme.test")
    assert row is not None and row.email_verified_at is None
