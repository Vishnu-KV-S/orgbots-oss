"""Muscle memory — what a bot learned about a site, kept without being asked.

    a turn that did real work on a site ends → one SUMMARIZATION call over the request,
    the plan and the step log → site skills → `remember` (kind skill)

A bot told to remember where Claude's Research toggle was sometimes did and sometimes
did not, and a new bot on the same job found it again from scratch, fifteen steps of
menus later. A person who has done something once does not decide to remember how:
the hands do. So the runtime asks after every turn that worked in a browser, "what did
this teach about the site?", and keeps the answer as a skill memory — which the
person's other bots read too (`BotService.recollect`).

Learning from runs that worked is the pattern with the best measured gains for web
agents (Agent Workflow Memory, SkillWeaver: +24 to 51% success on WebArena and Mind2Web,
with fewer steps). Two rules keep it honest: only what the step log shows worked, and
only what is true of the site — never the task's content, a page's text or anything
personal. Known skills go in with the request, so a turn that taught nothing new
writes nothing, and a near-duplicate is merged by `remember` rather than added.

**It never costs the turn.** It runs in its own graph node (`bot_agent@1`'s `learn`),
after the pass that wrote the reply has been checkpointed: a model that is not there, an
answer that cannot be read, or a call that hangs means nothing is learned this time —
and never that the reply is decided and sent again.
"""

from __future__ import annotations

from typing import Any

from runtime.domain.bot_memory import memory_id
from runtime.domain.bots import render_ask
from runtime.domain.enums import WorkClass
from runtime.domain.errors import (
    BudgetExceeded,
    CeilingExceeded,
    MissingCredentials,
    ModelCallNotAllowed,
    ProviderUnavailable,
    SpecError,
)
from runtime.gateway.models import ModelRequest
from runtime.observability.logging import get_logger

log = get_logger("graphs.bot_agent.habits")

MIN_BROWSER_STEPS = 3
"""Browser actions a turn must have taken before it is worth asking what it taught: a
"hi" or a lookup in memory teaches nothing about a site."""

MAX_LESSONS = 3
LESSON_CHARS = 500
HABIT_MAX_OUTPUT_TOKENS = 1_500

HABIT_SYSTEM = """\
You keep an AI agent's muscle memory: short, reusable know-how about how websites and
apps work, so next time it goes straight to the right control instead of searching.

You get the task it just did, its plan and its step log. Write what this run showed
about how the site works — where a feature or setting lives, which menus are NOT it,
the clicks that worked, how you can tell it worked, anything the site makes you do
first. One line per site and feature, each starting with "- " and the site, like:
- claude.ai: Research mode = "+" button beside the message box → "Research" (a toggle;
  a "Research mode" pill appears when on). Not in the model picker or "Manual" (that is
  the permission mode).

Rules:
- Only what the step log shows actually worked. Nothing for steps that failed or were
  never confirmed. Name controls by their labels, never by [numbers].
- What is true of the site, not of this task: no topics, results, page text, names,
  emails, amounts, passwords or codes.
- Skip what the agent already knows (listed below) unless this run corrects or adds to
  it — then write the whole corrected line.
- Nothing worth keeping (small talk, a plain lookup, nothing new): answer NONE.
At most 3 lines, each under 400 characters. No preamble."""


def browser_steps(steps: list[str]) -> int:
    """Actions on a page this turn: their log lines end "(now at <url>)"."""
    return sum(1 for line in steps if "(now at " in line)


def parse_lessons(text: str) -> list[str]:
    """The model's lines, or none for NONE or anything that is not a list."""
    lessons: list[str] = []
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith(("- ", "* ")):
            continue
        lesson = " ".join(line[2:].split())
        if lesson and lesson.upper() != "NONE":
            lessons.append(lesson[:LESSON_CHARS])
    return lessons[:MAX_LESSONS]


async def learn(
    node: Any,
    bot: Any,
    *,
    ask: dict[str, Any],
    request: str,
    plan: list[str],
    steps: list[str],
    known_skills: list[str],
    run_id: Any,
    n: int,
    say: Any,
) -> list[str]:
    """Ask what this turn taught about the sites it used, and remember it. Returns what
    was kept; never raises for a model that is not there."""
    if browser_steps(steps) < MIN_BROWSER_STEPS:
        return []
    lines = ["The task, as the agent wrote it down:"]
    lines += render_ask(ask) if ask else [f"Goal: {request[:600]}"]
    if plan:
        lines += ["", "Its plan at the end:", *plan]
    lines += ["", "Its steps (the latest ones):", *steps]
    lines += ["", "Skills it already has:", *([f"- {k}" for k in known_skills] or ["(none)"])]
    try:
        response = await node.models.complete(
            node.ctx,
            ModelRequest(
                prompt="\n".join(lines),
                system=HABIT_SYSTEM,
                max_output_tokens=HABIT_MAX_OUTPUT_TOKENS,
            ),
            work_class=WorkClass.SUMMARIZATION,
            call_site="bot_agent.habits",
        )
    except (
        ModelCallNotAllowed,
        ProviderUnavailable,
        MissingCredentials,
        SpecError,
        CeilingExceeded,
        BudgetExceeded,
    ) as exc:
        log.info("bot_agent.habits_skipped", reason=str(exc).splitlines()[0][:200])
        return []

    kept: list[str] = []
    for i, lesson in enumerate(parse_lessons(response.text)):
        result = await node.org.bots.remember(
            bot.id,
            lesson,
            new_id=memory_id("habit", run_id, n, i),
            kind="skill",
            importance=4,
            source_kind="self",
        )
        await say(
            f"learned{i}",
            "activity",
            "Learned for next time",
            {
                "action": {"type": "remember", "text": lesson},
                "ok": True,
                "note": lesson,
                "kind": "skill",
                "outcome": result.outcome,
                "memory_id": str(result.memory_id),
            },
        )
        kept.append(lesson)
    return kept
