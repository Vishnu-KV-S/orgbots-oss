"""Events: a project's or a person's main space's calendar. See migration 073.

Rows come back as `domain.calendar.Event` with where they belong beside them; a read for
a range returns every event that *could* occur in it — a single event overlapping it, or
a repeating one not over by its start — and `domain.calendar.occurrences` says which do.
"""

from __future__ import annotations

import datetime as dt
import json
import uuid
from dataclasses import dataclass
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from runtime.domain.calendar import Attendee, Event, parse_repeat
from runtime.domain.ids import OrganizationId

_EVENT = (
    "id, organization_id, project_id, owner_member_id, title, starts_at, ends_at, timezone,"
    " all_day, rrule, skipped, location, notes, attendees, reminders, color, created_by,"
    " updated_by, created_at, updated_at"
)
_SPACE = (
    "organization_id = :org AND deleted_at IS NULL AND "
    "project_id IS NOT DISTINCT FROM CAST(:project AS uuid) AND "
    "(CAST(:project AS uuid) IS NOT NULL OR "
    "owner_member_id IS NOT DISTINCT FROM CAST(:owner AS uuid))"
)
_MAY_OCCUR = (
    "starts_at < :end AND (ends_at > :start OR "
    "(rrule <> '' AND (repeat_until IS NULL OR repeat_until >= :start)))"
)
"""Could have an occurrence in [start, end)."""


@dataclass(frozen=True, slots=True)
class EventRow:
    event: Event
    organization_id: OrganizationId
    project_id: uuid.UUID | None
    owner_member_id: uuid.UUID | None
    created_by: str
    updated_by: str
    created_at: dt.datetime
    updated_at: dt.datetime


def _row(r: Any) -> EventRow:
    return EventRow(
        event=Event(
            id=r.id,
            title=r.title,
            starts_at=r.starts_at,
            ends_at=r.ends_at,
            timezone=r.timezone,
            all_day=bool(r.all_day),
            repeat=parse_repeat(r.rrule) if r.rrule else None,
            skipped=tuple(dt.datetime.fromisoformat(s) for s in r.skipped or []),
            location=r.location,
            notes=r.notes,
            attendees=tuple(Attendee.from_json(a) for a in r.attendees or []),
            reminders=tuple(int(m) for m in r.reminders or []),
            color=r.color,
        ),
        organization_id=OrganizationId(r.organization_id),
        project_id=r.project_id,
        owner_member_id=r.owner_member_id,
        created_by=r.created_by,
        updated_by=r.updated_by,
        created_at=r.created_at,
        updated_at=r.updated_at,
    )


def _fields(e: Event) -> dict[str, Any]:
    return {
        "title": e.title,
        "starts_at": e.starts_at,
        "ends_at": e.ends_at,
        "timezone": e.timezone,
        "all_day": e.all_day,
        "rrule": e.repeat.rule() if e.repeat else "",
        "repeat_until": e.repeat.until if e.repeat else None,
        "skipped": json.dumps([s.isoformat() for s in e.skipped]),
        "location": e.location,
        "notes": e.notes,
        "attendees": json.dumps([a.to_json() for a in e.attendees]),
        "reminders": json.dumps(list(e.reminders)),
        "color": e.color,
    }


class CalendarRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    async def create(
        self,
        event: Event,
        organization_id: OrganizationId,
        *,
        project_id: uuid.UUID | None,
        owner_member_id: uuid.UUID | None,
        created_by: str,
    ) -> bool:
        """False when an event of that id exists already — a retried step."""
        result = await self._s.execute(
            text(
                "INSERT INTO bot_events (id, organization_id, project_id, owner_member_id, title,"
                " starts_at, ends_at, timezone, all_day, rrule, repeat_until, skipped, location,"
                " notes, attendees, reminders, color, created_by, updated_by) VALUES (:id, :org,"
                " :project, :owner, :title, :starts_at, :ends_at, :timezone, :all_day, :rrule,"
                " :repeat_until, CAST(:skipped AS jsonb), :location, :notes,"
                " CAST(:attendees AS jsonb), CAST(:reminders AS jsonb), :color, :by, :by)"
                " ON CONFLICT (id) DO NOTHING"
            ),
            {
                "id": event.id,
                "org": organization_id,
                "project": project_id,
                "owner": owner_member_id,
                "by": created_by,
                **_fields(event),
            },
        )
        return bool(getattr(result, "rowcount", 0))

    async def save(self, event: Event, *, updated_by: str) -> None:
        await self._s.execute(
            text(
                "UPDATE bot_events SET title = :title, starts_at = :starts_at, ends_at = :ends_at,"
                " timezone = :timezone, all_day = :all_day, rrule = :rrule,"
                " repeat_until = :repeat_until, skipped = CAST(:skipped AS jsonb),"
                " location = :location, notes = :notes, attendees = CAST(:attendees AS jsonb),"
                " reminders = CAST(:reminders AS jsonb), color = :color, updated_by = :by,"
                " updated_at = now() WHERE id = :id"
            ),
            {"id": event.id, "by": updated_by, **_fields(event)},
        )

    async def get(self, event_id: uuid.UUID, *, for_update: bool = False) -> EventRow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_EVENT} FROM bot_events WHERE id = :id AND deleted_at IS NULL"
                    + (" FOR UPDATE" if for_update else "")
                ),
                {"id": event_id},
            )
        ).first()
        return _row(row) if row else None

    async def by_prefix(
        self,
        organization_id: OrganizationId,
        project_id: uuid.UUID | None,
        owner_member_id: uuid.UUID | None,
        prefix: str,
    ) -> list[EventRow]:
        """Events in a space whose id starts with `prefix` — how an agent names one (the
        eight characters its prompt shows)."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_EVENT} FROM bot_events WHERE {_SPACE} AND "
                    "CAST(id AS text) LIKE :prefix LIMIT 3"
                ),
                {
                    "org": organization_id,
                    "project": project_id,
                    "owner": owner_member_id,
                    "prefix": prefix.lower().replace("%", "").replace("_", "") + "%",
                },
            )
        ).all()
        return [_row(r) for r in rows]

    async def in_space(
        self,
        organization_id: OrganizationId,
        project_id: uuid.UUID | None,
        owner_member_id: uuid.UUID | None,
        start: dt.datetime,
        end: dt.datetime,
    ) -> list[EventRow]:
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_EVENT} FROM bot_events WHERE {_SPACE} AND {_MAY_OCCUR} "
                    "ORDER BY starts_at LIMIT 2000"
                ),
                {
                    "org": organization_id,
                    "project": project_id,
                    "owner": owner_member_id,
                    "start": start,
                    "end": end,
                },
            )
        ).all()
        return [_row(r) for r in rows]

    async def attended_by(
        self,
        organization_id: OrganizationId,
        bot_id: uuid.UUID,
        start: dt.datetime,
        end: dt.datetime,
    ) -> list[EventRow]:
        """Events, in any space, an agent is an attendee of."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_EVENT} FROM bot_events WHERE organization_id = :org AND "
                    f"deleted_at IS NULL AND attendees @> CAST(:me AS jsonb) AND {_MAY_OCCUR} "
                    "ORDER BY starts_at LIMIT 500"
                ),
                {
                    "org": organization_id,
                    "me": json.dumps([{"kind": "agent", "id": str(bot_id)}]),
                    "start": start,
                    "end": end,
                },
            )
        ).all()
        return [_row(r) for r in rows]

    async def due(self, start: dt.datetime, end: dt.datetime) -> list[EventRow]:
        """Every live event that could occur in [start, end), in every organization: what
        the alert runner looks through."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_EVENT} FROM bot_events WHERE deleted_at IS NULL AND {_MAY_OCCUR} "
                    "ORDER BY starts_at LIMIT 5000"
                ),
                {"start": start, "end": end},
            )
        ).all()
        return [_row(r) for r in rows]

    async def mark(self, event_id: uuid.UUID, occurrence_at: dt.datetime, what: str) -> bool:
        """Claim doing `what` for an occurrence. True for the one caller that may."""
        result = await self._s.execute(
            text(
                "INSERT INTO bot_event_alerts (event_id, occurrence_at, what) VALUES (:id, :at,"
                " :what) ON CONFLICT DO NOTHING"
            ),
            {"id": event_id, "at": occurrence_at, "what": what},
        )
        return bool(getattr(result, "rowcount", 0))

    async def delete(self, event_id: uuid.UUID) -> None:
        await self._s.execute(
            text("UPDATE bot_events SET deleted_at = now() WHERE id = :id"), {"id": event_id}
        )


class TimezoneRepository:
    """Where each person is (migration 075)."""

    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    async def get(self, organization_id: OrganizationId, member_id: uuid.UUID | None) -> str | None:
        row = (
            await self._s.execute(
                text(
                    "SELECT timezone FROM person_timezones WHERE organization_id = :org AND "
                    "member_id IS NOT DISTINCT FROM CAST(:member AS uuid)"
                ),
                {"org": organization_id, "member": member_id},
            )
        ).first()
        return str(row.timezone) if row else None

    async def set(
        self, organization_id: OrganizationId, member_id: uuid.UUID | None, timezone: str
    ) -> None:
        await self._s.execute(
            text(
                "INSERT INTO person_timezones (id, organization_id, member_id, timezone) VALUES"
                " (:id, :org, :member, :tz) ON CONFLICT (organization_id,"
                " (coalesce(member_id, organization_id))) DO UPDATE SET timezone = :tz,"
                " updated_at = now()"
            ),
            {"id": uuid.uuid4(), "org": organization_id, "member": member_id, "tz": timezone},
        )
