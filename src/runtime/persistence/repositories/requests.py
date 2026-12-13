"""Requests between agents (`bot_requests`, migration 083).

Every ask from one agent to another — a message, a hand-off, a helper's task, a task
notice, a group mention — is a row with a state, moved only by `org.requests`. Each
state change is one conditional statement on the row (`move`), so two paths racing to
finish the same request (a reply and the wake runner's drop, say) settle it once.
"""

from __future__ import annotations

import datetime as dt
import uuid
from dataclasses import dataclass
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

OPEN_STATES = ("queued", "working", "waiting_person", "owned")
FINISHED_STATES = ("answered", "done", "dropped", "failed", "cancelled")

_COLUMNS = (
    "id, organization_id, project_id, from_bot_id, to_bot_id, kind, task_id, message_id, "
    "reply_conversation_id, summary, state, state_reason, run_id, hops, attempts, due_at, "
    "nudged_at, escalated_at, dismissed_at, created_at, updated_at, finished_at"
)


@dataclass(frozen=True, slots=True)
class RequestRow:
    id: uuid.UUID
    organization_id: uuid.UUID
    project_id: uuid.UUID | None
    from_bot_id: uuid.UUID | None
    to_bot_id: uuid.UUID
    kind: str
    task_id: uuid.UUID | None
    message_id: uuid.UUID | None
    reply_conversation_id: uuid.UUID | None
    summary: str
    state: str
    state_reason: str
    run_id: uuid.UUID | None
    hops: int
    attempts: int
    due_at: dt.datetime | None
    nudged_at: dt.datetime | None
    escalated_at: dt.datetime | None
    dismissed_at: dt.datetime | None
    created_at: dt.datetime
    updated_at: dt.datetime
    finished_at: dt.datetime | None

    @property
    def open(self) -> bool:
        return self.state in OPEN_STATES


def _row(r: Any) -> RequestRow:
    return RequestRow(**r._mapping)


class RequestRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    async def add(
        self,
        request_id: uuid.UUID,
        *,
        organization_id: uuid.UUID,
        to_bot_id: uuid.UUID,
        kind: str,
        from_bot_id: uuid.UUID | None = None,
        project_id: uuid.UUID | None = None,
        task_id: uuid.UUID | None = None,
        message_id: uuid.UUID | None = None,
        reply_conversation_id: uuid.UUID | None = None,
        summary: str = "",
        state: str = "queued",
        hops: int = 0,
        due_at: dt.datetime | None = None,
        run_id: uuid.UUID | None = None,
    ) -> bool:
        """Insert a request. False when one with this id exists (a replayed step)."""
        result = await self._s.execute(
            text(
                """
                INSERT INTO bot_requests (id, organization_id, project_id, from_bot_id,
                       to_bot_id, kind, task_id, message_id, reply_conversation_id, summary,
                       state, hops, due_at, run_id)
                VALUES (:id, :org, :project, :from_bot, :to_bot, :kind, :task, :message,
                        :reply, :summary, :state, :hops, :due, :run)
                ON CONFLICT (id) DO NOTHING
                """
            ),
            {
                "id": request_id,
                "org": organization_id,
                "project": project_id,
                "from_bot": from_bot_id,
                "to_bot": to_bot_id,
                "kind": kind,
                "task": task_id,
                "message": message_id,
                "reply": reply_conversation_id,
                "summary": " ".join(summary.split())[:200],
                "state": state,
                "hops": hops,
                "due": due_at,
                "run": run_id,
            },
        )
        return bool(getattr(result, "rowcount", 0))

    async def get(self, request_id: uuid.UUID) -> RequestRow | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_COLUMNS} FROM bot_requests WHERE id = :id"), {"id": request_id}
            )
        ).first()
        return None if row is None else _row(row)

    async def for_run(self, run_id: uuid.UUID) -> RequestRow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_COLUMNS} FROM bot_requests WHERE run_id = :run "
                    "ORDER BY updated_at DESC LIMIT 1"
                ),
                {"run": run_id},
            )
        ).first()
        return None if row is None else _row(row)

    async def move(
        self,
        request_id: uuid.UUID,
        state: str,
        *,
        reason: str | None = None,
        run_id: uuid.UUID | None = None,
        only_from: tuple[str, ...] = OPEN_STATES,
        attempts: int | None = None,
    ) -> bool:
        """Move a request to `state`, only from one of `only_from`. False when it was not
        in one of them — already finished, or moved by someone else first."""
        finished = state in FINISHED_STATES
        result = await self._s.execute(
            text(
                """
                UPDATE bot_requests SET state = :state,
                       state_reason = COALESCE(:reason, state_reason),
                       run_id = COALESCE(:run, run_id),
                       attempts = COALESCE(:attempts, attempts),
                       updated_at = now(),
                       finished_at = CASE WHEN :finished THEN now() ELSE NULL END
                 WHERE id = :id AND state = ANY(:from_states)
                """
            ),
            {
                "id": request_id,
                "state": state,
                "reason": reason,
                "run": run_id,
                "attempts": attempts,
                "finished": finished,
                "from_states": list(only_from),
            },
        )
        return bool(getattr(result, "rowcount", 0))

    async def mark(self, request_id: uuid.UUID, **fields: Any) -> None:
        """Set follow-up marks (`nudged_at`, `escalated_at`, `dismissed_at`, `due_at`)."""
        allowed = {"nudged_at", "escalated_at", "dismissed_at", "due_at"}
        unknown = set(fields) - allowed
        if unknown:
            raise ValueError(f"not a request mark: {sorted(unknown)}")
        if not fields:
            return
        sets = ", ".join(f"{k} = :{k}" for k in sorted(fields))
        await self._s.execute(
            text(f"UPDATE bot_requests SET {sets} WHERE id = :id"), {**fields, "id": request_id}
        )

    async def listing(
        self,
        organization_id: uuid.UUID,
        *,
        project_id: uuid.UUID | None = None,
        bot_ids: list[uuid.UUID] | None = None,
        states: list[str] | None = None,
        finished_since: dt.datetime | None = None,
        limit: int = 200,
    ) -> list[RequestRow]:
        """Requests, the latest first: open ones always, finished ones since
        `finished_since` (all of them when None and `states` names them)."""
        rows = (
            await self._s.execute(
                text(
                    f"""
                    SELECT {_COLUMNS} FROM bot_requests
                     WHERE organization_id = :org
                       AND (CAST(:project AS uuid) IS NULL OR project_id = :project)
                       AND (CAST(:bots AS uuid[]) IS NULL
                            OR to_bot_id = ANY(:bots) OR from_bot_id = ANY(:bots))
                       AND (CAST(:states AS text[]) IS NULL OR state = ANY(:states))
                       AND (state = ANY(:open) OR CAST(:since AS timestamptz) IS NULL
                            OR updated_at >= :since)
                     ORDER BY updated_at DESC
                     LIMIT :limit
                    """
                ),
                {
                    "org": organization_id,
                    "project": project_id,
                    "bots": bot_ids,
                    "states": states,
                    "open": list(OPEN_STATES),
                    "since": finished_since,
                    "limit": limit,
                },
            )
        ).all()
        return [_row(r) for r in rows]

    async def live_status(self, organization_id: uuid.UUID) -> dict[uuid.UUID, dict[str, Any]]:
        """Per bot, at a glance: whose request its turn is on (`working_for`), how many
        deliveries and messages wait for it (`queued`), and its next check-in — the
        status line every bot row shows (§6.3), in three queries for a whole org."""
        out: dict[uuid.UUID, dict[str, Any]] = {}
        rows = (
            await self._s.execute(
                text(
                    "SELECT r.to_bot_id, b.name FROM bot_requests r "
                    "JOIN bots b ON b.id = r.from_bot_id "
                    "WHERE r.organization_id = :org AND r.state = 'working'"
                ),
                {"org": organization_id},
            )
        ).all()
        for r in rows:
            out.setdefault(r.to_bot_id, {})["working_for"] = r.name
        rows = (
            await self._s.execute(
                text(
                    "SELECT w.bot_id, count(*) FILTER (WHERE w.kind <> 'check') AS queued, "
                    "min(w.due_at) FILTER (WHERE w.kind = 'check') AS next_check "
                    "FROM bot_wakes w JOIN bots b ON b.id = w.bot_id "
                    "WHERE b.organization_id = :org AND w.status = 'queued' GROUP BY w.bot_id"
                ),
                {"org": organization_id},
            )
        ).all()
        for r in rows:
            entry = out.setdefault(r.bot_id, {})
            entry["queued"] = int(r.queued or 0)
            entry["next_check"] = r.next_check
        return out

    async def open_for(self, bot_id: uuid.UUID) -> list[RequestRow]:
        """Open requests to this bot, oldest first."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_COLUMNS} FROM bot_requests WHERE to_bot_id = :b "
                    "AND state = ANY(:open) ORDER BY created_at"
                ),
                {"b": bot_id, "open": list(OPEN_STATES)},
            )
        ).all()
        return [_row(r) for r in rows]

    async def open_from(self, bot_id: uuid.UUID) -> list[RequestRow]:
        """Open requests this bot made of others, oldest first."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_COLUMNS} FROM bot_requests WHERE from_bot_id = :b "
                    "AND state = ANY(:open) ORDER BY created_at"
                ),
                {"b": bot_id, "open": list(OPEN_STATES)},
            )
        ).all()
        return [_row(r) for r in rows]

    async def working_on_task(self, task_id: uuid.UUID) -> list[RequestRow]:
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_COLUMNS} FROM bot_requests WHERE task_id = :t AND state = ANY(:open)"
                ),
                {"t": task_id, "open": list(OPEN_STATES)},
            )
        ).all()
        return [_row(r) for r in rows]

    async def owned_stale(self, before: dt.datetime) -> list[RequestRow]:
        """Hand-offs owned and not touched since `before` — the follow-ups' list."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_COLUMNS} FROM bot_requests WHERE state = 'owned' "
                    "AND updated_at < :before ORDER BY updated_at"
                ),
                {"before": before},
            )
        ).all()
        return [_row(r) for r in rows]

    async def undismissed_problems(self, bot_ids: list[uuid.UUID]) -> list[RequestRow]:
        """Dropped or failed requests these bots sent, nobody has dealt with yet."""
        if not bot_ids:
            return []
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_COLUMNS} FROM bot_requests WHERE from_bot_id = ANY(:b) "
                    "AND state IN ('dropped', 'failed') AND dismissed_at IS NULL "
                    "ORDER BY updated_at DESC"
                ),
                {"b": bot_ids},
            )
        ).all()
        return [_row(r) for r in rows]

    async def prune(self, before: dt.datetime, *, organization_id: uuid.UUID | None = None) -> int:
        """Delete finished requests last changed before `before` (in one organization,
        when named). Open ones are kept however old: they are work nobody finished."""
        result = await self._s.execute(
            text(
                "DELETE FROM bot_requests WHERE state = ANY(:finished) AND updated_at < :before "
                "AND (CAST(:org AS uuid) IS NULL OR organization_id = :org)"
            ),
            {"finished": list(FINISHED_STATES), "before": before, "org": organization_id},
        )
        return int(getattr(result, "rowcount", 0) or 0)
