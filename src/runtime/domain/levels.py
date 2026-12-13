"""Where a bot sits — main, project or personal — and which other bots it may reach.

**Main** agents (`kind` `main`) are the ones a person keeps above their projects: they
understand the whole of the work, and may message, read and write into everything
below them. A main agent's helpers are main-level too (`BotRepository.create` hands a
helper its parent's kind), so a main agent's team is one tier.

**Project** agents work inside one project (`project_id`), alone or as a team. They see
their own project and nothing above it: a project agent cannot message a main agent,
read its conversation or open its drive. It still *answers* one — a reply to a main
agent's message is relayed back on the wake (`GroupService.relay_reply`), which is not
reaching it.

**Personal** agents are the ones not in any project and not main — bots made before
projects existed, or taken out of one. They may message each other, and read nobody.

Every bot-to-bot path asks here: `message_bot` and the peers a prompt names (`may_message`),
`read_chat` and reading another team's drive (`may_read`), and writing into one
(`may_write_drive`). Nothing here reads the database; the callers pass rows.
"""

from __future__ import annotations

from typing import Any, Literal

Level = Literal["main", "project", "personal"]

MAIN: Level = "main"
PROJECT: Level = "project"
PERSONAL: Level = "personal"


def level_of(bot: Any) -> Level:
    if getattr(bot, "kind", "bot") == "main":
        return MAIN
    return PROJECT if getattr(bot, "project_id", None) is not None else PERSONAL


def shared_with(src: Any, dst: Any) -> bool:
    """Another person's private bot is out of reach at any level."""
    owner = getattr(dst, "owner_member_id", None)
    return owner in (None, getattr(src, "owner_member_id", None)) or (
        getattr(dst, "visibility", "private") == "team"
    )


def may_message(src: Any, dst: Any) -> bool:
    """Whether `src` may start a conversation with `dst` (`message_bot`)."""
    if src.id == dst.id or not shared_with(src, dst):
        return False
    here, there = level_of(src), level_of(dst)
    if here == MAIN:
        return True
    if there == MAIN:
        return False
    if here == PROJECT:
        return there == PROJECT and src.project_id == dst.project_id
    return there == PERSONAL


def may_read(src: Any, dst: Any) -> bool:
    """Whether `src` may read `dst`'s conversation and its team's drive. A personal bot
    reads nobody's; above that, reading follows messaging."""
    return level_of(src) != PERSONAL and may_message(src, dst)


def may_write_drive(src: Any, dst: Any) -> bool:
    """Whether `src` may write into `dst`'s team drive: only a main agent, and only into
    a project's or a personal bot's — never another main team's, which is that team's
    own. Deleting and moving stay with each team, whatever its level."""
    return level_of(src) == MAIN and level_of(dst) != MAIN and may_message(src, dst)


def why_not(src: Any, dst: Any) -> str:
    """Why `src` may not reach `dst`, in words for the bot's step log."""
    if not shared_with(src, dst):
        return f"{dst.name} is another person's private agent"
    here, there = level_of(src), level_of(dst)
    if there == MAIN:
        return (
            f"{dst.name} is a main agent, above your project; a project agent cannot reach "
            "it — reply to your person, and it reads your work from there"
        )
    if here == PROJECT:
        return f"{dst.name} works outside your project; you reach only your project's agents"
    return f"{dst.name} works in a project; an agent outside it cannot reach it"
