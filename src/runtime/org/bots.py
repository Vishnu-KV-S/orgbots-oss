"""Bots, as the graph and the API see them.

Two things live here.

**`bot_actor_spec`** — what a bot *is* to the runtime: an `LLM_AGENT` running
`bot_agent@1`, allowed the two browser tools, the terminal's three, connector calls and
web search, and nothing else, on DeepSeek. The spec is
the same for every bot; what differs between them (name, instructions, memory) is
conversation state read at run time, not authority. So editing a bot's instructions
never republishes its actor, and "what was this run allowed to do" has the same answer
for every bot.

**`BotService`** — the conversation, through the narrow set of operations a run needs:
read the recent conversation, append activity with a deterministic id, park an action
for approval, check whether the person pressed Stop — and a bot's memory and brief:
what comes to mind for this conversation, remembering, forgetting, searching, the
diary line at the end of a turn, and revising a brief (its own, or a helper's). A node
reaches it through `node.org.bots`, the same route every M1 service takes.

Nothing here calls a model or the browser. Those go through the gateways.
"""

from __future__ import annotations

import dataclasses
import datetime as dt
import re
import uuid
from dataclasses import dataclass
from typing import Any

from runtime.domain.bot_memory import (
    DUPLICATE_SIMILARITY,
    MAX_MEMORIES,
    BotBrief,
    BriefPatch,
    Memory,
    Recollection,
    brief_changes,
    canonical,
    clean_memory,
    clean_name,
    fact_key,
    find_duplicate,
    memory_id,
    replaced_by,
    revision_id,
    search,
    select_for_prompt,
    select_shared,
    select_team,
    similarity,
    to_forget,
)
from runtime.domain.bots import (
    BOT_DELEGATION,
    CHOSEN_THINK_TIER,
    CHOSEN_TIER,
    MAX_HELPER_DEPTH,
    MAX_HELPERS,
    MAX_HISTORY_MESSAGES,
    MAX_STEPS,
    BotRule,
    actor_name_for,
    helper_id,
    message_id,
    pending_id,
    source_of,
)
from runtime.domain.collab import CollabSettings
from runtime.domain.enums import LIVE_RUN_STATUSES, ActorKind, RunStatus, WorkClass
from runtime.domain.files import ago
from runtime.domain.groups import MAX_MEMBERS
from runtime.domain.hashing import canonical_hash
from runtime.domain.ids import ActorId, CorrelationId, OrganizationId, RunId
from runtime.domain.ledger import HISTORY as LEDGER_HISTORY
from runtime.domain.ledger import SCAN as LEDGER_SCAN
from runtime.domain.ledger import Entry as LedgerEntry
from runtime.domain.ledger import read as read_ledger
from runtime.domain.levels import MAIN, PERSONAL, level_of, may_read
from runtime.domain.members import computer_profile
from runtime.domain.platform import LLM_PROVIDERS, Limits
from runtime.domain.roles import (
    CLOSED,
    PERMISSIONS,
    ROLE_MEANING,
    ROLES,
    STATUS_WORDS,
    TASK_STATUSES,
    granted,
    may,
    refusal,
    role_of,
)
from runtime.domain.specs import ActorSpec, Ceilings, ModelProfile, ModelProfiles
from runtime.domain.vault import CredentialField, VaultOption, site_of
from runtime.domain.vault import request_id as credential_request_id
from runtime.org.attention import may_push
from runtime.org.attention import refresh as attention_refresh
from runtime.org.collab import settings_for
from runtime.org.department import FLASH, PRO
from runtime.org.inbox import KIND_BOT_CONTINUE, InboxService, dedupe_key
from runtime.org.requests import RequestService
from runtime.persistence.repositories.bots import (
    BotMemoryRow,
    BotMessageRow,
    BotPendingRow,
    BotRow,
)
from runtime.persistence.repositories.models import CatalogModel
from runtime.persistence.repositories.vault import CredentialRequestRow, VaultEntryRow
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory

BOT_GRAPH = "bot_agent@1"
BROWSER_TOOLS = frozenset({"browser.observe@1", "browser.act@1"})
TERMINAL_TOOLS = frozenset({"terminal.run@1", "workspace.read@1", "workspace.write@1"})
"""The shell and the shared workspace on the computer (`gateway.builtin.terminal`)."""
CONNECTOR_TOOLS = frozenset({"connector.call@1"})
"""Tools on MCP servers the organization connected (`gateway.builtin.connectors`)."""
SEARCH_TOOLS = frozenset({"web.search@1"})
"""A bot's `web_search` (`graphs.bot_agent.search`): DeepSeek searches on its own
server, which the model gateway offers only to an actor whose spec holds this."""

_STEP_PROFILE = ModelProfile(
    provider="deepseek",
    model=PRO,
    # A reply can be a whole report, and a step carries its plan and notes besides;
    # cut off at 2,000 tokens it was half a JSON object, malformed twice, and the turn
    # ended. The cap is a ceiling, not a target: only the tokens written are billed
    # (and the reservation for the rest is returned when the call ends).
    max_output_tokens=32_000,
    temperature=0.0,
    input_cents_per_mtok=66,
    output_cents_per_mtok=198,
    # The usual step: a structured decision made many times a turn, answered straight
    # off. Thinking is the `think` tier's, for the steps that need it.
    thinking=False,
    effort="high",
)
"""The `normal` tier — most steps. Which tier a step gets is the graph's call
(`graphs.bot_agent.tiers`), from how the turn is going."""

_QUICK_PROFILE = ModelProfile(
    provider="deepseek",
    model=FLASH,
    max_output_tokens=16_000,
    temperature=0.0,
    input_cents_per_mtok=22,
    output_cents_per_mtok=66,
    thinking=False,
    effort="high",
)
"""The `quick` tier: a third of the price and faster, for a step with little to decide —
a "hi", waiting on a slow page, reading on down one."""

_THINK_PROFILE = ModelProfile(
    provider="deepseek",
    model=PRO,
    # Room for the reasoning and the answer: thinking tokens count against the cap.
    max_output_tokens=64_000,
    temperature=0.0,
    input_cents_per_mtok=66,
    output_cents_per_mtok=198,
    thinking=True,
    effort="max",
)
"""The `think` tier: the bot is stuck — going round in circles, an action failing, its
last decision unreadable — or planning a task its person had to ask for twice."""

_SEARCH_PROFILE = _STEP_PROFILE.model_copy(
    update={
        "max_output_tokens": 8_000,
        # Thinking off, for the reason `org.department._pro` gives: a search pauses the
        # turn, and a thinking block handed back on the resume is refused.
        "thinking": False,
        "web_search": True,
    }
)
"""The `search` tier: one call that searches the web and answers a how-to question —
the bot's `web_search`, never a step's decision."""

BOT_TIERS = {"quick": _QUICK_PROFILE, "think": _THINK_PROFILE, "search": _SEARCH_PROFILE}

_SUMMARY_PROFILE = ModelProfile(
    provider="deepseek",
    model=FLASH,
    max_output_tokens=8_000,
    temperature=0.0,
    input_cents_per_mtok=22,
    output_cents_per_mtok=66,
    thinking=False,
    effort="low",
)


VISION_MODEL = "deepseek-flash"
"""The DeepSeek model that takes images. Must stay in `gateway.providers.VISION_MODELS`."""

_LOOK_PROFILE = ModelProfile(
    provider="deepseek",
    model=VISION_MODEL,
    max_output_tokens=4_000,
    temperature=0.0,
    # Peak-hour list prices, so the ledger never under-counts: $0.30 in, $1.20 out per
    # million tokens. An image is at most 1,024 tokens — a look is a few hundredths of
    # a cent.
    input_cents_per_mtok=30,
    output_cents_per_mtok=120,
    # One question about one screenshot while a person watches the bot work: answered
    # straight off, like the step itself.
    thinking=False,
    effort="low",
)
"""Bots' vision (`look`). `deepseek-flash` is the DeepSeek model that reads images —
`deepseek-v4-pro`, which makes the bot's decisions, does not — so a bot's screenshots go
to the same vendor, through the same key, as everything else it does."""


PROVIDER_EFFORTS: dict[str, tuple[str, ...]] = {p.name: p.efforts for p in LLM_PROVIDERS}
"""The providers a catalog model may name — every vendor `gateway.providers` registers
(`domain.platform.LLM_PROVIDERS`) — and the efforts each reads, in the order a person is
offered them. DeepSeek reads low, high and max (`gateway.providers.deepseek_provider`);
a vendor with no effort dial offers one, which it ignores."""

CATALOG_SEED = (
    {
        "name": "DeepSeek V4 Pro",
        "description": "For complex work and everyday tasks",
        "provider": "deepseek",
        "model": PRO,
        "efforts": ["low", "high", "max"],
        "default_effort": "high",
        "is_default": True,
        "input_cents_per_mtok": 66,
        "output_cents_per_mtok": 198,
    },
    {
        "name": "DeepSeek V4 Flash",
        "description": "Fastest for quick answers",
        "provider": "deepseek",
        "model": FLASH,
        "efforts": ["low", "high", "max"],
        "default_effort": "high",
        "input_cents_per_mtok": 22,
        "output_cents_per_mtok": 66,
    },
)
"""What an organization's catalog starts as: the two models every bot ran on before
there was one, at the prices `_STEP_PROFILE` and `_QUICK_PROFILE` carry."""


def builtin_prices() -> tuple[dict[str, object], ...]:
    """Every model the runtime itself calls, at the price it carries: the catalog an
    organization starts with, and the tiers no catalog lists — vision (`look`), the
    summaries, the departments'. A hosted runtime bills a customer's call on the
    platform's key at no less than these (`gateway.models._platform_priced`)."""
    from runtime.org.department import _FLASH_PROFILE, _PRO_PROFILE

    profiles = (
        _STEP_PROFILE,
        _QUICK_PROFILE,
        _THINK_PROFILE,
        _SEARCH_PROFILE,
        _SUMMARY_PROFILE,
        _LOOK_PROFILE,
        _PRO_PROFILE,
        _FLASH_PROFILE,
    )
    return (
        *CATALOG_SEED,
        *(
            {
                "provider": p.provider,
                "model": p.model,
                "input_cents_per_mtok": p.input_cents_per_mtok,
                "output_cents_per_mtok": p.output_cents_per_mtok,
            }
            for p in profiles
        ),
    )


def chosen_profiles(model: CatalogModel, effort: str | None) -> dict[str, ModelProfile]:
    """The tiers a bot's pick adds to its spec: its usual steps on the picked model at
    the picked effort (the model's default when none), and its stuck steps on the same
    model thinking, at the most effort the model offers."""
    usual = effort if effort in model.efforts else model.default_effort
    hardest = model.efforts[-1] if model.efforts else usual
    base = ModelProfile(
        provider=model.provider,
        model=model.model,
        max_output_tokens=_STEP_PROFILE.max_output_tokens,
        temperature=0.0,
        input_cents_per_mtok=model.input_cents_per_mtok,
        output_cents_per_mtok=model.output_cents_per_mtok,
        thinking=model.thinking,
        effort=usual,
    )
    return {
        CHOSEN_TIER: base,
        CHOSEN_THINK_TIER: base.model_copy(
            update={
                "thinking": True,
                "effort": hardest,
                "max_output_tokens": _THINK_PROFILE.max_output_tokens,
            }
        ),
    }


async def chosen_for(uow: UnitOfWork, bot: BotRow) -> dict[str, ModelProfile]:
    """A bot's picked-model tiers, or none when it chooses for itself — or its pick is
    no longer offered (disabled, or another organization's)."""
    if bot.model_id is None:
        return {}
    model = await uow.models.get(bot.model_id)
    if model is None or not model.enabled or model.organization_id != bot.organization_id:
        return {}
    return chosen_profiles(model, bot.effort)


def bot_actor_spec(actor_name: str, chosen: dict[str, ModelProfile] | None = None) -> ActorSpec:
    """What every bot is to the runtime. `chosen` adds the tiers of a model its person
    picked (`chosen_profiles`); a bot without a pick gets exactly the spec, and the
    spec hash, it always had."""
    return ActorSpec(
        name=actor_name,
        kind=ActorKind.LLM_AGENT,
        graph_ref=BOT_GRAPH,
        allowed_tools=BROWSER_TOOLS | TERMINAL_TOOLS | CONNECTOR_TOOLS | SEARCH_TOOLS,
        ceilings=Ceilings(
            # Derived from MAX_STEPS, because the step budget is what a turn is meant
            # to stop on: it ends with a progress report and carries on. A ceiling
            # below it ends the turn as a failure instead. Every pass looks before it
            # acts — two tool calls, observe and act — and makes one model call that
            # may need one corrective retry; the slack covers a resumed turn's parked
            # action and a fill. (It was 40 tool calls, which a busy turn hit at about
            # step 20.)
            # Four a step at most: the decision, a corrective retry, Auto Review's
            # check of a risky step (`domain.review`) when the person has it on, and a
            # glance — the screen described for a stuck step (`look.glance`), which
            # also reads the screen once more.
            max_llm_calls=4 * MAX_STEPS + 12,
            max_tool_calls=3 * MAX_STEPS + 12,
            max_wall_clock_s=1_800.0,
            max_cost_cents=300,
        ),
        model_profiles=ModelProfiles(
            profiles={
                WorkClass.WORK: _STEP_PROFILE,
                WorkClass.SUMMARIZATION: _SUMMARY_PROFILE,
                WorkClass.PERCEPTION: _LOOK_PROFILE,
            },
            work_tiers={**BOT_TIERS, **(chosen or {})},
        ),
    )


KEEP_SCREENSHOTS = 100
"""Screenshots kept per bot for the chat. At tens of kilobytes each, a few megabytes a
bot; a message whose picture has aged out says so rather than breaking."""


async def _agent_slot(
    uow: UnitOfWork,
    organization_id: OrganizationId,
    *,
    refused: type[Exception] | None = None,
    instead: str = "an agent the project already has",
) -> None:
    """Refuses one more agent past the plan's — helpers count as agents too."""
    plan = await uow.platform.effective_plan(organization_id)
    limits = Limits.of(plan.limits) if plan else Limits(monthly_ai_cents=0)
    if limits.max_agents is None:
        return
    _, agents = await uow.platform.counts(organization_id)
    if agents >= limits.max_agents:
        raise (refused or ProjectRefusedError)(
            f"the plan has room for {limits.max_agents} agents and they're all in use; "
            f"your person can upgrade under Settings → Billing, or give the work to {instead}"
        )


class HelperRefusedError(Exception):
    """A helper the limits do not allow. The message is shown to the bot."""


@dataclass(frozen=True, slots=True)
class TaskChange:
    """A task added or moved, and who should hear of it: agents, each with what to be
    told (sent by the turn, as a message from the agent that moved it), and the person
    when it is worth a notification (`alert`)."""

    task: Any
    project: Any
    notices: list[tuple[Any, str, bool]]
    """(agent, what it is told, whether it needs a turn for it)."""
    alert: str
    line: str


async def close_or_hand_over(uow: Any, gone: BotRow) -> str | None:
    """When the last bot of a team is deleted: a project agent's files go to its
    project's lead — or another of its agents — as a departing employee's work is handed
    over; anyone else's go to the trash with it. Returns who took them, if anyone."""
    if await uow.bots.team(gone.team_id):
        return None
    if gone.project_id is not None:
        team = [b for b in await uow.bots.in_project(gone.project_id) if b.team_id != gone.team_id]
        heirs = sorted(
            (b for b in team if b.parent_bot_id is None),
            key=lambda b: role_of(b) != "lead",
        )
        if heirs:
            folder = "/from-" + re.sub(r"[^a-z0-9]+", "-", gone.name.lower()).strip("-")
            if await uow.files.hand_over(gone.team_id, heirs[0].team_id, folder):
                return str(heirs[0].name)
            return None
    await uow.files.close_team(gone.team_id)
    return None


def _task_key(title: str) -> str:
    """A task's title as two tasks are the same by: case, spacing and punctuation aside."""
    return " ".join(re.sub(r"[^\w]+", " ", title.lower()).split())


_REVIEW_TASK = re.compile(r"\s*(?:re-?)?(?:review|proofread|check)\b", re.IGNORECASE)
"""A task that is only the review of another: refused — review is a status."""


def _assigned(task: Any, project: Any, by: Any) -> str:
    due = f" Due {task.due_at:%d %b}." if task.due_at else ""
    detail = f" {task.detail}" if task.detail else ""
    return (
        f'{by.name} gave you task #{task.number} on the "{project.name}" board: '
        f"{task.title}.{detail}{due} You own it: set status = doing with update_task "
        f"(ticket = {task.number}) when you start, add notes as you go, and status = review "
        "when it is ready — or blocked, with notes saying why."
    )


EVERYONE = frozenset({"everyone", "everybody", "all", "all agents", "*"})
"""What `stop_bot` takes for every agent a bot may stop."""


@dataclass(frozen=True, slots=True)
class Stopped:
    """One agent `stop_agents` stopped, and what it was doing then."""

    name: str
    was_working: bool
    dropped: int
    """Messages and check-ins it had waiting, now dropped."""
    asks: int
    """Open asks to it or from it, now cancelled."""


class ProjectRefusedError(Exception):
    """A project action a bot may not take, or one that names nothing. Told to the bot."""


class BriefLockedError(Exception):
    """The person locked this brief; no bot may change it. Shown to the bot."""


def as_memory(row: BotMemoryRow) -> Memory:
    return Memory(
        id=row.id,
        kind=row.kind,
        content=row.content,
        importance=row.importance,
        pinned=row.pinned,
        created_at=row.created_at,
        last_recalled_at=row.last_recalled_at,
        recall_count=row.recall_count,
        source_kind=row.source_kind,
        source_name=row.source_name,
        subject=row.subject,
        aspect=row.aspect,
        invalid_at=row.invalid_at,
        source_ref=dict(row.source_ref or {}),
        reviewed_at=row.consolidated_at,
    )


def brief_of(bot: Any) -> BotBrief:
    """A row's brief, tolerant of anything a person or an old version stored."""
    try:
        return BotBrief.model_validate(getattr(bot, "brief", None) or {})
    except ValueError:
        return BotBrief(notes=str(getattr(bot, "brief", "")))


@dataclass(frozen=True, slots=True)
class Remembered:
    memory_id: uuid.UUID
    outcome: str
    """`saved`, `merged` (it already knew this — the old memory got stronger),
    `replaced` (a newer fact about the same subject and aspect: the old one is history),
    `revised`, or `unknown` (a revise naming a memory it does not have)."""


@dataclass(frozen=True, slots=True)
class BriefChange:
    brief: BotBrief
    rev: int | None
    changed: list[str]


async def write_brief(
    uow: UnitOfWork,
    bot_id: uuid.UUID,
    brief: BotBrief,
    *,
    revision: uuid.UUID,
    editor_kind: str,
    editor_bot_id: uuid.UUID | None = None,
    editor_name: str = "",
    reason: str = "",
    changed: list[str] | None = None,
) -> int | None:
    """Every brief write goes through here, so every one leaves a revision."""
    return await uow.bots.set_brief(
        bot_id,
        brief.model_dump(),
        revision_id=revision,
        editor_kind=editor_kind,
        editor_bot_id=editor_bot_id,
        editor_name=editor_name,
        reason=reason,
        changed=changed if changed is not None else brief_changes(BotBrief(), brief),
    )


async def store_memory(
    uow: UnitOfWork,
    bot_id: uuid.UUID,
    *,
    new_id: uuid.UUID,
    content: str,
    kind: str,
    importance: int,
    source_kind: str,
    source_name: str = "",
    pinned: bool = False,
    subject: str = "",
    aspect: str = "",
    source_ref: dict[str, Any] | None = None,
) -> Remembered:
    """Save a memory. A fact about a subject · aspect replaces the current one about the
    same thing (kept as history); anything else consolidates with a near-duplicate.
    Then forget past the cap."""
    content = clean_memory(content)
    subject, aspect = clean_name(subject), clean_name(aspect)
    existing = [as_memory(r) for r in await uow.bots.memories(bot_id)]
    subject = canonical(existing, subject) if subject else subject
    if any(m.id == new_id for m in existing):
        return Remembered(new_id, "saved")
    old = replaced_by(existing, subject, aspect)
    same = (
        next((m for m in old if similarity(m.content, content) >= DUPLICATE_SIMILARITY), None)
        if old
        else None
        if fact_key(subject, aspect)
        else find_duplicate(existing, kind, content)
    )
    if same is not None:
        await uow.bots.reinforce_memory(bot_id, same.id, importance)
        if len(content) > len(same.content):
            await uow.bots.update_memory(bot_id, same.id, {"content": content})
        return Remembered(same.id, "merged")
    await uow.bots.add_memory(
        new_id,
        bot_id,
        kind=kind,
        content=content,
        importance=importance,
        pinned=pinned,
        source_kind=source_kind,
        source_name=source_name,
        subject=subject,
        aspect=aspect,
        source_ref=source_ref,
    )
    await uow.bots.supersede_memories(bot_id, [m.id for m in old], new_id)
    doomed = to_forget(existing, dt.datetime.now(dt.UTC), cap=MAX_MEMORIES - 1)
    await uow.bots.delete_memories(bot_id, [m.id for m in doomed])
    return Remembered(new_id, "replaced" if old else "saved")


async def store_team_memory(
    uow: UnitOfWork,
    project_id: uuid.UUID,
    *,
    new_id: uuid.UUID,
    content: str,
    importance: int,
    author: Any,
    subject: str = "",
    aspect: str = "",
    source_ref: dict[str, Any] | None = None,
) -> Remembered:
    """Record something for the whole project: a newer fact about the same subject ·
    aspect replaces the current one, whoever recorded it; the same thing said again
    is not stored twice."""
    content = clean_memory(content)
    subject, aspect = clean_name(subject), clean_name(aspect)
    existing = [team_memory_of(r) for r in await uow.projects.team_memories(project_id)]
    subject = canonical(existing, subject) if subject else subject
    if any(m.id == new_id for m in existing):
        return Remembered(new_id, "saved")
    old = replaced_by(existing, subject, aspect)
    pool = old if fact_key(subject, aspect) else existing
    same = next((m for m in pool if similarity(m.content, content) >= DUPLICATE_SIMILARITY), None)
    if same is not None:
        return Remembered(same.id, "merged")
    await uow.projects.add_team_memory(
        new_id,
        project_id,
        content=content,
        importance=importance,
        author_bot_id=getattr(author, "id", None),
        author_name=getattr(author, "name", "") or "",
        subject=subject,
        aspect=aspect,
        source_ref=source_ref,
    )
    await uow.projects.supersede_team_memories(project_id, [m.id for m in old], new_id)
    return Remembered(new_id, "replaced" if old else "saved")


def team_memory_of(row: Any) -> Memory:
    return Memory(
        id=row.id,
        kind="fact",
        content=row.content,
        importance=row.importance,
        pinned=False,
        created_at=row.created_at,
        last_recalled_at=None,
        source_kind="team",
        source_name=row.author_name,
        subject=row.subject,
        aspect=row.aspect,
        invalid_at=row.invalid_at,
        source_ref=dict(row.source_ref or {}),
    )


async def stale_sources(uow: UnitOfWork, memories: list[Memory]) -> frozenset[uuid.UUID]:
    """The memories read from a file that has a newer version now — what to re-read
    before relying on (the provenance check, PACMI/MAP-Graph style, made at recall)."""
    out: set[uuid.UUID] = set()
    seen: dict[tuple[str, str], int | None] = {}
    for m in memories:
        ref = m.source_ref or {}
        path, team, version = ref.get("file"), ref.get("team"), ref.get("version")
        if not (path and team and version):
            continue
        key = (str(team), str(path))
        if key not in seen:
            try:
                live = await uow.files.live_by_path(uuid.UUID(str(team)), str(path))
            except ValueError:
                live = None
            seen[key] = None if live is None else live.version
        now_at = seen[key]
        if now_at is not None and now_at > int(str(version)):
            out.add(m.id)
    return frozenset(out)


async def publish_bot_actor(
    uow: UnitOfWork, organization_id: OrganizationId, actor_name: str
) -> None:
    """Create a bot's actor, in the caller's transaction, at version 1.

    `Registrar.publish_actor` does the same for a person's bot; this is the copy a run
    can reach, because a helper is created from inside one and `runtime.org` may not
    import the runtime layer. It stays narrow on purpose: **the spec is always
    `bot_actor_spec` and the delegation limits always `BOT_DELEGATION`**, so a run that
    creates a helper chooses its name and nothing about what it may do. That is why
    this is not the config-plane write ARCHITECTURE.md keeps out of the worker — no
    run can use it to widen anything.
    """
    spec = bot_actor_spec(actor_name)
    actor_id = ActorId(uuid.uuid5(uuid.NAMESPACE_URL, f"botactor:{organization_id}:{actor_name}"))
    await uow.actors.create_actor(actor_id, organization_id, actor_name, spec.kind.value)
    version_id = await uow.actors.add_version(
        actor_id, 1, spec.model_dump(mode="json"), canonical_hash(spec)
    )
    await uow.actors.set_active_version(actor_id, version_id)
    await uow.actors.set_delegation(organization_id, actor_name, dict(BOT_DELEGATION))


async def refresh_bot_actor(
    uow: UnitOfWork,
    organization_id: OrganizationId,
    actor_name: str,
    chosen: dict[str, ModelProfile] | None = None,
) -> int | None:
    """Bring a bot's actor up to today's `bot_actor_spec`. Returns the new version, or
    `None` when it was already current.

    Every bot runs the same spec, so when the spec changes — a ceiling raised, a tool
    added — every bot published before the change is running the old one, and keeps
    running it: the spec is frozen into each actor version. This publishes the next
    version for a stale actor, in the caller's transaction. It is the same narrow
    write as `publish_bot_actor`: the spec is always `bot_actor_spec`, so it can only
    move a bot to what a new bot gets, never widen one.

    `chosen` is the bot's picked-model tiers (`chosen_for`): a pick is part of what the
    bot is, so a refresh that left it out would quietly undo it.

    In-flight runs are unaffected — a run's spec was frozen at admission.
    """
    spec = bot_actor_spec(actor_name, chosen)
    wanted = canonical_hash(spec)
    current = await uow.actors.resolve_active(organization_id, actor_name)
    if current.spec_hash == wanted:
        return None
    version = current.version + 1
    version_id = await uow.actors.add_version(
        current.actor_id, version, spec.model_dump(mode="json"), wanted
    )
    await uow.actors.set_active_version(current.actor_id, version_id)
    return version


async def _audience(uow: UnitOfWork, bot: Any) -> uuid.UUID | None:
    """Whose devices hear about a bot: whoever last wrote to it (a team bot's
    conversation is shared), else its owner; None — every device — without members."""
    speaker = await uow.bots.last_speaker(bot.id)
    return speaker or getattr(bot, "owner_member_id", None)


READ_CHAT_MESSAGES = 30
"""How much of another bot's conversation one read_chat shows."""
MAX_OVERVIEW_PROJECTS = 20
MAX_OVERVIEW_BOTS = 15


def routine_outcome(status: str) -> str:
    """A routine turn's end, in the routine history's words (C5)."""
    if status in ("replied", "noted", "checking_back", "asked_person"):
        return "replied"
    if status in ("stopped", "superseded"):
        return "stopped"
    if status in ("continuing",):
        return "working"
    if status in ("awaiting_approval", "awaiting_credentials", "human_needed"):
        return "waiting"
    return "failed"


async def close_task_requests(uow: UnitOfWork, task: Any) -> None:
    """A task closed: hand-offs and notices about it are finished. When it was
    cancelled, an owner still working on it is stopped (E4) — "cancelled" means stop,
    not "read this when you are done"."""
    for request in await uow.requests.working_on_task(task.id):
        if task.status == "cancelled":
            await RequestService.cancel_in(uow, request)
        else:
            await uow.requests.move(request.id, "done", reason="task done")
    if task.status == "cancelled" and task.owner_bot_id is not None:
        owner = await uow.bots.get(task.owner_bot_id)
        if owner is not None and owner.last_run_id is not None:
            link = await uow.bots.run_link(owner.last_run_id)
            current = await uow.requests.get(link.request_id) if link and link.request_id else None
            if current is not None and current.task_id == task.id:
                await uow.bots.set_flags(owner.id, stop_requested=True)


async def _working_for(uow: UnitOfWork, bot: Any, run_id: Any) -> str:
    """ "Writer", or "Writer (for Chief)" when the run is working on another agent's
    request — so a push says whose work is waiting on the person."""
    link = await uow.bots.run_link(uuid.UUID(str(run_id)))
    if link is None or link.request_id is None:
        return str(bot.name)
    request = await uow.requests.get(link.request_id)
    asker = await uow.bots.get(request.from_bot_id) if request and request.from_bot_id else None
    return f"{bot.name} (for {asker.name})" if asker is not None else str(bot.name)


def _one_line(text: str, limit: int) -> str:
    flat = " ".join(text.split())
    return flat if len(flat) <= limit else flat[: limit - 1] + "…"


MAX_BOARD_TASKS = 15
"""Open tasks shown in a project agent's prompt; the rest are counted."""
MAX_CLOSED_SHOWN = 5
"""Closed tasks named in a project agent's prompt, the latest first."""


def _board_lines(tasks: list[Any], team: list[BotRow], bot: BotRow | None = None) -> str:
    """A project's task board as a bot reads it: open work first, the bot's own marked."""
    names = {b.id: b.name for b in team}
    open_ = [t for t in tasks if t.status not in CLOSED]
    done = len(tasks) - len(open_)
    if not tasks:
        return (
            "  The task board is empty. create_task adds one (ticket = title, owner, detail, "
            "due_in_days); update_task moves one (ticket = its number, status, notes). Review "
            "is a stage of a task (status = review), not a task of its own."
        )
    out = [
        f"  The task board ({len(open_)} open, {done} closed) — create_task adds, update_task "
        "(ticket = its number) moves. Review is a stage of a task (status = review), not a "
        "task of its own: the owner sends it, a reviewer passes it or sends it back:"
    ]
    for t in open_[:MAX_BOARD_TASKS]:
        who = names.get(t.owner_bot_id, "unassigned") if t.owner_bot_id else "unassigned"
        if bot is not None and t.owner_bot_id == bot.id:
            who = "YOU"
        due = f", due {t.due_at:%d %b}" if t.due_at else ""
        last = t.notes.strip().splitlines()[-1] if t.notes.strip() else ""
        out.append(
            f"    #{t.number} [{STATUS_WORDS[t.status]}] {t.title} — {who}{due}"
            + (f" — last note: {last[:140]}" if last else "")
        )
    if len(open_) > MAX_BOARD_TASKS:
        out.append(f"    … and {len(open_) - MAX_BOARD_TASKS} more open")
    closed = [t for t in tasks if t.status in CLOSED][:MAX_CLOSED_SHOWN]
    if closed:
        # So that cleaning the board up starts from what is on it — not a guess that
        # reopens finished work.
        out.append(
            "  Recently closed (reopen one only if its work really has to be done again): "
            + "; ".join(
                f"#{t.number} [{STATUS_WORDS[t.status]}] {_one_line(t.title, 60)}" for t in closed
            )
        )
    return "\n".join(out)


async def _is_working(uow: UnitOfWork, b: BotRow) -> bool:
    """Whether the bot's latest run is still going (queued, running or waiting on a helper)."""
    if b.last_run_id is None:
        return False
    run = await uow.runs.get(RunId(b.last_run_id))
    if run is None:
        return False
    try:
        return RunStatus(str(run.status)) in LIVE_RUN_STATUSES
    except ValueError:
        return False


def _named(b: BotRow) -> str:
    return f"{b.name}{f' ({b.label})' if b.label else ''} [{str(b.id)[:6]}]"


MAX_CACHED_OVERVIEWS = 256
"""Main-bot overviews kept by run (`BotService.project_context`); the oldest goes first."""


def _ago(when: dt.datetime, now: dt.datetime) -> str:
    seconds = max(0, int((now - when).total_seconds()))
    for size, unit in ((86_400, "d"), (3_600, "h"), (60, "m")):
        if seconds >= size:
            return f"{seconds // size}{unit} ago"
    return "just now"


class BotService:
    def __init__(
        self,
        uow_factory: UnitOfWorkFactory,
        *,
        inbox: InboxService | None = None,
        max_chunks: int = 1,
        plan_limits: bool = False,
    ) -> None:
        self._uow = uow_factory
        self._plan_limits = plan_limits
        """The hosted edition's plans cap agents (`PlatformService.check_agent_slot`);
        an agent hiring into a project is held to the same cap as a person."""
        self._inbox = inbox
        self._max_chunks = max_chunks if inbox is not None else 1
        self._contexts: dict[tuple[uuid.UUID, str], str] = {}

    @property
    def max_chunks(self) -> int:
        """Runs one instruction may take (`Settings.bot_auto_continue_chunks`); 1 when
        nothing would start the next one."""
        return self._max_chunks

    async def continue_later(
        self,
        bot: BotRow,
        *,
        run_id: Any,
        step: int,
        turn: int,
        chunk: int,
        carried: dict[str, Any],
        context: dict[str, Any] | None = None,
        max_chunks: int | None = None,
    ) -> bool:
        """Carry a long task on in a fresh run. False when this was the last chunk.

        `context` is what the turn was started with that the next chunk must keep —
        the request it works on, its hops, its group — and the conversation it is pinned
        to always goes with it: a chunk that forgot it answered the person instead of
        the agent that asked, and counted hops from zero. `max_chunks` lowers the
        settings' cap for this turn (a request's `max_continues`).

        The next run is started by the dispatcher from a `bot.continue` message the
        bot sends its own actor — the same road a task assignment takes, so it is
        admitted, budgeted and kill-switched like any run, and it is deduped by the run
        that sent it (a replayed step sends nothing new). It carries the same `turn`:
        a new message from the person, or Stop, still ends the task at the next step.
        `carried` is the step log and working memory, which a new run would not have.
        """
        cap = self._max_chunks if max_chunks is None else min(self._max_chunks, max_chunks)
        if self._inbox is None or chunk >= cap:
            return False
        async with self._uow.transaction() as uow:
            pinned = await uow.bots.run_conversation(uuid.UUID(str(run_id)))
            kept = {k: v for k, v in (context or {}).items() if v is not None}
            if pinned is not None:
                kept["conversation_id"] = str(pinned)
            await uow.bots.add_message(
                message_id(run_id, step, "continuing"),
                bot.id,
                role="system",
                content=(
                    f"Still working — this is a long task, so I'm carrying on (part {chunk + 1})."
                ),
                payload={"chunk": chunk + 1, "max_chunks": self._max_chunks},
                run_id=uuid.UUID(str(run_id)),
            )
            await self._inbox.send(
                organization_id=bot.organization_id,
                kind=KIND_BOT_CONTINUE,
                recipient=bot.actor_name,
                correlation_id=CorrelationId(
                    uuid.uuid5(uuid.NAMESPACE_URL, f"botturn:{bot.id}:{turn}")
                ),
                key=dedupe_key("bot.continue", run_id),
                subject=f"{bot.name}: part {chunk + 1}",
                body={
                    **kept,
                    "bot_id": str(bot.id),
                    "turn": turn,
                    "chunk": chunk + 1,
                    "carried": carried,
                },
                sender=bot.actor_name,
                uow=uow,
            )
        return True

    async def save_screenshot(
        self,
        bot_id: uuid.UUID,
        *,
        run_id: Any,
        step: int,
        kind: str,
        data: bytes,
        page_url: str = "",
    ) -> uuid.UUID:
        """Keep a picture of the bot's screen for the chat. Returns its id, which a
        message carries as `screenshot_id`.

        Idempotent per `(run, step, kind)`, and bounded: past `KEEP_SCREENSHOTS` per bot
        the oldest go. The image is the computer's masked `bot_screenshot` — the same
        one a vision model would see — never the person's unmasked view.
        """
        sid = uuid.uuid5(uuid.NAMESPACE_URL, f"botshot:{run_id}:{step}:{kind}")
        async with self._uow.transaction() as uow:
            await uow.screenshots.add(
                sid,
                bot_id,
                run_id=uuid.UUID(str(run_id)),
                kind=kind,
                page_url=page_url,
                data=data,
            )
            await uow.screenshots.prune(bot_id, keep=KEEP_SCREENSHOTS)
        return sid

    async def open_steering(self, bot_id: uuid.UUID, turn: int) -> None:
        """Let the person's new messages join this turn while it runs (migration 057).
        A no-op once a newer turn has started."""
        async with self._uow.transaction() as uow:
            await uow.bots.set_steer_turn(bot_id, turn, if_turn=turn)

    async def close_steering(self, bot_id: uuid.UUID) -> None:
        """No turn takes new messages: the next one starts a turn of its own."""
        async with self._uow.transaction() as uow:
            await uow.bots.set_steer_turn(bot_id, None)

    async def settle_turn(
        self,
        bot: BotRow,
        *,
        run_id: Any,
        turn: int,
        seen: int | None,
        carried: dict[str, Any],
    ) -> list[BotMessageRow]:
        """End a steerable turn: close it, or carry it on if the person said more.

        Under the bot row's lock, the lock `BotManager.send` takes to decide whether to
        steer — so a message either reached this turn before it closed, and is found
        here, or finds it closed and starts a turn of its own. A message found here
        (sent after the turn last read the conversation) starts a follow-up run, as a
        new message would, carrying the turn's working memory: the answer to "no, on
        Claude" needs to know what the bot was doing. Returns those messages. `seen`
        None closes the turn whatever was sent (Stop, or a turn that never read the
        conversation).
        """
        async with self._uow.transaction() as uow:
            locked = await uow.bots.lock(bot.id)
            if locked is None or locked.turn != turn:
                return []
            pinned = await uow.bots.run_conversation(uuid.UUID(str(run_id)))
            unseen = (
                await uow.bots.person_messages_after(bot.id, seen, pinned)
                if seen is not None
                else []
            )
            if not unseen or self._inbox is None:
                await uow.bots.set_steer_turn(bot.id, None)
                return []
            await uow.bots.expire_pending(bot.id, pinned)
            await uow.vault.expire_requests(bot.id, pinned)
            follow = await uow.bots.bump_turn(bot.id)
            await uow.bots.set_steer_turn(bot.id, follow)
            await self._inbox.send(
                organization_id=bot.organization_id,
                kind=KIND_BOT_CONTINUE,
                recipient=bot.actor_name,
                correlation_id=CorrelationId(
                    uuid.uuid5(uuid.NAMESPACE_URL, f"botturn:{bot.id}:{follow}")
                ),
                key=dedupe_key("bot.follow_up", run_id),
                subject=f"{bot.name}: your new message",
                body={
                    "bot_id": str(bot.id),
                    "turn": follow,
                    "follow_up": True,
                    "carried": {**carried, "seen": seen},
                    **({"conversation_id": str(pinned)} if pinned else {}),
                },
                sender=bot.actor_name,
                uow=uow,
            )
        return unseen

    async def claim_run(self, bot_id: uuid.UUID, run_id: Any) -> None:
        """Make this run the bot's current one. A chunk the dispatcher started is not
        one `BotManager` started, and the chat's "working" reads `last_run_id`."""
        async with self._uow.transaction() as uow:
            await uow.bots.set_flags(bot_id, last_run_id=uuid.UUID(str(run_id)))

    async def get(self, bot_id: uuid.UUID) -> BotRow | None:
        """The bot as its turn sees it: with Auto Review on when its organization
        requires it, whatever the bot's own switch says (`domain.policies`)."""
        async with self._uow() as uow:
            bot = await uow.bots.get(bot_id)
            required = (
                bot is not None
                and not bot.auto_review
                and (await uow.policies.get(bot.organization_id)).require_review
            )
        if required:
            assert bot is not None
            bot = dataclasses.replace(bot, auto_review=True)
        return bot

    async def by_actor(self, organization_id: OrganizationId, actor_name: str) -> BotRow | None:
        async with self._uow() as uow:
            return await uow.bots.get_by_actor(organization_id, actor_name)

    async def conversation(
        self, bot_id: uuid.UUID, conversation_id: uuid.UUID | None = None
    ) -> list[BotMessageRow]:
        """What was said so far in `conversation_id` (the run's own), or where the bot
        is working."""
        async with self._uow() as uow:
            return await uow.bots.recent_conversation(bot_id, MAX_HISTORY_MESSAGES, conversation_id)

    async def ledger(self, bot_id: uuid.UUID) -> list[LedgerEntry]:
        """What this bot has already sent, posted or changed outside, oldest first
        (`domain.ledger`) — read from the record, never from the model. A month of it:
        only the last day is held against a repeat (`ledger.WINDOW`), but all of it is
        the bot's own work, which it has to be able to tell from anybody else's."""
        since = dt.datetime.now(dt.UTC) - LEDGER_HISTORY
        async with self._uow() as uow:
            rows = await uow.bots.ledger_rows(bot_id, since, LEDGER_SCAN)
        return read_ledger(rows)

    async def rules(self, bot_id: uuid.UUID) -> tuple[BotRule, ...]:
        async with self._uow() as uow:
            rows = await uow.bots.rules(bot_id)
        return tuple(
            BotRule(action_type=r.action_type, host=r.host, decision=r.decision)  # type: ignore[arg-type]
            for r in rows
        )

    async def stop_requested(self, bot_id: uuid.UUID) -> bool:
        bot = await self.get(bot_id)
        return bot is None or bot.stop_requested

    async def record(
        self,
        bot_id: uuid.UUID,
        *,
        run_id: Any,
        step: int,
        kind: str,
        role: str,
        content: str,
        payload: dict[str, Any] | None = None,
        conversation_id: uuid.UUID | None = None,
    ) -> uuid.UUID:
        """Append a run's message. Idempotent per `(run, step, kind)`.

        It goes to `conversation_id`, or else the conversation the run is pinned to
        (`pin_run`) — never to whichever chat the bot happens to be in by now."""
        mid = message_id(run_id, step, kind)
        async with self._uow.transaction() as uow:
            await uow.bots.add_message(
                mid,
                bot_id,
                role=role,
                content=content,
                payload=payload,
                run_id=uuid.UUID(str(run_id)),
                conversation_id=conversation_id,
            )
        return mid

    async def run_ended(self, run_id: Any, status: str, reply: str = "") -> None:
        """A turn ended with `status`: the request it worked on moves (`org.requests`),
        and an ending a person can resume from is kept on the run's link. `reply` is
        what it answered: delivered to the asker if nobody collected it (a helper that
        parked for approval, or carried on in another run)."""
        await RequestService(self._uow).run_ended(run_id, status, reply)
        async with self._uow.transaction() as uow:
            link = await uow.bots.run_link(uuid.UUID(str(run_id)))
            if link is None or link.source != "routine":
                return
            outcome = routine_outcome(status)
            routine_id = await uow.routines.set_outcome(link.run_id, outcome)
            bot = await uow.bots.get(link.bot_id)
            if (
                outcome == "failed"
                and routine_id
                and bot
                and await may_push(uow, bot, "routine_failed")
            ):
                routine = await uow.routines.get(routine_id)
                await uow.push.notify(
                    uuid.uuid5(link.run_id, "routine_failed"),
                    bot.organization_id,
                    bot_id=bot.id,
                    kind="routine_failed",
                    title=f"{bot.name}'s routine didn't finish",
                    body=routine.name if routine else "",
                    url=f"/?bot={bot.id}",
                    member_id=await _audience(uow, bot),
                )

    async def collab(self, bot: Any) -> CollabSettings:
        """The collaboration settings this bot works under (`org.collab`)."""
        async with self._uow() as uow:
            return await settings_for(uow, bot)

    async def open_helper_request(
        self, bot: Any, helper: Any, task: str, *, run_id: Any, step: int
    ) -> uuid.UUID:
        """`ask_bot` opens a request like any other ask, so a helper's answer that
        arrives after its parent stopped waiting is delivered rather than lost."""
        rid = uuid.uuid5(uuid.NAMESPACE_URL, f"helperrequest:{run_id}:{step}")
        async with self._uow.transaction() as uow:
            await RequestService.open(
                uow,
                sender=bot,
                recipient=helper,
                kind="helper",
                message_id=None,
                reply_conversation_id=await uow.bots.run_conversation(uuid.UUID(str(run_id))),
                hops=0,
                summary=task,
                request_id=rid,
            )
        return rid

    async def helper_answered(self, request_id: uuid.UUID, *, answered: bool) -> None:
        """The parent collected its helper's answer (`answered`), or stopped waiting —
        cancelled, timed out — in which case the request is finished as cancelled."""
        async with self._uow.transaction() as uow:
            if answered:
                await RequestService.answered(uow, request_id)
            else:
                await uow.requests.move(request_id, "cancelled", reason="stopped waiting")

    async def retry_later(
        self, bot_id: uuid.UUID, *, message_id: uuid.UUID, minutes: int, attempt: int
    ) -> None:
        """Start the stopped turn again in `minutes`, in its conversation (L2). Rides the
        wake queue as a waiting message, so it waits for a busy bot like one."""
        async with self._uow.transaction() as uow:
            await uow.groups.add_wake(
                uuid.uuid5(message_id, f"outage:{attempt}"),
                bot_id,
                kind="person",
                hops=0,
                message_id=message_id,
                due_at=dt.datetime.now(dt.UTC) + dt.timedelta(minutes=minutes),
                task=f"outage_retry:{attempt}",
            )

    async def person_waiting(self, bot_id: uuid.UUID) -> bool:
        """A person's message is queued behind this bot's turn for another agent."""
        async with self._uow() as uow:
            return bool(await uow.groups.person_messages_waiting(bot_id))

    async def turn_moved(self, bot_id: uuid.UUID, turn: int | None) -> bool:
        """Stop was pressed, or a newer turn started — what a parent waiting on a helper
        checks between polls (D4)."""
        bot = await self.get(bot_id)
        return bot is None or bot.stop_requested or (turn is not None and bot.turn != int(turn))

    async def person_chat(self, bot_id: uuid.UUID) -> uuid.UUID:
        """The person's current chat with the bot — where a hand-off's report goes."""
        async with self._uow.transaction() as uow:
            return await uow.bots.current_chat(bot_id)

    async def pin_run(
        self, bot_id: uuid.UUID, run_id: Any, run_input: dict[str, Any]
    ) -> uuid.UUID | None:
        """The conversation this run belongs to, pinned the first time it is asked.

        `BotManager` pins the runs it starts; a chunk or follow-up carries its turn's
        conversation in its input; a helper's task from `ask_bot` goes to its thread
        with the bot that asked. Anything else falls back to where the bot is working,
        as before migration 083."""
        run = uuid.UUID(str(run_id))
        async with self._uow.transaction() as uow:
            found = await uow.bots.run_conversation(run)
            if found is not None:
                return found
            wanted = run_input.get("conversation_id")
            if wanted:
                where: uuid.UUID | None = uuid.UUID(str(wanted))
            elif run_input.get("_delegation") and run_input.get("from_bot_id"):
                where = await uow.bots.peer_conversation(
                    bot_id, uuid.UUID(str(run_input["from_bot_id"]))
                )
            else:
                bot = await uow.bots.get(bot_id)
                if bot is None:
                    return None
                where = bot.working_conversation_id or await uow.bots.current_chat(bot_id)
            request = run_input.get("request_id")
            await uow.bots.link_run(
                run,
                bot_id,
                where,
                request_id=uuid.UUID(str(request)) if request else None,
                source=source_of(run_input),
            )
            if request:
                # A helper's task, a chunk, a resumed turn: this run works on it now.
                await RequestService.started(uow, uuid.UUID(str(request)), run)
            return await uow.bots.run_conversation(run)

    # --- memory ------------------------------------------------------------------

    async def memories(self, bot_id: uuid.UUID) -> list[Memory]:
        async with self._uow() as uow:
            return [as_memory(r) for r in await uow.bots.memories(bot_id)]

    async def recollect(self, bot_id: uuid.UUID, context: str, *, rehearse: bool) -> Recollection:
        """What comes to mind for this conversation. `rehearse` refreshes what was
        recalled — once a turn, not on every step of it."""
        memories = await self.memories(bot_id)
        now = dt.datetime.now(dt.UTC)
        recollection = select_for_prompt(memories, context, now)
        # What the person's other bots learned about a site comes to mind too: a new
        # Researcher should not hunt for a menu its predecessor already found.
        async with self._uow() as uow:
            team = [as_memory(r) for r in await uow.bots.team_skills(bot_id)]
            row = await uow.bots.get(bot_id)
            known = (
                [team_memory_of(r) for r in await uow.projects.team_memories(row.project_id)]
                if row is not None and row.project_id is not None
                else []
            )
            together = select_team(known, context, now)
            stale = await stale_sources(uow, [*recollection.shown, *together])
        shared = select_shared(team, memories, context, now)
        recollection = dataclasses.replace(recollection, shared=shared, team=together, stale=stale)
        if rehearse and recollection.shown:
            async with self._uow.transaction() as uow:
                await uow.bots.mark_recalled(bot_id, [m.id for m in recollection.shown])
        return recollection

    async def resolve(self, bot_id: uuid.UUID, handle: str) -> Memory | None:
        """A memory by its short [id]."""
        handle = handle.strip().strip("[]").lower()
        if len(handle) < 4:
            return None
        matches = [m for m in await self.memories(bot_id) if m.id.hex.startswith(handle)]
        return matches[0] if len(matches) == 1 else None

    async def remember(
        self,
        bot_id: uuid.UUID,
        content: str,
        *,
        new_id: uuid.UUID,
        kind: str = "fact",
        importance: int = 3,
        source_kind: str = "self",
        source_name: str = "",
        revise: str | None = None,
        subject: str = "",
        aspect: str = "",
        source_ref: dict[str, Any] | None = None,
    ) -> Remembered:
        if revise:
            target = await self.resolve(bot_id, revise)
            if target is None:
                return Remembered(new_id, "unknown")
            async with self._uow.transaction() as uow:
                await uow.bots.update_memory(
                    bot_id,
                    target.id,
                    {
                        "content": clean_memory(content),
                        "kind": kind,
                        "importance": importance,
                        **(
                            {"subject": clean_name(subject), "aspect": clean_name(aspect)}
                            if subject
                            else {}
                        ),
                    },
                )
            return Remembered(target.id, "revised")
        async with self._uow.transaction() as uow:
            return await store_memory(
                uow,
                bot_id,
                new_id=new_id,
                content=content,
                kind=kind,
                importance=importance,
                source_kind=source_kind,
                source_name=source_name,
                subject=subject,
                aspect=aspect,
                source_ref=source_ref,
            )

    async def share(
        self,
        bot: BotRow,
        content: str,
        *,
        new_id: uuid.UUID,
        importance: int = 3,
        subject: str = "",
        aspect: str = "",
        source_ref: dict[str, Any] | None = None,
    ) -> Remembered:
        """Record something for the bot's whole project — what its teammates need to
        know (a decision, an approval, a date). Only a project agent has a team."""
        if bot.project_id is None:
            raise ProjectRefusedError(
                "you are in no project, so there is no team to share with; remember it for yourself"
            )
        async with self._uow.transaction() as uow:
            return await store_team_memory(
                uow,
                bot.project_id,
                new_id=new_id,
                content=content,
                importance=importance,
                author=bot,
                subject=subject,
                aspect=aspect,
                source_ref=source_ref,
            )

    async def team_memories(self, project_id: uuid.UUID, *, history: bool = False) -> list[Memory]:
        async with self._uow() as uow:
            rows = await uow.projects.team_memories(project_id, current_only=not history)
        return [team_memory_of(r) for r in rows]

    async def retire(self, bot_id: uuid.UUID, handles: list[str]) -> int:
        """Current facts that are no longer true — kept as history, never recalled as
        current. Pinned ones are the person's and stay."""
        doomed = []
        for handle in handles:
            m = await self.resolve(bot_id, handle)
            if m is not None and m.current and not m.pinned and m.kind != "episode":
                doomed.append(m.id)
        async with self._uow.transaction() as uow:
            return await uow.bots.supersede_memories(bot_id, doomed, None)

    async def reviewed(self, bot_id: uuid.UUID, memory_ids: list[uuid.UUID]) -> None:
        async with self._uow.transaction() as uow:
            await uow.bots.mark_consolidated(bot_id, memory_ids)

    async def forget(self, bot_id: uuid.UUID, handle: str) -> Memory | None:
        target = await self.resolve(bot_id, handle)
        if target is None:
            return None
        async with self._uow.transaction() as uow:
            await uow.bots.delete_memories(bot_id, [target.id])
        return target

    async def recall(
        self, bot_id: uuid.UUID, query: str
    ) -> tuple[list[Memory], list[BotMessageRow]]:
        """Search everything: memories ranked as recall ranks them, and the bot's own
        past conversation for the words themselves."""
        found = search(await self.memories(bot_id), query, dt.datetime.now(dt.UTC))
        async with self._uow.transaction() as uow:
            await uow.bots.mark_recalled(bot_id, [m.id for m in found])
            said = await uow.bots.search_bot_messages(bot_id, query)
        return found, said

    # --- projects and the main bot -------------------------------------------------

    async def readable(self, bot: BotRow) -> list[BotRow]:
        """The bots whose drives and conversations this one may read."""
        return await self._readable(bot)

    async def _readable(self, bot: BotRow) -> list[BotRow]:
        """The bots whose conversations and drives this one may read (`domain.levels`):
        everything below it for a main agent; the other bots in its project for a project
        agent; none for a personal one."""
        if level_of(bot) == PERSONAL:
            return []
        async with self._uow() as uow:
            everyone = await uow.bots.list_for(bot.organization_id)
        return [b for b in everyone if may_read(bot, b)]

    async def reachable(self, bot: BotRow, name: str | None) -> BotRow | None:
        """Another bot this one may read, by name or by the [id] the overview shows."""
        want = (name or "").strip().lstrip("@").strip("[]").lower()
        if not want:
            return None
        pool = await self._readable(bot)
        # A name first: a short or hex-like name ("dad", "fab") must not land on whichever
        # bot's id happens to start with it. An id counts from the six the overview shows.
        for match in (
            lambda b: b.name.lower() == want,
            lambda b: len(want) >= 6 and str(b.id).startswith(want),
            lambda b: b.name.lower().startswith(want),
        ):
            found = [b for b in pool if match(b)]
            if found:
                return found[0]
        return None

    async def read_chat(
        self, bot: BotRow, name: str | None, limit: int = READ_CHAT_MESSAGES
    ) -> tuple[BotRow | None, list[BotMessageRow]]:
        """Another bot's recent conversation with its person, if this bot may read it."""
        other = await self.reachable(bot, name)
        if other is None:
            return None, []
        async with self._uow() as uow:
            return other, await uow.bots.latest_messages(other.id, limit)

    async def project_context(self, bot: BotRow, run_id: Any = None) -> str:
        """What a bot is told about the project it works in — or, for the main bot, the
        overview of every project and bot it answers from. The overview is read once a
        run (`run_id`), not once a step: it is many queries, and its "3m ago"s would
        change the prompt on every pass and defeat the provider's prompt cache."""
        if level_of(bot) == MAIN:
            if run_id is None:
                return await self._overview(bot) + await self._hiring(bot)
            key = (bot.id, str(run_id))
            if key not in self._contexts:
                if len(self._contexts) >= MAX_CACHED_OVERVIEWS:
                    self._contexts.pop(next(iter(self._contexts)))
                self._contexts[key] = await self._overview(bot) + await self._hiring(bot)
            return self._contexts[key]
        if bot.project_id is None:
            return ""
        async with self._uow() as uow:
            project = await uow.projects.get(bot.project_id)
        if project is None:
            return ""
        others = [b for b in await self._readable(bot) if b.team_id != bot.team_id]
        async with self._uow() as uow:
            team = await uow.bots.in_project(project.id)
            tasks = await uow.projects.tasks(project.id)
        role = role_of(bot)
        mine = sorted(granted(role, project.permissions))
        lines = [f'\n- You work in your person\'s project "{project.name}".']
        lines.append(
            f"  Your role here: {role.upper()} — {ROLE_MEANING[role]}. You may: "
            + ("; ".join(PERMISSIONS[p] for p in mine) or "work on the tasks given to you")
            + ". Whatever your role, you move your own tasks along."
        )
        if "assign_tasks" in mine:
            lines.append(
                "  Hand out work as tasks on the board (create_task with an owner): a task "
                "is tracked, a message is not. message_bot is for questions and context."
            )
            lines.append(
                "  When your person says to stop — one of this project's agents or everyone "
                "here — use stop_bot (bot = the agent's name, or everyone): it ends their "
                "work at once, drops what was waiting for them and cancels their asks, "
                "without waking them. Never message_bot an agent to tell it to stop: a "
                "message starts it working, to read it and answer."
            )
        lines.append(
            "  Who does what: "
            + "; ".join(
                f"{b.name} — {role_of(b)}" + (f" ({b.label})" if b.label else "") for b in team
            )
        )
        lead = next((b for b in team if role_of(b) == "lead"), None)
        above = (
            "your person"
            if lead is None or lead.id == bot.id
            else f"{lead.name}, your lead, first (message_bot) — your person only for what "
            f"{lead.name} cannot decide"
        )
        lines.append(
            "  Work as a good employee would. Something beyond your role — a bigger "
            f"discount, a decision, an exception to a rule — goes up: to {above}. Something "
            "in a teammate's area (their job title says) you ask them rather than guess. "
            "Meanwhile do everything your role does allow, so that you come back with the "
            "work ready — a draft, the numbers, what you checked — and your recommendation, "
            "not with an open question."
        )
        lines.append(
            "  The team remembers together: when you decide, approve or learn something a "
            "teammate will need — a price agreed, a date, a stage, who owns what — remember "
            "it with share = true, about (the account or thing) and aspect, and every agent "
            "here sees it; a newer entry about the same thing replaces the old. The board and "
            "the files are still the record: team knowledge is what was said, not proof."
        )
        if "hire_agents" in mine:
            lines.append(await self._hiring(bot))
        if not any(role_of(b) == "lead" for b in team):
            lines.append(
                "  The project has NO LEAD, so nobody may hand out work or give roles. If you "
                "are coordinating it, say so to your person and suggest they make you its "
                "lead (Team → tap an agent), rather than acting as one."
            )
        drives = []
        now = dt.datetime.now(dt.UTC)
        async with self._uow() as uow:
            for b in team:
                if b.parent_bot_id is None and b.team_id != bot.team_id:
                    recent = await uow.files.recent(b.team_id, 6)
                    if recent:
                        # When, and by whom: a shared record nobody has touched since
                        # things changed is one to bring up to date, not to quote.
                        drives.append(
                            f"{b.name}: "
                            + ", ".join(
                                f"{f.path} ({ago(f.updated_at, now)}"
                                + (f" by {f.updated_by_name})" if f.updated_by_name else ")")
                                for f in recent
                            )
                        )
        if drives:
            lines.append(
                "  Each agent has its own drive; read_file finds a teammate's file by path or "
                "name. In their drives now — " + "; ".join(drives)
            )
        lines.append(_board_lines(tasks, team, bot))
        if project.description:
            lines.append(f"  What it is: {_one_line(project.description, 400)}")
        if project.instructions:
            lines.append(
                "  The project's instructions, from your person, for every bot in it (your "
                "brief still defines your own job):\n    "
                + project.instructions.strip().replace("\n", "\n    ")
            )
        if others:
            lines.append(
                "  The other bots in this project: "
                + "; ".join(_named(b) for b in others[:20])
                + ". read_chat (bot = its name) reads one's recent conversation; list_files "
                "and read_file with bot = its name read its team's drive. message_bot asks "
                "one something or hands it work."
            )
        lines.append(
            "  You are a PROJECT agent: you work inside this project and see nothing above "
            "it. Your person's main agents read your work from above and may message you — "
            "answer them as you would your person — but you cannot message or read them."
        )
        return "\n".join(lines)

    async def _overview(self, bot: BotRow) -> str:
        bots = await self._readable(bot)
        async with self._uow() as uow:
            projects = await uow.projects.list_for(bot.organization_id, bot.owner_member_id)
            last = await uow.bots.last_message_per_bot(bot.organization_id)
            boards = {
                p.id: await uow.projects.tasks(p.id) for p in projects[:MAX_OVERVIEW_PROJECTS]
            }
            drives = {
                team: (await uow.files.count_live(team), await uow.files.recent(team, 4))
                for team in {b.team_id for b in bots}
            }
            working = {b.id for b in bots if await _is_working(uow, b)}
        now = dt.datetime.now(dt.UTC)

        def line(b: BotRow) -> str:
            parts = [f"    - {_named(b)}" + (f" — {role_of(b)}" if b.project_id else "")]
            # Who is at work as this run began: what "is everything stopped?" needs.
            parts.append("WORKING NOW" if b.id in working else "idle")
            if b.needs_attention:
                parts.append("waiting for your person")
            said = last.get(b.id)
            if said is not None:
                who = "person" if said.role == "user" else "it"
                parts.append(
                    f'last ({who}, {_ago(said.created_at, now)}): "{_one_line(said.content, 160)}"'
                )
            if b.parent_bot_id is None:
                count, recent = drives.get(b.team_id, (0, []))
                if count:
                    parts.append(
                        f"drive: {count} file(s), recent {', '.join(f.path for f in recent)}"
                    )
            return "; ".join(parts)

        mains = [b for b in bots if level_of(b) == MAIN and b.team_id != bot.team_id]
        bots = [b for b in bots if level_of(b) != MAIN]
        out = [
            "\n- You are one of your person's MAIN agents, above all of their projects and "
            "the agents in them. You see what each is doing below and can reach any of "
            "them: read_chat (bot = name or [id]) reads one's recent conversation; "
            "list_files and read_file with bot = its name read its team's drive, and "
            "write_file, append_file and edit_file with bot = its name write into it. "
            "Answer questions about their work from these, and say which agent or project "
            "an answer came from. Coordinate rather than do: hand work to the project agent "
            "whose job it is with message_bot (handoff when it should own it), and check "
            "back on what you handed out. When your person says to stop — an agent, a "
            "project's agents or everyone — use stop_bot (bot = the agent's name, the "
            "project's name, or everyone): it ends their work at once, drops what was "
            "waiting for them and cancels their asks, without waking them. Never "
            "message_bot an agent to tell it to stop: a message starts it working, to "
            "read it and answer. Each agent below says whether it was WORKING NOW or idle "
            "when this turn began; to answer whether everything has stopped, go by that "
            "and by what stop_bot reported, not by what agents said they would do. "
            "Project agents cannot reach you; only you can "
            "start a conversation across levels. You also RUN THE APP for your person: "
            "create_project makes a project, update_project renames or re-describes one, "
            "add_to_project moves an agent into one, and create_bot with project = its name "
            "hires a project agent into it (project_role = lead, member or reviewer). "
            "assign_role gives an agent its role; create_task and update_task run a "
            "project's task board. When your person wants a project, make one — not "
            "a helper under you — and give it the agents its work needs. Ask only what you "
            "cannot sensibly choose; a name, a description or a first agent's role you can "
            "write yourself, and do when they leave it to you.",
        ]
        if mains:
            out.append(
                "  Your person's other main agents (message_bot to split work between you): "
                + "; ".join(_named(b) for b in mains[:MAX_OVERVIEW_BOTS])
                + "."
            )
        out.append("  Their projects and agents right now:")
        placed: set[uuid.UUID] = set()
        for project in projects[:MAX_OVERVIEW_PROJECTS]:
            members = [b for b in bots if b.project_id == project.id]
            placed.update(b.id for b in members)
            head = f'  PROJECT "{project.name}"'
            if project.description:
                head += f" — {_one_line(project.description, 200)}"
            out.append(head)
            if members and not any(role_of(b) == "lead" for b in members):
                out.append(
                    "    no lead yet — assign_role one of these (project_role = lead) so the "
                    "project is run"
                )
            tasks = boards.get(project.id, [])
            if tasks:
                counts = {st: sum(1 for t in tasks if t.status == st) for st in TASK_STATUSES}
                out.append(
                    "    tasks: "
                    + ", ".join(f"{n} {STATUS_WORDS[st]}" for st, n in counts.items() if n)
                    + "".join(
                        f'; #{t.number} "{t.title}" is {STATUS_WORDS[t.status]}'
                        for t in tasks
                        if t.status in ("blocked", "review")
                    )[:600]
                )
            out += [line(b) for b in members[:MAX_OVERVIEW_BOTS]] or ["    (no bots yet)"]
        loose = [b for b in bots if b.id not in placed]
        if loose:
            out.append("  NOT IN A PROJECT (personal agents)")
            out += [line(b) for b in loose[:MAX_OVERVIEW_BOTS]]
        if not bots and not projects:
            out.append("  (none yet: they have no projects or other agents)")
        return "\n".join(out)

    async def write_episode(
        self, bot_id: uuid.UUID, run_id: Any, content: str, *, importance: int = 2
    ) -> None:
        """The diary line at the end of a turn. One per run, whatever replays."""
        if not content.strip():
            return
        async with self._uow.transaction() as uow:
            await store_memory(
                uow,
                bot_id,
                new_id=memory_id("episode", run_id),
                content=content,
                kind="episode",
                importance=importance,
                source_kind="self",
            )

    # --- the brief -----------------------------------------------------------------

    async def update_brief(
        self,
        target: BotRow,
        patch: BriefPatch,
        *,
        revision: uuid.UUID,
        editor_kind: str,
        editor: BotRow,
        reason: str,
    ) -> BriefChange:
        """A bot revises a brief — its own (`self`) or a helper's (`parent`).

        Refused when the person has locked it. Idempotent per `revision`."""
        if target.brief_locked:
            whose = "your" if editor_kind == "self" else f"{target.name}'s"
            raise BriefLockedError(f"{whose} brief is locked by the person; ask them to change it")
        before = brief_of(target)
        after = patch.apply(before)
        changed = brief_changes(before, after)
        if not changed:
            return BriefChange(after, None, [])
        async with self._uow.transaction() as uow:
            rev = await write_brief(
                uow,
                target.id,
                after,
                revision=revision,
                editor_kind=editor_kind,
                editor_bot_id=editor.id,
                editor_name=editor.name,
                reason=reason,
                changed=changed,
            )
        return BriefChange(after, rev, changed)

    async def park(
        self,
        bot_id: uuid.UUID,
        *,
        run_id: Any,
        step: int,
        action: dict[str, Any],
        display: dict[str, Any],
        reason: str,
        thought: str,
        screenshot_id: uuid.UUID | None = None,
    ) -> uuid.UUID:
        """Park an action for a person to decide, and say so in the conversation.

        `action` is what will be executed and stays in `bot_pending_actions`;
        `display` is what the card shows, with any secret masked; `screenshot_id` is
        the screen the action would happen on, so the person decides on the page and
        not on the bot's account of it."""
        pid = pending_id(run_id, step)
        async with self._uow.transaction() as uow:
            await uow.bots.add_pending(
                pid, bot_id, run_id=uuid.UUID(str(run_id)), action=action, reason=reason
            )
            await uow.bots.add_message(
                message_id(run_id, step, "approval"),
                bot_id,
                role="approval",
                content=thought,
                payload={
                    "pending_id": str(pid),
                    "action": display,
                    "reason": reason,
                    **({"screenshot_id": str(screenshot_id)} if screenshot_id else {}),
                },
                run_id=uuid.UUID(str(run_id)),
            )
            await uow.bots.set_flags(bot_id, needs_attention=True, unread=True)
            # A request it works on waits with it, saying on what.
            await RequestService.waiting_person(uow, uuid.UUID(str(run_id)), "an approval")
            bot = await uow.bots.get(bot_id)
            if bot is not None and await may_push(uow, bot, "approval"):
                await uow.push.notify(
                    message_id(run_id, step, "notify:approval"),
                    bot.organization_id,
                    bot_id=bot_id,
                    kind="approval",
                    title=f"{await _working_for(uow, bot, run_id)} needs your approval",
                    body=" ".join(thought.split())[:240],
                    # The card itself, so the phone can approve or deny it from the note.
                    url=f"/?bot={bot_id}&pending={pid}",
                    member_id=await _audience(uow, bot),
                )
        return pid

    async def depth(self, bot_id: uuid.UUID) -> int:
        async with self._uow() as uow:
            return await uow.bots.depth(bot_id)

    async def helpers(self, bot_id: uuid.UUID) -> list[BotRow]:
        async with self._uow() as uow:
            return await uow.bots.children(bot_id)

    async def create_helper(
        self,
        parent: BotRow,
        *,
        run_id: Any,
        step: int,
        name: str,
        label: str,
        role: str,
        brief: BotBrief | None = None,
        seed_memories: list[str] | None = None,
    ) -> tuple[BotRow, bool]:
        """Create a helper under `parent`. Returns `(helper, created)`.

        Idempotent per `(run, step)`: a replayed step gets back the helper it already
        made. Refuses past `MAX_HELPERS` live helpers or `MAX_HELPER_DEPTH`, and
        refuses a second helper with the same name — `ask_bot` addresses helpers by
        name, so two of them would make "ask Scout" ambiguous.
        """
        hid = helper_id(run_id, step)
        async with self._uow.transaction() as uow:
            existing = await uow.bots.get(hid)
            if existing is not None:
                return existing, False
            depth = await uow.bots.depth(parent.id)
            if depth + 1 > MAX_HELPER_DEPTH:
                raise HelperRefusedError(
                    f"you are already {depth} level(s) below a person's bot; helpers can "
                    f"only go {MAX_HELPER_DEPTH} levels deep. Do the work yourself or ask "
                    "an existing helper."
                )
            siblings = await uow.bots.children(parent.id)
            if len(siblings) >= MAX_HELPERS:
                names = ", ".join(b.name for b in siblings)
                raise HelperRefusedError(
                    f"you already have {MAX_HELPERS} helpers ({names}); reuse one of them"
                )
            if any(b.name.lower() == name.lower() for b in siblings):
                raise HelperRefusedError(
                    f"you already have a helper called {name!r}; ask it, or pick another name"
                )
            if self._plan_limits:
                await _agent_slot(
                    uow,
                    parent.organization_id,
                    refused=HelperRefusedError,
                    instead="a helper you already have, or do it yourself",
                )
            actor_name = actor_name_for(name, hid.hex[:6])
            await publish_bot_actor(uow, parent.organization_id, actor_name)
            await uow.bots.create(
                hid,
                parent.organization_id,
                actor_name=actor_name,
                name=name,
                label=label,
                description=role,
                avatar="",
                parent_bot_id=parent.id,
                created_by="bot",
            )
            first = brief or BotBrief()
            if not first.mission.strip():
                first = first.model_copy(update={"mission": role})
            await write_brief(
                uow,
                hid,
                first,
                revision=revision_id(run_id, step, hid),
                editor_kind="parent",
                editor_bot_id=parent.id,
                editor_name=parent.name,
                reason=f"Created by {parent.name}",
            )
            for i, fact in enumerate(seed_memories or []):
                if fact.strip():
                    await store_memory(
                        uow,
                        hid,
                        new_id=memory_id("seed", hid, i),
                        content=fact,
                        kind="fact",
                        importance=3,
                        source_kind="parent",
                        source_name=parent.name,
                    )
            created = await uow.bots.get(hid)
        assert created is not None
        return created, True

    # --- a main agent running the app ---------------------------------------------------

    def _forget_overview(self, bot: BotRow) -> None:
        """The overview is read once a run; a project made or changed this run makes it
        stale, so the next step reads it again."""
        for key in [k for k in self._contexts if k[0] == bot.id]:
            self._contexts.pop(key)

    async def _project_named(self, uow: UnitOfWork, bot: BotRow, name: str) -> Any:
        projects = await uow.projects.list_for(bot.organization_id, bot.owner_member_id)
        wanted = name.strip().lower()
        found = next((p for p in projects if p.name.strip().lower() == wanted), None)
        if found is None:
            known = ", ".join(f'"{p.name}"' for p in projects) or "none yet"
            raise ProjectRefusedError(f'no project called "{name}"; your person\'s: {known}')
        return found

    async def _project_for(self, uow: UnitOfWork, bot: BotRow, name: str | None) -> Any:
        """The project a step means: a main agent's by name, any of its person's; anyone
        else's own — named or not, it is the only one it works in."""
        if level_of(bot) == MAIN:
            if not (name or "").strip():
                raise ProjectRefusedError("name the project (project = its name)")
            return await self._project_named(uow, bot, name or "")
        own = await uow.projects.get(bot.project_id) if bot.project_id is not None else None
        if own is None:
            raise ProjectRefusedError("you work in no project")
        wanted = (name or "").strip().lower()
        if wanted and wanted != own.name.strip().lower():
            raise ProjectRefusedError(f'you work only in your own project, "{own.name}"')
        return own

    @staticmethod
    def _allow(bot: BotRow, permission: str, project: Any) -> None:
        if not may(bot, permission, project.id, project.permissions):
            raise ProjectRefusedError(refusal(bot, permission))

    @staticmethod
    def _must_be_main(bot: BotRow, what: str) -> None:
        if level_of(bot) != MAIN:
            raise ProjectRefusedError(
                f"only a main agent can {what}; ask your person, or a main agent, to"
            )

    async def create_project(
        self,
        bot: BotRow,
        *,
        run_id: Any,
        step: int,
        name: str,
        description: str = "",
        instructions: str = "",
    ) -> tuple[Any, bool]:
        """A main agent makes a project for its person. Returns `(project, created)`.
        Idempotent per `(run, step)`; a second project with a name already taken is
        refused — agents and people find projects by name."""
        self._must_be_main(bot, "make a project")
        if not name.strip():
            raise ProjectRefusedError("a project needs a name")
        pid = uuid.uuid5(uuid.NAMESPACE_URL, f"botproject:{run_id}:{step}")
        async with self._uow.transaction() as uow:
            existing = await uow.projects.get(pid)
            if existing is not None:
                return existing, False
            projects = await uow.projects.list_for(bot.organization_id, bot.owner_member_id)
            if any(p.name.strip().lower() == name.strip().lower() for p in projects):
                raise ProjectRefusedError(
                    f'there is already a project called "{name}"; use it, or pick another name'
                )
            await uow.projects.create(
                pid,
                bot.organization_id,
                name=name.strip(),
                description=description.strip(),
                instructions=instructions.strip(),
                owner_member_id=bot.owner_member_id,
            )
            made = await uow.projects.get(pid)
        assert made is not None
        self._forget_overview(bot)
        return made, True

    async def update_project(
        self,
        bot: BotRow,
        *,
        name: str,
        new_name: str | None = None,
        description: str | None = None,
        instructions: str | None = None,
    ) -> tuple[Any, list[str]]:
        """A main agent edits one of its person's projects, or a project agent its own as
        far as its role allows (`manage_project`). Renaming is a main agent's. Returns
        the project and what changed."""
        async with self._uow.transaction() as uow:
            project = await self._project_for(uow, bot, name)
            self._allow(bot, "manage_project", project)
            if new_name and level_of(bot) != MAIN:
                raise ProjectRefusedError("only a main agent or your person renames a project")
            fields = {
                k: v.strip()
                for k, v in (
                    ("name", new_name),
                    ("description", description),
                    ("instructions", instructions),
                )
                if v is not None and (v.strip() or k != "name")
            }
            if fields:
                await uow.projects.update(project.id, fields)
            changed = await uow.projects.get(project.id)
        assert changed is not None
        self._forget_overview(bot)
        return changed, sorted(fields)

    async def delete_project(self, bot: BotRow, *, name: str) -> Any:
        """A main agent deletes one of its person's projects — only once the person has
        approved it (`DESTRUCTIVE_ACTIONS`). Its agents stay, out of any project."""
        self._must_be_main(bot, "delete a project")
        async with self._uow.transaction() as uow:
            project = await self._project_named(uow, bot, name)
            await uow.projects.delete(project.id)
        self._forget_overview(bot)
        return project

    async def add_to_project(self, bot: BotRow, *, agent: str, project: str) -> tuple[BotRow, Any]:
        """A main agent moves an agent into a project: a team's lead with its whole team,
        as a person's move does; a helper (a main agent's own, made by create_bot) on its
        own, out of its parent's team, to head a team of its own there. The person's own
        main agents stay above projects."""
        self._must_be_main(bot, "move agents into a project")
        if agent.strip().lower() == bot.name.lower():
            raise ProjectRefusedError("you are a main agent; you stay above every project")
        target = await self.reachable(bot, agent)
        if target is None:
            raise ProjectRefusedError(f"no agent called {agent!r} that you can reach")
        if target.id == bot.id:
            raise ProjectRefusedError("you are a main agent; you stay above every project")
        if level_of(target) == MAIN and target.parent_bot_id is None:
            raise ProjectRefusedError(
                f"{target.name} is one of your person's own main agents; only they can move it"
            )
        async with self._uow.transaction() as uow:
            found = await self._project_named(uow, bot, project)
            if target.parent_bot_id is not None and (
                level_of(target) == MAIN or target.project_id != found.id
            ):
                # A helper — a main agent's, say — goes down into the project as a
                # project agent of its own, heading its own team there.
                await uow.bots.detach_into(target.id, found.id)
            else:
                await uow.bots.set_project(target.team_id, found.id)
            await uow.projects.touch(found.id)
            moved = await uow.bots.get(target.id)
        assert moved is not None
        self._forget_overview(bot)
        return moved, found

    async def delete_agent(self, bot: BotRow, *, agent: str) -> tuple[uuid.UUID, str | None]:
        """Delete an agent — only once the person has approved it (`DESTRUCTIVE_ACTIONS`).
        A main agent may delete any agent below it, any bot its own helpers. Helpers under
        the deleted one move up a level and keep working, as a person's delete does by
        default. Returns the id deleted, and who took over its files, if anyone."""
        if agent.strip().lower() == bot.name.lower():
            raise ProjectRefusedError("you cannot delete yourself")
        target = await self.reachable(bot, agent)
        if target is None:
            raise ProjectRefusedError(f"no agent called {agent!r} that you can reach")
        if target.id == bot.id:
            raise ProjectRefusedError("you cannot delete yourself")
        own_helper = target.parent_bot_id == bot.id
        if not own_helper:
            if level_of(target) == MAIN and (target.parent_bot_id is None or level_of(bot) != MAIN):
                raise ProjectRefusedError(
                    f"{target.name} is one of your person's own main agents; only they can "
                    "delete it"
                )
            if level_of(bot) != MAIN:
                async with self._uow() as uow:
                    project = await self._project_for(uow, bot, None)
                if target.project_id != project.id:
                    raise ProjectRefusedError(f"{target.name} is not in your project")
                self._allow(bot, "remove_agents", project)
        async with self._uow.transaction() as uow:
            await uow.bots.reparent_children(target.id, target.parent_bot_id)
            await uow.bots.set_flags(target.id, stop_requested=True)
            await uow.bots.soft_delete(target.id)
            await uow.vault.forget_bot(target.id)
            await uow.routines.delete_for_bot(target.id)
            await uow.screenshots.delete_for_bot(target.id)
            heir = await close_or_hand_over(uow, target)
        self._forget_overview(bot)
        return target.id, heir

    @staticmethod
    def _stop_targets(who: str, want: str, pool: list[BotRow], projects: list[Any]) -> list[BotRow]:
        """Whom `stop_bot`'s `bot` names, among those this bot may stop. Exact names
        first; a short or shared name is refused rather than guessed at, because the
        wrong agent stopped is work lost."""
        if want in EVERYONE:
            return list(pool)
        forced = want.startswith("project ")
        name = want.removeprefix("project ").strip() if forced else want
        project = next((p for p in projects if p.name.strip().lower() == name), None)
        exact = [] if forced else [b for b in pool if b.name.strip().lower() == want]
        if project is not None and exact:
            raise ProjectRefusedError(
                f"{who!r} is both a project and an agent: say 'project {project.name}' for "
                f"its agents, or the agent by its id ({_named(exact[0])})"
            )
        if project is not None:
            return [b for b in pool if b.project_id == project.id]
        if forced:
            return []
        matches = exact or (
            [b for b in pool if str(b.id).startswith(want)] if len(want) >= 6 else []
        )
        if not matches and len(want) >= 3:
            matches = [b for b in pool if b.name.strip().lower().startswith(want)]
        if len(matches) > 1:
            raise ProjectRefusedError(
                f"{who!r} could be any of {', '.join(_named(b) for b in matches[:10])}; "
                "say which by its id, or say everyone"
            )
        return matches

    async def stop_agents(self, bot: BotRow, *, who: str) -> list[Stopped]:
        """Stop agents at once — `who` an agent's name, a project's name or everyone —
        without a word to them: a message would wake each one to read it and answer.

        What the person's Stop does, for each: its turn ends at its next step and its
        check-ins are dropped; and what a Stop from above also means: the messages
        waiting for it are dropped, and the asks to it and from it are cancelled, so no
        teammate goes on working for it. It works again when someone next asks it to.

        A main agent may stop any agent below it and its own helpers. In a project, an
        agent whose role may hand out and take back work (`assign_tasks`: the lead, unless
        the project changed it) may stop the project's agents; any other agent, only its
        own helpers. Another of the person's main agents is never stopped."""
        want = who.strip().lstrip("@").strip().strip("[]").lower()
        if not want:
            raise ProjectRefusedError("say whom to stop: an agent's name, a project's, or everyone")
        async with self._uow() as uow:
            everyone = await uow.bots.list_for(bot.organization_id)
            projects = (
                await uow.projects.list_for(bot.organization_id, bot.owner_member_id)
                if level_of(bot) == MAIN
                else []
            )
        helpers = [b for b in everyone if b.parent_bot_id == bot.id]
        pool = helpers
        if level_of(bot) == MAIN:
            below = [b for b in await self._readable(bot) if level_of(b) != MAIN]
            pool = below + [h for h in helpers if h not in below]
        elif bot.project_id is not None:
            async with self._uow() as uow:
                project = await uow.projects.get(bot.project_id)
            if project is not None and may(bot, "assign_tasks", project.id, project.permissions):
                # Its own project's: its name means them all, as "everyone" does.
                team = [b for b in everyone if b.project_id == project.id and level_of(b) != MAIN]
                pool = team + [h for h in helpers if h not in team]
                projects = [project]
        pool = [b for b in pool if b.id != bot.id]
        targets = self._stop_targets(who, want, pool, projects)
        if not targets:
            if not pool and level_of(bot) != MAIN:
                raise ProjectRefusedError(
                    "you may stop only your own helpers, and you have none; ask your "
                    "project's lead, or your person"
                )
            names = ", ".join(b.name for b in pool[:30]) or "none"
            raise ProjectRefusedError(
                f"no agent or project called {who!r} that you can stop "
                f"(agents you can stop: {names})"
            )
        why = f"{bot.name} stopped it"
        stopped: list[Stopped] = []
        chosen = {t.id for t in targets}
        also: dict[uuid.UUID, str] = {}
        async with self._uow.transaction() as uow:
            for t in targets:
                was_working = await _is_working(uow, t)
                await uow.bots.set_flags(t.id, stop_requested=True)
                dropped = await uow.groups.cancel_checks(t.id, why)
                asks = 0
                for request in await uow.requests.open_for(t.id) + await uow.requests.open_from(
                    t.id
                ):
                    # Never the bot taking this step: it may be the one answering a
                    # stopped agent's ask, and would end its own turn mid-stop.
                    halted = await RequestService.cancel_in(uow, request, spare=bot.id)
                    asks += 1
                    if halted is not None and halted.id not in chosen:
                        also[halted.id] = halted.name
                for wake in await uow.groups.queued_for(t.id):
                    if await uow.groups.cancel_wake(wake.id, why):
                        dropped += 1
                stopped.append(Stopped(t.name, was_working, dropped, asks))
        # An agent that was working on a cancelled ask was stopped too: said, not hidden.
        stopped += [Stopped(name, True, 0, 0) for name in also.values()]
        self._forget_overview(bot)
        return stopped

    async def create_project_agent(
        self,
        bot: BotRow,
        *,
        run_id: Any,
        step: int,
        project: str | None,
        name: str,
        label: str,
        role: str,
        brief: BotBrief | None = None,
        seed_memories: list[str] | None = None,
        project_role: str | None = None,
        template: str | None = None,
    ) -> tuple[BotRow, Any, bool]:
        """An agent hired into a project — by a main agent into any, or by a project
        agent into its own as far as its role allows (`hire_agents`): a project agent of
        its person's, heading its own team there, not a helper under whoever hired it.
        Returns `(agent, project, created)`; idempotent per `(run, step)`.

        `template` starts it from a gallery template (`hireable`): the kit's brief, with
        what the hirer wrote over it — the role as its mission here, and the fields of
        `brief` it changed — and the kit's skills, routines (paused) and rules, as a
        person's import brings them (`org.templates.preview`)."""
        if project_role is not None and project_role not in ROLES:
            raise ProjectRefusedError(f"a role is one of {', '.join(ROLES)}")
        aid = helper_id(run_id, step)
        async with self._uow.transaction() as uow:
            found = await self._project_for(uow, bot, project)
            self._allow(bot, "hire_agents", found)
            existing = await uow.bots.get(aid)
            if existing is not None:
                return existing, found, False
            here = await uow.bots.in_project(found.id)
            if any(b.name.lower() == name.strip().lower() for b in here):
                raise ProjectRefusedError(
                    f'"{found.name}" already has an agent called {name!r}; message it instead'
                )
            kit = (
                await _kit(uow, bot.organization_id, template)
                if template and template.strip()
                else None
            )
            if self._plan_limits:
                await _agent_slot(uow, bot.organization_id)
            actor_name = actor_name_for(name, aid.hex[:6])
            await publish_bot_actor(uow, bot.organization_id, actor_name)
            made_from = kit.template if kit is not None else None
            await uow.bots.create(
                aid,
                bot.organization_id,
                actor_name=actor_name,
                name=name.strip(),
                label=label or (made_from.label if made_from else ""),
                description=role,
                avatar=made_from.avatar if made_from else "",
                appearance=(
                    made_from.appearance.model_dump()
                    if made_from is not None and made_from.appearance is not None
                    else None
                ),
                created_by="bot",
                owner_member_id=bot.owner_member_id,
            )
            if made_from is not None:
                # The kit's brief, and the hirer's words over it: what it changed, and
                # the role as its mission here — the kit's mission is the generic job.
                first = (brief or BotBrief()).model_copy()
                base = made_from.brief or BotBrief()
                merged = {k: v for k, v in first.model_dump().items() if v not in ("", [], None)}
                first = BotBrief.model_validate({**base.model_dump(), **merged})
                if not (brief and brief.mission.strip()):
                    first = first.model_copy(update={"mission": role})
            else:
                first = brief or BotBrief()
            if not first.mission.strip():
                first = first.model_copy(update={"mission": role})
            await write_brief(
                uow,
                aid,
                first,
                revision=revision_id(run_id, step, aid),
                editor_kind="parent",
                editor_bot_id=bot.id,
                editor_name=bot.name,
                reason=f"Hired into {found.name} by {bot.name}",
            )
            for i, fact in enumerate(seed_memories or []):
                if fact.strip():
                    await store_memory(
                        uow,
                        aid,
                        new_id=memory_id("seed", aid, i),
                        content=fact,
                        kind="fact",
                        importance=3,
                        source_kind="parent",
                        source_name=bot.name,
                    )
            made = await uow.bots.get(aid)
            assert made is not None
            if kit is not None:
                await _set_up_kit(uow, made, kit, factory=self._uow, hirer=bot)
            await uow.bots.set_project(made.team_id, found.id)
            # A project with no lead gets its first: someone has to run it.
            role = project_role or ("member" if any(role_of(b) == "lead" for b in here) else "lead")
            if role != "member":
                await uow.bots.set_role(aid, role)
            # A new hire joins the project's team chats, as a new employee joins the
            # team's channel — where there is room.
            for gid in await uow.projects.groups(found.id):
                members = [m for m, *_ in await uow.groups.members(gid)]
                if aid not in members and len(members) < MAX_MEMBERS:
                    await uow.groups.set_members(gid, [*members, aid])
            await uow.projects.touch(found.id)
            made = await uow.bots.get(aid)
        assert made is not None
        self._forget_overview(bot)
        return made, found, True

    async def _hiring(self, bot: BotRow) -> str:
        """How to staff a project, and the templates there are to hire from — for an
        agent that may hire (a main agent, a project's lead)."""
        async with self._uow() as uow:
            found = await hireable(uow, bot.organization_id)
        kits = "; ".join(
            f"{h.key} — {h.template_json.get('label') or h.template_json.get('name', '')}"
            + (f": {h.blurb}" if h.blurb else "")
            for h in found
        )
        return (
            "\n- STAFFING A PROJECT. When your person wants a project set up, or its team "
            "made, work out the jobs its goal needs — for a product launch, say: a lead to "
            "run it, an agent per marketing channel they named, sales and leads, content, "
            "support — and hire them, not just a lead: the lead first (project_role = "
            "lead), then one agent per job (member; reviewer for one that checks others' "
            "work). Name each for its job. Hire from a template when one fits the job "
            "(create_bot with project and template = its key): it brings a tested brief, "
            "skills, routines and rules. Either way make it THIS project's agent: text = "
            "its mission here; brief = duties, boundaries and style for this product, "
            "audience and channels; seed_memories = the facts it needs (what the product "
            "is, who buys it, prices, links, the channels and groups to work in). No "
            "template fits → create_bot without one and write the whole brief. Don't hire "
            "for jobs the goal doesn't need, or twice for one job. Then put the first work "
            "on the board (create_task, one per agent, with an owner), and reply with who "
            "does what, the first tasks, and what your person must do — connect an app, "
            "turn on a routine (a template's routines arrive paused), answer a question."
            + (f"\n  TEMPLATES: {kits}." if kits else "")
        )

    # --- roles and the task board ---------------------------------------------------------

    async def assign_role(self, bot: BotRow, *, agent: str, role: str) -> tuple[BotRow, Any]:
        """Give one of a project's agents its role (`assign_roles`); a new lead replaces
        the old one, who becomes a member."""
        if role not in ROLES:
            raise ProjectRefusedError(f"a role is one of {', '.join(ROLES)}")
        target = (
            bot if agent.strip().lower() == bot.name.lower() else await self.reachable(bot, agent)
        )
        if target is None:
            raise ProjectRefusedError(f"no agent called {agent!r} that you can reach")
        if level_of(target) == MAIN or target.project_id is None:
            raise ProjectRefusedError(f"{target.name} is in no project, so it has no role there")
        async with self._uow.transaction() as uow:
            project = await uow.projects.get(target.project_id)
            assert project is not None
            self._allow(bot, "assign_roles", project)
            await uow.bots.set_role(target.id, role)
            done = await uow.bots.get(target.id)
        assert done is not None
        self._forget_overview(bot)
        return done, project

    async def may_edit(self, bot: BotRow, target: BotRow) -> bool:
        """Whether `bot` may rewrite `target`'s brief and memory: a main agent any agent
        below it; a project agent the agents of its own project, as its role allows."""
        if level_of(target) == MAIN:
            return False
        if level_of(bot) == MAIN:
            return True
        if target.project_id is None or target.project_id != bot.project_id:
            return False
        async with self._uow() as uow:
            project = await uow.projects.get(target.project_id)
        return project is not None and may(bot, "edit_briefs", project.id, project.permissions)

    async def board(self, bot: BotRow, project: str | None = None) -> tuple[Any, list[Any]]:
        async with self._uow() as uow:
            found = await self._project_for(uow, bot, project)
            return found, await uow.projects.tasks(found.id)

    @staticmethod
    def _member(team: list[BotRow], bot: BotRow, name: str | None) -> BotRow | None:
        wanted = (name or "").strip().lower()
        if wanted in ("me", "myself", bot.name.lower()):
            return bot
        return next((b for b in team if b.name.lower() == wanted), None)

    async def create_task(
        self,
        bot: BotRow,
        *,
        run_id: Any,
        step: int,
        project: str | None,
        title: str,
        detail: str = "",
        owner: str | None = None,
        due_in_days: int | None = None,
    ) -> TaskChange:
        """Add a task to a project's board (`create_tasks`); giving it to someone else
        takes `assign_tasks`, and wakes them with it."""
        if _REVIEW_TASK.match(title):
            raise ProjectRefusedError(
                "review is a stage of a task, not a task of its own: the owner sets the task "
                "it reviews to status = review, and the reviewers are told then. Make only "
                "the task that does the work."
            )
        async with self._uow.transaction() as uow:
            found = await self._project_for(uow, bot, project)
            self._allow(bot, "create_tasks", found)
            team = await uow.bots.in_project(found.id)
            who = self._member(team, bot, owner) if owner else None
            if owner and who is None:
                raise ProjectRefusedError(
                    f'no agent called {owner!r} in "{found.name}" (its agents: '
                    + (", ".join(b.name for b in team) or "none")
                    + ")"
                )
            if who is not None and who.id != bot.id:
                self._allow(bot, "assign_tasks", found)
            same = _task_key(title)
            twin = next(
                (
                    t
                    for t in await uow.projects.tasks(found.id, open_only=True)
                    if _task_key(t.title) == same
                ),
                None,
            )
            if twin is not None:
                raise ProjectRefusedError(
                    f'that is task #{twin.number} already ("{twin.title}", '
                    f"{STATUS_WORDS[twin.status]}) — update_task it (ticket = {twin.number}) "
                    "instead of adding it again"
                )
            due = (
                dt.datetime.now(dt.UTC) + dt.timedelta(days=due_in_days)
                if due_in_days is not None
                else None
            )
            task = await uow.projects.add_task(
                uuid.uuid5(uuid.NAMESPACE_URL, f"bottask:{run_id}:{step}"),
                found.id,
                title=title.strip(),
                detail=detail.strip(),
                owner_bot_id=who.id if who is not None else None,
                created_by=bot.name,
                due_at=due,
            )
            await uow.projects.touch(found.id)
        self._forget_overview(bot)
        notices = []
        if who is not None and who.id != bot.id:
            notices.append((who, _assigned(task, found, bot), True))
        return TaskChange(task, found, notices, "", f'added #{task.number} "{task.title}"')

    async def update_task(
        self,
        bot: BotRow,
        *,
        project: str | None,
        number: int,
        status: str | None = None,
        owner: str | None = None,
        notes: str | None = None,
        title: str | None = None,
        detail: str | None = None,
        due_in_days: int | None = None,
    ) -> TaskChange:
        """Move a task along, as one's role allows: its owner moves it — to review when
        it is ready, not to done while the project has a reviewer; a reviewer passes it
        or sends it back (`review_tasks`); `update_any_task` moves anyone's; taking an
        unowned task is anyone's, giving one to someone else `assign_tasks`."""
        if status is not None and status not in TASK_STATUSES:
            raise ProjectRefusedError(f"a status is one of {', '.join(TASK_STATUSES)}")
        async with self._uow.transaction() as uow:
            found = await self._project_for(uow, bot, project)
            task = await uow.projects.task_numbered(found.id, number)
            if task is None:
                raise ProjectRefusedError(f'"{found.name}" has no task #{number}')
            team = await uow.bots.in_project(found.id)
            perms = found.permissions
            anyone = may(bot, "update_any_task", found.id, perms)
            mine = task.owner_bot_id == bot.id
            fields: dict[str, Any] = {}
            who: BotRow | None = None
            if owner is not None:
                who = self._member(team, bot, owner)
                if who is None:
                    raise ProjectRefusedError(f'no agent called {owner!r} in "{found.name}"')
                taking = who.id == bot.id and task.owner_bot_id is None
                if not taking and not may(bot, "assign_tasks", found.id, perms):
                    raise ProjectRefusedError(refusal(bot, "assign_tasks"))
                fields["owner_bot_id"] = who.id
            if (title or detail or due_in_days is not None) and not (anyone or mine):
                raise ProjectRefusedError(refusal(bot, "update_any_task"))
            if title:
                fields["title"] = title.strip()
            if detail is not None and detail.strip():
                fields["detail"] = detail.strip()
            if due_in_days is not None:
                fields["due_at"] = dt.datetime.now(dt.UTC) + dt.timedelta(days=due_in_days)
            reviewers = [b for b in team if role_of(b) == "reviewer" and b.id != bot.id]
            verdict = (
                status in ("done", "doing")
                and task.status == "review"
                and may(bot, "review_tasks", found.id, perms)
            )
            if status is not None and status == task.status and task.status in CLOSED:
                raise ProjectRefusedError(
                    f"task #{task.number} is already {STATUS_WORDS[task.status]} — nothing to "
                    "do; leave it"
                )
            if status == "cancelled" and task.status == "done":
                raise ProjectRefusedError(
                    f"task #{task.number} is done — its work happened and stays on the "
                    "record. To drop a duplicate, cancel the copy that is not done; if both "
                    "are, leave them"
                )
            if status == "cancelled" and status != task.status:
                if not (anyone or task.created_by == bot.name):
                    boss = next((b.name for b in team if role_of(b) == "lead"), "the lead")
                    raise ProjectRefusedError(
                        "only the project's lead, or whoever added a task, cancels it: say "
                        f"why in its notes, and ask {boss} to cancel it"
                    )
                fields["status"] = status
            elif status is not None and status != task.status:
                if not (anyone or verdict or mine):
                    raise ProjectRefusedError(
                        "it is not your task; " + refusal(bot, "update_any_task")
                    )
                if status == "done" and mine and not (anyone or verdict) and reviewers:
                    raise ProjectRefusedError(
                        "send it to review (status = review): a reviewer passes it"
                    )
                fields["status"] = status
            looped = False
            if fields.get("status") == "doing" and task.status == "review":
                # Sent back from review: one more round. Past the project's limit the
                # task is blocked as a review loop, for a person to settle (E1).
                rounds = task.review_rounds + 1
                fields["review_rounds"] = rounds
                limit = (await settings_for(uow, bot)).max_review_rounds
                if rounds > limit:
                    looped = True
                    fields["status"] = "blocked"
                    fields["block_reason"] = "review loop"
                    notes = (
                        f"{notes.strip()} " if notes and notes.strip() else ""
                    ) + f"(Blocked: sent back from review {rounds} times.)"
            if notes and notes.strip():
                line = f"{bot.name}: {notes.strip()}"
                fields["notes"] = (f"{task.notes}\n{line}" if task.notes else line)[-4_000:]
            await uow.projects.update_task(task.id, fields)
            after = await uow.projects.task(task.id)
            assert after is not None
            await uow.projects.touch(found.id)
            if after.status in CLOSED:
                # Requests about it are finished; an owner working on a cancelled task is
                # stopped (E4).
                await close_task_requests(uow, after)
        self._forget_overview(bot)

        lead = next((b for b in team if role_of(b) == "lead"), None)
        owner_row = next((b for b in team if b.id == after.owner_bot_id), None)
        notices: list[tuple[BotRow, str, bool]] = []
        alert = ""
        ref = f'#{after.number} "{after.title}" in "{found.name}"'
        said = f" Notes: {notes.strip()}" if notes and notes.strip() else ""
        if who is not None and who.id != bot.id:
            notices.append((who, _assigned(after, found, bot), True))
        moved = "status" in fields
        if moved and after.status == "review":
            for r in reviewers or ([lead] if lead is not None and lead.id != bot.id else []):
                notices.append(
                    (
                        r,
                        f"{bot.name} sent task {ref} to review.{said} Read the work as it is "
                        "now (its latest version), check it against the task and the "
                        f"project's instructions, then update_task (ticket = {after.number}) "
                        "with status = done to pass it, or status = doing with notes saying "
                        "exactly what to fix. Review it on this task — not as a new one.",
                        True,
                    )
                )
        elif moved and verdict and not looped and owner_row is not None and owner_row.id != bot.id:
            word = "passed review — it is done" if after.status == "done" else "was sent back"
            notices.append(
                (
                    owner_row,
                    f"Your task {ref} {word} by {bot.name}.{said}",
                    # Sent back is work to do; passed is news.
                    after.status != "done",
                )
            )
        elif moved and after.status == "blocked" and looped:
            if lead is not None and lead.id != bot.id:
                notices.append(
                    (
                        lead,
                        f"Task {ref} went round review {after.review_rounds} times and is "
                        "blocked as a review loop. Your person decides how it goes on.",
                        False,
                    )
                )
            alert = f"Task {ref} is blocked: a review loop."
        elif moved and after.status == "blocked":
            if lead is not None and lead.id != bot.id:
                notices.append(
                    (
                        lead,
                        f"{bot.name} is blocked on task {ref}.{said} Unblock it or re-plan.",
                        True,
                    )
                )
            alert = f"Task {ref} is blocked.{said}"
        elif (
            moved
            and after.status == "cancelled"
            and owner_row is not None
            and owner_row.id != bot.id
        ):
            notices.append(
                (owner_row, f"{bot.name} cancelled task {ref} — stop work on it.{said}", False)
            )
        elif moved and after.status == "done" and lead is not None and lead.id != bot.id:
            notices.append((lead, f"{bot.name} finished task {ref}.{said}", False))
        changed = ", ".join(
            {"owner_bot_id": "owner"}.get(k, k) for k in sorted(fields) if k != "notes"
        )
        line = f"task #{after.number}: " + (
            f"{STATUS_WORDS[after.status]}" if moved else (changed or "noted")
        )
        return TaskChange(after, found, notices, alert, line)

    async def pending(self, pending_id_: uuid.UUID) -> BotPendingRow | None:
        async with self._uow() as uow:
            return await uow.bots.get_pending(pending_id_)

    async def notify(
        self, bot: Any, kind: str, body: str, *, run_id: Any, step: int, url: str = ""
    ) -> None:
        """Tell the person's devices (`runtime.runtime.notifier` sends it). Idempotent
        per `(run, step)`, like the line in the conversation it is about."""
        title = {
            "question": f"{bot.name} has a question",
            "approval": f"{bot.name} needs your approval",
            "sign_in": f"{bot.name} needs you to sign in",
        }.get(kind, bot.name)
        async with self._uow.transaction() as uow:
            if not await may_push(uow, bot, kind):
                return
            await uow.push.notify(
                message_id(run_id, step, f"notify:{kind}"),
                bot.organization_id,
                bot_id=bot.id,
                kind=kind,
                title=title,
                body=" ".join(body.split())[:240],
                url=url or f"/?bot={bot.id}",
                member_id=await _audience(uow, bot),
            )

    async def end_turn(
        self, bot_id: uuid.UUID, *, needs_attention: bool = False, unread: bool = True
    ) -> None:
        """`unread=False` for a turn with nothing to tell — a check-in that found nothing
        new should not light the bot up in the sidebar every few minutes.

        `needs_attention=True` raises the flag; False does not lower it on its own say:
        it is recomputed from what is still waiting on the person (`org.attention`), so
        a check-in ending quietly does not erase a question asked an hour ago (C3)."""
        async with self._uow.transaction() as uow:
            await uow.bots.set_flags(bot_id, stop_requested=False)
            if needs_attention:
                await uow.bots.set_flags(bot_id, needs_attention=True)
            else:
                await attention_refresh(uow, bot_id)
            if not unread:
                return
            await uow.bots.set_flags(bot_id, unread=True)
            await uow.bots.touch(bot_id)

    # --- the login vault -----------------------------------------------------------
    #
    # Metadata only. Nothing here can decrypt an entry — that is `runtime.gateway.vault`,
    # opened by the browser tool at the moment it types — so a run deciding whether to
    # fill a form knows which logins exist and what they can answer, and nothing more.

    async def vault_options(self, bot: BotRow, host: str) -> list[VaultOption]:
        async with self._uow() as uow:
            rows = await uow.vault.options(
                bot.organization_id, site_of(host), bot.id, computer_profile(bot)
            )
        return [vault_option(r) for r in rows]

    async def request_credentials(
        self,
        bot: BotRow,
        *,
        run_id: Any,
        step: int,
        host: str,
        page_url: str,
        purpose: str,
        fields: list[CredentialField],
        ask: set[str],
        thought: str,
        saved: list[VaultOption],
        retry: bool,
        reason: str,
        working: dict[str, Any] | None = None,
        screenshot_id: uuid.UUID | None = None,
    ) -> uuid.UUID:
        """Put a credential card in the conversation. Idempotent per `(run, step)`.

        The request keeps every field of the form (a confirm box is filled, not
        asked); the card shows the ones in `ask`. Neither holds a value — there is
        none yet, and when there is, it goes to the vault, not here.
        """
        rid = credential_request_id(run_id, step)
        shown = [f.as_dict() | {"ask": f.key in ask} for f in fields]
        async with self._uow.transaction() as uow:
            await uow.vault.add_request(
                rid,
                bot.id,
                run_id=uuid.UUID(str(run_id)),
                host=site_of(host),
                page_url=page_url,
                purpose=purpose,
                fields=shown,
                working=working,
            )
            await uow.bots.add_message(
                message_id(run_id, step, "credentials"),
                bot.id,
                role="credentials",
                content=thought,
                payload={
                    "credential_request_id": str(rid),
                    "host": site_of(host),
                    "page_url": page_url[:500],
                    "purpose": purpose,
                    "fields": [
                        {"key": f.key, "kind": f.kind, "label": f.label}
                        for f in fields
                        if f.key in ask
                    ],
                    "saved": [{"id": str(o.id), "label": o.label} for o in saved],
                    "retry": retry,
                    "reason": reason,
                    **({"screenshot_id": str(screenshot_id)} if screenshot_id else {}),
                },
                run_id=uuid.UUID(str(run_id)),
            )
            await uow.bots.set_flags(bot.id, needs_attention=True, unread=True)
            await RequestService.waiting_person(uow, uuid.UUID(str(run_id)), "a sign-in")
            if await may_push(uow, bot, "sign_in"):
                await uow.push.notify(
                    message_id(run_id, step, "notify:sign_in"),
                    bot.organization_id,
                    bot_id=bot.id,
                    kind="sign_in",
                    title=f"{await _working_for(uow, bot, run_id)} needs you to sign in",
                    body=f"{site_of(host)} — {purpose.replace('_', ' ')}",
                    url=f"/?bot={bot.id}",
                    member_id=await _audience(uow, bot),
                )
        return rid

    async def credential_request(self, request_id: uuid.UUID) -> CredentialRequestRow | None:
        async with self._uow() as uow:
            return await uow.vault.get_request(request_id)


def vault_option(row: VaultEntryRow) -> VaultOption:
    return VaultOption(
        id=row.id,
        kind="once" if row.kind == "once" else "saved",
        host=row.host,
        kinds=frozenset(row.kinds),
        label=row.label,
        auto_use=row.auto_use,
    )


# --- hiring from templates ----------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Hireable:
    """A project-level template an agent may hire from: the gallery's published ones,
    or the runtime's own catalogue before the gallery is filled in."""

    key: str
    blurb: str
    template_json: dict[str, Any]


async def hireable(uow: UnitOfWork, organization_id: uuid.UUID) -> list[Hireable]:
    from runtime.org.catalogue import CATALOGUE, level_of_category

    rows = await uow.gallery.for_organization(organization_id)
    if rows:
        # The gallery is filled in: only what it publishes — a template an admin hid
        # stays hidden, even when that leaves nothing to hire from.
        return [
            Hireable(r.key, r.blurb, r.template)
            for r in rows
            if r.status == "published" and level_of_category(r.category) == "project"
        ]
    return [
        Hireable(e.key, e.blurb, e.template.model_dump(mode="json"))
        for e in CATALOGUE
        if level_of_category(e.category) == "project"
    ]


async def _kit(uow: UnitOfWork, organization_id: uuid.UUID, wanted: str) -> Any:
    """The template `wanted` names (its key, name or job title), as its import would
    bring it; a refusal names the ones there are."""
    from runtime.domain.templates import BotTemplate, TemplateError
    from runtime.org.templates import preview

    found = await hireable(uow, organization_id)
    key = wanted.strip().lower()
    hit = next(
        (
            h
            for h in found
            if key
            in (
                h.key.lower(),
                str(h.template_json.get("name", "")).lower(),
                str(h.template_json.get("label", "")).lower(),
            )
        ),
        None,
    )
    if hit is None:
        raise ProjectRefusedError(
            f"no template {wanted!r}; the templates are: "
            + ", ".join(h.key for h in found)
            + " — or leave template out and write the agent yourself"
        )
    try:
        # Published templates were read by an admin or ship with the runtime: their
        # skills arrive ready, as the gallery's import brings them.
        return preview(BotTemplate.model_validate(hit.template_json), skills_ready=True)
    except (TemplateError, ValueError) as exc:
        raise ProjectRefusedError(f"the template {hit.key!r} cannot be used: {exc}") from exc


async def _set_up_kit(
    uow: UnitOfWork, row: BotRow, kit: Any, *, factory: UnitOfWorkFactory, hirer: BotRow
) -> None:
    """A template's rules, routines and skills on an agent hired from it — the same
    setup a person's import does (`BotManager._set_up`), in the hire's transaction."""
    from runtime.domain.routines import RoutineError
    from runtime.domain.skills import SkillError
    from runtime.org.routines import RoutineService
    from runtime.org.skills import adopt_skill

    try:
        if kit.template.auto_review:
            await uow.bots.update(row.id, {"auto_review": True})
        for rule in kit.plan.rules:
            await uow.bots.put_rule(row.id, rule.action_type, rule.host, rule.decision)
        routines = RoutineService(factory)
        for spec in kit.plan.routines:
            await routines.insert(
                uow, row, spec, uuid.uuid4(), created_by_kind="bot", created_by_bot_id=hirer.id
            )
        for skill in kit.plan.skills:
            await adopt_skill(
                uow, row.organization_id, row.id, skill.name, skill.body, status=skill.status
            )
    except (RoutineError, SkillError) as exc:
        raise ProjectRefusedError(f"the template could not be set up: {exc}") from exc
