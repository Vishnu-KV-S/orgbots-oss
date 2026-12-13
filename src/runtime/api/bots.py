"""`/v1/bots` — the surface the bot UI talks to.

Writes go through `BotManager`, and every run it creates goes through
`RunService.start_run()`: a message typed into the chat box gets the same admission,
budget, kill switch and audit as any run in the company console. This router is a
screen in front of that door, not a second door.

The computer endpoints are a proxy to `runtime.computer`, for watching a bot's screen
and taking control of it. They never call `act` — a person's input goes through
`/inputs` (or `/input`), which the computer refuses unless the person holds the
screen, and a bot's actions go only through the gateway.

**Sign-in details** come in through `/credentials/{request_id}` and nowhere else. The
values are `SecretStr` from the moment they are parsed, sealed into the vault by
`BotManager.submit_credentials`, and never returned by any endpoint: `/v1/vault` lists
saved logins by site and hint, and can switch automatic use off or delete one.

**Team files** are `/{bot_id}/files`: the drive of the team that bot is on, which the
person browses, edits, uploads to and restores from through the same `TeamDrive` the
bots write with. A person's save names the version it was made on, so saving over a
bot's newer change is a 409 rather than a silent undo.

**No authentication**, like `/v1/control`. Fine on a local devstack; anything that
can reach this can drive a browser that may be signed in to real accounts — and,
since the vault, submit to a credential card. Do not expose it on a network.
"""

from __future__ import annotations

import asyncio
import json
import time
import uuid
from collections.abc import AsyncIterator
from typing import Any, Literal
from uuid import UUID

import httpx
from fastapi import APIRouter, HTTPException, Query, Request, Response, status
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field, SecretStr, model_validator

from runtime.api.desktop import PAGE as DESKTOP_PAGE
from runtime.api.desktop import may_see_desktop
from runtime.api.errors import http_errors
from runtime.api.identity import current_member
from runtime.api.platform import agent_slot
from runtime.domain.bot_memory import MEMORY_CHARS, BotBrief, MemoryKind, memory_handle
from runtime.domain.bots import BotAppearance
from runtime.domain.enums import LIVE_RUN_STATUSES, RunStatus
from runtime.domain.files import (
    MAX_ATTACHMENTS,
    MAX_FILE_CHARS,
    PERSON,
    FileError,
    FileLockedError,
    FileTakenError,
    NoSuchFileError,
    StaleFileError,
    Team,
    folder_of,
    kind_of,
    name_of,
    team_of,
)
from runtime.domain.ids import OrganizationId, RunId
from runtime.domain.levels import level_of
from runtime.domain.members import (
    can_edit,
    can_see,
    computer_owner,
    computer_profile,
    own_computer,
    ownerless_profile,
)
from runtime.events.drafts import Drafts
from runtime.gateway.computers import (
    Computer,
    ComputerUnavailableError,
    computers,
)
from runtime.gateway.vault import Vault, VaultUnavailableError
from runtime.org.audit import record
from runtime.org.files import Change, TeamDrive
from runtime.persistence.repositories.bots import (
    BotMemoryRow,
    BotMessageRow,
    BotRow,
    BriefRevisionRow,
    ConversationRow,
)
from runtime.persistence.repositories.files import FileRevisionRow, TeamFileRow
from runtime.persistence.repositories.vault import VaultEntryRow
from runtime.persistence.uow import UnitOfWorkFactory
from runtime.runtime.bots import (
    BotManager,
    BotNotFoundError,
    CredentialInputError,
    CredentialRequestNotFoundError,
    MemoryNotFoundError,
    PendingNotFoundError,
)
from runtime.settings import Settings

router = APIRouter(prefix="/v1/bots", tags=["bots"])
computer_router = APIRouter(prefix="/v1/computer", tags=["bots"])
vault_router = APIRouter(prefix="/v1/vault", tags=["bots"])

ORG_HEADER = "X-Organization-Id"


# --- wiring ---------------------------------------------------------------------------


def _settings(request: Request) -> Settings:
    settings: Settings = request.app.state.settings
    return settings


def _uow(request: Request) -> UnitOfWorkFactory:
    factory: UnitOfWorkFactory = request.app.state.uow
    return factory


def _manager(request: Request) -> BotManager:
    manager = getattr(request.app.state, "bots", None)
    if manager is None:
        manager = BotManager(_uow(request), request.app.state.service)
        request.app.state.bots = manager
    return manager


def _drive(request: Request) -> TeamDrive:
    drive = getattr(request.app.state, "team_drive", None)
    if drive is None:
        drive = TeamDrive(_uow(request))
        request.app.state.team_drive = drive
    return drive


def _vault(request: Request) -> Vault:
    vault = getattr(request.app.state, "vault", None)
    if vault is None:
        try:
            vault = Vault.from_settings(_uow(request), _settings(request))
        except VaultUnavailableError as exc:
            raise HTTPException(status_code=503, detail=str(exc)) from exc
        request.app.state.vault = vault
    return vault


async def _organization(request: Request) -> OrganizationId:
    """The signed-in member's organization; without members, the header if given, else
    the personal organization — created on first use. A member's request never chooses
    its organization: the header is ignored."""
    member = await current_member(request)
    settings = _settings(request)
    if member is not None:
        org = OrganizationId(member.organization_id)
    else:
        raw = request.headers.get(ORG_HEADER)
        try:
            org = OrganizationId(UUID(raw or settings.bots_organization_id))
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=f"{ORG_HEADER} must be a UUID") from exc
    ready: set[str] = getattr(request.app.state, "bot_orgs_ready", set())
    if str(org) not in ready:
        await _manager(request).ensure_organization(org, settings.bots_organization_name)
        ready.add(str(org))
        request.app.state.bot_orgs_ready = ready
    return org


async def audit(
    request: Request, action: str, target: str = "", detail: dict[str, Any] | None = None
) -> None:
    """One line in the organization's audit trail (`org.audit`), for a change whose
    service does not record it: a bot made, shared or deleted, a template link, an app,
    a routine. Recorded after the change, as the signed-in member — or "the person"."""
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request).transaction() as uow:
        await record(uow, org, action, actor=member, target=target, detail=detail)


async def _bot_or_404(request: Request, bot_id: UUID) -> BotRow:
    """The bot, if it is in the caller's organization and theirs to see. Another
    organization's bot, or a teammate's private one, is a 404 — not a 403 that would
    confirm it exists."""
    try:
        bot = await _manager(request).get(bot_id)
    except BotNotFoundError as exc:
        raise HTTPException(status_code=404, detail=f"no bot {bot_id}") from exc
    org = await _organization(request)
    if bot.organization_id != org or not can_see(await current_member(request), bot):
        raise HTTPException(status_code=404, detail=f"no bot {bot_id}")
    return bot


async def _own_project(request: Request, project_id: UUID) -> None:
    """A 404 unless the project is in the caller's organization and theirs: a bot may
    only be made into a project its maker could open."""
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request)() as uow:
        project = await uow.projects.get(project_id)
    if (
        project is None
        or project.organization_id != org
        or (member is not None and project.owner_member_id not in (None, member.id))
    ):
        raise HTTPException(status_code=404, detail=f"no project {project_id}")


# --- views ----------------------------------------------------------------------------


async def _run_status(uow_factory: UnitOfWorkFactory, run_id: uuid.UUID | None) -> str | None:
    if run_id is None:
        return None
    async with uow_factory() as uow:
        run = await uow.runs.get(RunId(run_id))
    return None if run is None else str(run.status)


def _working(run_status: str | None) -> bool:
    if run_status is None:
        return False
    try:
        return RunStatus(run_status) in LIVE_RUN_STATUSES
    except ValueError:
        return False


def _bot_view(
    bot: BotRow,
    *,
    run_status: str | None = None,
    last: BotMessageRow | None = None,
    memory_count: int | None = None,
    live: dict[str, Any] | None = None,
) -> dict[str, Any]:
    live = live or {}
    working = _working(run_status)
    next_check = live.get("next_check")
    return {
        # One status per bot, in this order (§6.3): needs_you, working_for, working,
        # queued, checks_back, idle.
        "status": (
            "needs_you"
            if bot.needs_attention
            else "working_for"
            if working and live.get("working_for")
            else "working"
            if working
            else "queued"
            if live.get("queued")
            else "checks_back"
            if next_check
            else "idle"
        ),
        "working_for": live.get("working_for") if working else None,
        "queued": int(live.get("queued") or 0),
        "next_check_at": next_check.isoformat() if next_check else None,
        "id": str(bot.id),
        "actor_name": bot.actor_name,
        "name": bot.name,
        "label": bot.label,
        "description": bot.description,
        "avatar": bot.avatar,
        "brief": bot.brief,
        "brief_locked": bot.brief_locked,
        "brief_rev": bot.brief_rev,
        "memory_count": memory_count,
        "pinned": bot.pinned,
        "hidden": bot.hidden,
        "unread": bot.unread,
        "needs_attention": bot.needs_attention,
        "working": _working(run_status),
        "run_status": run_status,
        "last_run_id": str(bot.last_run_id) if bot.last_run_id else None,
        "duplicated_from": str(bot.duplicated_from) if bot.duplicated_from else None,
        "parent_bot_id": str(bot.parent_bot_id) if bot.parent_bot_id else None,
        "team_id": str(bot.team_id),
        "created_by": bot.created_by,
        "appearance": bot.appearance,
        "auto_review": bot.auto_review,
        "owner_member_id": str(bot.owner_member_id) if bot.owner_member_id else None,
        "visibility": bot.visibility,
        "project_id": str(bot.project_id) if bot.project_id else None,
        "kind": bot.kind,
        "level": level_of(bot),
        "role": bot.role if bot.project_id else None,
        "conversation_id": str(bot.conversation_id) if bot.conversation_id else None,
        "model_id": str(bot.model_id) if bot.model_id else None,
        "effort": bot.effort,
        "created_at": bot.created_at.isoformat(),
        "updated_at": bot.updated_at.isoformat(),
        "last_message": _message_view(last) if last else None,
    }


def _memory_view(m: BotMemoryRow) -> dict[str, Any]:
    return {
        "id": str(m.id),
        "handle": memory_handle(m.id),
        "kind": m.kind,
        "content": m.content,
        "importance": m.importance,
        "pinned": m.pinned,
        "source_kind": m.source_kind,
        "source_name": m.source_name,
        "recall_count": m.recall_count,
        "last_recalled_at": m.last_recalled_at.isoformat() if m.last_recalled_at else None,
        "created_at": m.created_at.isoformat(),
        "updated_at": m.updated_at.isoformat(),
        "about": m.subject,
        "aspect": m.aspect,
        "current": m.invalid_at is None,
        "invalid_at": m.invalid_at.isoformat() if m.invalid_at else None,
        "source": m.source_ref,
    }


def _revision_view(r: BriefRevisionRow) -> dict[str, Any]:
    return {
        "rev": r.rev,
        "brief": r.brief,
        "editor_kind": r.editor_kind,
        "editor_bot_id": str(r.editor_bot_id) if r.editor_bot_id else None,
        "editor_name": r.editor_name,
        "reason": r.reason,
        "changed": r.changed,
        "created_at": r.created_at.isoformat(),
    }


def _entry_view(e: VaultEntryRow) -> dict[str, Any]:
    """A saved login as a list shows it: site, hint, what it holds. Never a value."""
    return {
        "id": str(e.id),
        "host": e.host,
        "label": e.label,
        "kinds": list(e.kinds),
        "auto_use": e.auto_use,
        "use_count": e.use_count,
        "last_used_at": e.last_used_at.isoformat() if e.last_used_at else None,
        "created_at": e.created_at.isoformat(),
        "updated_at": e.updated_at.isoformat(),
    }


def _file_view(f: TeamFileRow, *, content: bool = False) -> dict[str, Any]:
    out: dict[str, Any] = {
        "id": str(f.id),
        "path": f.path,
        "name": name_of(f.path),
        "folder": folder_of(f.path),
        "chars": f.chars,
        "version": f.version,
        "locked": f.locked,
        "created_by_kind": f.created_by_kind,
        "created_by_name": f.created_by_name,
        "updated_by_kind": f.updated_by_kind,
        "updated_by_bot_id": str(f.updated_by_bot_id) if f.updated_by_bot_id else None,
        "updated_by_name": f.updated_by_name,
        "created_at": f.created_at.isoformat(),
        "updated_at": f.updated_at.isoformat(),
        "deleted_at": f.deleted_at.isoformat() if f.deleted_at else None,
        "media_type": f.media_type,
        "bytes": f.bytes,
        "binary": f.is_binary,
        "kind": kind_of(f.media_type) if f.is_binary else "text",
    }
    if content:
        out["content"] = f.content or ""
    return out


def _file_revision_view(r: FileRevisionRow) -> dict[str, Any]:
    return {
        "id": str(r.id),
        "version": r.version,
        "op": r.op,
        "path": r.path,
        "content": r.content,
        "editor_kind": r.editor_kind,
        "editor_name": r.editor_name,
        "run_id": str(r.run_id) if r.run_id else None,
        "note": r.note,
        "created_at": r.created_at.isoformat(),
    }


def _message_view(m: BotMessageRow) -> dict[str, Any]:
    return {
        "id": str(m.id),
        "seq": m.seq,
        "bot_id": str(m.bot_id),
        "role": m.role,
        "content": m.content,
        # A turn's working memory rides on its last message for the next run
        # (`domain.progress.answered`); the app has no use for it.
        "payload": {k: v for k, v in m.payload.items() if k != "working"}
        if isinstance(m.payload, dict)
        else m.payload,
        "run_id": str(m.run_id) if m.run_id else None,
        "reply_to": str(m.reply_to) if m.reply_to else None,
        "conversation_id": str(m.conversation_id) if m.conversation_id else None,
        "created_at": m.created_at.isoformat(),
    }


# --- bodies ---------------------------------------------------------------------------


class CreateBody(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    label: str = Field(default="", max_length=80)
    description: str = Field(default="", max_length=2_000)
    avatar: str = Field(default="", max_length=16)
    brief: BotBrief | None = None
    appearance: BotAppearance | None = None
    kind: Literal["bot", "main"] = "bot"
    """`main` for a main agent, above every project (`domain.levels`)."""
    project_id: UUID | None = None
    """A project to make a project agent in. Not with `kind` `main`."""

    @model_validator(mode="after")
    def _one_level(self) -> CreateBody:
        if self.kind == "main" and self.project_id is not None:
            raise ValueError("a main agent works above projects, not in one")
        return self


class UpdateBody(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=80)
    label: str | None = Field(default=None, max_length=80)
    description: str | None = Field(default=None, max_length=2_000)
    avatar: str | None = Field(default=None, max_length=16)
    brief: BotBrief | None = None
    brief_locked: bool | None = None
    brief_reason: str = Field(default="", max_length=400)
    pinned: bool | None = None
    hidden: bool | None = None
    appearance: BotAppearance | None = None
    auto_review: bool | None = None
    visibility: Literal["private", "team"] | None = None
    """Share the bot (and its helpers) with every member, or make it private again."""
    model_id: UUID | None = None
    """A model from the organization's catalog (`/v1/models`) to run on; null lets the
    bot choose for itself again. Left out, the pick stays as it is."""
    effort: Literal["low", "medium", "high", "max"] | None = None
    """One of the picked model's efforts; null for its default."""
    role: Literal["lead", "member", "reviewer"] | None = None
    """Its role in its project (`domain.roles`); a new lead replaces the old one."""


class MemoryBody(BaseModel):
    content: str = Field(min_length=1, max_length=MEMORY_CHARS)
    kind: MemoryKind = "fact"
    importance: int = Field(default=3, ge=1, le=5)
    pinned: bool = False


class MemoryPatch(BaseModel):
    content: str | None = Field(default=None, min_length=1, max_length=MEMORY_CHARS)
    kind: MemoryKind | None = None
    importance: int | None = Field(default=None, ge=1, le=5)
    pinned: bool | None = None


class MessageBody(BaseModel):
    text: str = Field(default="", max_length=20_000)
    reply_to: UUID | None = None
    attachments: list[UUID] = Field(default_factory=list, max_length=MAX_ATTACHMENTS)
    """Files already in the team drive (`/files/upload`), sent with the message."""
    voice: bool = False
    """Spoken in a voice chat: the bot answers in a few spoken sentences, which the
    person's browser reads aloud."""

    @model_validator(mode="after")
    def _something(self) -> MessageBody:
        if not self.text.strip() and not self.attachments:
            raise ValueError("a message needs text or an attachment")
        return self


class DecisionBody(BaseModel):
    decision: Literal["once", "always", "deny"]


class CredentialsBody(BaseModel):
    """A credential card's answer: the values by field key, or a saved login's id."""

    values: dict[str, SecretStr] = Field(default_factory=dict, max_length=12)
    save: bool = True
    use_entry_id: UUID | None = None


class FileCreateBody(BaseModel):
    path: str = Field(min_length=1, max_length=400)
    content: str = Field(default="", max_length=MAX_FILE_CHARS)


class FilePatch(BaseModel):
    """One of: new content (with the version it was edited from), a new path, or the
    lock."""

    content: str | None = Field(default=None, max_length=MAX_FILE_CHARS)
    path: str | None = Field(default=None, min_length=1, max_length=400)
    locked: bool | None = None
    base_version: int | None = Field(default=None, ge=1)


class FileRestoreBody(BaseModel):
    version: int | None = Field(default=None, ge=1)


class VaultPatch(BaseModel):
    auto_use: bool


class RuleBody(BaseModel):
    action_type: str = Field(min_length=1, max_length=32)
    host: str = Field(default="", max_length=253)
    decision: Literal["ask", "allow", "deny"]


class ReadBody(BaseModel):
    unread: bool = False


class ControlBody(BaseModel):
    controller: Literal["bot", "human"]


class InputBody(BaseModel):
    kind: Literal[
        "move", "down", "up", "wheel", "keydown", "keyup", "paste",
        "click", "type", "key", "scroll", "navigate", "back", "forward", "reload",
    ]  # fmt: skip
    x: float | None = None
    y: float | None = None
    text: str | None = Field(default=None, max_length=20_000)
    key: str | None = Field(default=None, max_length=64)
    button: Literal["left", "middle", "right"] | None = None
    clicks: int | None = Field(default=None, ge=1, le=3)
    dx: float | None = None
    dy: float | None = None
    url: str | None = Field(default=None, max_length=2_048)
    t: float | None = None
    """The person's clock when they made this input, in ms; the computer replays a
    batch with the spacing it was made at."""


class InputsBody(BaseModel):
    events: list[InputBody] = Field(min_length=1, max_length=500)


# --- bots -----------------------------------------------------------------------------


@router.get("")
async def list_bots(
    request: Request,
    level: Literal["main", "project", "personal", "all"] | None = None,
) -> dict[str, Any]:
    """The caller's bots. Without `level`, every bot below the main level — what the
    list has always been; `level` narrows it to one (`domain.levels`), or `all`."""
    org = await _organization(request)
    member = await current_member(request)
    uow_factory = _uow(request)

    def wanted(b: BotRow) -> bool:
        if level is None:
            return b.kind == "bot"
        return level == "all" or level_of(b) == level

    async with uow_factory() as uow:
        bots = [b for b in await uow.bots.list_for(org) if can_see(member, b) and wanted(b)]
        last = await uow.bots.last_message_per_bot(org)
        counts = await uow.bots.memory_counts(org)
        statuses: dict[uuid.UUID, str] = {}
        for bot in bots:
            if bot.last_run_id is not None:
                run = await uow.runs.get(RunId(bot.last_run_id))
                if run is not None:
                    statuses[bot.id] = str(run.status)
        live = await uow.requests.live_status(org)
    return {
        "organization_id": str(org),
        "bots": [
            _bot_view(
                b,
                run_status=statuses.get(b.id),
                last=last.get(b.id),
                memory_count=counts.get(b.id, 0),
                live=live.get(b.id),
            )
            for b in bots
        ],
    }


@router.post("", status_code=status.HTTP_201_CREATED)
async def create_bot(body: CreateBody, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    await agent_slot(request, org)
    if body.project_id is not None:
        await _own_project(request, body.project_id)
    with http_errors():
        fields = body.model_dump(exclude={"appearance", "brief"})
        appearance = body.appearance.model_dump() if body.appearance else None
        member = await current_member(request)
        bot = await _manager(request).create(
            org,
            **fields,
            brief=body.brief,
            appearance=appearance,
            owner_member_id=member.id if member else None,
        )
    await audit(request, "bot.created", bot.name, {"bot_id": str(bot.id)})
    return _bot_view(bot)


@router.get("/search")
async def search(request: Request, q: str = Query(min_length=1, max_length=200)) -> dict[str, Any]:
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request)() as uow:
        bots = {b.id: b for b in await uow.bots.list_for(org) if can_see(member, b)}
        hits = await uow.bots.search(org, q)
    needle = q.lower()
    matching_bots = [
        _bot_view(b)
        for b in bots.values()
        if needle in f"{b.name} {b.label} {b.description}".lower()
    ]
    return {
        "bots": matching_bots,
        "messages": [
            {**_message_view(m), "bot_name": bots[m.bot_id].name} for m in hits if m.bot_id in bots
        ],
    }


@router.get("/{bot_id}")
async def get_bot(bot_id: UUID, request: Request) -> dict[str, Any]:
    bot = await _bot_or_404(request, bot_id)
    return _bot_view(bot, run_status=await _run_status(_uow(request), bot.last_run_id))


@router.patch("/{bot_id}")
async def update_bot(bot_id: UUID, body: UpdateBody, request: Request) -> dict[str, Any]:
    """Profile fields are a plain update. The brief and its lock go through
    `set_brief`, so a person's edit is a revision like any bot's."""
    bot = await _bot_or_404(request, bot_id)
    manager = _manager(request)
    # A pick is checked before anything is saved, so a rejected one changes nothing.
    pick = (
        await _check_pick(request, bot, body)
        if body.model_fields_set & {"model_id", "effort"}
        else None
    )
    fields = body.model_dump(
        exclude_none=True,
        exclude={
            "brief",
            "brief_locked",
            "brief_reason",
            "visibility",
            "model_id",
            "effort",
            "role",
        },
    )
    bot = await manager.update(bot_id, fields)
    if body.role is not None:
        if bot.project_id is None or level_of(bot) == "main":
            raise HTTPException(status_code=422, detail="only an agent in a project has a role")
        async with _uow(request).transaction() as uow:
            await uow.bots.set_role(bot.id, body.role)
        bot = await manager.get(bot.id)
    if pick is not None:
        await manager.set_model(bot, *pick)
        bot = await manager.get(bot.id)
    if body.visibility is not None:
        was = bot.visibility
        try:
            bot = await manager.share(bot_id, body.visibility)
        except ValueError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
        if was != bot.visibility:
            action = "bot.shared" if bot.visibility == "team" else "bot.unshared"
            await audit(request, action, bot.name, {"bot_id": str(bot.id)})
    if body.brief is not None or body.brief_locked is not None:
        bot = await manager.set_brief(
            bot_id,
            body.brief if body.brief is not None else BotBrief.model_validate(bot.brief or {}),
            reason=body.brief_reason,
            locked=body.brief_locked,
        )
    return _bot_view(bot, run_status=await _run_status(_uow(request), bot.last_run_id))


async def _check_pick(
    request: Request, bot: BotRow, body: UpdateBody
) -> tuple[UUID | None, str | None]:
    """Validate a model pick against the organization's catalog: the model and effort to
    set. An effort sent alone applies to the model already picked; a new model sent
    alone starts at its default effort."""
    model_id = body.model_id if "model_id" in body.model_fields_set else bot.model_id
    effort: str | None
    if "effort" in body.model_fields_set:
        effort = body.effort
    else:
        effort = bot.effort if model_id == bot.model_id else None
    if model_id is None:
        effort = None
    else:
        async with _uow(request)() as uow:
            model = await uow.models.get(model_id)
        if model is None or model.organization_id != bot.organization_id or not model.enabled:
            raise HTTPException(status_code=422, detail=f"no model {model_id} to pick")
        if effort is not None and effort not in model.efforts:
            raise HTTPException(
                status_code=422,
                detail=f"{model.name} runs at {', '.join(model.efforts)}, not {effort}",
            )
    return model_id, effort


# --- brief ----------------------------------------------------------------------------


@router.get("/{bot_id}/brief/revisions")
async def brief_revisions(bot_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    async with _uow(request)() as uow:
        rows = await uow.bots.brief_revisions(bot_id)
    return {"revisions": [_revision_view(r) for r in rows]}


@router.post("/{bot_id}/brief/revisions/{rev}/restore")
async def restore_brief(bot_id: UUID, rev: int, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    try:
        bot = await _manager(request).restore_brief(bot_id, rev)
    except LookupError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    return _bot_view(bot)


# --- memory ---------------------------------------------------------------------------


@router.get("/{bot_id}/memories")
async def memories(bot_id: UUID, request: Request, history: bool = False) -> dict[str, Any]:
    """What the bot knows now; `history` adds the facts newer ones replaced (migration
    071), each saying when it stopped being true."""
    await _bot_or_404(request, bot_id)
    async with _uow(request)() as uow:
        rows = await uow.bots.memories(bot_id)
    if not history:
        rows = [m for m in rows if m.invalid_at is None]
    rows.sort(key=lambda m: (not m.pinned, -m.created_at.timestamp()))
    return {"memories": [_memory_view(m) for m in rows]}


@router.post("/{bot_id}/memories", status_code=status.HTTP_201_CREATED)
async def add_memory(bot_id: UUID, body: MemoryBody, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    memory_id = await _manager(request).add_memory(bot_id, **body.model_dump())
    return {"id": str(memory_id)}


@router.patch("/{bot_id}/memories/{memory_id}")
async def edit_memory(
    bot_id: UUID, memory_id: UUID, body: MemoryPatch, request: Request
) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    try:
        await _manager(request).edit_memory(bot_id, memory_id, body.model_dump(exclude_none=True))
    except MemoryNotFoundError as exc:
        raise HTTPException(status_code=404, detail=f"no memory {memory_id}") from exc
    return {"id": str(memory_id)}


@router.delete("/{bot_id}/memories/{memory_id}")
async def delete_memory(bot_id: UUID, memory_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    try:
        await _manager(request).delete_memory(bot_id, memory_id)
    except MemoryNotFoundError as exc:
        raise HTTPException(status_code=404, detail=f"no memory {memory_id}") from exc
    return {"deleted": str(memory_id)}


@router.delete("/{bot_id}/memories")
async def clear_memories(bot_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    return {"deleted": await _manager(request).clear_memories(bot_id)}


@router.post("/{bot_id}/duplicate", status_code=status.HTTP_201_CREATED)
async def duplicate_bot(bot_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    await agent_slot(request, await _organization(request))
    member = await current_member(request)
    with http_errors():
        bot = await _manager(request).duplicate(
            bot_id, owner_member_id=member.id if member else None
        )
    await audit(request, "bot.created", bot.name, {"bot_id": str(bot.id), "copy_of": str(bot_id)})
    return _bot_view(bot)


@router.delete("/{bot_id}")
async def delete_bot(
    bot_id: UUID, request: Request, with_helpers: bool = Query(default=False)
) -> dict[str, Any]:
    """Delete a bot. `with_helpers=true` deletes every helper under it too; the default
    keeps them and moves its direct helpers up a level. The UI asks which."""
    bot = await _bot_or_404(request, bot_id)
    deleted = await _manager(request).delete(bot_id, with_helpers=with_helpers)
    for victim in deleted:
        await _computer_call(request, "DELETE", f"/screens/{victim}", quiet=True)
    await audit(request, "bot.deleted", bot.name, {"bot_id": str(bot_id), "bots": len(deleted)})
    return {"deleted": [str(d) for d in deleted]}


@router.post("/{bot_id}/read")
async def mark_read(bot_id: UUID, body: ReadBody, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    await _manager(request).mark_read(bot_id, body.unread)
    return {"id": str(bot_id), "unread": body.unread}


@router.post("/{bot_id}/stop")
async def stop_bot(bot_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    await _manager(request).stop(bot_id)
    return {"id": str(bot_id), "stop_requested": True}


# --- conversation ---------------------------------------------------------------------


@router.get("/{bot_id}/messages")
async def messages(
    bot_id: UUID,
    request: Request,
    after: int = Query(default=0, ge=0),
    conversation: UUID | None = None,
) -> dict[str, Any]:
    """One conversation's messages after `after` — the person's current chat unless
    `conversation` names another of the bot's (migration 067). `working` is whether the
    bot's turn is working in *this* conversation.

    `pending` and `credential_requests` are the cards live in this conversation, as
    before. `cards` is every card the bot is waiting on, in any of its conversations,
    each with where it is and a line saying whose work it is for — so an approval asked
    for while working for another agent can be answered from the person's own chat
    (D2). `queued` is the person's messages waiting behind a turn for another agent,
    and `working_for` that agent, for the composer's banner (§4.3)."""
    bot = await _bot_or_404(request, bot_id)
    async with _uow(request).transaction() as uow:
        shown = conversation or await uow.bots.current_chat(bot_id)
        rows = await uow.bots.messages(bot_id, after_seq=after, conversation_id=shown)
        pending = await uow.bots.live_pending(bot_id)
        asking = await uow.vault.live_requests(bot_id)
        reactions = await uow.groups.reactions([m.id for m in rows])
        row = await uow.bots.get(bot_id)
        where = await uow.bots.run_conversations(
            [p.run_id for p in pending if p.run_id is not None]
            + [r.run_id for r in asking if r.run_id is not None]
        )
        cards = [
            await _card(uow, bot, "approval", p.id, p.run_id, where, shown, p.created_at)
            for p in pending
        ] + [
            await _card(uow, bot, "credentials", r.id, r.run_id, where, shown, r.created_at)
            for r in asking
        ]
        queued = await uow.groups.person_messages_waiting(bot_id)
        working_for = await _working_for_name(uow, row)
    here = row is not None and row.working_conversation_id in (None, shown)
    run_status = await _run_status(_uow(request), bot.last_run_id)
    in_this = {c["id"] for c in cards if c["here"]}
    return {
        "conversation_id": str(shown),
        "messages": [{**_message_view(m), "reactions": reactions.get(m.id, [])} for m in rows],
        "pending": [str(p.id) for p in pending if str(p.id) in in_this or here],
        "credential_requests": [str(r.id) for r in asking if str(r.id) in in_this or here],
        "cards": cards,
        "queued": [str(w.message_id) for w in queued if w.message_id],
        "working_for": working_for if _working(run_status) else None,
        "working": _working(run_status) and here,
        "run_status": run_status,
    }


async def _card(
    uow: Any,
    bot: BotRow,
    kind: str,
    card_id: uuid.UUID,
    run_id: uuid.UUID | None,
    where: dict[uuid.UUID, uuid.UUID],
    shown: uuid.UUID,
    created_at: Any,
) -> dict[str, Any]:
    conversation = where.get(run_id) if run_id else None
    origin = None
    if conversation is not None and conversation != shown:
        thread = await uow.bots.get_conversation(conversation)
        if thread is not None and thread.kind == "peer" and thread.peer_name:
            origin = f"From {bot.name}'s work for {thread.peer_name}"
        else:
            origin = f"From another chat with {bot.name}"
    return {
        "id": str(card_id),
        "kind": kind,
        "conversation_id": str(conversation) if conversation else None,
        "here": conversation is None or conversation == shown,
        "origin": origin,
        "created_at": created_at.isoformat(),
    }


async def _working_for_name(uow: Any, row: BotRow | None) -> str | None:
    """The agent whose request the bot's current turn is on, if it is one."""
    if row is None or row.last_run_id is None:
        return None
    link = await uow.bots.run_link(row.last_run_id)
    if link is None or link.request_id is None:
        return None
    found = await uow.requests.get(link.request_id)
    asker = await uow.bots.get(found.from_bot_id) if found and found.from_bot_id else None
    return asker.name if asker is not None else None


def _conversation_view(c: ConversationRow, current: uuid.UUID | None) -> dict[str, Any]:
    peer_title = f"With {c.peer_name}" if c.peer_name else "Agents"
    return {
        "id": str(c.id),
        "kind": c.kind,
        "title": c.title or (peer_title if c.kind == "peer" else "New chat"),
        "peer_bot_id": str(c.peer_bot_id) if c.peer_bot_id else None,
        "peer_name": c.peer_name or None,
        "messages": c.messages,
        "last": c.last[:200],
        "current": c.id == current,
        "created_at": c.created_at.isoformat(),
        "updated_at": c.updated_at.isoformat(),
    }


@router.get("/{bot_id}/conversations")
async def conversations(bot_id: UUID, request: Request) -> dict[str, Any]:
    """The bot's history: its chats with its person, the latest first — and apart from
    them its threads with other agents (`peers`, migration 083), one per agent.

    `inner` is the newest thread, kept for one release so phone builds that know only
    the single "Between agents" conversation still open something."""
    await _bot_or_404(request, bot_id)
    async with _uow(request).transaction() as uow:
        current = await uow.bots.current_chat(bot_id)
        found = await uow.bots.conversations(bot_id)
    peers = [c for c in found if c.kind == "peer" and c.messages]
    return {
        "current": str(current),
        "conversations": [
            _conversation_view(c, current)
            for c in found
            if c.kind == "chat" and (c.messages or c.id == current)
        ],
        "peers": [_conversation_view(c, current) for c in peers],
        "inner": _conversation_view(peers[0], current) if peers else None,
    }


@router.post("/{bot_id}/conversations", status_code=status.HTTP_201_CREATED)
async def new_conversation(bot_id: UUID, request: Request) -> dict[str, Any]:
    """New chat: an empty conversation, now the person's current one. A turn still
    running finishes in the chat it started in."""
    await _bot_or_404(request, bot_id)
    async with _uow(request).transaction() as uow:
        current = await uow.bots.current_chat(bot_id)
        found = {c.id: c for c in await uow.bots.conversations(bot_id)}
        # An empty current chat is already new: it is reused, not piled up.
        if current in found and found[current].messages == 0:
            made = current
        else:
            made = await uow.bots.new_conversation(bot_id)
    return {"id": str(made), "current": True}


@router.post("/{bot_id}/conversations/{conversation_id}/open")
async def open_conversation(
    bot_id: UUID, conversation_id: UUID, request: Request
) -> dict[str, Any]:
    """Go back to an earlier chat: it is the current one again, and the next message
    continues it."""
    await _bot_or_404(request, bot_id)
    async with _uow(request).transaction() as uow:
        if not await uow.bots.open_conversation(bot_id, conversation_id):
            raise HTTPException(status_code=404, detail=f"no chat {conversation_id}")
    return {"id": str(conversation_id), "current": True}


async def _busy_chat(request: Request, row: BotRow | None) -> UUID | None:
    """The chat the bot's turn is working in right now, if a turn is running. `row` is
    the bot read under its lock (`bots.lock`), so a turn can't start in between."""
    if row is None or not _working(await _run_status(_uow(request), row.last_run_id)):
        return None
    return row.working_conversation_id or row.conversation_id


@router.delete("/{bot_id}/conversations/{conversation_id}")
async def delete_conversation(
    bot_id: UUID, conversation_id: UUID, request: Request
) -> dict[str, Any]:
    """Delete one chat with the bot, and everything said in it. Not while the bot is
    still working in it: stop it first. What the bot learned from the chat (its memories)
    stays; those are deleted on their own."""
    bot = await _bot_or_404(request, bot_id)
    async with _uow(request).transaction() as uow:
        # The bot's row locked: a turn starting now waits until the chat is gone, and
        # then starts a new one, rather than writing into a chat being deleted.
        if await _busy_chat(request, await uow.bots.lock(bot_id)) == conversation_id:
            raise HTTPException(
                status_code=409, detail=f"{bot.name} is still working in this chat. Stop it first."
            )
        if not await uow.bots.delete_chat(bot_id, conversation_id):
            raise HTTPException(status_code=404, detail=f"no chat {conversation_id}")
    await audit(
        request, "bot.chat_deleted", bot.name, {"bot_id": str(bot_id), "chat": str(conversation_id)}
    )
    return {"deleted": str(conversation_id)}


@router.delete("/{bot_id}/conversations")
async def delete_conversations(bot_id: UUID, request: Request) -> dict[str, Any]:
    """Delete every chat with the bot: the whole history. A chat the bot is still working
    in is kept, and said so (`kept`); the next message starts a new chat."""
    bot = await _bot_or_404(request, bot_id)
    deleted = 0
    async with _uow(request).transaction() as uow:
        busy = await _busy_chat(request, await uow.bots.lock(bot_id))
        for chat in await uow.bots.conversations(bot_id):
            if (
                chat.kind == "chat"
                and chat.id != busy
                and await uow.bots.delete_chat(bot_id, chat.id)
            ):
                deleted += 1
    await audit(request, "bot.history_deleted", bot.name, {"bot_id": str(bot_id), "chats": deleted})
    return {"deleted": deleted, "kept": str(busy) if busy else None}


@router.post("/{bot_id}/messages", status_code=status.HTTP_202_ACCEPTED)
async def send(bot_id: UUID, body: MessageBody, request: Request) -> dict[str, Any]:
    bot = await _bot_or_404(request, bot_id)
    # Where the person is, so "10 tomorrow" is their 10 (`api.where`).
    from runtime.api.where import remember_zone

    await remember_zone(request)
    attached: list[dict[str, Any]] = []
    for file_id in body.attachments:
        found = await _drive(request).get(team_of(bot), file_id)
        if found is None or found.deleted_at is not None:
            raise HTTPException(status_code=422, detail=f"no file {file_id} in this team's drive")
        attached.append(
            {
                "id": str(found.id),
                "path": found.path,
                "name": name_of(found.path),
                "media_type": found.media_type,
                "bytes": found.bytes,
                "kind": kind_of(found.media_type) if found.is_binary else "text",
                "chars": found.chars,
            }
        )
    payload: dict[str, Any] = {}
    run_input: dict[str, Any] = {}
    if attached:
        payload["attachments"] = attached
    if body.voice:
        payload["voice"] = True
        run_input["voice"] = True
    member = await current_member(request)
    if member is not None:
        # Who said it: shown on a team bot's messages, and whose devices hear the answer.
        payload["from"] = {"member_id": str(member.id), "name": member.shown}
        run_input["member_id"] = str(member.id)
    with http_errors():
        sent = await _manager(request).send(
            bot_id,
            body.text.strip(),
            reply_to=body.reply_to,
            payload=payload or None,
            run_input=run_input or None,
        )
    return {
        "message_id": str(sent.message_id),
        "run_id": str(sent.run_id) if sent.run_id else None,
        "admitted": sent.admitted,
        "refusal_reason": sent.refusal_reason,
        # Joined the turn already working on the person's last message (`run_id`).
        "steered": sent.steered,
        # Waiting for a turn the bot is doing for another agent (`POST .../interrupt`).
        "queued": sent.queued,
    }


class ResumeBody(BaseModel):
    message_id: UUID


@router.post("/{bot_id}/resume", status_code=status.HTTP_202_ACCEPTED)
async def resume(bot_id: UUID, body: ResumeBody, request: Request) -> dict[str, Any]:
    """Continue / Retry on a message that ended a turn (F1)."""
    await _bot_or_404(request, bot_id)
    try:
        sent = await _manager(request).resume(bot_id, body.message_id)
    except PendingNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    return {
        "message_id": str(sent.message_id),
        "run_id": str(sent.run_id) if sent.run_id else None,
        "admitted": sent.admitted,
        "queued": sent.queued,
    }


@router.get("/{bot_id}/checks")
async def checks(bot_id: UUID, request: Request) -> dict[str, Any]:
    """The check-ins the bot set itself (`check_back`) that are still to come (B4)."""
    await _bot_or_404(request, bot_id)
    found = await _manager(request).checks(bot_id)
    return {
        "checks": [
            {
                "id": str(w.id),
                "due_at": w.due_at.isoformat() if w.due_at else None,
                "task": w.task,
                "count": w.hops,
                "created_at": w.created_at.isoformat(),
            }
            for w in found
        ]
    }


@router.delete("/{bot_id}/checks/{wake_id}")
async def cancel_check(bot_id: UUID, wake_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    if not await _manager(request).cancel_check(bot_id, wake_id):
        raise HTTPException(status_code=404, detail=f"no check-in {wake_id}")
    return {"cancelled": str(wake_id)}


@router.post("/{bot_id}/interrupt", status_code=status.HTTP_202_ACCEPTED)
async def interrupt(bot_id: UUID, request: Request) -> dict[str, Any]:
    """ "Stop it and answer me": the turn the bot is doing for another agent is
    superseded — that agent's request is put back in the queue, not lost — and the
    person's waiting message starts now."""
    await _bot_or_404(request, bot_id)
    sent = await _manager(request).interrupt(bot_id)
    if sent is None:
        raise HTTPException(status_code=409, detail="nothing of yours is waiting")
    return {"run_id": str(sent.run_id) if sent.run_id else None, "admitted": sent.admitted}


class VoiceCallBody(BaseModel):
    seconds: int = Field(ge=0, le=6 * 3600)
    turns: int = Field(ge=0, le=1_000)


@router.post("/{bot_id}/voice-calls", status_code=status.HTTP_201_CREATED)
async def voice_call(bot_id: UUID, body: VoiceCallBody, request: Request) -> dict[str, Any]:
    """A voice chat ended: leave a card in the conversation saying it happened. The
    call's words are already there — every turn was a message — so this is the frame."""
    bot = await _bot_or_404(request, bot_id)
    minutes, seconds = divmod(body.seconds, 60)
    length = f"{minutes} min {seconds:02d} s" if minutes else f"{seconds} s"
    message_id = uuid.uuid4()
    async with _uow(request).transaction() as uow:
        await uow.bots.add_message(
            message_id,
            bot.id,
            role="system",
            content=f"Voice chat · {length} · {body.turns} turn{'s' if body.turns != 1 else ''}",
            payload={"voice_call": {"seconds": body.seconds, "turns": body.turns}},
        )
    return {"message_id": str(message_id)}


@router.post("/{bot_id}/pending/{pending_id}", status_code=status.HTTP_202_ACCEPTED)
async def decide(
    bot_id: UUID, pending_id: UUID, body: DecisionBody, request: Request
) -> dict[str, Any]:
    bot = await _bot_or_404(request, bot_id)
    if body.decision == "always" and not can_edit(await current_member(request), bot):
        # "Always" writes an allow rule — a change to what the bot is, for everyone who
        # uses it.
        raise HTTPException(
            status_code=403,
            detail=f"{bot.name} is shared with you: allow it once, or ask its owner to add a rule",
        )
    try:
        with http_errors():
            sent = await _manager(request).decide(bot_id, pending_id, body.decision)
    except PendingNotFoundError as exc:
        raise HTTPException(status_code=409, detail=f"nothing pending: {exc}") from exc
    return {
        "run_id": str(sent.run_id) if sent.run_id else None,
        "admitted": sent.admitted,
        "refusal_reason": sent.refusal_reason,
    }


# --- sign-in details -------------------------------------------------------------------


@router.post("/{bot_id}/credentials/{request_id}", status_code=status.HTTP_202_ACCEPTED)
async def answer_credentials(
    bot_id: UUID, request_id: UUID, body: CredentialsBody, request: Request
) -> dict[str, Any]:
    """Answer a credential card: typed values (sealed into the vault, and saved for
    next time when `save`), or a saved login picked from the card."""
    await _bot_or_404(request, bot_id)
    manager = _manager(request)
    try:
        with http_errors():
            if body.use_entry_id is not None:
                sent = await manager.use_saved_login(bot_id, request_id, body.use_entry_id)
            else:
                values = {k: v.get_secret_value() for k, v in body.values.items()}
                try:
                    sent = await manager.submit_credentials(
                        bot_id, request_id, values, save=body.save, vault=_vault(request)
                    )
                finally:
                    values.clear()
    except CredentialRequestNotFoundError as exc:
        raise HTTPException(status_code=409, detail=f"no longer waiting: {exc}") from exc
    except CredentialInputError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    return {
        "run_id": str(sent.run_id) if sent.run_id else None,
        "admitted": sent.admitted,
        "refusal_reason": sent.refusal_reason,
    }


@router.post("/{bot_id}/credentials/{request_id}/cancel", status_code=status.HTTP_202_ACCEPTED)
async def cancel_credentials(bot_id: UUID, request_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    try:
        with http_errors():
            sent = await _manager(request).cancel_credentials(bot_id, request_id)
    except CredentialRequestNotFoundError as exc:
        raise HTTPException(status_code=409, detail=f"no longer waiting: {exc}") from exc
    return {
        "run_id": str(sent.run_id) if sent.run_id else None,
        "admitted": sent.admitted,
        "refusal_reason": sent.refusal_reason,
    }


async def _vault_profile(request: Request, bot_id: UUID | None, *, editing: bool) -> str:
    """Whose saved logins: a bot's profile (`?bot_id=`, someone who can see it; changing
    a team bot's needs its owner or an admin), else the caller's own."""
    member = await current_member(request)
    if bot_id is not None:
        bot = await _bot_or_404(request, bot_id)
        if editing and not can_edit(member, bot):
            raise HTTPException(
                status_code=403, detail=f"only {bot.name}'s owner or an admin can change these"
            )
        return computer_profile(bot)
    if member is not None:
        return f"m-{member.id.hex}"
    return ownerless_profile(await _organization(request))


async def _own_entry(request: Request, entry_id: UUID, profile: str) -> None:
    org = await _organization(request)
    async with _uow(request)() as uow:
        row = await uow.vault.get_entry(entry_id)
    if row is None or row.organization_id != org or row.profile != profile:
        raise HTTPException(status_code=404, detail=f"no saved login {entry_id}")


@vault_router.get("")
async def saved_logins(request: Request, bot_id: UUID | None = None) -> dict[str, Any]:
    org = await _organization(request)
    profile = await _vault_profile(request, bot_id, editing=False)
    async with _uow(request)() as uow:
        rows = await uow.vault.saved(org, profile)
    return {"entries": [_entry_view(e) for e in rows]}


@vault_router.patch("/{entry_id}")
async def edit_saved_login(
    entry_id: UUID, body: VaultPatch, request: Request, bot_id: UUID | None = None
) -> dict[str, Any]:
    org = await _organization(request)
    await _own_entry(request, entry_id, await _vault_profile(request, bot_id, editing=True))
    async with _uow(request).transaction() as uow:
        found = await uow.vault.set_auto_use(org, entry_id, body.auto_use)
    if not found:
        raise HTTPException(status_code=404, detail=f"no saved login {entry_id}")
    return {"id": str(entry_id), "auto_use": body.auto_use}


@vault_router.delete("/{entry_id}")
async def delete_saved_login(
    entry_id: UUID, request: Request, bot_id: UUID | None = None
) -> dict[str, Any]:
    org = await _organization(request)
    await _own_entry(request, entry_id, await _vault_profile(request, bot_id, editing=True))
    async with _uow(request).transaction() as uow:
        found = await uow.vault.delete_entry(org, entry_id)
    if not found:
        raise HTTPException(status_code=404, detail=f"no saved login {entry_id}")
    return {"deleted": str(entry_id)}


# --- team files -----------------------------------------------------------------------


def _file_error(exc: FileError) -> HTTPException:
    if isinstance(exc, NoSuchFileError):
        return HTTPException(status_code=404, detail=str(exc))
    if isinstance(exc, StaleFileError):
        return HTTPException(
            status_code=409,
            detail="This file changed since you opened it — reload it to see the newer "
            "version before saving.",
        )
    if isinstance(exc, FileTakenError | FileLockedError):
        return HTTPException(status_code=409, detail=str(exc))
    return HTTPException(status_code=422, detail=str(exc))


async def _team(request: Request, bot_id: UUID) -> Team:
    return team_of(await _bot_or_404(request, bot_id))


def _changed(change: Change) -> dict[str, Any]:
    return {"file": _file_view(change.file, content=True), "op": change.op}


@router.get("/{bot_id}/files")
async def team_files(
    bot_id: UUID, request: Request, q: str | None = Query(default=None, max_length=200)
) -> dict[str, Any]:
    """The drive of `bot_id`'s team: every live file (no content), the trash, and who
    is on the team. With `q`, the files matching it, best first, with a snippet."""
    bot = await _bot_or_404(request, bot_id)
    team = team_of(bot)
    drive = _drive(request)
    async with _uow(request)() as uow:
        members = await uow.bots.team(bot.team_id)
    out: dict[str, Any] = {
        "team": {
            "id": str(bot.team_id),
            "members": [
                {
                    "id": str(m.id),
                    "name": m.name,
                    "label": m.label,
                    "parent_bot_id": str(m.parent_bot_id) if m.parent_bot_id else None,
                }
                for m in members
            ],
        },
        "files": [_file_view(f) for f in await drive.listing(team)],
        "trash": [_file_view(f) for f in await drive.trash(team)],
    }
    if q and q.strip():
        out["matches"] = [
            {**_file_view(f), "snippet": text} for f, text in await drive.search(team, q)
        ]
    return out


@router.post("/{bot_id}/files", status_code=status.HTTP_201_CREATED)
async def create_file(bot_id: UUID, body: FileCreateBody, request: Request) -> dict[str, Any]:
    team = await _team(request, bot_id)
    try:
        change = await _drive(request).create(team, body.path, body.content, editor=PERSON)
    except FileError as exc:
        raise _file_error(exc) from exc
    return _changed(change)


@router.get("/{bot_id}/files/{file_id}")
async def get_file(bot_id: UUID, file_id: UUID, request: Request) -> dict[str, Any]:
    team = await _team(request, bot_id)
    found = await _drive(request).get(team, file_id)
    if found is None:
        raise HTTPException(status_code=404, detail=f"no file {file_id}")
    return _file_view(found, content=True)


@router.patch("/{bot_id}/files/{file_id}")
async def update_file(
    bot_id: UUID, file_id: UUID, body: FilePatch, request: Request
) -> dict[str, Any]:
    team = await _team(request, bot_id)
    drive = _drive(request)
    try:
        if body.locked is not None and body.content is None and body.path is None:
            return {"file": _file_view(await drive.set_locked(team, file_id, body.locked))}
        change = await drive.update(
            team,
            file_id,
            editor=PERSON,
            content=body.content,
            path=body.path,
            base_version=body.base_version,
        )
    except FileError as exc:
        raise _file_error(exc) from exc
    return _changed(change)


@router.delete("/{bot_id}/files/{file_id}")
async def delete_file(
    bot_id: UUID,
    file_id: UUID,
    request: Request,
    base_version: int | None = Query(default=None, ge=1),
) -> dict[str, Any]:
    team = await _team(request, bot_id)
    try:
        change = await _drive(request).remove(
            team, file_id, editor=PERSON, base_version=base_version
        )
    except FileError as exc:
        raise _file_error(exc) from exc
    return _changed(change)


@router.get("/{bot_id}/files/{file_id}/revisions")
async def file_revisions(bot_id: UUID, file_id: UUID, request: Request) -> dict[str, Any]:
    team = await _team(request, bot_id)
    try:
        rows = await _drive(request).revisions(team, file_id)
    except FileError as exc:
        raise _file_error(exc) from exc
    return {"revisions": [_file_revision_view(r) for r in rows]}


@router.post("/{bot_id}/files/{file_id}/restore")
async def restore_file(
    bot_id: UUID, file_id: UUID, body: FileRestoreBody, request: Request
) -> dict[str, Any]:
    """Out of the trash, or back to an earlier revision — as a new revision."""
    team = await _team(request, bot_id)
    try:
        change = await _drive(request).restore(team, file_id, editor=PERSON, version=body.version)
    except FileError as exc:
        raise _file_error(exc) from exc
    return _changed(change)


# --- rules ----------------------------------------------------------------------------


@router.get("/{bot_id}/rules")
async def rules(bot_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    async with _uow(request)() as uow:
        rows = await uow.bots.rules(bot_id)
    return {
        "rules": [
            {
                "id": str(r.id),
                "action_type": r.action_type,
                "host": r.host,
                "decision": r.decision,
                "created_at": r.created_at.isoformat(),
            }
            for r in rows
        ]
    }


@router.post("/{bot_id}/rules", status_code=status.HTTP_201_CREATED)
async def put_rule(bot_id: UUID, body: RuleBody, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    async with _uow(request).transaction() as uow:
        rule_id = await uow.bots.put_rule(
            bot_id, body.action_type, body.host.strip().lower(), body.decision
        )
    return {"id": str(rule_id)}


@router.delete("/{bot_id}/rules/{rule_id}")
async def delete_rule(bot_id: UUID, rule_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    async with _uow(request).transaction() as uow:
        await uow.bots.delete_rule(bot_id, rule_id)
    return {"deleted": str(rule_id)}


# --- the computer ---------------------------------------------------------------------


async def _computer_of(
    request: Request, *, start: bool = True, owner: str | None = None
) -> Computer | None:
    """The computer a request is about (`runtime.gateway.computers`). With `owner` (a
    bot's, `domain.members.computer_owner`), the computer that bot works on — its
    owner's, or its team's when shared; `""` is the organization's own. Without, the
    person's own computer (`own_computer`), or the organization's when there are no
    members. Each person has their own: nobody reaches another's through here."""
    try:
        machines = computers(_settings(request))
        org = await _organization(request)
        if owner is None:
            member = await current_member(request)
            owner = own_computer(member) if member is not None else str(org)
        owner = owner or str(org)
        return await (machines.get(owner) if start else machines.find(owner))
    except ComputerUnavailableError as exc:
        if not start:
            return None
        raise HTTPException(status_code=503, detail=f"the computer: {exc}") from exc


async def _computer_call(
    request: Request,
    method: str,
    path: str,
    *,
    json: dict[str, Any] | None = None,
    quiet: bool = False,
    timeout_s: float = 30.0,
    profile: str | None = None,
    owner: str | None = None,
) -> httpx.Response | None:
    """`profile` is the bot's browser profile (`domain.members.computer_profile`), for a
    call about a screen or a workspace, and `owner` whose computer that profile is on
    (`computer_owner`) — a project's profile is on its owner's. Such a call also carries
    the organization's network policy (`X-Allow-Hosts`), so a person driving a screen
    is held to it too. Without `owner`, the person's own computer. Started if it is
    stopped — unless `quiet`, which asks only a running one."""
    if profile is not None and owner is None:
        if profile.startswith("p-"):
            raise ValueError("a project's profile needs its owner's computer named")
        owner = profile
    computer = await _computer_of(request, start=not quiet, owner=owner)
    if computer is None:
        return None
    base = computer.url
    params = {"profile": profile} if profile is not None else None
    headers: dict[str, str] = {}
    if profile is not None:
        async with _uow(request)() as uow:
            policy = await uow.policies.get(await _organization(request))
        headers["x-allow-hosts"] = (
            "*" if policy.network == "open" else ",".join(policy.allowed_hosts)
        )
    try:
        async with computer.client(timeout=timeout_s) as client:
            return await client.request(
                method, f"{base}{path}", json=json, params=params, headers=headers
            )
    except httpx.TransportError as exc:
        if quiet:
            return None
        raise HTTPException(status_code=503, detail="the computer is not reachable") from exc


def _relay(response: httpx.Response | None) -> dict[str, Any]:
    if response is None:
        raise HTTPException(status_code=503, detail="the computer is not reachable")
    try:
        body = response.json()
    except ValueError:
        body = {"detail": response.text[:300]}
    if response.status_code >= 400:
        raise HTTPException(status_code=response.status_code, detail=body.get("detail", body))
    return dict(body)


@router.get("/{bot_id}/screenshots/{screenshot_id}")
async def saved_screenshot(bot_id: UUID, screenshot_id: UUID, request: Request) -> Response:
    """A picture the bot's run kept for the chat (masked, like everything a bot sees).

    Not the live screen — that is `/computer/screenshot`. This one never changes, so it
    may be cached; it is scoped to the bot, so an id from another bot's chat is a 404.
    """
    await _bot_or_404(request, bot_id)
    async with _uow(request)() as uow:
        shot = await uow.screenshots.get(bot_id, screenshot_id)
    if shot is None:
        raise HTTPException(status_code=404, detail="that screenshot is no longer kept")
    return Response(
        content=shot.data,
        media_type=shot.media_type,
        headers={"Cache-Control": "private, max-age=604800, immutable"},
    )


@router.get("/{bot_id}/computer/screenshot")
async def screenshot(bot_id: UUID, request: Request, quality: int = 60) -> Response:
    bot = await _bot_or_404(request, bot_id)
    response = await _computer_call(
        request,
        "GET",
        f"/screens/{bot_id}/screenshot?quality={quality}",
        profile=computer_profile(bot),
        owner=computer_owner(bot),
    )
    if response is None or response.status_code >= 400:
        raise HTTPException(status_code=503, detail="no screenshot available")
    return Response(
        content=response.content,
        media_type="image/jpeg",
        headers={
            "Cache-Control": "no-store",
            "X-Controller": response.headers.get("x-controller", "bot"),
            "X-Url": response.headers.get("x-url", ""),
        },
    )


@router.get("/{bot_id}/computer/stream")
async def stream(bot_id: UUID, request: Request) -> StreamingResponse:
    """The live screen, relayed as the computer sends it (an MJPEG stream). Ends when
    the watcher goes away or the computer's screen closes."""
    bot = await _bot_or_404(request, bot_id)
    computer = await _computer_of(request, owner=computer_owner(bot))
    if computer is None:
        raise HTTPException(status_code=503, detail="the computer is not reachable")
    base = computer.url
    # No read timeout to speak of: a still page sends a frame only every few seconds.
    client = computer.client(timeout=httpx.Timeout(10.0, read=30.0))
    try:
        upstream = await client.send(
            client.build_request(
                "GET",
                f"{base}/screens/{bot_id}/stream",
                params={"profile": computer_profile(bot)},
            ),
            stream=True,
        )
    except httpx.TransportError as exc:
        await client.aclose()
        raise HTTPException(status_code=503, detail="the computer is not reachable") from exc
    if upstream.status_code >= 400:
        await upstream.aclose()
        await client.aclose()
        raise HTTPException(status_code=503, detail="no live view available")

    async def relay() -> AsyncIterator[bytes]:
        try:
            async for chunk in upstream.aiter_raw():
                yield chunk
        except httpx.TransportError:
            return
        finally:
            await upstream.aclose()
            await client.aclose()

    return StreamingResponse(
        relay(),
        media_type=upstream.headers.get("content-type", "multipart/x-mixed-replace"),
        headers={"Cache-Control": "no-store"},
    )


DRAFT_POLL_S = 0.1
DRAFT_KEEPALIVE_S = 15.0
DRAFT_MAX_S = 15 * 60
"""One stream's longest life; the page opens another when the bot is still working."""


@router.get("/{bot_id}/draft")
async def draft(bot_id: UUID, request: Request) -> StreamingResponse:
    """The reply the bot is writing, as it grows (`events.drafts`) — server-sent events,
    one `data:` line each time it changes: `{run_id, step, kind, text}`, or `{"text": ""}`
    when there is none (the message has landed, or the bot moved on). Read from Redis a
    few times a second; with Redis gone it says nothing and the reply simply appears."""
    await _bot_or_404(request, bot_id)
    drafts = Drafts(request.app.state.streams.client, _settings(request).stream_prefix)

    async def events() -> AsyncIterator[str]:
        shown: tuple[Any, ...] | None = None
        started = quiet = time.monotonic()
        yield ": open\n\n"
        while time.monotonic() - started < DRAFT_MAX_S:
            if await request.is_disconnected():
                return
            found = await drafts.get(bot_id)
            key = (found.get("run_id"), found.get("step"), found.get("text")) if found else None
            if key != shown:
                shown, quiet = key, time.monotonic()
                body = found or {"text": ""}
                yield f"data: {json.dumps({k: body.get(k) for k in DRAFT_FIELDS})}\n\n"
            elif time.monotonic() - quiet > DRAFT_KEEPALIVE_S:
                quiet = time.monotonic()
                yield ": keep-alive\n\n"
            await asyncio.sleep(DRAFT_POLL_S)

    return StreamingResponse(
        events(),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


DRAFT_FIELDS = ("run_id", "step", "kind", "text")


@router.post("/{bot_id}/computer/control")
async def control(bot_id: UUID, body: ControlBody, request: Request) -> dict[str, Any]:
    bot = await _bot_or_404(request, bot_id)
    result = _relay(
        await _computer_call(
            request,
            "POST",
            f"/screens/{bot_id}/control",
            json={"controller": body.controller},
            profile=computer_profile(bot),
            owner=computer_owner(bot),
        )
    )
    async with _uow(request).transaction() as uow:
        await uow.bots.add_message(
            uuid.uuid4(),
            bot.id,
            role="system",
            content=(
                "You took control of the screen."
                if body.controller == "human"
                else "You handed the screen back."
            ),
            payload={"controller": body.controller},
        )
    return result


@router.post("/{bot_id}/computer/front")
async def front(bot_id: UUID, request: Request) -> dict[str, Any]:
    """Bring the bot's window to the front of the computer's desktop, so the desktop a
    person opens for this bot shows this bot's browser."""
    bot = await _bot_or_404(request, bot_id)
    return _relay(
        await _computer_call(
            request,
            "POST",
            f"/screens/{bot_id}/front",
            profile=computer_profile(bot),
            owner=computer_owner(bot),
        )
    )


@router.post("/{bot_id}/computer/input")
async def human_input(bot_id: UUID, body: InputBody, request: Request) -> dict[str, Any]:
    bot = await _bot_or_404(request, bot_id)
    return _relay(
        await _computer_call(
            request,
            "POST",
            f"/screens/{bot_id}/input",
            json=body.model_dump(exclude_none=True),
            profile=computer_profile(bot),
            owner=computer_owner(bot),
        )
    )


@router.post("/{bot_id}/computer/inputs")
async def human_inputs(bot_id: UUID, body: InputsBody, request: Request) -> dict[str, Any]:
    """A batch of a person's input, in the order they made it. The UI sends the next
    batch only when this one is done, so nothing overtakes anything."""
    bot = await _bot_or_404(request, bot_id)
    return _relay(
        await _computer_call(
            request,
            "POST",
            f"/screens/{bot_id}/inputs",
            json=body.model_dump(exclude_none=True),
            profile=computer_profile(bot),
            owner=computer_owner(bot),
        )
    )


async def _whose(request: Request, bot_id: UUID | None) -> str | None:
    """`bot_id` given: the computer that bot works on (`computer_owner`), for someone
    who can see it. Not: the person's own (`None`)."""
    if bot_id is None:
        return None
    return computer_owner(await _bot_or_404(request, bot_id))


async def _is_own(request: Request, owner: str | None) -> bool:
    """Whether `owner` names the person's own computer (or, without members, the one)."""
    if owner is None:
        return True
    member = await current_member(request)
    return member is not None and owner == own_computer(member)


async def _ask(request: Request, path: str, owner: str | None) -> httpx.Response | None:
    """A quiet call about a computer as a whole: `owner` picks whose, not a screen."""
    computer = await _computer_of(request, start=False, owner=owner)
    if computer is None:
        return None
    try:
        async with computer.client(timeout=3.0) as client:
            return await client.get(f"{computer.url}{path}")
    except httpx.TransportError:
        return None


@computer_router.get("")
async def computer_status(request: Request, bot_id: UUID | None = None) -> dict[str, Any]:
    """The person's own computer, or with `bot_id` the one that bot works on (its
    team's, when it is shared)."""
    owner = await _whose(request, bot_id)
    health = await _ask(request, "/healthz", owner)
    screens = await _ask(request, "/screens", owner)
    member = await current_member(request)
    computer = await _computer_of(request, start=False, owner=owner)
    # The person's own computer: which container it is is theirs to see.
    url = computer.name if computer is not None else None
    if health is None:
        # One for each person: a stopped one starts when one of their bots needs it.
        return {
            "reachable": False,
            "url": url,
            "per_user": True,
            "stopped": True,
        }
    listed = screens.json().get("screens", []) if screens is not None else []
    if member is not None:
        # A screen shows where a bot is; only the bots this member can see.
        org = await _organization(request)
        async with _uow(request)() as uow:
            mine = {str(b.id) for b in await uow.bots.list_for(org) if can_see(member, b)}
        listed = [s for s in listed if str(s.get("screen_id")) in mine]
    status_ = {
        "reachable": True,
        "url": url,
        "per_user": True,
        **health.json(),
        "screens": listed,
    }
    # The computer names its desktop on its own machine; a person opens it through the
    # signed-in proxy (`api.desktop`), and only if they may.
    # The desktop page is only ever the person's own computer's.
    if status_.get("desktop_url"):
        own = await _is_own(request, owner)
        status_["desktop_url"] = DESKTOP_PAGE if own and await may_see_desktop(request) else None
    return status_


@computer_router.post("/reset")
async def computer_reset(request: Request, bot_id: UUID | None = None) -> dict[str, Any]:
    """Recover the person's own computer: it restarts their own bots' browsers, and
    nobody else's — so it is theirs to do. With `bot_id`, the computer that bot works on,
    for someone who may change the bot (a shared bot's team computer)."""
    owner = None
    if bot_id is not None:
        bot = await _bot_or_404(request, bot_id)
        if not can_edit(await current_member(request), bot):
            raise HTTPException(status_code=403, detail="only who may change this agent can")
        owner = computer_owner(bot)
    computer = await _computer_of(request, owner=owner)
    if computer is None:
        raise HTTPException(status_code=503, detail="the computer is not reachable")
    try:
        async with computer.client(timeout=60.0) as client:
            return _relay(await client.post(f"{computer.url}/reset"))
    except httpx.TransportError as exc:
        raise HTTPException(status_code=503, detail="the computer is not reachable") from exc
