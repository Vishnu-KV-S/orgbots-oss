"""Where the person is: the time zone their app sends (`X-Timezone`), kept per person.

The phone and the browser know their zone; the server does not, and an agent asked for
"10 tomorrow" has to know whose 10. Routes a person acts through call `remember_zone`,
which stores the zone when it changes (migration 075) — once, not on every request.
"""

from __future__ import annotations

from fastapi import Request
from sqlalchemy.exc import DBAPIError

from runtime.api.bots import _organization, _uow
from runtime.api.identity import current_member
from runtime.domain.calendar import CalendarError, zone

HEADER = "x-timezone"


async def remember_zone(request: Request) -> None:
    name = (request.headers.get(HEADER) or "").strip()[:64]
    if not name:
        return
    try:
        zone(name)
    except CalendarError:
        return
    org = await _organization(request)
    member = await current_member(request)
    key = (org, member.id if member is not None else None)
    known: dict[object, str] = request.app.state.__dict__.setdefault("person_zones", {})
    if known.get(key) == name:
        return
    try:
        async with _uow(request).transaction() as uow:
            await uow.timezones.set(org, key[1], name)
    except DBAPIError:
        return  # a database not migrated to 075 yet: nothing to remember it in
    known[key] = name
