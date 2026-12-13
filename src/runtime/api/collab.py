"""Agents working together, as the person sees and steers it (docs/plans/agent-collaboration.md §7).

- **`/v1/inbox`** — everything across the person's bots that needs them (`org.inbox_items`),
  each with its actions inline: approve, answer, retry, continue, sign in…
- **`/v1/requests`** — every ask between agents (`bot_requests`): who asked whom, for what,
  where it stands. The Agents view. Retry, cancel, or give it to someone else.
- **`/v1/projects/{id}/settings`**, **`/v1/main/settings`** — how a project's agents, or a
  person's main agent and its helpers, work together (`domain.collab`), with where each
  value comes from and the organization's ceilings. Owners and admins change them.
- **`/v1/projects/{id}/timeline`** — the project's last events as one feed.
"""

from __future__ import annotations

import datetime as dt
import uuid
from typing import Any, Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Query, Request
from pydantic import BaseModel, Field

from runtime.api.bots import (
    _bot_or_404,
    _manager,
    _organization,
    _uow,
)
from runtime.api.identity import current_member
from runtime.api.projects import _project_or_404
from runtime.domain.collab import (
    PRESETS,
    CollabError,
    apply_preset,
    clean_org,
    clean_patch,
    resolve,
)
from runtime.domain.members import can_see
from runtime.org.inbox_items import items_for
from runtime.org.requests import RequestService
from runtime.persistence.repositories.requests import RequestRow
from runtime.runtime.bots import (
    BotNotFoundError,
    CredentialRequestNotFoundError,
    PendingNotFoundError,
)

inbox_router = APIRouter(prefix="/v1/inbox", tags=["collaboration"])
requests_router = APIRouter(prefix="/v1/requests", tags=["collaboration"])
settings_router = APIRouter(prefix="/v1", tags=["collaboration"])


async def _bots(request: Request) -> list[Any]:
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request)() as uow:
        return [b for b in await uow.bots.list_for(org) if can_see(member, b)]


def _requests(request: Request) -> RequestService:
    return RequestService(_uow(request))


async def _admin(request: Request) -> None:
    member = await current_member(request)
    if member is not None and not member.is_admin:
        raise HTTPException(status_code=403, detail="only owners and admins change this")


# --- the Inbox ---------------------------------------------------------------------------


@inbox_router.get("")
async def inbox(
    request: Request,
    project: UUID | None = None,
    scope: Literal["main"] | None = None,
) -> dict[str, Any]:
    """What needs the person, oldest first. `project` keeps one project's; `scope=main`
    keeps the main agent's and its helpers' (no project)."""
    bots = await _bots(request)
    if project is not None:
        bots = [b for b in bots if b.project_id == project]
    elif scope == "main":
        # The main agent and its helpers, which are made with kind "bot".
        by_id = {b.id: b for b in bots}

        def under_main(bot: Any) -> bool:
            for _ in range(16):
                if bot is None:
                    return False
                if bot.kind == "main":
                    return True
                bot = by_id.get(bot.parent_bot_id) if bot.parent_bot_id else None
            return False

        bots = [b for b in bots if under_main(b)]
    async with _uow(request)() as uow:
        items = await items_for(uow, bots)
    return {"items": [i.view() for i in items], "count": len(items)}


class ActBody(BaseModel):
    action: Literal[
        "approve",
        "always",
        "deny",
        "answer",
        "retry",
        "continue",
        "reassign",
        "dismiss",
        "use_saved",
        "raise_limit",
    ]
    text: str | None = Field(default=None, max_length=20_000)
    to_bot_id: UUID | None = None


@inbox_router.post("/{item_id}/act")
async def act(item_id: str, body: ActBody, request: Request) -> dict[str, Any]:
    """Do what an Inbox item asks, from the Inbox. The item clears itself once the
    thing it stands for is resolved."""
    kind, _, ref = item_id.partition(":")
    manager = _manager(request)
    visible = {b.id: b for b in await _bots(request)}
    try:
        if kind == "approval":
            pending_id = uuid.UUID(ref)
            async with _uow(request)() as uow:
                pending = await uow.bots.get_pending(pending_id)
            if pending is None or pending.bot_id not in visible:
                raise HTTPException(status_code=404, detail="no such approval")
            decision = {"approve": "once", "always": "always", "deny": "deny"}.get(body.action)
            if decision is None:
                raise HTTPException(status_code=422, detail="approve, always or deny")
            sent = await manager.decide(pending.bot_id, pending_id, decision)
            return {"done": True, "run_id": str(sent.run_id) if sent.run_id else None}
        if kind in ("question", "stopped"):
            message_id = uuid.UUID(ref)
            async with _uow(request)() as uow:
                said = await uow.bots.get_message(message_id)
            if said is None or said.bot_id not in visible:
                raise HTTPException(status_code=404, detail="no such message")
            if body.action == "dismiss":
                async with _uow(request).transaction() as uow:
                    await uow.bots.resolve_message(message_id, "dismissed")
                    from runtime.org.attention import refresh

                    await refresh(uow, said.bot_id)
                return {"done": True}
            if body.action == "answer":
                if not (body.text or "").strip():
                    raise HTTPException(status_code=422, detail="an answer needs text")
                if said.conversation_id is not None:
                    async with _uow(request).transaction() as uow:
                        await uow.bots.open_conversation(said.bot_id, said.conversation_id)
                sent = await manager.send(said.bot_id, (body.text or "").strip())
                return {"done": True, "queued": sent.queued}
            if body.action in ("continue", "retry"):
                sent = await manager.resume(said.bot_id, message_id)
                return {"done": True, "queued": sent.queued}
        if kind == "request":
            return await _act_on_request(request, uuid.UUID(ref), body, visible)
        if kind == "signin" and body.action == "use_saved":
            return await _release_sign_ins(request, ref, visible)
        if kind == "allowance" and body.action == "raise_limit":
            return await _raise_allowance(request, uuid.UUID(ref), visible)
    except (PendingNotFoundError, CredentialRequestNotFoundError, BotNotFoundError) as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    raise HTTPException(status_code=422, detail=f"{body.action} does not apply to {kind}")


async def _act_on_request(
    request: Request, request_id: uuid.UUID, body: ActBody, visible: dict[uuid.UUID, Any]
) -> dict[str, Any]:
    async with _uow(request)() as uow:
        found = await uow.requests.get(request_id)
    if found is None or found.to_bot_id not in visible:
        raise HTTPException(status_code=404, detail="no such request")
    service = _requests(request)
    if body.action == "retry":
        row = await service.retry(request_id)
        return {"done": True, "request": _request_view(row, visible)}
    if body.action == "dismiss":
        await service.dismiss(request_id)
        return {"done": True}
    if body.action == "reassign":
        to = visible.get(body.to_bot_id) if body.to_bot_id else None
        if to is None:
            raise HTTPException(status_code=422, detail="say who to ask instead (to_bot_id)")
        new = await service.reassign(request_id, to)
        return {"done": True, "request_id": str(new)}
    raise HTTPException(status_code=422, detail="retry, reassign or dismiss")


async def _release_sign_ins(
    request: Request, host: str, visible: dict[uuid.UUID, Any]
) -> dict[str, Any]:
    """One sign-in for every agent waiting on the same site (L10): each waiting card is
    answered with the newest saved login for it, the one the person just saved."""
    released = 0
    manager = _manager(request)
    for bot in visible.values():
        async with _uow(request)() as uow:
            waiting = [r for r in await uow.vault.live_requests(bot.id) if r.host == host]
        for card in waiting:
            options = await _vault_options(request, bot, host)
            if not options:
                continue
            await manager.use_saved_login(bot.id, card.id, options[0])
            released += 1
    if not released:
        raise HTTPException(
            status_code=409, detail=f"no saved sign-in for {host} yet: sign in once first"
        )
    return {"done": True, "released": released}


async def _vault_options(request: Request, bot: Any, host: str) -> list[uuid.UUID]:
    from runtime.org.bots import BotService

    found = await BotService(_uow(request)).vault_options(bot, host)
    return [o.id for o in found]


async def _raise_allowance(
    request: Request, bot_id: uuid.UUID, visible: dict[uuid.UUID, Any]
) -> dict[str, Any]:
    """Half again as many messages for the bot's scope, so it keeps coordinating (L11).
    A real settings change, shown in the scope's settings, within the org's ceiling."""
    await _admin(request)
    bot = visible.get(bot_id)
    if bot is None:
        raise HTTPException(status_code=404, detail="no such agent")
    async with _uow(request).transaction() as uow:
        from runtime.org.collab import scope_of, settings_for, stored

        scope = await scope_of(uow, bot)
        current = await settings_for(uow, bot)
        raised = min(500, max(current.daily_bot_messages + 1, current.daily_bot_messages * 3 // 2))
        patch = clean_patch({**await stored(uow, scope), "daily_bot_messages": raised})
        if scope.kind == "project" and scope.id is not None:
            await uow.projects.set_settings(scope.id, patch)
        elif scope.kind == "main" and scope.id is not None:
            await uow.bots.set_settings(scope.id, patch)
        else:
            raise HTTPException(status_code=409, detail="this agent has no settings of its own")
        # What applies once the organization's ceiling has had its say, not what was asked.
        applied = (await settings_for(uow, bot)).daily_bot_messages
        if applied <= current.daily_bot_messages:
            raise HTTPException(status_code=409, detail="already at your organization's limit")
    return {"done": True, "daily_bot_messages": applied}


# --- requests between agents (the Agents view) ------------------------------------------------


def _request_view(r: RequestRow, names: dict[uuid.UUID, Any]) -> dict[str, Any]:
    def name(bot_id: uuid.UUID | None) -> str | None:
        found = names.get(bot_id) if bot_id else None
        return found.name if found is not None else None

    return {
        "id": str(r.id),
        "kind": r.kind,
        "state": r.state,
        "state_reason": r.state_reason,
        "summary": r.summary,
        "from_bot_id": str(r.from_bot_id) if r.from_bot_id else None,
        "from_name": name(r.from_bot_id) or ("you" if r.from_bot_id is None else None),
        "to_bot_id": str(r.to_bot_id),
        "to_name": name(r.to_bot_id),
        "project_id": str(r.project_id) if r.project_id else None,
        "task_id": str(r.task_id) if r.task_id else None,
        "hops": r.hops,
        "attempts": r.attempts,
        "open": r.open,
        "due_at": r.due_at.isoformat() if r.due_at else None,
        "created_at": r.created_at.isoformat(),
        "updated_at": r.updated_at.isoformat(),
        "finished_at": r.finished_at.isoformat() if r.finished_at else None,
    }


@requests_router.get("")
async def list_requests(
    request: Request,
    project: UUID | None = None,
    state: list[str] | None = Query(default=None),
    bot: UUID | None = None,
    days: int = Query(default=2, ge=0, le=90),
) -> dict[str, Any]:
    """Every request between agents that is not finished, and those finished in the last
    `days`. Filters: `project`, `state` (repeatable), `bot` (asked or asking)."""
    org = await _organization(request)
    visible = {b.id: b for b in await _bots(request)}
    since = dt.datetime.now(dt.UTC) - dt.timedelta(days=days)
    async with _uow(request)() as uow:
        rows = await uow.requests.listing(
            org,
            project_id=project,
            bot_ids=[bot] if bot else None,
            states=state,
            finished_since=since,
        )
        known = dict(visible)
        for r in rows:
            for b in (r.from_bot_id, r.to_bot_id):
                if b is not None and b not in known:
                    found = await uow.bots.get(b)
                    if found is not None:
                        known[b] = found
    shown = [r for r in rows if r.to_bot_id in visible or r.from_bot_id in visible]
    return {"requests": [_request_view(r, known) for r in shown]}


class ReassignBody(BaseModel):
    to_bot_id: UUID


async def _visible_request(request: Request, request_id: UUID) -> tuple[RequestRow, dict[Any, Any]]:
    visible = {b.id: b for b in await _bots(request)}
    async with _uow(request)() as uow:
        found = await uow.requests.get(request_id)
    if found is None or (found.to_bot_id not in visible and found.from_bot_id not in visible):
        raise HTTPException(status_code=404, detail=f"no request {request_id}")
    return found, visible


@requests_router.post("/{request_id}/retry")
async def retry_request(request_id: UUID, request: Request) -> dict[str, Any]:
    found, visible = await _visible_request(request, request_id)
    if found.open:
        raise HTTPException(status_code=409, detail="it is still open")
    row = await _requests(request).retry(request_id)
    return _request_view(row, visible)


@requests_router.post("/{request_id}/cancel")
async def cancel_request(request_id: UUID, request: Request) -> dict[str, Any]:
    _found, visible = await _visible_request(request, request_id)
    row = await _requests(request).cancel(request_id)
    return _request_view(row, visible)


@requests_router.post("/{request_id}/reassign")
async def reassign_request(
    request_id: UUID, body: ReassignBody, request: Request
) -> dict[str, Any]:
    _found, visible = await _visible_request(request, request_id)
    to = visible.get(body.to_bot_id)
    if to is None:
        raise HTTPException(status_code=422, detail="no such agent to ask")
    new = await _requests(request).reassign(request_id, to)
    return {"request_id": str(new)}


# --- settings ----------------------------------------------------------------------------


class SettingsPatch(BaseModel):
    settings: dict[str, Any] = Field(default_factory=dict)
    """Only the fields to change. `null` for a field goes back to the inherited value."""
    preset: Literal["hands_off", "close_watch", "fast_team"] | None = None
    """Applied first, then `settings` over it."""


async def _settings_view(uow: Any, stored_: dict[str, Any], org_id: Any) -> dict[str, Any]:
    org = await uow.policies.collab(org_id)
    found, sources = resolve(stored_, org)
    return {
        "settings": found.view(),
        "source": sources,
        "stored": stored_,
        "ceilings": dict(org.get("ceilings") or {}),
        "presets": {name: dict(values) for name, values in PRESETS.items()},
    }


def _patched(current: dict[str, Any], body: SettingsPatch) -> dict[str, Any]:
    out = apply_preset(current, body.preset) if body.preset else dict(current)
    for key, value in body.settings.items():
        if value is None:
            out.pop(key, None)
        else:
            out[key] = value
    try:
        return clean_patch(out)
    except CollabError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc


@settings_router.get("/projects/{project_id}/settings")
async def project_settings(project_id: UUID, request: Request) -> dict[str, Any]:
    project = await _project_or_404(request, project_id)
    async with _uow(request)() as uow:
        return await _settings_view(uow, dict(project.settings or {}), project.organization_id)


@settings_router.patch("/projects/{project_id}/settings")
async def patch_project_settings(
    project_id: UUID, body: SettingsPatch, request: Request
) -> dict[str, Any]:
    await _admin(request)
    project = await _project_or_404(request, project_id)
    patch = _patched(dict(project.settings or {}), body)
    async with _uow(request).transaction() as uow:
        await uow.projects.set_settings(project.id, patch)
        return await _settings_view(uow, patch, project.organization_id)


async def _main(request: Request) -> Any:
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request)() as uow:
        bot = await uow.bots.main_for(org, member.id if member else None)
    if bot is None:
        raise HTTPException(status_code=404, detail="no main agent yet")
    return bot


@settings_router.get("/main/settings")
async def main_settings(request: Request) -> dict[str, Any]:
    bot = await _main(request)
    async with _uow(request)() as uow:
        return await _settings_view(uow, dict(bot.settings), bot.organization_id)


@settings_router.patch("/main/settings")
async def patch_main_settings(body: SettingsPatch, request: Request) -> dict[str, Any]:
    await _admin(request)
    bot = await _main(request)
    patch = _patched(dict(bot.settings), body)
    async with _uow(request).transaction() as uow:
        await uow.bots.set_settings(bot.id, patch)
        return await _settings_view(uow, patch, bot.organization_id)


class OrgCollabBody(BaseModel):
    defaults: dict[str, Any] = Field(default_factory=dict)
    ceilings: dict[str, int] = Field(default_factory=dict)
    retention_days: int | None = None


@settings_router.get("/admin/collab")
async def org_collab(request: Request) -> dict[str, Any]:
    org = await _organization(request)
    async with _uow(request)() as uow:
        return await uow.policies.collab(org)


@settings_router.put("/admin/collab")
async def put_org_collab(body: OrgCollabBody, request: Request) -> dict[str, Any]:
    """The organization's collaboration defaults and ceilings, for every project and
    main agent (the `collab` part of `/v1/admin/policy`)."""
    await _admin(request)
    org = await _organization(request)
    wanted: dict[str, Any] = {"defaults": body.defaults, "ceilings": body.ceilings}
    if body.retention_days is not None:
        wanted["retention_days"] = body.retention_days
    try:
        cleaned = clean_org(wanted)
    except CollabError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    async with _uow(request).transaction() as uow:
        await uow.policies.save_collab(org, cleaned)
    return cleaned


# --- the project timeline ---------------------------------------------------------------------


@settings_router.get("/projects/{project_id}/timeline")
async def timeline(
    project_id: UUID, request: Request, limit: int = Query(default=50, ge=1, le=200)
) -> dict[str, Any]:
    """The project's last events as one feed: task changes, requests between its
    agents (asked, answered, dropped…), and cards waiting on the person."""
    project = await _project_or_404(request, project_id)
    async with _uow(request)() as uow:
        team = {b.id: b for b in await uow.bots.in_project(project.id)}
        tasks = await uow.projects.tasks(project.id)
        requests = await uow.requests.listing(
            project.organization_id,
            project_id=project.id,
            finished_since=dt.datetime.now(dt.UTC) - dt.timedelta(days=30),
            limit=limit,
        )
        cards = [(b, p) for b in team.values() for p in await uow.bots.live_pending(b.id)]
    events: list[dict[str, Any]] = []
    for t in tasks:
        owner = team.get(t.owner_bot_id) if t.owner_bot_id else None
        events.append(
            {
                "at": t.updated_at.isoformat(),
                "kind": "task",
                "text": f'#{t.number} "{t.title}" — {t.status}'
                + (f" · {owner.name}" if owner else ""),
                "task_number": t.number,
                "status": t.status,
            }
        )
    for r in requests:
        sender = team.get(r.from_bot_id) if r.from_bot_id else None
        to = team.get(r.to_bot_id)
        events.append(
            {
                "at": r.updated_at.isoformat(),
                "kind": "request",
                "text": f"{sender.name if sender else 'You'} → {to.name if to else 'an agent'}: "
                f"“{r.summary[:80]}” — {r.state}",
                "request_id": str(r.id),
                "state": r.state,
            }
        )
    for bot, pending in cards:
        events.append(
            {
                "at": pending.created_at.isoformat(),
                "kind": "approval",
                "text": f"{bot.name} is waiting for your approval",
                "bot_id": str(bot.id),
            }
        )
    events.sort(key=lambda e: e["at"], reverse=True)
    return {"events": events[:limit]}


__all__ = ["_bot_or_404", "inbox_router", "requests_router", "settings_router"]
