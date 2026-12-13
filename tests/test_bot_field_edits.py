"""Keys, pastes and failures a bot can act on — the tools tell the truth.

A bot asked to change a caption pressed `ctrl+a` — the key its own step's help showed
it — and was told "computer answered 500", four times. With `Control+A` the caption was
selected, and its paste then clicked into the field, let go of the selection and put the
new caption in the middle of the old one; it was told "ok". Nothing in its judgement was
wrong: the tools gave it the wrong names, no reason, and no account of what they had
done.

The pure parts (key names, the step, the log line) run anywhere. The computer is checked
in real Chrome against a local page with an editor that, like a post composer, keeps its
own copy of the text and puts it back when the page is changed behind its back.
"""

from __future__ import annotations

import http.server
import os
import threading
import uuid
from pathlib import Path
from typing import Any

import httpx
import pytest

from runtime.computer.browser import ACTION_TYPES, ComputerError, desktop_key, page_key
from runtime.domain.bots import BotStep
from runtime.graphs.registry import get_graph
from tests.test_bots import FakeBots, ScriptedModel, _Bot, _Ctx, _Node, _Org, _Result

# --- keys: one vocabulary ------------------------------------------------------------------


@pytest.mark.parametrize(
    ("written", "pressed"),
    [
        ("ctrl+a", "Control+a"),
        ("Ctrl+A", "Control+A"),
        ("Control+a", "Control+a"),
        ("CTRL+SHIFT+z", "Control+Shift+z"),
        ("cmd+c", "Meta+c"),
        ("ControlOrMeta+A", "ControlOrMeta+A"),
        ("Return", "Enter"),
        ("enter", "Enter"),
        ("esc", "Escape"),
        ("Escape", "Escape"),
        ("tab", "Tab"),
        ("shift+tab", "Shift+Tab"),
        ("space", "Space"),
        ("BackSpace", "Backspace"),
        ("del", "Delete"),
        ("Down", "ArrowDown"),
        ("ArrowDown", "ArrowDown"),
        ("Page_Down", "PageDown"),
        ("f5", "F5"),
        ("a", "a"),
        ("+", "+"),
        ("Control++", "Control++"),
        ("  Enter ", "Enter"),
    ],
)
def test_a_key_is_read_however_it_is_spelt(written: str, pressed: str) -> None:
    assert page_key(written) == pressed


@pytest.mark.parametrize("written", ["", "ctrl+", "hello world", "banana+a", "ctrl+rm -rf"])
def test_what_is_not_a_key_is_refused_with_what_a_key_looks_like(written: str) -> None:
    with pytest.raises(ComputerError, match=r"Control\+A"):
        page_key(written)


def test_the_desktop_is_given_its_own_names_for_the_same_keys() -> None:
    assert desktop_key("Enter") == "Return"
    assert desktop_key("Return") == "Return"
    assert desktop_key("Control+A") == "ctrl+a"
    assert desktop_key("ctrl+a") == "ctrl+a"
    assert desktop_key("Escape") == "Escape"
    assert desktop_key("ArrowDown") == "Down"
    assert desktop_key("shift+Tab") == "shift+Tab"


def _key_examples() -> list[str]:
    """Every key the step's own help names for `press` — what a bot will write."""
    help_text = str(BotStep.model_fields["key"].description)
    named = help_text.split("\u2014", 1)[1].split(". For point", 1)[0]
    return [word.strip() for word in named.split(",") if word.strip()]


def test_every_key_the_help_names_is_one_the_keyboard_takes() -> None:
    examples = _key_examples()
    assert {"Enter", "Escape", "Control+A", "Shift+Tab"} <= set(examples), examples
    for key in examples:
        page_key(key)


# --- the step and its line -----------------------------------------------------------------


def test_replace_rides_on_paste_and_type_only_when_set() -> None:
    assert "replace" not in BotStep(thought="t", action="paste", element=4).browser_action()
    assert BotStep(thought="t", action="paste", element=4, replace=True).browser_action() == {
        "type": "paste",
        "element": 4,
        "submit": False,
        "replace": True,
    }
    typed = BotStep(thought="t", action="type", element=4, text="more", replace=False)
    assert typed.browser_action()["replace"] is False


class FieldGateway:
    """A page with a caption box; a paste leaves the old caption around the new one."""

    def __init__(self, field: dict[str, Any] | None) -> None:
        self.field = field

    async def execute(self, ctx: Any, call: Any) -> _Result:
        page = {
            "ok": True,
            "url": "https://facebook.com/page/posts/1",
            "controller": "bot",
            "rendered": "[3] div(role=textbox) 'Caption'",
            "elements": [{"id": 3, "tag": "div", "role": "textbox", "label": "Caption"}],
        }
        if call.tool == "browser.act@1":
            return _Result({**page, "field": self.field})
        return _Result(page)


async def _one_paste(field: dict[str, Any] | None, **step: Any) -> str:
    bot = _Bot(id=uuid.uuid4())
    model = ScriptedModel(
        [
            {"thought": "Paste it", "action": "paste", "element": 3, **step},
            {"thought": "Done", "action": "reply", "text": "Done."},
        ]
    )
    node = _Node(_Ctx(), FieldGateway(field), model, _Org(FakeBots(bot)))
    graph = get_graph("bot_agent@1")().compile()
    await graph.ainvoke(
        {"input": {"bot_id": str(bot.id)}, "screen": True},
        config={"recursion_limit": 60},
        context=node,
    )
    return model.prompts[1]


async def test_a_paste_that_left_other_text_in_the_field_is_said_so() -> None:
    mixed = {"text": "Real-time motion New caption graphics", "chars": 37, "only": False}
    prompt = await _one_paste(mixed, replace=True)
    assert "BUT the field holds more than you gave it" in prompt
    assert "Real-time motion New caption graphics" in prompt


async def test_a_paste_that_replaced_the_field_is_said_to_hold_just_that() -> None:
    prompt = await _one_paste({"text": "New caption", "chars": 11, "only": True}, replace=True)
    assert "the field now holds just that" in prompt


async def test_a_paste_at_the_cursor_says_what_the_field_holds_now() -> None:
    prompt = await _one_paste({"text": "Old and new", "chars": 11})
    assert "the field now holds 11 characters, starting “Old and new”" in prompt


def test_a_server_error_from_the_computer_says_what_to_do_not_a_status_code() -> None:
    from runtime.gateway.builtin.browser import _detail

    said = _detail(httpx.Response(500, text="Internal Server Error"))
    assert "read the page" in said and "may not have done" in said
    assert _detail(httpx.Response(422, json={"detail": "no such element"})) == "no such element"


# --- the computer, in Chrome ---------------------------------------------------------------


def _chrome() -> str | None:
    for path in (
        os.environ.get("COMPUTER_CHROMIUM_PATH", ""),
        "/usr/bin/google-chrome",
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    ):
        if path and os.path.exists(path):
            return path
    return None


OLD = "Real-time motion graphics for live shows"

PAGE = f"""<!doctype html><title>Edit post</title>
<div contenteditable role=textbox aria-label="Caption" id=caption
     style="width:600px;min-height:40px;font:16px monospace">{OLD}</div>
<div contenteditable role=textbox aria-label="Composer" id=composer
     style="width:600px;min-height:40px;font:16px monospace">{OLD}</div>
<textarea aria-label="Notes">old notes</textarea>
<div aria-label="Not a list" role=button tabindex=0 id=plain>Plain</div>
<script>
// A composer that keeps its own copy of the text, like a post editor: what the page is
// changed to behind its back (no input event) is put back from that copy.
const ed = document.getElementById('composer');
let model = ed.innerText, typing = false;
ed.addEventListener('beforeinput', () => {{ typing = true; }});
ed.addEventListener('input', () => {{ model = ed.innerText; typing = false; }});
new MutationObserver(() => {{
  if (!typing && ed.innerText !== model) ed.innerText = model;
}}).observe(ed, {{childList: true, characterData: true, subtree: true}});
</script>"""


@pytest.mark.skipif(_chrome() is None, reason="no Chrome")
async def test_the_computer_presses_replaces_and_says_why_it_could_not(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from runtime.computer import browser
    from runtime.computer.app import create_app

    monkeypatch.setenv("COMPUTER_CHROMIUM_PATH", str(_chrome()))

    class Site(http.server.BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            self.wfile.write(PAGE.encode())

        def log_message(self, *args: Any) -> None:
            return None

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_address[1]}"
    app = create_app(tmp_path / "profile", workspace=tmp_path / "ws")
    await app.state.computer.start()

    async def boom(*_: Any) -> None:
        raise RuntimeError("something nobody planned for")

    try:
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://computer"
        ) as http_:

            async def act(**action: Any) -> dict[str, Any]:
                response = await http_.post("/screens/s/act", json={"action": action})
                assert response.status_code == 200, (action, response.status_code, response.text)
                return dict(response.json())

            async def fresh() -> dict[str, int]:
                await act(type="navigate", url=base + "/")
                page = (await http_.post("/screens/s/observe", json={})).json()
                return {e.get("label", ""): e["id"] for e in page["snapshot"]["elements"]}

            screen = await app.state.computer.screen("s")

            async def text_of(selector: str) -> str:
                return str(await screen.page.eval_on_selector(selector, "e => e.innerText"))

            # 1. Every key the step's help names is pressed, in either spelling.
            found = await fresh()
            await act(type="click", element=found["Caption"])
            pressed = {
                key: await act(type="press", key=key)
                for key in [*_key_examples(), "ctrl+a", "Return", "esc"]
            }
            nonsense = await act(type="press", key="hello world")
            unknown = await act(type="press", key="Control+Banana")

            # 2. Select all, then paste: the paste replaces the selection — it does not
            #    click into the field and let go of it.
            found = await fresh()
            await act(type="copy", text="New caption")
            await act(type="click", element=found["Caption"])
            await act(type="press", key="ctrl+a")
            over_selection = await act(type="paste", element=found["Caption"])
            after_selection = await text_of("#caption")

            # 3. replace = true, in one step, with nothing selected and no focus.
            found = await fresh()
            await act(type="copy", text="New caption")
            replaced = await act(type="paste", element=found["Caption"], replace=True)
            after_replace = await text_of("#caption")

            # 4. A plain paste into a field that holds text adds to it, and says so.
            found = await fresh()
            added = await act(type="paste", element=found["Notes"])

            # 5. Typing over an editor that keeps its own copy of the text.
            found = await fresh()
            typed = await act(type="type", element=found["Composer"], text="Brand new caption")
            after_type = await text_of("#composer")
            more = await act(
                type="type", element=found["Composer"], text=" and more", replace=False
            )
            after_more = await text_of("#composer")

            # 6. No action fails as a bare 500: each says, in words, what was wrong.
            found = await fresh()
            failures = {
                kind: await act(type=kind)
                for kind in sorted(
                    ACTION_TYPES - {"wait", "back", "forward", "reload", "copy", "scroll"}
                )
            }
            gone = {
                kind: await act(type=kind, element=9999)
                for kind in ("click", "type", "select", "hover", "paste")
            }
            not_a_list = await act(type="select", element=found["Not a list"], option="x")
            monkeypatch.setitem(browser._ACTIONS, "hover", boom)
            unplanned = await act(type="hover", element=found["Caption"])
    finally:
        await app.state.computer.stop()
        server.shutdown()

    assert all(result["ok"] for result in pressed.values()), {
        k: v["error"] for k, v in pressed.items() if not v["ok"]
    }
    for refused in (nonsense, unknown):
        assert refused["ok"] is False and "is not a key" in refused["error"]
        assert "Control+A" in refused["error"], "the refusal says what a key looks like"

    assert over_selection["ok"] and after_selection.strip() == "New caption"
    assert replaced["ok"] and after_replace.strip() == "New caption"
    assert replaced["field"] == {"text": "New caption", "chars": 11, "only": True}
    assert added["ok"] and "only" not in added["field"]
    assert "old notes" in added["field"]["text"] and "New caption" in added["field"]["text"]

    assert typed["ok"] and after_type.strip() == "Brand new caption", after_type
    assert typed["field"]["only"] is True
    assert more["ok"] and after_more.strip() == "Brand new caption and more"

    for kind, result in {**failures, **gone}.items():
        assert result["ok"] is False and result["error"], kind
        assert "500" not in result["error"], (kind, result["error"])
    assert not_a_list["ok"] is False and "select could not be done" in not_a_list["error"]
    assert unplanned["ok"] is False
    assert (
        "hover could not be done (RuntimeError: something nobody planned for)"
        in (unplanned["error"])
    )
    assert unplanned["url"].startswith(base), "the page as it is comes back with the failure"
