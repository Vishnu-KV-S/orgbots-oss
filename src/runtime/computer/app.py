"""HTTP surface of the computer.

Two audiences and they get different verbs:

- **Bots**, through the gateway tools: `observe`, `act`, and `fill` — the vault's
  sign-in values, which `browser.act@1` opens and sends here so no run holds them.
  Refused with 409 while a person holds the screen.
- **People**, through the API proxy: `stream` (the live screen) or `screenshot`,
  `control`, and `inputs` (or one `input`). Input is refused unless the person holds the
  screen, so watching can never become driving by accident. `recording` starts and stops
  a demonstration: the person's inputs on the screen, written down as steps for a bot
  to learn a skill from.

The **terminal and workspace** (`runtime.computer.terminal`) are the third surface:
`/terminal/run` runs a bot's command (sandboxed, or on this machine when the run says
`local` — the bot's approval gate decided that before the call left the gateway), and
`/workspace` lists, reads and writes the shared directory that browser downloads land in.

Every screen, terminal and workspace call names a **profile** (`?profile=`, `""` by
default): the browser profile a screen runs in, and the workspace its commands and
downloads use. The runtime decides it from the bot (`domain.members.computer_profile`);
a profile that is not `""`, `m-<hex>` or `t-<hex>` is refused before it becomes a path.

Binds to loopback by default. Given a **token** (`COMPUTER_TOKEN`, or the runtime's own
`RUNTIME_COMPUTER_TOKEN`), every call but `/healthz` must carry it as a bearer token: a
browser signed in to real accounts is not driven by whatever else can reach the port.
`runtime.computer.main` will not start without one unless told to
(`COMPUTER_ALLOW_NO_TOKEN=1`) and bound to loopback.

**Only the runtime is a caller**, and the runtime is not a browser. The pages the bots'
browser opens run on this same machine, and a page can send a request to
`127.0.0.1:8020` — so a request that carries what only a browser sends (`Origin`, any
`Sec-Fetch-*`) is refused, a body that is not `application/json` is refused (a page can
send a form or plain text anywhere without asking, never JSON), and, when the computer
is told its names (`allowed_hosts`), a `Host` that is not one of them is refused: a
name that a page made point at this machine (DNS rebinding) is still the page's name.
"""

from __future__ import annotations

import asyncio
import base64
import logging
import secrets
import shutil
import time
from collections.abc import AsyncIterator, Collection
from contextlib import aclosing, asynccontextmanager
from pathlib import Path
from typing import Any

from fastapi import FastAPI, HTTPException, Query, Request, Response
from fastapi.responses import JSONResponse, StreamingResponse
from pydantic import BaseModel, Field, SecretStr

from runtime.computer.browser import (
    ACTION_TYPES,
    INPUT_BATCH_MAX,
    PROFILE,
    ActionUnsureError,
    Computer,
    ComputerError,
    HumanInControlError,
    check_profile,
)
from runtime.computer.engine import Engine
from runtime.computer.shell import CommandBody, RemoteShell
from runtime.computer.snapshot import render
from runtime.computer.terminal import Terminal, TerminalError, safe_env, workspace_for
from runtime.computer.webbotauth import Signer

logger = logging.getLogger(__name__)


class ActBody(BaseModel):
    action: dict[str, Any]
    label: str = ""


class ObserveBody(BaseModel):
    label: str = ""
    screenshot: bool = False
    """Also return a masked JPEG of the viewport, base64, for the bot's vision step."""
    desktop: bool = False
    """With `screenshot`: the whole screen instead, this screen's window in front, for
    `point` — the browser's prompts and system dialogs too."""


class FillField(BaseModel):
    elements: list[int] = Field(max_length=12)
    value: SecretStr
    password: bool = False


class FillBody(BaseModel):
    """The values arrive as `SecretStr` so a validation error, a repr or a log line
    shows asterisks. Only the gateway's `browser.act@1` sends this."""

    expect_host: str = Field(min_length=1, max_length=253)
    fields: list[FillField] = Field(min_length=1, max_length=12)
    submit: bool = True
    label: str = ""


class ControlBody(BaseModel):
    controller: str = Field(pattern="^(bot|human)$")


class RecordingBody(BaseModel):
    action: str = Field(pattern="^(start|stop)$")
    hand_back: bool = True
    """On stop: give the screen back to the bot."""


class InputBody(BaseModel):
    kind: str
    x: float | None = None
    y: float | None = None
    text: str | None = None
    key: str | None = None
    button: str | None = None
    clicks: int | None = None
    dx: float | None = None
    dy: float | None = None
    url: str | None = None
    t: float | None = None
    """The person's clock when they made this input, in ms."""


class InputsBody(BaseModel):
    events: list[InputBody] = Field(min_length=1, max_length=INPUT_BATCH_MAX)


BOUNDARY = "frame"


def _host_name(header: str) -> str:
    """`Host` without its port, lower-case: `127.0.0.1:8020` → `127.0.0.1`,
    `[::1]:8020` → `::1`."""
    value = header.strip().lower()
    if value.startswith("["):
        return value[1:].split("]", 1)[0]
    return value.rsplit(":", 1)[0] if value.count(":") == 1 else value


def _has_body(request: Request) -> bool:
    length = request.headers.get("content-length")
    if length is not None:
        return length.strip() not in ("", "0")
    return "transfer-encoding" in request.headers


def _view(
    screen: Any,
    snap: dict[str, Any],
    downloads: list[dict[str, Any]] | None = None,
    clipboard: str = "",
) -> dict[str, Any]:
    rendered = render(snap)
    if downloads:
        lines = []
        for d in downloads:
            if d.get("error"):
                lines.append(f"- {d.get('name')}: the download failed ({d['error']})")
            else:
                lines.append(f"- saved {d['path']} ({int(d.get('bytes', 0)):,} bytes)")
        rendered += (
            "\n\nDOWNLOADED (into the shared workspace, where your person's other bots see it "
            "too: read_file reads its text, look sees an image, upload gives it to a site, "
            "a reply's attach sends it to your person):\n" + "\n".join(lines)
        )
    if clipboard:
        rendered += "\n\n" + clipboard
    return {
        "screen_id": screen.screen_id,
        "controller": screen.controller,
        "url": snap.get("url", ""),
        "title": snap.get("title", ""),
        "snapshot": snap,
        "rendered": rendered,
        "downloads": downloads or [],
    }


MAX_UPLOAD_BYTES = 1000 * 1024 * 1024
"""One file handed to a page's file input: up to the largest a team drive file can be."""


class UploadFile(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    data: str = Field(repr=False)
    """Base64."""


class UploadBody(BaseModel):
    """Files for a page: bytes from the runtime (a team drive file), or paths in this
    profile's /workspace. Only the gateway's `browser.act@1` sends this."""

    element: int
    files: list[UploadFile] = Field(default_factory=list, max_length=10)
    workspace: list[str] = Field(default_factory=list, max_length=10)
    label: str = ""


def _upload_name(raw: str, taken: set[str]) -> str:
    name = "".join(c for c in raw.rsplit("/", 1)[-1] if c not in '\\:*?"<>|\x00').strip(" .")
    name = name or "file"
    stem, dot, ext = name.rpartition(".")
    if not dot or not stem:
        stem, ext = name, ""
    candidate, n = name, 1
    while candidate in taken:
        n += 1
        candidate = f"{stem}-{n}" + (f".{ext}" if ext else "")
    taken.add(candidate)
    return candidate


class WorkspaceWrite(BaseModel):
    path: str = Field(min_length=1, max_length=400)
    data: str = Field(repr=False)
    """Base64."""


def create_app(
    profile_dir: Path,
    *,
    headless: bool = True,
    workspace: Path | None = None,
    engine: Engine | None = None,
    desktop_url: str | None = None,
    desktop_size: str | None = None,
    shell_socket: str | None = None,
    commands: bool = True,
    token: str | None = None,
    peers: Collection[str] | None = None,
    signer: Signer | None = None,
    allowed_hosts: Collection[str] | None = None,
) -> FastAPI:
    """`engine` is where the browser comes from (`runtime.computer.engine`), Playwright's
    own Chromium when not given. `desktop_url` is where a person can see the computer's
    whole desktop (the noVNC view in `docker/computer`), and `desktop_size` its screen
    (`1440x900`), both reported by `/healthz`.
    `shell_socket` is the bots' shell (`runtime.computer.shell`): commands run there,
    apart from the browser, instead of on this machine. `commands=False` refuses every
    command: the runtime sends them to the shell itself, so one arriving here was not
    meant to run beside the browser. `token`, when given, is asked of
    every call but `/healthz`. `signer` signs every request the browser makes, and the
    key list the runtime publishes (`runtime.computer.webbotauth`). `allowed_hosts`,
    when given, are the only names a request may address the computer by (its `Host`,
    without the port)."""
    base = workspace or profile_dir.parent / "workspace"
    terminals: dict[str, Terminal] = {}

    def terminal_for(profile: str) -> Terminal:
        try:
            check_profile(profile)
        except ComputerError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        found = terminals.get(profile)
        if found is None:
            found = terminals[profile] = Terminal(workspace_for(base, profile))
        return found

    terminal = terminal_for("")
    shell = RemoteShell(shell_socket) if shell_socket else None
    computer = Computer(
        profile_dir,
        engine=engine,
        headless=headless,
        keep_download=lambda saved, name, profile: terminal_for(profile).keep_download(saved, name),
        shown=lambda path, profile: terminal_for(profile).shown(path),
        signer=signer,
    )

    @asynccontextmanager
    async def lifespan(app: FastAPI) -> AsyncIterator[None]:
        await computer.start()
        try:
            yield
        finally:
            await computer.stop()
            if shell is not None:
                await shell.close()

    app = FastAPI(title="agent-org computer", lifespan=lifespan)

    @app.middleware("http")
    async def network_policy(request: Request, call_next: Any) -> Any:
        """`X-Allow-Hosts` on a call about a profile is its organization's network
        policy: `*` for any host, else the hosts its browser may reach."""
        raw = request.headers.get("x-allow-hosts")
        if raw is not None:
            hosts = None if raw.strip() == "*" else tuple(h for h in raw.split(",") if h)
            try:
                await computer.set_allow(request.query_params.get("profile", ""), hosts)
            except ComputerError as exc:
                return JSONResponse(status_code=400, content={"detail": str(exc)})
        return await call_next(request)

    expected = f"Bearer {token}".encode() if token else None
    hosts = {h.strip().lower() for h in allowed_hosts} if allowed_hosts is not None else None

    @app.middleware("http")
    async def callers(request: Request, call_next: Any) -> Any:
        """Refuse what only a web page would send: the runtime's own client sends no
        `Origin` and no `Sec-Fetch-*`, addresses the computer by a name it was given,
        and sends every body as JSON. Added after `bearer`, so it runs second."""
        if hosts is not None and _host_name(request.headers.get("host", "")) not in hosts:
            return JSONResponse(status_code=421, content={"detail": "not this computer's name"})
        if "origin" in request.headers or any(k.startswith("sec-fetch-") for k in request.headers):
            return JSONResponse(status_code=403, content={"detail": "not from a web page"})
        if request.method in ("POST", "PUT", "PATCH", "DELETE") and _has_body(request):
            kind = request.headers.get("content-type", "").split(";", 1)[0].strip().lower()
            if kind != "application/json":
                return JSONResponse(
                    status_code=415, content={"detail": "the computer takes JSON bodies only"}
                )
        return await call_next(request)

    # When a caller last did anything here (`/healthz` aside), for `idle_s`: a runtime
    # that gives each organization a computer of its own stops one nobody has used for a
    # while (`runtime.gateway.computers`). A live view in progress counts as use, and so
    # does any call still being answered (a long command in the terminal).
    used = {"at": time.monotonic(), "watching": 0, "busy": 0}

    only = set(peers) if peers is not None else None

    @app.middleware("http")
    async def bearer(request: Request, call_next: Any) -> Any:
        """Added last, so it runs first: nothing is done for a caller without the token.
        When told its `peers` (addresses), nothing is done for any other either: a
        person's computer answers loopback only, which is where the runtime's
        `docker exec` relay comes from (runtime.gateway.computer_link)."""
        if only is not None and (request.client is None or request.client.host not in only):
            return JSONResponse(status_code=403, content={"detail": "not this computer's caller"})
        if expected is not None and request.url.path != "/healthz":
            given = request.headers.get("authorization", "").encode()
            if not secrets.compare_digest(given, expected):
                return JSONResponse(status_code=401, content={"detail": "the computer's token"})
        if request.url.path == "/healthz":
            return await call_next(request)
        used["at"] = time.monotonic()
        used["busy"] += 1
        try:
            return await call_next(request)
        finally:
            used["busy"] -= 1
            used["at"] = time.monotonic()

    app.state.computer = computer
    app.state.terminal = terminal
    app.state.terminal_for = terminal_for

    @app.get("/healthz")
    async def healthz() -> dict[str, Any]:
        return {
            "ok": computer.running,
            "screens": len(computer.screens()),
            "started_at": computer.started_at,
            "actions": sorted(ACTION_TYPES),
            **computer.engine.describe(),
            "desktop_url": desktop_url,
            "desktop_size": desktop_size if desktop_url else None,
            # "runtime": the runtime sends commands to the shell container itself.
            "shell": "container" if shell is not None else "local" if commands else "runtime",
            "signature_agent": signer.agent if signer else None,
            "signature_keyid": signer.keyid if signer else None,
            "idle_s": (
                0 if used["watching"] or used["busy"] else round(time.monotonic() - used["at"], 1)
            ),
        }

    @app.get("/web-bot-auth/directory")
    async def signature_directory() -> Response:
        """The signed key list the runtime publishes at the agent's
        `/.well-known/http-message-signatures-directory`. Public keys only."""
        if signer is None:
            raise HTTPException(status_code=404, detail="the browser does not sign requests")
        body, headers = signer.directory()
        return Response(content=body, headers=headers)

    @app.get("/screens")
    async def screens() -> dict[str, Any]:
        return {
            "screens": [
                {
                    "screen_id": s.screen_id,
                    "profile": s.profile,
                    "label": s.label,
                    "controller": s.controller,
                    "url": s.page.url,
                    "last_action": s.last_action,
                    "last_active": s.last_active,
                }
                for s in computer.screens()
            ]
        }

    @app.post("/screens/{screen_id}/observe")
    async def observe(
        screen_id: str, body: ObserveBody, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        screen = await computer.screen(screen_id, label=body.label, profile=profile)
        try:
            snap = await computer.observe(screen)
        except ComputerError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
        view = _view(
            screen, snap, computer.unseen_downloads(screen), computer.clipboard_note(screen)
        )
        if body.screenshot:
            try:
                image = await (
                    computer.desktop_screenshot(screen)
                    if body.desktop
                    else computer.bot_screenshot(screen)
                )
            except ComputerError as exc:
                raise HTTPException(status_code=422, detail=str(exc)) from exc
            view["screenshot"] = base64.b64encode(image).decode("ascii")
        return view

    async def _failed(screen: Any, exc: Exception, kind: str) -> dict[str, Any]:
        """An action's failure as its result: why, in words, and the page as it is —
        and, when it broke part-way and may have done what it was for (`unsure`), so."""
        unsure = isinstance(exc, ActionUnsureError) or not isinstance(exc, ComputerError)
        if isinstance(exc, ComputerError):
            error = str(exc)
        else:
            # Not one of ours, so not written for a bot to read: named, cut short, and
            # logged whole for whoever runs the computer.
            logger.exception("computer.action_failed", extra={"action": kind})
            first = (str(exc).strip().splitlines() or [""])[0][:200]
            why = f"{type(exc).__name__}: {first}" if first else type(exc).__name__
            error = f"{kind} could not be done ({why})"
        try:
            snap = await computer.observe(screen)
        except Exception:
            snap = {}
        return {**_view(screen, snap), "ok": False, "error": error, "unsure": unsure}

    @app.post("/screens/{screen_id}/act")
    async def act(
        screen_id: str, body: ActBody, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        screen = await computer.screen(screen_id, label=body.label, profile=profile)
        copied_before = screen.clipboard_at
        try:
            snap = await computer.act(screen, body.action)
        except HumanInControlError as exc:
            raise HTTPException(status_code=409, detail=str(exc)) from exc
        except Exception as exc:
            # The action failed but the screen is fine; hand back what is there now so
            # the bot can recover without another round trip. Anything at all that an
            # action raises is answered this way: a bare 500 reached the bot as
            # "computer answered 500", which names nothing it could do differently.
            return await _failed(screen, exc, str(body.action.get("type") or "that"))
        # A click that starts a download returns before the file is saved. Waiting for
        # it (a bounded while) means the bot hears where it went with this result.
        for _ in range(40):
            if not screen.downloading:
                break
            await asyncio.sleep(0.25)
        copied = screen.clipboard_at > copied_before
        return {
            **_view(
                screen,
                snap,
                computer.unseen_downloads(screen, consume=False),
                computer.clipboard_note(screen, consume=False),
            ),
            "ok": True,
            "error": None,
            # What the action put on the clipboard — a copy, or a site's Copy button.
            "copied": len(screen.clipboard) if copied else 0,
            # What the field a type or paste went into holds now.
            "field": screen.field,
        }

    @app.post("/screens/{screen_id}/fill")
    async def fill(
        screen_id: str, body: FillBody, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        screen = await computer.screen(screen_id, label=body.label, profile=profile)
        fields = [
            {"elements": f.elements, "value": f.value.get_secret_value(), "password": f.password}
            for f in body.fields
        ]
        try:
            snap = await computer.fill(
                screen, expect_host=body.expect_host, fields=fields, submit=body.submit
            )
        except HumanInControlError as exc:
            raise HTTPException(status_code=409, detail=str(exc)) from exc
        except ComputerError as exc:
            try:
                snap = await computer.observe(screen)
            except ComputerError:
                snap = {}
            return {**_view(screen, snap), "ok": False, "error": str(exc)}
        finally:
            fields.clear()
        return {**_view(screen, snap), "ok": True, "error": None}

    @app.post("/screens/{screen_id}/upload")
    async def upload(
        screen_id: str, body: UploadBody, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        screen = await computer.screen(screen_id, label=body.label, profile=profile)
        folder = computer.upload_dir(screen_id)
        shutil.rmtree(folder, ignore_errors=True)
        folder.mkdir(parents=True, exist_ok=True)
        paths: list[Path] = []
        taken: set[str] = set()
        try:
            for item in body.files:
                data = base64.b64decode(item.data, validate=True)
                if len(data) > MAX_UPLOAD_BYTES:
                    raise ComputerError(f"{item.name} is over {MAX_UPLOAD_BYTES // 1_048_576} MB")
                target = folder / _upload_name(item.name, taken)
                target.write_bytes(data)
                paths.append(target)
            for raw in body.workspace:
                # A copy, made without following a link: the workspace is the bots' to
                # change, and what the page is given must be what was checked.
                name = _upload_name(terminal_for(profile).resolve(raw).name, taken)
                target = folder / name
                # Off the event loop: a large file would stall every other screen.
                await asyncio.to_thread(terminal_for(profile).copy_out, raw, target)
                paths.append(target)
        except (ComputerError, TerminalError, ValueError) as exc:
            raise HTTPException(status_code=422, detail=str(exc).splitlines()[0]) from exc
        try:
            snap = await computer.upload(screen, body.element, paths)
        except HumanInControlError as exc:
            raise HTTPException(status_code=409, detail=str(exc)) from exc
        except Exception as exc:
            return await _failed(screen, exc, "upload")
        return {
            **_view(screen, snap),
            "ok": True,
            "error": None,
            "uploaded": [p.name for p in paths],
        }

    @app.get("/screens/{screen_id}/screenshot")
    async def screenshot(
        screen_id: str, quality: int = 70, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> Response:
        screen = await computer.screen(screen_id, profile=profile)
        image = await computer.screenshot(screen, quality=max(20, min(95, quality)))
        return Response(
            content=image,
            media_type="image/jpeg",
            headers={
                "Cache-Control": "no-store",
                "X-Controller": screen.controller,
                "X-Url": screen.page.url[:500],
            },
        )

    @app.get("/screens/{screen_id}/stream")
    async def stream(
        screen_id: str, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> StreamingResponse:
        """The live screen as an MJPEG stream: an `<img>` can show it as it is, and the
        UI reads it frame by frame. Each part says its length."""
        screen = await computer.screen(screen_id, profile=profile)

        async def parts() -> AsyncIterator[bytes]:
            used["watching"] += 1
            try:
                async with aclosing(computer.frames(screen)) as frames:
                    async for jpeg in frames:
                        head = (
                            f"--{BOUNDARY}\r\nContent-Type: image/jpeg\r\n"
                            f"Content-Length: {len(jpeg)}\r\n\r\n"
                        )
                        yield head.encode() + jpeg + b"\r\n"
            finally:
                used["watching"] -= 1
                used["at"] = time.monotonic()

        return StreamingResponse(
            parts(),
            media_type=f"multipart/x-mixed-replace; boundary={BOUNDARY}",
            headers={"Cache-Control": "no-store", "X-Controller": screen.controller},
        )

    @app.post("/screens/{screen_id}/front")
    async def front(
        screen_id: str, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        """Bring the screen's window to the front of the desktop, for a person opening
        the bot's computer."""
        screen = await computer.screen(screen_id, profile=profile)
        await computer.show(screen)
        return {"screen_id": screen_id, "url": screen.page.url}

    @app.post("/screens/{screen_id}/control")
    async def control(
        screen_id: str, body: ControlBody, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        screen = await computer.screen(screen_id, profile=profile)
        await computer.set_controller(screen, body.controller)
        return {"screen_id": screen_id, "controller": screen.controller}

    @app.post("/screens/{screen_id}/input")
    async def human_input(
        screen_id: str, body: InputBody, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        screen = await computer.screen(screen_id, profile=profile)
        try:
            await computer.human_input(screen, body.model_dump(exclude_none=True))
        except ComputerError as exc:
            raise HTTPException(status_code=409, detail=str(exc)) from exc
        except Exception as exc:
            raise HTTPException(status_code=422, detail=str(exc)[:300]) from exc
        return {"ok": True, "url": screen.page.url}

    @app.post("/screens/{screen_id}/inputs")
    async def human_inputs(
        screen_id: str,
        body: InputsBody,
        profile: str = Query(default="", pattern=PROFILE.pattern),
    ) -> dict[str, Any]:
        screen = await computer.screen(screen_id, profile=profile)
        try:
            await computer.human_inputs(
                screen, [event.model_dump(exclude_none=True) for event in body.events]
            )
        except ComputerError as exc:
            raise HTTPException(status_code=409, detail=str(exc)) from exc
        except Exception as exc:
            raise HTTPException(status_code=422, detail=str(exc)[:300]) from exc
        return {"ok": True, "url": screen.page.url}

    @app.post("/screens/{screen_id}/recording")
    async def recording(
        screen_id: str,
        body: RecordingBody,
        profile: str = Query(default="", pattern=PROFILE.pattern),
    ) -> dict[str, Any]:
        screen = await computer.screen(screen_id, profile=profile)
        if body.action == "start":
            started = await computer.start_recording(screen)
            return {
                "recording": True,
                "controller": screen.controller,
                "started_at": started.started_at,
            }
        steps = computer.stop_recording(screen)
        if body.hand_back:
            await computer.set_controller(screen, "bot")
        return {"recording": False, "controller": screen.controller, "steps": steps}

    @app.get("/screens/{screen_id}/recording")
    async def recording_status(
        screen_id: str, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        screen = await computer.screen(screen_id, profile=profile)
        current = screen.recording
        if current is None:
            return {"recording": False}
        return {
            "recording": True,
            "steps": len(current.steps),
            "elapsed": round(time.time() - current.started_at, 1),
            "full": current.expired(),
            "last": current.steps[-1] if current.steps else None,
        }

    # --- the terminal and the workspace --------------------------------------------------

    @app.post("/terminal/run")
    async def terminal_run(body: CommandBody) -> dict[str, Any]:
        # Never a name that changes how a program starts (`safe_env_name`).
        body.secrets = safe_env(body.secrets)
        if not commands:
            raise HTTPException(
                status_code=422,
                detail="commands do not run on the bots' computer; the runtime sends them "
                "to its shell",
            )
        if shell is None and computer.engine.name == "desktop":
            # No shell container, and this is the desktop: a command here would run
            # beside Chrome, its profiles and its debugging pipe, where loopback reaches
            # this API, the desktop's VNC and noVNC. A local command is refused; a
            # sandboxed one runs with no network at all.
            if body.local:
                raise HTTPException(
                    status_code=422,
                    detail="commands do not run on the bots' computer itself; use the sandbox",
                )
            body.network = False
        try:
            if shell is not None:
                return await shell.run(body)
            ran = await terminal_for(body.profile).run(
                body.screen_id,
                body.command,
                timeout_s=body.timeout_s,
                local=body.local,
                network=body.network,
                secrets=body.secrets,
            )
        except TerminalError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
        return {"ok": True, **ran.as_dict()}

    @app.get("/workspace")
    async def workspace_listing(
        path: str = "/workspace", profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        terminal = terminal_for(profile)
        try:
            return {
                "path": terminal.shown(terminal.resolve(path)),
                "entries": terminal.listing(path),
            }
        except TerminalError as exc:
            raise HTTPException(status_code=404, detail=str(exc)) from exc

    @app.get("/workspace/file")
    async def workspace_read(
        path: str, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> Response:
        terminal = terminal_for(profile)
        try:
            found, data = terminal.read(path)
        except TerminalError as exc:
            raise HTTPException(status_code=404, detail=str(exc)) from exc
        return Response(
            content=data,
            media_type="application/octet-stream",
            headers={"X-Path": terminal.shown(found), "Cache-Control": "no-store"},
        )

    @app.post("/workspace/file")
    async def workspace_write(
        body: WorkspaceWrite, profile: str = Query(default="", pattern=PROFILE.pattern)
    ) -> dict[str, Any]:
        terminal = terminal_for(profile)
        try:
            data = base64.b64decode(body.data, validate=True)
            written = terminal.write(body.path, data)
        except (TerminalError, ValueError) as exc:
            raise HTTPException(status_code=422, detail=str(exc).splitlines()[0]) from exc
        return {"path": terminal.shown(written), "bytes": len(data)}

    @app.delete("/screens/{screen_id}")
    async def close(screen_id: str) -> dict[str, Any]:
        await computer.close_screen(screen_id)
        return {"closed": screen_id}

    @app.post("/reset")
    async def reset() -> dict[str, Any]:
        await computer.reset()
        return {"ok": True}

    return app
