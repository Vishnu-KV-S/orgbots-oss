"""Who may sign in whom: sign-in links, single sign-on, SCIM, and the browser a sign-in
started in.

Runs like `test_bot_members` (whose `team` — Acme, with Olive its owner — and fake
identity provider it uses) and `test_bot_oauth` (the server's Google and GitHub). Each
test is one rule that, broken, would let someone sign in as someone they are not.
"""

# ruff: noqa: F811  the fixtures imported from the members tests are parameters here

from __future__ import annotations

import asyncio
import uuid
from typing import Any

import pytest
from sqlalchemy import text

from runtime.domain.members import Member, MemberError, NotAllowedError, check_sign_in_link
from runtime.gateway.oidc import OIDCClient, OIDCError, _check_url
from tests.test_bot_members import (  # noqa: F401  fixtures, used by name
    FakeIdP,
    Team,
    _sso,
    keys,
    sso,
    team,
)
from tests.test_bot_oauth import Providers, _error, providers  # noqa: F401


async def _ids(team: Team) -> dict[str, str]:
    listed = (await team.owner.get("/v1/members")).json()["members"]
    return {m["email"]: m["id"] for m in listed}


# --- H1: a sign-in link is the member's session; only someone who outranks them makes one


def test_only_someone_who_outranks_a_member_makes_their_sign_in_link() -> None:
    org = uuid.uuid4()

    def m(role: str) -> Member:
        return Member(id=uuid.uuid4(), organization_id=org, email="x@y.test", name="", role=role)  # type: ignore[arg-type]

    owner, admin, member = m("owner"), m("admin"), m("member")
    for actor in (owner, admin, member):
        check_sign_in_link(actor, actor.id, actor.role)
    check_sign_in_link(owner, uuid.uuid4(), "admin")
    check_sign_in_link(owner, uuid.uuid4(), "member")
    check_sign_in_link(admin, uuid.uuid4(), "member")
    for actor, role in [
        (owner, "owner"),
        (admin, "owner"),
        (admin, "admin"),
        (member, "member"),
    ]:
        with pytest.raises(NotAllowedError):
            check_sign_in_link(actor, uuid.uuid4(), role)  # type: ignore[arg-type]


async def test_an_admin_cannot_make_a_sign_in_link_for_an_owner_or_another_admin(
    team: Team,
) -> None:
    alice = await team.invite("alice@acme.test", "Alice", role="admin")
    await team.invite("carol@acme.test", "Carol", role="admin")
    await team.invite("bob@acme.test", "Bob")
    ids = await _ids(team)

    for target in ("olive@acme.test", "carol@acme.test"):
        refused = await alice.post(f"/v1/members/{ids[target]}/sign-in-link")
        assert refused.status_code == 403, (target, refused.text)
    assert (await alice.post(f"/v1/members/{ids['bob@acme.test']}/sign-in-link")).status_code == 201
    assert (
        await alice.post(f"/v1/members/{ids['alice@acme.test']}/sign-in-link")
    ).status_code == 201
    owner_for_admin = await team.owner.post(f"/v1/members/{ids['carol@acme.test']}/sign-in-link")
    assert owner_for_admin.status_code == 201
    own = await team.owner.post(f"/v1/members/{ids['olive@acme.test']}/sign-in-link")
    assert own.status_code == 201


# --- M6: what a member handed out stops when they may no longer hand it out


async def test_links_stop_when_their_maker_is_demoted_or_removed(
    team: Team, uow_factory: Any
) -> None:
    alice = await team.invite("alice@acme.test", "Alice", role="admin")
    ids = await _ids(team)
    invite = (await alice.post("/v1/members/invites", json={"email": "d@acme.test"})).json()
    demoted = await team.owner.patch(
        f"/v1/members/{ids['alice@acme.test']}", json={"role": "member"}
    )
    assert demoted.status_code == 200
    token = invite["link"].rsplit("link=", 1)[1]
    gone = await team.anonymous().post(f"/v1/auth/links/{token}", json={})
    assert gone.status_code == 410 and "turned off" in gone.json()["detail"]

    await team.owner.patch(f"/v1/members/{ids['alice@acme.test']}", json={"role": "admin"})
    invite = (await alice.post("/v1/members/invites", json={"email": "e@acme.test"})).json()
    await team.owner.patch(f"/v1/members/{ids['alice@acme.test']}", json={"active": False})
    token = invite["link"].rsplit("link=", 1)[1]
    assert (await team.anonymous().post(f"/v1/auth/links/{token}", json={})).status_code == 410

    # The second lock: a maker who lost the standing some other way (here, behind the
    # service's back) is checked again when the link is used.
    await team.owner.patch(f"/v1/members/{ids['alice@acme.test']}", json={"active": True})
    alice = await team.sign_in(
        (await team.owner.post(f"/v1/members/{ids['alice@acme.test']}/sign-in-link")).json()["link"]
    )
    invite = (await alice.post("/v1/members/invites", json={"email": "f@acme.test"})).json()
    async with uow_factory.transaction() as uow:
        await uow.session.execute(
            text("UPDATE members SET role = 'member' WHERE email = 'alice@acme.test'")
        )
    token = invite["link"].rsplit("link=", 1)[1]
    refused = await team.anonymous().post(f"/v1/auth/links/{token}", json={})
    assert refused.status_code == 410 and "can no longer hand it out" in refused.json()["detail"]


# --- L1: two owners removing each other at once leave one


async def test_two_owners_demoting_each_other_at_once_leave_one(team: Team) -> None:
    await team.invite("pat@acme.test", "Pat", role="owner")
    service = team.service
    rows = {r.email: r for r in await service.members(team.org)}
    olive, pat = rows["olive@acme.test"], rows["pat@acme.test"]

    def as_owner(row: Any) -> Member:
        return Member(id=row.id, organization_id=team.org, email=row.email, name="", role="owner")

    results = await asyncio.gather(
        service.set_role(as_owner(olive), pat.id, "member"),
        service.set_role(as_owner(pat), olive.id, "member"),
        return_exceptions=True,
    )
    failed = [r for r in results if isinstance(r, MemberError)]
    assert len(failed) == 1 and "at least one owner" in str(failed[0]), results
    owners = [r for r in await service.members(team.org) if r.role == "owner"]
    assert len(owners) == 1


# --- L5: signing out everywhere


async def test_signing_out_everywhere_ends_every_session_and_link(team: Team) -> None:
    bob = await team.invite("bob@acme.test", "Bob")
    ids = await _ids(team)
    second = await team.sign_in(
        (await bob.post(f"/v1/members/{ids['bob@acme.test']}/sign-in-link")).json()["link"]
    )
    spare = (await bob.post(f"/v1/members/{ids['bob@acme.test']}/sign-in-link")).json()["link"]
    done = await bob.post("/v1/auth/sign-out-everywhere")
    assert done.status_code == 200 and done.json()["everywhere"] is True
    assert (await bob.get("/v1/bots")).status_code == 401
    assert (await second.get("/v1/bots")).status_code == 401, "every session, not just this one"
    token = spare.rsplit("link=", 1)[1]
    assert (await team.anonymous().post(f"/v1/auth/links/{token}", json={})).status_code == 410
    assert (await team.owner.get("/v1/bots")).status_code == 200, "nobody else's"
    assert (await team.anonymous().post("/v1/auth/sign-out-everywhere")).status_code == 401


# --- H2: single sign-on is an owner's, and binds each member to one provider account


async def test_only_an_owner_sets_up_or_turns_off_single_sign_on(team: Team, sso: FakeIdP) -> None:
    alice = await team.invite("alice@acme.test", "Alice", role="admin")
    body = {
        "issuer": sso.issuer,
        "client_id": "acme-app",
        "client_secret": "attacker",
        "domains": ["acme.test"],
    }
    assert (await alice.put("/v1/members/sso", json=body)).status_code == 403
    assert (await alice.delete("/v1/members/sso")).status_code == 403
    assert (await alice.get("/v1/members/sso")).json()["configured"] is True


async def test_an_owner_signs_in_by_sso_only_through_an_owners_configuration(
    team: Team, sso: FakeIdP, uow_factory: Any
) -> None:
    _, olive = await _sso(team, sso, "olive@acme.test")
    assert olive.headers["location"] == "/", "an owner saved it: owners may use it"

    async with uow_factory.transaction() as uow:
        await uow.session.execute(text("UPDATE sso_configs SET saved_by = NULL"))
    _, refused = await _sso(team, sso, "olive@acme.test")
    assert "only once an owner has saved it" in _error(refused)
    await team.invite("bob@acme.test", "Bob")
    _, bob = await _sso(team, sso, "bob@acme.test")
    assert bob.headers["location"] == "/", "members still sign in through it"


async def test_a_member_is_bound_to_the_provider_account_that_first_signed_them_in(
    team: Team, sso: FakeIdP
) -> None:
    await team.invite("bob@acme.test", "Bob")
    _, first = await _sso(team, sso, "bob@acme.test", sub="bob-account-1")
    assert first.headers["location"] == "/"
    _, again = await _sso(team, sso, "bob@acme.test", sub="bob-account-1")
    assert again.headers["location"] == "/"
    _, reused = await _sso(team, sso, "bob@acme.test", sub="someone-new")
    assert "different account" in _error(reused)


# --- M1: a sign-in finishes only in the browser that started it


async def test_a_single_sign_on_callback_works_only_in_the_browser_that_started_it(
    team: Team, sso: FakeIdP
) -> None:
    attacker = team.anonymous()
    started = await attacker.post("/v1/auth/sso/start", json={"email": "olive@acme.test"})
    cookie = started.headers["set-cookie"]
    assert "aor_signin=" in cookie and "HttpOnly" in cookie and "Max-Age=600" in cookie
    assert "SameSite=lax" in cookie
    code, state = sso.authorize(started.json()["redirect_url"], email="olive@acme.test")
    victim = team.anonymous()
    back = await victim.get("/v1/auth/sso/callback", params={"code": code, "state": state})
    assert "another browser" in _error(back)
    assert "aor_session" not in back.headers.get("set-cookie", "")
    assert (await victim.get("/v1/auth/me")).json()["member"] is None


async def test_a_google_callback_works_only_in_the_browser_that_started_it(
    team: Team, providers: Providers
) -> None:
    attacker = team.anonymous()
    started = await attacker.get("/v1/auth/oauth/google/start")
    assert "aor_signin=" in started.headers["set-cookie"]
    code, state = providers.google.authorize(started.headers["location"], email="olive@acme.test")
    victim = team.anonymous()
    back = await victim.get("/v1/auth/oauth/google/callback", params={"code": code, "state": state})
    assert "another browser" in _error(back)
    assert (await victim.get("/v1/auth/me")).json()["member"] is None

    # The phone app's sign-in is bound the same way: a link to someone else's start
    # gives the victim's click no code to hand over.
    started = await attacker.get("/v1/auth/oauth/github/start", params={"app_challenge": "A" * 43})
    code, state = providers.github.authorize(started.headers["location"], email="olive@acme.test")
    handed = await victim.get(
        "/v1/auth/oauth/github/callback", params={"code": code, "state": state}
    )
    assert "another browser" in _error(handed)

    # The same browser, start to finish, signs in and loses the sign-in cookie.
    browser, ok = await providers.sign_in("google", "olive@acme.test")
    assert ok.headers["location"] == "/"
    cleared = ok.headers["set-cookie"]
    assert "aor_signin=" in cleared and "Max-Age=0" in cleared
    assert (await browser.get("/v1/auth/me")).json()["member"]["email"] == "olive@acme.test"


# --- H3: SCIM provisions members, not owners and admins


async def test_scim_cannot_take_over_an_owner_or_admin(team: Team) -> None:
    alice = await team.invite("alice@acme.test", "Alice", role="admin")
    refused = await alice.post("/v1/admin/scim/token")
    assert refused.status_code == 403, "provisioning is an owner's to set up"
    token = (await team.owner.post("/v1/admin/scim/token")).json()["token"]
    idp = team.anonymous()
    idp.headers["authorization"] = f"Bearer {token}"
    ids = await _ids(team)

    for who in ("olive@acme.test", "alice@acme.test"):
        email = await idp.patch(
            f"/scim/v2/Users/{ids[who]}",
            json={"Operations": [{"op": "replace", "path": "userName", "value": "x@evil.test"}]},
        )
        assert email.status_code == 403, (who, email.text)
        off = await idp.patch(
            f"/scim/v2/Users/{ids[who]}",
            json={"Operations": [{"op": "replace", "path": "active", "value": False}]},
        )
        assert off.status_code == 403, (who, off.text)
    renamed = await idp.patch(
        f"/scim/v2/Users/{ids['alice@acme.test']}",
        json={"Operations": [{"op": "replace", "value": {"displayName": "Alice A"}}]},
    )
    assert renamed.status_code == 200, "a name is still the provider's to keep in step"
    assert (await alice.get("/v1/bots")).status_code == 200

    # An admin suspended in Team is not the provider's to bring back.
    await team.owner.patch(f"/v1/members/{ids['alice@acme.test']}", json={"active": False})
    back = await idp.patch(
        f"/scim/v2/Users/{ids['alice@acme.test']}",
        json={"Operations": [{"op": "replace", "path": "active", "value": True}]},
    )
    assert back.status_code == 403


async def test_a_scim_email_change_ends_the_members_sessions_and_links(team: Team) -> None:
    bob = await team.invite("bob@acme.test", "Bob")
    ids = await _ids(team)
    spare = (await team.owner.post(f"/v1/members/{ids['bob@acme.test']}/sign-in-link")).json()
    token = (await team.owner.post("/v1/admin/scim/token")).json()["token"]
    idp = team.anonymous()
    idp.headers["authorization"] = f"Bearer {token}"
    changed = await idp.patch(
        f"/scim/v2/Users/{ids['bob@acme.test']}",
        json={"Operations": [{"op": "replace", "path": "userName", "value": "rob@acme.test"}]},
    )
    assert changed.status_code == 200 and changed.json()["userName"] == "rob@acme.test"
    assert (await bob.get("/v1/bots")).status_code == 401
    link = spare["link"].rsplit("link=", 1)[1]
    assert (await team.anonymous().post(f"/v1/auth/links/{link}", json={})).status_code == 410


# --- L3: an identity provider over plain HTTP only when the operator says so


def test_a_local_http_issuer_is_refused_unless_allowed(monkeypatch: pytest.MonkeyPatch) -> None:
    with pytest.raises(OIDCError):
        _check_url("http://localhost:8080", "issuer")
    with pytest.raises(OIDCError):
        _check_url("http://idp.test", "issuer", allow_local_http=True)
    assert _check_url("http://localhost:8080", "issuer", allow_local_http=True)
    assert _check_url("https://idp.test", "issuer")
    monkeypatch.delenv("RUNTIME_OIDC_ALLOW_LOCAL_HTTP", raising=False)
    assert OIDCClient()._allow_local_http is False
    monkeypatch.setenv("RUNTIME_OIDC_ALLOW_LOCAL_HTTP", "true")
    assert OIDCClient()._allow_local_http is True
