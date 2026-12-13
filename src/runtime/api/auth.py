"""Signing in and out — `/v1/auth`, reachable without a session (it is how one starts).

`GET /v1/auth/me` says whether the runtime has members and, if so, who this browser is.
A sign-in link (`/v1/auth/links/{token}`) is read, then spent by a POST that sets the
session cookie. Single sign-on starts with an email (`/sso/start` answers where to send
the browser) and comes back to `/sso/callback`, which sets the cookie and redirects into
the app — or to the sign-in page with the reason it failed.

Google and GitHub (`/oauth/{provider}/start`, `/oauth/{provider}/callback`) are links,
not forms: the browser follows `start` to the provider and comes back to `callback`.
Started by the phone app (`app_challenge`), the callback sends the browser to the app's
`orgbots://signin?handoff=` link instead of setting a cookie, and the app redeems the
code at `/handoff` for a session it keeps itself.

The cookie is HttpOnly (no script reads it), SameSite=Lax (another site's form cannot
post with it) and Secure when the UI is served over https. Its value is never stored;
the database has its hash.

**The browser a sign-in started in.** Every start (`/sso/start`, `/oauth/*/start`) also
sets `aor_signin`, a random value good for ten minutes whose hash is kept with the
sign-in's `state`; the callback is refused without it and clears it. A callback link
someone else started is then useless in another person's browser — it cannot sign them
in as the attacker. The phone app's sign-in starts and ends in the same system browser,
so it is bound the same way.

**Handing off to the app** is a page with a button, not a redirect: one click on a
crafted start link must not silently deliver a code to whatever app answers `orgbots://`.

`/sign-out-everywhere` ends every session the member has, and spends their open sign-in
links and phone handoffs.
"""

from __future__ import annotations

import html
import secrets
from typing import Any
from urllib.parse import quote

from fastapi import APIRouter, HTTPException, Request, Response, status
from fastapi.responses import HTMLResponse, RedirectResponse
from pydantic import BaseModel, Field

from runtime.api.identity import (
    current_member,
    member_service,
    members_mode,
    session_token,
    two_step_missing,
)
from runtime.domain.members import (
    OIDC_STATE_TTL,
    SESSION_COOKIE,
    SESSION_TTL,
    Member,
    MemberError,
    NotAllowedError,
)
from runtime.domain.totp import CHALLENGE_MINUTES
from runtime.gateway.vault import VaultUnavailableError
from runtime.runtime.members import PROVIDERS, HandedOff, SignedIn
from runtime.settings import Settings

router = APIRouter(prefix="/v1/auth", tags=["auth"])

APP_LINK = "orgbots://signin"
SIGN_IN_COOKIE = "aor_signin"
"""The browser a sign-in started in (see the module's docstring). Forwarded by the UI's
proxy alongside the session cookie."""


def _settings(request: Request) -> Settings:
    settings: Settings = request.app.state.settings
    return settings


def _need_members(request: Request) -> None:
    if not members_mode(request):
        raise HTTPException(status_code=404, detail="this runtime has no sign-in")


def member_view(member: Member) -> dict[str, Any]:
    return {
        "id": str(member.id),
        "email": member.email,
        "name": member.name,
        "role": member.role,
        "organization_id": str(member.organization_id),
    }


def _set_cookie(request: Request, response: Response, token: str) -> None:
    response.set_cookie(
        SESSION_COOKIE,
        token,
        max_age=int(SESSION_TTL.total_seconds()),
        httponly=True,
        samesite="lax",
        secure=_settings(request).ui_url.startswith("https://"),
        path="/",
    )


def _start_cookie(request: Request, response: Response) -> str:
    """Set this browser's sign-in cookie and return its value, for the start to keep
    the hash of."""
    value = secrets.token_urlsafe(32)
    response.set_cookie(
        SIGN_IN_COOKIE,
        value,
        max_age=int(OIDC_STATE_TTL.total_seconds()),
        httponly=True,
        samesite="lax",
        secure=_settings(request).ui_url.startswith("https://"),
        path="/",
    )
    return value


def _end_cookie(request: Request, response: Response) -> None:
    response.delete_cookie(
        SIGN_IN_COOKIE,
        path="/",
        httponly=True,
        samesite="lax",
        secure=_settings(request).ui_url.startswith("https://"),
    )


SECOND_STEP_COOKIE = "aor_second_step"
"""A sign-in waiting for its authenticator code (`MemberService.finish_second_step`):
the challenge, HttpOnly, for ten minutes. Forwarded by the UI's proxy."""


def _second_step_cookie(request: Request, response: Response, challenge: str) -> None:
    response.set_cookie(
        SECOND_STEP_COOKIE,
        challenge,
        max_age=CHALLENGE_MINUTES * 60,
        httponly=True,
        samesite="lax",
        secure=_settings(request).ui_url.startswith("https://"),
        path="/",
    )


def _end_second_step_cookie(request: Request, response: Response) -> None:
    response.delete_cookie(
        SECOND_STEP_COOKIE,
        path="/",
        httponly=True,
        samesite="lax",
        secure=_settings(request).ui_url.startswith("https://"),
    )


def _signed_in_redirect(request: Request, signed: SignedIn) -> RedirectResponse:
    """Into the app with a session — or, for a member who signs in in two steps, to the
    sign-in page's code step, the destination kept for after."""
    if signed.challenge:
        redirect = RedirectResponse(
            f"/signin?step=code&return_to={quote(signed.return_to)}", status_code=303
        )
        _second_step_cookie(request, redirect, signed.challenge)
    else:
        redirect = RedirectResponse(signed.return_to, status_code=303)
        _set_cookie(request, redirect, signed.token)
    _end_cookie(request, redirect)
    return redirect


def _browser(request: Request) -> str:
    return request.cookies.get(SIGN_IN_COOKIE, "")


_HANDOFF_CSP = (
    "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; "
    "frame-ancestors 'none'"
)


def _handoff_page(code: str) -> HTMLResponse:
    """The page that hands a sign-in to the phone app: a link the person taps, never a
    redirect. Nothing on it is loaded from anywhere (`default-src 'none'`), and it is
    neither framed nor cached."""
    link = html.escape(f"{APP_LINK}?handoff={quote(code)}", quote=True)
    body = f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="{_HANDOFF_CSP}">
<meta name="referrer" content="no-referrer">
<title>Continue in the Orgbots app</title>
<style>
body{{font:16px/1.5 system-ui,sans-serif;margin:0;padding:48px 16px;text-align:center;
background:#fff;color:#111}}
a{{display:inline-block;margin-top:16px;padding:12px 20px;border-radius:8px;
background:#111;color:#fff;text-decoration:none}}
@media (prefers-color-scheme:dark){{body{{background:#111;color:#eee}}
a{{background:#eee;color:#111}}}}
</style></head>
<body><p>You are signed in. Open the app to finish.</p>
<p>If you did not start signing in to the Orgbots app, close this page.</p>
<a href="{link}">Continue in the Orgbots app</a></body></html>
"""
    return HTMLResponse(
        body,
        headers={
            "content-security-policy": _HANDOFF_CSP,
            "x-frame-options": "DENY",
            "referrer-policy": "no-referrer",
            "cache-control": "no-store",
        },
    )


class AcceptBody(BaseModel):
    name: str = Field(default="", max_length=80)


class HandoffBody(BaseModel):
    code: str = Field(min_length=1, max_length=200)
    verifier: str = Field(min_length=43, max_length=200)


class SSOStartBody(BaseModel):
    email: str = Field(min_length=3, max_length=254)
    return_to: str = Field(default="/", max_length=500)


@router.get("/me")
async def me(request: Request) -> dict[str, Any]:
    if not members_mode(request):
        return {"mode": "none", "member": None}
    try:
        member = await current_member(request)
    except HTTPException:
        member = None
    return {
        "mode": "members",
        "member": member_view(member) if member else None,
        "providers": member_service(request).oauth_providers(),
        # The rest of the app refuses this session until two-step sign-in is on.
        "two_step_required": bool(member and await two_step_missing(request, member)),
    }


@router.get("/links/{token}")
async def link(token: str, request: Request) -> dict[str, Any]:
    _need_members(request)
    try:
        info = await member_service(request).link_info(token)
    except MemberError as exc:
        raise HTTPException(status_code=status.HTTP_410_GONE, detail=str(exc)) from exc
    return {
        "kind": info.link.kind,
        "email": info.link.email,
        "role": info.link.role,
        "organization": info.organization,
        "joining": info.joining,
    }


@router.post("/links/{token}")
async def accept(
    token: str, body: AcceptBody, request: Request, response: Response
) -> dict[str, Any]:
    _need_members(request)
    try:
        signed = await member_service(request).accept(
            token, name=body.name, user_agent=request.headers.get("user-agent", "")
        )
    except MemberError as exc:
        raise HTTPException(status_code=status.HTTP_410_GONE, detail=str(exc)) from exc
    if signed.challenge:
        _second_step_cookie(request, response, signed.challenge)
        return {"member": None, "second_step": True}
    _set_cookie(request, response, signed.token)
    return {"member": member_view(signed.member), "second_step": False}


@router.post("/sso/start")
async def sso_start(body: SSOStartBody, request: Request, response: Response) -> dict[str, Any]:
    _need_members(request)
    browser = _start_cookie(request, response)
    try:
        url = await member_service(request).sso_start(
            body.email, browser=browser, return_to=body.return_to
        )
    except MemberError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    return {"redirect_url": url}


@router.get("/sso/callback")
async def sso_callback(
    request: Request, code: str = "", state: str = "", error: str = ""
) -> RedirectResponse:
    _need_members(request)

    def failed(reason: str) -> RedirectResponse:
        redirect = RedirectResponse(f"/signin?error={quote(reason)}", status_code=303)
        _end_cookie(request, redirect)
        return redirect

    if error:
        said = request.query_params.get("error_description") or error
        return failed(f"the identity provider said: {said[:200]}")
    if not code or not state:
        return failed("the identity provider sent the browser back without a sign-in")
    try:
        signed = await member_service(request).sso_finish(
            state,
            code,
            browser=_browser(request),
            user_agent=request.headers.get("user-agent", ""),
        )
    except MemberError as exc:
        return failed(str(exc))
    return _signed_in_redirect(request, signed)


def _failed(reason: str, request: Request | None = None) -> RedirectResponse:
    redirect = RedirectResponse(f"/signin?error={quote(reason)}", status_code=303)
    if request is not None:
        _end_cookie(request, redirect)
    return redirect


REFERRAL_COOKIE = "aor_ref"
"""The reseller link code a hosted runtime's sign-up came by (`?ref=`), kept for the
length of the sign-in so the callback can make the new customer that reseller's."""


@router.get("/oauth/{provider}/start")
async def oauth_start(
    provider: str,
    request: Request,
    return_to: str = "/",
    app_challenge: str | None = None,
    ref: str = "",
) -> RedirectResponse:
    _need_members(request)
    if provider not in PROVIDERS:
        raise HTTPException(status_code=404, detail=f"no sign-in with {provider!r}")
    redirect = RedirectResponse("/", status_code=303)
    browser = _start_cookie(request, redirect)
    code = ref.strip().lower()[:40]
    if code and code.replace("-", "").isalnum():
        redirect.set_cookie(
            REFERRAL_COOKIE,
            code,
            max_age=int(OIDC_STATE_TTL.total_seconds()),
            httponly=True,
            samesite="lax",
            secure=_settings(request).ui_url.startswith("https://"),
            path="/",
        )
    try:
        url = await member_service(request).oauth_start(
            provider, browser=browser, return_to=return_to, app_challenge=app_challenge
        )
    except MemberError as exc:
        return _failed(str(exc))
    redirect.headers["location"] = url
    return redirect


@router.get("/oauth/{provider}/callback")
async def oauth_callback(
    provider: str, request: Request, code: str = "", state: str = "", error: str = ""
) -> Response:
    _need_members(request)
    if provider not in PROVIDERS:
        raise HTTPException(status_code=404, detail=f"no sign-in with {provider!r}")
    if error:
        said = request.query_params.get("error_description") or error
        return _failed(f"{provider} said: {said[:200]}", request)
    if not code or not state:
        return _failed(f"{provider} sent the browser back without a sign-in", request)
    try:
        signed = await member_service(request).oauth_finish(
            provider,
            state,
            code,
            browser=_browser(request),
            user_agent=request.headers.get("user-agent", ""),
            referral=request.cookies.get(REFERRAL_COOKIE, ""),
            host=request.headers.get("x-forwarded-host") or request.headers.get("host") or "",
        )
    except MemberError as exc:
        return _failed(str(exc), request)
    if isinstance(signed, HandedOff):
        page = _handoff_page(signed.code)
        _end_cookie(request, page)
        return page
    return _signed_in_redirect(request, signed)


@router.post("/handoff")
async def handoff(body: HandoffBody, request: Request) -> dict[str, Any]:
    """The phone app's session. It is returned, not set as a cookie: the app keeps it."""
    _need_members(request)
    try:
        signed = await member_service(request).redeem_handoff(
            body.code, body.verifier, user_agent=request.headers.get("user-agent", "")
        )
    except MemberError as exc:
        raise HTTPException(status_code=status.HTTP_410_GONE, detail=str(exc)) from exc
    if signed.challenge:
        # The app asks for the code and finishes at `/second-step` with this.
        return {"member": None, "session": None, "second_step": signed.challenge}
    return {"member": member_view(signed.member), "session": signed.token}


@router.post("/sign-out")
async def sign_out(request: Request, response: Response) -> dict[str, Any]:
    token = session_token(request)
    if token and members_mode(request):
        await member_service(request).sign_out(token)
    response.delete_cookie(SESSION_COOKIE, path="/")
    return {"signed_out": True}


@router.post("/sign-out-everywhere")
async def sign_out_everywhere(request: Request, response: Response) -> dict[str, Any]:
    """Every session of the signed-in member ends — this browser's, others', the phone
    app's — and their open sign-in links stop working."""
    _need_members(request)
    member = await current_member(request)
    if member is None:
        raise HTTPException(status_code=401, detail="sign in first")
    await member_service(request).sign_out_everywhere(member)
    response.delete_cookie(SESSION_COOKIE, path="/")
    return {"signed_out": True, "everywhere": True}


# --- two-step sign-in -------------------------------------------------------------------


class SecondStepBody(BaseModel):
    code: str = Field(min_length=1, max_length=64)
    challenge: str | None = Field(default=None, max_length=200)
    """The phone app's, from `/handoff`; a browser's comes in its cookie instead."""


class CodeBody(BaseModel):
    code: str = Field(min_length=1, max_length=64)


@router.post("/second-step")
async def second_step(body: SecondStepBody, request: Request, response: Response) -> dict[str, Any]:
    """The code from the authenticator app (or a recovery code), for a sign-in that
    waits on it. A browser gets its session cookie; the phone app gets the session."""
    _need_members(request)
    challenge = body.challenge or request.cookies.get(SECOND_STEP_COOKIE, "")
    try:
        signed = await member_service(request).finish_second_step(
            challenge, body.code, user_agent=request.headers.get("user-agent", "")
        )
    except MemberError as exc:
        expired = "expired" in str(exc) or "no longer" in str(exc)
        if expired and not body.challenge:
            _end_second_step_cookie(request, response)
        raise HTTPException(
            status_code=status.HTTP_410_GONE if expired else status.HTTP_401_UNAUTHORIZED,
            detail=str(exc),
        ) from exc
    if body.challenge:
        return {"member": member_view(signed.member), "session": signed.token}
    _end_second_step_cookie(request, response)
    _set_cookie(request, response, signed.token)
    return {"member": member_view(signed.member), "return_to": _local_return(signed.return_to)}


def _local_return(value: str) -> str:
    return value if value.startswith("/") and not value.startswith("//") else "/"


async def _signed_in_member(request: Request) -> Member:
    _need_members(request)
    member = await current_member(request)
    if member is None:
        raise HTTPException(status_code=401, detail="sign in first")
    return member


def _refused(exc: Exception) -> HTTPException:
    if isinstance(exc, NotAllowedError):
        return HTTPException(status_code=403, detail=str(exc))
    if isinstance(exc, VaultUnavailableError):
        return HTTPException(status_code=503, detail=str(exc).splitlines()[0])
    return HTTPException(status_code=422, detail=str(exc))


@router.get("/two-step")
async def two_step(request: Request) -> dict[str, Any]:
    return await member_service(request).two_step(await _signed_in_member(request))


@router.post("/two-step/setup")
async def two_step_setup(request: Request) -> dict[str, str]:
    """A new secret to scan, as a QR code and as text. Not asked for at sign-in until
    `/two-step/enable` with a code from the app."""
    member = await _signed_in_member(request)
    try:
        return await member_service(request).start_two_step(member)
    except (MemberError, VaultUnavailableError) as exc:
        raise _refused(exc) from exc


@router.post("/two-step/enable")
async def two_step_enable(body: CodeBody, request: Request) -> dict[str, Any]:
    member = await _signed_in_member(request)
    try:
        codes = await member_service(request).turn_on_two_step(member, body.code)
    except (MemberError, VaultUnavailableError) as exc:
        raise _refused(exc) from exc
    return {"enabled": True, "recovery_codes": codes}


@router.post("/two-step/disable")
async def two_step_disable(body: CodeBody, request: Request) -> dict[str, Any]:
    member = await _signed_in_member(request)
    try:
        await member_service(request).turn_off_two_step(member, body.code)
    except (MemberError, VaultUnavailableError) as exc:
        raise _refused(exc) from exc
    return {"enabled": False}


@router.post("/two-step/recovery-codes")
async def two_step_recovery_codes(body: CodeBody, request: Request) -> dict[str, Any]:
    member = await _signed_in_member(request)
    try:
        codes = await member_service(request).new_recovery_codes(member, body.code)
    except (MemberError, VaultUnavailableError) as exc:
        raise _refused(exc) from exc
    return {"recovery_codes": codes}
