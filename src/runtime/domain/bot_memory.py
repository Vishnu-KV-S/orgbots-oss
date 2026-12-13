"""A bot's job brief and its long-term memory — the values. Pure, like `domain.bots`.

**The brief is the primary instruction**: what an employee is handed on day one. A
mission, the duties that follow from it, the lines it must not cross, how it should
work, and when to come back and ask. It is written by the person, or — for a helper —
by the bot that created it, and either the bot itself or its parent may revise it
later. Every revision is kept, with who made it and why, so a bot that rewrote its own
job is a diff a person can read and undo. A person can lock a brief; a locked brief is
one no bot may change.

**Memory is modelled on how people remember**, not on a notes field:

- *Kinds.* Facts, the person's preferences, people and contacts, skills (how a thing
  was done last time), and episodes — one diary line per finished turn, written
  automatically, which is what lets a bot answer "what did we do last week?" long
  after the conversation has scrolled out of its context.
- *Recall is selective.* Everything is kept (up to `MAX_MEMORIES`), but a prompt
  carries only what matters now: pinned memories and strong preferences always, then
  the best of the rest by **relevance** to the conversation, **importance**, and
  **recency** of last use — the same three signals a person's recall leans on. What
  is not shown can still be searched with the `recall` action.
- *Rehearsal.* A memory that is recalled is refreshed, so what keeps being useful
  stays easy to reach and what never is fades.
- *Consolidation.* Saving what is already known strengthens the existing memory
  instead of storing a second copy.
- *Forgetting.* Past the cap, the weakest unpinned memories go first — old, unused,
  unimportant — never a pinned one; facts no longer true go before any of them.

**Facts change, and memory says so** (migration 071). A fact *about* something — a
`subject` and an `aspect`, "Moonlight Diner" · "stage" — is current until a newer one
about the same thing replaces it; the old one stays as history (`invalid_at`,
`superseded_by`) and never reaches a prompt again. This is the bi-temporal fact of
Zep/Graphiti, keyed rather than guessed by similarity: a stale value cannot win a
recall it is not in. **Every memory says where it came from** (`source_ref`): a file
and the version it was read at — flagged when the file has moved on (`stale`) — a
teammate, the person, or the bot's own words. The diary is the bot's own account of
what it did, and is shown as that: never a source for a number or a state.

**A team remembers together.** What a project's agents record for each other —
decisions, approvals, dates — is one shared store (`project_memories`), superseded the
same way, each fact with who recorded it and when. **Between turns**, the diary is
reviewed (`graphs.bot_agent.recall`) and folded into current facts, retiring what it
shows to be wrong — sleep-time consolidation, after Letta and Mem0.
"""

from __future__ import annotations

import math
import re
import uuid
from collections.abc import Iterable, Sequence
from dataclasses import dataclass, field
from datetime import datetime
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

# --- the brief ---------------------------------------------------------------------------

_LINE = 400
_LINES = 12


def _clean_lines(value: Iterable[str]) -> list[str]:
    out: list[str] = []
    for item in value:
        line = " ".join(str(item).split()).removeprefix("- ").strip()
        if line and line not in out:
            out.append(line[:_LINE])
    return out[:_LINES]


class BotBrief(BaseModel):
    """A bot's primary instruction. Every field optional; an empty brief is allowed."""

    model_config = ConfigDict(extra="forbid")

    mission: str = Field(
        default="",
        max_length=1_500,
        description="The job in one or two sentences: what this bot is for.",
    )
    duties: list[str] = Field(default_factory=list, description="Responsibilities, one per line.")
    boundaries: list[str] = Field(
        default_factory=list, description="Lines it must never cross, one per line."
    )
    style: str = Field(default="", max_length=800, description="How it works and communicates.")
    escalation: str = Field(
        default="",
        max_length=800,
        description="When to stop and ask its person (or the bot that created it).",
    )
    notes: str = Field(
        default="", max_length=4_000, description="Standing instructions and anything else."
    )

    @field_validator("duties", "boundaries", mode="before")
    @classmethod
    def _lines(cls, value: object) -> list[str]:
        if value is None:
            return []
        if isinstance(value, str):
            return _clean_lines(value.splitlines())
        if isinstance(value, list | tuple):
            return _clean_lines(str(v) for v in value)
        raise ValueError("expected a list of lines")

    def is_empty(self) -> bool:
        return not any(
            (self.mission, self.duties, self.boundaries, self.style, self.escalation, self.notes)
        )

    def render(self) -> str:
        parts: list[str] = []
        if self.mission.strip():
            parts.append(f"Mission: {self.mission.strip()}")
        if self.duties:
            parts.append("Responsibilities:\n" + "\n".join(f"- {d}" for d in self.duties))
        if self.boundaries:
            parts.append(
                "Boundaries — never cross these:\n" + "\n".join(f"- {b}" for b in self.boundaries)
            )
        if self.style.strip():
            parts.append(f"Working style: {self.style.strip()}")
        if self.escalation.strip():
            parts.append(f"When to stop and ask: {self.escalation.strip()}")
        if self.notes.strip():
            parts.append(f"Standing notes:\n{self.notes.strip()}")
        return "\n".join(parts)


class BriefPatch(BaseModel):
    """A change to a brief, as a bot writes it: only the fields it names change.

    Lists are replaced whole, not merged — a bot that wants to add a duty restates the
    list — so a patch always says exactly what the field will be afterwards.
    """

    model_config = ConfigDict(extra="forbid")

    mission: str | None = Field(default=None, max_length=1_500)
    duties: list[str] | None = None
    boundaries: list[str] | None = None
    style: str | None = Field(default=None, max_length=800)
    escalation: str | None = Field(default=None, max_length=800)
    notes: str | None = Field(default=None, max_length=4_000)

    def is_empty(self) -> bool:
        return all(getattr(self, name) is None for name in type(self).model_fields)

    def apply(self, brief: BotBrief) -> BotBrief:
        changes = {k: v for k, v in self.model_dump().items() if v is not None}
        return BotBrief.model_validate({**brief.model_dump(), **changes})


def brief_changes(before: BotBrief, after: BotBrief) -> list[str]:
    """The names of the fields that differ — what a revision line says changed."""
    return [name for name in BotBrief.model_fields if getattr(before, name) != getattr(after, name)]


def revision_id(run_id: object, step: int, target: object) -> uuid.UUID:
    """A brief revision written by a run's step. Derived, so a replay is a no-op."""
    return uuid.uuid5(uuid.NAMESPACE_URL, f"botbrief:{run_id}:{step}:{target}")


EditorKind = Literal["person", "self", "parent"]


# --- memory ------------------------------------------------------------------------------

MemoryKind = Literal["fact", "preference", "person", "skill", "episode"]
MEMORY_KINDS: tuple[MemoryKind, ...] = ("preference", "person", "fact", "skill", "episode")

KIND_TITLES: dict[str, str] = {
    "preference": "Your person's preferences",
    "person": "People and contacts",
    "fact": "Facts",
    "skill": "Skills — how you did things before",
    "episode": "Your diary — earlier work",
}

MAX_MEMORIES = 600
"""Kept per bot. Past this, the weakest unpinned memories are forgotten."""

MEMORY_CHARS = 600
"""One memory. Longer is a document, not a memory."""

PROMPT_MEMORY_CHARS = 3_500
"""Memory carried into one prompt."""

ALWAYS_SHOWN_IMPORTANCE = 4
"""Preferences at least this important are in every prompt, like pinned memories."""

RECENCY_HALF_LIFE_DAYS = 14.0

SourceKind = Literal["self", "person", "parent", "system", "bot", "team"]

FACT_ASPECT_CHARS = 60
"""A subject or aspect: a name, not a sentence."""

ABOUT_BOOST = 0.9
"""Extra pull for a fact about something the conversation names: what the work is on
comes to mind before what merely shares a word with it."""


@dataclass(frozen=True, slots=True)
class Memory:
    id: uuid.UUID
    kind: str
    content: str
    importance: int
    pinned: bool
    created_at: datetime
    last_recalled_at: datetime | None
    recall_count: int = 0
    source_kind: str = "self"
    source_name: str = ""
    subject: str = ""
    aspect: str = ""
    invalid_at: datetime | None = None
    source_ref: dict[str, object] = field(default_factory=dict)
    reviewed_at: datetime | None = None
    """For a diary line: when the between-turns review folded it into facts."""

    @property
    def handle(self) -> str:
        return memory_handle(self.id)

    @property
    def current(self) -> bool:
        return self.invalid_at is None

    @property
    def key(self) -> tuple[str, str] | None:
        return fact_key(self.subject, self.aspect)


def fact_key(subject: str | None, aspect: str | None) -> tuple[str, str] | None:
    """What a fact is about, as two facts are the same thing by: case and spacing
    aside. A fact with no subject is not keyed (it is matched by similarity)."""
    s = " ".join((subject or "").lower().split())
    if not s:
        return None
    return s, " ".join((aspect or "").lower().split())


def clean_name(value: str | None) -> str:
    return " ".join((value or "").split())[:FACT_ASPECT_CHARS]


def current(memories: Sequence[Memory]) -> list[Memory]:
    """What is still true: every memory no newer one has replaced."""
    return [m for m in memories if m.current]


def same_subject(a: str, b: str) -> bool:
    """Whether two names are one thing: equal, or one the short form of the other
    ("Moonlight" and "Moonlight Diner") — resolved the same way on write and on read,
    the symmetric key StaleBench found to keep stale values out of recall."""
    ta, tb = terms(a), terms(b)
    if not ta or not tb:
        return " ".join(a.lower().split()) == " ".join(b.lower().split())
    return ta <= tb or tb <= ta


def canonical(memories: Sequence[Memory], subject: str) -> str:
    """The name a subject already goes by in memory, if it has one — so a short form
    files under the full name rather than starting a second subject."""
    for m in sorted(current(memories), key=lambda m: -len(m.subject)):
        if m.subject and same_subject(m.subject, subject):
            return m.subject
    return subject


def replaced_by(memories: Sequence[Memory], subject: str, aspect: str) -> list[Memory]:
    """The current facts a new one about `subject` · `aspect` replaces."""
    key = fact_key(subject, aspect)
    if key is None:
        return []
    return [
        m
        for m in memories
        if m.current
        and m.key is not None
        and m.key[1] == key[1]
        and same_subject(m.subject, subject)
    ]


def memory_handle(memory_id: uuid.UUID) -> str:
    """The short id a bot uses to revise or forget a memory: 6 hex characters."""
    return memory_id.hex[:6]


def memory_id(scope: str, *parts: object) -> uuid.UUID:
    """A memory written by a run: same run, same step → same id, so replay is a no-op."""
    return uuid.uuid5(uuid.NAMESPACE_URL, f"botmem:{scope}:" + ":".join(map(str, parts)))


_WORD = re.compile(r"[a-z0-9][a-z0-9'.@-]*")
_STOP = frozenset(
    """a an and are as at be but by can do for from has have he her his i if in into is it
    its me my no not of on or our she so that the their them then there they this to us
    was we were what when which who will with you your""".split()  # noqa: SIM905
)


def terms(text: str) -> set[str]:
    """Content words, lightly stemmed — enough for "flights" to find "flight"."""
    out: set[str] = set()
    for word in _WORD.findall(text.lower()):
        word = word.strip(".'-")
        if len(word) < 2 or word in _STOP:
            continue
        if "." in word and not word[0].isdigit():
            # A site, as "claude.ai" or "www.amazon.in": its name matches "claude".
            labels = [x for x in word.split(".") if x and x != "www"]
            if labels and len(labels[0]) >= 2 and labels[0] not in _STOP:
                out.add(labels[0])
        for suffix in ("ing", "ies", "es", "s", "ed"):
            if len(word) > len(suffix) + 3 and word.endswith(suffix):
                word = word[: -len(suffix)]
                break
        out.add(word)
    return out


def similarity(a: str, b: str) -> float:
    """Overlap of content words, 0..1 — how near-duplicate two memories are."""
    ta, tb = terms(a), terms(b)
    if not ta or not tb:
        return 1.0 if " ".join(a.lower().split()) == " ".join(b.lower().split()) else 0.0
    return len(ta & tb) / len(ta | tb)


DUPLICATE_SIMILARITY = 0.8


def find_duplicate(memories: Sequence[Memory], kind: str, content: str) -> Memory | None:
    """An existing current memory of the same kind that says the same thing."""
    best: tuple[float, Memory] | None = None
    for m in memories:
        if m.kind != kind or not m.current:
            continue
        score = similarity(m.content, content)
        if score >= DUPLICATE_SIMILARITY and (best is None or score > best[0]):
            best = (score, m)
    return None if best is None else best[1]


def clean_memory(content: str) -> str:
    text = " ".join(content.split()).removeprefix("- ").strip()
    return text[:MEMORY_CHARS]


def _age_days(memory: Memory, now: datetime) -> float:
    seen = memory.last_recalled_at or memory.created_at
    return max(0.0, (now - seen).total_seconds() / 86_400)


def recency(memory: Memory, now: datetime) -> float:
    """1.0 just now, 0.5 after `RECENCY_HALF_LIFE_DAYS` without use, and so on."""
    return math.pow(0.5, _age_days(memory, now) / RECENCY_HALF_LIFE_DAYS)


def relevance(memory: Memory, query: set[str]) -> float:
    if not query:
        return 0.0
    # What a fact is about counts as its words too: "Moonlight stage" finds the fact
    # keyed so even when its sentence says "moved to negotiating".
    mine = terms(f"{memory.subject} {memory.aspect} {memory.content}")
    if not mine:
        return 0.0
    hits = len(mine & query)
    # Share of the memory's own words the conversation touches, softened so one shared
    # word in a long memory still counts for something.
    return min(1.0, hits / math.sqrt(len(mine) * max(1, min(len(query), 12))))


def about(memory: Memory, query: set[str]) -> bool:
    """Whether the conversation names what this fact is about — by its full name, or
    by its first word when that is a name of its own ("Moonlight")."""
    if not memory.subject:
        return False
    named = terms(memory.subject)
    if named and named <= query:
        return True
    first = next(iter(terms(memory.subject.split()[0])), "")
    return len(first) >= 4 and first in query


def strength(memory: Memory, now: datetime, query: set[str] | None = None) -> float:
    """How readily this memory comes to mind: relevance, importance and recency,
    with a little credit for having been useful before, and more for being about what
    the conversation is on."""
    query = query or set()
    rehearsal = min(0.2, 0.04 * memory.recall_count)
    return (
        1.6 * relevance(memory, query)
        + 0.8 * (memory.importance / 5)
        + 0.7 * recency(memory, now)
        + rehearsal
        + (ABOUT_BOOST if about(memory, query) else 0.0)
    )


PROMISE = "promise"
"""The aspect of a fact that is something the bot owes someone (`graphs.bot_agent.recall`)."""


def is_promise(memory: Memory) -> bool:
    return memory.current and memory.aspect.strip().lower() == PROMISE


def always_shown(memory: Memory) -> bool:
    """Pinned memories, strong preferences and open promises: in every prompt — a
    promise out of sight is a promise broken."""
    return (
        memory.pinned
        or is_promise(memory)
        or (memory.kind == "preference" and memory.importance >= ALWAYS_SHOWN_IMPORTANCE)
    )


@dataclass(frozen=True, slots=True)
class Recollection:
    shown: list[Memory]
    hidden: int
    """How many memories exist that this prompt does not carry."""
    shared: list[Memory] = field(default_factory=list)
    """Skills the person's other bots learned that bear on this conversation
    (`select_shared`): read, not revised — they are another bot's to change."""
    team: list[Memory] = field(default_factory=list)
    """What the bot's project knows together (`project_memories`), current only."""
    stale: frozenset[uuid.UUID] = frozenset()
    """Shown memories read from a file that has changed since."""


SHARED_SKILL_CHARS = 1_500
"""Room in one prompt for other bots' skills — on top of the bot's own memory."""


def select_shared(
    shared: Sequence[Memory],
    own: Sequence[Memory],
    context: str,
    now: datetime,
    *,
    budget: int = SHARED_SKILL_CHARS,
) -> list[Memory]:
    """Other bots' skills that match this conversation, strongest first.

    Only ones that share a word with it — a site's name, the feature — because another
    bot's skill on an unrelated site is noise; and not one this bot already knows (its
    own skill wins: it is the one it can revise)."""
    query = terms(context)
    mine = [m for m in own if m.kind == "skill"]
    picked: list[Memory] = []
    used = 0
    for m in sorted(shared, key=lambda m: strength(m, now, query), reverse=True):
        if relevance(m, query) <= 0:
            continue
        if any(similarity(m.content, o.content) >= DUPLICATE_SIMILARITY for o in mine + picked):
            continue
        cost = len(m.content) + 30
        if used + cost > budget:
            break
        picked.append(m)
        used += cost
    return picked


TEAM_MEMORY_CHARS = 1_800
"""Room in one prompt for what the bot's project knows together."""


def select_team(
    memories: Sequence[Memory], context: str, now: datetime, *, budget: int = TEAM_MEMORY_CHARS
) -> list[Memory]:
    """A project's current shared facts, the ones about what the conversation is on
    first, newest first among equals — until the budget is spent."""
    query = terms(context)
    picked: list[Memory] = []
    used = 0
    ranked = sorted(
        current(memories), key=lambda m: (strength(m, now, query), m.created_at), reverse=True
    )
    for m in ranked:
        cost = len(m.content) + len(m.subject) + len(m.aspect) + 40
        if used + cost > budget:
            continue
        picked.append(m)
        used += cost
    return sorted(picked, key=lambda m: m.created_at)


def select_for_prompt(
    memories: Sequence[Memory],
    context: str,
    now: datetime,
    *,
    budget: int = PROMPT_MEMORY_CHARS,
    episodes: int = 5,
) -> Recollection:
    """What comes to mind for this conversation.

    In order: pinned memories and strong preferences; the latest few diary lines (so
    the bot always knows what it was last doing); then the strongest of the rest for
    this context — until the character budget is spent.
    """
    total = len(memories)
    memories = current(memories)
    query = terms(context)
    chosen: list[Memory] = []
    used = 0

    def take(m: Memory) -> bool:
        nonlocal used
        cost = len(m.content) + len(m.subject) + len(m.aspect) + 12
        if used + cost > budget:
            return False
        chosen.append(m)
        used += cost
        return True

    first = sorted((m for m in memories if always_shown(m)), key=lambda m: -m.importance)
    for m in first:
        take(m)
    recent = sorted(
        (m for m in memories if m.kind == "episode" and m not in chosen),
        key=lambda m: m.created_at,
        reverse=True,
    )[:episodes]
    for m in recent:
        take(m)
    rest = sorted(
        (m for m in memories if m not in chosen),
        key=lambda m: strength(m, now, query),
        reverse=True,
    )
    for m in rest:
        if not take(m) and used > budget * 0.9:
            break
    return Recollection(shown=chosen, hidden=total - len(chosen))


def search(memories: Sequence[Memory], query: str, now: datetime, limit: int = 8) -> list[Memory]:
    """`recall`: the memories that match a query, best first. A memory must share at
    least one word with the query — recall is a search, not a free association."""
    q = terms(query)
    if not q:
        return []
    hits = [m for m in memories if relevance(m, q) > 0]
    return sorted(hits, key=lambda m: strength(m, now, q), reverse=True)[:limit]


def to_forget(memories: Sequence[Memory], now: datetime, cap: int = MAX_MEMORIES) -> list[Memory]:
    """Which memories go when there are more than `cap`: the weakest unpinned ones."""
    excess = len(memories) - cap
    if excess <= 0:
        return []
    # What is no longer true goes first, oldest first: history is worth less than any
    # current memory.
    candidates = sorted(
        (m for m in memories if not m.pinned),
        key=lambda m: (m.current, strength(m, now)),
    )
    return candidates[:excess]


def provenance(memory: Memory) -> str:
    """Where a memory came from, as the bot reads it after the memory itself."""
    ref = memory.source_ref or {}
    if ref.get("file"):
        version = f" v{ref['version']}" if ref.get("version") else ""
        whose = f" in {ref['drive']}'s drive" if ref.get("drive") else ""
        return f" — from {ref['file']}{version}{whose}"
    if ref.get("from"):
        return f" — from {ref['from']}"
    if memory.source_kind in ("person", "parent", "bot", "team") and memory.source_name:
        verb = "said" if memory.source_kind == "bot" else "from"
        return (
            f" — {memory.source_name} {verb}" if verb == "said" else f" — from {memory.source_name}"
        )
    return ""


def _fact_line(memory: Memory, stale: frozenset[uuid.UUID]) -> str:
    label = (
        f"{memory.subject} · {memory.aspect}: "
        if memory.subject and memory.aspect
        else f"{memory.subject}: "
        if memory.subject
        else ""
    )
    flag = (
        " ⚠ that file has changed since — re-read it before you rely on this"
        if memory.id in stale
        else ""
    )
    return (
        f"{label}{memory.content}{' (pinned)' if memory.pinned else ''}{provenance(memory)}{flag}"
    )


def render_memories(recollection: Recollection) -> str:
    if not recollection.shown and not recollection.shared and not recollection.team:
        return ""
    lines = [
        "Your memory — what you know from earlier work, current facts only (a fact about "
        "something is replaced when you remember a newer one about the same subject and "
        "aspect). The [id] lets you revise (remember with `memory`) or forget one."
    ]
    owed = [m for m in recollection.shown if is_promise(m)]
    if owed:
        lines.append(
            "Promises you made and have not shown kept — do them, or tell whoever is owed "
            "why not. When one is done, retire it: forget its [id], or remember the outcome "
            "with the same about and aspect:"
        )
        lines += [f"- [{m.handle}] to {m.subject}: {m.content}{provenance(m)}" for m in owed]
    for kind in MEMORY_KINDS:
        group = [m for m in recollection.shown if m.kind == kind and not is_promise(m)]
        if kind == "episode":
            group.sort(key=lambda m: m.created_at)
        if not group:
            continue
        lines.append(
            f"{KIND_TITLES[kind]} — your own account of what you did and said, true on the "
            "day written. It is NOT a source: a number or a state in it may have changed "
            "since, so state one from the current record, not from here:"
            if kind == "episode"
            else f"{KIND_TITLES[kind]}:"
        )
        for m in group:
            if kind == "episode":
                lines.append(f"- [{m.handle}] {m.created_at.date().isoformat()}: {m.content}")
            else:
                lines.append(f"- [{m.handle}] {_fact_line(m, recollection.stale)}")
    if recollection.hidden:
        lines.append(
            f"({recollection.hidden} older or less relevant memories are not shown; use "
            "`recall` to search them.)"
        )
    if recollection.shared:
        lines.append(
            "Skills your person's other bots learned — how they did it on these sites. "
            "Follow them like your own; if one turns out wrong, remember the right way as "
            "your own skill:"
        )
        lines += [f"- {m.content} — learned by {m.source_name}" for m in recollection.shared]
    if recollection.team:
        lines.append(
            "Team knowledge — what your project's agents recorded for everyone, current "
            "only (a newer entry about the same thing replaced the old). Trust it over your "
            "own diary; add to it with remember and share = true:"
        )
        lines += [
            f"- {_fact_line(m, recollection.stale)} — {m.source_name or 'a teammate'}, "
            f"{m.created_at.date().isoformat()}"
            for m in recollection.team
        ]
    return "\n".join(lines)


def episode_from_turn(asked: str, reply: str, kind: str) -> str:
    """The fallback diary line when the model did not write one."""
    asked = " ".join(asked.split())[:160]
    reply = " ".join(reply.split())[:240]
    verb = "asked them" if kind == "ask_user" else "replied"
    return clean_memory(f"Asked: {asked} — I {verb}: {reply}" if asked else f"I {verb}: {reply}")
