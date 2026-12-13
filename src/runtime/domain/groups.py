"""Group chats and bots messaging bots — the values. Pure.

**A group** is a conversation between a person and two to six of their bots, for work
that needs several of them: one finds the leads, another drafts the emails. The person
says who owns a request with `@Name` (`@everyone` for all of them); a message naming
nobody goes to the group's lead. A bot answers in the group, and hands a part to a
teammate by naming them there. A reply can start a **thread** under one message, so
feedback on one result does not scatter through the main conversation.

**A message to another bot** (`message_bot`) is asynchronous, unlike `ask_bot`, which
gives a helper a task and waits: the recipient picks it up when it is free, works on
it in its own turn, and its reply comes back to the sender as a message of its own —
which wakes the sender to carry on. With `handoff` the recipient *owns* the task from
then on and reports to the person itself; nothing comes back.

**Bots talking to bots can talk forever**, so every message between them carries a hop
count: a reply is one more hop than what it answers, a hand-off on a group's thread is
one more than the message it was in, and past `MAX_HOPS` nothing more is delivered. A
bot also has a daily allowance of messages to other bots. A reply to a reply never
asks for one back.
"""

from __future__ import annotations

import re
import uuid
from collections.abc import Sequence
from dataclasses import dataclass

MIN_MEMBERS = 2
MAX_MEMBERS = 12
"""A company team's size: everyone in a project can share its team chat. Routing
(`route`) keeps a big group cheap — a message wakes whom it is for, not all of them."""
MAX_HOPS = 4
"""How many bot-to-bot deliveries one person's message can set off, end to end."""

DAILY_BOT_MESSAGES = 60
"""Messages one bot may send other bots in a day (`message_bot`, and @mentions in a group)."""

GROUP_HISTORY = 30
"""Group messages a bot reads on its turn."""

MAX_WAIT_HOURS = 6
"""How long a delivery waits for a busy bot before it is dropped with a note."""

EVERYONE = ("everyone", "all")


@dataclass(frozen=True, slots=True)
class Member:
    bot_id: uuid.UUID
    name: str
    label: str = ""
    """What the bot does, in a few words — what a message naming nobody is matched on."""


def mentions(text: str, members: Sequence[Member]) -> tuple[list[uuid.UUID], bool]:
    """Which members a message names, in order, and whether it said `@everyone`.

    Names can have spaces ("Sales Scout"), so this matches the members' own names
    rather than guessing where a mention ends — longest first, so `@Ana Lee` is not
    read as `@Ana` when both exist.
    """
    lowered = text.lower()
    everyone = any(re.search(rf"(?<!\w)@{word}\b", lowered) for word in EVERYONE)
    found: list[tuple[int, uuid.UUID]] = []
    taken: list[tuple[int, int]] = []
    for member in sorted(members, key=lambda m: -len(m.name)):
        pattern = re.compile(rf"(?<!\w)@{re.escape(member.name.lower())}(?![\w])")
        for match in pattern.finditer(lowered):
            span = match.span()
            if any(a < span[1] and span[0] < b for a, b in taken):
                continue
            taken.append(span)
            found.append((span[0], member.bot_id))
            break
    ordered: list[uuid.UUID] = []
    for _, bot_id in sorted(found, key=lambda pair: pair[0]):
        if bot_id not in ordered:
            ordered.append(bot_id)
    return ordered, everyone


def recipients(
    text: str, members: Sequence[Member], *, lead: uuid.UUID | None, author: uuid.UUID | None
) -> list[uuid.UUID]:
    """Who a group message is for. A person's message naming nobody goes to the lead;
    a bot's message naming nobody goes to nobody (it is an answer, not a request)."""
    named, everyone = mentions(text, members)
    if everyone:
        named = [m.bot_id for m in members]
    elif not named and author is None and lead is not None:
        named = [lead]
    return [b for b in named if b != author]


# Words that open a message to someone: "hi", "hey Ana", "ok researcher".
_GREETING = r"(?:hi|hey|hello|yo|ok|okay|thanks|thank you|so|and|now|please)"
# The whole group, said without an @: "everyone ok?", "both of you" anywhere; "all",
# "guys", "team" only as one addresses people — "all say hi", "hi all", "thanks, team" —
# not "is that all?" or "plan the team offsite".
_ALL_GROUP = r"(?:all|guys|team|folks)"
_ALL_WORDS = re.compile(
    rf"\b(?:every(?:one|body)|all of (?:you|us)|you all|y'?all|both of you|each of you)\b"
    rf"|^(?:{_GREETING}[\s,!]+)*{_ALL_GROUP}\b"
    rf"|\b{_GREETING}[\s,]+{_ALL_GROUP}\b"
    rf"|,\s*{_ALL_GROUP}[\s.!?]*$",
    re.IGNORECASE,
)

# Words too common to say what a message is about.
_STOP = frozenset(
    [
        "a",
        "an",
        "and",
        "are",
        "as",
        "at",
        "be",
        "but",
        "by",
        "can",
        "do",
        "does",
        "for",
        "from",
        "get",
        "go",
        "has",
        "have",
        "how",
        "i",
        "if",
        "in",
        "is",
        "it",
        "its",
        "me",
        "my",
        "of",
        "on",
        "or",
        "our",
        "please",
        "so",
        "that",
        "the",
        "their",
        "them",
        "then",
        "there",
        "these",
        "this",
        "to",
        "us",
        "was",
        "we",
        "what",
        "when",
        "where",
        "which",
        "who",
        "why",
        "will",
        "with",
        "you",
        "your",
        "yours",
    ]
)


@dataclass(frozen=True, slots=True)
class Route:
    """Who a person's group message goes to, and how that was decided."""

    to: list[uuid.UUID]
    how: str
    """`mention` (an @), `everyone`, `name` (named without an @), `topic` (one member's job
    matches what it is about) or `lead` (nothing to go on: the lead decides who takes it)."""


def route(text: str, members: Sequence[Member], *, lead: uuid.UUID | None) -> Route:
    """Who a person's message in a group is for, read as people read one.

    In order: an @mention or `@everyone`; the whole group addressed in words ("hi all",
    "everyone", "both of you"); members named without an @ the way one names a person —
    opening the message, or set off by a comma or at its end ("Hi researcher", "what do
    you think, Ana?"); one member whose job, by its label, is what the message is about.
    Failing all of those it goes to the lead, which reads it and either answers or hands
    it to whoever it is for — the judgement a rule cannot make.
    """
    named, everyone = mentions(text, members)
    if everyone:
        return Route([m.bot_id for m in members], "everyone")
    if named:
        return Route(named, "mention")
    if _ALL_WORDS.search(" ".join(text.split())):
        return Route([m.bot_id for m in members], "everyone")
    called = _called(text, members)
    if called:
        return Route(called, "name")
    topical = _topical(text, members)
    if topical is not None:
        return Route([topical], "topic")
    return Route([lead] if lead is not None else [], "lead")


def _called(text: str, members: Sequence[Member]) -> list[uuid.UUID]:
    """Members named as one names a person in a chat, without an @. Two bots with the
    same name are both named — the person cannot tell them apart either."""
    lowered = " ".join(text.lower().split())
    found: list[tuple[int, uuid.UUID]] = []
    for member in sorted(members, key=lambda m: -len(m.name)):
        name = re.escape(member.name.lower().strip())
        if len(name) < 2:
            continue
        vocative = re.compile(
            rf"(?:^(?:{_GREETING}[\s,!]+)*{name}\b"  # opening the message
            rf"|\b{name}\s*[,:!?]"  # set off: "Ana, can you…", "thoughts, Ana?"
            rf"|[,\s]{name}[\s.!?]*$)"  # closing it: "…can you check, ana"
        )
        match = vocative.search(lowered)
        if match is not None:
            found.append((match.start(), member.bot_id))
    ordered: list[uuid.UUID] = []
    for _, bot_id in sorted(found, key=lambda pair: pair[0]):
        if bot_id not in ordered:
            ordered.append(bot_id)
    return ordered


def _words(text: str) -> set[str]:
    out = set()
    for word in re.findall(r"[a-z]+", text.lower()):
        if word in _STOP or len(word) < 3:
            continue
        # "researching", "research", "researcher" are one subject.
        out.add(re.sub(r"(?:ing|ers|er|es|s|ed)$", "", word) or word)
    return out


def _topical(text: str, members: Sequence[Member]) -> uuid.UUID | None:
    """The one member whose name or label shares more of the message's words than any
    other, by at least one. A tie, or nothing shared, is not an answer."""
    said = _words(text)
    if not said:
        return None
    scored = sorted(
        ((len(said & _words(f"{m.name} {m.label}")), m.bot_id) for m in members),
        key=lambda pair: -pair[0],
    )
    if not scored or scored[0][0] == 0:
        return None
    if len(scored) > 1 and scored[1][0] >= scored[0][0]:
        return None
    return scored[0][1]


def wake_id(*parts: object) -> uuid.UUID:
    """One delivery. Derived from what caused it, so a replayed step delivers once."""
    return uuid.uuid5(uuid.NAMESPACE_URL, "botwake:" + ":".join(str(p) for p in parts))


def group_line(author: str, content: str, *, thread: bool = False) -> str:
    return f"{'  ↳ ' if thread else ''}{author}: {content.strip()}"
