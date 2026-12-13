"""The calendar, as the graph and the API see it: a space's events between two times,
making and changing them, and what an agent is shown of them.

A person works in the calendar screen (`/v1/calendar`); an agent with `list_events`,
`create_event`, `update_event` and `cancel_event`. Both go through `CalendarService`,
so both get the same checks (`domain.calendar.check`) and the same expansion of repeats.

**An agent may schedule, not erase.** It can make events, move them and cancel one
occurrence or a whole series (a cancelled event is kept, deleted, for the record — the
person can see who cancelled it); deleting outright is the person's. What an agent
makes is keyed by its step, so a retried step makes nothing twice.
"""

from __future__ import annotations

import dataclasses
import datetime as dt
import uuid
from collections.abc import Sequence
from typing import Any

from sqlalchemy.exc import DBAPIError

from runtime.domain.calendar import (
    DEFAULT_REMINDERS,
    IN_PROMPT_DAYS,
    IN_PROMPT_EVENTS,
    Attendee,
    CalendarError,
    Event,
    Occurrence,
    check,
    from_ics,
    occurrences,
    parse_repeat,
    parse_when,
    render,
    zone,
)
from runtime.domain.ids import OrganizationId
from runtime.domain.levels import MAIN, level_of
from runtime.org.spaces import Space, SpaceRefusedError, for_bot
from runtime.persistence.repositories.bots import BotRow
from runtime.persistence.repositories.calendar import EventRow
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory

MAX_RANGE = dt.timedelta(days=400)
"""The widest window one read covers: a year's view, with a margin."""

MAX_IMPORT = 2_000


@dataclasses.dataclass(frozen=True, slots=True)
class Change:
    """What a person or an agent changes in an event: only the fields given."""

    title: str | None = None
    start: str | None = None
    end: str | None = None
    timezone: str | None = None
    all_day: bool | None = None
    repeat: str | None = None
    location: str | None = None
    notes: str | None = None
    attendees: Sequence[Attendee] | None = None
    reminders: Sequence[int] | None = None
    color: str | None = None


def apply_change(base: Event, change: Change) -> Event:
    """`base` with `change` applied, checked. A new start without an end keeps the
    event's length; times without an offset are in the event's zone."""
    tz = change.timezone or base.timezone
    all_day = base.all_day if change.all_day is None else change.all_day
    start = parse_when(change.start, tz, all_day=all_day) if change.start else base.starts_at
    if change.end:
        end = parse_when(change.end, tz, all_day=all_day)
        if all_day and end <= start:
            # An all-day event given its last day ends the midnight after it.
            end += dt.timedelta(days=1)
    elif change.start or change.all_day is not None:
        length = base.duration
        if all_day:
            length = dt.timedelta(days=max(1, round(length.total_seconds() / 86400)))
        end = start + length
    else:
        end = base.ends_at
    return check(
        dataclasses.replace(
            base,
            title=base.title if change.title is None else change.title,
            starts_at=start,
            ends_at=end,
            timezone=tz,
            all_day=all_day,
            repeat=base.repeat if change.repeat is None else parse_repeat(change.repeat),
            location=base.location if change.location is None else change.location,
            notes=base.notes if change.notes is None else change.notes,
            attendees=base.attendees if change.attendees is None else tuple(change.attendees),
            reminders=base.reminders if change.reminders is None else tuple(change.reminders),
            color=base.color if change.color is None else change.color,
        )
    )


def new_event(change: Change, *, event_id: uuid.UUID | None = None) -> Event:
    """An event from a person's or an agent's fields: a title and a start at least; an
    hour long (a day, all day) unless an end is given."""
    if not (change.title or "").strip():
        raise CalendarError("an event needs a title")
    if not change.start:
        raise CalendarError("an event needs a start, like 2026-12-10T15:00")
    tz = change.timezone or "UTC"
    all_day = bool(change.all_day) or (len(change.start.strip()) == 10 and not change.end)
    start = parse_when(change.start, tz, all_day=all_day)
    blank = Event(
        id=event_id or uuid.uuid4(),
        title=change.title or "",
        starts_at=start,
        ends_at=start + (dt.timedelta(days=1) if all_day else dt.timedelta(hours=1)),
        timezone=tz,
        all_day=all_day,
        reminders=DEFAULT_REMINDERS,
    )
    return apply_change(blank, dataclasses.replace(change, start=None, all_day=None))


class CalendarService:
    def __init__(self, uow_factory: UnitOfWorkFactory) -> None:
        self._uow = uow_factory

    # --- for people -----------------------------------------------------------------------

    async def between(
        self,
        organization_id: OrganizationId,
        space: Space,
        start: dt.datetime,
        end: dt.datetime,
    ) -> list[tuple[EventRow, Occurrence]]:
        if end <= start or end - start > MAX_RANGE:
            raise CalendarError("a range is at most 400 days, ending after it starts")
        async with self._uow() as uow:
            rows = await uow.calendar.in_space(
                organization_id, space.project_id, space.owner_member_id, start, end
            )
        found = [(r, o) for r in rows for o in occurrences(r.event, start, end)]
        return sorted(found, key=lambda pair: (pair[1].start, pair[1].event.title))

    async def get(self, event_id: uuid.UUID) -> EventRow | None:
        async with self._uow() as uow:
            return await uow.calendar.get(event_id)

    async def create(
        self,
        organization_id: OrganizationId,
        space: Space,
        event: Event,
        *,
        by: str,
    ) -> EventRow:
        async with self._uow.transaction() as uow:
            await uow.calendar.create(
                event,
                organization_id,
                project_id=space.project_id,
                owner_member_id=space.owner_member_id,
                created_by=by,
            )
            if space.project_id is not None:
                await uow.projects.touch(space.project_id)
            row = await uow.calendar.get(event.id)
        assert row is not None
        return row

    async def update(self, event_id: uuid.UUID, change: Change, *, by: str) -> EventRow:
        async with self._uow.transaction() as uow:
            row = await uow.calendar.get(event_id, for_update=True)
            if row is None:
                raise CalendarError("that event is gone")
            await uow.calendar.save(apply_change(row.event, change), updated_by=by)
            done = await uow.calendar.get(event_id)
        assert done is not None
        return done

    async def skip(self, event_id: uuid.UUID, occurrence: dt.datetime, *, by: str) -> EventRow:
        """Cancel one occurrence of a repeating event, leaving the rest."""
        async with self._uow.transaction() as uow:
            row = await uow.calendar.get(event_id, for_update=True)
            if row is None:
                raise CalendarError("that event is gone")
            at = occurrence.astimezone(dt.UTC)
            if not any(
                o.start == at for o in occurrences(row.event, at, at + dt.timedelta(seconds=1))
            ):
                raise CalendarError("the event does not happen then")
            event = dataclasses.replace(row.event, skipped=(*row.event.skipped, at))
            await uow.calendar.save(check(event), updated_by=by)
            done = await uow.calendar.get(event_id)
        assert done is not None
        return done

    async def delete(self, event_id: uuid.UUID) -> None:
        async with self._uow.transaction() as uow:
            await uow.calendar.delete(event_id)

    async def import_ics(
        self, organization_id: OrganizationId, space: Space, text: str, *, by: str, tz: str
    ) -> int:
        events = from_ics(text, default_tz=tz, limit=MAX_IMPORT)
        async with self._uow.transaction() as uow:
            for e in events:
                await uow.calendar.create(
                    e,
                    organization_id,
                    project_id=space.project_id,
                    owner_member_id=space.owner_member_id,
                    created_by=by,
                )
        return len(events)

    async def all_in(self, organization_id: OrganizationId, space: Space) -> list[Event]:
        """Every live event of a space, for an export."""
        far = dt.datetime(9000, 1, 1, tzinfo=dt.UTC)
        async with self._uow() as uow:
            rows = await uow.calendar.in_space(
                organization_id,
                space.project_id,
                space.owner_member_id,
                dt.datetime(1970, 1, 1, tzinfo=dt.UTC),
                far,
            )
        return [r.event for r in rows]

    # --- for agents -----------------------------------------------------------------------

    async def person_zone(self, bot: BotRow) -> str | None:
        """The zone the bot's person's app last reported (migration 075). None until it
        has — or on a database not yet migrated that far, which must not stop a turn."""
        try:
            async with self._uow() as uow:
                return await uow.timezones.get(bot.organization_id, bot.owner_member_id)
        except DBAPIError:
            return None

    async def for_prompt(self, bot: BotRow, now: dt.datetime | None = None) -> str:
        """Where its person is, and the bot's next week: its space's events, and any
        elsewhere it attends."""
        start = now or dt.datetime.now(dt.UTC)
        home = await self.person_zone(bot)
        where_now = (
            f"Your person is in {home}: it is {start.astimezone(zone(home)):%a %d %b %Y, %H:%M} "
            "there. Times they say are theirs — make events in that zone unless they name "
            "another.\n"
            if home
            else "Your person's time zone is not known: ask them before you put a time on "
            "the calendar, rather than guessing one.\n"
        )
        end = start + dt.timedelta(days=IN_PROMPT_DAYS)
        async with self._uow() as uow:
            try:
                space: Space | None = await for_bot(uow, bot, None)
            except SpaceRefusedError:
                space = None
            rows = (
                await uow.calendar.in_space(
                    bot.organization_id, space.project_id, space.owner_member_id, start, end
                )
                if space is not None
                else []
            )
            mine = await uow.calendar.attended_by(bot.organization_id, bot.id, start, end)
        seen: dict[uuid.UUID, EventRow] = {r.event.id: r for r in [*rows, *mine]}
        found = sorted(
            (o for r in seen.values() for o in occurrences(r.event, start, end)),
            key=lambda o: o.start,
        )
        if space is None and not found:
            return where_now.strip()
        where = (
            "your person's main space"
            if space is not None and space.is_main
            else f'project "{space.label}"'
            if space is not None
            else "events you attend"
        )
        if not found:
            return where_now + f"Calendar ({where}), next {IN_PROMPT_DAYS} days: nothing scheduled."
        more = len(found) - IN_PROMPT_EVENTS
        return (
            where_now
            + f"Calendar ({where}), next {IN_PROMPT_DAYS} days — [id] when (zone) what:\n"
            + render(found[:IN_PROMPT_EVENTS], tz=home, agent_id=str(bot.id))
            + (f"\n(… {more} more: list_events)" if more > 0 else "")
        )

    async def list_for(
        self,
        bot: BotRow,
        *,
        project: str | None,
        start: str | None,
        days: int | None,
        tz: str | None,
    ) -> str:
        async with self._uow() as uow:
            space = await for_bot(uow, bot, project)
        tz = tz or await self.person_zone(bot)
        begin = parse_when(start, tz or "UTC") if start else dt.datetime.now(dt.UTC)
        end = begin + dt.timedelta(days=max(1, min(days or 7, 92)))
        found = await self.between(bot.organization_id, space, begin, end)
        where = "your person's main space" if space.is_main else f'project "{space.label}"'
        if not found:
            return f"No events in {where} from {begin.date()} for {(end - begin).days} days."
        return f"Events in {where}:\n" + render(
            [o for _, o in found][:100], tz=tz, agent_id=str(bot.id)
        )

    async def _attendees(
        self, uow: UnitOfWork, bot: BotRow, space: Space, names: Sequence[str]
    ) -> tuple[Attendee, ...]:
        """Who an agent invites, by name: itself ("me"), agents of the space, or people
        (anyone else, with an email if one is given as `Name <a@b.c>` or `a@b.c`)."""
        if space.project_id is not None:
            agents = await uow.bots.in_project(space.project_id)
        else:
            agents = [
                b
                for b in await uow.bots.list_for(bot.organization_id)
                if b.owner_member_id in (None, bot.owner_member_id)
            ]
        if level_of(bot) == MAIN or space.project_id == bot.project_id:
            agents = [*agents, bot]
        out: list[Attendee] = []
        for raw in names:
            name = " ".join(str(raw).split())
            if not name:
                continue
            if name.lower() in ("me", "myself", bot.name.lower()):
                out.append(Attendee("agent", bot.name, id=str(bot.id)))
                continue
            agent = next((b for b in agents if b.name.lower() == name.lower()), None)
            if agent is not None:
                out.append(Attendee("agent", agent.name, id=str(agent.id)))
                continue
            email = ""
            if "<" in name and name.endswith(">"):
                name, email = name[: name.index("<")].strip(), name[name.index("<") + 1 : -1]
            elif "@" in name and " " not in name:
                email = name
            out.append(Attendee("person", name or email, email=email))
        return tuple(dict.fromkeys(out))

    async def _find(self, uow: UnitOfWork, bot: BotRow, space: Space, ref: str) -> EventRow:
        ref = ref.strip().strip("[]")
        try:
            whole = uuid.UUID(ref)
        except ValueError:
            whole = None
        rows = (
            [r for r in [await uow.calendar.get(whole)] if r is not None]
            if whole
            else await uow.calendar.by_prefix(
                bot.organization_id, space.project_id, space.owner_member_id, ref
            )
            if len(ref) >= 6
            else []
        )
        rows = [
            r
            for r in rows
            if r.organization_id == bot.organization_id
            and r.project_id == space.project_id
            and (space.project_id is not None or r.owner_member_id == space.owner_member_id)
        ]
        if not rows:
            raise CalendarError(
                f"no event [{ref}] in this calendar — use the id in brackets from your calendar "
                "or list_events"
            )
        if len(rows) > 1:
            raise CalendarError(f"[{ref}] names more than one event; give more of its id")
        return rows[0]

    async def create_for(
        self,
        bot: BotRow,
        *,
        run_id: Any,
        step: int,
        project: str | None,
        change: Change,
        attendees: Sequence[str] = (),
    ) -> tuple[EventRow, Occurrence | None]:
        if not change.timezone:
            # The person's own zone, not a guess: "10 tomorrow" is their 10.
            home = await self.person_zone(bot)
            if home:
                change = dataclasses.replace(change, timezone=home)
        async with self._uow.transaction() as uow:
            space = await for_bot(uow, bot, project)
            people = await self._attendees(uow, bot, space, attendees)
            event = new_event(
                dataclasses.replace(change, attendees=people or None),
                event_id=uuid.uuid5(uuid.NAMESPACE_URL, f"botevent:{run_id}:{step}"),
            )
            await uow.calendar.create(
                event,
                bot.organization_id,
                project_id=space.project_id,
                owner_member_id=space.owner_member_id,
                created_by=bot.name,
            )
            if space.project_id is not None:
                await uow.projects.touch(space.project_id)
            row = await uow.calendar.get(event.id)
        assert row is not None
        first = occurrences(
            row.event, row.event.starts_at, row.event.ends_at + dt.timedelta(days=1), limit=1
        )
        return row, first[0] if first else None

    async def update_for(
        self,
        bot: BotRow,
        *,
        project: str | None,
        ref: str,
        change: Change,
        attendees: Sequence[str] | None = None,
    ) -> EventRow:
        async with self._uow.transaction() as uow:
            space = await for_bot(uow, bot, project)
            row = await self._find(uow, bot, space, ref)
            people = (
                await self._attendees(uow, bot, space, attendees) if attendees is not None else None
            )
            await uow.calendar.save(
                apply_change(row.event, dataclasses.replace(change, attendees=people)),
                updated_by=bot.name,
            )
            done = await uow.calendar.get(row.event.id)
        assert done is not None
        return done

    async def cancel_for(
        self, bot: BotRow, *, project: str | None, ref: str, occurrence: str | None
    ) -> tuple[EventRow, str]:
        """Cancel one occurrence (`occurrence` = its date or start) or the whole event."""
        async with self._uow.transaction() as uow:
            space = await for_bot(uow, bot, project)
            row = await self._find(uow, bot, space, ref)
        if occurrence:
            # A date names that day's occurrence; a time, the one starting then.
            start = parse_when(occurrence, row.event.timezone)
            exact = len(occurrence.strip()) > 10
            end = start + (dt.timedelta(seconds=1) if exact else dt.timedelta(days=1))
            hits = [o for o in occurrences(row.event, start, end, limit=2) if o.start >= start]
            if not hits:
                raise CalendarError(f'"{row.event.title}" does not happen on {occurrence}')
            done = await self.skip(row.event.id, hits[0].start, by=bot.name)
            return done, "one occurrence"
        async with self._uow.transaction() as uow:
            await uow.calendar.delete(row.event.id)
        return row, "the whole event" if row.event.repeat is None else "the whole series"
