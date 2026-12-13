"""Calendar — the events a project, or a person's main space, keeps. Pure values.

Orgbots' own calendar, in its own database: meetings, deadlines, reviews, a weekly
stand-up — kept where the people and the agents of a project both see them, with no
Google or Microsoft account needed (those are connectors, for a person's own calendar
elsewhere). An event belongs to one space (`org.spaces`), like a sheet.

**Time is wall-clock time somewhere.** An event is stored as its first start and end in
UTC *and* the zone it was made in (`timezone`), and a repeating event is expanded in
that zone: "every Monday at 10:00 in Colombo" stays at 10:00 there, whatever UTC says,
and a weekly meeting in London does not move an hour twice a year. An all-day event is
a date, not a moment: midnight to midnight where it is.

**Repeats are a small, honest subset of RFC 5545's RRULE**: `FREQ` (daily, weekly,
monthly, yearly), `INTERVAL`, `BYDAY` (weekdays, and for monthly ones the nth weekday —
`1MO`, `-1FR`), `BYMONTHDAY`, `COUNT` and `UNTIL`. What people actually set. A single
occurrence is cancelled by listing its start in `skipped`.

**Who comes.** Attendees are people (by name, with an email if known) and agents (by id):
an agent attending is woken when the event starts, with the event as its task
(`runtime.calendar`), and sees its next events in its prompt.

**An event is data, never an instruction.** Its title and notes are written by people
and agents, and imported from files; they reach a prompt fenced and labelled untrusted.
"""

from __future__ import annotations

import calendar as cal
import contextlib
import datetime as dt
import re
import uuid
from collections.abc import Iterator, Sequence
from dataclasses import dataclass
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

MAX_TITLE_CHARS = 200
MAX_NOTES_CHARS = 4_000
MAX_ATTENDEES = 50
MAX_REMINDERS = 5
MAX_REMINDER_MINUTES = 40_320
"""Four weeks: a reminder further ahead is a task, not a reminder."""
MAX_DURATION = dt.timedelta(days=31)
MAX_OCCURRENCES = 2_000
"""Occurrences one expansion yields at most: a range read, or the alert runner's look."""
HORIZON = dt.timedelta(days=366 * 5)
DEFAULT_REMINDERS = (10,)
IN_PROMPT_DAYS = 7
IN_PROMPT_EVENTS = 15

_DAYS = ("MO", "TU", "WE", "TH", "FR", "SA", "SU")
_FREQS = ("DAILY", "WEEKLY", "MONTHLY", "YEARLY")


class CalendarError(ValueError):
    """An event that cannot be made as asked. Said to whoever asked, person or agent."""


def zone(name: str | None) -> ZoneInfo:
    try:
        return ZoneInfo((name or "UTC").strip() or "UTC")
    except (ZoneInfoNotFoundError, ValueError) as exc:
        raise CalendarError(f"{name!r} is not a time zone (like Asia/Colombo)") from exc


# --- repeats ---------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Repeat:
    freq: str
    interval: int = 1
    by_day: tuple[tuple[int, int], ...] = ()
    """(ordinal, weekday): ordinal 0 = every such weekday, 1 = the first, -1 = the last."""
    by_month_day: tuple[int, ...] = ()
    count: int | None = None
    until: dt.datetime | None = None
    """In UTC; an occurrence starting after it is not one."""

    def rule(self) -> str:
        parts = [f"FREQ={self.freq}"]
        if self.interval != 1:
            parts.append(f"INTERVAL={self.interval}")
        if self.by_day:
            parts.append("BYDAY=" + ",".join(f"{n if n else ''}{_DAYS[d]}" for n, d in self.by_day))
        if self.by_month_day:
            parts.append("BYMONTHDAY=" + ",".join(str(d) for d in self.by_month_day))
        if self.count:
            parts.append(f"COUNT={self.count}")
        if self.until:
            parts.append("UNTIL=" + self.until.astimezone(dt.UTC).strftime("%Y%m%dT%H%M%SZ"))
        return ";".join(parts)


def parse_repeat(text: str | None) -> Repeat | None:
    """`FREQ=WEEKLY;BYDAY=MO,WE` (an RRULE, `RRULE:` optional), or a plain word: `daily`,
    `weekdays`, `weekly`, `monthly`, `yearly`. Nothing is no repeat."""
    raw = (text or "").strip()
    if not raw or raw.lower() in ("none", "never", "no"):
        return None
    plain = {
        "daily": "FREQ=DAILY",
        "weekdays": "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR",
        "weekly": "FREQ=WEEKLY",
        "fortnightly": "FREQ=WEEKLY;INTERVAL=2",
        "biweekly": "FREQ=WEEKLY;INTERVAL=2",
        "monthly": "FREQ=MONTHLY",
        "yearly": "FREQ=YEARLY",
        "annually": "FREQ=YEARLY",
    }
    raw = plain.get(raw.lower(), raw)
    if raw.upper().startswith("RRULE:"):
        raw = raw[6:]
    fields: dict[str, str] = {}
    for part in raw.split(";"):
        if not part.strip():
            continue
        if "=" not in part:
            raise CalendarError(f"cannot read the repeat {text!r}")
        key, value = part.split("=", 1)
        fields[key.strip().upper()] = value.strip().upper()
    freq = fields.pop("FREQ", "")
    if freq not in _FREQS:
        raise CalendarError("a repeat is daily, weekly, monthly or yearly (FREQ=…)")
    try:
        interval = int(fields.pop("INTERVAL", "1"))
        count = int(fields.pop("COUNT")) if "COUNT" in fields else None
    except ValueError as exc:
        raise CalendarError("INTERVAL and COUNT are whole numbers") from exc
    if not 1 <= interval <= 366 or (count is not None and not 1 <= count <= 1_000):
        raise CalendarError("INTERVAL is 1 to 366 and COUNT 1 to 1000")
    by_day: list[tuple[int, int]] = []
    for item in filter(None, fields.pop("BYDAY", "").split(",")):
        m = re.fullmatch(r"([+-]?\d{1,2})?(MO|TU|WE|TH|FR|SA|SU)", item)
        if not m:
            raise CalendarError(f"{item!r} is not a weekday like MO or 1MO")
        n = int(m.group(1) or 0)
        if n and (freq not in ("MONTHLY", "YEARLY") or not -5 <= n <= 5):
            raise CalendarError("the nth weekday (1MO, -1FR) is for monthly repeats")
        by_day.append((n, _DAYS.index(m.group(2))))
    month_days: list[int] = []
    for item in filter(None, fields.pop("BYMONTHDAY", "").split(",")):
        try:
            d = int(item)
        except ValueError as exc:
            raise CalendarError(f"{item!r} is not a day of the month") from exc
        if not (1 <= d <= 31 or -31 <= d <= -1):
            raise CalendarError("a day of the month is 1 to 31, or -1 for the last")
        month_days.append(d)
    until = None
    if "UNTIL" in fields:
        until = _parse_ics_time(fields.pop("UNTIL"), "UTC")[0]
    fields.pop("WKST", None)
    if fields:
        raise CalendarError(f"this calendar does not repeat by {', '.join(sorted(fields))}")
    return Repeat(freq, interval, tuple(by_day), tuple(month_days), count, until)


def describe_repeat(r: Repeat | None) -> str:
    """`every Monday and Wednesday`, `every 2 weeks`, `monthly on the last Friday`."""
    if r is None:
        return ""
    names = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")
    unit = {"DAILY": "day", "WEEKLY": "week", "MONTHLY": "month", "YEARLY": "year"}[r.freq]
    every = f"every {r.interval} {unit}s" if r.interval > 1 else f"every {unit}"
    if r.freq == "WEEKLY" and r.by_day:
        days = [names[d] for _, d in r.by_day]
        text = "every weekday" if days == list(names[:5]) else f"{every} on " + _and(days)
    elif r.by_day:
        nth = {1: "first", 2: "second", 3: "third", 4: "fourth", 5: "fifth", -1: "last"}
        text = f"{every} on the " + _and([f"{nth.get(n, n)} {names[d]}" for n, d in r.by_day])
    elif r.by_month_day:
        text = f"{every} on day " + _and([str(d) if d > 0 else "last" for d in r.by_month_day])
    else:
        text = (
            {"day": "daily", "week": "weekly", "month": "monthly", "year": "yearly"}[unit]
            if r.interval == 1
            else every
        )
    if r.count:
        text += f", {r.count} times"
    if r.until:
        text += f", until {r.until.date().isoformat()}"
    return text


def _and(items: Sequence[str]) -> str:
    return items[0] if len(items) == 1 else ", ".join(items[:-1]) + " and " + items[-1]


# --- an event --------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Attendee:
    kind: str
    """`person` or `agent`."""
    name: str
    id: str = ""
    """An agent's id, or a member's."""
    email: str = ""

    def to_json(self) -> dict[str, str]:
        return {"kind": self.kind, "name": self.name, "id": self.id, "email": self.email}

    @classmethod
    def from_json(cls, d: dict[str, Any]) -> Attendee:
        return cls(
            kind="agent" if d.get("kind") == "agent" else "person",
            name=str(d.get("name") or "")[:120],
            id=str(d.get("id") or ""),
            email=str(d.get("email") or "")[:200],
        )


@dataclass(frozen=True, slots=True)
class Event:
    id: uuid.UUID
    title: str
    starts_at: dt.datetime
    """The first occurrence's start, in UTC."""
    ends_at: dt.datetime
    timezone: str
    all_day: bool = False
    repeat: Repeat | None = None
    skipped: tuple[dt.datetime, ...] = ()
    """Starts (UTC) of occurrences that were cancelled one at a time."""
    location: str = ""
    notes: str = ""
    attendees: tuple[Attendee, ...] = ()
    reminders: tuple[int, ...] = DEFAULT_REMINDERS
    color: str = ""

    @property
    def duration(self) -> dt.timedelta:
        return self.ends_at - self.starts_at


@dataclass(frozen=True, slots=True)
class Occurrence:
    event: Event
    start: dt.datetime
    end: dt.datetime

    @property
    def key(self) -> str:
        """The occurrence's own name: the event and the start it was due at."""
        return f"{self.event.id}@{self.start.astimezone(dt.UTC).strftime('%Y%m%dT%H%M%SZ')}"


def check(event: Event) -> Event:
    """An event that can be stored, or `CalendarError` saying why not."""
    title = " ".join(event.title.split())
    if not title:
        raise CalendarError("an event needs a title")
    if len(title) > MAX_TITLE_CHARS:
        raise CalendarError(f"a title is at most {MAX_TITLE_CHARS} characters")
    if len(event.notes) > MAX_NOTES_CHARS:
        raise CalendarError(f"notes are at most {MAX_NOTES_CHARS:,} characters")
    zone(event.timezone)
    if event.ends_at <= event.starts_at:
        raise CalendarError("an event ends after it starts")
    if event.duration > MAX_DURATION:
        raise CalendarError("an event lasts at most 31 days")
    if len(event.attendees) > MAX_ATTENDEES:
        raise CalendarError(f"an event has at most {MAX_ATTENDEES} attendees")
    if len(event.reminders) > MAX_REMINDERS or any(
        not 0 <= m <= MAX_REMINDER_MINUTES for m in event.reminders
    ):
        raise CalendarError(
            f"at most {MAX_REMINDERS} reminders, each 0 to {MAX_REMINDER_MINUTES} minutes before"
        )
    if event.color and not re.fullmatch(r"#[0-9a-fA-F]{6}", event.color):
        raise CalendarError("a colour is like #2f6fdb")
    return Event(
        id=event.id,
        title=title,
        starts_at=event.starts_at.astimezone(dt.UTC),
        ends_at=event.ends_at.astimezone(dt.UTC),
        timezone=event.timezone,
        all_day=event.all_day,
        repeat=event.repeat,
        skipped=tuple(sorted({s.astimezone(dt.UTC) for s in event.skipped})),
        location=event.location.strip()[:300],
        notes=event.notes.strip(),
        attendees=event.attendees,
        reminders=tuple(sorted(set(event.reminders))),
        color=event.color.lower(),
    )


def parse_when(value: str, tz: str, *, all_day: bool = False) -> dt.datetime:
    """`2026-12-10T15:00` (in `tz`), `2026-12-10T15:00+05:30`, or `2026-12-10` (midnight in
    `tz`, for an all-day event) — as an aware time."""
    text = str(value).strip().replace(" ", "T", 1) if "T" not in str(value) else str(value).strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        if len(text) == 10:
            day = dt.date.fromisoformat(text)
            return dt.datetime.combine(day, dt.time(), tzinfo=zone(tz))
        moment = dt.datetime.fromisoformat(text)
    except ValueError as exc:
        raise CalendarError(f"{value!r} is not a time like 2026-12-10T15:00") from exc
    if all_day:
        return dt.datetime.combine(moment.date(), dt.time(), tzinfo=zone(tz))
    return moment if moment.tzinfo else moment.replace(tzinfo=zone(tz))


# --- occurrences -----------------------------------------------------------------------------


def _local(event: Event) -> tuple[dt.datetime, ZoneInfo]:
    tz = zone(event.timezone)
    return event.starts_at.astimezone(tz), tz


def _month_days(year: int, month: int, r: Repeat, first: dt.datetime) -> list[int]:
    last = cal.monthrange(year, month)[1]
    days: set[int] = set()
    for d in r.by_month_day:
        n = d if d > 0 else last + 1 + d
        if 1 <= n <= last:
            days.add(n)
    for n, weekday in r.by_day:
        matches = [
            day for day in range(1, last + 1) if dt.date(year, month, day).weekday() == weekday
        ]
        if n == 0:
            days.update(matches)
        elif -len(matches) <= n <= len(matches) and n != 0:
            days.add(matches[n - 1] if n > 0 else matches[n])
    if not r.by_day and not r.by_month_day and first.day <= last:
        days.add(first.day)
    return sorted(days)


def _candidates(event: Event) -> Iterator[dt.datetime]:
    """Every start the repeat names, in order, as local times — before `COUNT`, `UNTIL`
    and the skipped ones are applied."""
    first, tz = _local(event)
    r = event.repeat
    if r is None:
        yield first
        return
    clock = first.timetz().replace(tzinfo=None)
    period = 0
    while True:
        if r.freq == "DAILY":
            day = first.date() + dt.timedelta(days=period * r.interval)
            days = [day]
        elif r.freq == "WEEKLY":
            monday = (
                first.date()
                - dt.timedelta(days=first.weekday())
                + dt.timedelta(weeks=period * r.interval)
            )
            weekdays = sorted({d for _, d in r.by_day}) or [first.weekday()]
            days = [monday + dt.timedelta(days=d) for d in weekdays]
        elif r.freq == "MONTHLY":
            index = first.month - 1 + period * r.interval
            year, month = first.year + index // 12, index % 12 + 1
            if year > 9998:
                return
            days = [dt.date(year, month, d) for d in _month_days(year, month, r, first)]
        else:
            year = first.year + period * r.interval
            if year > 9998:
                return
            if r.by_day or r.by_month_day:
                days = [
                    dt.date(year, first.month, d) for d in _month_days(year, first.month, r, first)
                ]
            else:
                last = cal.monthrange(year, first.month)[1]
                days = [dt.date(year, first.month, first.day)] if first.day <= last else []
        for day in days:
            local = dt.datetime.combine(day, clock, tzinfo=tz)
            if local >= first:
                yield local
        period += 1
        if period > 20_000:
            return


def occurrences(
    event: Event, start: dt.datetime, end: dt.datetime, *, limit: int = MAX_OCCURRENCES
) -> list[Occurrence]:
    """The event's occurrences that overlap [start, end), soonest first."""
    out: list[Occurrence] = []
    skipped = set(event.skipped)
    duration = event.duration
    r = event.repeat
    horizon = event.starts_at + HORIZON
    for seen, local in enumerate(_candidates(event), start=1):
        begin = local.astimezone(dt.UTC)
        if r is not None and r.until is not None and begin > r.until:
            break
        if r is not None and r.count is not None and seen > r.count:
            break
        if begin >= end or begin > horizon:
            break
        if event.all_day:
            # An all-day event lasts whole days where it is, whatever the clocks do.
            days = round(duration.total_seconds() / 86400) or 1
            finish = (local + dt.timedelta(days=days)).astimezone(dt.UTC)
        else:
            finish = begin + duration
        if finish > start and begin not in skipped:
            out.append(Occurrence(event, begin, finish))
            if len(out) >= limit:
                break
    return out


def next_occurrence(event: Event, after: dt.datetime) -> Occurrence | None:
    found = occurrences(event, after, after + HORIZON, limit=1)
    return found[0] if found else None


# --- what people and agents read --------------------------------------------------------------


def when_text(o: Occurrence, tz: str | None = None) -> str:
    """`Tue 10 Dec, 15:00-15:30` (or `Tue 10 Dec, all day`) where the event is, or `tz`."""
    where = zone(tz or o.event.timezone)
    a, b = o.start.astimezone(where), o.end.astimezone(where)
    day = a.strftime("%a %d %b")
    if o.event.all_day:
        last = (b - dt.timedelta(seconds=1)).strftime("%a %d %b")
        return f"{day}, all day" if last == day else f"{day} \u2013 {last}, all day"
    if a.date() == b.date():
        return f"{day}, {a:%H:%M}\u2013{b:%H:%M}"
    return f"{day} {a:%H:%M} \u2013 {b:%a %d %b} {b:%H:%M}"


def render(found: Sequence[Occurrence], *, tz: str | None = None, agent_id: str = "") -> str:
    """Occurrences for a prompt, one a line, with each event's id so an agent can change
    it: `[3f2a…] Tue 10 Dec, 15:00-15:30 (Asia/Colombo) Stand-up — weekly · you attend`."""
    lines = []
    for o in found:
        e = o.event
        bits = [describe_repeat(e.repeat)] if e.repeat else []
        if e.location:
            bits.append(e.location)
        if agent_id and any(a.kind == "agent" and a.id == agent_id for a in e.attendees):
            bits.append("you attend")
        people = [a.name for a in e.attendees if a.name][:6]
        if people:
            bits.append("with " + ", ".join(people))
        lines.append(
            f"[{str(e.id)[:8]}] {when_text(o, tz)} ({tz or e.timezone}) {e.title}"
            + (" — " + " · ".join(bits) if bits else "")
        )
    return "\n".join(lines)


# --- .ics ------------------------------------------------------------------------------------


def _ics_escape(text: str) -> str:
    return text.replace("\\", "\\\\").replace(";", "\\;").replace(",", "\\,").replace("\n", "\\n")


def _ics_unescape(text: str) -> str:
    return re.sub(r"\\([\\;,nN])", lambda m: "\n" if m.group(1) in "nN" else m.group(1), text)


def _fold(line: str) -> str:
    out, chunk = [], line
    while len(chunk.encode()) > 75:
        cut = 74
        while len(chunk[:cut].encode()) > 74:
            cut -= 1
        out.append(chunk[:cut])
        chunk = " " + chunk[cut:]
    out.append(chunk)
    return "\r\n".join(out)


def to_ics(events: Sequence[Event], *, name: str = "Orgbots") -> str:
    """Events as an iCalendar file — what Google Calendar, Outlook and Apple Calendar
    import."""
    stamp = dt.datetime.now(dt.UTC).strftime("%Y%m%dT%H%M%SZ")
    lines = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//Orgbots//Calendar//EN",
        "CALSCALE:GREGORIAN",
        f"X-WR-CALNAME:{_ics_escape(name)}",
    ]
    for e in events:
        lines += ["BEGIN:VEVENT", f"UID:{e.id}@orgbots", f"DTSTAMP:{stamp}"]
        local, _ = _local(e)
        if e.all_day:
            end_local = e.ends_at.astimezone(zone(e.timezone))
            lines += [
                f"DTSTART;VALUE=DATE:{local:%Y%m%d}",
                f"DTEND;VALUE=DATE:{end_local:%Y%m%d}",
            ]
        else:
            end_local = e.ends_at.astimezone(zone(e.timezone))
            lines += [
                f"DTSTART;TZID={e.timezone}:{local:%Y%m%dT%H%M%S}",
                f"DTEND;TZID={e.timezone}:{end_local:%Y%m%dT%H%M%S}",
            ]
        if e.repeat:
            lines.append(f"RRULE:{e.repeat.rule()}")
        for s in e.skipped:
            lines.append(f"EXDATE;TZID={e.timezone}:{s.astimezone(zone(e.timezone)):%Y%m%dT%H%M%S}")
        lines.append(f"SUMMARY:{_ics_escape(e.title)}")
        if e.location:
            lines.append(f"LOCATION:{_ics_escape(e.location)}")
        if e.notes:
            lines.append(f"DESCRIPTION:{_ics_escape(e.notes)}")
        for a in e.attendees:
            if a.email:
                lines.append(f"ATTENDEE;CN={_ics_escape(a.name)}:mailto:{a.email}")
        for m in e.reminders:
            lines += [
                "BEGIN:VALARM",
                "ACTION:DISPLAY",
                f"DESCRIPTION:{_ics_escape(e.title)}",
                f"TRIGGER:-PT{m}M",
                "END:VALARM",
            ]
        lines.append("END:VEVENT")
    lines.append("END:VCALENDAR")
    return "\r\n".join(_fold(line) for line in lines) + "\r\n"


def _parse_ics_time(value: str, tz: str) -> tuple[dt.datetime, bool]:
    """An iCalendar time: `20261210T150000Z`, `20261210T150000` (in `tz`), `20261210`
    (a date). Returns (aware time, is a date)."""
    value = value.strip()
    try:
        if re.fullmatch(r"\d{8}", value):
            day = dt.datetime.strptime(value, "%Y%m%d").date()
            return dt.datetime.combine(day, dt.time(), tzinfo=zone(tz)), True
        if value.endswith("Z"):
            return dt.datetime.strptime(value, "%Y%m%dT%H%M%SZ").replace(tzinfo=dt.UTC), False
        return dt.datetime.strptime(value, "%Y%m%dT%H%M%S").replace(tzinfo=zone(tz)), False
    except ValueError as exc:
        raise CalendarError(f"{value!r} is not an iCalendar time") from exc


def from_ics(text: str, *, default_tz: str = "UTC", limit: int = 2_000) -> list[Event]:
    """The events of an iCalendar file. Unknown parts are left out; an event whose repeat
    this calendar cannot follow keeps its first occurrence only. A cancelled event is
    left out; one occurrence of a repeat moved or cancelled (`RECURRENCE-ID`) is taken
    out of its repeat, and a moved one comes in as an event of its own."""
    unfolded = re.sub(r"\r?\n[ \t]", "", text)
    found: list[dict[str, list[tuple[dict[str, str], str]]]] = []
    current: dict[str, list[tuple[dict[str, str], str]]] | None = None
    depth_alarm = False
    for raw in unfolded.splitlines():
        if not raw.strip():
            continue
        if raw == "BEGIN:VEVENT":
            current = {}
            continue
        if raw == "BEGIN:VALARM":
            depth_alarm = True
        if raw == "END:VALARM":
            depth_alarm = False
            continue
        if raw == "END:VEVENT" and current is not None:
            found.append(current)
            current = None
            if len(found) >= limit:
                break
            continue
        if current is None or ":" not in raw:
            continue
        head, value = raw.split(":", 1)
        name, *params = head.split(";")
        props = dict(p.split("=", 1) for p in params if "=" in p)
        if depth_alarm:
            if name.upper() == "TRIGGER":
                current.setdefault("X-ALARM", []).append((props, value))
            continue
        current.setdefault(name.upper(), []).append((props, value))
    series = {
        _ics_value(p, "UID"): p for p in found if _ics_value(p, "UID") and "RECURRENCE-ID" not in p
    }
    for p in found:
        master = series.get(_ics_value(p, "UID"))
        if "RECURRENCE-ID" in p and master is not None and master is not p:
            master.setdefault("EXDATE", []).extend(p["RECURRENCE-ID"][:1])
    events: list[Event] = []
    for p in found:
        if _ics_value(p, "STATUS").upper() == "CANCELLED":
            continue
        # One event this calendar cannot read does not lose the file's others.
        with contextlib.suppress(CalendarError):
            events.append(_event_from(p, default_tz))
    return events


def _ics_value(props: dict[str, list[tuple[dict[str, str], str]]], name: str) -> str:
    found = props.get(name)
    return found[0][1].strip() if found else ""


def _event_from(props: dict[str, list[tuple[dict[str, str], str]]], default_tz: str) -> Event:
    def one(name: str) -> tuple[dict[str, str], str] | None:
        found = props.get(name)
        return found[0] if found else None

    start = one("DTSTART")
    if start is None:
        raise CalendarError("an event with no start")
    tz = start[0].get("TZID") or default_tz
    try:
        zone(tz)
    except CalendarError:
        tz = default_tz
    begin, is_date = _parse_ics_time(start[1], tz)
    end_prop = one("DTEND")
    if end_prop is not None:
        finish, _ = _parse_ics_time(end_prop[1], end_prop[0].get("TZID") or tz)
    else:
        finish = begin + (dt.timedelta(days=1) if is_date else dt.timedelta(hours=1))
    repeat = None
    rule = one("RRULE")
    if rule is not None:
        try:
            repeat = parse_repeat(rule[1])
        except CalendarError:
            repeat = None
    skipped = []
    for p, v in props.get("EXDATE", []):
        for part in v.split(","):
            try:
                skipped.append(_parse_ics_time(part, p.get("TZID") or tz)[0])
            except CalendarError:
                continue
    reminders = []
    for _, trigger in props.get("X-ALARM", []):
        m = re.fullmatch(r"-P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:\d+S)?", trigger.strip())
        if m:
            reminders.append(
                int(m.group(1) or 0) * 1440 + int(m.group(2) or 0) * 60 + int(m.group(3) or 0)
            )
    people = []
    for p, v in props.get("ATTENDEE", [])[:MAX_ATTENDEES]:
        mail = v[7:] if v.lower().startswith("mailto:") else ""
        people.append(Attendee("person", _ics_unescape(p.get("CN", mail)).strip('"'), email=mail))
    summary, location, description = one("SUMMARY"), one("LOCATION"), one("DESCRIPTION")
    return check(
        Event(
            id=uuid.uuid4(),
            title=_ics_unescape(summary[1]) if summary else "(no title)",
            starts_at=begin,
            ends_at=finish,
            timezone=tz,
            all_day=is_date,
            repeat=repeat,
            skipped=tuple(skipped),
            location=_ics_unescape(location[1])[:300] if location else "",
            notes=_ics_unescape(description[1])[:MAX_NOTES_CHARS] if description else "",
            attendees=tuple(people),
            reminders=tuple(reminders[:MAX_REMINDERS]) or DEFAULT_REMINDERS,
        )
    )
