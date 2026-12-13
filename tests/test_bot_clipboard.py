"""Copy, paste, download, and using what was downloaded — moving things the way a person
at a computer does.

The step and the gate are pure. The computer is checked in real Chrome against local
pages: a site's own Copy button, copying a code block from a snippet, a paste an editor
handles and one it leaves to the browser, downloads by link, image and button, and files
pasted into a chat box and dropped on a drop zone. The graph runs on the fakes from
`test_bots.py`: a reply that attaches a download, and reading one where it landed.
"""

from __future__ import annotations

import base64
import os
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest

from runtime.domain.bots import BotRule, BotStep, needs_approval
from runtime.graphs.registry import get_graph
from tests.test_bots import FakeBots, ScriptedModel, _Bot, _Ctx, _Node, _Org

# --- the step ------------------------------------------------------------------------------


def test_copy_paste_and_download_name_what_they_need() -> None:
    assert BotStep(thought="t", action="copy").browser_action() == {"type": "copy"}
    assert BotStep(thought="t", action="copy", find="print(1)").browser_action() == {
        "type": "copy",
        "find": "print(1)",
    }
    with pytest.raises(ValueError, match="needs `element`"):
        BotStep(thought="t", action="paste")
    assert BotStep(thought="t", action="paste", element=4, submit=True).browser_action() == {
        "type": "paste",
        "element": 4,
        "submit": True,
    }
    with pytest.raises(ValueError, match="download needs `element`"):
        BotStep(thought="t", action="download")
    assert BotStep(thought="t", action="download", element=2).is_browser_action
    with pytest.raises(ValueError, match="`attach` is for reply and ask_user"):
        BotStep(thought="t", action="click", element=1, attach=["/a.pdf"])
    BotStep(thought="t", action="reply", text="Here", attach=["/workspace/downloads/a.pdf"])


def test_copying_and_downloading_are_routine_and_rules_match_the_files_site() -> None:
    page = "https://github.com/acme/app"
    for step in (
        BotStep(thought="t", action="copy", element=3),
        BotStep(thought="t", action="paste", element=3),
        BotStep(thought="t", action="download", element=3),
    ):
        assert not needs_approval(step, page_url=page, element=None, rules=()).ask
    by_url = BotStep(thought="t", action="download", url="https://files.example.com/a.zip")
    never = needs_approval(
        by_url, page_url=page, element=None, rules=(BotRule("download", "example.com", "deny"),)
    )
    assert never.deny, "a download by address is judged by the file's site, not the page's"


# --- the graph -----------------------------------------------------------------------------


@dataclass
class _R:
    value: dict[str, Any]


@dataclass
class DeskGateway:
    """A page with a Copy button, a clipboard the computer keeps, and a workspace."""

    files: dict[str, bytes] = field(default_factory=dict)
    calls: list[dict[str, Any]] = field(default_factory=list)

    async def execute(self, ctx: Any, call: Any) -> _R:
        self.calls.append({"tool": call.tool, **call.args})
        page = {
            "ok": True,
            "url": "https://chatgpt.com/c/1",
            "rendered": "[7] button 'Copy code'",
            "elements": [{"id": 7, "tag": "button", "label": "Copy code"}],
        }
        if call.tool == "browser.observe@1":
            return _R(page)
        if call.tool == "browser.act@1":
            return _R({**page, "copied": 42})
        if call.tool == "workspace.read@1":
            data = self.files.get(call.args["path"])
            if data is None:
                return _R({"ok": False, "error": f"there is no file {call.args['path']}"})
            return _R(
                {
                    "ok": True,
                    "path": call.args["path"],
                    "bytes": len(data),
                    "data": base64.b64encode(data).decode(),
                }
            )
        raise AssertionError(call.tool)


@dataclass
class _Row:
    id: uuid.UUID
    path: str
    media_type: str = "text/plain"
    bytes: int = 0
    chars: int = 0
    blob_sha: str | None = None
    version: int = 1


@dataclass
class _Change:
    file: _Row


@dataclass
class Drive:
    rows: dict[str, _Row] = field(default_factory=dict)
    uploaded: list[tuple[str, str, bytes, str, Any]] = field(default_factory=list)

    async def summary(self, team: Any, limit: int) -> tuple[int, list[Any]]:
        return 0, []

    async def listing(self, team: Any, folder: str = "/") -> list[_Row]:
        return list(self.rows.values())

    async def find(self, team: Any, path: str) -> _Row | None:
        return self.rows.get(path)

    async def upload(self, team, folder, name, data, media_type, *, editor, op_id=None):  # type: ignore[no-untyped-def]
        self.uploaded.append((folder, name, data, media_type, op_id))
        row = _Row(
            uuid.uuid4(),
            f"{folder.rstrip('/')}/{name}",
            media_type,
            len(data),
            0,
            "sha" if media_type == "application/pdf" else None,
        )
        self.rows[row.path] = row
        return _Change(row)


async def _invoke(node: _Node) -> dict[str, Any]:
    graph = get_graph("bot_agent@1")().compile()
    result = await graph.ainvoke(
        {"input": {"bot_id": str(node.org.bots.bot.id)}, "screen": True},
        config={"recursion_limit": 60},
        context=node,
    )
    return dict(result.get("output", {}))


async def test_a_sites_copy_button_is_logged_as_a_copy_not_as_a_click_that_did_nothing() -> None:
    bot = _Bot(id=uuid.uuid4())
    gateway = DeskGateway()
    click = {"thought": "Copy the code", "action": "click", "element": 7}
    model = ScriptedModel([click, {"thought": "Done", "action": "reply", "text": "Copied."}])
    await _invoke(_Node(_Ctx(), gateway, model, _Org(FakeBots(bot))))
    assert "42 characters now on your clipboard" in model.prompts[1]
    assert "nothing on the page changed" not in model.prompts[1]


async def test_a_download_is_read_where_it_landed_and_sent_with_the_reply() -> None:
    bot = _Bot(id=uuid.uuid4())
    gateway = DeskGateway(
        files={
            "/workspace/downloads/prices.csv": b"item,price\nwidget,4.50\n",
            "/workspace/downloads/invoice.pdf": b"%PDF-1.4 not really",
        }
    )
    drive = Drive(rows={"/notes/summary.md": _Row(uuid.uuid4(), "/notes/summary.md", chars=12)})
    steps = [
        {"thought": "Read it", "action": "read_file", "path": "/workspace/downloads/prices.csv"},
        {
            "thought": "Send them",
            "action": "reply",
            "text": "Here are the invoice and my notes.",
            "attach": ["/workspace/downloads/invoice.pdf", "/notes/summary.md"],
        },
    ]
    bots = FakeBots(bot)
    model = ScriptedModel(steps)
    out = await _invoke(_Node(_Ctx(), gateway, model, _Org(bots, files=drive)))

    assert "widget,4.50" in model.prompts[1] and "in the workspace" in model.prompts[1]
    assert out["status"] == "replied"
    ((folder, name, data, media_type, op_id),) = drive.uploaded
    assert (folder, name, media_type) == ("/downloads", "invoice.pdf", "application/pdf")
    assert data == b"%PDF-1.4 not really" and op_id is not None, "a replay finds the same file"
    (reply,) = bots.said("bot")
    sent = reply.payload["attachments"]
    assert [a["path"] for a in sent] == ["/downloads/invoice.pdf", "/notes/summary.md"]
    assert [a["kind"] for a in sent] == ["PDF", "text"]


async def test_a_reply_whose_file_cannot_be_attached_is_held_back_to_be_fixed() -> None:
    bot = _Bot(id=uuid.uuid4())
    drive = Drive(rows={"/reports/q3.md": _Row(uuid.uuid4(), "/reports/q3.md")})
    steps = [
        {"thought": "Send", "action": "reply", "text": "Attached.", "attach": ["/reports/q4.md"]},
        {"thought": "Fix", "action": "reply", "text": "Attached.", "attach": ["/reports/q3.md"]},
    ]
    bots = FakeBots(bot)
    model = ScriptedModel(steps)
    out = await _invoke(_Node(_Ctx(), DeskGateway(), model, _Org(bots, files=drive)))
    assert "reply NOT SENT — could not attach" in model.prompts[1]
    assert "Did you mean /reports/q3.md?" in model.prompts[1]
    assert out["status"] == "replied"
    (reply,) = bots.said("bot")
    assert [a["path"] for a in reply.payload["attachments"]] == ["/reports/q3.md"]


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


SOURCE = """<!doctype html><title>Source</title>
<button id=copy onclick="navigator.clipboard.writeText('https://share.test/abc')">Copy link</button>
<pre><code>import pandas as pd
print(1)</code></pre>
<a href="/files/report">Quarterly report</a>
<img src="/pic.png" alt="Chart" width=60 height=60>
<button id=make>Export CSV</button>
<input type=password aria-label="Password" value="hunter2">
<script>
document.getElementById('make').addEventListener('click', () => {
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob(['x,y\\n1,2\\n'], {type: 'text/csv'}));
  a.download = 'export.csv';
  document.body.appendChild(a);
  a.click();
});
</script>"""

TARGET = """<!doctype html><title>Target</title>
<textarea aria-label="Plain box"></textarea>
<div contenteditable aria-label="Editor" role=textbox id=editor></div>
<div id=zone role=button aria-label="Drop files here" tabindex=0>Drop files here</div>
<p id=out>none</p>
<script>
const out = (t) => document.getElementById('out').textContent = t;
document.getElementById('editor').addEventListener('paste', async (e) => {
  e.preventDefault();
  const files = [...e.clipboardData.files];
  if (files.length) {
    out('editor got ' + (await Promise.all(files.map(async f => f.name + ':' +
      (await f.text())))).join(' | '));
  } else {
    out('editor got text ' + e.clipboardData.getData('text/plain'));
  }
});
const zone = document.getElementById('zone');
zone.addEventListener('dragover', (e) => e.preventDefault());
zone.addEventListener('drop', async (e) => {
  e.preventDefault();
  const f = e.dataTransfer.files[0];
  out('zone got ' + f.name + ':' + (await f.text()));
});
</script>"""

PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
)


@pytest.mark.skipif(_chrome() is None, reason="no Chrome")
async def test_the_computer_copies_pastes_downloads_and_hands_files_over_like_a_person(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import asyncio
    import http.server
    import threading

    import httpx

    from runtime.computer.app import create_app

    monkeypatch.setenv("COMPUTER_CHROMIUM_PATH", str(_chrome()))

    class Site(http.server.BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            body, kind, extra = SOURCE.encode(), "text/html", {}
            if self.path == "/target":
                body = TARGET.encode()
            elif self.path == "/files/report":
                body, kind = b"%PDF-1.4 quarterly", "application/pdf"
                extra = {"Content-Disposition": 'attachment; filename="Q3 report.pdf"'}
            elif self.path == "/pic.png":
                body, kind = PNG, "image/png"
            self.send_response(200)
            self.send_header("Content-Type", kind)
            for k, v in extra.items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args: Any) -> None:
            return None

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_address[1]}"
    app = create_app(tmp_path / "profile", workspace=tmp_path / "ws")
    await app.state.computer.start()
    (tmp_path / "ws" / "notes.txt").write_text("from the workspace")

    async def ids(http_: httpx.AsyncClient) -> dict[str, int]:
        page = (await http_.post("/screens/s/observe", json={})).json()
        return {e.get("label", ""): e["id"] for e in page["snapshot"]["elements"]}

    async def act(http_: httpx.AsyncClient, **action: Any) -> dict[str, Any]:
        return (await http_.post("/screens/s/act", json={"action": action})).json()

    try:
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://computer"
        ) as http_:
            await act(http_, type="navigate", url=base + "/")
            found = await ids(http_)
            button = await act(http_, type="click", element=found["Copy link"])
            seen = (await http_.post("/screens/s/observe", json={})).json()
            code = await act(http_, type="copy", find="print(1)")
            sealed = await act(http_, type="copy", element=found["Password"])
            report = await act(http_, type="download", element=found["Quarterly report"])
            image = await act(http_, type="download", element=found["Chart"])
            export = await act(http_, type="download", element=found["Export CSV"])
            await asyncio.sleep(0.3)
            blocked = (
                await http_.post(
                    "/screens/s/act",
                    json={"action": {"type": "download", "url": "https://elsewhere.test/x.zip"}},
                    headers={"X-Allow-Hosts": "127.0.0.1"},
                )
            ).json()
            await http_.post("/screens/s/observe", json={}, headers={"X-Allow-Hosts": "*"})

            await act(http_, type="navigate", url=base + "/target")
            found = await ids(http_)
            plain = await act(http_, type="paste", element=found["Plain box"])
            box = await app.state.computer.screen("s")
            typed = await box.page.eval_on_selector("textarea", "t => t.value")
            handled = await act(http_, type="paste", element=found["Editor"])
            chat = (
                await http_.post(
                    "/screens/s/upload",
                    json={"element": found["Editor"], "workspace": ["/workspace/notes.txt"]},
                )
            ).json()
            dropped = (
                await http_.post(
                    "/screens/s/upload",
                    json={
                        "element": found["Drop files here"],
                        "files": [{"name": "a.txt", "data": base64.b64encode(b"alpha").decode()}],
                    },
                )
            ).json()
    finally:
        await app.state.computer.stop()
        server.shutdown()

    assert button["ok"] and button["copied"] == len("https://share.test/abc")
    assert "CLIPBOARD (copied from the page (127.0.0.1)" in seen["rendered"]
    assert "https://share.test/abc" in seen["rendered"]
    assert code["ok"] and "import pandas as pd\nprint(1)" in code["rendered"], "the whole block"
    assert sealed["ok"] is False and "never copied" in sealed["error"]
    assert "hunter2" not in str(sealed)

    downloads = tmp_path / "ws" / "downloads"
    assert report["ok"] and (downloads / "Q3 report.pdf").read_bytes() == b"%PDF-1.4 quarterly"
    assert image["ok"] and (downloads / "pic.png").read_bytes() == PNG
    assert export["ok"] and (downloads / "export.csv").read_text() == "x,y\n1,2\n"
    assert "saved /workspace/downloads/Q3 report.pdf" in report["rendered"]
    assert blocked["ok"] is False and "does not allow elsewhere.test" in blocked["error"]

    assert plain["ok"] and typed == "import pandas as pd\nprint(1)", "the browser's own paste"
    assert "editor got text import pandas as pd" in handled["rendered"], "the editor's paste"
    assert chat["ok"] and "editor got notes.txt:from the workspace" in chat["rendered"]
    assert dropped["ok"] and "zone got a.txt:alpha" in dropped["rendered"]
