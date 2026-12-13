"""`point`: a bot clicks what the page cannot number — a browser prompt, a file chooser —
found on its whole screen by a vision model, and sent through the same gate as a click.

The graph runs against a scripted model (the vision model's answer is one of its steps)
and a fake computer that returns a picture of the whole screen when asked for one.
"""

from __future__ import annotations

import asyncio
import base64
import uuid
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
from pydantic import ValidationError

from runtime.computer import browser, engine
from runtime.computer.browser import Computer, ComputerError, _desktop_click
from runtime.computer.engine import Pointer, PointerError
from runtime.domain.bots import BOT_STEP, BotRule, BotStep, needs_approval
from runtime.domain.review import review_kind
from runtime.domain.vision import jpeg_size
from tests.test_bots import FakeBots, ScriptedModel, _Bot, _Ctx, _Node, _Org, _Result, _turn


def _jpeg(width: int, height: int) -> bytes:
    """The start of a JPEG: SOI, a JFIF segment, and the baseline frame header."""
    app0 = b"\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
    sof0 = b"\xff\xc0\x00\x11\x08" + height.to_bytes(2, "big") + width.to_bytes(2, "big")
    return b"\xff\xd8" + app0 + sof0 + b"\x03" + b"\x00" * 9 + b"\xff\xd9"


SCREEN = base64.b64encode(_jpeg(1440, 900)).decode()


def test_jpeg_size_reads_the_frame_header() -> None:
    assert jpeg_size(_jpeg(1440, 900)) == (1440, 900)
    assert jpeg_size(b"not a jpeg") is None


def test_point_says_what_to_click_and_is_gated_like_a_click() -> None:
    assert BOT_STEP.endswith("@28")
    with pytest.raises(ValidationError, match="point needs `text`"):
        BotStep(thought="t", action="point")
    step = BotStep(thought="t", action="point", text="the Open button", then_type="a.pdf")
    assert step.is_browser_action and step.then_type == "a.pdf"
    assert review_kind(step) == "a click outside the page — a browser prompt or a system dialog"
    click = BotStep(thought="t", action="point", text="Allow")
    gate = needs_approval(click, page_url="https://site.test/", element=None, rules=())
    assert not gate.ask, "a click outside the page asks only when a rule or the bot says so"
    flagged = BotStep(thought="t", action="point", text="Allow", sensitive=True)
    assert needs_approval(flagged, page_url="https://site.test/", element=None, rules=()).ask


def test_typing_outside_the_page_asks_whatever_allows_clicks() -> None:
    """A path typed into a file chooser sends that file, like an upload; a password typed
    into a system dialog is in no field anyone can mask. Neither goes unasked."""
    step = BotStep(
        thought="t", action="point", text="the file name box", then_type="/data/profiles/key"
    )
    for rules in ((), (BotRule("point", "", "allow"),), (BotRule("*", "", "allow"),)):
        gate = needs_approval(step, page_url="https://site.test/", element=None, rules=rules)
        assert gate.ask and not gate.deny and "outside the page" in gate.reason
    never = (BotRule("point", "", "deny"),)
    assert needs_approval(step, page_url="https://site.test/", element=None, rules=never).deny


class Desktop:
    """A page, and the whole screen when `desktop` is asked for."""

    def __init__(self, *, controller: str = "bot") -> None:
        self.calls: list[dict[str, Any]] = []
        self.controller = controller

    async def execute(self, ctx, call):  # type: ignore[no-untyped-def]
        self.calls.append({"tool": call.tool, **call.args})
        page: dict[str, Any] = {
            "ok": True,
            "url": "https://site.test/upload",
            "title": "Upload",
            "controller": self.controller,
            "rendered": "URL: https://site.test/upload",
            "elements": [{"id": 1, "tag": "button", "label": "Choose file", "in_view": True}],
        }
        if call.args.get("desktop"):
            page["screenshot"] = SCREEN
        return _Result(page)

    def acts(self) -> list[dict[str, Any]]:
        return [c["action"] for c in self.calls if c["tool"] == "browser.act@1"]


def _point(**extra: Any) -> dict[str, Any]:
    return {"thought": "Pick the file", "action": "point", "text": "the Open button", **extra}


async def test_point_finds_the_place_and_clicks_and_presses_there() -> None:
    bot = _Bot(id=uuid.uuid4())
    computer = Desktop()
    model = ScriptedModel(
        [
            _point(key="Return"),
            {"found": True, "x": 1210, "y": 840, "why": "Open, bottom right of the dialog"},
            {"thought": "Done", "action": "reply", "text": "Uploaded."},
        ]
    )
    out = await _turn(_Node(_Ctx(), computer, model, _Org(FakeBots(bot))), bot.id, screen=True)

    assert out["status"] == "replied"
    looked = [c for c in computer.calls if c.get("desktop")]
    assert looked and looked[0]["screenshot"] is True
    assert computer.acts() == [
        {"type": "desktop_click", "x": 1210, "y": 840, "aim": "the Open button", "key": "Return"}
    ]
    assert "1440 pixels wide and 900 pixels high" in model.prompts[1]
    assert "click 'the Open button' on the screen, press Return" in model.prompts[2]


async def test_point_that_types_asks_first_and_types_what_was_approved() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    computer = Desktop()
    model = ScriptedModel(
        [
            _point(then_type="report.pdf", key="Return"),
            {"found": True, "x": 1210, "y": 840, "why": "Open, bottom right of the dialog"},
        ]
    )
    out = await _turn(_Node(_Ctx(), computer, model, _Org(bots)), bot.id, screen=True)
    assert out["status"] == "awaiting_approval" and computer.acts() == []
    (pending,) = bots.pendings.values()
    assert pending.action["text"] == "report.pdf"
    pending.status = "allowed"

    model = ScriptedModel(
        [
            {"found": True, "x": 1200, "y": 836, "why": "Open"},
            {"thought": "Done", "action": "reply", "text": "Uploaded."},
        ]
    )
    await _turn(
        _Node(_Ctx(), computer, model, _Org(bots)), bot.id, resume_pending_id=str(pending.id)
    )
    assert computer.acts() == [
        {
            "type": "desktop_click",
            "x": 1200,
            "y": 836,
            "aim": "the Open button",
            "text": "report.pdf",
            "key": "Return",
        }
    ]
    assert (
        "click 'the Open button' on the screen, type 'report.pdf', press Return" in model.prompts[1]
    )


async def test_point_that_finds_nothing_clicks_nothing_and_says_why() -> None:
    bot = _Bot(id=uuid.uuid4())
    computer = Desktop()
    model = ScriptedModel(
        [
            _point(),
            {"found": False, "why": "no dialog is open"},
            {"thought": "Hm", "action": "reply", "text": "No dialog."},
        ]
    )
    await _turn(_Node(_Ctx(), computer, model, _Org(FakeBots(bot))), bot.id, screen=True)
    assert computer.acts() == []
    assert "not found on the screen: no dialog is open" in model.prompts[2]


async def _parked_allow(bots: FakeBots, computer: Desktop, bot: _Bot) -> Any:
    model = ScriptedModel(
        [_point(text="Allow", sensitive=True), {"found": True, "x": 700, "y": 120, "why": "ok"}]
    )
    out = await _turn(_Node(_Ctx(), computer, model, _Org(bots)), bot.id, screen=True)
    assert out["status"] == "awaiting_approval" and computer.acts() == []
    (pending,) = bots.pendings.values()
    assert pending.action["type"] == "desktop_click" and pending.action["x"] == 700
    pending.status = "allowed"
    return pending


async def test_a_flagged_point_waits_for_approval_then_finds_it_again_and_clicks() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    computer = Desktop()
    pending = await _parked_allow(bots, computer, bot)
    # The card pictures the whole screen, where the click lands, not just the page.
    shots = [c for c in computer.calls if c["tool"] == "browser.observe@1" and c.get("desktop")]
    assert len(shots) == 2, "one to find it, one for the approval card"

    # Approved later: the prompt has moved, and the click goes where it is now.
    model = ScriptedModel(
        [
            {"found": True, "x": 720, "y": 160, "why": "Allow, in the prompt"},
            {"thought": "Done", "action": "reply", "text": "Allowed."},
        ]
    )
    await _turn(
        _Node(_Ctx(), computer, model, _Org(bots)), bot.id, resume_pending_id=str(pending.id)
    )
    assert computer.acts() == [{"type": "desktop_click", "x": 720, "y": 160, "aim": "Allow"}]


async def test_an_approved_point_whose_target_is_gone_clicks_nothing() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    computer = Desktop()
    pending = await _parked_allow(bots, computer, bot)

    model = ScriptedModel(
        [
            {"found": False, "why": "no prompt is open"},
            {"thought": "Gone", "action": "reply", "text": "The prompt closed."},
        ]
    )
    await _turn(
        _Node(_Ctx(), computer, model, _Org(bots)), bot.id, resume_pending_id=str(pending.id)
    )
    assert computer.acts() == []
    assert "NOT DONE: not found on the screen: no prompt is open" in model.prompts[1]


async def test_a_captcha_on_the_screen_goes_to_the_person() -> None:
    bot = _Bot(id=uuid.uuid4())
    computer = Desktop()
    model = ScriptedModel([_point(), {"found": False, "captcha": True}])
    out = await _turn(_Node(_Ctx(), computer, model, _Org(FakeBots(bot))), bot.id, screen=True)
    assert out["status"] == "human_needed" and computer.acts() == []


async def test_the_computer_checks_a_desktop_click_before_it_needs_a_desktop(
    tmp_path: Path,
) -> None:
    computer = Computer(tmp_path / "profile")
    screen: Any = None
    for action, says in [
        ({"type": "desktop_click"}, "needs x and y"),
        ({"x": -1, "y": 5}, "off the screen"),
        ({"x": 1, "y": 1, "text": "x" * 501}, "at most 500"),
        ({"x": 1, "y": 1, "key": "Return; rm -rf /"}, "is not a key"),
        ({"x": 1, "y": 1, "key": "ctrl+a"}, "no desktop to point at"),
    ]:
        with pytest.raises(ComputerError, match=says):
            await _desktop_click(computer, screen, action)


class _X(Pointer):
    """An X server of named windows, one of them active, through `Pointer._run`."""

    def __init__(self, windows: dict[int, str], active: int) -> None:
        super().__init__(":1")
        self.windows, self.in_front = windows, active
        self.activated: list[int] = []

    async def _run(self, *args: str) -> str:
        if args[0] == "getactivewindow":
            return str(self.in_front)
        if args[0] == "getwindowname":
            return self.windows[int(args[1])]
        if args[0] == "search":
            return "\n".join(str(w) for w in self.windows)
        if args[0] == "windowactivate":
            self.activated.append(int(args[-1]))
            return ""
        raise PointerError(f"unexpected {args}")


class _Page:
    def __init__(self, title: str, *, hangs: bool = False) -> None:
        self._title, self.hangs = title, hangs

    async def title(self) -> str:
        if self.hangs:  # a JS dialog is open: the page answers nothing
            await asyncio.Event().wait()
        return self._title

    async def bring_to_front(self) -> None:
        if self.hangs:
            await asyncio.Event().wait()


async def test_the_pages_window_is_found_behind_its_own_file_chooser() -> None:
    x = _X({10: "Upload - Google Chrome", 20: "Open File", 30: "Inbox - Google Chrome"}, 20)
    assert await x.window_of(_Page("Upload")) == 10  # type: ignore[arg-type]
    # Two windows with the page's title: neither is taken for it.
    x.windows[30] = "Upload - Google Chrome"
    with pytest.raises(PointerError, match="not the page"):
        await x.window_of(_Page("Upload"))  # type: ignore[arg-type]


async def test_a_page_with_a_js_dialog_open_does_not_hold_the_desktop(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(engine, "PAGE_ANSWER_S", 0.05)
    monkeypatch.setattr(browser, "PAGE_ANSWER_S", 0.05)
    x = _X({10: "Upload - Google Chrome"}, 10)
    computer = Computer(tmp_path / "profile")
    monkeypatch.setattr(computer.engine, "pointer", lambda: x)
    # The window was found for the person's pointer before the dialog came up.
    screen: Any = SimpleNamespace(page=_Page("Upload", hangs=True), x_window=None, window=10)
    assert await computer._bot_window(screen) == 10 and x.activated == [10]

    unknown: Any = SimpleNamespace(page=_Page("Upload", hangs=True), x_window=None, window=None)
    with pytest.raises(ComputerError, match="not answering"):
        await computer._bot_window(unknown)

    monkeypatch.setattr(browser, "DESKTOP_HOLD_S", 0.05)
    with pytest.raises(ComputerError, match="did not answer in time"):
        async with computer._holding_desktop():
            await asyncio.Event().wait()
    assert not computer.desktop_lock.locked()
