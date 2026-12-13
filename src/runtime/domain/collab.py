"""How agents work together — the settings a project or a main agent keeps. Pure.

The numbers that used to be constants (`domain.groups.MAX_HOPS`, `DAILY_BOT_MESSAGES`,
`MAX_WAIT_HOURS`, the helper timeout) were right for a person with three bots and wrong
for a project of twelve that runs for weeks: a review loop broke after two rounds, and a
request waited six hours whatever the project needed. So each scope that runs agents —
a project, or a person's main agent and its helpers — keeps its own `CollabSettings`.

**Where a value comes from** (`resolve`): the scope's own setting, over the
organization's defaults, over the built-in defaults below. Then every number is held to
the organization's ceilings, so an admin's "no more than 8 hops anywhere" is kept
whatever a project asks for. `sources` says which of the three each value came from, so
a settings screen can show "set by your organization".

**Unknown keys are refused**, not dropped: a typo in a PATCH that silently did nothing
is worse than an error that names it.
"""

from __future__ import annotations

from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, ValidationError, field_validator

NotifyKind = Literal[
    "needs_you",
    "blocked",
    "task_done",
    "review",
    "overdue",
    "dropped",
    "routine_failed",
    "agent_replies",
]
NOTIFY_ALL: frozenset[str] = frozenset(NotifyKind.__args__)  # type: ignore[attr-defined]

Source = Literal["default", "org", "scope"]


class CollabError(ValueError):
    """Settings that cannot be saved as asked. Shown to whoever asked."""


def _hhmm(value: str) -> str:
    parts = value.split(":")
    if len(parts) != 2 or not all(p.isdigit() for p in parts):
        raise ValueError(f"{value!r} is not a time like 22:00")
    hour, minute = int(parts[0]), int(parts[1])
    if not (0 <= hour < 24 and 0 <= minute < 60):
        raise ValueError(f"{value!r} is not a time like 22:00")
    return f"{hour:02d}:{minute:02d}"


class CollabSettings(BaseModel):
    """One scope's settings. Every field has a default, so `{}` is a valid value."""

    model_config = ConfigDict(extra="forbid", frozen=True)

    # Talking between agents
    max_hops: int = Field(default=6, ge=1, le=12)
    """Replies between agents one chain may take. Task notices and system mentions do
    not count: a task's own loop is held by `max_review_rounds`."""
    daily_bot_messages: int = Field(default=60, ge=0, le=500)
    project_agents_may_ask_main: bool = False
    # Waiting
    wait_for_busy_minutes: int = Field(default=360, ge=15, le=2880)
    """How long a request waits for a busy agent before it is dropped and its asker told."""
    on_drop: Literal["tell_asker", "tell_asker_and_me"] = "tell_asker"
    interrupt_policy: Literal["queue", "interrupt"] = "queue"
    """What a person's message does to a turn an agent is doing for another agent."""
    inner_needs_person: Literal["ask_asker", "ask_me"] = "ask_asker"
    helper_timeout_minutes: int = Field(default=15, ge=1, le=120)
    max_continues: int = Field(default=3, ge=0, le=20)
    # Tasks
    stale_after_hours: int = Field(default=24, ge=0, le=336)
    """0 turns stale follow-ups off."""
    escalate_after_minutes: int = Field(default=120, ge=5, le=10080)
    max_review_rounds: int = Field(default=3, ge=1, le=10)
    task_needs_person_review: bool = False
    max_escalations_per_hour: int = Field(default=5, ge=1, le=100)
    # Notifications
    notify: frozenset[NotifyKind] = frozenset({"needs_you", "blocked", "dropped"})
    quiet_hours: tuple[str, str] | None = None
    digest: Literal["off", "morning", "evening"] = "off"
    # Long-running work
    outage_retry: bool = True
    budget_daily_cents: int | None = Field(default=None, ge=0)
    budget_monthly_cents: int | None = Field(default=None, ge=0)
    max_queue_wait_minutes: int = Field(default=10, ge=1, le=240)

    @field_validator("quiet_hours")
    @classmethod
    def _quiet(cls, value: tuple[str, str] | None) -> tuple[str, str] | None:
        if value is None:
            return None
        return (_hhmm(value[0]), _hhmm(value[1]))

    def view(self) -> dict[str, Any]:
        """JSON for the API: sets as sorted lists, so the order is stable."""
        out = self.model_dump()
        out["notify"] = sorted(self.notify)
        out["quiet_hours"] = list(self.quiet_hours) if self.quiet_hours else None
        return out


DEFAULTS = CollabSettings()
FIELDS: tuple[str, ...] = tuple(CollabSettings.model_fields)

NUMERIC: frozenset[str] = frozenset(
    name for name, f in CollabSettings.model_fields.items() if f.annotation in (int, int | None)
)
"""The fields an organization can put a ceiling on."""

RETENTION_DAYS = 90
"""How long finished requests and wakes are kept (`org_policies.collab.retention_days`)."""


PRESETS: dict[str, dict[str, Any]] = {
    "hands_off": {
        "interrupt_policy": "queue",
        "inner_needs_person": "ask_asker",
        "notify": ["needs_you", "dropped"],
        "digest": "morning",
        "stale_after_hours": 24,
    },
    "close_watch": {
        "inner_needs_person": "ask_me",
        "notify": sorted(NOTIFY_ALL),
        "task_needs_person_review": True,
        "max_hops": 4,
    },
    "fast_team": {
        "max_hops": 10,
        "daily_bot_messages": 200,
        "wait_for_busy_minutes": 60,
        "stale_after_hours": 6,
    },
}
"""One tap, then fine-tune: a preset is a patch over what the scope has now."""


def _error(exc: ValidationError) -> CollabError:
    first = exc.errors()[0]
    where = ".".join(str(p) for p in first.get("loc", ())) or "settings"
    if first.get("type") == "extra_forbidden":
        return CollabError(f"there is no setting called {where!r}")
    return CollabError(f"{where}: {first.get('msg', 'not a valid value')}")


def clean_patch(patch: dict[str, Any]) -> dict[str, Any]:
    """A scope's stored settings, checked: every key known, every value in range.

    Returns the patch as it will be stored — only the keys given, so a later change to
    a built-in default reaches every scope that never set that field.
    """
    try:
        checked = CollabSettings.model_validate(patch)
    except ValidationError as exc:
        raise _error(exc) from exc
    dumped = checked.view()
    return {k: dumped[k] for k in patch}


def clean_org(collab: dict[str, Any]) -> dict[str, Any]:
    """An organization's `collab` policy: `defaults` (a patch), `ceilings` (numbers
    for numeric fields only) and `retention_days`."""
    extra = set(collab) - {"defaults", "ceilings", "retention_days"}
    if extra:
        raise CollabError(f"there is no organization setting called {sorted(extra)[0]!r}")
    out: dict[str, Any] = {}
    if "defaults" in collab:
        out["defaults"] = clean_patch(dict(collab.get("defaults") or {}))
    if "ceilings" in collab:
        ceilings: dict[str, int] = {}
        for key, value in dict(collab.get("ceilings") or {}).items():
            if key not in NUMERIC:
                raise CollabError(f"{key!r} cannot have a ceiling")
            if not isinstance(value, int) or isinstance(value, bool) or value < 0:
                raise CollabError(f"the ceiling for {key} must be a whole number")
            ceilings[key] = value
        out["ceilings"] = ceilings
    if "retention_days" in collab:
        days = collab["retention_days"]
        if not isinstance(days, int) or isinstance(days, bool) or not 7 <= days <= 3650:
            raise CollabError("retention_days must be between 7 and 3650")
        out["retention_days"] = days
    return out


def resolve(
    scope: dict[str, Any] | None, org: dict[str, Any] | None = None
) -> tuple[CollabSettings, dict[str, Source]]:
    """A scope's settings as they apply, and where each value came from.

    Stored values that no longer validate (a field removed, a range tightened) are
    skipped one by one rather than failing the whole scope: a project whose settings
    were saved by an older version still runs, on the defaults for what changed.
    """
    org = org or {}
    sources: dict[str, Source] = dict.fromkeys(FIELDS, "default")
    merged: dict[str, Any] = {}
    for layer, label in ((org.get("defaults") or {}, "org"), (scope or {}, "scope")):
        for key, value in dict(layer).items():
            if key not in sources:
                continue
            try:
                CollabSettings.model_validate({key: value})
            except ValidationError:
                continue
            merged[key] = value
            sources[key] = label  # type: ignore[assignment]
    for key, ceiling in dict(org.get("ceilings") or {}).items():
        if key not in NUMERIC:
            continue
        current = merged.get(key, getattr(DEFAULTS, key))
        if current is None or current > ceiling:
            merged[key] = ceiling
            sources[key] = "org"
    try:
        return CollabSettings.model_validate(merged), sources
    except ValidationError:
        # A ceiling below a field's minimum: the minimum wins, the rest stands. Not the
        # built-in default, which may be far above the ceiling.
        fixed: dict[str, Any] = {}
        for key, value in merged.items():
            if _valid(key, value):
                fixed[key] = value
                continue
            floor = _floor(key)
            if floor is not None and _valid(key, floor):
                fixed[key] = floor
        return CollabSettings.model_validate(fixed), sources


def _floor(key: str) -> Any:
    """A numeric field's lowest allowed value (its `ge`), if it has one."""
    if key not in NUMERIC:
        return None
    for rule in CollabSettings.model_fields[key].metadata:
        ge = getattr(rule, "ge", None)
        if ge is not None:
            return ge
    return None


def _valid(key: str, value: Any) -> bool:
    try:
        CollabSettings.model_validate({key: value})
    except ValidationError:
        return False
    return True


def apply_preset(current: dict[str, Any], preset: str) -> dict[str, Any]:
    if preset not in PRESETS:
        raise CollabError(f"there is no preset called {preset!r}")
    return clean_patch({**current, **PRESETS[preset]})


def in_quiet_hours(settings: CollabSettings, hhmm: str) -> bool:
    """Whether a local time like "23:15" falls in the scope's quiet hours, which may
    wrap past midnight ("22:00" to "07:00")."""
    if settings.quiet_hours is None:
        return False
    start, end = settings.quiet_hours
    now = _hhmm(hhmm)
    if start <= end:
        return start <= now < end
    return now >= start or now < end
