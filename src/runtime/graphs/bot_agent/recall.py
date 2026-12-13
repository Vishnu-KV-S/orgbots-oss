"""Between turns — the diary folded into what is true now, and what is still owed.

    every `CONSOLIDATE_AFTER` diary lines → one SUMMARIZATION call over the bot's current
    facts and the new lines → facts (about · aspect, replacing older ones), facts retired,
    promises opened and kept → `bot_memories`

A bot's diary is its own account of each turn. Read back as memory, it misled: a status
it once misreported was repeated from the diary in every report after, and a promise it
made in a message ("I'll update the pipeline") was forgotten the moment the turn ended.
People do this work in their sleep — the day's events become what one knows, and what
one still has to do. So between turns the runtime does it for the bot, in the manner of
sleep-time compute (Letta) and Mem0's add / update / delete pass:

- **Facts, keyed.** A state the diary shows the bot decided, did or was told — a deal's
  stage, a date, an owner — becomes a fact *about* something; a newer one about the same
  thing replaces the old (`store_memory`). Never a number or a status the bot only
  *reported*: a report is a reading of a record, and the record is the source.
- **Retired.** A current fact the new lines show to be no longer true stops being one,
  kept as history.
- **Promises.** What the bot said it would do and has not shown done becomes a fact with
  aspect `promise`, about whom it is owed to — a commitment ledger in memory. It is shown
  every turn until a later line shows it kept, or the one owed it let it go ("Who may
  release an agent's promise?", 2026: a ledger with who is owed each promise lifted
  strict follow-through from 49% to 83%).

**It never costs the turn.** It runs in its own graph node after the reply is
checkpointed; a model that is not there or an answer that cannot be read means the
diary waits for the next review.
"""

from __future__ import annotations

from typing import Any

from pydantic import BaseModel, ConfigDict, Field

from runtime.domain.bot_memory import (
    FACT_ASPECT_CHARS,
    MEMORY_CHARS,
    PROMISE,
    Memory,
    current,
    memory_id,
    provenance,
)
from runtime.domain.enums import WorkClass
from runtime.domain.errors import (
    BudgetExceeded,
    CeilingExceeded,
    MissingCredentials,
    ModelCallNotAllowed,
    ProviderUnavailable,
    SpecError,
)
from runtime.domain.schemas import SCHEMAS
from runtime.gateway.models import ModelRequest
from runtime.graphs.common.structured import _as_object
from runtime.observability.logging import get_logger

log = get_logger("graphs.bot_agent.recall")

CONSOLIDATE_AFTER = 6
"""Diary lines that wait before a review: enough to see what changed, few enough that
nothing is stale for long."""

MAX_FACTS_SHOWN = 40
REVIEW_MAX_OUTPUT_TOKENS = 4_000
"""Room for the model's own reasoning as well as the answer: at 900 a thinking model
spent it all before writing a word, and every review came back empty."""


class FactDraft(BaseModel):
    model_config = ConfigDict(extra="forbid")

    about: str = Field(min_length=1, max_length=FACT_ASPECT_CHARS)
    aspect: str = Field(min_length=1, max_length=FACT_ASPECT_CHARS)
    text: str = Field(min_length=1, max_length=MEMORY_CHARS)
    importance: int = Field(default=3, ge=1, le=5)


class Review(BaseModel):
    """What a between-turns review decided."""

    model_config = ConfigDict(extra="forbid")

    facts: list[FactDraft] = Field(default_factory=list, max_length=8)
    retire: list[str] = Field(
        default_factory=list,
        max_length=10,
        description="[id]s of current facts the diary shows are no longer true, or "
        "promises it shows kept or released.",
    )


MEMORY_REVIEW = SCHEMAS.register(Review, version=1, name="MemoryReview")

REVIEW_SYSTEM = f"""You keep an AI agent's memory true between its turns.
You get its current facts and the newest lines of its diary (its own one-line account of
each turn). Answer with only a JSON object, exactly this shape:
{{"facts": [{{"about": "...", "aspect": "...", "text": "...", "importance": 3}}],
 "retire": ["a1b2c3"]}}

Record a fact only for something the diary shows the agent DECIDED, DID or was TOLD by
someone — a deal's stage it changed, an approval it gave, a date a teammate gave it, who
owns what. Give each its subject (about: the account, person or thing) and aspect (stage,
price, delivery date, owner…), and the fact in one plain sentence with its date. Never
record a number, total or status the agent merely REPORTED or summarised — its reports
are readings of records, not sources; and never upgrade a state (approved is not signed).

Promises: only what the AGENT itself said it would do and the diary does not show done —
record with aspect = "{PROMISE}", about = whom it owes it to, text = what and by when.
Something the agent ASKED someone else for is not its promise: record it, if at all, as
aspect = "waiting on", about = who owes it. Retire a promise only when a later line shows
it done, or the one owed it released it.

Retire a current fact when a newer diary line shows it is no longer true (a newer fact
about the same subject and aspect replaces it by itself — no need to retire that one).
Record nothing that is already a current fact. Empty lists are a fine answer."""


REVIEW_ATTEMPTS = 2
"""A review whose answer can't be read is asked once more, then its lines are set aside."""


def due(memories: list[Memory]) -> list[Memory]:
    """The diary lines not yet reviewed, oldest first — when there are enough of them."""
    waiting = sorted(
        (m for m in memories if m.kind == "episode" and m.reviewed_at is None),
        key=lambda m: m.created_at,
    )
    return waiting if len(waiting) >= CONSOLIDATE_AFTER else []


def review_prompt(facts: list[Memory], diary: list[Memory]) -> str:
    lines = ["Current facts (newest last):"]
    lines += [
        f"- [{m.handle}] {m.subject} · {m.aspect}: {m.content}{provenance(m)}"
        if m.subject
        else f"- [{m.handle}] {m.content}{provenance(m)}"
        for m in facts[-MAX_FACTS_SHOWN:]
    ] or ["(none)"]
    lines += ["", "New diary lines (oldest first):"]
    lines += [f"- {m.created_at:%Y-%m-%d %H:%M}: {m.content}" for m in diary]
    return "\n".join(lines)


async def consolidate(node: Any, bot: Any, *, run_id: Any) -> int:
    """Review the bot's unreviewed diary if enough has built up. Returns how many
    memories changed; never raises for a model that is not there."""
    bots = node.org.bots
    memories = await bots.memories(bot.id)
    diary = due(memories)
    if not diary:
        return 0
    facts = [m for m in current(memories) if m.kind == "fact"]
    schema = SCHEMAS.get(MEMORY_REVIEW)
    payload: Any = None
    for _ in range(REVIEW_ATTEMPTS):
        try:
            response = await node.models.complete(
                node.ctx,
                ModelRequest(
                    prompt=review_prompt(facts, diary),
                    system=REVIEW_SYSTEM,
                    max_output_tokens=REVIEW_MAX_OUTPUT_TOKENS,
                    metadata={"json_schema": schema.json_schema, "schema_ref": MEMORY_REVIEW},
                ),
                work_class=WorkClass.SUMMARIZATION,
                call_site="bot_agent.memory_review",
            )
        except (
            ModelCallNotAllowed,
            ProviderUnavailable,
            MissingCredentials,
            SpecError,
            CeilingExceeded,
            BudgetExceeded,
        ) as exc:
            log.info("bot_agent.memory_review_skipped", reason=str(exc).splitlines()[0][:200])
            return 0
        payload = _as_object(response.text)
        if payload is not None and not schema.check(payload):
            break
    else:
        # Set aside all the same: left unreviewed, every later turn would pay for the
        # same review and likely get the same answer. The lines stay in the diary; only
        # the facts this review would have drawn from them are missed.
        log.info("bot_agent.memory_review_unreadable", bot_id=str(bot.id), lines=len(diary))
        await bots.reviewed(bot.id, [m.id for m in diary])
        return 0
    review = Review.model_validate(payload)
    changed: int = 0
    for i, fact in enumerate(review.facts):
        result = await bots.remember(
            bot.id,
            fact.text,
            new_id=memory_id("review", run_id, i),
            kind="fact",
            importance=fact.importance,
            source_kind="self",
            subject=fact.about,
            aspect=fact.aspect,
            # Traceable to the lines it came from (SodaMem, Zep: every derived fact
            # keeps its evidence).
            source_ref={
                "from": "your diary, reviewed",
                "episodes": [str(m.id) for m in diary],
            },
        )
        changed += result.outcome in ("saved", "replaced")
    changed += await bots.retire(bot.id, review.retire)
    await bots.reviewed(bot.id, [m.id for m in diary])
    log.info(
        "bot_agent.memory_reviewed",
        bot_id=str(bot.id),
        lines=len(diary),
        facts=len(review.facts),
        retired=len(review.retire),
    )
    return changed
