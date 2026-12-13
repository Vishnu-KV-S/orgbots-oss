"""A computer that is down or still starting: a look waits a few seconds for it, and a
turn that still can't see ends by saying so — never a failed run with a traceback."""

from __future__ import annotations

import uuid
from typing import Any

import httpx
import pytest

from runtime.domain.errors import TransientFault
from tests.test_bots import FakeBots, ScriptedModel, _Bot, _Ctx, _Node, _Org, _turn


def _computer(monkeypatch: pytest.MonkeyPatch, answer: Any) -> list[str]:
    from runtime.gateway.builtin import browser

    calls: list[str] = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append(request.url.path)
        return answer(len(calls), request)

    async def no_sleep(_: float) -> None:
        return None

    real = httpx.AsyncClient
    monkeypatch.setattr(
        browser.httpx,
        "AsyncClient",
        lambda **kw: real(transport=httpx.MockTransport(handler), **kw),
    )
    monkeypatch.setattr(browser.asyncio, "sleep", no_sleep)
    return calls


async def test_a_look_waits_for_a_computer_that_is_still_starting(
    settings: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    from runtime.gateway.builtin import browser

    def answer(n: int, request: httpx.Request) -> httpx.Response:
        if n == 1:
            raise httpx.ConnectError("refused", request=request)
        if n == 2:
            raise httpx.RemoteProtocolError("Server disconnected", request=request)
        return httpx.Response(200, json={"ok": True, "url": "u", "rendered": ""})

    calls = _computer(monkeypatch, answer)
    (_, observe), (_, _) = browser.build(settings)
    seen = await observe(None, browser.ObserveArgs(screen_id="s"))
    assert seen.ok is True and len(calls) == 3


async def test_a_look_gives_up_on_a_computer_that_stays_down(
    settings: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    from runtime.gateway.builtin import browser

    def answer(n: int, request: httpx.Request) -> httpx.Response:
        raise httpx.ConnectError("refused", request=request)

    calls = _computer(monkeypatch, answer)
    (_, observe), (_, _) = browser.build(settings)
    with pytest.raises(TransientFault, match="not reachable"):
        await observe(None, browser.ObserveArgs(screen_id="s"))
    assert len(calls) == 1 + len(browser.BOOT_WAITS_S)


async def test_an_action_is_never_sent_twice(
    settings: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A dropped connection may have reached the computer: a click is not repeated."""
    from runtime.gateway.builtin import browser

    def answer(n: int, request: httpx.Request) -> httpx.Response:
        raise httpx.RemoteProtocolError("Server disconnected", request=request)

    calls = _computer(monkeypatch, answer)
    (_, _), (_, act) = browser.build(settings)
    with pytest.raises(TransientFault):
        await act(None, browser.ActArgs(screen_id="s", action={"type": "click", "element": 1}))
    assert len(calls) == 1


class _DownGateway:
    async def execute(self, ctx, call):  # type: ignore[no-untyped-def]
        raise TransientFault("the computer at http://127.0.0.1:8020 is not reachable")


async def test_a_turn_that_cannot_reach_the_computer_says_so_and_ends() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    # The screen opens when the work first needs it, so the bot finds the computer
    # down then — not on a turn that never needed it.
    look = {"thought": "Open the screen", "action": "observe"}
    node = _Node(_Ctx(), _DownGateway(), ScriptedModel([look]), _Org(bots))
    out = await _turn(node, bot.id)

    assert out["status"] == "computer_unavailable"
    (said,) = bots.said("error")
    assert "couldn't read the screen" in said.content and "not reachable" in said.content
