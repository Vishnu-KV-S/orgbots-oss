"""`/v1/projects` — a person's bot teams gathered around one piece of work — and
`/v1/main`, the assistant they keep above all of it.

A project holds whole teams: putting a bot in one moves its lead and every helper
(`BotRepository.set_project`), so a team's drive is never split, and a project's files
are simply its teams' drives, listed side by side. Its instructions reach every bot in
it, alongside each one's own brief (`graphs.bot_agent`). Group chats may belong to a
project too.

A person's main agents are ordinary bots of `kind` `main`, above every project: any
number of them (`/v1/bots?level=main`, made like any bot or from a main-level template),
and the first made the first time `/v1/main` is asked for. They talk through the same
`/v1/bots/{id}/...` routes as any bot; what makes them main is what they are shown and
may reach (`domain.levels`, `org.bots.overview`). A project's own agents are made in it
(`POST /v1/bots` or a template import with its `project_id`), and never reach above it.
"""

from __future__ import annotations

import datetime as dt
import uuid
from typing import Any, Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request, status
from pydantic import BaseModel, Field

from runtime.api.bots import (
    _bot_or_404,
    _bot_view,
    _drive,
    _file_view,
    _manager,
    _organization,
    _run_status,
    _uow,
    _working,
    audit,
)
from runtime.api.groups import _group_or_404
from runtime.api.identity import current_member
from runtime.domain.files import Team
from runtime.domain.ids import RunId
from runtime.domain.members import can_edit, can_see
from runtime.domain.roles import CLOSED, PERMISSIONS, ROLE_MEANING, clean, role_of, table
from runtime.org.bots import close_task_requests
from runtime.org.requests import RequestService
from runtime.persistence.repositories.bots import BotRow
from runtime.persistence.repositories.projects import ProjectRow, TaskRow

router = APIRouter(prefix="/v1/projects", tags=["projects"])
main_router = APIRouter(prefix="/v1/main", tags=["projects"])

MAIN_NAME = "Orgbots"
MAIN_DESCRIPTION = (
    "Your main assistant. Knows every project, every bot's conversation and every "
    "team's files, and answers from all of it."
)


class ProjectBody(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    description: str = Field(default="", max_length=2_000)
    instructions: str = Field(default="", max_length=8_000)
    bots: list[UUID] = Field(default_factory=list, max_length=50)
    """Bots to bring in; each comes with its whole team."""


class ProjectPatch(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=80)
    description: str | None = Field(default=None, max_length=2_000)
    instructions: str | None = Field(default=None, max_length=8_000)
    pinned: bool | None = None
    add_bots: list[UUID] = Field(default_factory=list, max_length=50)
    remove_bots: list[UUID] = Field(default_factory=list, max_length=50)
    add_groups: list[UUID] = Field(default_factory=list, max_length=50)
    remove_groups: list[UUID] = Field(default_factory=list, max_length=50)
    permissions: dict[str, dict[str, bool]] | None = None
    """What each role may do here, as changes to the defaults (`domain.roles`):
    `{"member": {"create_tasks": false}}`. Replaces the project's changes whole."""


class TaskBody(BaseModel):
    title: str = Field(min_length=1, max_length=200)
    detail: str = Field(default="", max_length=2_000)
    owner_bot_id: UUID | None = None
    due_at: dt.datetime | None = None


class TaskPatch(BaseModel):
    title: str | None = Field(default=None, min_length=1, max_length=200)
    detail: str | None = Field(default=None, max_length=2_000)
    status: Literal["todo", "doing", "review", "done", "blocked", "cancelled"] | None = None
    owner_bot_id: UUID | None = None
    unassign: bool = False
    due_at: dt.datetime | None = None
    note: str | None = Field(default=None, max_length=1_000)


async def _project_or_404(request: Request, project_id: UUID) -> ProjectRow:
    """The project, if it is in the caller's organization and theirs."""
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
    return project


async def _view(
    request: Request, p: ProjectRow, last: dict[uuid.UUID, Any] | None = None
) -> dict[str, Any]:
    """`last` is the organization's last message per bot, when the caller already has it
    (`list_projects` reads it once for every project)."""
    member = await current_member(request)
    async with _uow(request)() as uow:
        bots = [b for b in await uow.bots.in_project(p.id) if can_see(member, b)]
        groups = await uow.projects.groups(p.id)
        open_tasks = len(await uow.projects.tasks(p.id, open_only=True))
        if last is None:
            last = await uow.bots.last_message_per_bot(p.organization_id)
        runs = {b.id: await uow.runs.get(RunId(b.last_run_id)) for b in bots if b.last_run_id}
    members = []
    for b in bots:
        run = runs.get(b.id)
        members.append(
            {
                "id": str(b.id),
                "name": b.name,
                "label": b.label,
                "parent_bot_id": str(b.parent_bot_id) if b.parent_bot_id else None,
                "team_id": str(b.team_id),
                "appearance": b.appearance,
                "unread": b.unread,
                "needs_attention": b.needs_attention,
                "role": role_of(b),
                "working": _working(None if run is None else str(run.status)),
            }
        )
    latest = max([p.updated_at, *(m.created_at for b in bots if (m := last.get(b.id)) is not None)])
    return {
        "id": str(p.id),
        "name": p.name,
        "description": p.description,
        "instructions": p.instructions,
        "pinned": p.pinned,
        "bots": members,
        "groups": [str(g) for g in groups],
        # Each role's permissions here, what each permission means, and what is left.
        "permissions": table(p.permissions),
        "permission_names": PERMISSIONS,
        "roles": ROLE_MEANING,
        "tasks_open": open_tasks,
        "created_at": p.created_at.isoformat(),
        "updated_at": p.updated_at.isoformat(),
        "last_active": latest.isoformat(),
    }


async def _bring_in(
    request: Request, project_id: UUID | None, bots: list[UUID], *, out_of: UUID | None = None
) -> None:
    """Move each bot's whole team into the project (or out of `out_of`, with None). Only a
    bot the caller may edit moves: seeing a teammate's bot is not leave to take it."""
    member = await current_member(request)
    teams: set[uuid.UUID] = set()
    for b in bots:
        bot = await _bot_or_404(request, b)
        if not can_edit(member, bot):
            raise HTTPException(status_code=403, detail=f"bot {b} is not yours to move")
        if bot.kind == "main":
            raise HTTPException(
                status_code=422, detail=f"{bot.name} is a main agent; it works above projects"
            )
        if project_id is None and bot.project_id != out_of:
            raise HTTPException(status_code=422, detail=f"bot {b} is not in this project")
        teams.add(bot.team_id)
    async with _uow(request).transaction() as uow:
        for team in teams:
            await uow.bots.set_project(team, project_id)
        if project_id is not None:
            await uow.projects.touch(project_id)


async def _check_groups(request: Request, groups: list[UUID]) -> None:
    for group in groups:
        await _group_or_404(request, group)


@router.get("")
async def list_projects(request: Request) -> dict[str, Any]:
    org = await _organization(request)
    member = await current_member(request)
    async with _uow(request)() as uow:
        projects = await uow.projects.list_for(org, member.id if member else None)
        last = await uow.bots.last_message_per_bot(org)
    views = [await _view(request, p, last) for p in projects]
    # Pinned first, then the one most recently worked in.
    views.sort(key=lambda v: v["last_active"], reverse=True)
    views.sort(key=lambda v: not v["pinned"])
    return {"projects": views}


@router.post("", status_code=status.HTTP_201_CREATED)
async def create_project(body: ProjectBody, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    member = await current_member(request)
    for bot in body.bots:
        await _bot_or_404(request, bot)
    project_id = uuid.uuid4()
    async with _uow(request).transaction() as uow:
        await uow.projects.create(
            project_id,
            org,
            name=body.name.strip(),
            description=body.description.strip(),
            instructions=body.instructions.strip(),
            owner_member_id=member.id if member else None,
        )
    if body.bots:
        await _bring_in(request, project_id, body.bots)
    await audit(request, "project.created", body.name, {"project_id": str(project_id)})
    return await _view(request, await _project_or_404(request, project_id))


@router.get("/{project_id}")
async def get_project(project_id: UUID, request: Request) -> dict[str, Any]:
    return await _view(request, await _project_or_404(request, project_id))


@router.patch("/{project_id}")
async def update_project(project_id: UUID, body: ProjectPatch, request: Request) -> dict[str, Any]:
    project = await _project_or_404(request, project_id)
    fields = body.model_dump(
        exclude_none=True, exclude={"add_bots", "remove_bots", "add_groups", "remove_groups"}
    )
    if "name" in fields:
        fields["name"] = fields["name"].strip()
    await _check_groups(request, [*body.add_groups, *body.remove_groups])
    fields.pop("permissions", None)
    async with _uow(request).transaction() as uow:
        await uow.projects.update(project.id, fields)
        if body.permissions is not None:
            await uow.projects.set_permissions(project.id, clean(body.permissions))
    if body.add_bots:
        await _bring_in(request, project.id, body.add_bots)
    if body.remove_bots:
        await _bring_in(request, None, body.remove_bots, out_of=project.id)
    async with _uow(request).transaction() as uow:
        for group in body.add_groups:
            await uow.projects.set_group(group, project.id)
        for group in body.remove_groups:
            await uow.projects.set_group(group, None)
    return await _view(request, await _project_or_404(request, project.id))


@router.delete("/{project_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_project(project_id: UUID, request: Request) -> None:
    project = await _project_or_404(request, project_id)
    async with _uow(request).transaction() as uow:
        await uow.projects.delete(project.id)
    await audit(request, "project.deleted", project.name, {"project_id": str(project.id)})


@router.get("/{project_id}/files")
async def project_files(project_id: UUID, request: Request) -> dict[str, Any]:
    """Every team's drive in the project, one section per team, its lead named. A file
    opens through its team's own routes (`/v1/bots/{lead}/files/{id}`)."""
    project = await _project_or_404(request, project_id)
    member = await current_member(request)
    async with _uow(request)() as uow:
        bots = [b for b in await uow.bots.in_project(project.id) if can_see(member, b)]
    # Each team by its lead, or by the first of its bots the caller can see.
    leads: dict[uuid.UUID, BotRow] = {}
    for b in bots:
        if b.team_id not in leads or b.parent_bot_id is None:
            leads.setdefault(b.team_id, b)
            if b.parent_bot_id is None:
                leads[b.team_id] = b
    drive = _drive(request)
    teams = []
    for team_id, lead in leads.items():
        files = await drive.listing(Team(project.organization_id, team_id))
        teams.append(
            {
                "team_id": str(team_id),
                "lead": {"id": str(lead.id), "name": lead.name, "appearance": lead.appearance},
                "files": [_file_view(f) for f in files],
            }
        )
    return {"teams": teams}


@main_router.get("")
async def main_bot(request: Request) -> dict[str, Any]:
    """The person's first main agent, made the first time it is asked for."""
    org = await _organization(request)
    member = await current_member(request)
    owner = member.id if member else None
    async with _uow(request)() as uow:
        bot = await uow.bots.main_for(org, owner)
    if bot is None:
        bot = await _manager(request).create(
            org,
            name=MAIN_NAME,
            label="Main assistant",
            description=MAIN_DESCRIPTION,
            owner_member_id=owner,
            kind="main",
        )
    return _bot_view(bot, run_status=await _run_status(_uow(request), bot.last_run_id))


# --- the task board ------------------------------------------------------------------------


def _task_view(t: TaskRow, names: dict[uuid.UUID, str]) -> dict[str, Any]:
    return {
        "id": str(t.id),
        "number": t.number,
        "title": t.title,
        "detail": t.detail,
        "status": t.status,
        "owner_bot_id": str(t.owner_bot_id) if t.owner_bot_id else None,
        "owner_name": names.get(t.owner_bot_id) if t.owner_bot_id else None,
        "created_by": t.created_by,
        "notes": t.notes,
        "due_at": t.due_at.isoformat() if t.due_at else None,
        "created_at": t.created_at.isoformat(),
        "updated_at": t.updated_at.isoformat(),
        "done_at": t.done_at.isoformat() if t.done_at else None,
    }


async def _team_names(request: Request, project_id: uuid.UUID) -> dict[uuid.UUID, str]:
    async with _uow(request)() as uow:
        return {b.id: b.name for b in await uow.bots.in_project(project_id)}


async def _tell_owner(
    request: Request, owner: uuid.UUID, project: ProjectRow, t: TaskRow, text: str, key: str
) -> None:
    """The owner hears of the person's change as a message that waits until it is free
    (`RequestService.tell_owner`) — not `BotManager.send`, which superseded whatever it
    was doing and expired the cards it was waiting on (E2)."""
    async with _uow(request).transaction() as uow:
        bot = await uow.bots.get(owner)
        if bot is None:
            return
        await RequestService.tell_owner(uow, bot, t, text, key=key)


def _given(project: ProjectRow, t: TaskRow) -> str:
    due = f" Due {t.due_at:%d %b}." if t.due_at else ""
    detail = f" {t.detail}" if t.detail else ""
    return (
        f'I\'ve given you task #{t.number} on the "{project.name}" board: {t.title}.'
        f"{detail}{due} Move it along with update_task as you work, and send it to review "
        "when it is ready."
    )


def _changed(project: ProjectRow, before: TaskRow, after: TaskRow, note: str | None) -> str:
    """What the person changed, in one line for the owner — empty when nothing it needs
    to hear about changed."""
    parts: list[str] = []
    if after.status != before.status:
        parts.append(f"moved it to {after.status}")
    if after.due_at != before.due_at:
        parts.append(f"set it due {after.due_at:%d %b}" if after.due_at else "removed its due date")
    if after.title != before.title:
        parts.append(f'renamed it "{after.title}"')
    if note:
        parts.append(f"noted: {note.strip()}")
    if not parts:
        return ""
    stop = " Stop work on it." if after.status == "cancelled" else ""
    return (
        f'I changed task #{after.number} on the "{project.name}" board: '
        + "; ".join(parts)
        + f".{stop}"
    )


@router.get("/{project_id}/knowledge")
async def knowledge(project_id: UUID, request: Request, history: bool = False) -> dict[str, Any]:
    """What the project's agents know together (`project_memories`, migration 071): each
    fact with who recorded it, newest first; `history` adds what newer facts replaced."""
    project = await _project_or_404(request, project_id)
    async with _uow(request)() as uow:
        rows = await uow.projects.team_memories(project.id, current_only=not history)
    return {
        "facts": [
            {
                "id": str(m.id),
                "about": m.subject,
                "aspect": m.aspect,
                "content": m.content,
                "importance": m.importance,
                "author": m.author_name,
                "current": m.invalid_at is None,
                "invalid_at": m.invalid_at.isoformat() if m.invalid_at else None,
                "source": m.source_ref,
                "created_at": m.created_at.isoformat(),
            }
            for m in sorted(rows, key=lambda m: m.created_at, reverse=True)
        ]
    }


@router.get("/{project_id}/tasks")
async def list_tasks(project_id: UUID, request: Request) -> dict[str, Any]:
    project = await _project_or_404(request, project_id)
    names = await _team_names(request, project.id)
    async with _uow(request)() as uow:
        tasks = await uow.projects.tasks(project.id)
    return {"tasks": [_task_view(t, names) for t in tasks]}


@router.post("/{project_id}/tasks", status_code=status.HTTP_201_CREATED)
async def create_task(project_id: UUID, body: TaskBody, request: Request) -> dict[str, Any]:
    project = await _project_or_404(request, project_id)
    names = await _team_names(request, project.id)
    if body.owner_bot_id is not None and body.owner_bot_id not in names:
        raise HTTPException(status_code=422, detail="that agent is not in this project")
    async with _uow(request).transaction() as uow:
        task = await uow.projects.add_task(
            uuid.uuid4(),
            project.id,
            title=body.title.strip(),
            detail=body.detail.strip(),
            owner_bot_id=body.owner_bot_id,
            created_by="you",
            due_at=body.due_at,
        )
        await uow.projects.touch(project.id)
    if body.owner_bot_id is not None:
        await _tell_owner(request, body.owner_bot_id, project, task, _given(project, task), "given")
    return _task_view(task, names)


@router.patch("/{project_id}/tasks/{number}")
async def update_task(
    project_id: UUID, number: int, body: TaskPatch, request: Request
) -> dict[str, Any]:
    project = await _project_or_404(request, project_id)
    names = await _team_names(request, project.id)
    if body.owner_bot_id is not None and body.owner_bot_id not in names:
        raise HTTPException(status_code=422, detail="that agent is not in this project")
    async with _uow(request).transaction() as uow:
        task = await uow.projects.task_numbered(project.id, number)
        if task is None:
            raise HTTPException(status_code=404, detail=f"no task #{number}")
        fields: dict[str, Any] = body.model_dump(exclude_none=True, exclude={"unassign", "note"})
        if body.unassign:
            fields["owner_bot_id"] = None
        if body.note:
            line = f"you: {body.note.strip()}"
            fields["notes"] = (f"{task.notes}\n{line}" if task.notes else line)[-4_000:]
        await uow.projects.update_task(task.id, fields)
        after = await uow.projects.task(task.id)
        await uow.projects.touch(project.id)
        assert after is not None
        if after.status in CLOSED and task.status not in CLOSED:
            await close_task_requests(uow, after)
    if body.owner_bot_id is not None and body.owner_bot_id != task.owner_bot_id:
        await _tell_owner(
            request,
            body.owner_bot_id,
            project,
            after,
            _given(project, after),
            f"given:{after.updated_at.isoformat()}",
        )
    elif after.owner_bot_id is not None:
        said = _changed(project, task, after, body.note)
        if said:
            await _tell_owner(
                request, after.owner_bot_id, project, after, said, after.updated_at.isoformat()
            )
    return _task_view(after, names)
