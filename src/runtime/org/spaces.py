"""Spaces — where a person's work apps keep their things: a project, or their main space.

Sheets, and the apps after it, keep each thing in one of two places. A **project**'s
things are shared by everyone working on it — its person and its agents. A person's
**main** space holds what is theirs above every project, kept with their main agents.

Who reaches which follows `domain.levels`: a main agent works in its person's main space
and in any of their projects, by name; a project agent only in its own project; a
personal agent — in no project and not main — in neither, since it reads nobody's. A
person reaches their own main space and their own projects (`api.spaces`).
"""

from __future__ import annotations

import uuid
from dataclasses import dataclass

from runtime.domain.levels import MAIN, level_of
from runtime.persistence.repositories.bots import BotRow
from runtime.persistence.uow import UnitOfWork

MAIN_WORDS = frozenset({"", "main", "mine", "my main", "main space", "personal"})


class SpaceRefusedError(Exception):
    """A space a bot may not work in, or one that names nothing. Told to the bot."""


@dataclass(frozen=True, slots=True)
class Space:
    project_id: uuid.UUID | None
    """None for a main space."""
    owner_member_id: uuid.UUID | None
    """Whose main space; for a project, its owner. None when nobody signs in."""
    label: str
    """How a prompt or a page names it: `main` or the project's name."""

    @property
    def is_main(self) -> bool:
        return self.project_id is None


async def for_bot(uow: UnitOfWork, bot: BotRow, project: str | None) -> Space:
    """The space a bot's step means. A main agent's is its person's main space unless it
    names a project; a project agent's is its own project, named or not."""
    wanted = (project or "").strip().lower()
    if level_of(bot) == MAIN:
        if wanted in MAIN_WORDS:
            return Space(None, bot.owner_member_id, "main")
        projects = await uow.projects.list_for(bot.organization_id, bot.owner_member_id)
        found = next((p for p in projects if p.name.strip().lower() == wanted), None)
        if found is None:
            known = ", ".join(f'"{p.name}"' for p in projects) or "none yet"
            raise SpaceRefusedError(
                f'no project called "{project}"; leave project out for your person\'s main '
                f"space, or name one of theirs: {known}"
            )
        return Space(found.id, found.owner_member_id, found.name)
    own = await uow.projects.get(bot.project_id) if bot.project_id is not None else None
    if own is None:
        raise SpaceRefusedError(
            "you work in no project, so you have no sheets; a main agent or your person can "
            "share one through a file instead"
        )
    if wanted and wanted not in MAIN_WORDS and wanted != own.name.strip().lower():
        raise SpaceRefusedError(f'you work only in your own project, "{own.name}"')
    if wanted in MAIN_WORDS - {""}:
        raise SpaceRefusedError(
            f"your person's main space is their main agents'; yours is \"{own.name}\""
        )
    return Space(own.id, own.owner_member_id, own.name)


def may_reach(bot: BotRow, space: Space) -> bool:
    """Whether a bot may work in a space it was handed by id (a sheet it was shown)."""
    if level_of(bot) == MAIN:
        return space.owner_member_id in (None, bot.owner_member_id)
    return space.project_id is not None and space.project_id == bot.project_id
