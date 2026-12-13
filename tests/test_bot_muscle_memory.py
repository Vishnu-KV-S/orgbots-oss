"""Muscle memory: what worked on a site is kept without being asked, and every bot of the
same person knows it.

A new Researcher, asked to run Claude's Research mode, hunted through the model picker
and the permission menu for a dozen steps — while the Researcher before it had saved
exactly where the toggle is. Its memory was its own; the new bot had none. Now a turn
that did real work in the browser is asked what it showed about the site (`habits`),
and skill memories are shared between the person's bots (`BotService.recollect`).
"""

from __future__ import annotations

import datetime as dt
import uuid
from typing import Any

import pytest

from runtime.domain.bot_memory import (
    Memory,
    Recollection,
    render_memories,
    select_shared,
    terms,
)
from runtime.domain.errors import ToolTimeout
from runtime.graphs.bot_agent.habits import parse_lessons
from runtime.graphs.policies import compile_graph
from runtime.graphs.registry import get_graph
from runtime.org.bots import BotService
from runtime.settings import Settings
from tests.test_bots import FakeBots, FakePageGateway, ScriptedModel, _Bot, _Ctx, _Node, _Org, _turn

NOW = dt.datetime.now(dt.UTC)
SKILL = (
    "claude.ai: Research mode = '+' button beside the message box → 'Research' toggle. "
    "Not in the model picker or 'Manual'."
)


def _skill(content: str, by: str = "Researcher") -> Memory:
    return Memory(uuid.uuid4(), "skill", content, 4, False, NOW, None, 0, "team", by)


def test_a_site_is_found_by_its_name() -> None:
    assert "claude" in terms("open https://claude.ai/new")
    assert "amazon" in terms("www.amazon.in/cart")
    assert "claude" in terms("do a research on claude")


def test_other_bots_skills_come_to_mind_when_they_bear_on_the_task() -> None:
    other_site = _skill("github.com: new issue = Issues tab → New issue")
    picked = select_shared([_skill(SKILL), other_site], [], "do a research on claude", NOW)
    assert [m.content for m in picked] == [SKILL]

    # One it already knows itself is not repeated.
    mine = Memory(uuid.uuid4(), "skill", SKILL, 4, False, NOW, None)
    assert select_shared([_skill(SKILL)], [mine], "research on claude", NOW) == []

    shown = render_memories(Recollection(shown=[], hidden=0, shared=picked))
    assert SKILL in shown and "learned by Researcher" in shown


def test_lessons_are_read_from_a_list_and_none_is_nothing() -> None:
    assert parse_lessons("NONE") == []
    assert parse_lessons("Here you go:\n- a.com: x = y\n- b.com: z\nthanks") == [
        "a.com: x = y",
        "b.com: z",
    ]


async def test_a_turn_that_worked_on_a_site_keeps_what_it_learned() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    lesson = "site.test: login = 'Log in' link at the top → the login form"
    model = ScriptedModel(
        [
            {
                "thought": "Open it",
                "action": "navigate",
                "url": "https://site.test",
                "plan": ["[>] open the site", "[ ] log in"],
            },
            {"thought": "Go to login", "action": "click", "element": 1},
            {"thought": "Look", "action": "scroll", "direction": "down"},
            {"thought": "Done", "action": "reply", "text": "The login page is open."},
        ],
        habit=f"- {lesson}",
    )
    out = await _turn(_Node(_Ctx(), FakePageGateway(), model, _Org(bots)), bot.id)

    assert out["status"] == "replied"
    (asked,) = model.habit_prompts
    assert "open the site" in asked and "now at https://site.test" in asked
    assert [m.content for m in bots.mems() if m.kind == "skill"] == [lesson]
    (said,) = bots.said("activity")[-1:]
    assert said.payload["action"]["type"] == "remember" and said.payload["note"] == lesson


async def test_small_talk_teaches_nothing_and_asks_nothing() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    model = ScriptedModel([{"thought": "Hi", "action": "reply", "text": "Hi!"}], habit="- x")
    await _turn(_Node(_Ctx(), FakePageGateway(), model, _Org(bots)), bot.id)
    assert model.habit_prompts == [] and bots.mems() == []


class _BrokenHabits(ScriptedModel):
    """Decides as scripted, and fails every muscle-memory call."""

    def __init__(self, steps: list[dict[str, Any]], error: Exception) -> None:
        super().__init__(steps)
        self.error = error

    async def complete(self, ctx, req, *, work_class, call_site):  # type: ignore[no-untyped-def]
        if call_site == "bot_agent.habits":
            self.habit_prompts.append(req.prompt)
            raise self.error
        return await super().complete(ctx, req, work_class=work_class, call_site=call_site)


_WORKED_ON_A_SITE = [
    {"thought": "Open it", "action": "navigate", "url": "https://site.test"},
    {"thought": "Go to login", "action": "click", "element": 1},
    {"thought": "Look", "action": "scroll", "direction": "down"},
    {"thought": "Done", "action": "reply", "text": "The login page is open."},
]


@pytest.mark.parametrize(
    "error", [RuntimeError("the habit model fell over"), ToolTimeout("habit call hung")]
)
async def test_a_lesson_that_fails_never_costs_or_repeats_the_reply(
    error: Exception, settings: Settings
) -> None:
    """Learning is its own node (`learn`), after the reply's pass is checkpointed. A
    lesson that fails — even a transient fault, retried until the retries run out — is
    skipped: the turn still ends replied, and the reply is decided and sent once. The
    script has exactly four decisions, so a re-run reply pass would have nothing to pop."""
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    model = _BrokenHabits(list(_WORKED_ON_A_SITE), error)
    fast = settings.model_copy(update={"node_max_attempts": 2})
    graph = compile_graph(get_graph("bot_agent@1")(), fast, None)
    result = await graph.ainvoke(
        {"input": {"bot_id": str(bot.id)}},
        config={"recursion_limit": 60},
        context=_Node(_Ctx(), FakePageGateway(), model, _Org(bots)),
    )

    assert result["output"]["status"] == "replied"
    assert [m.content for m in bots.said("bot")] == ["The login page is open."]
    assert len(model.prompts) == 4, "the reply was decided once"
    expected = 2 if isinstance(error, ToolTimeout) else 1
    assert len(model.habit_prompts) == expected, "a transient fault is retried; a bug is not"
    assert bots.mems() == []


# --- Postgres -----------------------------------------------------------------------


async def test_a_new_bot_knows_what_its_teammates_learned(
    uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    from runtime.runtime.bots import BotManager
    from runtime.runtime.run_service import RunService

    manager = BotManager(uow_factory, RunService(uow_factory, settings=settings))
    await manager.ensure_organization(organization_id, "muscle memory")
    old = await manager.create(organization_id, name="Researcher")
    new = await manager.create(organization_id, name="Researcher 2")
    service = BotService(uow_factory)
    await service.remember(old.id, SKILL, new_id=uuid.uuid4(), kind="skill", importance=4)
    await service.remember(old.id, "Vishnu likes short answers", new_id=uuid.uuid4())

    seen = await service.recollect(new.id, "do a research on claude", rehearse=True)
    assert [(m.content, m.source_name) for m in seen.shared] == [(SKILL, "Researcher")]
    assert all(m.kind == "skill" for m in seen.shared), "only how sites work is shared"
    # The bot that learned it does not see its own skill twice.
    mine = await service.recollect(old.id, "do a research on claude", rehearse=False)
    assert mine.shared == [] and any(m.content == SKILL for m in mine.shown)
