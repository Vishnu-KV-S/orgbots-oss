"""A bot opens its screen when the work needs it, not on every message.

A "hi" used to start (or wake) the bot's computer and read its page before the model
was asked anything — slow for nothing, and with the person holding the screen it
answered "You have control of my screen" instead of "hi". A turn now starts with the
screen closed: chat, memory, files, apps and the terminal never open it, and the first
step that works on the browser does.
"""

from __future__ import annotations

import uuid
from typing import Any

from runtime.graphs.bot_agent.graph import _prompt
from tests.test_bots import FakeBots, FakePageGateway, ScriptedModel, _Bot, _Ctx, _Node, _Org, _turn


class HeldScreen(FakePageGateway):
    """A screen the person has taken control of."""

    def _page(self) -> dict[str, Any]:
        return {**super()._page(), "controller": "human"}


def _tools(page: FakePageGateway) -> list[str]:
    return [c["tool"] for c in page.calls]


async def _said(bots: FakeBots, text: str) -> None:
    await bots.record(bots.bot.id, run_id="r0", step=0, kind="m", role="user", content=text)


async def test_a_hi_is_answered_without_touching_the_computer() -> None:
    bots = FakeBots(_Bot(id=uuid.uuid4()))
    await _said(bots, "hi")
    page = FakePageGateway()
    model = ScriptedModel([{"thought": "A greeting", "action": "reply", "text": "Hi!"}])

    out = await _turn(_Node(_Ctx(), page, model, _Org(bots)), bots.bot.id)

    assert out["status"] == "replied"
    assert page.calls == [], "no observe, no act: a greeting needs no browser"
    assert "Your screen: closed" in model.prompts[0]
    assert "<<<PAGE" not in model.prompts[0]
    assert bots.said("bot")[-1].content == "Hi!"


async def test_a_hi_is_answered_while_the_person_holds_the_screen() -> None:
    bots = FakeBots(_Bot(id=uuid.uuid4()))
    await _said(bots, "hi")
    page = HeldScreen()
    model = ScriptedModel([{"thought": "A greeting", "action": "reply", "text": "Hi!"}])

    out = await _turn(_Node(_Ctx(), page, model, _Org(bots)), bots.bot.id)

    assert out["status"] == "replied"
    assert not [m for m in bots.said("system") if "control of my screen" in m.content]


async def test_a_task_on_a_held_screen_still_waits_for_the_person() -> None:
    bots = FakeBots(_Bot(id=uuid.uuid4()))
    await _said(bots, "What's on my screen?")
    page = HeldScreen()
    model = ScriptedModel([{"thought": "Look at it", "action": "observe"}])

    out = await _turn(_Node(_Ctx(), page, model, _Org(bots)), bots.bot.id)

    assert out["status"] == "human_in_control"
    assert "You have control of my screen" in bots.said("system")[-1].content


async def test_a_click_decided_blind_opens_the_screen_and_is_decided_again() -> None:
    bots = FakeBots(_Bot(id=uuid.uuid4()))
    await _said(bots, "Log in on the site.")
    page = FakePageGateway()
    model = ScriptedModel(
        [
            {"thought": "Click log in", "action": "click", "element": 1},
            {"thought": "Click log in", "action": "click", "element": 1},
            {"thought": "Done", "action": "reply", "text": "On the login page."},
        ]
    )

    out = await _turn(_Node(_Ctx(), page, model, _Org(bots)), bots.bot.id)

    assert out["status"] == "replied"
    # The first click named a number from no listing: not made. The screen opened, the
    # next pass read it, and the click decided from that listing was.
    assert _tools(page) == ["browser.observe@1", "browser.act@1", "browser.observe@1"]
    assert "opened your screen before click" in model.prompts[1]
    assert "<<<PAGE" in model.prompts[1]


async def test_navigate_goes_straight_and_the_screen_stays_open() -> None:
    bots = FakeBots(_Bot(id=uuid.uuid4()))
    await _said(bots, "Open the site.")
    page = FakePageGateway()
    model = ScriptedModel(
        [
            {"thought": "Go there", "action": "navigate", "url": "https://site.test"},
            {"thought": "Done", "action": "reply", "text": "It's open."},
        ]
    )

    await _turn(_Node(_Ctx(), page, model, _Org(bots)), bots.bot.id)

    assert _tools(page) == ["browser.act@1", "browser.observe@1"]
    assert "URL: https://site.test" in model.prompts[1]


async def test_a_reply_on_a_closed_screen_takes_no_picture() -> None:
    bots = FakeBots(_Bot(id=uuid.uuid4()))
    await _said(bots, "thanks")
    page = FakePageGateway()
    model = ScriptedModel(
        [{"thought": "Thanks", "action": "reply", "text": "Any time.", "screenshot": True}]
    )

    await _turn(_Node(_Ctx(), page, model, _Org(bots)), bots.bot.id)

    assert page.calls == []
    assert "screenshot_id" not in (bots.said("bot")[-1].payload or {})


async def test_the_next_part_of_a_long_task_keeps_its_screen_open() -> None:
    bots = FakeBots(_Bot(id=uuid.uuid4()))
    page = FakePageGateway()
    model = ScriptedModel([{"thought": "Done", "action": "reply", "text": "Finished."}])

    await _turn(
        _Node(_Ctx(), page, model, _Org(bots)),
        bots.bot.id,
        chunk=2,
        carried={"log": ["1. open https://site.test → ok"], "screen": True},
    )

    assert _tools(page) == ["browser.observe@1"]
    assert "<<<PAGE" in model.prompts[0]


def test_the_prompt_says_the_screen_is_closed_instead_of_showing_a_page() -> None:
    closed = _prompt([], [], [], "", "", screen=False)
    assert "Your screen: closed" in closed and "<<<PAGE" not in closed
    opened = _prompt([], [], [], "URL: https://site.test", "")
    assert "<<<PAGE\nURL: https://site.test\nPAGE>>>" in opened
