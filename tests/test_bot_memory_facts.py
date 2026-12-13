"""Memory that knows what is true now (migration 071): facts about something replace the
older ones, a memory says where it came from and is flagged when its file moves on, a
project's agents remember together, open promises stay in sight, and between turns the
diary is folded into facts (`graphs.bot_agent.recall`)."""

from __future__ import annotations

import datetime as dt
import json
import uuid
from types import SimpleNamespace
from typing import Any

from runtime.domain.bot_memory import (
    Memory,
    Recollection,
    canonical,
    current,
    render_memories,
    replaced_by,
    select_for_prompt,
    select_team,
)
from runtime.domain.files import Editor, team_of
from runtime.graphs.bot_agent.recall import CONSOLIDATE_AFTER, REVIEW_ATTEMPTS, consolidate, due
from runtime.org.bots import Remembered
from runtime.org.files import TeamDrive
from tests.test_project_roles import _team, api  # noqa: F401 — the fixture

NOW = dt.datetime(2026, 12, 9, 12, tzinfo=dt.UTC)


def _m(content: str, **kw: Any) -> Memory:
    base: dict[str, Any] = {
        "id": uuid.uuid4(),
        "kind": "fact",
        "content": content,
        "importance": 3,
        "pinned": False,
        "created_at": NOW,
        "last_recalled_at": None,
    }
    return Memory(**{**base, **kw})


def test_a_fact_is_replaced_by_a_newer_one_about_the_same_thing_even_by_a_short_name() -> None:
    old = _m("Moonlight Diner is negotiating", subject="Moonlight Diner", aspect="stage")
    price = _m("15% approved", subject="Moonlight Diner", aspect="discount")
    gone = _m("was outreach", subject="Moonlight Diner", aspect="stage", invalid_at=NOW)
    mems = [old, price, gone]
    # The same thing by its short name; another aspect of it is untouched; history is
    # not replaced again.
    assert replaced_by(mems, "moonlight", "Stage") == [old]
    assert canonical(mems, "Moonlight") == "Moonlight Diner"
    assert canonical(mems, "Brew & Bike") == "Brew & Bike"
    assert current(mems) == [old, price]


def test_recall_carries_what_is_true_now_and_what_is_about_the_conversation() -> None:
    stale = _m("Moonlight Diner signed", subject="Moonlight Diner", aspect="stage", invalid_at=NOW)
    now = _m("Moonlight Diner negotiating", subject="Moonlight Diner", aspect="stage")
    other = [_m(f"note {i} about coffee roasting temperatures") for i in range(30)]
    seen = select_for_prompt([stale, now, *other], "where is moonlight at?", NOW, budget=400)
    assert stale not in seen.shown, "a replaced fact never reaches a prompt"
    assert seen.shown[0] == now, "what the conversation names comes first"


def test_promises_are_always_in_sight_and_sources_are_named() -> None:
    promise = _m(
        "Update /sales/pipeline.md with Brew & Bike's stage by Friday",
        subject="Priya",
        aspect="promise",
    )
    read = _m(
        "House Blend: 200 lb on hand",
        subject="House Blend",
        aspect="stock",
        source_ref={"file": "/ops/stock.md", "version": 3, "drive": "Maya"},
    )
    diary = _m("Gave the weekly report: 1/6 signed", kind="episode")
    seen = select_for_prompt([*[_m(f"filler {i} " * 30) for i in range(20)], promise], "", NOW)
    assert promise in seen.shown, "an open promise is shown however full the prompt is"
    text = render_memories(
        Recollection(shown=[promise, read, diary], hidden=0, stale=frozenset({read.id}))
    )
    assert "Promises you made" in text and "to Priya: Update /sales/pipeline.md" in text
    assert (
        "House Blend · stock: House Blend: 200 lb on hand — from /ops/stock.md v3 in Maya's drive"
        in text
    )
    assert "⚠ that file has changed since" in text
    assert "It is NOT a source" in text and "1/6 signed" in text


def test_team_knowledge_is_current_and_says_who_recorded_it() -> None:
    date = _m(
        "Hill Country earliest delivery Thu 24 Dec",
        subject="Hill Country Hotel",
        aspect="first delivery",
        source_kind="team",
        source_name="Omar",
    )
    gone = _m("old", subject="Hill Country Hotel", aspect="first delivery", invalid_at=NOW)
    picked = select_team([date, gone], "hill country rfp", NOW)
    assert picked == [date]
    text = render_memories(Recollection(shown=[], hidden=0, team=picked))
    assert "Team knowledge" in text and "Hill Country Hotel · first delivery" in text
    assert "— Omar, 2026-12-09" in text


# --- between turns ---------------------------------------------------------------------


class _Bots:
    def __init__(self, memories: list[Memory]) -> None:
        self.mems = memories
        self.saved: list[tuple[str, str, str, dict[str, Any]]] = []
        self.retired: list[str] = []
        self.marked: list[uuid.UUID] = []

    async def memories(self, bot_id: Any) -> list[Memory]:
        return self.mems

    async def remember(self, bot_id: Any, content: str, **kw: Any) -> Remembered:
        self.saved.append((kw["subject"], kw["aspect"], content, kw["source_ref"]))
        return Remembered(kw["new_id"], "saved")

    async def retire(self, bot_id: Any, handles: list[str]) -> int:
        self.retired += handles
        return len(handles)

    async def reviewed(self, bot_id: Any, ids: list[uuid.UUID]) -> None:
        self.marked += ids


class _Model:
    def __init__(self, answer: dict[str, Any]) -> None:
        self.answer = answer
        self.prompts: list[str] = []

    async def complete(self, ctx: Any, req: Any, *, work_class: Any, call_site: str) -> Any:
        self.prompts.append(req.prompt)
        return SimpleNamespace(text=json.dumps(self.answer))


async def test_the_diary_is_folded_into_facts_and_promises_between_turns() -> None:
    wrong = _m("Moonlight Diner signed", subject="Moonlight Diner", aspect="stage")
    lines = [
        _m(f"turn {i}", kind="episode", created_at=NOW + dt.timedelta(minutes=i))
        for i in range(CONSOLIDATE_AFTER)
    ]
    bots = _Bots([wrong, *lines])
    model = _Model(
        {
            "facts": [
                {
                    "about": "Priya",
                    "aspect": "promise",
                    "text": "Send Priya the Hill Country delivery date (9 Dec)",
                }
            ],
            "retire": [wrong.handle],
        }
    )
    node = SimpleNamespace(org=SimpleNamespace(bots=bots), models=model, ctx=None)
    bot = SimpleNamespace(id=uuid.uuid4())

    assert await consolidate(node, bot, run_id=uuid.uuid4()) == 2
    assert f"[{wrong.handle}] Moonlight Diner · stage" in model.prompts[0]
    ((about, aspect, text, ref),) = bots.saved
    assert (about, aspect) == ("Priya", "promise") and "delivery date" in text
    assert ref["from"] == "your diary, reviewed" and len(ref["episodes"]) == CONSOLIDATE_AFTER
    assert bots.retired == [wrong.handle] and bots.marked == [m.id for m in lines]

    # Reviewed lines wait for nothing; too few new ones are not worth a call.
    assert due(lines[:-1]) == []


async def test_an_unreadable_review_is_asked_again_then_set_aside() -> None:
    lines = [_m(f"turn {i}", kind="episode") for i in range(CONSOLIDATE_AFTER)]
    bots = _Bots(lines)
    model = _Model({"nope": 1})
    node = SimpleNamespace(org=SimpleNamespace(bots=bots), models=model, ctx=None)
    assert await consolidate(node, SimpleNamespace(id=uuid.uuid4()), run_id=uuid.uuid4()) == 0
    assert len(model.prompts) == REVIEW_ATTEMPTS
    assert bots.saved == [], "nothing is drawn from an answer that can't be read"
    assert bots.marked == [m.id for m in lines], "and the next turn doesn't pay for it again"


# --- Postgres --------------------------------------------------------------------------


async def test_facts_supersede_and_a_team_remembers_together(
    api: Any,  # noqa: F811 — the fixture
    uow_factory: Any,
) -> None:
    service, a = await _team(api, uow_factory)
    mo, pat = a["Mo"], a["Pat"]
    first = await service.remember(
        mo.id,
        "Moonlight Diner is in outreach",
        new_id=uuid.uuid4(),
        subject="Moonlight Diner",
        aspect="stage",
    )
    again = await service.remember(
        mo.id,
        "Moonlight is negotiating at 15%",
        new_id=uuid.uuid4(),
        subject="moonlight",
        aspect="stage",
    )
    assert (first.outcome, again.outcome) == ("saved", "replaced")
    mems = await service.memories(mo.id)
    now = [m for m in mems if m.current and m.subject]
    assert [(m.subject, m.content) for m in now] == [
        ("Moonlight Diner", "Moonlight is negotiating at 15%")
    ]
    assert any(not m.current for m in mems), "the old one is kept as history"
    assert await service.retire(mo.id, [now[0].handle]) == 1

    # Shared: every agent in the project recalls it, with who recorded it.
    shared = await service.share(
        pat,
        "Hill Country earliest delivery Thu 24 Dec",
        new_id=uuid.uuid4(),
        subject="Hill Country Hotel",
        aspect="first delivery",
    )
    later = await service.share(
        pat,
        "Hill Country earliest delivery Tue 22 Dec",
        new_id=uuid.uuid4(),
        subject="Hill Country",
        aspect="first delivery",
    )
    assert (shared.outcome, later.outcome) == ("saved", "replaced")
    seen = await service.recollect(
        mo.id, "when can hill country get its first delivery?", rehearse=False
    )
    assert [(m.content, m.source_name) for m in seen.team] == [
        ("Hill Country earliest delivery Tue 22 Dec", "Pat")
    ]
    view = (await api.get(f"/v1/projects/{pat.project_id}/knowledge?history=true")).json()
    assert [f["current"] for f in view["facts"]] == [True, False]


async def test_a_memory_read_from_a_file_is_flagged_when_the_file_moves_on(
    api: Any,  # noqa: F811 — the fixture
    uow_factory: Any,
) -> None:
    service, a = await _team(api, uow_factory)
    pat = a["Pat"]
    drive = TeamDrive(uow_factory)
    made = await drive.create(
        team_of(pat), "/sales/pipeline.md", "Moonlight: Negotiating", editor=Editor("person")
    )
    await service.remember(
        pat.id,
        "Moonlight Diner is negotiating",
        new_id=uuid.uuid4(),
        subject="Moonlight Diner",
        aspect="stage",
        source_ref={
            "file": "/sales/pipeline.md",
            "team": str(pat.team_id),
            "version": made.file.version,
        },
    )
    seen = await service.recollect(pat.id, "moonlight diner stage", rehearse=False)
    assert seen.stale == frozenset()
    await drive.update(
        team_of(pat), made.file.id, editor=Editor("person"), content="Moonlight: Signed"
    )
    seen = await service.recollect(pat.id, "moonlight diner stage", rehearse=False)
    assert len(seen.stale) == 1 and "⚠ that file has changed since" in render_memories(seen)


async def test_the_remember_step_shares_with_the_team_and_records_its_source() -> None:
    from tests.test_bot_groups import _invoke
    from tests.test_bots import FakeBots, FakePageGateway, ScriptedModel, _Bot, _Ctx, _Node, _Org

    class Sharing(FakeBots):
        def __init__(self, bot: Any) -> None:
            super().__init__(bot)
            self.shared: list[tuple[str, str, str]] = []

        async def share(self, bot: Any, content: str, **kw: Any) -> Remembered:
            self.shared.append((kw["subject"], kw["aspect"], content))
            return Remembered(kw["new_id"], "saved")

    bot = _Bot(id=uuid.uuid4(), name="Omar")
    bots = Sharing(bot)
    share = {
        "thought": "Priya needs this",
        "action": "remember",
        "text": "Hill Country earliest delivery Thu 24 Dec",
        "about": "Hill Country Hotel",
        "aspect": "first delivery",
        "share": True,
    }
    done = {"thought": "Done", "action": "reply", "text": "Recorded for the team."}
    model = ScriptedModel([share, done])
    await _invoke(_Node(_Ctx(), FakePageGateway(), model, _Org(bots)), hops=0)
    assert bots.shared == [
        ("Hill Country Hotel", "first delivery", "Hill Country earliest delivery Thu 24 Dec")
    ]
    assert "saved in the team's memory" in model.prompts[1]
