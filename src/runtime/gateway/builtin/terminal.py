"""`terminal.run@1`, `workspace.read@1`, `workspace.write@1` — a bot's shell and its files.

Like the browser tools, these are HTTP calls to the computer (`runtime.computer`), and
everything that governs them happens here first: permission, kill switch, ceilings,
budget, the effect journal, scrubbing and audit. Whether a command needed the person's
approval was decided one level up, by the bot's gate (`domain.bots.needs_approval`),
before the call was made — a `local` command reaches this tool only once it was allowed.

**A local command** (on the machine the computer runs on, outside the sandbox) is refused
here for every bot unless the runtime is set to allow it (`RUNTIME_LOCAL_COMMANDS`), and
even then for a member's bot — "this computer" is shared by everyone — and for a call that
names no bot at all. The computer itself refuses it too unless its owner turned it on.

**Team secrets** go only into the commands that name them (`$NAME` or `${NAME}`,
`domain.bots.referenced_variables`): a command that never mentions `DEPLOY_KEY` has no
`DEPLOY_KEY` to print or send, so `env | curl -d @- …` from a page that talked a bot
into it finds nothing. A command that does name one was put to the person first (the
gate asks before any command that uses a secret, whatever "always allow" says).

`terminal.run` is **REVERSIBLE / `manual`**, honestly so: a command can change files in
the workspace or, run locally, anything the person's user can, and no shell offers an
idempotency key. A replay after a crash mid-command leaves an INTENT row for a person
rather than running it twice; there are no retries.

`workspace.read` is READ and replay-safe; a file over the gateway's inline limit comes
back as an artifact reference like any large result, so the bytes never sit in a run's
state. `workspace.write` writes the same bytes to the same path when replayed, which
is the same file — but it is the bot changing something, so it is journalled and not
retried either.
"""

from __future__ import annotations

import base64
import uuid
from typing import Any

import httpx
from pydantic import BaseModel, Field

from runtime.domain.bots import referenced_variables
from runtime.domain.enums import BlastRadius, RecoveryPolicy
from runtime.domain.errors import TransientFault
from runtime.domain.files import MAX_BLOB_BYTES
from runtime.gateway.builtin.profiles import computer_resolver, org_policy, profile_of, run_bot
from runtime.gateway.team_secrets import open_secrets
from runtime.gateway.tools import EffectCapabilities, ToolContext, ToolDef, ToolRegistry
from runtime.gateway.vault import VaultUnavailableError
from runtime.persistence.uow import UnitOfWorkFactory
from runtime.settings import Settings

MAX_COMMAND_S = 300
TRANSFER_BYTES = MAX_BLOB_BYTES
"""One file between the workspace and the team drive: up to the largest a drive file
can ever be. The organization's limit is checked by the drive."""
TRANSFER_WAIT_S = 240
"""A file that size takes a while to read off the computer and encode."""


class RunArgs(BaseModel):
    screen_id: str = Field(min_length=1, max_length=64)
    command: str = Field(min_length=1, max_length=20_000)
    timeout_s: float = Field(default=60.0, ge=1, le=MAX_COMMAND_S)
    local: bool = False


class RunResult(BaseModel):
    ok: bool
    error: str | None = None
    exit_code: int | None = None
    stdout: str = ""
    stderr: str = ""
    truncated: bool = False
    timed_out: bool = False
    seconds: float = 0.0
    mode: str = "sandbox"


class ReadArgs(BaseModel):
    path: str = Field(min_length=1, max_length=400)


class ReadResult(BaseModel):
    ok: bool
    error: str | None = None
    path: str = ""
    bytes: int = 0
    data: str = Field(default="", repr=False)
    """Base64."""


class WriteArgs(BaseModel):
    path: str = Field(min_length=1, max_length=400)
    data: str = Field(max_length=(TRANSFER_BYTES * 4) // 3 + 16, repr=False)
    """Base64."""


class WriteResult(BaseModel):
    ok: bool
    error: str | None = None
    path: str = ""
    bytes: int = 0


def _detail(response: httpx.Response) -> str:
    try:
        body = response.json()
    except ValueError:
        return f"computer answered {response.status_code}"
    detail = body.get("detail") if isinstance(body, dict) else None
    return str(detail or f"computer answered {response.status_code}")


def build(
    settings: Settings, uow_factory: UnitOfWorkFactory | None = None
) -> list[tuple[ToolDef, Any]]:
    machines = computer_resolver(settings, uow_factory)

    async def _call(
        ctx: ToolContext, method: str, path: str, *, wait_s: float, **kwargs: Any
    ) -> httpx.Response:
        computer = await machines(ctx)
        base = computer.url
        try:
            async with computer.client(timeout=wait_s) as client:
                return await client.request(method, f"{base}{path}", **kwargs)
        except httpx.TransportError as exc:
            raise TransientFault(
                f"the computer at {base} is not reachable ({type(exc).__name__}); "
                "its computer is starting or stopped"
            ) from exc

    async def run(ctx: ToolContext, args: Any) -> RunResult:
        typed: RunArgs = args
        bot = await run_bot(uow_factory, ctx)
        mode = "local" if typed.local else "sandbox"
        if bot is not None and str(bot.id) != typed.screen_id:
            return RunResult(ok=False, error="a bot can only use its own terminal", mode=mode)
        if typed.local and bot is not None and bot.owner_member_id is not None:
            # "This computer" is the machine the runtime runs on — shared by every member.
            # A member's bot runs commands in its own sandbox and workspace instead.
            return RunResult(
                ok=False,
                error="running commands on the server is off for organizations with members; "
                "use the sandbox",
                mode=mode,
            )
        if typed.local and (bot is None or not getattr(settings, "local_commands", False)):
            # No sandbox at all: only where the runtime's owner turned it on, and only for
            # a bot — a call that names none has nobody's approval behind it.
            return RunResult(
                ok=False,
                error="running commands outside the sandbox is turned off "
                "(RUNTIME_LOCAL_COMMANDS); use the sandbox",
                mode=mode,
            )
        policy = await org_policy(uow_factory, ctx)
        secrets: dict[str, str] = {}
        named = referenced_variables(typed.command)
        if not typed.local and named and uow_factory is not None:
            try:
                opened = await open_secrets(uow_factory, settings, uuid.UUID(ctx.organization_id))
            except VaultUnavailableError as exc:
                return RunResult(
                    ok=False,
                    error="the team's secrets could not be opened: " + str(exc).splitlines()[0],
                    mode=mode,
                )
            # Only the secrets this command names; the rest never leave the vault.
            secrets = {name: value for name, value in opened.items() if name in named}
            opened.clear()
        response = await _call(
            ctx,
            "POST",
            "/terminal/run",
            wait_s=typed.timeout_s + 15,
            json={
                **typed.model_dump(),
                "profile": profile_of(bot),
                # A list of hosts cannot be held against arbitrary programs: under an
                # allowlist, commands get no network at all.
                "network": policy.network == "open",
                "secrets": secrets,
            },
        )
        secrets.clear()
        if response.status_code >= 400:
            return RunResult(
                ok=False, error=_detail(response), mode="local" if typed.local else "sandbox"
            )
        return RunResult.model_validate(response.json())

    async def read(ctx: ToolContext, args: Any) -> ReadResult:
        typed: ReadArgs = args
        where = profile_of(await run_bot(uow_factory, ctx))
        response = await _call(
            ctx,
            "GET",
            "/workspace/file",
            wait_s=TRANSFER_WAIT_S,
            params={"path": typed.path, "profile": where},
        )
        if response.status_code >= 400:
            return ReadResult(ok=False, error=_detail(response), path=typed.path)
        return ReadResult(
            ok=True,
            path=response.headers.get("x-path", typed.path),
            bytes=len(response.content),
            data=base64.b64encode(response.content).decode("ascii"),
        )

    async def write(ctx: ToolContext, args: Any) -> WriteResult:
        typed: WriteArgs = args
        where = profile_of(await run_bot(uow_factory, ctx))
        response = await _call(
            ctx,
            "POST",
            "/workspace/file",
            wait_s=TRANSFER_WAIT_S,
            json=typed.model_dump(),
            params={"profile": where},
        )
        if response.status_code >= 400:
            return WriteResult(ok=False, error=_detail(response), path=typed.path)
        body = response.json()
        return WriteResult(ok=True, path=str(body.get("path", "")), bytes=int(body.get("bytes", 0)))

    return [
        (
            ToolDef(
                name="terminal.run",
                version=1,
                args_model=RunArgs,
                result_model=RunResult,
                capabilities=EffectCapabilities(
                    mutates_external_state=True, max_blast_radius=BlastRadius.REVERSIBLE
                ),
                recovery_policy=RecoveryPolicy.MANUAL,
                timeout_s=MAX_COMMAND_S + 30,
                max_retries=0,
            ),
            run,
        ),
        (
            ToolDef(
                name="workspace.read",
                version=1,
                args_model=ReadArgs,
                result_model=ReadResult,
                capabilities=EffectCapabilities(
                    mutates_external_state=False, max_blast_radius=BlastRadius.READ
                ),
                recovery_policy=RecoveryPolicy.REPLAY_SAFE,
                timeout_s=TRANSFER_WAIT_S + 15,
            ),
            read,
        ),
        (
            ToolDef(
                name="workspace.write",
                version=1,
                args_model=WriteArgs,
                result_model=WriteResult,
                capabilities=EffectCapabilities(
                    mutates_external_state=True, max_blast_radius=BlastRadius.REVERSIBLE
                ),
                recovery_policy=RecoveryPolicy.MANUAL,
                timeout_s=TRANSFER_WAIT_S + 15,
                max_retries=0,
            ),
            write,
        ),
    ]


def register(
    registry: ToolRegistry, settings: Settings, uow_factory: UnitOfWorkFactory | None = None
) -> None:
    for definition, fn in build(settings, uow_factory):
        registry.register(definition, fn)
