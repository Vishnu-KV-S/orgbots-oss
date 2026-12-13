"""ask_user with questions — what the person answers with a tap instead of typing.

The step is pure: a choice needs options to choose from, `questions` belongs to
ask_user. The graph runs on the fakes from `test_bots.py`: the questions reach the
message's payload, where the person's composer turns into them, and its text says the
same in words for a push or a helper that shows only the message.
"""

from __future__ import annotations

import uuid

import pytest

from runtime.domain.bots import BotStep
from tests.test_bots import FakeBots, FakePageGateway, ScriptedModel, _Bot, _Ctx, _Node, _Org, _turn


def test_a_question_has_the_shape_its_kind_needs() -> None:
    step = BotStep(
        thought="t",
        action="ask_user",
        text="Two things first:",
        questions=[
            {"question": "Which plan?", "kind": "choice", "options": ["Pro", "Plus"]},
            {"question": "Go ahead?", "kind": "confirm"},
            {"question": "From when?", "kind": "date"},
        ],
    )
    assert [q.kind for q in step.questions] == ["choice", "confirm", "date"]
    assert step.questions[0].other, "a choice takes an answer of the person's own"
    with pytest.raises(ValueError, match="at least 2 `options`"):
        BotStep(
            thought="t",
            action="ask_user",
            text="?",
            questions=[{"question": "Which?", "kind": "multi", "options": ["Only"]}],
        )
    with pytest.raises(ValueError, match="two labels"):
        BotStep(
            thought="t",
            action="ask_user",
            text="?",
            questions=[{"question": "Ok?", "kind": "confirm", "options": ["Yes"]}],
        )
    with pytest.raises(ValueError, match="`questions` is for ask_user"):
        BotStep(thought="t", action="reply", text="Hi", questions=[{"question": "Q?"}])


async def test_the_questions_ride_on_the_message_and_its_text_says_them_too() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    model = ScriptedModel(
        [
            {
                "thought": "Need their pick",
                "action": "ask_user",
                "text": "Before I order:",
                "questions": [
                    {"question": "Which size?", "kind": "choice", "options": ["S", "M", "L"]},
                    {"question": "How many?", "kind": "number", "hint": "e.g. 2"},
                ],
            }
        ]
    )
    out = await _turn(_Node(_Ctx(), FakePageGateway(), model, _Org(bots)), bot.id)

    assert out["status"] == "replied" and out["kind"] == "ask_user"
    (asked,) = bots.said("bot")
    assert asked.content == "Before I order:\n- Which size?\n- How many?"
    assert asked.payload["questions"] == [
        {"question": "Which size?", "kind": "choice", "options": ["S", "M", "L"], "other": True},
        {"question": "How many?", "kind": "number", "options": [], "other": True, "hint": "e.g. 2"},
    ]
