"""Members, their sessions and sign-in links, and single sign-on. See migration 052."""

from __future__ import annotations

import datetime as dt
import uuid
from dataclasses import dataclass
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession


@dataclass(frozen=True, slots=True)
class MemberRow:
    id: uuid.UUID
    organization_id: uuid.UUID
    email: str
    name: str
    role: str
    status: str
    external_id: str | None
    created_at: dt.datetime
    last_seen_at: dt.datetime | None
    # Set only when Google, GitHub or the operator vouched for the address (migration 076).
    email_verified_at: dt.datetime | None = None
    totp_enabled_at: dt.datetime | None = None
    """When the member turned on two-step sign-in (migration 077), or None."""


@dataclass(frozen=True, slots=True)
class TotpRow:
    """A member's authenticator secret, sealed, and the state of their second step."""

    key_id: str
    nonce: bytes
    ciphertext: bytes
    enabled_at: dt.datetime | None
    last_step: int | None
    failures: int
    locked_until: dt.datetime | None


@dataclass(frozen=True, slots=True)
class LinkRow:
    id: uuid.UUID
    organization_id: uuid.UUID
    kind: str
    email: str
    role: str
    member_id: uuid.UUID | None
    made_by: uuid.UUID | None
    created_at: dt.datetime
    expires_at: dt.datetime
    used_at: dt.datetime | None
    revoked_at: dt.datetime | None


@dataclass(frozen=True, slots=True)
class SSORow:
    organization_id: uuid.UUID
    issuer: str
    client_id: str
    secret_key_id: str | None
    secret_nonce: bytes | None
    secret_ciphertext: bytes | None
    domains: list[str]
    auto_join: bool
    enabled: bool
    updated_at: dt.datetime
    saved_by: uuid.UUID | None = None
    """The member who last saved it — an owner. None for one saved before 061, which
    signs in members but no owner or admin until an owner saves it again."""


@dataclass(frozen=True, slots=True)
class StateRow:
    state: str
    organization_id: uuid.UUID
    nonce: str
    verifier: str
    return_to: str
    created_at: dt.datetime
    provider: str = "sso"
    """`sso` (the organization's own provider), `google` or `github`."""
    app_challenge: str | None = None
    """Set when the phone app started this sign-in: it ends in a handoff, not a cookie."""
    browser_hash: bytes | None = None
    """SHA-256 of the value the start put in the browser's sign-in cookie; the callback
    must come from a browser holding it."""


_MEMBER = (
    "id, organization_id, email, name, role, status, external_id, created_at, last_seen_at, "
    "email_verified_at, totp_enabled_at"
)
_LINK = (
    "id, organization_id, kind, email, role, member_id, made_by, created_at, expires_at, "
    "used_at, revoked_at"
)
_SSO = (
    "organization_id, issuer, client_id, secret_key_id, secret_nonce, secret_ciphertext, "
    "domains, auto_join, enabled, updated_at, saved_by"
)


def _member(row: Any) -> MemberRow:
    return MemberRow(*row)


def _sso(row: Any) -> SSORow:
    return SSORow(
        organization_id=row.organization_id,
        issuer=row.issuer,
        client_id=row.client_id,
        secret_key_id=row.secret_key_id,
        secret_nonce=row.secret_nonce,
        secret_ciphertext=row.secret_ciphertext,
        domains=list(row.domains or []),
        auto_join=bool(row.auto_join),
        enabled=bool(row.enabled),
        updated_at=row.updated_at,
        saved_by=row.saved_by,
    )


class MemberRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    # --- members ---------------------------------------------------------------------

    async def add(
        self,
        member_id: uuid.UUID,
        organization_id: uuid.UUID,
        *,
        email: str,
        name: str,
        role: str,
        external_id: str | None = None,
    ) -> bool:
        """False when the organization already has a member with that email."""
        done = await self._s.execute(
            text(
                """
                INSERT INTO members (id, organization_id, email, name, role, external_id)
                VALUES (:id, :org, :email, :name, :role, :ext)
                ON CONFLICT DO NOTHING
                """
            ),
            {
                "id": member_id,
                "org": organization_id,
                "email": email,
                "name": name,
                "role": role,
                "ext": external_id,
            },
        )
        return bool(getattr(done, "rowcount", 0))

    async def get(self, member_id: uuid.UUID) -> MemberRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_MEMBER} FROM members WHERE id = :id"), {"id": member_id}
            )
        ).first()
        return _member(row) if row else None

    async def by_email(self, organization_id: uuid.UUID, email: str) -> MemberRow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_MEMBER} FROM members "
                    "WHERE organization_id = :org AND lower(email) = lower(:email)"
                ),
                {"org": organization_id, "email": email},
            )
        ).first()
        return _member(row) if row else None

    async def for_organization(self, organization_id: uuid.UUID) -> list[MemberRow]:
        rows = await self._s.execute(
            text(
                f"SELECT {_MEMBER} FROM members WHERE organization_id = :org "
                "ORDER BY status, lower(coalesce(nullif(name, ''), email))"
            ),
            {"org": organization_id},
        )
        return [_member(r) for r in rows]

    async def owners(self, organization_id: uuid.UUID, *, lock: bool = False) -> int:
        """The organization's active owners. `lock` first takes a transaction-scoped
        advisory lock on the organization's roles, so two owners demoting or removing
        each other at once cannot both see the other still there and leave none: the
        second waits for the first to commit and then counts what it left."""
        if lock:
            await self._s.execute(
                text("SELECT pg_advisory_xact_lock(hashtextextended(:key, 0))"),
                {"key": f"member-roles:{organization_id}"},
            )
        count = await self._s.scalar(
            text(
                "SELECT count(*) FROM members WHERE organization_id = :org "
                "AND role = 'owner' AND status = 'active'"
            ),
            {"org": organization_id},
        )
        return int(count or 0)

    async def active_by_email(self, email: str) -> list[MemberRow]:
        """Every organization's active member with this email, oldest first."""
        rows = await self._s.execute(
            text(
                f"SELECT {_MEMBER} FROM members "
                "WHERE lower(email) = lower(:email) AND status = 'active' ORDER BY created_at"
            ),
            {"email": email},
        )
        return [_member(r) for r in rows]

    async def signed_in_elsewhere(self, email: str) -> list[MemberRow]:
        """Active members with this email whom a server-wide Google or GitHub sign-in
        may land in, oldest first: only in an organization without its own single
        sign-on turned on (it wants its people through its provider), and only someone
        who has signed in there before (`last_seen_at`), was not put there by SCIM
        (`external_id`), and whose address Google, GitHub or the operator vouched for
        (`email_verified_at`). An invitation or a sign-in link proves only that someone
        held the link, and the organization's owner chose the address: a member nobody
        ever proved the address of is not a door."""
        rows = await self._s.execute(
            text(
                f"SELECT {_MEMBER} FROM members m "
                "WHERE lower(m.email) = lower(:email) AND m.status = 'active' "
                "AND m.last_seen_at IS NOT NULL AND m.external_id IS NULL "
                "AND m.email_verified_at IS NOT NULL "
                "AND NOT EXISTS (SELECT 1 FROM sso_configs c "
                "WHERE c.organization_id = m.organization_id AND c.enabled) "
                "ORDER BY m.created_at"
            ),
            {"email": email},
        )
        return [_member(r) for r in rows]

    async def sso_binding(self, member_id: uuid.UUID) -> tuple[str | None, str | None]:
        """`(issuer, subject)` of the provider account that signed this member in by
        single sign-on, or `(None, None)`."""
        row = (
            await self._s.execute(
                text("SELECT sso_issuer, sso_subject FROM members WHERE id = :id"),
                {"id": member_id},
            )
        ).first()
        return (row.sso_issuer, row.sso_subject) if row else (None, None)

    async def bind_sso(self, member_id: uuid.UUID, issuer: str, subject: str) -> None:
        await self._s.execute(
            text("UPDATE members SET sso_issuer = :iss, sso_subject = :sub WHERE id = :id"),
            {"iss": issuer, "sub": subject, "id": member_id},
        )

    async def organization_name(self, organization_id: uuid.UUID) -> str:
        name = await self._s.scalar(
            text("SELECT name FROM organizations WHERE id = :id"), {"id": organization_id}
        )
        return str(name or "")

    async def count(self) -> int:
        return int(await self._s.scalar(text("SELECT count(*) FROM members")) or 0)

    async def update(self, member_id: uuid.UUID, fields: dict[str, Any]) -> None:
        unknown = set(fields) - {"name", "role", "status", "email", "external_id"}
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return
        sets = ", ".join(f"{k} = :{k}" for k in fields)
        if "email" in fields:
            # A new address has not been proven by anyone (migrations 076, 078); the
            # same address sent again (a SCIM sync, say) keeps its proof.
            sets += (
                ", email_verified_at = CASE WHEN lower(email) = lower(:email) "
                "THEN email_verified_at ELSE NULL END"
                ", email_domain_proven_at = CASE WHEN lower(email) = lower(:email) "
                "THEN email_domain_proven_at ELSE NULL END"
            )
        await self._s.execute(
            text(f"UPDATE members SET {sets} WHERE id = :id"), {**fields, "id": member_id}
        )

    async def mark_email_verified(self, member_id: uuid.UUID, *, domain: bool = False) -> None:
        """Google, GitHub or the operator vouched for this member's address — and, with
        `domain`, that its domain manages the account (migration 078)."""
        await self._s.execute(
            text(
                "UPDATE members SET email_verified_at = coalesce(email_verified_at, now())"
                + (
                    ", email_domain_proven_at = coalesce(email_domain_proven_at, now())"
                    if domain
                    else ""
                )
                + " WHERE id = :id"
            ),
            {"id": member_id},
        )

    # --- two-step sign-in (migration 077) ---------------------------------------------

    async def totp(self, member_id: uuid.UUID, *, lock: bool = False) -> TotpRow | None:
        """The member's authenticator secret (sealed) and its state, or None if they
        have none — set up or being set up. `lock` holds the member's row until the
        transaction ends, so codes tried at once are checked one after another and the
        lockout counts every one of them."""
        row = (
            await self._s.execute(
                text(
                    "SELECT totp_key_id, totp_nonce, totp_ciphertext, totp_enabled_at, "
                    "totp_last_step, totp_failures, totp_locked_until FROM members "
                    "WHERE id = :id AND totp_ciphertext IS NOT NULL"
                    + (" FOR UPDATE" if lock else "")
                ),
                {"id": member_id},
            )
        ).first()
        if row is None:
            return None
        return TotpRow(
            key_id=row.totp_key_id,
            nonce=bytes(row.totp_nonce),
            ciphertext=bytes(row.totp_ciphertext),
            enabled_at=row.totp_enabled_at,
            last_step=row.totp_last_step,
            failures=int(row.totp_failures or 0),
            locked_until=row.totp_locked_until,
        )

    async def set_totp_secret(
        self, member_id: uuid.UUID, key_id: str, nonce: bytes, ciphertext: bytes
    ) -> None:
        """A secret being set up: not asked for at sign-in until `enable_totp`."""
        await self._s.execute(
            text(
                "UPDATE members SET totp_key_id = :k, totp_nonce = :n, totp_ciphertext = :c, "
                "totp_enabled_at = NULL, totp_last_step = NULL, totp_failures = 0, "
                "totp_locked_until = NULL WHERE id = :id"
            ),
            {"id": member_id, "k": key_id, "n": nonce, "c": ciphertext},
        )

    async def enable_totp(self, member_id: uuid.UUID) -> None:
        await self._s.execute(
            text("UPDATE members SET totp_enabled_at = now() WHERE id = :id"),
            {"id": member_id},
        )

    async def clear_totp(self, member_id: uuid.UUID) -> None:
        """Two-step sign-in off: the secret, its recovery codes and waiting sign-ins go."""
        await self._s.execute(
            text(
                "UPDATE members SET totp_key_id = NULL, totp_nonce = NULL, "
                "totp_ciphertext = NULL, totp_enabled_at = NULL, totp_last_step = NULL, "
                "totp_failures = 0, totp_locked_until = NULL WHERE id = :id"
            ),
            {"id": member_id},
        )
        await self._s.execute(
            text("DELETE FROM member_recovery_codes WHERE member_id = :id"), {"id": member_id}
        )
        await self.drop_mfa_challenges(member_id)

    async def spend_totp_step(self, member_id: uuid.UUID, step: int) -> bool:
        """Mark `step` used — False if it, or a later one, already was (a code works
        once, even when two sign-ins race with it). Clears the failure count."""
        done = await self._s.execute(
            text(
                "UPDATE members SET totp_last_step = :step, totp_failures = 0, "
                "totp_locked_until = NULL WHERE id = :id "
                "AND (totp_last_step IS NULL OR totp_last_step < :step)"
            ),
            {"id": member_id, "step": step},
        )
        return bool(getattr(done, "rowcount", 0))

    async def totp_failed(self, member_id: uuid.UUID, *, limit: int, lock_minutes: int) -> None:
        """One more wrong code; at `limit`, the second step locks for `lock_minutes`."""
        await self._s.execute(
            text(
                "UPDATE members SET "
                "totp_locked_until = CASE WHEN totp_failures + 1 >= :limit "
                "THEN now() + make_interval(mins => :mins) ELSE totp_locked_until END, "
                "totp_failures = CASE WHEN totp_failures + 1 >= :limit THEN 0 "
                "ELSE totp_failures + 1 END WHERE id = :id"
            ),
            {"id": member_id, "limit": limit, "mins": lock_minutes},
        )

    async def totp_succeeded(self, member_id: uuid.UUID) -> None:
        await self._s.execute(
            text("UPDATE members SET totp_failures = 0, totp_locked_until = NULL WHERE id = :id"),
            {"id": member_id},
        )

    async def replace_recovery_codes(self, member_id: uuid.UUID, hashes: list[bytes]) -> None:
        await self._s.execute(
            text("DELETE FROM member_recovery_codes WHERE member_id = :id"), {"id": member_id}
        )
        for digest in hashes:
            await self._s.execute(
                text(
                    "INSERT INTO member_recovery_codes (id, member_id, code_hash) "
                    "VALUES (:rid, :id, :h)"
                ),
                {"rid": uuid.uuid4(), "id": member_id, "h": digest},
            )

    async def spend_recovery_code(self, member_id: uuid.UUID, digest: bytes) -> bool:
        done = await self._s.execute(
            text(
                "UPDATE member_recovery_codes SET used_at = now() WHERE id = ("
                "SELECT id FROM member_recovery_codes WHERE member_id = :id "
                "AND code_hash = :h AND used_at IS NULL LIMIT 1 FOR UPDATE)"
            ),
            {"id": member_id, "h": digest},
        )
        return bool(getattr(done, "rowcount", 0))

    async def recovery_codes_left(self, member_id: uuid.UUID) -> int:
        return int(
            (
                await self._s.execute(
                    text(
                        "SELECT count(*) FROM member_recovery_codes "
                        "WHERE member_id = :id AND used_at IS NULL"
                    ),
                    {"id": member_id},
                )
            ).scalar_one()
        )

    async def add_mfa_challenge(
        self, token_hash: bytes, member_id: uuid.UUID, return_to: str
    ) -> None:
        await self._s.execute(
            text(
                "INSERT INTO member_mfa_challenges (token_hash, member_id, return_to) "
                "VALUES (:t, :m, :r)"
            ),
            {"t": token_hash, "m": member_id, "r": return_to},
        )

    async def mfa_challenge(
        self, token_hash: bytes, *, newer_than: dt.datetime
    ) -> tuple[uuid.UUID, str] | None:
        """The member and destination of a sign-in waiting for its code. Older ones are
        cleared on the way."""
        await self._s.execute(
            text("DELETE FROM member_mfa_challenges WHERE created_at < :cut"),
            {"cut": newer_than},
        )
        row = (
            await self._s.execute(
                text(
                    "SELECT member_id, return_to FROM member_mfa_challenges WHERE token_hash = :t"
                ),
                {"t": token_hash},
            )
        ).first()
        return (row.member_id, row.return_to) if row else None

    async def drop_mfa_challenge(self, token_hash: bytes) -> bool:
        done = await self._s.execute(
            text("DELETE FROM member_mfa_challenges WHERE token_hash = :t"), {"t": token_hash}
        )
        return bool(getattr(done, "rowcount", 0))

    async def drop_mfa_challenges(self, member_id: uuid.UUID) -> None:
        await self._s.execute(
            text("DELETE FROM member_mfa_challenges WHERE member_id = :m"), {"m": member_id}
        )

    # --- sessions ----------------------------------------------------------------------

    async def add_session(
        self,
        session_id: uuid.UUID,
        member_id: uuid.UUID,
        token_hash: bytes,
        *,
        expires_at: dt.datetime,
        user_agent: str,
    ) -> None:
        await self._s.execute(
            text(
                """
                INSERT INTO member_sessions (id, member_id, token_hash, expires_at, user_agent)
                VALUES (:id, :member, :hash, :expires, :ua)
                """
            ),
            {
                "id": session_id,
                "member": member_id,
                "hash": token_hash,
                "expires": expires_at,
                "ua": user_agent[:300],
            },
        )

    async def session_member(self, token_hash: bytes) -> MemberRow | None:
        """The active member a live session belongs to, and touch both."""
        row = (
            await self._s.execute(
                text(
                    f"""
                    UPDATE member_sessions s SET last_used_at = now()
                      FROM members m
                     WHERE s.token_hash = :hash AND s.expires_at > now()
                       AND m.id = s.member_id AND m.status = 'active'
                    RETURNING {", ".join("m." + c.strip() for c in _MEMBER.split(","))}
                    """
                ),
                {"hash": token_hash},
            )
        ).first()
        if row is None:
            return None
        await self._s.execute(
            text(
                "UPDATE members SET last_seen_at = now() WHERE id = :id "
                "AND (last_seen_at IS NULL OR last_seen_at < now() - interval '5 minutes')"
            ),
            {"id": row.id},
        )
        return _member(row)

    async def drop_session(self, token_hash: bytes) -> None:
        await self._s.execute(
            text("DELETE FROM member_sessions WHERE token_hash = :hash"), {"hash": token_hash}
        )

    async def drop_sessions(self, member_id: uuid.UUID) -> None:
        await self._s.execute(
            text("DELETE FROM member_sessions WHERE member_id = :m"), {"m": member_id}
        )

    async def drop_handoffs(self, member_id: uuid.UUID) -> None:
        """Phone-app sign-ins handed off but not yet redeemed."""
        await self._s.execute(
            text("DELETE FROM auth_handoffs WHERE member_id = :m"), {"m": member_id}
        )

    # --- sign-in links -------------------------------------------------------------------

    async def add_link(
        self,
        link_id: uuid.UUID,
        organization_id: uuid.UUID,
        *,
        kind: str,
        email: str,
        role: str,
        member_id: uuid.UUID | None,
        made_by: uuid.UUID | None,
        token_hash: bytes,
        expires_at: dt.datetime,
    ) -> None:
        await self._s.execute(
            text(
                """
                INSERT INTO member_links (id, organization_id, kind, email, role, member_id,
                                          made_by, token_hash, expires_at)
                VALUES (:id, :org, :kind, :email, :role, :member, :by, :hash, :expires)
                """
            ),
            {
                "id": link_id,
                "org": organization_id,
                "kind": kind,
                "email": email,
                "role": role,
                "member": member_id,
                "by": made_by,
                "hash": token_hash,
                "expires": expires_at,
            },
        )

    async def link(self, token_hash: bytes) -> LinkRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_LINK} FROM member_links WHERE token_hash = :hash"),
                {"hash": token_hash},
            )
        ).first()
        return LinkRow(*row) if row else None

    async def use_link(self, link_id: uuid.UUID) -> bool:
        """Spend a link. False when it was already used, revoked, or has expired."""
        done = await self._s.execute(
            text(
                "UPDATE member_links SET used_at = now() WHERE id = :id AND used_at IS NULL "
                "AND revoked_at IS NULL AND expires_at > now()"
            ),
            {"id": link_id},
        )
        return bool(getattr(done, "rowcount", 0))

    async def open_invites(self, organization_id: uuid.UUID) -> list[LinkRow]:
        rows = await self._s.execute(
            text(
                f"SELECT {_LINK} FROM member_links WHERE organization_id = :org "
                "AND kind = 'invite' AND used_at IS NULL AND revoked_at IS NULL "
                "AND expires_at > now() ORDER BY created_at DESC"
            ),
            {"org": organization_id},
        )
        return [LinkRow(*r) for r in rows]

    async def revoke_link(self, organization_id: uuid.UUID, link_id: uuid.UUID) -> bool:
        done = await self._s.execute(
            text(
                "UPDATE member_links SET revoked_at = now() WHERE id = :id "
                "AND organization_id = :org AND used_at IS NULL AND revoked_at IS NULL"
            ),
            {"id": link_id, "org": organization_id},
        )
        return bool(getattr(done, "rowcount", 0))

    async def revoke_links_made_by(self, organization_id: uuid.UUID, member_id: uuid.UUID) -> int:
        """Spend every open link `member_id` made: what they handed out stops working when
        they no longer may hand it out."""
        done = await self._s.execute(
            text(
                "UPDATE member_links SET revoked_at = now() WHERE organization_id = :org "
                "AND made_by = :by AND used_at IS NULL AND revoked_at IS NULL"
            ),
            {"org": organization_id, "by": member_id},
        )
        return int(getattr(done, "rowcount", 0) or 0)

    async def revoke_links_for(self, organization_id: uuid.UUID, email: str) -> None:
        await self._s.execute(
            text(
                "UPDATE member_links SET revoked_at = now() WHERE organization_id = :org "
                "AND lower(email) = lower(:email) AND used_at IS NULL AND revoked_at IS NULL"
            ),
            {"org": organization_id, "email": email},
        )

    # --- single sign-on ------------------------------------------------------------------

    async def sso(self, organization_id: uuid.UUID) -> SSORow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_SSO} FROM sso_configs WHERE organization_id = :org"),
                {"org": organization_id},
            )
        ).first()
        return _sso(row) if row else None

    async def sso_for_domain(self, domain: str) -> SSORow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_SSO} FROM sso_configs WHERE enabled "
                    "AND lower(:domain) = ANY(domains) ORDER BY updated_at DESC LIMIT 1"
                ),
                {"domain": domain},
            )
        ).first()
        return _sso(row) if row else None

    async def sso_domains_claimed_elsewhere(
        self, organization_id: uuid.UUID, domains: list[str]
    ) -> list[str]:
        """Which of `domains` another organization's single sign-on already lists."""
        rows = await self._s.execute(
            text(
                "SELECT DISTINCT d FROM sso_configs c, unnest(c.domains) d "
                "WHERE c.organization_id <> :org AND d = ANY(CAST(:domains AS text[]))"
            ),
            {"org": organization_id, "domains": domains},
        )
        return sorted(str(r[0]) for r in rows)

    async def proven_owner_domains(self, organization_id: uuid.UUID) -> set[str]:
        """The email domains of this organization's active owners whose domain Google (a
        Workspace account of that domain) or the operator vouched for (migration 078)."""
        rows = await self._s.execute(
            text(
                "SELECT DISTINCT lower(split_part(email, '@', 2)) FROM members "
                "WHERE organization_id = :org AND role = 'owner' AND status = 'active' "
                "AND email_domain_proven_at IS NOT NULL"
            ),
            {"org": organization_id},
        )
        return {str(r[0]) for r in rows}

    async def save_sso(
        self,
        organization_id: uuid.UUID,
        *,
        issuer: str,
        client_id: str,
        secret: tuple[str, bytes, bytes] | None,
        domains: list[str],
        auto_join: bool,
        enabled: bool,
        saved_by: uuid.UUID | None = None,
    ) -> None:
        """`secret` None keeps the one already saved."""
        key_id, nonce, ciphertext = secret or (None, None, None)
        await self._s.execute(
            text(
                """
                INSERT INTO sso_configs (organization_id, issuer, client_id, secret_key_id,
                                         secret_nonce, secret_ciphertext, domains, auto_join,
                                         enabled, saved_by)
                VALUES (:org, :issuer, :client, :kid, :nonce, :ct, :domains, :auto, :enabled,
                        :saved_by)
                ON CONFLICT (organization_id) DO UPDATE SET
                    issuer = EXCLUDED.issuer, client_id = EXCLUDED.client_id,
                    secret_key_id = COALESCE(EXCLUDED.secret_key_id, sso_configs.secret_key_id),
                    secret_nonce = COALESCE(EXCLUDED.secret_nonce, sso_configs.secret_nonce),
                    secret_ciphertext = COALESCE(EXCLUDED.secret_ciphertext,
                                                 sso_configs.secret_ciphertext),
                    domains = EXCLUDED.domains, auto_join = EXCLUDED.auto_join,
                    enabled = EXCLUDED.enabled, saved_by = EXCLUDED.saved_by,
                    updated_at = now()
                """
            ),
            {
                "org": organization_id,
                "issuer": issuer,
                "client": client_id,
                "kid": key_id,
                "nonce": nonce,
                "ct": ciphertext,
                "domains": domains,
                "auto": auto_join,
                "enabled": enabled,
                "saved_by": saved_by,
            },
        )

    async def delete_sso(self, organization_id: uuid.UUID) -> None:
        await self._s.execute(
            text("DELETE FROM sso_configs WHERE organization_id = :org"), {"org": organization_id}
        )

    async def add_state(
        self,
        state: str,
        organization_id: uuid.UUID,
        *,
        nonce: str,
        verifier: str,
        return_to: str,
        provider: str = "sso",
        app_challenge: str | None = None,
        browser_hash: bytes | None = None,
    ) -> None:
        await self._s.execute(
            text(
                """
                INSERT INTO oidc_states
                    (state, organization_id, nonce, verifier, return_to, provider, app_challenge,
                     browser_hash)
                VALUES (:state, :org, :nonce, :verifier, :return_to, :provider, :app_challenge,
                        :browser_hash)
                """
            ),
            {
                "state": state,
                "org": organization_id,
                "nonce": nonce,
                "verifier": verifier,
                "return_to": return_to,
                "provider": provider,
                "app_challenge": app_challenge,
                "browser_hash": browser_hash,
            },
        )
        # Sign-ins nobody finished.
        await self._s.execute(
            text("DELETE FROM oidc_states WHERE created_at < now() - interval '1 hour'")
        )

    async def take_state(self, state: str) -> StateRow | None:
        """A sign-in in flight, removed as it is read: a state is good once."""
        row = (
            await self._s.execute(
                text(
                    "DELETE FROM oidc_states WHERE state = :state RETURNING state, "
                    "organization_id, nonce, verifier, return_to, created_at, provider, "
                    "app_challenge, browser_hash"
                ),
                {"state": state},
            )
        ).first()
        return StateRow(*row) if row else None

    # --- handing a sign-in to the phone app ---------------------------------------------

    async def add_handoff(self, code_hash: bytes, member_id: uuid.UUID, challenge: str) -> None:
        await self._s.execute(
            text(
                "INSERT INTO auth_handoffs (code_hash, member_id, challenge) "
                "VALUES (:code, :member, :challenge)"
            ),
            {"code": code_hash, "member": member_id, "challenge": challenge},
        )
        await self._s.execute(
            text("DELETE FROM auth_handoffs WHERE created_at < now() - interval '1 hour'")
        )

    async def take_handoff(self, code_hash: bytes) -> tuple[uuid.UUID, str, dt.datetime] | None:
        """`(member_id, challenge, created_at)`, removed as it is read: a code is good once."""
        row = (
            await self._s.execute(
                text(
                    "DELETE FROM auth_handoffs WHERE code_hash = :code "
                    "RETURNING member_id, challenge, created_at"
                ),
                {"code": code_hash},
            )
        ).first()
        return (row.member_id, row.challenge, row.created_at) if row else None
