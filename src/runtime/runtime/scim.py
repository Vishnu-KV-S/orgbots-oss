"""SCIM 2.0 provisioning — an identity provider keeping an organization's members in step.

An admin makes a token (`EnterpriseService.new_scim_token`) and gives the provider it
and the base URL. The provider then creates members when people are assigned the app,
updates their names and emails, and deactivates them when they leave or are unassigned
— which here suspends the member: their sessions end and their links stop working at
once, and their name stays on what they said (a member is never deleted). Reactivating
restores them. A provisioned member joins as a `member`; roles stay the admins' to give.

**Owners and admins are not the provider's.** SCIM may rename them, but not change
their email, deactivate or reactivate them (`ScimForbiddenError`, a 403): whoever holds
the provisioning token is not thereby an owner, and an email is how a person signs in —
pointing an owner's at an address one controls, then asking for a sign-in by it, would
make them the owner. Those changes are made in Team, by an owner. Changing a member's
email ends their sessions and spends their open links, which were made for the old one.
"""

from __future__ import annotations

import uuid
from collections.abc import Awaitable, Callable
from dataclasses import dataclass

from runtime.domain.members import MemberError, clean_email, token_hash
from runtime.domain.platform import PlanLimitError
from runtime.org.audit import record
from runtime.persistence.repositories.members import MemberRow
from runtime.persistence.uow import UnitOfWorkFactory


class ScimConflictError(MemberError):
    pass


class ScimNotFoundError(MemberError):
    pass


class ScimForbiddenError(MemberError):
    pass


@dataclass(frozen=True)
class Changes:
    email: str | None = None
    name: str | None = None
    active: bool | None = None
    external_id: str | None = None


class ScimService:
    def __init__(
        self,
        uow_factory: UnitOfWorkFactory,
        *,
        seat_check: Callable[[uuid.UUID], Awaitable[None]] | None = None,
    ) -> None:
        """`seat_check` refuses one more active member past the plan's (a hosted
        runtime's `PlatformService.check_member_slot`), with `PlanLimitError`."""
        self._uow = uow_factory
        self._seat_check = seat_check

    async def _check_seat(self, organization_id: uuid.UUID) -> None:
        if self._seat_check is None:
            return
        try:
            await self._seat_check(organization_id)
        except PlanLimitError as exc:
            raise ScimForbiddenError(str(exc)) from exc

    async def organization_for(self, token: str) -> uuid.UUID | None:
        if not token or len(token) > 200:
            return None
        async with self._uow.transaction() as uow:
            return await uow.scim.organization_for(token_hash(token))

    async def users(self, organization_id: uuid.UUID) -> list[MemberRow]:
        async with self._uow() as uow:
            return await uow.members.for_organization(organization_id)

    async def user(self, organization_id: uuid.UUID, member_id: uuid.UUID) -> MemberRow:
        async with self._uow() as uow:
            row = await uow.members.get(member_id)
        if row is None or row.organization_id != organization_id:
            raise ScimNotFoundError(f"no user {member_id}")
        return row

    async def create(
        self,
        organization_id: uuid.UUID,
        *,
        email: str,
        name: str,
        active: bool,
        external_id: str | None,
    ) -> MemberRow:
        email = clean_email(email)
        member_id = uuid.uuid4()
        if active:
            await self._check_seat(organization_id)
        async with self._uow.transaction() as uow:
            if not await uow.members.add(
                member_id,
                organization_id,
                email=email,
                name=name[:80],
                role="member",
                external_id=external_id,
            ):
                raise ScimConflictError(f"{email} is already a member")
            if not active:
                await uow.members.update(member_id, {"status": "suspended"})
            await record(
                uow, organization_id, "scim.user_created", actor_label="scim", target=email
            )
            row = await uow.members.get(member_id)
        assert row is not None
        return row

    async def change(
        self, organization_id: uuid.UUID, member_id: uuid.UUID, changes: Changes
    ) -> MemberRow:
        async with self._uow.transaction() as uow:
            row = await uow.members.get(member_id)
            if row is None or row.organization_id != organization_id:
                raise ScimNotFoundError(f"no user {member_id}")
            fields: dict[str, object] = {}
            privileged = row.role in ("owner", "admin")
            email_changed = False
            if changes.email is not None:
                email = clean_email(changes.email)
                if email != row.email.lower():
                    if privileged:
                        raise ScimForbiddenError(
                            f"{row.email} is an {row.role}; an owner changes their email in Team"
                        )
                    other = await uow.members.by_email(organization_id, email)
                    if other is not None and other.id != member_id:
                        raise ScimConflictError(f"{email} is already a member")
                    email_changed = True
                fields["email"] = email
            if changes.name is not None:
                fields["name"] = changes.name[:80]
            if changes.external_id is not None:
                fields["external_id"] = changes.external_id
            action = "scim.user_updated"
            if changes.active is not None and changes.active != (row.status == "active"):
                if privileged:
                    raise ScimForbiddenError(
                        f"{row.email} is an {row.role}; an owner suspends or restores them in Team"
                    )
                if not changes.active:
                    fields["status"] = "suspended"
                    await uow.members.drop_sessions(member_id)
                    await uow.members.revoke_links_for(organization_id, row.email)
                    action = "scim.user_deactivated"
                else:
                    await self._check_seat(organization_id)
                    fields["status"] = "active"
                    action = "scim.user_reactivated"
            if email_changed:
                # Sessions and links were made for the old address.
                await uow.members.drop_sessions(member_id)
                await uow.members.drop_handoffs(member_id)
                await uow.members.revoke_links_for(organization_id, row.email)
            await uow.members.update(member_id, fields)
            if fields:
                await record(
                    uow,
                    organization_id,
                    action,
                    actor_label="scim",
                    target=str(fields.get("email", row.email)),
                    detail={"changed": sorted(fields)},
                )
            changed = await uow.members.get(member_id)
        assert changed is not None
        return changed
