"""Projects: a person's bot teams gathered around one piece of ongoing work.

See migration 063. Which bots are in a project lives on the bots themselves
(`bots.project_id`, set for a whole team at once by `BotRepository.set_project`)."""

from __future__ import annotations

import json
import uuid
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from runtime.domain.ids import OrganizationId

_PROJECT = (
    "id, organization_id, owner_member_id, name, description, instructions, pinned, "
    "created_at, updated_at, permissions, settings"
)
_TASK = (
    "id, project_id, number, title, detail, status, owner_bot_id, created_by, notes, "
    "due_at, created_at, updated_at, done_at, last_activity_at, nudged_at, escalated_at, "
    "review_rounds, block_reason"
)

EDITABLE = frozenset({"name", "description", "instructions", "pinned"})
TASK_EDITABLE = frozenset({"title", "detail", "status", "owner_bot_id", "notes", "due_at"})
TASK_FOLLOW_UP = frozenset(
    {"nudged_at", "escalated_at", "review_rounds", "block_reason", "last_activity_at"}
)
"""What the follow-ups (`runtime.task_watch`) and review rounds keep on a task."""


@dataclass(frozen=True, slots=True)
class ProjectRow:
    id: uuid.UUID
    organization_id: OrganizationId
    owner_member_id: uuid.UUID | None
    """The member whose project this is; None when nobody signs in, which is everyone's."""
    name: str
    description: str
    instructions: str
    """What every bot in the project works under, alongside its own brief."""
    pinned: bool
    created_at: datetime
    updated_at: datetime
    permissions: dict[str, Any] | None = None
    """The project's changes to what each role may do (migration 068, `domain.roles`)."""
    settings: dict[str, Any] | None = None
    """How its agents work together (migration 083, `domain.collab`): only what was set."""


@dataclass(frozen=True, slots=True)
class TeamMemoryRow:
    """One thing a project's agents know together (`project_memories`, migration 071)."""

    id: uuid.UUID
    project_id: uuid.UUID
    content: str
    importance: int
    author_bot_id: uuid.UUID | None
    author_name: str
    subject: str
    aspect: str
    invalid_at: datetime | None
    superseded_by: uuid.UUID | None
    source_ref: dict[str, Any]
    created_at: datetime


_TEAM_MEMORY = (
    "id, project_id, content, importance, author_bot_id, author_name, subject, aspect, "
    "invalid_at, superseded_by, source_ref, created_at"
)


def _team_memory(row: Any) -> TeamMemoryRow:
    return TeamMemoryRow(
        id=row.id,
        project_id=row.project_id,
        content=row.content,
        importance=int(row.importance),
        author_bot_id=row.author_bot_id,
        author_name=row.author_name,
        subject=row.subject,
        aspect=row.aspect,
        invalid_at=row.invalid_at,
        superseded_by=row.superseded_by,
        source_ref=dict(row.source_ref or {}),
        created_at=row.created_at,
    )


@dataclass(frozen=True, slots=True)
class TaskRow:
    """A task on a project's board (migration 068)."""

    id: uuid.UUID
    project_id: uuid.UUID
    number: int
    """Its number on the board — #1, #2 — which is how agents and people name it."""
    title: str
    detail: str
    status: str
    owner_bot_id: uuid.UUID | None
    created_by: str
    notes: str
    due_at: datetime | None
    created_at: datetime
    updated_at: datetime
    done_at: datetime | None
    last_activity_at: datetime | None = None
    """When anyone last touched it — the owner's run, a person, a notice (migration 083)."""
    nudged_at: datetime | None = None
    escalated_at: datetime | None = None
    review_rounds: int = 0
    block_reason: str = ""


def _task(r: Any) -> TaskRow:
    return TaskRow(
        id=r.id,
        project_id=r.project_id,
        number=int(r.number),
        title=r.title,
        detail=r.detail,
        status=r.status,
        owner_bot_id=r.owner_bot_id,
        created_by=r.created_by,
        notes=r.notes,
        due_at=r.due_at,
        created_at=r.created_at,
        updated_at=r.updated_at,
        done_at=r.done_at,
        last_activity_at=getattr(r, "last_activity_at", None),
        nudged_at=getattr(r, "nudged_at", None),
        escalated_at=getattr(r, "escalated_at", None),
        review_rounds=int(getattr(r, "review_rounds", 0) or 0),
        block_reason=getattr(r, "block_reason", "") or "",
    )


def _project(r: Any) -> ProjectRow:
    return ProjectRow(
        id=r.id,
        organization_id=OrganizationId(r.organization_id),
        owner_member_id=r.owner_member_id,
        name=r.name,
        description=r.description,
        instructions=r.instructions,
        pinned=bool(r.pinned),
        created_at=r.created_at,
        updated_at=r.updated_at,
        permissions=dict(getattr(r, "permissions", None) or {}),
        settings=dict(getattr(r, "settings", None) or {}),
    )


class ProjectRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    async def create(
        self,
        project_id: uuid.UUID,
        organization_id: OrganizationId,
        *,
        name: str,
        description: str = "",
        instructions: str = "",
        owner_member_id: uuid.UUID | None = None,
    ) -> None:
        await self._s.execute(
            text(
                "INSERT INTO bot_projects (id, organization_id, owner_member_id, name, description,"
                " instructions) VALUES (:id, :org, :owner, :name, :description, :instructions)"
            ),
            {
                "id": project_id,
                "org": organization_id,
                "owner": owner_member_id,
                "name": name,
                "description": description,
                "instructions": instructions,
            },
        )

    async def get(self, project_id: uuid.UUID) -> ProjectRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_PROJECT} FROM bot_projects WHERE id = :id AND deleted_at IS NULL"),
                {"id": project_id},
            )
        ).first()
        return _project(row) if row else None

    async def list_for(
        self, organization_id: OrganizationId, owner_member_id: uuid.UUID | None
    ) -> list[ProjectRow]:
        """A person's projects, pinned first, then the most recently active. With no
        members (`owner_member_id` None) that is every project in the organization."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_PROJECT} FROM bot_projects WHERE organization_id = :org "
                    "AND deleted_at IS NULL "
                    "AND (CAST(:owner AS uuid) IS NULL OR owner_member_id IS NULL "
                    "     OR owner_member_id = :owner) "
                    "ORDER BY pinned DESC, updated_at DESC"
                ),
                {"org": organization_id, "owner": owner_member_id},
            )
        ).all()
        return [_project(r) for r in rows]

    async def update(self, project_id: uuid.UUID, fields: dict[str, Any]) -> None:
        unknown = set(fields) - EDITABLE
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return
        sets = ", ".join(f"{name} = :{name}" for name in sorted(fields))
        await self._s.execute(
            text(f"UPDATE bot_projects SET {sets}, updated_at = now() WHERE id = :id"),
            {**fields, "id": project_id},
        )

    async def set_permissions(self, project_id: uuid.UUID, permissions: dict[str, Any]) -> None:
        await self._s.execute(
            text(
                "UPDATE bot_projects SET permissions = CAST(:p AS jsonb), updated_at = now() "
                "WHERE id = :id"
            ),
            {"p": json.dumps(permissions), "id": project_id},
        )

    # --- the task board ------------------------------------------------------------------

    async def add_task(
        self,
        task_id: uuid.UUID,
        project_id: uuid.UUID,
        *,
        title: str,
        detail: str = "",
        owner_bot_id: uuid.UUID | None = None,
        created_by: str = "",
        due_at: datetime | None = None,
    ) -> TaskRow:
        """Add a task, numbered next on its board. Idempotent per `task_id`."""
        await self._s.execute(
            text("SELECT pg_advisory_xact_lock(hashtext('project-tasks:' || CAST(:p AS text)))"),
            {"p": project_id},
        )
        await self._s.execute(
            text(
                """
                INSERT INTO bot_project_tasks (id, project_id, number, title, detail,
                                               owner_bot_id, created_by, due_at, status,
                                               last_activity_at)
                VALUES (:id, :p,
                        COALESCE((SELECT max(number) FROM bot_project_tasks
                                   WHERE project_id = :p), 0) + 1,
                        :title, :detail, :owner, :by, :due, 'todo', now())
                ON CONFLICT (id) DO NOTHING
                """
            ),
            {
                "id": task_id,
                "p": project_id,
                "title": title,
                "detail": detail,
                "owner": owner_bot_id,
                "by": created_by,
                "due": due_at,
            },
        )
        task = await self.task(task_id)
        assert task is not None
        return task

    async def task(self, task_id: uuid.UUID) -> TaskRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_TASK} FROM bot_project_tasks WHERE id = :id"), {"id": task_id}
            )
        ).first()
        return _task(row) if row is not None else None

    async def task_numbered(self, project_id: uuid.UUID, number: int) -> TaskRow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_TASK} FROM bot_project_tasks WHERE project_id = :p AND number = :n"
                ),
                {"p": project_id, "n": number},
            )
        ).first()
        return _task(row) if row is not None else None

    async def tasks(self, project_id: uuid.UUID, *, open_only: bool = False) -> list[TaskRow]:
        """A board, the open work first — blocked, in review, in progress, to do — then
        what is done, newest first."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_TASK} FROM bot_project_tasks WHERE project_id = :p "
                    + ("AND status NOT IN ('done', 'cancelled') " if open_only else "")
                    + "ORDER BY CASE status WHEN 'blocked' THEN 0 WHEN 'review' THEN 1 "
                    "WHEN 'doing' THEN 2 WHEN 'todo' THEN 3 ELSE 4 END, "
                    "COALESCE(done_at, created_at) DESC"
                ),
                {"p": project_id},
            )
        ).all()
        return [_task(r) for r in rows]

    # --- what the team knows together -------------------------------------------

    async def team_memories(
        self, project_id: uuid.UUID, *, current_only: bool = True
    ) -> list[TeamMemoryRow]:
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_TEAM_MEMORY} FROM project_memories WHERE project_id = :p "
                    + ("AND invalid_at IS NULL " if current_only else "")
                    + "ORDER BY created_at"
                ),
                {"p": project_id},
            )
        ).all()
        return [_team_memory(r) for r in rows]

    async def add_team_memory(
        self,
        memory_id: uuid.UUID,
        project_id: uuid.UUID,
        *,
        content: str,
        importance: int,
        author_bot_id: uuid.UUID | None,
        author_name: str,
        subject: str = "",
        aspect: str = "",
        source_ref: dict[str, Any] | None = None,
    ) -> bool:
        result = await self._s.execute(
            text(
                "INSERT INTO project_memories (id, project_id, content, importance, "
                "author_bot_id, author_name, subject, aspect, source_ref) VALUES (:id, :p, "
                ":content, :importance, :author, :name, :subject, :aspect, "
                "CAST(:ref AS jsonb)) ON CONFLICT (id) DO NOTHING"
            ),
            {
                "id": memory_id,
                "p": project_id,
                "content": content,
                "importance": importance,
                "author": author_bot_id,
                "name": author_name,
                "subject": subject,
                "aspect": aspect,
                "ref": json.dumps(source_ref or {}),
            },
        )
        return bool(getattr(result, "rowcount", 0))

    async def supersede_team_memories(
        self, project_id: uuid.UUID, memory_ids: list[uuid.UUID], by: uuid.UUID | None
    ) -> int:
        if not memory_ids:
            return 0
        result = await self._s.execute(
            text(
                "UPDATE project_memories SET invalid_at = now(), superseded_by = :by "
                "WHERE project_id = :p AND id = ANY(:ids) AND invalid_at IS NULL"
            ),
            {"p": project_id, "ids": memory_ids, "by": by},
        )
        return int(getattr(result, "rowcount", 0) or 0)

    async def update_task(self, task_id: uuid.UUID, fields: dict[str, Any]) -> None:
        """Change a task. Any change is activity, and clears the follow-up marks: a task
        someone just touched is not stale, so its ladder starts again from the owner."""
        unknown = set(fields) - TASK_EDITABLE - TASK_FOLLOW_UP
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return
        sets = ", ".join(f"{name} = :{name}" for name in sorted(fields))
        done = ""
        if "status" in fields:
            done = ", done_at = CASE WHEN :status IN ('done', 'cancelled') THEN now() ELSE NULL END"
        activity = ""
        if set(fields) & TASK_EDITABLE:
            activity = (
                ", last_activity_at = now(), nudged_at = NULL, escalated_at = NULL, "
                "updated_at = now()"
            )
        # A follow-up's own marks alone are not a change to the task: they leave
        # `updated_at` alone, which staleness falls back on.
        await self._s.execute(
            text(f"UPDATE bot_project_tasks SET {sets}{done}{activity} WHERE id = :id"),
            {**fields, "id": task_id},
        )

    async def touch_task(self, task_id: uuid.UUID) -> None:
        """Its owner worked on it: the follow-up ladder starts again."""
        await self._s.execute(
            text(
                "UPDATE bot_project_tasks SET last_activity_at = now(), nudged_at = NULL, "
                "escalated_at = NULL WHERE id = :id"
            ),
            {"id": task_id},
        )

    async def set_settings(self, project_id: uuid.UUID, settings: dict[str, Any]) -> None:
        await self._s.execute(
            text(
                "UPDATE bot_projects SET settings = CAST(:s AS jsonb), updated_at = now() "
                "WHERE id = :id"
            ),
            {"id": project_id, "s": json.dumps(settings)},
        )

    async def open_tasks_everywhere(self) -> list[TaskRow]:
        """Every open task in a live project — what the follow-ups look at."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {', '.join('t.' + c.strip() for c in _TASK.split(','))} "
                    "FROM bot_project_tasks t JOIN bot_projects p ON p.id = t.project_id "
                    "WHERE p.deleted_at IS NULL AND t.status NOT IN ('done', 'cancelled') "
                    "ORDER BY t.project_id, t.number"
                )
            )
        ).all()
        return [_task(r) for r in rows]

    async def touch(self, project_id: uuid.UUID) -> None:
        await self._s.execute(
            text("UPDATE bot_projects SET updated_at = now() WHERE id = :id"), {"id": project_id}
        )

    async def delete(self, project_id: uuid.UUID) -> None:
        """Soft-delete, leaving its bots and groups out of any project."""
        await self._s.execute(
            text("UPDATE bot_projects SET deleted_at = now() WHERE id = :id"), {"id": project_id}
        )
        await self._s.execute(
            text("UPDATE bots SET project_id = NULL WHERE project_id = :id"), {"id": project_id}
        )
        await self._s.execute(
            text("UPDATE bot_groups SET project_id = NULL WHERE project_id = :id"),
            {"id": project_id},
        )

    async def set_group(self, group_id: uuid.UUID, project_id: uuid.UUID | None) -> None:
        await self._s.execute(
            text("UPDATE bot_groups SET project_id = :project WHERE id = :id"),
            {"project": project_id, "id": group_id},
        )

    async def groups(self, project_id: uuid.UUID) -> list[uuid.UUID]:
        rows = (
            await self._s.execute(
                text(
                    "SELECT id FROM bot_groups WHERE project_id = :id AND deleted_at IS NULL "
                    "ORDER BY updated_at DESC"
                ),
                {"id": project_id},
            )
        ).all()
        return [r.id for r in rows]
