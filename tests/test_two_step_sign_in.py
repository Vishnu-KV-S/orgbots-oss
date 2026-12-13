"""Two-step sign-in with an authenticator app (`domain.totp`, migration 077).

A member who turns it on is asked for the app's 6-digit code after every way of signing
in — a link, single sign-on, Google or GitHub, the phone app — and no session exists
until they give it. A code works once; five wrong ones lock the step for a while, across
every sign-in; recovery codes are for a lost phone; turning it off takes a code too.
With `require_two_step_for_admins`, an owner or admin without it reaches nothing but
`/v1/auth` until they turn it on.
"""

# ruff: noqa: F811  the fixtures imported from other test modules are parameters here

from __future__ import annotations

import asyncio
import base64
import hashlib
import secrets
import time

import httpx
import pytest

from runtime.domain.totp import (
    code_at,
    matching_step,
    new_secret,
    otpauth_uri,
    step_of,
)
from tests.test_bot_members import (  # noqa: F401  fixtures, used by name
    Team,
    keys,
    team,
)
from tests.test_bot_oauth import Providers, providers  # noqa: F401

# --- the codes ---------------------------------------------------------------------------


def test_codes_are_rfc_6238s() -> None:
    secret = base64.b32encode(b"12345678901234567890").decode().rstrip("=")
    assert code_at(secret, 59 // 30) == "287082"
    assert code_at(secret, 1111111109 // 30) == "081804"
    assert code_at(secret, 20000000000 // 30) == "353130"


def test_a_code_is_good_near_its_time_and_only_once() -> None:
    secret = new_secret()
    now = time.time()
    step = step_of(now)
    assert matching_step(secret, code_at(secret, step), now=now, last_step=None) == step
    assert matching_step(secret, code_at(secret, step - 1), now=now, last_step=None) == step - 1
    assert matching_step(secret, code_at(secret, step + 2), now=now, last_step=None) is None
    assert matching_step(secret, code_at(secret, step), now=now, last_step=step) is None
    assert matching_step(secret, "abcdef", now=now, last_step=None) is None
    spaced = code_at(secret, step)
    assert matching_step(secret, f"{spaced[:3]} {spaced[3:]}", now=now, last_step=None) == step


def test_the_app_link_names_the_service_and_the_account() -> None:
    uri = otpauth_uri("ABC", account="olive@acme.test", issuer="Orgbots")
    assert uri.startswith("otpauth://totp/Orgbots:olive@acme.test?")
    assert "secret=ABC" in uri and "issuer=Orgbots" in uri


# --- turning it on, and signing in with it -------------------------------------------------


async def _turn_on(client: httpx.AsyncClient) -> tuple[str, list[str]]:
    setup = await client.post("/v1/auth/two-step/setup")
    assert setup.status_code == 200, setup.text
    body = setup.json()
    assert body["qr_svg"].startswith("<svg") and body["otpauth_uri"].startswith("otpauth://")
    secret = body["secret"]
    wrong = await client.post("/v1/auth/two-step/enable", json={"code": "000000"})
    assert wrong.status_code == 422
    on = await client.post(
        "/v1/auth/two-step/enable", json={"code": code_at(secret, step_of(time.time()))}
    )
    assert on.status_code == 200, on.text
    codes = on.json()["recovery_codes"]
    assert len(codes) == 10 and len(set(codes)) == 10
    assert (await client.get("/v1/auth/two-step")).json() == {
        "enabled": True,
        "recovery_codes_left": 10,
    }
    return secret, codes


def _next_code(secret: str, used: set[int]) -> str:
    """A code for a step not used yet: now's, or the next one (still accepted)."""
    step = step_of(time.time())
    while step in used:
        step += 1
    used.add(step)
    return code_at(secret, step)


async def _link_sign_in(team: Team) -> httpx.AsyncClient:
    """Olive's first step: an operator's sign-in link. No session yet."""
    _, token = await team.service.operator_link(team.org, "olive@acme.test")
    browser = team.anonymous()
    first = await browser.post(f"/v1/auth/links/{token}", json={"name": ""})
    assert first.status_code == 200, first.text
    assert first.json() == {"member": None, "second_step": True}
    assert browser.cookies.get("aor_session") is None
    assert (await browser.get("/v1/auth/me")).json()["member"] is None
    return browser


@pytest.mark.integration
async def test_every_sign_in_waits_for_the_code(team: Team, keys: None) -> None:
    secret, codes = await _turn_on(team.owner)
    used = {step_of(time.time())}  # enabling spent now's step

    browser = await _link_sign_in(team)
    wrong = await browser.post("/v1/auth/second-step", json={"code": "123456"})
    assert wrong.status_code == 401
    right = await browser.post("/v1/auth/second-step", json={"code": _next_code(secret, used)})
    assert right.status_code == 200, right.text
    assert right.json()["member"]["email"] == "olive@acme.test"
    assert (await browser.get("/v1/auth/me")).json()["member"]["email"] == "olive@acme.test"
    again = await browser.post("/v1/auth/second-step", json={"code": "123456"})
    assert again.status_code == 410, "the waiting sign-in is spent"

    # A code is spent once: the same one does not finish another sign-in.
    replay_from = await _link_sign_in(team)
    spent = code_at(secret, max(used))
    assert (await replay_from.post("/v1/auth/second-step", json={"code": spent})).status_code == 401

    # A recovery code works, once.
    first = await replay_from.post("/v1/auth/second-step", json={"code": codes[0]})
    assert first.status_code == 200, first.text
    other = await _link_sign_in(team)
    assert (await other.post("/v1/auth/second-step", json={"code": codes[0]})).status_code == 401
    assert (await team.owner.get("/v1/auth/two-step")).json()["recovery_codes_left"] == 9


@pytest.mark.integration
async def test_five_wrong_codes_lock_the_step_across_sign_ins(team: Team, keys: None) -> None:
    secret, _ = await _turn_on(team.owner)
    used = {step_of(time.time())}
    for _ in range(3):
        browser = await _link_sign_in(team)
        assert (
            await browser.post("/v1/auth/second-step", json={"code": "000001"})
        ).status_code == 401
    # A fresh sign-in does not start the count again.
    browser = await _link_sign_in(team)
    for _ in range(2):
        await browser.post("/v1/auth/second-step", json={"code": "000002"})
    locked = await browser.post("/v1/auth/second-step", json={"code": _next_code(secret, used)})
    assert locked.status_code == 401
    assert "too many wrong codes" in locked.json()["detail"]


@pytest.mark.integration
async def test_turning_it_off_takes_a_code(team: Team, keys: None) -> None:
    secret, _ = await _turn_on(team.owner)
    used = {step_of(time.time())}
    refused = await team.owner.post("/v1/auth/two-step/disable", json={"code": "999999"})
    assert refused.status_code == 422
    assert (await team.owner.get("/v1/auth/two-step")).json()["enabled"] is True
    off = await team.owner.post(
        "/v1/auth/two-step/disable", json={"code": _next_code(secret, used)}
    )
    assert off.status_code == 200, off.text
    _, token = await team.service.operator_link(team.org, "olive@acme.test")
    browser = team.anonymous()
    signed = await browser.post(f"/v1/auth/links/{token}", json={"name": ""})
    assert signed.json()["second_step"] is False
    assert browser.cookies.get("aor_session")


@pytest.mark.integration
async def test_google_sends_the_browser_to_the_code_step(
    team: Team, providers: Providers, keys: None
) -> None:
    secret, _ = await _turn_on(team.owner)
    used = {step_of(time.time())}
    browser, back = await providers.sign_in(
        "google", "olive@acme.test", params={"return_to": "/?bot=x"}
    )
    assert back.status_code == 303
    assert back.headers["location"] == "/signin?step=code&return_to=/%3Fbot%3Dx"
    assert browser.cookies.get("aor_session") is None
    done = await browser.post("/v1/auth/second-step", json={"code": _next_code(secret, used)})
    assert done.status_code == 200, done.text
    assert done.json()["return_to"] == "/?bot=x"


@pytest.mark.integration
async def test_the_phone_app_finishes_with_the_challenge_it_was_given(
    team: Team, providers: Providers, keys: None
) -> None:
    secret, _ = await _turn_on(team.owner)
    used = {step_of(time.time())}
    verifier = secrets.token_urlsafe(48)
    challenge = (
        base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    )
    import html
    import re

    _, page = await providers.sign_in(
        "google", "olive@acme.test", params={"app_challenge": challenge}
    )
    link = html.unescape(re.search(r'href="([^"]+)"', page.text).group(1))  # type: ignore[union-attr]
    code = link.rsplit("handoff=", 1)[1]
    app = team.anonymous()
    handed = (await app.post("/v1/auth/handoff", json={"code": code, "verifier": verifier})).json()
    assert handed["session"] is None and handed["second_step"]
    done = await app.post(
        "/v1/auth/second-step",
        json={"code": _next_code(secret, used), "challenge": handed["second_step"]},
    )
    assert done.status_code == 200, done.text
    assert done.json()["session"]


@pytest.mark.integration
async def test_an_admin_resets_a_lost_phone_but_not_an_owners(team: Team, keys: None) -> None:
    await _turn_on(team.owner)
    admin = await team.invite("adam@acme.test", "Adam", role="admin")
    bob = await team.invite("bob@acme.test", "Bob")
    await _turn_on(bob)
    members = (await team.owner.get("/v1/members")).json()["members"]
    ids = {m["email"]: m["id"] for m in members}

    refused = await admin.post(f"/v1/members/{ids['olive@acme.test']}/two-step/reset")
    assert refused.status_code == 403
    reset = await admin.post(f"/v1/members/{ids['bob@acme.test']}/two-step/reset")
    assert reset.status_code == 200, reset.text
    assert (await bob.get("/v1/auth/me")).json()["member"] is None, "his sessions ended"
    mine = await team.owner.post(f"/v1/members/{ids['olive@acme.test']}/two-step/reset")
    assert mine.status_code == 403, "your own takes a code"


@pytest.mark.integration
async def test_codes_tried_at_once_still_lock_after_five(team: Team, keys: None) -> None:
    """Each code is checked with the member's row held, so a burst of guesses sent at
    once is counted one by one: no more than five are ever tried."""
    secret, _ = await _turn_on(team.owner)
    used = {step_of(time.time())}
    browser = await _link_sign_in(team)
    answers = await asyncio.gather(
        *(browser.post("/v1/auth/second-step", json={"code": f"{100000 + i}"}) for i in range(12))
    )
    said = [a.json()["detail"] for a in answers]
    assert sum("too many wrong codes" in d for d in said) >= 12 - 5
    locked = await browser.post("/v1/auth/second-step", json={"code": _next_code(secret, used)})
    assert "too many wrong codes" in locked.json()["detail"]


@pytest.mark.integration
async def test_one_waiting_sign_in_makes_one_session(team: Team, keys: None) -> None:
    """Two good codes sent at once for the same waiting sign-in (the app's, and a
    recovery code) finish it once."""
    secret, codes = await _turn_on(team.owner)
    used = {step_of(time.time())}
    browser = await _link_sign_in(team)
    answers = await asyncio.gather(
        browser.post("/v1/auth/second-step", json={"code": _next_code(secret, used)}),
        browser.post("/v1/auth/second-step", json={"code": codes[0]}),
    )
    assert sorted(a.status_code for a in answers) == [200, 410]


# --- required of owners and admins ----------------------------------------------------------


@pytest.mark.integration
async def test_required_two_step_holds_admins_to_turning_it_on(team: Team, keys: None) -> None:
    admin = await team.invite("adam@acme.test", "Adam", role="admin")
    bob = await team.invite("bob@acme.test", "Bob")
    team.app.state.settings = team.settings.model_copy(update={"require_two_step_for_admins": True})

    for client in (team.owner, admin):
        refused = await client.get("/v1/bots")
        assert refused.status_code == 403 and refused.json()["detail"] == "two_step_required"
        assert (await client.get("/v1/members")).status_code == 403
        me = (await client.get("/v1/auth/me")).json()
        assert me["member"] is not None and me["two_step_required"] is True
        # Nor the desktop, which shows every browser signed in on their computer.
        assert (await client.get("/v1/desktop/vnc.html")).status_code == 403
    # A member's own role reaches only their own bots: not asked.
    assert (await bob.get("/v1/bots")).status_code == 200
    assert (await bob.get("/v1/auth/me")).json()["two_step_required"] is False

    await _turn_on(team.owner)  # /v1/auth stays open, so it can be turned on
    assert (await team.owner.get("/v1/bots")).status_code == 200
    assert (await team.owner.get("/v1/auth/me")).json()["two_step_required"] is False
    assert (await admin.get("/v1/bots")).status_code == 403  # still theirs to do
