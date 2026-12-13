"""Members: invitations, sign-in links, sessions, roles, and single sign-on.

The rules are `domain.members`; this is where they meet the database, the identity
provider (`gateway.oidc`) and the credential cipher. Nothing here is reachable without
`RUNTIME_AUTH_MODE=members` except the CLI's `add-owner`, which is how the first owner
gets in.

**Links.** A person joins by an invitation link and signs in again by a sign-in link
(an admin makes one, or the CLI) or through single sign-on. A link is used once, and
only its hash is kept. Joining or signing in makes a session: a random token in an
HttpOnly cookie, stored as a hash, good for `SESSION_TTL`. Suspending a member ends
their sessions and spends their open links at once.

**Single sign-on** is OpenID Connect. The organization is found from the email's domain
(an admin lists the domains), the browser goes to the provider with a one-use `state`,
and comes back with a code; the ID token it is exchanged for must be signed by the
provider, for this client, carry the `nonce` this sign-in made, and vouch for an email
in one of the organization's domains. A person who is not yet a member gets in only if
the admin turned on `auto_join`, and then as a `member`.

**Google and GitHub** are the server's, not an organization's: the operator registers an
app with them (`Settings.google_client_id`, `github_client_id`). Google is OpenID Connect
and goes through the same client and the same claim checks as single sign-on; GitHub is
plain OAuth (`gateway.github_oauth`) and vouches for its verified primary email. Either
signs in whoever is already an active member with that email; someone new joins the bots
organization as a `member` only if `Settings.oauth_join` names them or their domain.

**The phone app** cannot take a cookie from the system browser, and Google refuses to
sign in inside an embedded web view. So the app starts the sign-in with the S256
challenge of a secret it keeps, and the sign-in ends in a one-use handoff code sent back
by its `orgbots://` link; the app trades code and secret for a session.

**The browser that started it.** Every sign-in through a provider is bound to the browser
that started it: the start sets a random value in a short-lived cookie and keeps its
hash with the `state`, and the callback is refused unless the browser brings it back.
Without it, someone could start a sign-in as themselves and send the callback link to
another person, whose browser would end up signed in as them (login CSRF) — or a phone
app sign-in started by someone else would be finished by the victim's click.

**Who may sign in whom.** A sign-in link is its member's session for whoever holds it,
so only the member, or someone who outranks them, may make one (`check_sign_in_link`).
An invitation or link stops working when its maker is suspended or demoted, and is
checked against its maker's standing again when it is used. Single sign-on is set up
by owners only, and signs in an owner or admin only while an active owner is the one
who saved it; each member is bound to the provider account (`iss`, `sub`) that first
signed them in, so a reassigned address does not carry their access with it.
"""

from __future__ import annotations

import base64
import datetime as dt
import hashlib
import re
import secrets
import uuid
from dataclasses import dataclass
from typing import cast

from runtime.domain.members import (
    LINK_TTL,
    OIDC_STATE_TTL,
    SESSION_TTL,
    SIGN_IN_LINK_TTL,
    Member,
    MemberError,
    NotAllowedError,
    Role,
    check_id_claims,
    check_invite,
    check_role_change,
    check_sign_in_link,
    check_suspend,
    clean_email,
    domain_of,
    may_grant,
    may_join,
    new_token,
    token_hash,
)
from runtime.domain.platform import PlanLimitError
from runtime.domain.totp import (
    CHALLENGE_MINUTES,
    LOCK_MINUTES,
    MAX_FAILURES,
    looks_like_recovery_code,
    matching_step,
    new_recovery_codes,
    new_secret,
    otpauth_uri,
    recovery_hash,
)
from runtime.gateway.github_oauth import GitHubOAuth
from runtime.gateway.oidc import OIDCClient, OIDCError, pkce_pair
from runtime.gateway.vault import load_cipher
from runtime.observability.logging import get_logger
from runtime.org.audit import record
from runtime.persistence.repositories.members import (
    LinkRow,
    MemberRow,
    SSORow,
    StateRow,
    TotpRow,
)
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory
from runtime.runtime.platform import PlatformService, provision_organization
from runtime.settings import Settings

log = get_logger("runtime.members")

_SECRET_AAD = b"sso:client-secret"

GOOGLE_ISSUER = "https://accounts.google.com"
PROVIDERS = ("google", "github")
HANDOFF_TTL = dt.timedelta(minutes=5)
_CHALLENGE = re.compile(r"^[A-Za-z0-9_-]{43}$")


def as_member(row: MemberRow) -> Member:
    return Member(
        id=row.id,
        organization_id=row.organization_id,
        email=row.email,
        name=row.name,
        role=cast(Role, row.role),
    )


@dataclass(frozen=True)
class SignedIn:
    member: Member
    token: str
    """The session token, for the cookie. Never stored. Empty while `challenge` waits."""
    return_to: str = "/"
    challenge: str = ""
    """Set instead of `token` when the member signs in in two steps: the sign-in waits
    for their authenticator app's code (`finish_second_step`)."""


@dataclass(frozen=True)
class HandedOff:
    """A sign-in the phone app started: the code goes back to it by its link."""

    code: str


@dataclass(frozen=True)
class LinkInfo:
    link: LinkRow
    organization: str
    joining: bool
    """An invitation for someone not yet a member, rather than a sign-in."""


class MemberService:
    def __init__(
        self,
        uow_factory: UnitOfWorkFactory,
        settings: Settings,
        *,
        oidc: OIDCClient | None = None,
        github: GitHubOAuth | None = None,
    ) -> None:
        self._uow = uow_factory
        self._settings = settings
        self._oidc = oidc or OIDCClient(public_only=settings.edition == "saas")
        # A hosted plan's seats, checked wherever someone becomes a member (inviting
        # checks too, but an invitation is not a seat until it is accepted).
        self._seats = PlatformService(uow_factory, settings)
        self._github = github or GitHubOAuth()

    @property
    def _signup(self) -> bool:
        """Whether anyone may sign up and get an organization of their own."""
        return self._settings.edition == "saas" and self._settings.signup_open

    @property
    def callback_url(self) -> str:
        return self._settings.ui_url.rstrip("/") + "/rt/v1/auth/sso/callback"

    # --- sessions --------------------------------------------------------------------

    async def _session(self, uow: UnitOfWork, member_id: uuid.UUID, user_agent: str) -> str:
        token = new_token()
        await uow.members.add_session(
            uuid.uuid4(),
            member_id,
            token_hash(token),
            expires_at=dt.datetime.now(dt.UTC) + SESSION_TTL,
            user_agent=user_agent,
        )
        return token

    async def member_for(self, token: str) -> Member | None:
        if not token or len(token) > 200:
            return None
        async with self._uow.transaction() as uow:
            row = await uow.members.session_member(token_hash(token))
        return as_member(row) if row else None

    async def sign_out(self, token: str) -> None:
        async with self._uow.transaction() as uow:
            await uow.members.drop_session(token_hash(token))

    async def sign_out_everywhere(self, member: Member) -> None:
        """End every session `member` has — every browser, the phone app — and spend the
        sign-in links and phone handoffs still open for them. For a member who thinks a
        session or a link of theirs got out."""
        async with self._uow.transaction() as uow:
            await uow.members.drop_sessions(member.id)
            await uow.members.drop_handoffs(member.id)
            await uow.members.drop_mfa_challenges(member.id)
            await uow.members.revoke_links_for(member.organization_id, member.email)
            await record(
                uow,
                member.organization_id,
                "member.signed_out_everywhere",
                actor=member,
                target=member.email,
            )
        log.info("member.signed_out_everywhere", member_id=str(member.id))

    # --- links -----------------------------------------------------------------------

    # --- two-step sign-in (`domain.totp`, migration 077) ------------------------------

    async def _signed_in(
        self, uow: UnitOfWork, row: MemberRow, user_agent: str, return_to: str = "/"
    ) -> SignedIn:
        """Where every way of signing in ends: a session — or, for a member who signs in
        in two steps, a sign-in that waits for their authenticator app's code. No door
        (a link, single sign-on, Google, GitHub, the phone app) skips the second step."""
        totp = await uow.members.totp(row.id)
        if totp is not None and totp.enabled_at is not None:
            challenge = new_token()
            await uow.members.add_mfa_challenge(token_hash(challenge), row.id, return_to)
            return SignedIn(
                member=as_member(row), token="", return_to=return_to, challenge=challenge
            )
        token = await self._session(uow, row.id, user_agent)
        return SignedIn(member=as_member(row), token=token, return_to=return_to)

    def _totp_secret(self, member_id: uuid.UUID, totp: TotpRow) -> str:
        return load_cipher(self._settings).decrypt(
            totp.key_id, totp.nonce, totp.ciphertext, aad=_TOTP_AAD + member_id.bytes
        )

    async def _check_code(
        self, uow: UnitOfWork, member_id: uuid.UUID, code: str, *, recovery: bool = True
    ) -> str | None:
        """None if `code` is the member's current authenticator code (or, with
        `recovery`, one of their unused recovery codes), spending it; otherwise why not,
        with the failure counted. Never raises: the caller's transaction must commit
        the count, so a wrong code cannot be retried for free."""
        totp = await uow.members.totp(member_id, lock=True)
        if totp is None:
            return "two-step sign-in isn't set up"
        now = dt.datetime.now(dt.UTC)
        if totp.locked_until is not None and totp.locked_until > now:
            minutes = max(1, int((totp.locked_until - now).total_seconds() // 60) + 1)
            return f"too many wrong codes; try again in {minutes} minutes"
        if len(code) > 64:
            return "that code isn't right"
        if recovery and looks_like_recovery_code(code):
            if await uow.members.spend_recovery_code(member_id, recovery_hash(code)):
                await uow.members.totp_succeeded(member_id)
                return None
        else:
            step = matching_step(
                self._totp_secret(member_id, totp),
                code,
                now=now.timestamp(),
                last_step=totp.last_step,
            )
            if step is not None and await uow.members.spend_totp_step(member_id, step):
                return None
        await uow.members.totp_failed(member_id, limit=MAX_FAILURES, lock_minutes=LOCK_MINUTES)
        return "that code isn't right"

    async def finish_second_step(
        self, challenge: str, code: str, *, user_agent: str = ""
    ) -> SignedIn:
        """The session for a sign-in waiting on its code, given the code — from the
        authenticator app, or one of the member's recovery codes."""
        expired = "this sign-in has expired; start again"
        if not challenge or len(challenge) > 200:
            raise MemberError(expired)
        refused: str | None = None
        async with self._uow.transaction() as uow:
            found = await uow.members.mfa_challenge(
                token_hash(challenge),
                newer_than=dt.datetime.now(dt.UTC) - dt.timedelta(minutes=CHALLENGE_MINUTES),
            )
            if found is None:
                raise MemberError(expired)
            member_id, return_to = found
            row = await uow.members.get(member_id)
            if row is None or row.status != "active":
                raise MemberError("that member can no longer sign in here")
            refused = await self._check_code(uow, member_id, code)
            if refused is None:
                if not await uow.members.drop_mfa_challenge(token_hash(challenge)):
                    # Another request finished this sign-in first: one session each.
                    raise MemberError(expired)
                token = await self._session(uow, row.id, user_agent)
                await record(
                    uow,
                    row.organization_id,
                    "member.second_step",
                    actor=as_member(row),
                    target=row.email,
                    detail={"recovery_code": looks_like_recovery_code(code)},
                )
        if refused is not None:
            log.info("member.second_step_refused", member_id=str(member_id))
            raise MemberError(refused)
        return SignedIn(member=as_member(row), token=token, return_to=return_to)

    async def two_step(self, member: Member) -> dict[str, object]:
        async with self._uow() as uow:
            totp = await uow.members.totp(member.id)
            left = await uow.members.recovery_codes_left(member.id)
        on = totp is not None and totp.enabled_at is not None
        return {"enabled": on, "recovery_codes_left": left if on else 0}

    async def start_two_step(self, member: Member) -> dict[str, str]:
        """A new authenticator secret for `member`, not yet asked for at sign-in: the
        app scans it, then `turn_on_two_step` with a code it shows proves it did."""
        async with self._uow() as uow:
            current = await uow.members.totp(member.id)
        if current is not None and current.enabled_at is not None:
            raise MemberError("two-step sign-in is already on; turn it off first")
        secret = new_secret()
        key_id, nonce, ciphertext = load_cipher(self._settings).encrypt(
            secret, aad=_TOTP_AAD + member.id.bytes
        )
        async with self._uow.transaction() as uow:
            await uow.members.set_totp_secret(member.id, key_id, nonce, ciphertext)
        uri = otpauth_uri(secret, account=member.email, issuer=TOTP_ISSUER)
        return {"secret": secret, "otpauth_uri": uri, "qr_svg": qr_svg(uri)}

    async def turn_on_two_step(self, member: Member, code: str) -> list[str]:
        """Turn it on with a code from the app that scanned the secret; returns the
        recovery codes, shown this once."""
        codes = new_recovery_codes()
        refused: str | None = None
        async with self._uow.transaction() as uow:
            totp = await uow.members.totp(member.id)
            if totp is None:
                raise MemberError("set up two-step sign-in first")
            if totp.enabled_at is not None:
                raise MemberError("two-step sign-in is already on")
            refused = await self._check_code(uow, member.id, code, recovery=False)
            if refused is None:
                await uow.members.enable_totp(member.id)
                await uow.members.replace_recovery_codes(
                    member.id, [recovery_hash(c) for c in codes]
                )
                await record(
                    uow,
                    member.organization_id,
                    "member.two_step_on",
                    actor=member,
                    target=member.email,
                )
        if refused is not None:
            raise MemberError(refused)
        return codes

    async def turn_off_two_step(self, member: Member, code: str) -> None:
        """Off, with a current code (or a recovery code): a session alone is not
        enough, or anyone who got hold of one could take the second step away."""
        refused: str | None = None
        async with self._uow.transaction() as uow:
            totp = await uow.members.totp(member.id)
            if totp is None or totp.enabled_at is None:
                await uow.members.clear_totp(member.id)  # a half-finished setup goes too
                return
            refused = await self._check_code(uow, member.id, code)
            if refused is None:
                await uow.members.clear_totp(member.id)
                await record(
                    uow,
                    member.organization_id,
                    "member.two_step_off",
                    actor=member,
                    target=member.email,
                )
        if refused is not None:
            raise MemberError(refused)

    async def new_recovery_codes(self, member: Member, code: str) -> list[str]:
        codes = new_recovery_codes()
        refused: str | None = None
        async with self._uow.transaction() as uow:
            totp = await uow.members.totp(member.id)
            if totp is None or totp.enabled_at is None:
                raise MemberError("two-step sign-in isn't on")
            refused = await self._check_code(uow, member.id, code, recovery=False)
            if refused is None:
                await uow.members.replace_recovery_codes(
                    member.id, [recovery_hash(c) for c in codes]
                )
                await record(
                    uow,
                    member.organization_id,
                    "member.recovery_codes_renewed",
                    actor=member,
                    target=member.email,
                )
        if refused is not None:
            raise MemberError(refused)
        return codes

    async def reset_two_step(self, actor: Member, member_id: uuid.UUID) -> None:
        """For a member who lost their phone and their recovery codes: an owner or an
        admin who outranks them turns it off, as they could hand them a sign-in link.
        Their sessions end; they sign in again with one step and can set it up anew."""
        if actor.id == member_id:
            raise NotAllowedError("turn off your own two-step sign-in with a code")
        async with self._uow.transaction() as uow:
            row = await uow.members.get(member_id)
            if row is None or row.organization_id != actor.organization_id:
                raise MemberError("no such member")
            check_sign_in_link(actor, row.id, cast(Role, row.role))
            await self._refuse_platform_staff(uow, row.email)
            await uow.members.clear_totp(row.id)
            await uow.members.drop_sessions(row.id)
            await record(
                uow,
                actor.organization_id,
                "member.two_step_reset",
                actor=actor,
                target=row.email,
            )

    async def operator_reset_two_step(self, organization_id: uuid.UUID, email: str) -> None:
        """The CLI's: for an owner locked out of their second step with nobody above."""
        email = clean_email(email)
        async with self._uow.transaction() as uow:
            row = await uow.members.by_email(organization_id, email)
            if row is None:
                raise MemberError(f"{email} is not a member")
            await uow.members.clear_totp(row.id)
            await record(
                uow, organization_id, "member.two_step_reset", actor_label="cli", target=email
            )

    async def operator_prove_email(self, organization_id: uuid.UUID, email: str) -> None:
        """The CLI's: the operator vouches that `email` is its member's own (migration
        076) — for a platform admin on a server that has no Google or GitHub sign-in."""
        email = clean_email(email)
        async with self._uow.transaction() as uow:
            row = await uow.members.by_email(organization_id, email)
            if row is None:
                raise MemberError(f"{email} is not a member")
            await uow.members.mark_email_verified(row.id, domain=True)
            await record(
                uow, organization_id, "member.email_proven", actor_label="cli", target=email
            )

    async def _link(
        self,
        uow: UnitOfWork,
        organization_id: uuid.UUID,
        *,
        kind: str,
        email: str,
        role: Role,
        member_id: uuid.UUID | None,
        made_by: uuid.UUID | None,
    ) -> tuple[LinkRow, str]:
        token = new_token()
        link_id = uuid.uuid4()
        ttl = LINK_TTL if kind == "invite" else SIGN_IN_LINK_TTL
        await uow.members.add_link(
            link_id,
            organization_id,
            kind=kind,
            email=email,
            role=role,
            member_id=member_id,
            made_by=made_by,
            token_hash=token_hash(token),
            expires_at=dt.datetime.now(dt.UTC) + ttl,
        )
        row = await uow.members.link(token_hash(token))
        assert row is not None
        return row, token

    async def add_owner(
        self, organization_id: uuid.UUID, email: str, *, name: str = ""
    ) -> tuple[MemberRow, str]:
        """The CLI's way in: an owner (made, or made an owner) and a sign-in link."""
        email = clean_email(email)
        async with self._uow.transaction() as uow:
            row = await uow.members.by_email(organization_id, email)
            if row is None:
                await uow.members.add(
                    uuid.uuid4(), organization_id, email=email, name=name, role="owner"
                )
            else:
                await uow.members.update(row.id, {"role": "owner", "status": "active"})
            row = await uow.members.by_email(organization_id, email)
            assert row is not None
            # The operator, from the CLI, vouches for the address (migration 076).
            await uow.members.mark_email_verified(row.id)
            _, token = await self._link(
                uow,
                organization_id,
                kind="sign_in",
                email=email,
                role="owner",
                member_id=row.id,
                made_by=None,
            )
            await record(
                uow, organization_id, "member.owner_added", actor_label="cli", target=email
            )
        return row, token

    async def operator_link(self, organization_id: uuid.UUID, email: str) -> tuple[MemberRow, str]:
        """A sign-in link for an existing member, from the CLI — the operator's way back
        in for someone who has lost their session and has no admin to ask."""
        email = clean_email(email)
        async with self._uow.transaction() as uow:
            row = await uow.members.by_email(organization_id, email)
            if row is None:
                raise MemberError(f"{email} is not a member")
            if row.status != "active":
                raise MemberError(f"{email} is suspended")
            _, token = await self._link(
                uow,
                organization_id,
                kind="sign_in",
                email=email,
                role=cast(Role, row.role),
                member_id=row.id,
                made_by=None,
            )
            await record(
                uow, organization_id, "member.sign_in_link", actor_label="cli", target=email
            )
        return row, token

    async def invite(self, actor: Member, email: str, role: Role) -> tuple[LinkRow, str]:
        check_invite(actor, role)
        email = clean_email(email)
        async with self._uow.transaction() as uow:
            existing = await uow.members.by_email(actor.organization_id, email)
            if existing is not None:
                raise MemberError(f"{email} is already a member")
            made = await self._link(
                uow,
                actor.organization_id,
                kind="invite",
                email=email,
                role=role,
                member_id=None,
                made_by=actor.id,
            )
            await record(
                uow,
                actor.organization_id,
                "member.invited",
                actor=actor,
                target=email,
                detail={"role": role},
            )
            return made

    async def sign_in_link(self, actor: Member, member_id: uuid.UUID) -> str:
        if not actor.is_admin and actor.id != member_id:
            raise NotAllowedError("only an owner or an admin can make a sign-in link")
        async with self._uow.transaction() as uow:
            row = await uow.members.get(member_id)
            if row is None or row.organization_id != actor.organization_id:
                raise MemberError("no such member")
            check_sign_in_link(actor, row.id, cast(Role, row.role))
            if actor.id != row.id:
                await self._refuse_platform_staff(uow, row.email)
            if row.status != "active":
                raise MemberError(f"{row.email} is suspended")
            _, token = await self._link(
                uow,
                actor.organization_id,
                kind="sign_in",
                email=row.email,
                role=cast(Role, row.role),
                member_id=row.id,
                made_by=actor.id,
            )
            await record(
                uow, actor.organization_id, "member.sign_in_link", actor=actor, target=row.email
            )
        return token

    async def link_info(self, token: str) -> LinkInfo:
        async with self._uow() as uow:
            link = await uow.members.link(token_hash(token))
            if link is None:
                raise MemberError("this link isn't valid")
            name = await uow.members.organization_name(link.organization_id)
            existing = await uow.members.by_email(link.organization_id, link.email)
        if link.revoked_at is not None:
            raise MemberError("this link was turned off")
        if link.used_at is not None:
            raise MemberError("this link was already used; ask for a new one")
        if link.expires_at <= dt.datetime.now(dt.UTC):
            raise MemberError("this link has expired; ask for a new one")
        return LinkInfo(link=link, organization=name, joining=existing is None)

    async def accept(self, token: str, *, name: str = "", user_agent: str = "") -> SignedIn:
        info = await self.link_info(token)
        link = info.link
        async with self._uow.transaction() as uow:
            row = await uow.members.by_email(link.organization_id, link.email)
            await self._check_maker(uow, link, row)
            if not await uow.members.use_link(link.id):
                raise MemberError("this link was already used; ask for a new one")
            if row is None:
                if link.kind != "invite":
                    raise MemberError("this sign-in link's member no longer exists")
                await self._check_seat(link.organization_id)
                await uow.members.add(
                    uuid.uuid4(),
                    link.organization_id,
                    email=link.email,
                    name=name.strip()[:80],
                    role=link.role,
                )
                row = await uow.members.by_email(link.organization_id, link.email)
                assert row is not None
            elif link.kind == "invite":
                # An invitation makes a member; it is never a way to sign in as one who
                # already joined by another door (single sign-on, Google, SCIM) and may
                # since hold a role the invitation's maker could not hand out.
                raise MemberError(
                    f"{row.email} is already a member here; sign in instead, or ask for a "
                    "sign-in link"
                )
            elif row.status != "active":
                raise MemberError(f"{row.email} is suspended in this organization")
            elif name.strip() and not row.name:
                await uow.members.update(row.id, {"name": name.strip()[:80]})
            row = await uow.members.get(row.id)
            assert row is not None
            signed = await self._signed_in(uow, row, user_agent)
            await record(
                uow,
                link.organization_id,
                "member.joined" if info.joining else "member.signed_in",
                actor=as_member(row),
                target=row.email,
                detail={"via": "link", "role": row.role},
            )
        log.info("member.signed_in", member_id=str(row.id), via=link.kind)
        return signed

    async def _check_maker(self, uow: UnitOfWork, link: LinkRow, row: MemberRow | None) -> None:
        """A link is good only while whoever made it still may: an active member of the
        organization who could make it today. Links from the CLI (`made_by` None) are
        the operator's. Suspending or demoting a maker revokes their links at once; this
        is the second lock, for anything that changed in between."""
        if link.made_by is None:
            return
        maker = await uow.members.get(link.made_by)
        if (
            maker is None
            or maker.organization_id != link.organization_id
            or maker.status != "active"
        ):
            raise MemberError("whoever made this link can no longer hand it out; ask for a new one")
        if link.kind == "invite":
            allowed = may_grant(maker.role, link.role)
        elif row is None:
            return  # the member is gone; `accept` says so
        else:
            try:
                check_sign_in_link(as_member(maker), row.id, cast(Role, row.role))
                if maker.id != row.id:
                    await self._refuse_platform_staff(uow, row.email)
                allowed = True
            except NotAllowedError:
                allowed = False
        if not allowed:
            raise MemberError("whoever made this link can no longer hand it out; ask for a new one")

    async def revoke_invite(self, actor: Member, link_id: uuid.UUID) -> None:
        if not actor.is_admin:
            raise NotAllowedError("only an owner or an admin can revoke invitations")
        async with self._uow.transaction() as uow:
            if not await uow.members.revoke_link(actor.organization_id, link_id):
                raise MemberError("no such open invitation")
            await record(
                uow,
                actor.organization_id,
                "member.invite_revoked",
                actor=actor,
                target=str(link_id),
            )

    async def open_invites(self, actor: Member) -> list[LinkRow]:
        if not actor.is_admin:
            raise NotAllowedError("only an owner or an admin can see invitations")
        async with self._uow() as uow:
            return await uow.members.open_invites(actor.organization_id)

    # --- roles -----------------------------------------------------------------------

    async def members(self, organization_id: uuid.UUID) -> list[MemberRow]:
        async with self._uow() as uow:
            return await uow.members.for_organization(organization_id)

    async def _target(self, uow: UnitOfWork, actor: Member, member_id: uuid.UUID) -> MemberRow:
        row = await uow.members.get(member_id)
        if row is None or row.organization_id != actor.organization_id:
            raise MemberError("no such member")
        return row

    async def set_role(self, actor: Member, member_id: uuid.UUID, role: Role) -> MemberRow:
        async with self._uow.transaction() as uow:
            owners = await uow.members.owners(actor.organization_id, lock=True)
            row = await self._target(uow, actor, member_id)
            check_role_change(actor, cast(Role, row.role), role, owners)
            await uow.members.update(member_id, {"role": role})
            if _RANK[role] < _RANK[cast(Role, row.role)]:
                # What they handed out as an admin or owner is not theirs to hand out now.
                await uow.members.revoke_links_made_by(actor.organization_id, member_id)
            if row.role != role:
                await record(
                    uow,
                    actor.organization_id,
                    "member.role_changed",
                    actor=actor,
                    target=row.email,
                    detail={"from": row.role, "to": role},
                )
            changed = await uow.members.get(member_id)
        assert changed is not None
        return changed

    async def set_active(self, actor: Member, member_id: uuid.UUID, active: bool) -> MemberRow:
        async with self._uow.transaction() as uow:
            row = await self._target(uow, actor, member_id)
            if active:
                if not actor.is_admin:
                    raise NotAllowedError("only an owner or an admin can restore members")
                if row.role == "owner" and actor.role != "owner":
                    raise NotAllowedError("only an owner can restore an owner")
                if row.status != "active":
                    await self._check_seat(actor.organization_id)
                await uow.members.update(member_id, {"status": "active"})
                await record(
                    uow, actor.organization_id, "member.restored", actor=actor, target=row.email
                )
            else:
                owners = await uow.members.owners(actor.organization_id, lock=True)
                row = await self._target(uow, actor, member_id)
                check_suspend(actor, row.id, cast(Role, row.role), owners)
                await uow.members.update(member_id, {"status": "suspended"})
                await uow.members.drop_sessions(member_id)
                await uow.members.drop_handoffs(member_id)
                await uow.members.revoke_links_for(actor.organization_id, row.email)
                await uow.members.revoke_links_made_by(actor.organization_id, member_id)
                await record(
                    uow, actor.organization_id, "member.removed", actor=actor, target=row.email
                )
            changed = await uow.members.get(member_id)
        assert changed is not None
        return changed

    # --- single sign-on ----------------------------------------------------------------

    async def sso(self, organization_id: uuid.UUID) -> SSORow | None:
        async with self._uow() as uow:
            return await uow.members.sso(organization_id)

    async def save_sso(
        self,
        actor: Member,
        *,
        issuer: str,
        client_id: str,
        client_secret: str | None,
        domains: list[str],
        auto_join: bool,
        enabled: bool,
    ) -> SSORow:
        """Check the provider answers as itself, then save. The secret is sealed and never
        returned; `client_secret` None keeps the one saved."""
        # Owners only: whoever chooses the identity provider chooses who it says people
        # are, and an admin's provider must not be able to vouch for an owner.
        if actor.role != "owner":
            raise NotAllowedError("only an owner can set up single sign-on")
        clean = sorted({d.strip().lower().lstrip("@") for d in domains if d.strip()})
        if not clean:
            raise MemberError("list at least one email domain that signs in through it")
        for d in clean:
            if "." not in d or " " in d:
                raise MemberError(f"{d!r} is not an email domain")
        await self._check_sso_domains(actor, clean)
        try:
            provider = await self._oidc.discover(issuer)
        except OIDCError as exc:
            raise MemberError(str(exc)) from exc
        existing = await self.sso(actor.organization_id)
        if client_secret is None and (existing is None or existing.secret_ciphertext is None):
            raise MemberError("the client secret is needed the first time")
        sealed = None
        if client_secret is not None:
            cipher = load_cipher(self._settings)
            sealed = cipher.encrypt(client_secret, aad=_SECRET_AAD + actor.organization_id.bytes)
        async with self._uow.transaction() as uow:
            await uow.members.save_sso(
                actor.organization_id,
                issuer=provider.issuer.rstrip("/"),
                client_id=client_id.strip(),
                secret=sealed,
                domains=clean,
                auto_join=auto_join,
                enabled=enabled,
                saved_by=actor.id,
            )
            await record(
                uow,
                actor.organization_id,
                "sso.saved",
                actor=actor,
                target=provider.issuer,
                detail={
                    "domains": clean,
                    "auto_join": auto_join,
                    "enabled": enabled,
                    "secret_changed": client_secret is not None,
                },
            )
            row = await uow.members.sso(actor.organization_id)
        assert row is not None
        return row

    async def _check_sso_domains(self, actor: Member, domains: list[str]) -> None:
        """May this organization route these domains' sign-ins to its provider?

        A domain belongs to one organization: whoever lists it sends that domain's people
        to their identity provider, which says who they are. So a domain another
        organization already lists is refused. Hosted, where anyone can sign up and own
        an organization, it must also be a company's own (not a public mailbox
        provider's), and an owner here must have signed in with a Google Workspace account
        of that domain, or been vouched for by the operator (migration 078): an address
        alone proves a mailbox, not the company — a stranger cannot claim it."""
        async with self._uow() as uow:
            taken = await uow.members.sso_domains_claimed_elsewhere(actor.organization_id, domains)
            proven = await uow.members.proven_owner_domains(actor.organization_id)
        if taken:
            raise MemberError(
                f"{', '.join(taken)} already signs in through another organization's single sign-on"
            )
        if self._settings.edition != "saas":
            return
        public = [d for d in domains if d in PUBLIC_MAIL_DOMAINS]
        if public:
            raise MemberError(
                f"{', '.join(public)} is a public email service, not your company's domain"
            )
        unproven = [d for d in domains if d not in proven]
        if unproven:
            raise MemberError(
                f"to route {', '.join(unproven)} here, an owner of this organization must "
                "first sign in with Google using a Google Workspace account at that domain "
                "(or ask the operator to vouch for it)"
            )

    async def delete_sso(self, actor: Member) -> None:
        if actor.role != "owner":
            raise NotAllowedError("only an owner can turn off single sign-on")
        async with self._uow.transaction() as uow:
            await uow.members.delete_sso(actor.organization_id)
            await record(uow, actor.organization_id, "sso.removed", actor=actor)

    async def sso_start(self, email: str, *, browser: str, return_to: str = "/") -> str:
        """Where to send the browser to sign `email` in, or `MemberError`. `browser` is
        the value of the sign-in cookie the caller sets in that browser."""
        email = clean_email(email)
        async with self._uow() as uow:
            config = await uow.members.sso_for_domain(domain_of(email))
        if config is None:
            raise MemberError(
                "single sign-on isn't set up for that email's domain; "
                "ask an admin for a sign-in link"
            )
        try:
            provider = await self._oidc.discover(config.issuer)
        except OIDCError as exc:
            raise MemberError(str(exc)) from exc
        state, nonce = secrets.token_urlsafe(24), secrets.token_urlsafe(24)
        verifier, challenge = pkce_pair()
        async with self._uow.transaction() as uow:
            await uow.members.add_state(
                state,
                config.organization_id,
                nonce=nonce,
                verifier=verifier,
                return_to=_local_path(return_to),
                browser_hash=token_hash(browser),
            )
        return self._oidc.authorize_url(
            provider,
            client_id=config.client_id,
            redirect_uri=self.callback_url,
            state=state,
            nonce=nonce,
            challenge=challenge,
            login_hint=email,
        )

    async def sso_finish(
        self, state: str, code: str, *, browser: str, user_agent: str = ""
    ) -> SignedIn:
        async with self._uow.transaction() as uow:
            pending = await uow.members.take_state(state)
        if pending is None or dt.datetime.now(dt.UTC) - pending.created_at > OIDC_STATE_TTL:
            raise MemberError("this sign-in has expired or was already used; start again")
        _check_browser(pending, browser)
        config = await self.sso(pending.organization_id)
        if config is None or not config.enabled or config.secret_ciphertext is None:
            raise MemberError("single sign-on is no longer set up here")
        cipher = load_cipher(self._settings)
        secret = cipher.decrypt(
            config.secret_key_id or "",
            config.secret_nonce or b"",
            config.secret_ciphertext,
            aad=_SECRET_AAD + config.organization_id.bytes,
        )
        try:
            provider = await self._oidc.discover(config.issuer)
            claims = await self._oidc.exchange(
                provider,
                client_id=config.client_id,
                client_secret=secret,
                code=code,
                redirect_uri=self.callback_url,
                verifier=pending.verifier,
            )
        except OIDCError as exc:
            raise MemberError(str(exc)) from exc
        email = check_id_claims(
            claims,
            issuer=provider.issuer,
            client_id=config.client_id,
            nonce=pending.nonce,
            now=dt.datetime.now(dt.UTC),
            verified_required=False,
        )
        if domain_of(email) not in config.domains:
            raise MemberError(f"{email} isn't in a domain that signs in here")
        subject = str(claims.get("sub") or "")
        if not subject:
            raise MemberError("the identity provider did not say which account this is")
        org = config.organization_id
        async with self._uow.transaction() as uow:
            row = await uow.members.by_email(org, email)
            joined = row is None
            if row is not None and row.status == "active":
                await self._check_sso_member(uow, config, row, provider.issuer, subject)
            if row is None:
                if not config.auto_join:
                    raise MemberError(
                        f"{email} isn't a member here yet; ask an admin to invite you"
                    )
                name = str(claims.get("name") or "")[:80]
                await self._check_seat(org)
                await uow.members.add(uuid.uuid4(), org, email=email, name=name, role="member")
                row = await uow.members.by_email(org, email)
                assert row is not None
            elif row.status != "active":
                raise MemberError(f"{email} is suspended in this organization")
            await uow.members.bind_sso(row.id, provider.issuer, subject)
            signed = await self._signed_in(uow, row, user_agent, pending.return_to)
            await record(
                uow,
                org,
                "member.joined" if joined else "member.signed_in",
                actor=as_member(row),
                target=email,
                detail={"via": "sso"},
            )
        log.info("member.signed_in", member_id=str(row.id), via="sso")
        return signed

    async def _refuse_platform_staff(self, uow: UnitOfWork, email: str) -> None:
        """A platform admin or a reseller's staff opens panels over every organization
        (or a reseller's), so nobody in one organization may sign in as them — by a
        link made for them, or by turning off their second step. The operator's CLI
        still can (`members link`, `members reset-two-step`)."""
        email = email.lower()
        admins = {e.strip().lower() for e in self._settings.platform_admins.split(",") if e.strip()}
        if (
            email in admins
            or await uow.platform.is_admin(email)
            or await uow.platform.resellers_of(email)
        ):
            raise NotAllowedError(
                f"{email} runs part of the platform; only they, or the server's operator, "
                "can do this"
            )

    async def _check_seat(self, organization_id: uuid.UUID) -> None:
        try:
            await self._seats.check_member_slot(organization_id)
        except PlanLimitError as exc:
            raise MemberError(str(exc)) from exc

    async def _check_sso_member(
        self, uow: UnitOfWork, config: SSORow, row: MemberRow, issuer: str, subject: str
    ) -> None:
        """May the organization's provider sign in this existing member?

        It must name the account it named the first time (`iss`, `sub`), so an address the
        provider hands to someone new does not hand them the member. And an owner or admin
        is signed in only through a configuration an owner saved and who is still an
        active owner here: anyone who controls the provider controls whom it vouches for,
        and the bar for that is the bar for being an owner. Anything else takes a sign-in
        link — the member's own, or an owner's."""
        bound_issuer, bound_subject = await uow.members.sso_binding(row.id)
        if bound_issuer == issuer and bound_subject is not None and bound_subject != subject:
            raise MemberError(
                f"{row.email} signed in here with a different account at the identity "
                "provider; ask an owner for a sign-in link"
            )
        if row.role in ("owner", "admin"):
            saver = await uow.members.get(config.saved_by) if config.saved_by else None
            if (
                saver is None
                or saver.organization_id != config.organization_id
                or saver.role != "owner"
                or saver.status != "active"
            ):
                raise MemberError(
                    "owners and admins sign in through single sign-on only once an owner "
                    "has saved it; use a sign-in link"
                )

    # --- Google and GitHub -----------------------------------------------------------

    def oauth_providers(self) -> list[str]:
        """The sign-in buttons to show: the providers this server has an app with."""
        return [p for p in PROVIDERS if all(self._client(p))]

    def _client(self, provider: str) -> tuple[str, str]:
        if provider == "google":
            return self._settings.google_client_id, self._settings.google_client_secret
        if provider == "github":
            return self._settings.github_client_id, self._settings.github_client_secret
        return "", ""

    def oauth_callback_url(self, provider: str) -> str:
        return self._settings.ui_url.rstrip("/") + f"/rt/v1/auth/oauth/{provider}/callback"

    async def oauth_start(
        self,
        provider: str,
        *,
        browser: str,
        return_to: str = "/",
        app_challenge: str | None = None,
    ) -> str:
        """Where to send the browser to sign in with `provider`, or `MemberError`.
        `browser` is the value of the sign-in cookie the caller sets in that browser."""
        client_id, secret = self._client(provider)
        if not client_id or not secret:
            raise MemberError(f"signing in with {provider} isn't set up on this server")
        if app_challenge is not None and not _CHALLENGE.match(app_challenge):
            raise MemberError("the app's sign-in challenge is not an S256 challenge")
        org = uuid.UUID(self._settings.bots_organization_id)
        state, nonce = secrets.token_urlsafe(24), secrets.token_urlsafe(24)
        verifier, challenge = pkce_pair()
        async with self._uow.transaction() as uow:
            if self._signup:
                # A hosted runtime has no first owner to wait for: the first person to
                # sign in gets an organization of their own, like everyone after them.
                await uow.platform.create_organization(org, self._settings.bots_organization_name)
            elif not await uow.members.organization_name(org):
                raise MemberError(
                    "nobody has been set up here yet; the operator runs `members add-owner` first"
                )
            await uow.members.add_state(
                state,
                org,
                nonce=nonce,
                verifier=verifier,
                return_to=_local_path(return_to),
                provider=provider,
                app_challenge=app_challenge,
                browser_hash=token_hash(browser),
            )
        redirect_uri = self.oauth_callback_url(provider)
        if provider == "github":
            return self._github.authorize_url(
                client_id=client_id, redirect_uri=redirect_uri, state=state, challenge=challenge
            )
        try:
            google = await self._oidc.discover(GOOGLE_ISSUER)
        except OIDCError as exc:
            raise MemberError(str(exc)) from exc
        return self._oidc.authorize_url(
            google,
            client_id=client_id,
            redirect_uri=redirect_uri,
            state=state,
            nonce=nonce,
            challenge=challenge,
        )

    async def oauth_finish(
        self,
        provider: str,
        state: str,
        code: str,
        *,
        browser: str,
        user_agent: str = "",
        referral: str = "",
        host: str = "",
    ) -> SignedIn | HandedOff:
        """`referral` and `host` are a hosted runtime's: the reseller link code the
        person came by and the address they came to, either of which makes a new
        customer that reseller's (`domain.platform`)."""
        async with self._uow.transaction() as uow:
            pending = await uow.members.take_state(state)
        if (
            pending is None
            or pending.provider != provider
            or dt.datetime.now(dt.UTC) - pending.created_at > OIDC_STATE_TTL
        ):
            raise MemberError("this sign-in has expired or was already used; start again")
        _check_browser(pending, browser)
        hosted_domain: str | None = None
        client_id, secret = self._client(provider)
        if not client_id or not secret:
            raise MemberError(f"signing in with {provider} isn't set up on this server")
        redirect_uri = self.oauth_callback_url(provider)
        try:
            if provider == "github":
                user = await self._github.exchange(
                    client_id=client_id,
                    client_secret=secret,
                    code=code,
                    redirect_uri=redirect_uri,
                    verifier=pending.verifier,
                )
                email, name = clean_email(user.email), user.name
            else:
                google = await self._oidc.discover(GOOGLE_ISSUER)
                claims = await self._oidc.exchange(
                    google,
                    client_id=client_id,
                    client_secret=secret,
                    code=code,
                    redirect_uri=redirect_uri,
                    verifier=pending.verifier,
                )
                email = check_id_claims(
                    claims,
                    issuer=google.issuer,
                    client_id=client_id,
                    nonce=pending.nonce,
                    now=dt.datetime.now(dt.UTC),
                )
                name = str(claims.get("name") or "")[:80]
                hd = claims.get("hd")
                hosted_domain = hd if isinstance(hd, str) else None
        except OIDCError as exc:
            raise MemberError(str(exc)) from exc
        async with self._uow.transaction() as uow:
            row = await self._oauth_member(
                uow,
                pending.organization_id,
                email,
                name,
                provider,
                hosted_domain,
                referral=referral,
                host=host,
            )
            if pending.app_challenge:
                handoff = new_token()
                await uow.members.add_handoff(token_hash(handoff), row.id, pending.app_challenge)
                return HandedOff(code=handoff)
            signed = await self._signed_in(uow, row, user_agent, pending.return_to)
        log.info("member.signed_in", member_id=str(row.id), via=provider)
        return signed

    async def _oauth_member(
        self,
        uow: UnitOfWork,
        org: uuid.UUID,
        email: str,
        name: str,
        provider: str,
        hosted_domain: str | None = None,
        *,
        referral: str = "",
        host: str = "",
    ) -> MemberRow:
        """The member `email` signs in as: theirs here (the bots organization, whose sign-in
        this server's Google and GitHub apps are), else theirs in another organization —
        but only one without its own single sign-on turned on, and only a member who has
        signed in there before and was not provisioned by SCIM
        (`MemberRepository.signed_in_elsewhere`) — else a new member here if `oauth_join`
        lets them in."""
        here = await uow.members.by_email(org, email)
        if here is not None and here.status != "active":
            raise MemberError(f"{email} is suspended in this organization")
        row = here or next(iter(await uow.members.signed_in_elsewhere(email)), None)
        joined = row is None
        if row is None and self._signup:
            # A hosted runtime: a new customer, with an organization of their own.
            reseller = await _signup_reseller(uow, referral, host)
            org = await provision_organization(
                uow,
                email=email,
                name=name,
                reseller_id=reseller,
                source=f"{provider}" + (f":{referral}" if referral else ""),
            )
            await uow.members.add(uuid.uuid4(), org, email=email, name=name, role="owner")
            row = await uow.members.by_email(org, email)
            assert row is not None
            await record(
                uow,
                org,
                "account.signed_up",
                actor=as_member(row),
                target=email,
                detail={"via": provider, "reseller_id": str(reseller or "")},
            )
        if row is None:
            hd = hosted_domain if provider == "google" else None
            if not may_join(email, self._settings.oauth_join, hosted_domain=hd):
                raise MemberError(f"{email} isn't a member here yet; ask an admin to invite you")
            await self._check_seat(org)
            await uow.members.add(uuid.uuid4(), org, email=email, name=name, role="member")
            row = await uow.members.by_email(org, email)
            assert row is not None
        # Google and GitHub report only addresses they verified (`check_id_claims`,
        # `github_oauth`): this member's address is now proven (migration 076). A Google
        # Workspace account of the address's own domain proves the domain too (078).
        domain = email.rsplit("@", 1)[-1].lower()
        await uow.members.mark_email_verified(
            row.id,
            domain=provider == "google" and (hosted_domain or "").lower() == domain,
        )
        await record(
            uow,
            row.organization_id,
            "member.joined" if joined else "member.signed_in",
            actor=as_member(row),
            target=email,
            detail={"via": provider},
        )
        return row

    async def redeem_handoff(self, code: str, verifier: str, *, user_agent: str = "") -> SignedIn:
        """The phone app's session, for the code its link brought and the secret it kept."""
        if not code or len(code) > 200 or not verifier or len(verifier) > 200:
            raise MemberError("this sign-in has expired or was already used; start again")
        async with self._uow.transaction() as uow:
            taken = await uow.members.take_handoff(token_hash(code))
            if taken is None:
                raise MemberError("this sign-in has expired or was already used; start again")
            member_id, challenge, created_at = taken
            digest = hashlib.sha256(verifier.encode()).digest()
            expected = base64.urlsafe_b64encode(digest).rstrip(b"=").decode()
            if not secrets.compare_digest(expected, challenge):
                raise MemberError("this sign-in was started by another app")
            if dt.datetime.now(dt.UTC) - created_at > HANDOFF_TTL:
                raise MemberError("this sign-in has expired; start again")
            row = await uow.members.get(member_id)
            if row is None or row.status != "active":
                raise MemberError("that member can no longer sign in here")
            signed = await self._signed_in(uow, row, user_agent)
        log.info("member.signed_in", member_id=str(row.id), via="app")
        return signed


_RANK: dict[Role, int] = {"member": 0, "admin": 1, "owner": 2}

_TOTP_AAD = b"member-totp:"
TOTP_ISSUER = "Orgbots"
"""The name authenticator apps list the code under."""


def qr_svg(text: str) -> str:
    """`text` as a QR code, an SVG to show on the page: the secret never leaves the
    server for a third-party QR service."""
    import io

    import segno

    out = io.BytesIO()
    # A whole SVG document (its namespace too): an <img> shows it from a data: URL, and
    # the phone app draws it with flutter_svg.
    segno.make(text, error="m").save(out, kind="svg", scale=5, border=2, xmldecl=False)
    return out.getvalue().decode()


# Mailbox providers anyone can sign up with: an address there proves nothing about who
# runs the domain, so a hosted organization's single sign-on cannot claim one.
PUBLIC_MAIL_DOMAINS = frozenset(
    {
        "gmail.com",
        "googlemail.com",
        "outlook.com",
        "hotmail.com",
        "live.com",
        "msn.com",
        "yahoo.com",
        "ymail.com",
        "icloud.com",
        "me.com",
        "mac.com",
        "aol.com",
        "proton.me",
        "protonmail.com",
        "pm.me",
        "gmx.com",
        "gmx.de",
        "gmx.net",
        "yandex.com",
        "yandex.ru",
        "mail.com",
        "zoho.com",
        "zohomail.com",
        "qq.com",
        "163.com",
        "126.com",
        "rediffmail.com",
        "fastmail.com",
        "tutanota.com",
        "hey.com",
    }
)


def _check_browser(pending: StateRow, browser: str) -> None:
    """The callback must come from the browser that started the sign-in: the one holding
    the cookie whose hash the start kept. Compared in constant time."""
    if (
        not browser
        or len(browser) > 200
        or pending.browser_hash is None
        or not secrets.compare_digest(token_hash(browser), pending.browser_hash)
    ):
        raise MemberError("this sign-in was started in another browser; start again from this one")


def _local_path(value: str) -> str:
    """Only a path on this site — never `//elsewhere` or a full URL, which would make the
    sign-in an open redirect."""
    if not value.startswith("/") or value.startswith("//") or "\\" in value:
        return "/"
    return value[:500]


async def _signup_reseller(uow: UnitOfWork, referral: str, host: str) -> uuid.UUID | None:
    """The reseller a sign-up came through — by its link code, else by its domain."""
    found = None
    if referral:
        found = await uow.platform.reseller_by(code=referral.strip().lower()[:40])
    if found is None and host:
        found = await uow.platform.reseller_by(domain=host.split(":", 1)[0].lower()[:253])
    return found.id if found is not None and found.status == "active" else None
