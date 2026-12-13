"""`/v1/calendar` — events in a project or a person's main space.

`GET /events?start&end` returns every occurrence in the window, repeats expanded where
each event happens (`domain.calendar`); an occurrence carries its event, so the screen
can open and change it. Events are made, changed and deleted whole
(`/events`, `/events/{id}`); one occurrence of a repeating event is cancelled with
`/events/{id}/skip`. `.ics` files move both ways, so a calendar can come from Google,
Outlook or Apple and go back to them.
"""

from __future__ import annotations

import base64
import binascii
import datetime as dt
import re
from typing import Any
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request, Response, status
from pydantic import BaseModel, Field

from runtime.api.bots import _organization, _uow, audit
from runtime.api.identity import current_member
from runtime.api.projects import _project_or_404
from runtime.api.where import remember_zone
from runtime.domain.calendar import (
    Attendee,
    CalendarError,
    Event,
    Occurrence,
    describe_repeat,
    to_ics,
    zone,
)
from runtime.org.calendar import CalendarService, Change, new_event
from runtime.org.spaces import Space
from runtime.persistence.repositories.calendar import EventRow

router = APIRouter(prefix="/v1/calendar", tags=["calendar"])

MAX_ICS_CHARS = 8 * 1024 * 1024


class AttendeeBody(BaseModel):
    kind: str = Field(default="person", pattern="^(person|agent)$")
    name: str = Field(default="", max_length=120)
    id: str = Field(default="", max_length=64)
    email: str = Field(default="", max_length=200)


class EventBody(BaseModel):
    title: str | None = Field(default=None, max_length=200)
    start: str | None = Field(default=None, max_length=40)
    end: str | None = Field(default=None, max_length=40)
    timezone: str | None = Field(default=None, max_length=64)
    all_day: bool | None = None
    repeat: str | None = Field(default=None, max_length=300)
    """`daily`, `weekdays`, `weekly`, `monthly`, `yearly`, an RRULE, or `none`."""
    location: str | None = Field(default=None, max_length=300)
    notes: str | None = Field(default=None, max_length=4_000)
    attendees: list[AttendeeBody] | None = Field(default=None, max_length=50)
    reminders: list[int] | None = Field(default=None, max_length=5)
    color: str | None = Field(default=None, max_length=7)


class NewEventBody(EventBody):
    project_id: UUID | None = None


class SkipBody(BaseModel):
    occurrence: dt.datetime
    """The start of the occurrence to cancel, as the event list gave it."""


class ImportBody(BaseModel):
    data: str = Field(max_length=MAX_ICS_CHARS, repr=False)
    """The .ics file, base64."""
    project_id: UUID | None = None
    tz: str = Field(default="UTC", max_length=64)


def _service(request: Request) -> CalendarService:
    service = getattr(request.app.state, "calendar", None)
    if service is None:
        service = CalendarService(_uow(request))
        request.app.state.calendar = service
    return service


async def _by(request: Request) -> str:
    member = await current_member(request)
    return member.shown if member is not None else "the person"


async def _space(request: Request, project_id: UUID | None) -> Space:
    if project_id is not None:
        project = await _project_or_404(request, project_id)
        return Space(project.id, project.owner_member_id, project.name)
    member = await current_member(request)
    return Space(None, member.id if member is not None else None, "main")


async def _event_or_404(request: Request, event_id: UUID) -> EventRow:
    org = await _organization(request)
    row = await _service(request).get(event_id)
    if row is None or row.organization_id != org:
        raise HTTPException(status_code=404, detail=f"no event {event_id}")
    if row.project_id is not None:
        await _project_or_404(request, row.project_id)
    else:
        member = await current_member(request)
        if member is not None and row.owner_member_id not in (None, member.id):
            raise HTTPException(status_code=404, detail=f"no event {event_id}")
    return row


def _event_view(row: EventRow) -> dict[str, Any]:
    e = row.event
    return {
        "id": str(e.id),
        "project_id": str(row.project_id) if row.project_id else None,
        "title": e.title,
        "start": e.starts_at.isoformat(),
        "end": e.ends_at.isoformat(),
        "timezone": e.timezone,
        "all_day": e.all_day,
        "repeat": e.repeat.rule() if e.repeat else "",
        "repeat_text": describe_repeat(e.repeat),
        "skipped": [s.isoformat() for s in e.skipped],
        "location": e.location,
        "notes": e.notes,
        "attendees": [a.to_json() for a in e.attendees],
        "reminders": list(e.reminders),
        "color": e.color,
        "created_by": row.created_by,
        "updated_by": row.updated_by,
        "updated_at": row.updated_at.isoformat(),
    }


def _occurrence_view(o: Occurrence) -> dict[str, Any]:
    return {"event_id": str(o.event.id), "start": o.start.isoformat(), "end": o.end.isoformat()}


def _change(body: EventBody) -> Change:
    return Change(
        title=body.title,
        start=body.start,
        end=body.end,
        timezone=body.timezone,
        all_day=body.all_day,
        repeat=body.repeat,
        location=body.location,
        notes=body.notes,
        attendees=None
        if body.attendees is None
        else [Attendee(a.kind, a.name or a.email, id=a.id, email=a.email) for a in body.attendees],
        reminders=body.reminders,
        color=body.color,
    )


def _refused(exc: Exception) -> HTTPException:
    return HTTPException(status_code=422, detail=str(exc))


@router.get("/events")
async def list_events(
    request: Request,
    start: dt.datetime,
    end: dt.datetime,
    project_id: UUID | None = None,
) -> dict[str, Any]:
    """Occurrences in [start, end), and the events they are of."""
    await remember_zone(request)
    org = await _organization(request)
    space = await _space(request, project_id)
    if start.tzinfo is None or end.tzinfo is None:
        raise HTTPException(status_code=422, detail="start and end need a time zone offset")
    try:
        found = await _service(request).between(org, space, start, end)
    except CalendarError as exc:
        raise _refused(exc) from exc
    events = {str(r.event.id): _event_view(r) for r, _ in found}
    return {
        "space": {
            "project_id": str(space.project_id) if space.project_id else None,
            "label": space.label,
        },
        "occurrences": [_occurrence_view(o) for _, o in found],
        "events": events,
    }


@router.post("/events", status_code=status.HTTP_201_CREATED)
async def create_event(body: NewEventBody, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    space = await _space(request, body.project_id)
    try:
        event = new_event(_change(body))
        row = await _service(request).create(org, space, event, by=await _by(request))
    except CalendarError as exc:
        raise _refused(exc) from exc
    return _event_view(row)


@router.get("/events/{event_id}")
async def get_event(event_id: UUID, request: Request) -> dict[str, Any]:
    return _event_view(await _event_or_404(request, event_id))


@router.patch("/events/{event_id}")
async def update_event(event_id: UUID, body: EventBody, request: Request) -> dict[str, Any]:
    await _event_or_404(request, event_id)
    try:
        row = await _service(request).update(event_id, _change(body), by=await _by(request))
    except CalendarError as exc:
        raise _refused(exc) from exc
    return _event_view(row)


@router.post("/events/{event_id}/skip")
async def skip_occurrence(event_id: UUID, body: SkipBody, request: Request) -> dict[str, Any]:
    await _event_or_404(request, event_id)
    try:
        row = await _service(request).skip(event_id, body.occurrence, by=await _by(request))
    except CalendarError as exc:
        raise _refused(exc) from exc
    return _event_view(row)


@router.delete("/events/{event_id}")
async def delete_event(event_id: UUID, request: Request) -> dict[str, Any]:
    row = await _event_or_404(request, event_id)
    await _service(request).delete(event_id)
    await audit(request, "event.deleted", row.event.title)
    return {"deleted": str(event_id)}


@router.post("/import", status_code=status.HTTP_201_CREATED)
async def import_ics(body: ImportBody, request: Request) -> dict[str, Any]:
    try:
        text = base64.b64decode(body.data, validate=True).decode("utf-8", errors="replace")
        zone(body.tz)
    except (binascii.Error, ValueError, CalendarError) as exc:
        raise HTTPException(status_code=422, detail="that is not a calendar file") from exc
    if "BEGIN:VCALENDAR" not in text:
        raise HTTPException(status_code=422, detail="that is not a calendar (.ics) file")
    org = await _organization(request)
    space = await _space(request, body.project_id)
    count = await _service(request).import_ics(org, space, text, by=await _by(request), tz=body.tz)
    await audit(request, "calendar.imported", space.label, {"events": count})
    return {"imported": count}


@router.get("/export")
async def export_ics(request: Request, project_id: UUID | None = None) -> Response:
    org = await _organization(request)
    space = await _space(request, project_id)
    events: list[Event] = await _service(request).all_in(org, space)
    name = "Orgbots" if space.is_main else f"Orgbots — {space.label}"
    safe = re.sub(r"[^\w .-]+", "", space.label).strip() or "calendar"
    return Response(
        content=to_ics(events, name=name),
        media_type="text/calendar; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{safe}.ics"'},
    )
