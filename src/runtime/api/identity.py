"""Who is calling — the signed-in member, when the runtime has members.

`current_member` is None with `RUNTIME_AUTH_MODE=none`: one person, no sign-in, as the
runtime always was. With `members` it is the member whose session cookie came with the
request, or a 401. `authenticate` is the dependency every bot-surface router is mounted
with (`api.app`), so no route there is reachable without a session — a route that
forgets to ask is still behind it. `require_admin` guards the operator console.

With `require_two_step_for_admins`, an owner's or admin's session reaches nothing but
`/v1/auth` — where two-step sign-in is turned on — until they have turned it on
(`TWO_STEP_REQUIRED`, which the app answers by showing just that).
"""

from __future__ import annotations

import time

from fastapi import HTTPException, Request, status

from runtime.domain.members import SESSION_COOKIE, Member
from runtime.gateway.quota import PlanQuota
from runtime.runtime.members import MemberService
from runtime.runtime.platform import BillingService, PlatformService
from runtime.settings import Settings

SUSPENSION_TTL = 15.0
TWO_STEP_TTL = 15.0
TWO_STEP_REQUIRED = "two_step_required"
"""The detail of the 403 an owner or admin gets without two-step sign-in, when the
runtime requires it: the app shows the two-step setup in its place."""
AUTH_PREFIX = "/v1/auth/"


def members_mode(request: Request) -> bool:
    settings: Settings = request.app.state.settings
    return settings.auth_mode == "members"


def member_service(request: Request) -> MemberService:
    service = getattr(request.app.state, "members", None)
    if service is None:
        service = MemberService(request.app.state.uow, request.app.state.settings)
        request.app.state.members = service
    return service


def session_token(request: Request) -> str:
    return request.cookies.get(SESSION_COOKIE, "")


async def current_member(request: Request) -> Member | None:
    if not members_mode(request):
        return None
    cached = getattr(request.state, "member", None)
    if isinstance(cached, Member):
        return cached
    member = await member_service(request).member_for(session_token(request))
    if member is None:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="sign in first")
    if not request.url.path.startswith(AUTH_PREFIX) and await two_step_missing(request, member):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=TWO_STEP_REQUIRED)
    request.state.member = member
    return member


async def two_step_missing(request: Request, member: Member) -> bool:
    """Whether the runtime requires two-step sign-in of `member` and they have not
    turned it on. Only an answer of "on" is kept (for `TWO_STEP_TTL`), so turning it
    on takes effect at once; turning it off, within that."""
    settings: Settings = request.app.state.settings
    if not (settings.require_two_step_for_admins and member.is_admin):
        return False
    cache: dict[object, float] = getattr(request.app.state, "two_step_on", None) or {}
    request.app.state.two_step_on = cache
    now = time.monotonic()
    if cache.get(member.id, 0.0) > now:
        return False
    if (await member_service(request).two_step(member)).get("enabled"):
        cache[member.id] = now + TWO_STEP_TTL
        return False
    return True


def platform_service(request: Request) -> PlatformService:
    service = getattr(request.app.state, "platform", None)
    if service is None:
        settings: Settings = request.app.state.settings
        quota = PlanQuota(request.app.state.uow) if settings.edition == "saas" else None
        service = PlatformService(request.app.state.uow, settings, quota=quota)
        request.app.state.platform = service
    return service


def billing_service(request: Request) -> BillingService:
    service = getattr(request.app.state, "billing", None)
    if service is None:
        service = BillingService(
            request.app.state.uow, request.app.state.settings, platform=platform_service(request)
        )
        request.app.state.billing = service
    return service


async def suspended_reason(request: Request, organization_id: object) -> str | None:
    """Why the organization is suspended, or None. Cached for a few seconds per process,
    so a suspension takes hold within `SUSPENSION_TTL` everywhere."""
    cache: dict[str, tuple[float, str | None]] = (
        getattr(request.app.state, "suspensions", None) or {}
    )
    request.app.state.suspensions = cache
    key = str(organization_id)
    hit = cache.get(key)
    now = time.monotonic()
    if hit is not None and hit[0] > now:
        return hit[1]
    try:
        account = await platform_service(request).status(organization_id)  # type: ignore[arg-type]
    except Exception:
        account = None
    reason = (
        (account.suspended_reason or "no reason given")
        if account and account.status == "suspended"
        else None
    )
    cache[key] = (now + SUSPENSION_TTL, reason)
    return reason


async def authenticate_any(request: Request) -> None:
    """Signed in — suspended or not. For the routes a suspended organization still
    needs: signing out, its billing, and the platform and reseller panels."""
    await current_member(request)


async def authenticate(request: Request) -> None:
    member = await current_member(request)
    settings: Settings = request.app.state.settings
    if member is not None and settings.edition == "saas":
        reason = await suspended_reason(request, member.organization_id)
        if reason is not None:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"this workspace is suspended: {reason}. Contact support to restore it.",
            )


async def runs_the_platform(request: Request) -> bool:
    """May the caller touch what every organization shares at once — the computer
    (its desktop shows every bot's signed-in browser), the runtime-wide spec files?

    Self-hosted, the organizations are one operator's, and each route's own role check
    decides. Hosted (`edition=saas`), anyone who signs up owns an organization, so an
    owner or admin there is a customer, not the operator: only the platform's admins.
    """
    settings: Settings = request.app.state.settings
    if settings.edition != "saas":
        return True
    member = await current_member(request)
    return (await platform_service(request).access(member)).platform_admin


async def require_admin(request: Request) -> None:
    member = await current_member(request)
    if member is not None and not member.is_admin:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="the operator console is for owners and admins",
        )
