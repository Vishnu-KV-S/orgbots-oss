"""Bots — the values. Pure: no I/O, importable from a unit test with nothing running.

A bot is an actor plus a conversation. What lives here is everything about a bot that
can be decided without touching the world:

- `BotStep` — the one object the model produces per turn of the loop. Pinned as
  `BotStep@1` like every other model output, so "the model answered badly" and "we
  parsed it badly" stay distinguishable, and a malformed step gets one corrective
  retry through `call_structured` rather than a bespoke parser.
- `needs_approval` — the bot-level gate, as a function of the step, the element it
  touches and the person's rules. **Ask first wins**: an `ask` rule beats an `allow`
  rule for the same action, and both beat the model's own opinion of whether a step is
  sensitive — in the direction of asking, never of not asking.
- Deterministic message ids, so a replayed node re-writes the same rows.

The loop is a bounded one: a run is one turn of a conversation, capped at
`MAX_STEPS` actions. A task that needs more ends the turn with a progress report and
the person says "continue" — the same shape as a person checking in, and it keeps a
confused bot from spending a whole budget pool in one silent run.
"""

from __future__ import annotations

import hashlib
import re
import uuid
from dataclasses import dataclass
from typing import Annotated, Any, Literal
from urllib.parse import urlparse

from pydantic import BaseModel, ConfigDict, Field, model_validator

from runtime.domain.bot_memory import FACT_ASPECT_CHARS, BriefPatch, MemoryKind
from runtime.domain.routines import RoutineDraft
from runtime.domain.schemas import SCHEMAS
from runtime.domain.skills import SkillDraft

CHOSEN_TIER = "chosen"
"""The `WORK` tier of a bot whose person picked its model (`bots.model_id`): that model,
at the effort they picked. Declared in the bot's spec only while it has a pick
(`org.bots.bot_actor_spec`)."""
CHOSEN_THINK_TIER = "chosen_think"
"""The same picked model with thinking on: what a stuck step gets instead of `think`."""

MAX_STEPS = 24
"""Steps per run — one chunk of a turn, and a checkpoint, not where a task ends. A task
that needs more carries on in a new run (`bot.continue`) for as long as it is getting
somewhere; three chunks in a row that are not stop it (`graphs.bot_agent.graph`), and
`Settings.bot_auto_continue_chunks` is the runaway guard. With auto-continue off it
reports progress and waits for "continue"."""

BOT_TURN_PRIORITY = 80
"""Queue order, not admission. A bot turn is someone waiting at the chat box, so it is
claimed ahead of background work (cron firings, the department loop: the default 50).
Without it a scheduler catching up after downtime puts a "hi" behind every backlogged
research run, and with one worker slot that is hours. A long task's next chunk is the
same person's same turn, so it gets the same priority."""

LOG_KEEP = 20
"""Step-log lines carried in a turn's state and shown to the model. Long enough to hold
a whole round of trying menus: with 12, the first tries had scrolled out by the time the
bot came back round to them, and it tried them again."""

MAX_HISTORY_MESSAGES = 24
"""Conversation messages (person and bot, not activity) carried into a run's input."""

MAX_HELPERS = 5
"""Live helpers one bot may have created. A bot that wants a sixth reuses one."""

MAX_HELPER_DEPTH = 2
"""A person's bot is depth 0; its helper 1; the helper's helper 2, and no deeper.
The same bound as the runtime's delegation depth, which is what `ask_bot` rides on —
a bot that could create a helper it could never ask anything would be a bot that
creates litter."""

HELPER_REPLY_CHARS = 2_000
"""How much of a helper's answer is carried back into the asking bot's next prompt."""

MAX_PLAN_ITEMS = 10
PLAN_ITEM_CHARS = 200
NOTES_CHARS = 3_000
"""Working memory — a turn's plan and notes, rewritten by the model as it goes. Small on
purpose: it rides in every step's output, and a step that overflows `max_output_tokens`
is a malformed step. Past these the text is cut (`BotStep._clip`), not refused."""

THOUGHT_CHARS = 1_200
DIARY_CHARS = 600

ASK_CHARS = 300
MAX_ASK_ITEMS = 6
"""The request as the bot read it (`Ask`): a goal, where it is to be done, and what it
must meet — each line short, because it rides in every step's prompt."""
MAX_ASSUMED = 5
"""Guesses a request card holds: more than a handful is a task to ask about whole."""

STEER_INPUT_KEYS = frozenset(
    {
        "bot_id",
        "turn",
        "member_id",
        "voice",
        "resume_pending_id",
        "resume_credentials_id",
        "chunk",
        "carried",
        "follow_up",
        "mode",
        "message_id",
        "task_id",
        # Every turn is pinned to a conversation (migration 083); it says where, not who.
        "conversation_id",
    }
)
"""A run whose input holds only these is a turn of the bot's own conversation with its
person, which a new message from that person can steer (`steerable`). A group's turn, a
teammate's message, a routine, a check-in or a task from another bot holds more, and a
message still supersedes it."""

BOT_DELEGATION = {
    "enabled": True,
    "max_depth": MAX_HELPER_DEPTH,
    # One question at a time per bot — a turn is a sequence of steps, so a bot never
    # has two questions outstanding — and a tree-wide bound on how much can be live.
    "max_children": 1,
    "max_live_descendants": MAX_HELPER_DEPTH,
    "max_subtree_cost_cents": 600,
    "max_subtree_llm_calls": 150,
    "exhaustion_policy": "drain",
}
"""Every bot actor's delegation limits (`actors.delegation`), written when the bot is
created. The same for every bot, like its spec: what a bot may delegate is not
something a bot or its instructions can widen."""

BROWSER_ACTIONS = frozenset(
    {
        "navigate",
        "click",
        "type",
        "press",
        "select",
        "scroll",
        "hover",
        "back",
        "forward",
        "reload",
        "wait",
        "upload",
        "copy",
        "paste",
        "download",
        "point",
    }
)
"""Steps that become a `browser.act@1` call. Must match `runtime.computer.browser`, but
for `upload`, which the browser tool sends to the computer's upload endpoint with the
files' bytes (`gateway.builtin.browser`), and `point`, which a vision model first turns
into a `desktop_click` at a place on the whole screen (`graphs.bot_agent.point`)."""

MAX_UPLOAD_FILES = 10
MAX_ATTACH_FILES = 10
"""Files one reply may send the person — a message's limit (`domain.files`)."""

TURN_ENDING = frozenset({"reply", "ask_user", "check_back"})

MIN_CHECK_MINUTES = 1
MAX_CHECK_MINUTES = 24 * 60
MAX_CHECKS = 48
"""Check-ins in a row (`check_back` on a check-in's own turn). A watch that has looked
this many times with nobody stepping in ends and tells its person, rather than polling a
quiet page for ever on their budget; their next message starts the count again."""

TASK_CHARS = 2_000

ROUTINE_ACTIONS = frozenset({"save_routine", "delete_routine"})
"""Steps on the bot's own routines (`domain.routines`) — runtime state, like memory."""

SKILL_ACTIONS = frozenset({"save_skill", "use_skill"})
"""Steps on the organization's skills library (`domain.skills`)."""

FILE_ACTIONS = frozenset(
    {
        "list_files",
        "read_file",
        "write_file",
        "append_file",
        "edit_file",
        "move_file",
        "delete_file",
    }
)
"""Steps on the team's shared drive (`domain.files`). Like memory, the drive is the
runtime's own state, so these are not tool calls: nothing leaves the database."""

CROSS_DRIVE_ACTIONS = frozenset(
    {"list_files", "read_file", "write_file", "append_file", "edit_file"}
)
"""File steps that may name another bot's drive (`bot`): reads where `domain.levels` lets
a bot read, writes only for a main agent into a drive below it."""

MAX_SEED_MEMORIES = 10
"""What a bot may hand a helper it creates, as the helper's first memories."""
"""Steps that hand the conversation back to the person."""

ACTIONS_NEEDING_ELEMENT = frozenset({"click", "type", "select", "hover", "upload", "paste"})

StepAction = Literal[
    "navigate",
    "click",
    "type",
    "press",
    "select",
    "scroll",
    "hover",
    "back",
    "forward",
    "reload",
    "wait",
    "upload",
    "copy",
    "paste",
    "download",
    "point",
    "observe",
    "remember",
    "reply",
    "ask_user",
    "create_bot",
    "ask_bot",
    "recall",
    "forget",
    "update_brief",
    "sign_in",
    "list_files",
    "read_file",
    "write_file",
    "append_file",
    "edit_file",
    "move_file",
    "delete_file",
    "look",
    "web_search",
    "save_routine",
    "delete_routine",
    "save_skill",
    "use_skill",
    "run_command",
    "copy_file",
    "message_bot",
    "stop_bot",
    "read_chat",
    "use_connector",
    "check_back",
    "cancel_check",
    "create_project",
    "update_project",
    "add_to_project",
    "delete_project",
    "delete_bot",
    "assign_role",
    "create_task",
    "update_task",
    "calculate",
    "list_sheets",
    "read_sheet",
    "write_sheet",
    "list_events",
    "create_event",
    "update_event",
    "cancel_event",
]

SHEET_ACTIONS = frozenset({"calculate", "list_sheets", "read_sheet", "write_sheet"})
"""Sheets (`domain.sheets`) in the bot's project or its person's main space, and the
calculator. Like the drive, the runtime's own state: nothing leaves the database."""

SHEET_WRITE_CELLS = 400
SHEET_WRITE_ROWS = 200
SHEET_WRITE_COLS = 40

CALENDAR_ACTIONS = frozenset({"list_events", "create_event", "update_event", "cancel_event"})
"""The calendar (`domain.calendar`) of the bot's project, or its person's main space."""

BOARD_ACTIONS = frozenset({"assign_role", "create_task", "update_task"})
"""A project's roles and task board (`domain.roles`), as far as the bot's role allows."""

PROJECT_ACTIONS = frozenset(
    {"create_project", "update_project", "add_to_project", "delete_project"}
)
"""A main agent running the app: making projects, editing them, moving agents into them
(`BotService.create_project` …). Only a main agent may; anyone else is told so."""

DESTRUCTIVE_ACTIONS = frozenset({"delete_project", "delete_file", "delete_routine", "delete_bot"})
"""Steps that undo someone's work. Whatever the bot's rules or Auto Review say, each
waits for its person's own yes on an approval card — with a notification — and only
then runs, exactly as approved (`graphs.bot_agent.graph`, the resumed turn)."""

PROJECT_NAME_CHARS = 80
PROJECT_TEXT_CHARS = 2_000


class TaskDraft(BaseModel):
    """A task on a project's board as a bot writes one: a new one by its title, an
    existing one by its number (#3 is 3)."""

    model_config = ConfigDict(extra="forbid")

    number: int | None = Field(default=None, ge=1, description="For update_task: which task.")
    title: str | None = Field(default=None, max_length=200)
    detail: str | None = Field(
        default=None, max_length=2_000, description="What done looks like, and what it needs."
    )
    owner: str | None = Field(
        default=None, max_length=80, description="Who does it: an agent's name, or me."
    )
    status: Literal["todo", "doing", "review", "done", "blocked", "cancelled"] | None = None
    notes: str | None = Field(
        default=None, max_length=1_000, description="A progress note, added to the task's log."
    )
    due_in_days: int | None = Field(default=None, ge=0, le=365)
    project: str | None = Field(
        default=None,
        max_length=PROJECT_NAME_CHARS,
        description="Which project's board: a main agent names it; a project agent's own "
        "is used when this is left out.",
    )


class ProjectDraft(BaseModel):
    """A project as a main agent writes one: `name` names it (or the one to change)."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=PROJECT_NAME_CHARS)
    new_name: str | None = Field(
        default=None, max_length=PROJECT_NAME_CHARS, description="For update_project: a rename."
    )
    description: str | None = Field(
        default=None,
        max_length=PROJECT_TEXT_CHARS,
        description="What the project is, in a sentence or two.",
    )
    instructions: str | None = Field(
        default=None,
        max_length=PROJECT_TEXT_CHARS,
        description="Standing instructions every agent in the project follows.",
    )


CellInput = str | float | bool | None


class SheetDraft(BaseModel):
    """Which sheet a sheet step is about, and what it writes."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(default="", max_length=80, description="The sheet's name.")
    project: str | None = Field(
        default=None,
        max_length=PROJECT_NAME_CHARS,
        description="Main agents: a project's name for that project's sheets; leave out "
        "for your person's main space. Project agents: leave out.",
    )
    tab: str | None = Field(default=None, max_length=31, description="The tab; default the first.")
    range: str | None = Field(
        default=None,
        max_length=40,
        description="For read_sheet: cells to read, like A1:F40 (default: all that is "
        "filled). For write_sheet with format: the cells the format is for.",
    )
    cells: dict[str, CellInput] | None = Field(
        default=None,
        description='For write_sheet: cells to set, {"B2": 1200, "B9": "=SUM(B2:B8)", '
        '"A1": "Item"}; "" clears one. Formulas start with =, in Excel\'s language.',
    )
    rows: list[list[CellInput]] | None = Field(
        default=None,
        description="For write_sheet: a block of rows to write, top-left at `at` — how "
        "a table goes in.",
    )
    at: str | None = Field(
        default=None, max_length=8, description="For rows: the top-left cell (default A1)."
    )
    format: dict[str, Any] | None = Field(
        default=None,
        description="For write_sheet: a format for `range` — num (number, percent, "
        "currency, date), dp (decimals), cur (currency sign), b (bold), i, align, "
        "color and fill (#rrggbb).",
    )

    @model_validator(mode="after")
    def _sizes(self) -> SheetDraft:
        if self.cells and len(self.cells) > SHEET_WRITE_CELLS:
            raise ValueError(f"write at most {SHEET_WRITE_CELLS} cells a step")
        if self.rows and (
            len(self.rows) > SHEET_WRITE_ROWS or any(len(r) > SHEET_WRITE_COLS for r in self.rows)
        ):
            raise ValueError(
                f"write at most {SHEET_WRITE_ROWS} rows of {SHEET_WRITE_COLS} cells a step"
            )
        return self


class EventDraft(BaseModel):
    """An event a calendar step makes, changes or cancels."""

    model_config = ConfigDict(extra="forbid")

    id: str | None = Field(
        default=None,
        max_length=40,
        description="For update_event and cancel_event: the event's id from your calendar "
        "(the eight characters in brackets).",
    )
    project: str | None = Field(
        default=None,
        max_length=PROJECT_NAME_CHARS,
        description="Main agents: a project's name for its calendar; leave out for your "
        "person's main space. Project agents: leave out.",
    )
    title: str | None = Field(default=None, max_length=200)
    start: str | None = Field(
        default=None,
        max_length=40,
        description="2026-12-10T15:00 in `timezone` (or with an offset); a date alone "
        "(2026-12-10) for an all-day event. For list_events: where the list starts.",
    )
    end: str | None = Field(
        default=None, max_length=40, description="Default: an hour after the start."
    )
    timezone: str | None = Field(
        default=None,
        max_length=64,
        description="Where it happens, like Asia/Colombo. Leave out for your person's own "
        "zone (named in your Calendar section); never guess one.",
    )
    all_day: bool | None = None
    repeat: str | None = Field(
        default=None,
        max_length=200,
        description="Only when your person asks for a repeating event: daily, weekdays, "
        "weekly, fortnightly, monthly, yearly, or an RRULE (FREQ=WEEKLY;BYDAY=MO,TH; "
        "FREQ=MONTHLY;BYDAY=-1FR; COUNT=6); none to stop. A one-off event has none — "
        "every repeat puts the event on more days of everyone's calendar.",
    )
    location: str | None = Field(default=None, max_length=300)
    notes: str | None = Field(default=None, max_length=4_000)
    attendees: list[Annotated[str, Field(max_length=200)]] | None = Field(
        default=None,
        max_length=50,
        description="Who comes: agents by name (an agent attending is woken when it starts, "
        "with the event as its task), me for yourself, people by name or Name <email>.",
    )
    reminders: list[Annotated[int, Field(ge=0, le=40_320)]] | None = Field(
        default=None,
        max_length=5,
        description="Minutes before, when your person's phone reminds them (default [10]).",
    )
    occurrence: str | None = Field(
        default=None,
        max_length=40,
        description="For cancel_event on a repeating event: the date (or start) of the one "
        "occurrence to cancel; leave out to cancel the whole series.",
    )
    days: int | None = Field(
        default=None, ge=1, le=92, description="For list_events: how many days (default 7)."
    )


def source_of(run_input: dict[str, Any]) -> str:
    """What started a turn, in one word (`bot_run_links.source`): what the person's
    Inbox and the Agents view say about a turn that stopped."""
    if run_input.get("_delegation"):
        return "helper"
    if run_input.get("request_id") or run_input.get("from_bot_id"):
        return "request"
    if run_input.get("group_id"):
        return "group"
    if run_input.get("routine_id"):
        return "routine"
    if run_input.get("check_task"):
        return "check"
    if run_input.get("event_task"):
        return "event"
    return "person"


def steerable(run_input: dict[str, Any]) -> bool:
    """Whether a turn started with this input takes its person's new messages into its
    work while it runs (migration 057), rather than being superseded by them."""
    return run_input.get("turn") is not None and set(run_input) <= STEER_INPUT_KEYS


MAX_QUESTIONS = 4
MAX_OPTIONS = 8
QUESTION_CHARS = 300
OPTION_CHARS = 120


class Question(BaseModel):
    """One thing ask_user wants to know, in a shape the person can answer with a tap.

    `choice` is one of `options`, `multi` any of them, `confirm` yes or no (`options`
    may rename the two), and `text`, `number` and `date` are typed. A choice question
    takes a typed answer of the person's own too unless `other` is false. The answer
    comes back as the person's next message, written out in words.
    """

    model_config = ConfigDict(extra="forbid")

    question: str = Field(max_length=QUESTION_CHARS, description="The question, in a line.")
    kind: Literal["choice", "multi", "confirm", "text", "number", "date"] = Field(
        default="text",
        description="choice: pick one of options. multi: pick any of options. confirm: yes "
        "or no. text, number, date: typed.",
    )
    options: list[Annotated[str, Field(max_length=OPTION_CHARS)]] = Field(
        default_factory=list,
        max_length=MAX_OPTIONS,
        description="For choice and multi: 2 to 8 short answers, the one you recommend "
        "first. For confirm: optionally two labels to use instead of Yes and No.",
    )
    other: bool = Field(
        default=True,
        description="For choice and multi: let the person type an answer of their own.",
    )
    hint: str | None = Field(
        default=None,
        max_length=OPTION_CHARS,
        description="For text, number and date: an example answer, shown in the empty box.",
    )

    @model_validator(mode="after")
    def _check(self) -> Question:
        if self.kind in ("choice", "multi") and len(self.options) < 2:
            raise ValueError(f"a {self.kind} question needs at least 2 `options`")
        if self.kind == "confirm" and len(self.options) not in (0, 2):
            raise ValueError("a confirm question's `options` are two labels (yes, no) or none")
        return self


class Ask(BaseModel):
    """The latest request, as the bot read it — written once, kept all turn, checked
    against at every step and before the reply.

    Its point is the parts of a request that are not its topic. "On Claude, do a deep
    research on X" is about X, but *on Claude* and *deep research* are how it must be
    done, and a bot that kept only the topic in mind did its own Google search. Written
    down in the person's words, with nothing to say what kinds of thing count, it holds
    for an app, a site, a file, a tool, a format or a limit alike.
    """

    model_config = ConfigDict(extra="forbid")

    goal: str = Field(
        max_length=ASK_CHARS, description="What your person wants as the outcome, in a line."
    )
    where: str | None = Field(
        default=None,
        max_length=ASK_CHARS,
        description="Where or with what they said to do it, in their words — a site, an "
        "app, another AI assistant, a connected app, a tool, a file, an account, a mode or "
        'feature ("on Claude, with deep research"). Omit if they left it to you.',
    )
    must: list[Annotated[str, Field(max_length=ASK_CHARS)]] = Field(
        default_factory=list,
        max_length=MAX_ASK_ITEMS,
        description="Every other requirement in their words: what to include or leave "
        "out, sources, format, length, limits, deadlines, who it is for.",
    )
    assumed: list[Annotated[str, Field(max_length=ASK_CHARS)]] = Field(
        default_factory=list,
        max_length=MAX_ASSUMED,
        description="What you are deciding yourself because they did not say, where it "
        "changes what other people will see or what cannot be undone: the wording of a "
        "post or message, which of two files, which account or audience, an amount, a "
        "date. One short line each, with what you would choose. Not what a look at the "
        "page, a file or your memory settles — look first — and not how you do the work. "
        "While this is not empty, no step with real consequences is taken: ask first "
        "(ask_user, one message, your suggestion for each); what they settle goes into "
        "`must`. Empty when nothing of that kind is open.",
    )


def render_ask(ask: dict[str, Any]) -> list[str]:
    """The request, for the prompt and the chat."""
    lines = [f"Goal: {ask.get('goal', '')}"]
    if ask.get("where"):
        lines.append(f"Where / with what: {ask['where']}")
    lines += [f"Must: {item}" for item in ask.get("must") or []]
    lines += [f"Assumed, not confirmed: {item}" for item in ask.get("assumed") or []]
    return lines


class BotStep(BaseModel):
    """One decision. Exactly one action per step, and a reason for it."""

    model_config = ConfigDict(extra="forbid")

    thought: str = Field(
        max_length=THOUGHT_CHARS,
        description="Brief reasoning: what you see, what you are trying to do, and why "
        "this action is the next one. Shown to the person as your activity.",
    )
    plan: list[Annotated[str, Field(max_length=PLAN_ITEM_CHARS)]] = Field(
        default_factory=list,
        max_length=MAX_PLAN_ITEMS,
        description="Your plan for a task that takes more than a couple of steps: short "
        "checklist lines, each starting [x] done, [>] doing now or [ ] to do. Write it on "
        "the first step of such a task and rewrite it whenever it changes; an empty list "
        "keeps the plan you already have. Leave it empty for a plain reply.",
    )
    notes: str | None = Field(
        default=None,
        max_length=NOTES_CHARS,
        description="Your working notes for this task — what you have found so far (names, "
        "numbers, prices, links) and what you still need. Pages are gone once you leave "
        "them, so anything you will need later goes here. Replaces your previous notes: "
        "carry forward what still matters, concisely (at most 3,000 characters — a long "
        "finding goes in a file, with append_file). Omit to keep the notes you have.",
    )
    request: Ask | None = Field(
        default=None,
        description="The latest request, as you read it. Write it on the first step of "
        "every task, and again when a new message from your person changes it; omit it to "
        "keep the one you have. Leave it out for small talk.",
    )
    action: StepAction = Field(
        description="navigate/click/type/press/select/scroll/hover/back/forward/reload/"
        "wait drive the browser. observe re-reads the page. reply ends your turn with a "
        "message to the person. ask_user ends your turn with a question you need answered. "
        "MEMORY: remember saves something to long-term memory and continues (text = the "
        "memory, memory_kind, importance; memory = an [id] to revise an existing one; bot = "
        "one of your helpers to teach it instead of yourself). A fact about something that "
        "can change — an account's stage, a date, a price, who owns what — takes about (the "
        "thing) and aspect (what about it): a newer fact with the same about and aspect "
        "replaces the old one, so memory never holds two versions. path = the file you "
        "read it in, so you are told if that file changes. In a project, share = true "
        "records it for the whole team — decisions, approvals, dates and numbers your "
        "teammates need. forget deletes a memory "
        "(memory = its [id]; bot = a helper's name to edit its memory). recall searches your "
        "whole memory and past conversations (text = what to look for). BRIEF: update_brief "
        "changes a primary instruction — yours, or a helper's with bot = its name (brief = "
        "only the fields that change, text = why). TEAM: create_bot creates a helper bot "
        "under you (bot = its name, label = job title, text = its mission, brief = its full "
        "job brief, seed_memories = facts it should start out knowing). ask_bot gives one of "
        "your helpers a task and waits for its answer (bot = the helper's name, text = the "
        "task, with every fact it needs). PROJECTS (main agents only — you run your person's "
        "app): create_project makes a project (project = name, description, instructions). "
        "update_project changes one (project = its name, and new_name, description or "
        "instructions). add_to_project moves an agent into one (bot = the agent, project = the "
        "project's name) — a team's lead brings its team; a helper, yours or another main "
        "agent's, leaves its team to become that project's own agent. create_bot with "
        "project = a project's name makes a "
        "PROJECT agent there, working for your person — not a helper under you; add "
        "template = a key from TEMPLATES to start it from that ready-made kit, adapted to "
        "the project by what you write. "
        "delete_project deletes one (project = its name); its agents stay, out of any project. "
        "delete_bot deletes an agent (bot = its name): a main agent any agent below it, anyone "
        "their own helpers. ROLES AND TASKS (a project is run like a company: a lead, members, "
        "reviewers; what each may do is in your project section): assign_role gives an agent "
        "its role (bot, project_role); create_task adds a task to the board (ticket = title, "
        "owner, detail, due_in_days); update_task moves one (ticket = number, and status — "
        "todo, doing, review, done, blocked, cancelled — owner or notes). Move your own tasks "
        "as you work; send finished work to review. cancelled drops work that will not be "
        "done (a duplicate, a changed plan) — never mark it done. A main agent — or a "
        "project lead, for its project — may also update_brief and remember for any agent "
        "below it (bot = its name). Deleting anything (delete_project, delete_bot, "
        "delete_file, delete_routine) always waits for "
        "your person's approval on a card: take the step, and it is sent to them. SIGN-IN: "
        "sign_in hands a login, sign-up or "
        "verification-code form to the runtime, which fills it from your person's vault or "
        "asks them with a secure form (element = optional, any field of that form); you never "
        "see or type the values. FILES (your team's shared drive): list_files lists a folder "
        "(path = the folder, default /; or text = words to search file names and contents "
        "for). read_file reads a file (path; from_line to continue a long one). write_file "
        "creates a file, or replaces one you have read this turn (path, text = the whole "
        "content). append_file adds text at the end, creating the file if needed (path, "
        "text). edit_file replaces one passage (path, find = the exact text now in the file, "
        "text = what replaces it). move_file renames or moves a file (path, to). delete_file "
        "deletes one (path). VISION: look asks a vision model about what is on your screen "
        "right now (text = your question) — for images, charts, maps, colours and layout, "
        "or whenever the page listing does not explain what you see; with path = an image "
        "file in your team drive (an attachment, say) it looks at that instead. The answer "
        "comes back to you. point clicks something on your whole screen that has no "
        "[number] because it is not part of the page — a browser prompt (Allow, Open, Keep), "
        "a system dialog such as a file chooser, a native menu, or a spot on a canvas — "
        "found by a vision model from your words (text = what to click, precisely: 'the "
        "Open button at the bottom right of the file dialog'); then_type = text to type "
        "where that click left the keyboard, key = a key to press after (Enter, Escape, "
        "Control+A). Use the page's [numbers] whenever the thing has one. WEB: web_search "
        "asks the web how something is done and continues, without leaving your page "
        "(text = the question, naming the site or app "
        'and what you want, e.g. "How do I turn on Research mode on claude.ai?") — for '
        "where a feature lives on a site, what a setting is called now, or how a site does "
        "something you have not done before. The answer, with its sources, comes back to "
        "you. ROUTINES (recurring work, only when your person asks for it): "
        "save_routine creates or changes one of your routines by name (routine = name, "
        "instruction, cron, timezone, output; active=false pauses it). delete_routine "
        "removes one (routine = its name). SKILLS (your organization's shared how-tos): "
        "use_skill loads a skill so you can follow it (skill = its name). save_skill "
        "saves a procedure to the library when your person asks you to keep one, or "
        "after they show you a task (skill = name, title, when, inputs, steps, checks, "
        "output, approvals); an existing name changes that skill. TERMINAL: run_command "
        "runs a shell command (text = the command, timeout = seconds, up to 300) in your "
        "sandboxed /workspace, which all your person's bots share and browser downloads "
        "land in; local = true runs it on your person's own machine instead, which they "
        "approve first. copy_file copies a file between /workspace and your team drive "
        "(path = the source, to = the destination; one of them starts with /workspace). "
        "TEAMMATES: message_bot sends another of your person's bots a message without "
        "waiting (bot = its name, text = the message with every fact it needs); its answer "
        "comes back to you later as a message. handoff = true gives it the task to own "
        "instead: it reports to your person and nothing comes back. read_chat reads "
        "another bot's recent conversation (bot = its name), and list_files / read_file "
        "with bot = its name read its team's drive — only the bots your PROJECT or MAIN "
        "section says you may read. APPS: use_connector "
        "calls a tool of an app your person connected (connector = its name, tool = the "
        "tool, args = the tool's arguments as an object); prefer it to the browser for "
        "those apps. UPLOAD: upload gives a website files from your person — for a file "
        "field or an upload button such as 'Select from computer' (element = that field or "
        "button; path = the file: a path in your team drive, like an attachment's, or "
        "/workspace/...; paths = several files at once). It sends your person's file to the "
        "site, so they are asked first unless they allowed uploads there; into a chat box "
        "or a drop zone it pastes or drops them, the way a person puts an image in a chat. "
        "POSTING AND SENDING: before the press that sends, the upload must be finished "
        "(no 'Uploading' or 'Processing' left) and the form must hold only what this one "
        "is meant to have — sites keep drafts, so a composer you reopen may still hold "
        "the last file or text: remove it. Each send is written in ALREADY DONE, which "
        "you are shown: one line there is one post out. Several files one by one: after "
        "each, read that record, then go on to the next file — never the same one "
        "again. A post on social media gets a caption written for it, fitting what that "
        "file shows, unless your person says to post it without one. "
        "CLIPBOARD: copy puts text on your clipboard — element = a field, link (its "
        "address) or anything with text; find = a snippet of page text to copy the whole "
        "paragraph or code block it is in; text = text you write; none of them = the "
        "selected text. A site's own Copy button (copy link, copy code) fills your clipboard "
        "too, and the page listing shows what it holds. paste puts the clipboard into a "
        "field (element; submit = press Enter after) as a real paste, which editors, code "
        "boxes and chat boxes handle better than typing; it stays on your clipboard across "
        "sites. A paste goes in at the cursor, over what is selected; replace = true "
        "replaces everything the field holds (to change a text that is already there). "
        "type replaces what the field holds, unless replace = false. Either one tells you "
        "what the field holds afterwards: read it. DOWNLOAD: download saves a file into "
        "/workspace/downloads with your "
        "browser's sign-ins (element = a link, image, video or Download button; or url) — "
        "like Save link as. LATER: check_back "
        "ends your turn and wakes you again in in_minutes to do task — for anything you "
        "are waiting on (a reply, an email, a page that updates); text = what to tell your "
        "person now, or empty to end quietly. cancel_check drops your scheduled check-in. "
        "CALCULATOR: calculate works out an expression exactly (text = e.g. "
        '(1200+450)*12, 18% * 52000, PMT(9%/12,60,-800000), CONVERT(5,"mi","km"), '
        'DATEDIF(DATE(2025,4,1),TODAY(),"M")) — use it for any arithmetic rather than '
        "working numbers out yourself. SHEETS (spreadsheets your person and you share — "
        "your project's, or for a main agent your person's main space; the grid they see in "
        "the app): list_sheets lists them; read_sheet reads one (sheet = name, tab, range) "
        "as a grid with its formulas; write_sheet writes cells (sheet = name, cells = "
        '{"B2": 1200, "B9": "=SUM(B2:B8)"}) or a block of rows (rows, at) and/or a '
        "format (range, format), making the sheet or tab if it does not exist. Put totals "
        "and anything derived in formulas, so they stay right when the numbers change. "
        "Sheets are for tables people keep; a file is for writing. CALENDAR (your project's, "
        "or for a main agent your person's main space — the one in the app; your next "
        "week is in your prompt): list_events (event = start, days, project); create_event "
        "(event = title, start, end, timezone, repeat, location, notes, attendees, "
        "reminders) — an agent attending is woken when it starts, so put recurring work "
        "for an agent there (attendees = [its name]) rather than only in a routine when "
        "people should see it on the calendar; update_event (event = id and only what "
        "changes); cancel_event (event = id, occurrence = a date for just one)."
    )
    element: int | None = Field(
        default=None,
        description="The [number] of the element, from the LATEST page listing only. "
        "Required for click, type, select, hover, upload and paste. For scroll, optional: "
        "scrolls the list or panel that element is in (a dialog's list scrolls by itself). "
        "For copy: what to copy. For download: the link, image or button to download.",
    )
    url: str | None = Field(
        default=None, description="For navigate. For download: the file's address."
    )
    bot: str | None = Field(
        default=None,
        max_length=80,
        description=(
            "For create_bot: the new helper's name. For ask_bot: which helper. For "
            "message_bot and read_chat: which bot. For stop_bot: whom to stop at once, "
            "without a message: an agent's name, a project's name (its agents), or "
            "everyone; a main agent stops any agent below it, a project's lead the "
            "project's agents, anyone else only its own helpers. For list_files / "
            "read_file: another bot whose team's drive to read, when you may; for "
            "write_file / append_file / edit_file, a main agent names a project agent "
            "to write into its team's drive."
        ),
    )
    label: str | None = Field(
        default=None, max_length=80, description="For create_bot: a short job title."
    )
    text: str | None = Field(
        default=None,
        description="The text to type (type), the message (reply / ask_user), the note "
        "to save (remember), a file's content (write_file, append_file; the "
        "replacement for edit_file), or text to put on your clipboard (copy).",
    )
    path: str | None = Field(
        default=None,
        max_length=400,
        description="For file actions: a path in your team drive, e.g. "
        "/projects/acme/vendors.csv. For list_files, a folder (default /). read_file also "
        "reads /workspace/... (a download). For look: an image file to look at instead of "
        "the screen (team drive or /workspace). For upload: the file to give the website "
        "(a team drive path, or /workspace/...).",
    )
    paths: list[Annotated[str, Field(max_length=400)]] = Field(
        default_factory=list,
        max_length=MAX_UPLOAD_FILES,
        description="For upload, several files at once (each like `path`).",
    )
    attach: list[Annotated[str, Field(max_length=400)]] = Field(
        default_factory=list,
        max_length=MAX_ATTACH_FILES,
        description="For reply and ask_user: files to send your person with the message, "
        "which they can open or save — team drive paths, or /workspace/... (a download, "
        "which is put in the team drive first).",
    )
    to: str | None = Field(
        default=None,
        max_length=400,
        description="For move_file: the new path, or a folder ending in / to move it into. "
        "For copy_file: where the copy goes (a folder ending in / keeps the name).",
    )
    find: str | None = Field(
        default=None,
        description="For edit_file: the passage to replace, copied exactly from the file as "
        "it is now — enough of it to match one place only. For copy: a snippet of the page's "
        "text, exactly as shown — the paragraph or code block it is in is copied.",
    )
    from_line: int | None = Field(
        default=None, ge=1, description="For read_file: the line to start reading from."
    )
    memory: str | None = Field(
        default=None,
        max_length=12,
        description="For remember (to revise) and forget: a memory's [id] from your memory.",
    )
    about: str | None = Field(
        default=None,
        max_length=FACT_ASPECT_CHARS,
        description="For remember: what a fact is about — an account, a person, a product "
        '("Moonlight Diner").',
    )
    aspect: str | None = Field(
        default=None,
        max_length=FACT_ASPECT_CHARS,
        description="For remember: what about it the fact says — stage, price, delivery "
        "date, owner. A newer fact with the same about and aspect replaces the old.",
    )
    share: bool = Field(
        default=False,
        description="For remember in a project: record it for every agent in the project.",
    )
    memory_kind: MemoryKind = Field(
        default="fact",
        description="For remember: preference (how your person likes things), person (someone "
        "and how to reach them), fact, skill (how to do something — steps that worked), or "
        "episode (something that happened).",
    )
    importance: int = Field(
        default=3,
        ge=1,
        le=5,
        description="For remember and diary: 1 trivial … 5 essential. Preferences at 4+ are in "
        "every prompt.",
    )
    brief: BriefPatch | None = Field(
        default=None,
        description="For update_brief: the fields that change (lists are replaced whole). "
        "For create_bot: the helper's job brief.",
    )
    seed_memories: list[str] = Field(
        default_factory=list,
        max_length=MAX_SEED_MEMORIES,
        description="For create_bot: facts the helper should start out knowing.",
    )
    ticket: TaskDraft | None = Field(
        default=None,
        description="For create_task: the task (title, and owner, detail, due_in_days). "
        "For update_task: its number, and what changes (status, owner, notes, …).",
    )
    event: EventDraft | None = Field(
        default=None,
        description="For list_events (project, start, days), create_event, update_event "
        "and cancel_event.",
    )
    sheet: SheetDraft | None = Field(
        default=None,
        description="For list_sheets (project only, or nothing), read_sheet and write_sheet.",
    )
    project_role: Literal["lead", "member", "reviewer"] | None = Field(
        default=None,
        description="For assign_role: the role to give (bot = the agent). For create_bot "
        "with project: the new agent's role there.",
    )
    project: ProjectDraft | None = Field(
        default=None,
        description="For create_project and update_project: the project. For add_to_project "
        "and create_bot: just its name — the project the agent goes into.",
    )
    template: str | None = Field(
        default=None,
        max_length=80,
        description="For create_bot with project: a template's key, from TEMPLATES in your "
        "prompt — the agent starts from that kit (brief, skills, routines, rules), adapted "
        "by your text, brief and seed_memories. Leave out for an agent you write yourself.",
    )
    routine: RoutineDraft | None = Field(
        default=None,
        description="For save_routine: the routine (name, and for a new one instruction "
        "and cron). For delete_routine: its name.",
    )
    skill: SkillDraft | None = Field(
        default=None,
        description="For use_skill: the skill's name. For save_skill: the skill — name, "
        "and for a new one its steps and the rest.",
    )
    diary: str | None = Field(
        default=None,
        max_length=DIARY_CHARS,
        description="For reply and ask_user: one line for your diary — what this turn was "
        "about and how it ended, with names, numbers and links worth remembering.",
    )
    key: str | None = Field(
        default=None,
        description="For press: a key or a combination — Enter, Tab, Escape, Backspace, "
        "Delete, ArrowDown, PageDown, Control+A, Shift+Tab. For point: a key to press "
        "after the click (and then_type), in the same names.",
    )
    then_type: str | None = Field(
        default=None,
        max_length=500,
        description="For point: text to type after the click, into the box or dialog it "
        "focused — a file name in a file chooser, say. Never a password or code.",
    )
    option: str | None = Field(default=None, description="For select: the option's label.")
    direction: Literal["up", "down"] | None = Field(default=None, description="For scroll.")
    seconds: float | None = Field(
        default=None,
        ge=0,
        le=30,
        description="For wait, up to 30: let a page finish loading, or space out repeated "
        "actions on a site that limits how fast they may come.",
    )
    timeout: int | None = Field(
        default=None, ge=1, le=300, description="For run_command: seconds before it is stopped."
    )
    connector: str | None = Field(
        default=None, max_length=40, description="For use_connector: the connected app's name."
    )
    tool: str | None = Field(
        default=None, max_length=200, description="For use_connector: the tool to call."
    )
    args: dict[str, Any] | None = Field(
        default=None,
        description="For use_connector: the tool's arguments, as the tool lists them.",
    )
    handoff: bool = Field(
        default=False,
        description="For message_bot: hand the task over — the other bot owns it from now "
        "on and reports to your person itself.",
    )
    local: bool = Field(
        default=False,
        description="For run_command: run on your person's own machine instead of the "
        "sandbox. Only when the sandbox cannot do it; they approve each one.",
    )
    in_minutes: int | None = Field(
        default=None,
        ge=MIN_CHECK_MINUTES,
        le=MAX_CHECK_MINUTES,
        description="For check_back: how many minutes until you look again — matched to how "
        "fast the thing you wait on changes, and longer each time nothing has.",
    )
    task: str | None = Field(
        default=None,
        max_length=TASK_CHARS,
        description="For check_back: what to do when you wake, as a complete task for "
        "yourself — where to look (the link), what you are waiting for, what was last said, "
        "and what to do when it comes. You will not remember this turn's steps.",
    )
    submit: bool = Field(default=False, description="For type and paste: press Enter afterwards.")
    replace: bool | None = Field(
        default=None,
        description="For paste: true replaces everything the field holds with your "
        "clipboard, instead of pasting at the cursor — the way to change a caption, a "
        "title or any text that is already there. For type: false adds your text at the "
        "cursor instead of replacing what the field holds.",
    )
    sensitive: bool = Field(
        default=False,
        description="True if this action has a real-world consequence that is hard to "
        "undo: submitting an order or payment, sending a message or email, posting "
        "publicly, deleting something, accepting terms, changing account settings, or "
        "entering a password or other secret. Not the ordinary steps of the work asked "
        "for: reading, searching, picking which of the person's accounts to sign in with, "
        "Next or Continue in a sign-in.",
    )
    next_step: Literal["easy", "normal", "hard"] | None = Field(
        default=None,
        description="How hard you expect your NEXT decision to be — it picks the model "
        "that makes it, and easy ones are much faster. easy: the next action is already "
        "clear — the next item in your plan, the control a skill or memory names, typing "
        "what you planned, waiting for a page, reading on, replying with what you have. "
        "hard: you are unsure what to do, the page is confusing, or what you tried is "
        "not working — it gets slow, careful thinking. normal otherwise. Say easy "
        "whenever it is; omit when this step ends your turn.",
    )
    questions: list[Question] = Field(
        default_factory=list,
        max_length=MAX_QUESTIONS,
        description="For ask_user: what you need answered, as up to 4 questions the person "
        "answers with a tap — choices, yes/no, a number, a date — instead of typing. Use "
        "it whenever the answers can be listed or have a shape; `text` then introduces "
        "them in a line.",
    )
    screenshot: bool = Field(
        default=False,
        description="For reply and ask_user: attach a picture of your screen to the "
        "message, when seeing it helps the person — a result page, something to check or "
        "choose, a form, an error. Not for small talk or when the screen is not relevant.",
    )

    @model_validator(mode="before")
    @classmethod
    def _clip(cls, data: Any) -> Any:
        """Working memory that runs long is cut, not refused.

        A model that is not held to the schema by its provider (DeepSeek) writes a
        2,000-character thought or a plan of twelve lines now and then — most often
        just as it reads a long result. Refusing the step for that threw away a sound
        decision, and twice in a row ended the turn on "I got confused". The cut keeps
        the start, which is where the model puts what matters.
        """
        if not isinstance(data, dict):
            return data
        out = dict(data)
        # "For add_to_project and create_bot: just its name" — models read that as
        # `"project": "Acme"`, not `{"name": "Acme"}`, and three such slips ended the
        # turn. A bare name is taken as the draft's name; the same for the other
        # drafts a step may name by name alone.
        for name in ("project", "routine", "skill", "sheet"):
            value = out.get(name)
            if isinstance(value, str):
                # A blank project still names one — and is refused as naming none —
                # rather than turning a hire into a helper.
                out[name] = {"name": value} if value.strip() or name == "project" else None
        for name, limit in (
            ("thought", THOUGHT_CHARS),
            ("notes", NOTES_CHARS),
            ("diary", DIARY_CHARS),
        ):
            value = out.get(name)
            if isinstance(value, str) and len(value) > limit:
                out[name] = value[: limit - 1] + "…"
        ask = out.get("request")
        if isinstance(ask, dict):
            ask = dict(ask)
            for name in ("goal", "where"):
                value = ask.get(name)
                if isinstance(value, str) and len(value) > ASK_CHARS:
                    ask[name] = value[: ASK_CHARS - 1] + "…"
            must = ask.get("must")
            if isinstance(must, list):
                ask["must"] = [
                    item[: ASK_CHARS - 1] + "…"
                    if isinstance(item, str) and len(item) > ASK_CHARS
                    else item
                    for item in must[:MAX_ASK_ITEMS]
                ]
            out["request"] = ask
        plan = out.get("plan")
        if isinstance(plan, list):
            out["plan"] = [
                item[: PLAN_ITEM_CHARS - 1] + "…"
                if isinstance(item, str) and len(item) > PLAN_ITEM_CHARS
                else item
                for item in plan[:MAX_PLAN_ITEMS]
            ]
        return out

    @model_validator(mode="after")
    def _check_fields(self) -> BotStep:
        if self.action == "point" and not (self.text or "").strip():
            raise ValueError("point needs `text`: what to click, described")
        if self.action in ACTIONS_NEEDING_ELEMENT and self.element is None:
            raise ValueError(f"{self.action} needs `element` — a number from the latest listing")
        if self.action == "navigate" and not (self.url or "").strip():
            raise ValueError("navigate needs `url`")
        if self.action == "type" and self.text is None:
            raise ValueError("type needs `text`")
        if self.action == "press" and not (self.key or "").strip():
            raise ValueError("press needs `key`")
        if (
            # A reply may be empty: on a turn another agent started, nothing to say is
            # an answer of its own (the graph ends such a turn quietly).
            self.action in ("ask_user", "remember", "recall", "look", "web_search")
            and not (self.text or "").strip()
        ):
            raise ValueError(f"{self.action} needs `text`")
        if self.action == "forget" and not (self.memory or "").strip():
            raise ValueError("forget needs `memory` — the [id] of the memory to forget")
        if self.action == "update_brief":
            if self.brief is None or self.brief.is_empty():
                raise ValueError("update_brief needs `brief` with at least one field to change")
            if not (self.text or "").strip():
                raise ValueError("update_brief needs `text` — why the brief is changing")
        if self.action in FILE_ACTIONS - {"list_files"} and not (self.path or "").strip():
            raise ValueError(f"{self.action} needs `path` — e.g. /notes/todo.md")
        if self.action == "write_file" and self.text is None:
            raise ValueError("write_file needs `text` — the file's whole content")
        if self.action == "append_file" and not self.text:
            raise ValueError("append_file needs `text` — what to add")
        if self.action == "edit_file":
            if not self.find:
                raise ValueError("edit_file needs `find` — the exact passage to replace")
            if self.text is None:
                raise ValueError("edit_file needs `text` — the replacement (empty to delete it)")
        if self.action == "move_file" and not (self.to or "").strip():
            raise ValueError("move_file needs `to` — the new path, or a folder ending in /")
        if self.action in ROUTINE_ACTIONS and self.routine is None:
            raise ValueError(f"{self.action} needs `routine` — at least its name")
        if self.action == "run_command" and not (self.text or "").strip():
            raise ValueError("run_command needs `text` — the command to run")
        if self.action == "copy_file" and not (
            (self.path or "").strip() and (self.to or "").strip()
        ):
            raise ValueError("copy_file needs `path` (the source) and `to` (the destination)")
        if self.action == "download" and self.element is None and not (self.url or "").strip():
            raise ValueError(
                "download needs `element` (a link, image or Download button from the latest "
                "listing) or `url`"
            )
        if self.questions and self.action != "ask_user":
            raise ValueError("`questions` is for ask_user")
        if self.attach and self.action not in ("reply", "ask_user"):
            raise ValueError("`attach` is for reply and ask_user — files sent with a message")
        if self.action == "upload" and not ((self.path or "").strip() or self.paths):
            raise ValueError(
                "upload needs `path` — the file to give the site (a team drive path, e.g. an "
                "attachment's, or /workspace/...) — or `paths` for several"
            )
        if self.action == "check_back":
            if self.in_minutes is None:
                raise ValueError("check_back needs `in_minutes` — when to look again")
            if not (self.task or "").strip():
                raise ValueError("check_back needs `task` — what to do when you wake")
        if self.action in SKILL_ACTIONS and self.skill is None:
            raise ValueError(f"{self.action} needs `skill` — at least its name")
        if self.action == "use_connector" and not (
            (self.connector or "").strip() and (self.tool or "").strip()
        ):
            raise ValueError("use_connector needs `connector` and `tool`")
        if self.action == "message_bot":
            if not (self.bot or "").strip():
                raise ValueError("message_bot needs `bot` — the other bot's name")
            if not (self.text or "").strip():
                raise ValueError("message_bot needs `text` — the message")
        if self.action in PROJECT_ACTIONS and self.project is None:
            raise ValueError(f"{self.action} needs `project` — at least its name")
        if self.action == "assign_role" and not ((self.bot or "").strip() and self.project_role):
            raise ValueError("assign_role needs `bot` and `project_role`")
        if self.action == "create_task" and not (self.ticket and (self.ticket.title or "").strip()):
            raise ValueError("create_task needs `ticket` with a title")
        if self.action == "update_task" and not (self.ticket and self.ticket.number):
            raise ValueError("update_task needs `ticket` with its number")
        if self.action == "create_event" and not (
            self.event and (self.event.title or "").strip() and self.event.start
        ):
            raise ValueError("create_event needs `event` with a title and a start")
        if self.action in ("update_event", "cancel_event") and not (
            self.event and (self.event.id or "").strip()
        ):
            raise ValueError(f"{self.action} needs `event` with the event's id")
        if self.action == "calculate" and not (self.text or "").strip():
            raise ValueError("calculate needs `text` — the expression, like (1200+450)*12")
        if self.action in ("read_sheet", "write_sheet") and not (
            self.sheet and self.sheet.name.strip()
        ):
            raise ValueError(f"{self.action} needs `sheet` with the sheet's name")
        if (
            self.action == "write_sheet"
            and self.sheet
            and not (self.sheet.cells or self.sheet.rows or self.sheet.format)
        ):
            raise ValueError("write_sheet needs `sheet.cells`, `sheet.rows` or `sheet.format`")
        if self.action == "delete_bot" and not (self.bot or "").strip():
            raise ValueError("delete_bot needs `bot` — the agent to delete")
        if (self.template or "").strip() and not (self.action == "create_bot" and self.project):
            raise ValueError("template goes with create_bot and project — a project agent")
        if self.action == "add_to_project" and not (self.bot or "").strip():
            raise ValueError("add_to_project needs `bot` — the agent to move")
        if self.action in ("create_bot", "ask_bot"):
            if not (self.bot or "").strip():
                raise ValueError(f"{self.action} needs `bot` — the helper's name")
            if not (self.text or "").strip():
                raise ValueError(
                    "create_bot needs `text` — the helper's role"
                    if self.action == "create_bot"
                    else "ask_bot needs `text` — the task"
                )
        return self

    @property
    def is_browser_action(self) -> bool:
        return self.action in BROWSER_ACTIONS

    @property
    def ends_turn(self) -> bool:
        return self.action in TURN_ENDING

    def browser_action(self) -> dict[str, object]:
        """The `action` payload `browser.act@1` sends to the computer."""
        if not self.is_browser_action:
            raise ValueError(f"{self.action} is not a browser action")
        out: dict[str, object] = {"type": self.action}
        for name in ("element", "url", "text", "key", "option", "direction", "seconds"):
            value = getattr(self, name)
            if value is not None:
                out[name] = value
        if self.action in ("type", "paste"):
            out["submit"] = self.submit
            if self.replace is not None:
                out["replace"] = self.replace
        if self.action == "copy" and self.find:
            out["find"] = self.find
        if self.action == "upload":
            files = [p.strip() for p in ([self.path] if self.path else []) + self.paths]
            out["paths"] = [p for p in dict.fromkeys(files) if p][:MAX_UPLOAD_FILES]
        return out


BOT_STEP = SCHEMAS.register(BotStep, version=28)
"""Version 28 added `replace` on paste and type: a paste that replaces what a field holds
(and a type that does not), where a bot had only a click that let go of its selection;
and one vocabulary for `key`, whichever action presses it (`computer.browser.page_key`).
Version 27 added `assumed` on `request`: what the bot is deciding by itself where the
person did not say, held against it until they have (`graphs.bot_agent`: no consequential
step is taken on a guess); and `stop_bot`, with `bot` = an agent's name, a project's name or
everyone: a main agent (or a project's lead, in its project) stops agents at once, without
a message to wake them (`BotService.stop_agents`).
Version 26 added `template` on create_bot with project: a project agent hired from
a gallery template, adapted to the project.
Version 25 added the calendar (`list_events`, `create_event`, `update_event` and
`cancel_event`, with `event`).
Version 24 added facts that change and team memory: `about` and `aspect` on remember
(a newer fact about the same thing replaces the old), `path` as where it was read, and
`share` (recorded for the whole project).
Version 23 added Sheets and the calculator (`calculate`; `list_sheets`, `read_sheet`
and `write_sheet` with `sheet`).
Version 22 added the `cancelled` task status (work dropped, not done).
Version 21 added project roles and the task board (`assign_role` with `project_role`,
`create_task` and `update_task` with `ticket`; `project_role` on create_bot).
Version 20 added projects (`create_project`, `update_project`, `add_to_project`,
`delete_project`, with `project`; `delete_bot`; and `project` on create_bot): a main
agent runs the app, not only its chat.
Version 19 added `point` (with `then_type`): a click on the whole screen — a browser
prompt or a system dialog the page listing cannot number — found by a vision model.
Version 18 added `questions` on ask_user: up to 4, answered with a tap (choice, multi,
confirm, text, number, date). Version 17 added the clipboard and downloads (`copy` with
`find`, `paste`, `download`) and `attach` (files sent with a reply). Version 16 added
`web_search`: the bot asks the web how a site does something, without leaving its page
(`graphs.bot_agent.search`).
Version 15 added `request`: the bot writes down what was asked — the goal, where or with
what, and every requirement — and is held to it all turn (`Ask`). Version 14 added
`next_step`: the bot rates its next decision, which picks the model tier that makes it
(`graphs.bot_agent.tiers`). Version 13 added check-ins (`check_back` with `in_minutes`
and `task`, and `cancel_check`): the bot wakes itself later to look again. Version 12
added `screenshot` (a picture of the screen on a reply or a question). Version 11 added
`upload` (with `paths`): files from the team drive or /workspace, given to a website's
file field. Version 10 added `use_connector` (with `connector`, `tool` and `args`).
Version 9 added `message_bot` (with `handoff`). Version 8 added the terminal
(`run_command` with `timeout` and `local`, `copy_file`). Version 7 let `look` take a
`path` (an image in the team drive). Version 6 added skills (`save_skill`, `use_skill`,
with `skill`). Version 5 added routines (`save_routine`, `delete_routine`, with
`routine`). Version 4 added the team drive (`list_files` … `delete_file`, with `path`,
`to`, `find` and `from_line`) and `look` (vision: a question about the screen). Version
3 added working memory (`plan` and `notes`, carried from step to step within a turn) and
`sign_in` (the login vault). Version 2 added memory (remember kinds, forget, recall,
diary) and the brief (update_brief, create_bot's brief and seed memories). Version 1 was
never run against stored data, so it is not kept."""


# --- appearance -------------------------------------------------------------------------


_HEX = r"^#[0-9a-fA-F]{6}$"

LEGACY_SHAPES: dict[str, str] = {
    "orb": "circle",
    "cube": "square",
    "capsule": "rectangle",
    "pod": "hexagon",
    "tv": "rectangle",
}
"""The 3D bodies bots had before robot heads, and the head outline each one became."""


def translate_legacy_appearance(raw: dict[str, Any]) -> dict[str, Any]:
    """A look saved before robot heads, in today's vocabulary.

    The old body (`orb`, `cube`…) keeps its outline, and its `glow` — which lit the
    eyes — becomes the screen's LEDs. `eyes`, `top` and `finish` have no counterpart on
    a robot head and are dropped. A current look passes through unchanged, so this is
    safe on anything: a stored row, a template file from an older app, a request.
    """
    out = dict(raw)
    shape = out.get("shape")
    if isinstance(shape, str) and shape in LEGACY_SHAPES:
        out["shape"] = LEGACY_SHAPES[shape]
    glow = out.pop("glow", None)
    if "screen" not in out and isinstance(glow, str) and re.match(_HEX, glow):
        out["screen"] = glow
    for gone in ("eyes", "top", "finish"):
        out.pop(gone, None)
    return out


class BotAppearance(BaseModel):
    """A bot's robot head. Presentation only — nothing here reaches a prompt or a spec.

    Closed vocabularies rather than free strings, because the UI draws the head from
    these names and an unknown one would render as nothing. Colours are `#rrggbb`.
    Looks saved before robot heads are translated on the way in.
    """

    model_config = ConfigDict(extra="forbid")

    shape: Literal[
        "rectangle",
        "square",
        "circle",
        "hexagon",
        "pill",
        "tablet",
        "octagon",
        "pentagon",
        "shield",
        "diamond",
    ] = "rectangle"
    body: str = Field(default="#2b49a3", pattern=_HEX)
    """The shell."""
    trim: str = Field(default="#93a6c8", pattern=_HEX)
    """The knob ears and the antenna's collar."""
    screen: str = Field(default="#e8f2ff", pattern=_HEX)
    """The LEDs that make up the face."""

    @model_validator(mode="before")
    @classmethod
    def _legacy(cls, data: Any) -> Any:
        return translate_legacy_appearance(data) if isinstance(data, dict) else data


# --- the approval gate -----------------------------------------------------------------


Decision = Literal["ask", "allow", "deny"]


@dataclass(frozen=True, slots=True)
class BotRule:
    """`action_type` is a step action or `*`; `host` is a suffix match, or empty for any."""

    action_type: str
    host: str
    decision: Decision

    def matches(self, action_type: str, host: str) -> bool:
        if self.action_type not in ("*", action_type):
            return False
        if not self.host:
            return True
        wanted = self.host.lower().lstrip(".")
        return host == wanted or host.endswith("." + wanted)


@dataclass(frozen=True, slots=True)
class GateDecision:
    ask: bool
    reason: str
    deny: bool = False
    """A "never allow" rule: the step is refused, not parked."""
    rule: str | None = None
    """The rule kind an "Always allow" of this step is saved as, when it is narrower
    than the step's action — see `consequential_rule`."""


RULE_KIND_CHARS = 32
"""Matches the API's limit on a rule's action_type."""


def consequential_rule(action: str, label: object) -> str:
    """The rule kind for one consequential step: its action and the name of what it acts
    on, e.g. `click:post`. An "Always allow" given to a step the bot marked sensitive is
    saved as this, so allowing "Post" once and for all is not allowing every click on the
    site — "Delete Page" and "Pay now" still ask."""
    name = re.sub(r"\s+", " ", str(label or "")).strip().lower()
    kind = f"{action}:{name}"
    if len(kind) <= RULE_KIND_CHARS:
        return kind
    # Too long to keep whole: cut, and end in a digest of the whole label, so two
    # controls whose labels share their first words ("Post to Page A", "… Page B") are
    # two rules, not one "Always allow" for both.
    tail = "~" + hashlib.sha256(name.encode()).hexdigest()[:6]
    return kind[: RULE_KIND_CHARS - len(tail)] + tail


_SECRET_FIELD = re.compile(r"pass(word)?|secret|token|otp|2fa|cvv|cvc|card.?number|pin\b", re.I)


def is_secret_field(element: dict[str, object] | None) -> bool:
    """A password input, or a field whose label says it holds a secret."""
    if element is None:
        return False
    if element.get("type") == "password":
        return True
    return bool(_SECRET_FIELD.search(" ".join(str(element.get(k, "")) for k in ("label", "role"))))


def masked(action: dict[str, object]) -> dict[str, object]:
    """The action as a person may see it: a typed secret becomes dots."""
    if not action.get("secret"):
        return action
    out = dict(action)
    out["text"] = "•" * min(12, len(str(action.get("text", ""))))
    return out


def host_of(url: str) -> str:
    try:
        return (urlparse(url).hostname or "").lower()
    except ValueError:
        return ""


SHELL_VARIABLES = frozenset(
    {
        "HOME",
        "PATH",
        "PWD",
        "OLDPWD",
        "WORKSPACE",
        "LANG",
        "LC_ALL",
        "TZ",
        "TERM",
        "USER",
        "SHELL",
        "IFS",
        "RANDOM",
        "SECONDS",
        "LINENO",
        "PPID",
        "UID",
        "EUID",
        "HOSTNAME",
        "BASHPID",
        "BASH_SOURCE",
        "FUNCNAME",
        "PIPESTATUS",
        "REPLY",
        "OPTARG",
        "OPTIND",
    }
)
"""Names a command uses that are the shell's or the sandbox's own, never a team secret:
a team secret under one of these is not put in a command's environment
(`gateway.builtin.terminal`), so using one is not a reason to ask."""

_VARIABLE = re.compile(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)")


def referenced_variables(command: str) -> set[str]:
    """The environment variables a command names (`$NAME`, `${NAME}`, `${NAME:-x}`).
    A team secret reaches a command only if it is named so; one reached through
    anything cleverer (`${!name}`, `env`, `/proc/self/environ`) was never put there."""
    return {name for name in _VARIABLE.findall(command or "") if name not in SHELL_VARIABLES}


def uses_secrets(command: str) -> bool:
    """Whether a command names a variable that could be a team secret: an upper-case
    name that is not the shell's own. The gate cannot see which secrets the team has,
    so any such name asks — a command that sends `$DEPLOY_KEY` somewhere is exactly one
    a person should see before it runs with the network on."""
    return any(name.isupper() or name.startswith("_") for name in referenced_variables(command))


DEFAULT_TRIPWIRE: tuple[str, ...] = (
    # deleting recursively and by force
    r"\brm\s+(-\w*r\w*f|-\w*f\w*r|--recursive\b.*--force|--force\b.*--recursive)",
    # piping something into a shell
    r"\|\s*(sudo\s+)?(ba|da|z|k|c|tc|fi)?sh\b",
    # downloading straight into an interpreter
    r"\b(curl|wget)\b[^;&]*\|\s*(sudo\s+)?(python[0-9.]*|perl|ruby|node|php)\b",
    # decoding hidden content
    r"\bbase64\s+(-\w*d|--decode)",
    # set-user-ID / set-group-ID bits
    r"\bchmod\s+[^;|&]*([ugoa]*\+\w*s\b|\b[2-7][0-7]{3}\b)",
    # raw network tools
    r"(^|[\s;|&(`$])(nc|ncat|netcat|socat)(\s|$)",
    # raw disk copies and new file systems
    r"\bdd\b[^;|&]*\bif=",
    r"\bmkfs(\.\w+)?\b",
    # the classic fork bomb
    r":\s*\(\s*\)\s*\{",
    # bash's own sockets
    r"/dev/(tcp|udp)/",
    # crypto miners
    r"\bxmrig\b",
    r"stratum\+(tcp|ssl|tls)://",
)
"""The command tripwire (`Settings.command_tripwire`): patterns, matched anywhere in a
command and ignoring case, that make a command ask its person first — even under their
"Always allow", though never past a "Never allow".

**It is not a security boundary, and nothing relies on it being one.** Text can always
be written another way (`python -c`, a script in the workspace, `base64` of a command, a
renamed binary). What keeps a command from doing harm is the sandbox it runs in — a
microVM, a system-call filter, no user namespaces, limits, quotas and a firewall
(settings.py, "containment"). The tripwire only makes the obvious shapes of destructive or abusive
commands wait for a person, so a page that talked a bot into one is seen."""


def tripwire(command: str, patterns: tuple[str, ...] | list[str]) -> str | None:
    """The first text in `command` a tripwire pattern matches, or None."""
    found = tripwires(command, patterns)
    return found[0] if found else None


def tripwires(command: str, patterns: tuple[str, ...] | list[str]) -> list[str]:
    """Every text in `command` a tripwire pattern matches, in the command's order. A
    pattern that is not a valid expression is matched as plain text."""
    hits: list[tuple[int, str]] = []
    for pattern in patterns:
        try:
            found = re.search(pattern, command, re.IGNORECASE)
        except re.error:
            found = re.search(re.escape(pattern), command, re.IGNORECASE)
        if found:
            hits.append((found.start(), found.group(0).strip() or pattern))
    seen: list[str] = []
    for _, text in sorted(hits):
        if text not in seen:
            seen.append(text)
    return seen


def needs_approval(
    step: BotStep,
    *,
    page_url: str,
    element: dict[str, object] | None,
    rules: tuple[BotRule, ...],
    read_only: bool = False,
    tripwire_patterns: tuple[str, ...] | list[str] = DEFAULT_TRIPWIRE,
) -> GateDecision:
    """Should this step wait for a person — or not happen at all?

    Order: a `deny` rule → refused. An `ask` rule → ask. An `allow` rule → go (it is
    the person's standing "Always allow"). Otherwise the defaults: typing into a
    secret-looking field asks, a `point` that types outside the page asks (whatever
    "allow" rule there is), a command on the person's own machine asks, and a step
    the model itself flagged `sensitive` asks. Everything else goes.

    A browser step flagged `sensitive` is let through only by an allow-everything rule
    or one made for that very control (`consequential_rule`): "Always allow" on one
    Post is not a standing "allow every click on this site".

    A command is judged as `run_command` (the sandbox) or `run_local` (the person's
    machine) — two rule kinds, because "always allow in the sandbox" must never be read
    as "always allow on my laptop".
    """
    if step.action == "use_connector":
        # A connected app's tool: rules are keyed by the connector's name, like a site.
        app = (step.connector or "").strip().lower()
        for decision in ("deny", "ask", "allow"):
            for rule in rules:
                if rule.decision == decision and rule.matches("use_connector", app):
                    if decision == "allow":
                        return GateDecision(False, "allowed by your rule")
                    verb = "never use" if decision == "deny" else "ask before using"
                    return GateDecision(
                        decision == "ask", f"your rule: {verb} {app}", deny=decision == "deny"
                    )
        if not read_only:
            return GateDecision(True, f"this {app} tool may change things there")
        if step.sensitive:
            return GateDecision(True, "the bot marked this call as having real consequences")
        return GateDecision(False, "a read-only tool")
    if step.action == "run_command":
        kind = "run_local" if step.local else "run_command"
        for decision, reason in (("deny", "never"), ("ask", "ask before"), ("allow", "")):
            if decision == "ask":
                # After "never", before "ask" and "always allow": the tripwire always asks.
                matched = tripwires(step.text or "", tripwire_patterns)
                if matched:
                    shown = " and ".join(f'"{m[:60]}"' for m in matched[:3])
                    return GateDecision(
                        True,
                        f"the command contains {shown}, which always asks first "
                        "(the command tripwire)",
                    )
            if decision == "allow" and not step.local and uses_secrets(step.text or ""):
                # Before "always allow": the team's secrets go into this command's
                # environment, and the sandbox may have the network. A standing "allow"
                # for routine commands is not consent to send a secret anywhere.
                return GateDecision(
                    True,
                    "the command uses a team secret, and could send it anywhere the "
                    "sandbox reaches",
                )
            for rule in rules:
                if rule.decision == decision and rule.matches(kind, ""):
                    if decision == "allow":
                        return GateDecision(False, "allowed by your rule")
                    where = "on your machine" if step.local else "in the sandbox"
                    return GateDecision(
                        decision == "ask",
                        f"your rule: {reason} running commands {where}",
                        deny=decision == "deny",
                    )
        if step.local:
            return GateDecision(True, "the command runs on your own machine, not the sandbox")
        if step.sensitive:
            return GateDecision(True, "the bot marked this command as having real consequences")
        return GateDecision(False, "routine")
    if not step.is_browser_action:
        return GateDecision(False, "not a browser action")
    host = (
        host_of(step.url or "")
        if step.action == "navigate" or (step.action == "download" and step.url)
        else host_of(page_url)
    )

    for rule in rules:
        if rule.decision == "deny" and rule.matches(step.action, host):
            where = f" on {rule.host}" if rule.host else ""
            return GateDecision(False, f"your rule: never {rule.action_type}{where}", deny=True)

    for rule in rules:
        if rule.decision == "ask" and rule.matches(step.action, host):
            where = f" on {rule.host}" if rule.host else ""
            return GateDecision(True, f"your rule: ask before {rule.action_type}{where}")
    if step.action == "point" and step.then_type:
        # Typing outside the page — a file chooser, where a path sends that file to the
        # site, or a system dialog, where a password is not a field anyone can mask. It
        # asks like an upload would, and an "Always allow" given for a click does not
        # cover it.
        return GateDecision(True, "typing into a window outside the page")
    if step.sensitive and step.action != "upload":
        # A standing "allow" for an action ("click on facebook.com") is not consent to
        # every consequential click there: only an allow-everything rule, or one made
        # for this very control, lets it go.
        kind = consequential_rule(step.action, (element or {}).get("label"))
        for rule in rules:
            if rule.decision == "allow" and rule.matches(kind, host):
                return GateDecision(False, "allowed by your rule")
        return GateDecision(
            True, "the bot marked this action as having real consequences", rule=kind
        )
    for rule in rules:
        if rule.decision == "allow" and rule.matches(step.action, host):
            return GateDecision(False, "allowed by your rule")

    if step.action == "upload":
        # Data leaves for a site: like sending, it waits for the person by default, and
        # their "Always allow" for that site lets it go.
        return GateDecision(True, f"this sends your file to {host or 'this page'}")
    if step.action == "type" and is_secret_field(element):
        return GateDecision(True, "typing into what looks like a password or secret field")
    return GateDecision(False, "routine")


# --- a parked turn's working memory ------------------------------------------------------


def working_memory(
    plan: list[str], notes: str, steps: list[str], ask: dict[str, Any]
) -> dict[str, Any]:
    """What a turn leaves on a step it parks for its person (an approval, a sign-in):
    its plan and notes, and — since the run that resumes is a new one, starting from an
    empty state — its step log and the request as it read it.

    The log and the request were not kept at first. A bot resumed by "Approve" then knew
    its plan but not one thing it had done: it found a composer with a Post button and
    pressed it, having pressed it a minute before. And it read the request afresh from
    the whole conversation on every resume, each reading a little different from the
    last (one grew a "use the logo" from an earlier task)."""
    return {
        "plan": list(plan),
        "notes": notes,
        "log": list(steps[-LOG_KEEP:]),
        "ask": dict(ask),
    }


def take_up(
    working: dict[str, Any], carry: dict[str, Any], steps: list[str], ask: dict[str, Any]
) -> None:
    """Pick a parked turn's working memory back up, in place: `carry` for the passes
    after this one, `steps` and `ask` for this one. A card parked before the log and
    the request were kept gives back its plan and notes, as it always did."""
    carry.update(
        plan=[str(p) for p in working.get("plan") or []],
        notes=str(working.get("notes") or ""),
    )
    steps[:0] = [str(line) for line in working.get("log") or []][-LOG_KEEP:]
    kept = working.get("ask")
    if isinstance(kept, dict) and kept:
        ask.clear()
        ask.update(kept)
        carry.update(ask=dict(ask))


# --- identities --------------------------------------------------------------------------


def message_id(run_id: object, step: int, kind: str) -> uuid.UUID:
    """A row a run writes. Same run, same step, same kind → same id, so a replay is a
    no-op (`ON CONFLICT DO NOTHING`) rather than a duplicated line in the transcript."""
    return uuid.uuid5(uuid.NAMESPACE_URL, f"botmsg:{run_id}:{step}:{kind}")


def helper_id(run_id: object, step: int) -> uuid.UUID:
    """A helper created by a run's step. Derived, so a replayed step finds the helper it
    already made instead of making a second one."""
    return uuid.uuid5(uuid.NAMESPACE_URL, f"bothelper:{run_id}:{step}")


def pending_id(run_id: object, step: int) -> uuid.UUID:
    return uuid.uuid5(uuid.NAMESPACE_URL, f"botpending:{run_id}:{step}")


_SLUG = re.compile(r"[^a-z0-9]+")


def actor_name_for(name: str, suffix: str) -> str:
    """`Sales Scout` + `3f9a` → `bot-sales-scout-3f9a`. Unique per bot, stable for life:
    the actor name is what budgets, audit rows and kill switches are keyed on, so a
    renamed bot keeps its actor rather than acquiring a new one."""
    slug = _SLUG.sub("-", name.lower()).strip("-")[:40] or "bot"
    return f"bot-{slug}-{suffix}"
