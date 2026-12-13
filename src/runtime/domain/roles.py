"""Roles and permissions in a project — who may do what there. Pure.

A project is run like a company's. Its **lead** runs it: hires agents into it, gives
them their roles, writes their briefs, hands out the work on the project's task board and
keeps the project's description and instructions. Its **members** do the work: they take
tasks, move their own along and add to the board. Its **reviewers** sign work off: a task
sent to review waits for one of them to pass it (done) or send it back.

What each role may do is a set of named **permissions** (`DEFAULTS`). A project can change
them for itself (`bot_projects.permissions`, migration 068): `{"member": {"create_tasks":
false}}` takes one from members there, `{"reviewer": {"assign_tasks": true}}` gives one.
A **main agent** is above every project and may do everything in any of them; the person
may do everything everywhere. Deleting still waits for the person, whatever a permission
says (`domain.bots.DESTRUCTIVE_ACTIONS`).

Nothing here reads the database; the callers pass rows.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any, Literal

from runtime.domain.levels import MAIN, level_of

Role = Literal["lead", "member", "reviewer"]
ROLES: tuple[Role, ...] = ("lead", "member", "reviewer")

ROLE_MEANING: dict[str, str] = {
    "lead": "runs the project: hires, gives roles and briefs, hands out and tracks the work",
    "member": "does the project's work: takes tasks, moves them along, reports on them",
    "reviewer": "signs the project's work off: passes a task sent to review, or sends it back",
}

Permission = Literal[
    "manage_project",
    "hire_agents",
    "assign_roles",
    "edit_briefs",
    "remove_agents",
    "create_tasks",
    "assign_tasks",
    "update_any_task",
    "review_tasks",
]

PERMISSIONS: dict[str, str] = {
    "manage_project": "change the project's description and instructions",
    "hire_agents": "hire new agents into the project",
    "assign_roles": "give the project's agents their roles",
    "edit_briefs": "rewrite the briefs and memory of the project's agents",
    "remove_agents": "delete the project's agents (the person still approves each)",
    "create_tasks": "add tasks to the board",
    "assign_tasks": "give a task to any agent, and take one off them",
    "update_any_task": "move or edit anyone's task, not only one's own",
    "review_tasks": "pass a task in review (done) or send it back",
}

DEFAULTS: dict[str, frozenset[str]] = {
    "lead": frozenset(PERMISSIONS),
    "member": frozenset({"create_tasks"}),
    "reviewer": frozenset({"create_tasks", "review_tasks"}),
}

TASK_STATUSES = ("todo", "doing", "review", "done", "blocked", "cancelled")
CLOSED = frozenset({"done", "cancelled"})
"""A task in one of these is off the board's open work: finished, or dropped."""
STATUS_WORDS = {
    "todo": "to do",
    "doing": "in progress",
    "review": "in review",
    "done": "done",
    "blocked": "blocked",
    "cancelled": "cancelled",
}


def role_of(bot: Any) -> str:
    role = getattr(bot, "role", "member")
    return role if role in ROLES else "member"


def granted(role: str, overrides: Mapping[str, Any] | None = None) -> frozenset[str]:
    """What a role may do in a project: the defaults, with the project's changes."""
    out = set(DEFAULTS.get(role, DEFAULTS["member"]))
    for name, on in dict((overrides or {}).get(role) or {}).items():
        if name not in PERMISSIONS:
            continue
        if on:
            out.add(name)
        else:
            out.discard(name)
    return frozenset(out)


def table(overrides: Mapping[str, Any] | None = None) -> dict[str, list[str]]:
    """Every role's permissions in a project, for the app and the API."""
    return {role: sorted(granted(role, overrides)) for role in ROLES}


def clean(overrides: Mapping[str, Any]) -> dict[str, dict[str, bool]]:
    """A project's changes, as stored: known roles and permissions only, and only where
    they differ from the defaults."""
    out: dict[str, dict[str, bool]] = {}
    for role, changes in overrides.items():
        if role not in ROLES or not isinstance(changes, Mapping):
            continue
        kept = {
            name: bool(on)
            for name, on in changes.items()
            if name in PERMISSIONS and bool(on) != (name in DEFAULTS[role])
        }
        if kept:
            out[role] = kept
    return out


def may(
    bot: Any, permission: str, project_id: Any, overrides: Mapping[str, Any] | None = None
) -> bool:
    """Whether `bot` may do `permission` in the project `project_id`: a main agent in any
    project; anyone else only in its own, as far as its role there allows."""
    if level_of(bot) == MAIN:
        return True
    if project_id is None or getattr(bot, "project_id", None) != project_id:
        return False
    return permission in granted(role_of(bot), overrides)


def refusal(bot: Any, permission: str) -> str:
    """Why `bot` may not, in words for its step log."""
    if getattr(bot, "project_id", None) is None:
        return f"you are in no project, so you cannot {PERMISSIONS[permission]}"
    return (
        f"as the project's {role_of(bot)} you may not {PERMISSIONS[permission]}; ask its lead, "
        "a main agent or your person"
    )
