"""Bots, their conversations, rules, pending actions, memories and briefs.

See migrations 037 (bots) and 040 (memory and brief)."""

from __future__ import annotations

import json
import uuid
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from runtime.domain.ids import OrganizationId

_BOT_COLUMNS = """
    id, organization_id, actor_name, name, label, description, avatar, brief, brief_locked,
    brief_rev, pinned, hidden, unread, needs_attention, stop_requested, turn, last_run_id,
    duplicated_from, parent_bot_id, team_id, created_by, appearance, created_at, updated_at,
    auto_review, owner_member_id, visibility, steer_turn, project_id, kind,
    model_id, effort, conversation_id, working_conversation_id, role, settings
"""

EDITABLE = frozenset(
    {
        "name",
        "label",
        "description",
        "avatar",
        "brief_locked",
        "pinned",
        "hidden",
        "appearance",
        "auto_review",
    }
)
_JSON_FIELDS = frozenset({"appearance"})


@dataclass(frozen=True, slots=True)
class BotRow:
    id: uuid.UUID
    organization_id: OrganizationId
    actor_name: str
    name: str
    label: str
    description: str
    avatar: str
    brief: dict[str, Any]
    """The job brief (`BotBrief`). Changed only through `set_brief`, which keeps the
    revision history; never through `update`."""
    brief_locked: bool
    brief_rev: int
    pinned: bool
    hidden: bool
    unread: bool
    needs_attention: bool
    stop_requested: bool
    turn: int
    last_run_id: uuid.UUID | None
    duplicated_from: uuid.UUID | None
    parent_bot_id: uuid.UUID | None
    team_id: uuid.UUID
    """The team whose drive this bot shares (migration 042). Its own id for a bot a
    person made; its parent's team for a helper. Never changes."""
    created_by: str
    appearance: dict[str, Any]
    created_at: datetime
    updated_at: datetime
    auto_review: bool = False
    """A second model checks this bot's risky steps (migration 048, `domain.review`)."""
    owner_member_id: uuid.UUID | None = None
    """The member whose bot this is (migration 052); None for a bot nobody owns, which
    is everyone's. A helper has its team's owner."""
    visibility: str = "private"
    """`private` to its owner, or shared with the `team` — the same for a whole team."""
    steer_turn: int | None = None
    """The turn that takes the person's new messages into its work while it runs
    (migration 057); None when no turn does, and a new message starts one."""
    project_id: uuid.UUID | None = None
    """The project this bot's team works in (migration 063): the same for a whole team."""
    kind: str = "bot"
    """`bot`, or `main` for the assistant a person keeps above their projects."""
    model_id: uuid.UUID | None = None
    """The catalog model its person picked (migration 064); None: it chooses for itself."""
    effort: str | None = None
    """The effort picked with it; None: the model's default."""
    conversation_id: uuid.UUID | None = None
    """The person's current chat with it (migration 067); None before its first."""
    working_conversation_id: uuid.UUID | None = None
    """The conversation its latest turn is in."""
    role: str = "member"
    """Its role in its project (migration 068, `domain.roles`): lead, member, reviewer."""
    settings: dict[str, Any] = field(default_factory=dict)
    """A main agent's collaboration settings (migration 083, `domain.collab`); what
    it and its helpers work under. Ignored on any other bot."""


@dataclass(frozen=True, slots=True)
class BotMemoryRow:
    id: uuid.UUID
    bot_id: uuid.UUID
    kind: str
    content: str
    importance: int
    pinned: bool
    source_kind: str
    source_name: str
    recall_count: int
    last_recalled_at: datetime | None
    created_at: datetime
    updated_at: datetime
    subject: str = ""
    aspect: str = ""
    invalid_at: datetime | None = None
    superseded_by: uuid.UUID | None = None
    source_ref: dict[str, Any] = field(default_factory=dict)
    consolidated_at: datetime | None = None


@dataclass(frozen=True, slots=True)
class BriefRevisionRow:
    id: uuid.UUID
    bot_id: uuid.UUID
    rev: int
    brief: dict[str, Any]
    editor_kind: str
    editor_bot_id: uuid.UUID | None
    editor_name: str
    reason: str
    changed: list[str]
    created_at: datetime


_MEMORY_COLUMNS = """
    id, bot_id, kind, content, importance, pinned, source_kind, source_name, recall_count,
    last_recalled_at, created_at, updated_at, subject, aspect, invalid_at, superseded_by,
    source_ref, consolidated_at
"""


def _memory(row: Any) -> BotMemoryRow:
    return BotMemoryRow(
        id=row.id,
        bot_id=row.bot_id,
        kind=row.kind,
        content=row.content,
        importance=int(row.importance),
        pinned=bool(row.pinned),
        source_kind=row.source_kind,
        source_name=row.source_name,
        recall_count=int(row.recall_count),
        last_recalled_at=row.last_recalled_at,
        created_at=row.created_at,
        updated_at=row.updated_at,
        subject=row.subject,
        aspect=row.aspect,
        invalid_at=row.invalid_at,
        superseded_by=row.superseded_by,
        source_ref=dict(row.source_ref or {}),
        consolidated_at=row.consolidated_at,
    )


def _revision(row: Any) -> BriefRevisionRow:
    return BriefRevisionRow(
        id=row.id,
        bot_id=row.bot_id,
        rev=int(row.rev),
        brief=dict(row.brief or {}),
        editor_kind=row.editor_kind,
        editor_bot_id=row.editor_bot_id,
        editor_name=row.editor_name,
        reason=row.reason,
        changed=list(row.changed or []),
        created_at=row.created_at,
    )


@dataclass(frozen=True, slots=True)
class BotMessageRow:
    id: uuid.UUID
    seq: int
    bot_id: uuid.UUID
    role: str
    content: str
    payload: dict[str, Any]
    run_id: uuid.UUID | None
    reply_to: uuid.UUID | None
    created_at: datetime
    conversation_id: uuid.UUID | None = None


@dataclass(frozen=True, slots=True)
class ConversationRow:
    """One of a bot's conversations (migration 067): a `chat` with its person, or a
    `peer` thread with one other agent (migration 083)."""

    id: uuid.UUID
    bot_id: uuid.UUID
    kind: str
    title: str
    created_at: datetime
    updated_at: datetime
    messages: int = 0
    last: str = ""
    """What was said last in it, person's or bot's."""
    peer_bot_id: uuid.UUID | None = None
    """The other agent of a `peer` thread; None for a chat, or for the "Earlier messages"
    thread migration 083 made of what no sender could be found for."""
    peer_name: str = ""
    summary: str = ""
    """A peer thread's older messages in a few lines (`summary_seq` and before)."""
    summary_seq: int = 0


@dataclass(frozen=True, slots=True)
class RunLinkRow:
    """Which bot, conversation and request a run belongs to (migration 083), fixed as
    the run starts."""

    run_id: uuid.UUID
    bot_id: uuid.UUID
    conversation_id: uuid.UUID | None
    request_id: uuid.UUID | None
    source: str
    outcome: str
    acknowledged_at: datetime | None
    created_at: datetime


@dataclass(frozen=True, slots=True)
class BotRuleRow:
    id: uuid.UUID
    bot_id: uuid.UUID
    action_type: str
    host: str
    decision: str
    created_at: datetime


@dataclass(frozen=True, slots=True)
class BotPendingRow:
    id: uuid.UUID
    bot_id: uuid.UUID
    run_id: uuid.UUID | None
    action: dict[str, Any]
    reason: str
    status: str
    scope: str | None
    created_at: datetime
    decided_at: datetime | None


def _bot(row: Any) -> BotRow:
    return BotRow(
        id=row.id,
        organization_id=OrganizationId(row.organization_id),
        actor_name=row.actor_name,
        name=row.name,
        label=row.label,
        description=row.description,
        avatar=row.avatar,
        brief=dict(row.brief or {}),
        brief_locked=bool(row.brief_locked),
        brief_rev=int(row.brief_rev),
        pinned=bool(row.pinned),
        hidden=bool(row.hidden),
        unread=bool(row.unread),
        needs_attention=bool(row.needs_attention),
        stop_requested=bool(row.stop_requested),
        turn=int(row.turn),
        last_run_id=row.last_run_id,
        duplicated_from=row.duplicated_from,
        parent_bot_id=row.parent_bot_id,
        team_id=row.team_id,
        created_by=row.created_by,
        appearance=dict(row.appearance or {}),
        created_at=row.created_at,
        updated_at=row.updated_at,
        auto_review=bool(row.auto_review),
        owner_member_id=row.owner_member_id,
        visibility=row.visibility,
        steer_turn=row.steer_turn,
        project_id=row.project_id,
        kind=row.kind,
        model_id=row.model_id,
        effort=row.effort,
        conversation_id=getattr(row, "conversation_id", None),
        working_conversation_id=getattr(row, "working_conversation_id", None),
        role=getattr(row, "role", None) or "member",
        settings=dict(getattr(row, "settings", None) or {}),
    )


def _message(row: Any) -> BotMessageRow:
    return BotMessageRow(
        id=row.id,
        seq=int(row.seq),
        bot_id=row.bot_id,
        role=row.role,
        content=row.content,
        payload=dict(row.payload or {}),
        run_id=row.run_id,
        reply_to=row.reply_to,
        created_at=row.created_at,
        conversation_id=getattr(row, "conversation_id", None),
    )


def _pending(row: Any) -> BotPendingRow:
    return BotPendingRow(
        id=row.id,
        bot_id=row.bot_id,
        run_id=row.run_id,
        action=dict(row.action or {}),
        reason=row.reason,
        status=row.status,
        scope=row.scope,
        created_at=row.created_at,
        decided_at=row.decided_at,
    )


class BotRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    # --- bots ----------------------------------------------------------------------

    async def create(
        self,
        bot_id: uuid.UUID,
        organization_id: OrganizationId,
        *,
        actor_name: str,
        name: str,
        label: str = "",
        description: str = "",
        avatar: str = "",
        duplicated_from: uuid.UUID | None = None,
        parent_bot_id: uuid.UUID | None = None,
        created_by: str = "person",
        appearance: dict[str, Any] | None = None,
        owner_member_id: uuid.UUID | None = None,
        kind: str = "bot",
    ) -> None:
        await self._s.execute(
            text(
                """
                INSERT INTO bots (id, organization_id, actor_name, name, label, description,
                                  avatar, duplicated_from, parent_bot_id, created_by,
                                  appearance, team_id, owner_member_id, visibility,
                                  project_id, kind)
                VALUES (:id, :org, :actor, :name, :label, :description,
                        :avatar, :dup, :parent, :created_by, CAST(:appearance AS jsonb),
                        -- A helper joins its parent's team, and is its team's: the same
                        -- owner, the same visibility. Anyone else starts a team.
                        COALESCE((SELECT p.team_id FROM bots p WHERE p.id = :parent), :id),
                        CASE WHEN CAST(:parent AS uuid) IS NULL THEN CAST(:owner AS uuid)
                             ELSE (SELECT p.owner_member_id FROM bots p WHERE p.id = :parent)
                        END,
                        COALESCE((SELECT p.visibility FROM bots p WHERE p.id = :parent),
                                 'private'),
                        -- and works in its team's project, at its team's level.
                        (SELECT p.project_id FROM bots p WHERE p.id = :parent),
                        COALESCE((SELECT p.kind FROM bots p WHERE p.id = :parent), :kind))
                ON CONFLICT (id) DO NOTHING
                """
            ),
            {
                "id": bot_id,
                "org": organization_id,
                "actor": actor_name,
                "name": name,
                "label": label,
                "description": description,
                "avatar": avatar,
                "dup": duplicated_from,
                "parent": parent_bot_id,
                "created_by": created_by,
                "appearance": json.dumps(appearance or {}),
                "owner": owner_member_id,
                "kind": kind,
            },
        )

    async def for_run(self, run_id: uuid.UUID) -> BotRow | None:
        """The bot a run belongs to — the bot whose actor the run is — or None for a run
        that is not a bot's."""
        cols = ", ".join("b." + c.strip() for c in _BOT_COLUMNS.split(","))
        row = (
            await self._s.execute(
                text(
                    f"""
                    SELECT {cols} FROM runs r
                      JOIN actors a ON a.id = r.actor_id
                      JOIN bots b ON b.organization_id = r.organization_id
                                 AND b.actor_name = a.name AND b.deleted_at IS NULL
                     WHERE r.id = :run
                    """
                ),
                {"run": run_id},
            )
        ).one_or_none()
        return None if row is None else _bot(row)

    async def last_speaker(self, bot_id: uuid.UUID) -> uuid.UUID | None:
        """The member who last wrote to this bot, if members wrote to it at all."""
        raw = await self._s.scalar(
            text(
                "SELECT payload->'from'->>'member_id' FROM bot_messages "
                "WHERE bot_id = :b AND role = 'user' ORDER BY seq DESC LIMIT 1"
            ),
            {"b": bot_id},
        )
        return uuid.UUID(raw) if raw else None

    async def set_visibility(self, team_id: uuid.UUID, visibility: str) -> None:
        """Share a team of bots with everyone, or take it back — the whole team at once,
        so a team bot's helpers are never private to someone."""
        await self._s.execute(
            text(
                "UPDATE bots SET visibility = :v, updated_at = now() "
                "WHERE team_id = :team AND deleted_at IS NULL"
            ),
            {"v": visibility, "team": team_id},
        )

    async def get(self, bot_id: uuid.UUID) -> BotRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_BOT_COLUMNS} FROM bots WHERE id = :id AND deleted_at IS NULL"),
                {"id": bot_id},
            )
        ).one_or_none()
        return None if row is None else _bot(row)

    async def get_many(self, bot_ids: list[uuid.UUID]) -> list[BotRow]:
        if not bot_ids:
            return []
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE id = ANY(:ids) AND deleted_at IS NULL"
                ),
                {"ids": list(bot_ids)},
            )
        ).all()
        return [_bot(r) for r in rows]

    async def get_by_actor(self, organization_id: OrganizationId, actor_name: str) -> BotRow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE organization_id = :org "
                    "AND actor_name = :actor AND deleted_at IS NULL"
                ),
                {"org": organization_id, "actor": actor_name},
            )
        ).one_or_none()
        return None if row is None else _bot(row)

    async def list_for(self, organization_id: OrganizationId) -> list[BotRow]:
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE organization_id = :org "
                    "AND deleted_at IS NULL ORDER BY pinned DESC, updated_at DESC"
                ),
                {"org": organization_id},
            )
        ).all()
        return [_bot(r) for r in rows]

    async def update(self, bot_id: uuid.UUID, fields: dict[str, Any]) -> None:
        unknown = set(fields) - EDITABLE
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return
        assignments = ", ".join(
            f"{name} = CAST(:{name} AS jsonb)" if name in _JSON_FIELDS else f"{name} = :{name}"
            for name in sorted(fields)
        )
        params = {
            name: json.dumps(value) if name in _JSON_FIELDS else value
            for name, value in fields.items()
        }
        await self._s.execute(
            text(f"UPDATE bots SET {assignments}, updated_at = now() WHERE id = :id"),
            {**params, "id": bot_id},
        )

    async def set_flags(self, bot_id: uuid.UUID, **flags: Any) -> None:
        allowed = {"unread", "needs_attention", "stop_requested", "last_run_id"}
        unknown = set(flags) - allowed
        if unknown:
            raise ValueError(f"not a flag: {sorted(unknown)}")
        if not flags:
            return
        assignments = ", ".join(f"{name} = :{name}" for name in sorted(flags))
        await self._s.execute(
            text(f"UPDATE bots SET {assignments} WHERE id = :id"), {**flags, "id": bot_id}
        )

    async def touch(self, bot_id: uuid.UUID) -> None:
        await self._s.execute(
            text("UPDATE bots SET updated_at = now() WHERE id = :id"), {"id": bot_id}
        )

    async def children(self, bot_id: uuid.UUID) -> list[BotRow]:
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE parent_bot_id = :id "
                    "AND deleted_at IS NULL ORDER BY created_at"
                ),
                {"id": bot_id},
            )
        ).all()
        return [_bot(r) for r in rows]

    async def team(self, team_id: uuid.UUID) -> list[BotRow]:
        """Every live bot on a team, leads first."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE team_id = :team "
                    "AND deleted_at IS NULL ORDER BY parent_bot_id NULLS FIRST, created_at"
                ),
                {"team": team_id},
            )
        ).all()
        return [_bot(r) for r in rows]

    async def set_role(self, bot_id: uuid.UUID, role: str) -> None:
        """Give a bot its project role; a new lead demotes its project's old one."""
        if role == "lead":
            await self._s.execute(
                text(
                    "UPDATE bots SET role = 'member' WHERE role = 'lead' AND id <> :id "
                    "AND project_id = (SELECT project_id FROM bots WHERE id = :id)"
                ),
                {"id": bot_id},
            )
        await self._s.execute(
            text("UPDATE bots SET role = :role, updated_at = now() WHERE id = :id"),
            {"id": bot_id, "role": role},
        )

    async def detach_into(self, bot_id: uuid.UUID, project_id: uuid.UUID) -> None:
        """A helper leaves its parent's team to work in a project: it heads a team of its
        own there, with its own helpers under it, as project agents. Its parent's drive
        stays its parent's."""
        await self._s.execute(
            text(
                """
                WITH RECURSIVE sub AS (
                    SELECT id FROM bots WHERE id = :id
                    UNION ALL
                    SELECT b.id FROM bots b JOIN sub ON b.parent_bot_id = sub.id
                     WHERE b.deleted_at IS NULL
                )
                UPDATE bots SET team_id = :id, kind = 'bot', project_id = :project,
                       parent_bot_id = CASE WHEN id = :id THEN NULL ELSE parent_bot_id END
                 WHERE id IN (SELECT id FROM sub)
                """
            ),
            {"id": bot_id, "project": project_id},
        )

    async def set_project(self, team_id: uuid.UUID, project_id: uuid.UUID | None) -> None:
        """Move a whole team into a project, or out of any (None): a team's drive is
        never split between two."""
        await self._s.execute(
            text("UPDATE bots SET project_id = :project WHERE team_id = :team"),
            {"project": project_id, "team": team_id},
        )

    async def set_model(
        self, bot_id: uuid.UUID, model_id: uuid.UUID | None, effort: str | None
    ) -> None:
        """The model a person picked for a bot, and at what effort; None for both puts
        it back to choosing for itself."""
        await self._s.execute(
            text("UPDATE bots SET model_id = :model, effort = :effort WHERE id = :id"),
            {"model": model_id, "effort": effort, "id": bot_id},
        )

    async def on_model(self, model_id: uuid.UUID) -> list[BotRow]:
        """Every live bot running on a catalog model."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE model_id = :model "
                    "AND deleted_at IS NULL"
                ),
                {"model": model_id},
            )
        ).all()
        return [_bot(r) for r in rows]

    async def in_project(self, project_id: uuid.UUID) -> list[BotRow]:
        """Every live bot working in a project, each team's lead before its helpers."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE project_id = :project "
                    "AND deleted_at IS NULL "
                    "ORDER BY parent_bot_id NULLS FIRST, updated_at DESC"
                ),
                {"project": project_id},
            )
        ).all()
        return [_bot(r) for r in rows]

    async def main_for(
        self, organization_id: OrganizationId, owner_member_id: uuid.UUID | None
    ) -> BotRow | None:
        """A person's first main agent — the one `/v1/main` opens on — if they have one."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE organization_id = :org "
                    "AND kind = 'main' AND parent_bot_id IS NULL AND deleted_at IS NULL "
                    "AND owner_member_id IS NOT DISTINCT FROM :owner "
                    "ORDER BY created_at LIMIT 1"
                ),
                {"org": organization_id, "owner": owner_member_id},
            )
        ).all()
        return _bot(rows[0]) if rows else None

    async def mains_for(
        self, organization_id: OrganizationId, owner_member_id: uuid.UUID | None
    ) -> list[BotRow]:
        """Every main agent a person keeps — the leads of main teams, oldest first."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE organization_id = :org "
                    "AND kind = 'main' AND parent_bot_id IS NULL AND deleted_at IS NULL "
                    "AND owner_member_id IS NOT DISTINCT FROM :owner "
                    "ORDER BY created_at"
                ),
                {"org": organization_id, "owner": owner_member_id},
            )
        ).all()
        return [_bot(r) for r in rows]

    async def latest_messages(self, bot_id: uuid.UUID, limit: int) -> list[BotMessageRow]:
        """A conversation's last [limit] messages, oldest first."""
        rows = (
            await self._s.execute(
                text(
                    "SELECT * FROM (SELECT id, seq, bot_id, role, content, payload, run_id, "
                    "reply_to, created_at FROM bot_messages WHERE bot_id = :id "
                    "AND role IN ('user','bot') ORDER BY seq DESC LIMIT :n) m "
                    "ORDER BY seq"
                ),
                {"id": bot_id, "n": limit},
            )
        ).all()
        return [_message(r) for r in rows]

    async def descendants(self, bot_id: uuid.UUID) -> list[uuid.UUID]:
        """Every live bot below this one, at any depth, deepest last."""
        rows = (
            await self._s.execute(
                text(
                    """
                    WITH RECURSIVE tree AS (
                        SELECT id, 1 AS depth FROM bots
                         WHERE parent_bot_id = :id AND deleted_at IS NULL
                        UNION ALL
                        SELECT b.id, tree.depth + 1 FROM bots b
                          JOIN tree ON b.parent_bot_id = tree.id
                         WHERE b.deleted_at IS NULL AND tree.depth < 16
                    )
                    SELECT id FROM tree ORDER BY depth
                    """
                ),
                {"id": bot_id},
            )
        ).all()
        return [r.id for r in rows]

    async def depth(self, bot_id: uuid.UUID) -> int:
        """0 for a person's bot, 1 for its helper, and so on."""
        row = (
            await self._s.execute(
                text(
                    """
                    WITH RECURSIVE up AS (
                        SELECT id, parent_bot_id, 0 AS depth FROM bots WHERE id = :id
                        UNION ALL
                        SELECT b.id, b.parent_bot_id, up.depth + 1 FROM bots b
                          JOIN up ON b.id = up.parent_bot_id
                         WHERE up.depth < 16
                    )
                    SELECT max(depth) AS depth FROM up
                    """
                ),
                {"id": bot_id},
            )
        ).one()
        return int(row.depth or 0)

    async def reparent_children(self, bot_id: uuid.UUID, new_parent: uuid.UUID | None) -> int:
        """Move a bot's direct helpers up to its own parent (or to the top level)."""
        result = await self._s.execute(
            text(
                "UPDATE bots SET parent_bot_id = :new, updated_at = now() "
                "WHERE parent_bot_id = :id AND deleted_at IS NULL"
            ),
            {"id": bot_id, "new": new_parent},
        )
        return int(getattr(result, "rowcount", 0) or 0)

    async def bump_turn(self, bot_id: uuid.UUID) -> int:
        """Start a new turn: clears Stop, and supersedes any run still working.

        It leaves `needs_attention` alone. That flag says something is waiting for the
        person — a question, a failure — and a check-in or another agent's message
        starting a turn has not answered it (`org.attention` clears it when it is)."""
        row = (
            await self._s.execute(
                text(
                    "UPDATE bots SET turn = turn + 1, stop_requested = false, "
                    "updated_at = now() WHERE id = :id RETURNING turn"
                ),
                {"id": bot_id},
            )
        ).one()
        return int(row.turn)

    async def set_settings(self, bot_id: uuid.UUID, settings: dict[str, Any]) -> None:
        await self._s.execute(
            text("UPDATE bots SET settings = CAST(:s AS jsonb), updated_at = now() WHERE id = :id"),
            {"id": bot_id, "s": json.dumps(settings)},
        )

    async def top_of(self, bot_id: uuid.UUID) -> uuid.UUID:
        """The bot at the top of this one's helper tree: itself, for a person's bot."""
        row = (
            await self._s.execute(
                text(
                    """
                    WITH RECURSIVE up AS (
                        SELECT id, parent_bot_id, 0 AS depth FROM bots WHERE id = :id
                        UNION ALL
                        SELECT b.id, b.parent_bot_id, up.depth + 1 FROM bots b
                          JOIN up ON b.id = up.parent_bot_id
                         WHERE up.depth < 16
                    )
                    SELECT id FROM up ORDER BY depth DESC LIMIT 1
                    """
                ),
                {"id": bot_id},
            )
        ).one()
        return uuid.UUID(str(row.id))

    async def lock(self, bot_id: uuid.UUID) -> BotRow | None:
        """The bot, its row locked until the transaction ends — so whether a turn is
        open for steering, and the message that steers it, are decided together."""
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_BOT_COLUMNS} FROM bots WHERE id = :id AND deleted_at IS NULL "
                    "FOR UPDATE"
                ),
                {"id": bot_id},
            )
        ).one_or_none()
        return None if row is None else _bot(row)

    async def set_steer_turn(
        self, bot_id: uuid.UUID, turn: int | None, *, if_turn: int | None = None
    ) -> bool:
        """Open a turn for steering (`turn`) or close it (None). `if_turn` changes it only
        while that is still the bot's turn — a superseded run opens nothing."""
        guard = " AND turn = :if_turn" if if_turn is not None else ""
        result = await self._s.execute(
            text(f"UPDATE bots SET steer_turn = :turn WHERE id = :id{guard}"),
            {"turn": turn, "id": bot_id, "if_turn": if_turn},
        )
        return bool(getattr(result, "rowcount", 0))

    async def soft_delete(self, bot_id: uuid.UUID) -> None:
        """Free the bot's name and stop its actor admitting runs. The actor row stays —
        its runs, ledger rows and audit trail still point at it."""
        await self._s.execute(
            text(
                """
                WITH gone AS (
                    UPDATE bots SET deleted_at = now() WHERE id = :id
                    RETURNING organization_id, actor_name
                )
                UPDATE actors a SET active = false
                  FROM gone WHERE a.organization_id = gone.organization_id
                              AND a.name = gone.actor_name
                """
            ),
            {"id": bot_id},
        )

    # --- the brief -----------------------------------------------------------------

    async def set_brief(
        self,
        bot_id: uuid.UUID,
        brief: dict[str, Any],
        *,
        revision_id: uuid.UUID,
        editor_kind: str,
        editor_bot_id: uuid.UUID | None = None,
        editor_name: str = "",
        reason: str = "",
        changed: list[str] | None = None,
    ) -> int | None:
        """Write a new brief and its revision row, in one statement.

        Idempotent per `revision_id`: a replayed step that already wrote its revision
        returns None and changes nothing. Returns the new revision number otherwise.
        """
        exists = (
            await self._s.execute(
                text("SELECT 1 FROM bot_brief_revisions WHERE id = :id"), {"id": revision_id}
            )
        ).one_or_none()
        if exists is not None:
            return None
        row = (
            await self._s.execute(
                text(
                    """
                    UPDATE bots SET brief = CAST(:brief AS jsonb), brief_rev = brief_rev + 1,
                                    updated_at = now()
                     WHERE id = :id
                    RETURNING brief_rev
                    """
                ),
                {"id": bot_id, "brief": json.dumps(brief)},
            )
        ).one()
        rev = int(row.brief_rev)
        await self._s.execute(
            text(
                """
                INSERT INTO bot_brief_revisions (id, bot_id, rev, brief, editor_kind,
                                                 editor_bot_id, editor_name, reason, changed)
                VALUES (:id, :bot, :rev, CAST(:brief AS jsonb), :kind, :editor_bot,
                        :editor_name, :reason, CAST(:changed AS jsonb))
                """
            ),
            {
                "id": revision_id,
                "bot": bot_id,
                "rev": rev,
                "brief": json.dumps(brief),
                "kind": editor_kind,
                "editor_bot": editor_bot_id,
                "editor_name": editor_name,
                "reason": reason,
                "changed": json.dumps(changed or []),
            },
        )
        return rev

    async def brief_revisions(self, bot_id: uuid.UUID, limit: int = 50) -> list[BriefRevisionRow]:
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT id, bot_id, rev, brief, editor_kind, editor_bot_id, editor_name,
                           reason, changed, created_at
                      FROM bot_brief_revisions WHERE bot_id = :bot
                     ORDER BY rev DESC LIMIT :limit
                    """
                ),
                {"bot": bot_id, "limit": limit},
            )
        ).all()
        return [_revision(r) for r in rows]

    async def brief_revision(self, bot_id: uuid.UUID, rev: int) -> BriefRevisionRow | None:
        row = (
            await self._s.execute(
                text(
                    """
                    SELECT id, bot_id, rev, brief, editor_kind, editor_bot_id, editor_name,
                           reason, changed, created_at
                      FROM bot_brief_revisions WHERE bot_id = :bot AND rev = :rev
                    """
                ),
                {"bot": bot_id, "rev": rev},
            )
        ).one_or_none()
        return None if row is None else _revision(row)

    # --- memory --------------------------------------------------------------------

    async def memories(self, bot_id: uuid.UUID) -> list[BotMemoryRow]:
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_MEMORY_COLUMNS} FROM bot_memories WHERE bot_id = :bot "
                    "ORDER BY created_at"
                ),
                {"bot": bot_id},
            )
        ).all()
        return [_memory(r) for r in rows]

    async def get_memory(self, bot_id: uuid.UUID, memory_id: uuid.UUID) -> BotMemoryRow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_MEMORY_COLUMNS} FROM bot_memories WHERE id = :id AND bot_id = :bot"
                ),
                {"id": memory_id, "bot": bot_id},
            )
        ).one_or_none()
        return None if row is None else _memory(row)

    async def add_memory(
        self,
        memory_id: uuid.UUID,
        bot_id: uuid.UUID,
        *,
        kind: str,
        content: str,
        importance: int = 3,
        pinned: bool = False,
        source_kind: str = "self",
        source_name: str = "",
        subject: str = "",
        aspect: str = "",
        source_ref: dict[str, Any] | None = None,
    ) -> bool:
        """Insert one memory. False when it already existed (a replayed step)."""
        result = await self._s.execute(
            text(
                """
                INSERT INTO bot_memories (id, bot_id, kind, content, importance, pinned,
                                          source_kind, source_name, subject, aspect,
                                          source_ref)
                VALUES (:id, :bot, :kind, :content, :importance, :pinned, :source_kind,
                        :source_name, :subject, :aspect, CAST(:source_ref AS jsonb))
                ON CONFLICT (id) DO NOTHING
                """
            ),
            {
                "id": memory_id,
                "bot": bot_id,
                "kind": kind,
                "content": content,
                "importance": importance,
                "pinned": pinned,
                "source_kind": source_kind,
                "source_name": source_name,
                "subject": subject,
                "aspect": aspect,
                "source_ref": json.dumps(source_ref or {}),
            },
        )
        return bool(getattr(result, "rowcount", 0))

    async def supersede_memories(
        self, bot_id: uuid.UUID, memory_ids: list[uuid.UUID], by: uuid.UUID | None
    ) -> int:
        """These memories stop being true now — kept as history, never recalled as
        current again. `by` is what replaced them, if anything did."""
        if not memory_ids:
            return 0
        result = await self._s.execute(
            text(
                "UPDATE bot_memories SET invalid_at = now(), superseded_by = :by, "
                "updated_at = now() WHERE bot_id = :bot AND id = ANY(:ids) "
                "AND invalid_at IS NULL"
            ),
            {"bot": bot_id, "ids": memory_ids, "by": by},
        )
        return int(getattr(result, "rowcount", 0) or 0)

    async def mark_consolidated(self, bot_id: uuid.UUID, memory_ids: list[uuid.UUID]) -> None:
        """Diary lines the between-turns review has folded into facts."""
        if memory_ids:
            await self._s.execute(
                text(
                    "UPDATE bot_memories SET consolidated_at = now() "
                    "WHERE bot_id = :bot AND id = ANY(:ids)"
                ),
                {"bot": bot_id, "ids": memory_ids},
            )

    async def update_memory(
        self, bot_id: uuid.UUID, memory_id: uuid.UUID, fields: dict[str, Any]
    ) -> bool:
        allowed = {
            "kind",
            "content",
            "importance",
            "pinned",
            "source_kind",
            "source_name",
            "subject",
            "aspect",
        }
        unknown = set(fields) - allowed
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return True
        assignments = ", ".join(f"{name} = :{name}" for name in sorted(fields))
        result = await self._s.execute(
            text(
                f"UPDATE bot_memories SET {assignments}, updated_at = now() "
                "WHERE id = :id AND bot_id = :bot"
            ),
            {**fields, "id": memory_id, "bot": bot_id},
        )
        return bool(getattr(result, "rowcount", 0))

    async def reinforce_memory(
        self, bot_id: uuid.UUID, memory_id: uuid.UUID, importance: int
    ) -> None:
        """Saving what is already known: the memory gets more important, and fresh."""
        await self._s.execute(
            text(
                """
                UPDATE bot_memories
                   SET importance = GREATEST(importance, :importance),
                       recall_count = recall_count + 1, last_recalled_at = now(),
                       updated_at = now()
                 WHERE id = :id AND bot_id = :bot
                """
            ),
            {"id": memory_id, "bot": bot_id, "importance": importance},
        )

    async def team_skills(self, bot_id: uuid.UUID) -> list[BotMemoryRow]:
        """Skill memories of the other bots that work for the same person — the same
        organization and owner as this one. `source_name` is the bot that learned it.

        Skills only: how a site works is the same for every bot that uses it, while a
        bot's preferences, people and diary are its own."""
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT m.id, m.bot_id, m.kind, m.content, m.importance, m.pinned,
                           'team' AS source_kind, b.name AS source_name, m.recall_count,
                           m.last_recalled_at, m.created_at, m.updated_at, m.subject,
                           m.aspect, m.invalid_at, m.superseded_by, m.source_ref,
                           m.consolidated_at
                      FROM bot_memories m
                      JOIN bots b ON b.id = m.bot_id
                      JOIN bots me ON me.id = :bot
                     WHERE m.kind = 'skill' AND m.invalid_at IS NULL
                       AND b.id <> me.id
                       AND b.organization_id = me.organization_id
                       AND b.owner_member_id IS NOT DISTINCT FROM me.owner_member_id
                     ORDER BY m.created_at
                    """
                ),
                {"bot": bot_id},
            )
        ).all()
        return [_memory(r) for r in rows]

    async def mark_recalled(self, bot_id: uuid.UUID, memory_ids: list[uuid.UUID]) -> None:
        if not memory_ids:
            return
        await self._s.execute(
            text(
                """
                UPDATE bot_memories
                   SET recall_count = recall_count + 1, last_recalled_at = now()
                 WHERE bot_id = :bot AND id = ANY(:ids)
                """
            ),
            {"bot": bot_id, "ids": memory_ids},
        )

    async def delete_memories(self, bot_id: uuid.UUID, memory_ids: list[uuid.UUID]) -> int:
        if not memory_ids:
            return 0
        result = await self._s.execute(
            text("DELETE FROM bot_memories WHERE bot_id = :bot AND id = ANY(:ids)"),
            {"bot": bot_id, "ids": memory_ids},
        )
        return int(getattr(result, "rowcount", 0) or 0)

    async def clear_memories(self, bot_id: uuid.UUID) -> int:
        result = await self._s.execute(
            text("DELETE FROM bot_memories WHERE bot_id = :bot"), {"bot": bot_id}
        )
        return int(getattr(result, "rowcount", 0) or 0)

    async def memory_counts(self, organization_id: OrganizationId) -> dict[uuid.UUID, int]:
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT m.bot_id, count(*) AS n FROM bot_memories m
                      JOIN bots b ON b.id = m.bot_id
                     WHERE b.organization_id = :org AND b.deleted_at IS NULL
                     GROUP BY m.bot_id
                    """
                ),
                {"org": organization_id},
            )
        ).all()
        return {r.bot_id: int(r.n) for r in rows}

    async def search_bot_messages(
        self, bot_id: uuid.UUID, query: str, limit: int = 6
    ) -> list[BotMessageRow]:
        """One bot's own past conversation — `recall` reaching past its context window."""
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT id, seq, bot_id, role, content, payload, run_id, reply_to,
                           created_at
                      FROM bot_messages
                     WHERE bot_id = :bot AND role IN ('user', 'bot') AND content ILIKE :q
                     ORDER BY seq DESC
                     LIMIT :limit
                    """
                ),
                {"bot": bot_id, "q": f"%{_escape_like(query)}%", "limit": limit},
            )
        ).all()
        return [_message(r) for r in rows]

    # --- messages ------------------------------------------------------------------

    async def add_message(
        self,
        message_id: uuid.UUID,
        bot_id: uuid.UUID,
        *,
        role: str,
        content: str,
        payload: dict[str, Any] | None = None,
        run_id: uuid.UUID | None = None,
        reply_to: uuid.UUID | None = None,
        conversation_id: uuid.UUID | None = None,
    ) -> bool:
        """Insert one message. False when it already existed (a replayed node).

        Without `conversation_id` it goes where it belongs: another agent's message to
        the bot's thread with that agent (migration 083); a run's message to the
        conversation the run was started in (`bot_run_links`), whatever the bot's
        current chat is by now; its person's to their current chat."""
        peer = bool((payload or {}).get("peer"))
        conversation = conversation_id
        if conversation is None and run_id is not None:
            conversation = await self.run_conversation(run_id, bot_id=bot_id)
        if conversation is None:
            sender = (payload or {}).get("from_bot_id") if peer else None
            conversation = await self._conversation_for(
                bot_id, role, peer_bot=uuid.UUID(str(sender)) if sender else None, peer=peer
            )
        result = await self._s.execute(
            text(
                """
                INSERT INTO bot_messages (id, bot_id, role, content, payload, run_id, reply_to,
                                          conversation_id)
                VALUES (:id, :bot, :role, :content, CAST(:payload AS jsonb), :run, :reply,
                        :conversation)
                ON CONFLICT (id) DO NOTHING
                """
            ),
            {
                "id": message_id,
                "bot": bot_id,
                "role": role,
                "content": content,
                "payload": json.dumps(payload or {}, default=str),
                "run": run_id,
                "reply": reply_to,
                "conversation": conversation,
            },
        )
        added = bool(getattr(result, "rowcount", 0))
        if added and conversation is not None:
            # A chat is titled by the first thing its person said in it.
            await self._s.execute(
                text(
                    """
                    UPDATE bot_conversations
                       SET updated_at = now(),
                           title = CASE WHEN title = '' AND :titled THEN left(:content, 80)
                                        ELSE title END
                     WHERE id = :conversation
                    """
                ),
                {
                    "conversation": conversation,
                    "titled": role == "user" and not peer,
                    "content": " ".join(content.split()),
                },
            )
        return added

    # --- conversations (migration 067) ----------------------------------------------

    async def _conversation_for(
        self, bot_id: uuid.UUID, role: str, *, peer: bool, peer_bot: uuid.UUID | None = None
    ) -> uuid.UUID:
        if peer:
            return await self.peer_conversation(bot_id, peer_bot)
        row = (
            await self._s.execute(
                text("SELECT conversation_id, working_conversation_id FROM bots WHERE id = :bot"),
                {"bot": bot_id},
            )
        ).first()
        current = None if row is None else row.conversation_id
        working = None if row is None else row.working_conversation_id
        found = current if role == "user" else (working or current)
        return found or await self.new_conversation(bot_id)

    async def new_conversation(
        self, bot_id: uuid.UUID, conversation_id: uuid.UUID | None = None
    ) -> uuid.UUID:
        """Start a new chat with the bot's person and make it their current one. The
        turn already running, if any, finishes in the chat it started in."""
        new = conversation_id or uuid.uuid4()
        await self._s.execute(
            text(
                "INSERT INTO bot_conversations (id, bot_id, kind) VALUES (:id, :bot, 'chat') "
                "ON CONFLICT (id) DO NOTHING"
            ),
            {"id": new, "bot": bot_id},
        )
        await self._s.execute(
            text(
                "UPDATE bots SET conversation_id = :id, "
                "working_conversation_id = COALESCE(working_conversation_id, :id) "
                "WHERE id = :bot"
            ),
            {"id": new, "bot": bot_id},
        )
        return new

    async def peer_conversation(
        self, bot_id: uuid.UUID, peer_bot_id: uuid.UUID | None
    ) -> uuid.UUID:
        """The bot's thread with one other agent, made the first time either writes.
        None is the thread of messages whose sender is not known."""
        if peer_bot_id is None:
            found = (
                await self._s.execute(
                    text(
                        "SELECT id FROM bot_conversations WHERE bot_id = :bot AND kind = 'peer' "
                        "AND peer_bot_id IS NULL ORDER BY created_at LIMIT 1"
                    ),
                    {"bot": bot_id},
                )
            ).scalar_one_or_none()
            if found is not None:
                return uuid.UUID(str(found))
            new = uuid.uuid4()
            await self._s.execute(
                text(
                    "INSERT INTO bot_conversations (id, bot_id, kind, title) "
                    "VALUES (:id, :bot, 'peer', 'Earlier messages')"
                ),
                {"id": new, "bot": bot_id},
            )
            return new
        await self._s.execute(
            text(
                "INSERT INTO bot_conversations (id, bot_id, kind, peer_bot_id) "
                "VALUES (:id, :bot, 'peer', :peer) "
                "ON CONFLICT (bot_id, peer_bot_id) WHERE kind = 'peer' AND peer_bot_id IS NOT NULL "
                "DO NOTHING"
            ),
            {"id": uuid.uuid4(), "bot": bot_id, "peer": peer_bot_id},
        )
        found = (
            await self._s.execute(
                text(
                    "SELECT id FROM bot_conversations "
                    "WHERE bot_id = :bot AND kind = 'peer' AND peer_bot_id = :peer"
                ),
                {"bot": bot_id, "peer": peer_bot_id},
            )
        ).scalar_one()
        return uuid.UUID(str(found))

    async def get_conversation(self, conversation_id: uuid.UUID) -> ConversationRow | None:
        rows = await self._conversation_rows("c.id = :id", {"id": conversation_id})
        return rows[0] if rows else None

    async def set_summary(self, conversation_id: uuid.UUID, summary: str, upto_seq: int) -> None:
        await self._s.execute(
            text("UPDATE bot_conversations SET summary = :s, summary_seq = :seq WHERE id = :id"),
            {"id": conversation_id, "s": summary, "seq": upto_seq},
        )

    # --- runs pinned to a conversation (migration 083) -----------------------------------

    async def link_run(
        self,
        run_id: uuid.UUID,
        bot_id: uuid.UUID,
        conversation_id: uuid.UUID | None,
        *,
        request_id: uuid.UUID | None = None,
        source: str = "person",
    ) -> None:
        """Pin a run to the conversation it was started in. The first pin wins: a
        replayed start, or the graph confirming the pin, changes nothing."""
        await self._s.execute(
            text(
                "INSERT INTO bot_run_links (run_id, bot_id, conversation_id, request_id, source) "
                "VALUES (:run, :bot, :conv, :req, :source) ON CONFLICT (run_id) DO NOTHING"
            ),
            {
                "run": run_id,
                "bot": bot_id,
                "conv": conversation_id,
                "req": request_id,
                "source": source,
            },
        )

    async def run_link(self, run_id: uuid.UUID) -> RunLinkRow | None:
        row = (
            await self._s.execute(
                text(
                    "SELECT run_id, bot_id, conversation_id, request_id, source, outcome, "
                    "acknowledged_at, created_at FROM bot_run_links WHERE run_id = :run"
                ),
                {"run": run_id},
            )
        ).first()
        return None if row is None else RunLinkRow(**row._mapping)

    async def run_conversation(
        self, run_id: uuid.UUID, *, bot_id: uuid.UUID | None = None
    ) -> uuid.UUID | None:
        """The conversation `run_id` was pinned to. With `bot_id`, only if that
        conversation is the bot's own: a relayed answer carries the answering bot's run,
        and must never be filed into the answering bot's conversation."""
        return (
            await self._s.execute(
                text(
                    "SELECT l.conversation_id FROM bot_run_links l "
                    "JOIN bot_conversations c ON c.id = l.conversation_id "
                    "WHERE l.run_id = :run "
                    "AND (CAST(:bot AS uuid) IS NULL OR c.bot_id = :bot)"
                ),
                {"run": run_id, "bot": bot_id},
            )
        ).scalar_one_or_none()

    async def set_run_outcome(
        self, run_id: uuid.UUID, outcome: str, *, acknowledged: bool = False
    ) -> None:
        await self._s.execute(
            text(
                "UPDATE bot_run_links SET outcome = :o, "
                "acknowledged_at = CASE WHEN :ack THEN now() ELSE NULL END WHERE run_id = :run"
            ),
            {"run": run_id, "o": outcome, "ack": acknowledged},
        )

    async def acknowledge_runs(self, bot_id: uuid.UUID) -> None:
        """The person has seen the bot's failures: they stop counting as waiting on them."""
        await self._s.execute(
            text(
                "UPDATE bot_run_links SET acknowledged_at = now() "
                "WHERE bot_id = :bot AND acknowledged_at IS NULL AND outcome <> ''"
            ),
            {"bot": bot_id},
        )

    async def unanswered_question(self, bot_id: uuid.UUID) -> BotMessageRow | None:
        """The bot's latest question to its person (`ask_user`) that the person has not
        answered in that conversation since."""
        found = [
            m for m in await self.waiting_on_person(bot_id) if m.payload.get("kind") == "ask_user"
        ]
        return found[0] if found else None

    async def waiting_on_person(self, bot_id: uuid.UUID) -> list[BotMessageRow]:
        """What the bot said that waits on its person, latest first: a question
        (`ask_user`), or a turn that stopped and can be resumed (`resume` — out of
        steps, blocked, failed, stopped unexpectedly, a missed event). One per
        conversation, the latest; done once the person writes in that chat after it,
        or it is resolved (Continue, Retry, Dismiss)."""
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT DISTINCT ON (q.conversation_id)
                           q.id, q.seq, q.bot_id, q.role, q.content, q.payload, q.run_id,
                           q.reply_to, q.created_at, q.conversation_id
                      FROM bot_messages q
                     WHERE q.bot_id = :bot AND q.role IN ('bot', 'error')
                       AND (q.payload->>'kind' = 'ask_user' OR q.payload ? 'resume')
                       AND q.payload->>'resolved' IS NULL
                       AND NOT EXISTS (
                           SELECT 1 FROM bot_messages a
                            WHERE a.conversation_id = q.conversation_id AND a.seq > q.seq
                              AND a.role = 'user'
                              AND COALESCE(a.payload->>'peer', 'false') <> 'true'
                              -- A board notice lands in the chat as a user message,
                              -- but it is not the person answering.
                              AND COALESCE(a.payload->>'task_notice', 'false') <> 'true')
                       AND NOT EXISTS (
                           SELECT 1 FROM bot_messages later
                            WHERE later.conversation_id = q.conversation_id
                              AND later.seq > q.seq AND later.role = 'bot'
                              AND later.payload->>'kind' IN ('reply', 'check_back'))
                     ORDER BY q.conversation_id, q.seq DESC
                    """
                ),
                {"bot": bot_id},
            )
        ).all()
        return sorted((_message(r) for r in rows), key=lambda m: -m.seq)

    async def resolve_message(self, message_id: uuid.UUID, how: str) -> bool:
        """Mark a waiting message dealt with (`waiting_on_person` stops listing it)."""
        result = await self._s.execute(
            text(
                "UPDATE bot_messages SET payload = payload || jsonb_build_object('resolved', "
                "CAST(:how AS text)) WHERE id = :id AND payload->>'resolved' IS NULL"
            ),
            {"id": message_id, "how": how},
        )
        return bool(getattr(result, "rowcount", 0))

    async def unacknowledged_failures(self, bot_id: uuid.UUID) -> list[RunLinkRow]:
        rows = (
            await self._s.execute(
                text(
                    "SELECT run_id, bot_id, conversation_id, request_id, source, outcome, "
                    "acknowledged_at, created_at FROM bot_run_links "
                    "WHERE bot_id = :bot AND acknowledged_at IS NULL "
                    "AND outcome IN ('failed', 'abandoned') ORDER BY created_at DESC"
                ),
                {"bot": bot_id},
            )
        ).all()
        return [RunLinkRow(**r._mapping) for r in rows]

    async def conversations(self, bot_id: uuid.UUID) -> list[ConversationRow]:
        """Every conversation the bot has, the latest first, each with how many things
        were said in it and the last of them."""
        return await self._conversation_rows("c.bot_id = :bot", {"bot": bot_id})

    async def _conversation_rows(self, where: str, params: dict[str, Any]) -> list[ConversationRow]:
        rows = (
            await self._s.execute(
                text(
                    f"""
                    SELECT c.id, c.bot_id, c.kind, c.title, c.created_at, c.updated_at,
                           c.peer_bot_id, c.summary, c.summary_seq,
                           COALESCE(p.name, '') AS peer_name,
                           (SELECT count(*) FROM bot_messages m
                             WHERE m.conversation_id = c.id
                               AND m.role IN ('user', 'bot')) AS messages,
                           COALESCE((SELECT m.content FROM bot_messages m
                                      WHERE m.conversation_id = c.id
                                        AND m.role IN ('user', 'bot')
                                      ORDER BY m.seq DESC LIMIT 1), '') AS last
                      FROM bot_conversations c
                      LEFT JOIN bots p ON p.id = c.peer_bot_id
                     WHERE {where}
                     ORDER BY c.updated_at DESC
                    """
                ),
                params,
            )
        ).all()
        return [
            ConversationRow(
                id=r.id,
                bot_id=r.bot_id,
                kind=r.kind,
                title=r.title,
                created_at=r.created_at,
                updated_at=r.updated_at,
                messages=int(r.messages),
                last=r.last,
                peer_bot_id=r.peer_bot_id,
                peer_name=r.peer_name,
                summary=r.summary,
                summary_seq=int(r.summary_seq),
            )
            for r in rows
        ]

    async def open_conversation(self, bot_id: uuid.UUID, conversation_id: uuid.UUID) -> bool:
        """Make one of the bot's chats its person's current one again. False when it is
        not one of this bot's chats."""
        result = await self._s.execute(
            text(
                "UPDATE bots SET conversation_id = :id WHERE id = :bot AND EXISTS ("
                "SELECT 1 FROM bot_conversations c WHERE c.id = :id AND c.bot_id = :bot "
                "AND c.kind = 'chat')"
            ),
            {"id": conversation_id, "bot": bot_id},
        )
        return bool(getattr(result, "rowcount", 0))

    async def delete_chat(self, bot_id: uuid.UUID, conversation_id: uuid.UUID) -> bool:
        """Delete one of the bot's chats with its person: its messages, their reactions and
        the chat itself. False when it is not one of this bot's chats (the inner
        conversation, where other agents write, is not the person's to delete). Were it
        the current chat, the next message starts a new one."""
        found = (
            await self._s.execute(
                text(
                    "SELECT 1 FROM bot_conversations "
                    "WHERE id = :id AND bot_id = :bot AND kind = 'chat'"
                ),
                {"id": conversation_id, "bot": bot_id},
            )
        ).first()
        if found is None:
            return False
        params = {"id": conversation_id, "bot": bot_id}
        await self._s.execute(
            text(
                "DELETE FROM bot_reactions WHERE message_id IN ("
                "SELECT id FROM bot_messages WHERE bot_id = :bot AND conversation_id = :id)"
            ),
            params,
        )
        await self._s.execute(
            text("DELETE FROM bot_messages WHERE bot_id = :bot AND conversation_id = :id"),
            params,
        )
        await self._s.execute(
            text("DELETE FROM bot_conversations WHERE id = :id AND bot_id = :bot"), params
        )
        await self._s.execute(
            text(
                "UPDATE bots SET "
                "conversation_id = NULLIF(conversation_id, :id), "
                "working_conversation_id = NULLIF(working_conversation_id, :id) "
                "WHERE id = :bot"
            ),
            params,
        )
        return True

    async def set_working(self, bot_id: uuid.UUID, conversation_id: uuid.UUID) -> None:
        """The conversation the bot's turn is in, set as the turn starts."""
        await self._s.execute(
            text("UPDATE bots SET working_conversation_id = :id WHERE id = :bot"),
            {"id": conversation_id, "bot": bot_id},
        )

    async def get_message(self, message_id: uuid.UUID) -> BotMessageRow | None:
        row = (
            await self._s.execute(
                text(
                    "SELECT id, seq, bot_id, role, content, payload, run_id, reply_to, "
                    "created_at, conversation_id FROM bot_messages WHERE id = :id"
                ),
                {"id": message_id},
            )
        ).first()
        return None if row is None else _message(row)

    async def message_conversation(self, message_id: uuid.UUID) -> uuid.UUID | None:
        return (
            await self._s.execute(
                text("SELECT conversation_id FROM bot_messages WHERE id = :id"),
                {"id": message_id},
            )
        ).scalar_one_or_none()

    async def current_chat(self, bot_id: uuid.UUID) -> uuid.UUID:
        """The person's current chat with the bot, made if it has none yet."""
        found = (
            await self._s.execute(
                text("SELECT conversation_id FROM bots WHERE id = :bot"), {"bot": bot_id}
            )
        ).scalar_one_or_none()
        return found or await self.new_conversation(bot_id)

    async def messages(
        self,
        bot_id: uuid.UUID,
        *,
        after_seq: int = 0,
        limit: int = 500,
        conversation_id: uuid.UUID | None = None,
    ) -> list[BotMessageRow]:
        """The bot's messages after `after_seq` — all of them, or one conversation's."""
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT id, seq, bot_id, role, content, payload, run_id, reply_to,
                           created_at, conversation_id
                      FROM bot_messages
                     WHERE bot_id = :bot AND seq > :after
                       AND (CAST(:conversation AS uuid) IS NULL
                            OR conversation_id = :conversation)
                     ORDER BY seq ASC
                     LIMIT :limit
                    """
                ),
                {
                    "bot": bot_id,
                    "after": after_seq,
                    "limit": limit,
                    "conversation": conversation_id,
                },
            )
        ).all()
        return [_message(r) for r in rows]

    async def recent_conversation(
        self,
        bot_id: uuid.UUID,
        limit: int,
        conversation_id: uuid.UUID | None = None,
        *,
        after_seq: int = 0,
    ) -> list[BotMessageRow]:
        """The last `limit` person/bot messages of `conversation_id` — by default the
        conversation the bot's turn is in — oldest first; a new chat starts with nothing
        said. Activity is excluded: a run reads what was *said*, not every click of
        every earlier run. `after_seq` leaves out what a thread's summary covers."""
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT * FROM (
                        SELECT id, seq, bot_id, role, content, payload, run_id, reply_to,
                               created_at, conversation_id
                          FROM bot_messages
                         WHERE bot_id = :bot AND role IN ('user', 'bot') AND seq > :after
                           AND conversation_id IS NOT DISTINCT FROM COALESCE(
                               CAST(:conversation AS uuid),
                               (SELECT COALESCE(b.working_conversation_id, b.conversation_id)
                                  FROM bots b WHERE b.id = :bot))
                         ORDER BY seq DESC
                         LIMIT :limit
                    ) recent ORDER BY seq ASC
                    """
                ),
                {
                    "bot": bot_id,
                    "limit": limit,
                    "conversation": conversation_id,
                    "after": after_seq,
                },
            )
        ).all()
        return [_message(r) for r in rows]

    async def ledger_rows(
        self, bot_id: uuid.UUID, since: datetime, scan: int
    ) -> list[tuple[datetime, dict[str, Any]]]:
        """What the bot's activity lines recorded in its ledger (`domain.ledger`) since
        `since`, oldest first — from every conversation of its: what went out went out,
        whichever chat asked for it. Only its newest `scan` messages are searched (the
        `bot_id, seq` index), so a long history costs nothing."""
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT created_at, payload -> 'ledger' AS ledger FROM (
                        SELECT seq, created_at, payload FROM bot_messages
                         WHERE bot_id = :bot ORDER BY seq DESC LIMIT :scan
                    ) recent
                    WHERE created_at > :since AND payload -> 'ledger' IS NOT NULL
                    ORDER BY seq ASC
                    """
                ),
                {"bot": bot_id, "scan": scan, "since": since},
            )
        ).all()
        return [(r.created_at, dict(r.ledger)) for r in rows if isinstance(r.ledger, dict)]

    async def person_messages_after(
        self, bot_id: uuid.UUID, seq: int, conversation_id: uuid.UUID | None = None
    ) -> list[BotMessageRow]:
        """The person's messages after `seq`, oldest first — in one conversation when
        given, so another agent's message in a peer thread is not taken for the person
        saying more in their chat."""
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT id, seq, bot_id, role, content, payload, run_id, reply_to, created_at
                      FROM bot_messages
                     WHERE bot_id = :bot AND role = 'user' AND seq > :seq
                       AND (CAST(:conversation AS uuid) IS NULL
                            OR conversation_id = :conversation)
                       AND COALESCE(payload->>'peer', 'false') <> 'true'
                     ORDER BY seq ASC
                    """
                ),
                {"bot": bot_id, "seq": seq, "conversation": conversation_id},
            )
        ).all()
        return [_message(r) for r in rows]

    async def last_message_per_bot(
        self, organization_id: OrganizationId
    ) -> dict[uuid.UUID, BotMessageRow]:
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT DISTINCT ON (m.bot_id)
                           m.id, m.seq, m.bot_id, m.role, m.content, m.payload, m.run_id,
                           m.reply_to, m.created_at
                      FROM bot_messages m JOIN bots b ON b.id = m.bot_id
                     WHERE b.organization_id = :org AND m.role IN ('user', 'bot', 'approval')
                       -- What lists show is the person's current chat, never the inner one.
                       AND m.conversation_id IS NOT DISTINCT FROM b.conversation_id
                     ORDER BY m.bot_id, m.seq DESC
                    """
                ),
                {"org": organization_id},
            )
        ).all()
        return {r.bot_id: _message(r) for r in rows}

    async def search(
        self, organization_id: OrganizationId, query: str, limit: int = 30
    ) -> list[BotMessageRow]:
        rows = (
            await self._s.execute(
                text(
                    """
                    SELECT m.id, m.seq, m.bot_id, m.role, m.content, m.payload, m.run_id,
                           m.reply_to, m.created_at
                      FROM bot_messages m JOIN bots b ON b.id = m.bot_id
                     WHERE b.organization_id = :org AND b.deleted_at IS NULL
                       AND m.role IN ('user', 'bot')
                       AND m.content ILIKE :q
                     ORDER BY m.seq DESC
                     LIMIT :limit
                    """
                ),
                {"org": organization_id, "q": f"%{_escape_like(query)}%", "limit": limit},
            )
        ).all()
        return [_message(r) for r in rows]

    # --- rules ---------------------------------------------------------------------

    async def rules(self, bot_id: uuid.UUID) -> list[BotRuleRow]:
        rows = (
            await self._s.execute(
                text(
                    "SELECT id, bot_id, action_type, host, decision, created_at "
                    "FROM bot_rules WHERE bot_id = :bot ORDER BY created_at"
                ),
                {"bot": bot_id},
            )
        ).all()
        return [
            BotRuleRow(
                id=r.id,
                bot_id=r.bot_id,
                action_type=r.action_type,
                host=r.host,
                decision=r.decision,
                created_at=r.created_at,
            )
            for r in rows
        ]

    async def put_rule(
        self, bot_id: uuid.UUID, action_type: str, host: str, decision: str
    ) -> uuid.UUID:
        rule_id = uuid.uuid4()
        row = (
            await self._s.execute(
                text(
                    """
                    INSERT INTO bot_rules (id, bot_id, action_type, host, decision)
                    VALUES (:id, :bot, :action, :host, :decision)
                    ON CONFLICT ON CONSTRAINT uq_bot_rule
                    DO UPDATE SET decision = EXCLUDED.decision
                    RETURNING id
                    """
                ),
                {
                    "id": rule_id,
                    "bot": bot_id,
                    "action": action_type,
                    "host": host,
                    "decision": decision,
                },
            )
        ).one()
        return uuid.UUID(str(row.id))

    async def delete_rule(self, bot_id: uuid.UUID, rule_id: uuid.UUID) -> None:
        await self._s.execute(
            text("DELETE FROM bot_rules WHERE id = :id AND bot_id = :bot"),
            {"id": rule_id, "bot": bot_id},
        )

    async def copy_rules(self, source: uuid.UUID, target: uuid.UUID) -> None:
        await self._s.execute(
            text(
                """
                INSERT INTO bot_rules (id, bot_id, action_type, host, decision)
                SELECT gen_random_uuid(), :target, action_type, host, decision
                  FROM bot_rules WHERE bot_id = :source
                """
            ),
            {"source": source, "target": target},
        )

    # --- pending actions -----------------------------------------------------------

    async def add_pending(
        self,
        pending_id: uuid.UUID,
        bot_id: uuid.UUID,
        *,
        run_id: uuid.UUID | None,
        action: dict[str, Any],
        reason: str,
    ) -> None:
        await self._s.execute(
            text(
                """
                INSERT INTO bot_pending_actions (id, bot_id, run_id, action, reason)
                VALUES (:id, :bot, :run, CAST(:action AS jsonb), :reason)
                ON CONFLICT (id) DO NOTHING
                """
            ),
            {
                "id": pending_id,
                "bot": bot_id,
                "run": run_id,
                "action": json.dumps(action, default=str),
                "reason": reason,
            },
        )

    async def get_pending(self, pending_id: uuid.UUID) -> BotPendingRow | None:
        row = (
            await self._s.execute(
                text(
                    "SELECT id, bot_id, run_id, action, reason, status, scope, created_at, "
                    "decided_at FROM bot_pending_actions WHERE id = :id"
                ),
                {"id": pending_id},
            )
        ).one_or_none()
        return None if row is None else _pending(row)

    async def live_pending(self, bot_id: uuid.UUID) -> list[BotPendingRow]:
        rows = (
            await self._s.execute(
                text(
                    "SELECT id, bot_id, run_id, action, reason, status, scope, created_at, "
                    "decided_at FROM bot_pending_actions "
                    "WHERE bot_id = :bot AND status = 'pending' ORDER BY created_at"
                ),
                {"bot": bot_id},
            )
        ).all()
        return [_pending(r) for r in rows]

    async def decide_pending(
        self, pending_id: uuid.UUID, *, status: str, scope: str | None
    ) -> bool:
        """Conditional on still being pending, so two clicks cannot both win."""
        result = await self._s.execute(
            text(
                """
                UPDATE bot_pending_actions
                   SET status = :status, scope = :scope, decided_at = now()
                 WHERE id = :id AND status = 'pending'
                """
            ),
            {"id": pending_id, "status": status, "scope": scope},
        )
        return bool(getattr(result, "rowcount", 0))

    async def expire_pending(
        self, bot_id: uuid.UUID, conversation_id: uuid.UUID | None = None
    ) -> None:
        """A new instruction from the person supersedes whatever was waiting — in the
        conversation it was given in, when one is named: a message in the person's chat
        does not cancel an approval the bot asked for while working for another agent,
        nor a group post a card in the bot's own chat (migration 083). A card whose run
        was never pinned to a conversation goes, as before."""
        await self._s.execute(
            text(
                "UPDATE bot_pending_actions p SET status = 'expired', decided_at = now() "
                "WHERE p.bot_id = :bot AND p.status = 'pending' "
                f"AND {SAME_CONVERSATION.format(alias='p')}"
            ),
            {"bot": bot_id, "conv": conversation_id},
        )

    async def run_conversations(self, run_ids: list[uuid.UUID]) -> dict[uuid.UUID, uuid.UUID]:
        """The conversation each of these runs was pinned to, where it was."""
        if not run_ids:
            return {}
        rows = (
            await self._s.execute(
                text(
                    "SELECT run_id, conversation_id FROM bot_run_links "
                    "WHERE run_id = ANY(:ids) AND conversation_id IS NOT NULL"
                ),
                {"ids": run_ids},
            )
        ).all()
        return {r.run_id: r.conversation_id for r in rows}


SAME_CONVERSATION = (
    "(CAST(:conv AS uuid) IS NULL OR NOT EXISTS (SELECT 1 FROM bot_run_links l "
    "WHERE l.run_id = {alias}.run_id AND l.conversation_id IS DISTINCT FROM CAST(:conv AS uuid)))"
)
"""A card belongs to conversation `:conv` — or to none we know of. Shared by the vault."""


def _escape_like(value: str) -> str:
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
