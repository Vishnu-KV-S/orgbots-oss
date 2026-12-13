"""The skills library, as the graph and the API see it.

One library per organization (`domain.skills`), each skill for everyone or for
particular bots. A person writes, edits, reviews, scopes and deletes skills through
`/v1/skills`; a template brings its own (`adopt_skill`, inside the bot's creation); a
bot saves one with `save_skill` and loads one with `use_skill`, or gets it loaded for it
when its person names it as `/name`. All of it goes through `SkillService`, so a skill a
bot saves is held to the same name rules and the same size limits as one a person types.

What a bot may save is the graph's to decide (only on its person's own turn); a
demonstration's write-up is saved as a `draft`, and stays out of every bot's index
until a person marks it ready.
"""

from __future__ import annotations

import uuid
from dataclasses import dataclass
from typing import Any, Literal

from runtime.domain.skills import (
    MAX_SKILLS,
    IndexEntry,
    SkillBody,
    SkillDraft,
    SkillError,
    check_name,
    mentioned,
    rank_index,
)
from runtime.persistence.repositories.skills import SkillRow
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory

_COLUMN = {"when": "when_to_use"}


def _columns(body: dict[str, Any]) -> dict[str, Any]:
    return {_COLUMN.get(k, k): v for k, v in body.items()}


@dataclass(frozen=True, slots=True)
class SavedSkill:
    skill: SkillRow
    outcome: str
    """`created`, `updated` or `unchanged`."""


def skill_id_for(run_id: object, step: int) -> uuid.UUID:
    return uuid.uuid5(uuid.NAMESPACE_URL, f"botskill:{run_id}:{step}")


async def _check_bots(
    uow: UnitOfWork, organization_id: uuid.UUID, bot_ids: list[uuid.UUID]
) -> None:
    for bot_id in bot_ids:
        bot = await uow.bots.get(bot_id)
        if bot is None or bot.organization_id != organization_id:
            raise SkillError(f"there is no agent {bot_id} in this organization")


async def _insert(
    uow: UnitOfWork,
    skill_id: uuid.UUID,
    organization_id: uuid.UUID,
    name: str,
    body: SkillBody,
    *,
    status: str,
    source: str,
    source_bot_id: uuid.UUID | None = None,
    recording_id: uuid.UUID | None = None,
    by_kind: str = "person",
    by_name: str = "",
    bot_ids: list[uuid.UUID] | None = None,
) -> None:
    if await uow.skills.count(organization_id) >= MAX_SKILLS:
        raise SkillError(f"the library is full ({MAX_SKILLS} skills); delete one first")
    await uow.skills.create(
        skill_id,
        organization_id,
        name=name,
        body=body.model_dump(),
        status=status,
        source=source,
        source_bot_id=source_bot_id,
        recording_id=recording_id,
        updated_by_kind=by_kind,
        updated_by_name=by_name,
        bot_ids=bot_ids,
    )
    if recording_id is not None:
        await uow.skills.link_recording(recording_id, skill_id)


AdoptOutcome = Literal["created", "shared", "reused"]
"""`created` (new, for this bot), `shared` (an existing skill scoped to other bots,
now this one's too) or `reused` (everyone's already, or this bot's)."""


async def adopt_skill(
    uow: UnitOfWork,
    organization_id: uuid.UUID,
    bot_id: uuid.UUID,
    name: str,
    body: SkillBody,
    *,
    status: str,
) -> AdoptOutcome:
    """A template's skill, inside the transaction that makes the bot.

    A skill of that name already in the library is the one the bot gets — never a
    second copy, and never a failure: the person's own version wins over the
    template's, and a draft stays a draft (only a person marks one ready). A new one is
    created for this bot only, so a kit does not grow every other bot's index.
    """
    name = check_name(name)
    if not body.steps:
        raise SkillError(f"/{name} has no steps")
    existing = await uow.skills.by_name(organization_id, name)
    if existing is not None:
        if existing.bot_ids and bot_id not in existing.bot_ids:
            await uow.skills.add_to_scope(existing.id, bot_id)
            return "shared"
        return "reused"
    await _insert(
        uow,
        uuid.uuid4(),
        organization_id,
        name,
        body,
        status=status,
        source="template",
        by_kind="person",
        by_name="template",
        bot_ids=[bot_id],
    )
    return "created"


class SkillService:
    def __init__(self, uow_factory: UnitOfWorkFactory) -> None:
        self._uow = uow_factory

    async def library(self, organization_id: uuid.UUID) -> list[SkillRow]:
        async with self._uow() as uow:
            return await uow.skills.library(organization_id)

    async def index(
        self,
        organization_id: uuid.UUID,
        bot_id: uuid.UUID | None = None,
        *,
        request: str = "",
        role: str = "",
    ) -> list[IndexEntry]:
        """The ready skills `bot_id` may use, in the order its prompt lists them
        (`domain.skills.rank_index`): its own, then what meets `request` and `role` (its
        brief), then the most used."""
        return rank_index(
            (
                IndexEntry(
                    s.name, s.title, s.when_to_use, mine=bot_id is not None and bot_id in s.bot_ids
                )
                for s in await self.library(organization_id)
                if s.status == "ready" and s.for_bot(bot_id)
            ),
            request=request,
            role=role,
        )

    async def scoped_to(self, bot_id: uuid.UUID) -> list[SkillRow]:
        async with self._uow() as uow:
            return await uow.skills.scoped_to(bot_id)

    async def set_scope(
        self,
        skill: SkillRow,
        bot_ids: list[uuid.UUID],
        *,
        by_kind: str = "person",
        by_name: str = "",
    ) -> SkillRow:
        """Who a skill is for: `[]` is everyone. Only bots of the skill's organization."""
        wanted = list(dict.fromkeys(bot_ids))
        if set(wanted) == set(skill.bot_ids) and len(wanted) == len(skill.bot_ids):
            return skill
        async with self._uow.transaction() as uow:
            await _check_bots(uow, skill.organization_id, wanted)
            await uow.skills.set_scope(skill.id, wanted, by_kind=by_kind, by_name=by_name)
            row = await uow.skills.get(skill.id)
        assert row is not None
        return row

    async def get(self, skill_id: uuid.UUID) -> SkillRow | None:
        async with self._uow() as uow:
            return await uow.skills.get(skill_id)

    async def by_name(self, organization_id: uuid.UUID, name: str) -> SkillRow | None:
        async with self._uow() as uow:
            return await uow.skills.by_name(organization_id, name)

    async def mentioned_in(self, organization_id: uuid.UUID, text: str) -> list[SkillRow]:
        """The skills a message names as `/name`, drafts included — a person who names a
        draft has chosen it."""
        names = mentioned(text)
        if not names:
            return []
        async with self._uow() as uow:
            found = [await uow.skills.by_name(organization_id, n) for n in names]
        return [s for s in found if s is not None]

    async def used(self, skills: list[SkillRow]) -> None:
        async with self._uow.transaction() as uow:
            await uow.skills.used([s.id for s in skills])

    # --- a person's -----------------------------------------------------------------

    async def create(
        self,
        organization_id: uuid.UUID,
        name: str,
        body: SkillBody,
        *,
        status: str = "ready",
        source: str = "person",
        skill_id: uuid.UUID | None = None,
        source_bot_id: uuid.UUID | None = None,
        recording_id: uuid.UUID | None = None,
        by_kind: str = "person",
        by_name: str = "",
        bot_ids: list[uuid.UUID] | None = None,
    ) -> SkillRow:
        name = check_name(name)
        if not body.steps:
            raise SkillError("a skill needs at least one step")
        sid = skill_id or uuid.uuid4()
        async with self._uow.transaction() as uow:
            existing = await uow.skills.get(sid)
            if existing is not None:
                return existing
            if await uow.skills.by_name(organization_id, name) is not None:
                raise SkillError(f"there is already a skill called /{name}")
            await _check_bots(uow, organization_id, bot_ids or [])
            await _insert(
                uow,
                sid,
                organization_id,
                name,
                body,
                status=status,
                source=source,
                source_bot_id=source_bot_id,
                recording_id=recording_id,
                by_kind=by_kind,
                by_name=by_name,
                bot_ids=bot_ids,
            )
            row = await uow.skills.get(sid)
        assert row is not None
        return row

    async def update(
        self,
        skill: SkillRow,
        *,
        name: str | None = None,
        body: dict[str, Any] | None = None,
        status: str | None = None,
        by_kind: str = "person",
        by_name: str = "",
    ) -> SkillRow:
        fields: dict[str, Any] = {}
        if name is not None and check_name(name) != skill.name:
            fields["name"] = check_name(name)
        if body:
            merged = {**skill.body(), **body}
            checked = SkillBody.model_validate(merged)
            if not checked.steps:
                raise SkillError("a skill needs at least one step")
            fields.update(
                {k: v for k, v in _columns(checked.model_dump()).items() if getattr(skill, k) != v}
            )
        if status is not None and status != skill.status:
            fields["status"] = status
        if not fields:
            return skill
        async with self._uow.transaction() as uow:
            if "name" in fields:
                clash = await uow.skills.by_name(skill.organization_id, fields["name"])
                if clash is not None and clash.id != skill.id:
                    raise SkillError(f"there is already a skill called /{fields['name']}")
            await uow.skills.update(skill.id, fields, by_kind=by_kind, by_name=by_name)
            row = await uow.skills.get(skill.id)
        assert row is not None
        return row

    async def delete(self, skill_id: uuid.UUID) -> None:
        async with self._uow.transaction() as uow:
            await uow.skills.soft_delete(skill_id)

    # --- a bot's ----------------------------------------------------------------------

    async def _may_publish(self, bot: Any) -> bool:
        owner = getattr(bot, "owner_member_id", None)
        if owner is None:
            return True
        async with self._uow() as uow:
            member = await uow.members.get(owner)
        return member is not None and member.role in ("owner", "admin")

    async def save_draft(
        self,
        bot: Any,
        draft: SkillDraft,
        *,
        run_id: object,
        step: int,
        recording_id: uuid.UUID | None = None,
    ) -> SavedSkill:
        """`save_skill`: create by name, or change the named skill.

        A write-up of a demonstration (`recording_id`) is created as a draft; one the
        person asked for in the conversation is ready. A bot's change to an existing
        skill keeps its status — it does not promote a draft nobody has read.
        """
        name = check_name(draft.name)
        current = await self.by_name(bot.organization_id, name)
        changes = draft.body_changes()
        # Every bot reads the ready skills, so a bot whose owner could not make one ready
        # by hand (a member, not an admin) cannot make or change one either: it writes
        # drafts, and an admin makes them ready.
        publisher = await self._may_publish(bot)
        if current is not None and current.status != "draft" and not publisher:
            raise SkillError(
                f"{name!r} is one of the organization's ready skills; only an owner or "
                "admin's bot can change it. Save it under another name as a draft."
            )
        if current is None:
            row = await self.create(
                bot.organization_id,
                name,
                SkillBody.model_validate(changes),
                status="draft" if recording_id or not publisher else "ready",
                source="demonstration" if recording_id else "bot",
                skill_id=skill_id_for(run_id, step),
                source_bot_id=bot.id,
                recording_id=recording_id,
                by_kind="bot",
                by_name=bot.name,
            )
            return SavedSkill(row, "created")
        updated = await self.update(current, body=changes, by_kind="bot", by_name=bot.name)
        return SavedSkill(updated, "unchanged" if updated is current else "updated")
