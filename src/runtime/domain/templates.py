"""Bot templates — a bot's setup as something another person can start their own from.

A template is what makes a bot *that* bot to someone who has never met it: its name,
label, description and body, its brief, its approval rules, its routines, its own
skills, the apps it works best with and whether Auto Review is on. It is never what the
bot has learned or been given — no memories, no conversation, no saved sign-ins, no
files, no connected apps' tokens, no webhook addresses or secrets. It travels as a JSON
file (export and import), as a link to a snapshot kept by this runtime
(`bot_template_shares`), or ships with the runtime as its gallery (`org.catalogue`) —
one format and one import for all three, so every rule below holds for each.

**A template is someone else's text and someone else's permissions**, so importing one
is not a copy (`BotManager.duplicate` is the copy, inside an organization):

- *allow* rules are left out unless the person importing says so, having seen them
  (`ImportPlan.allows`): a template must not be able to give the bot it creates
  permission to spend money or delete things on a site without the person who runs
  it deciding that;
- every routine arrives **paused** — nothing a stranger scheduled starts running on its
  own; an event routine gets its own new address, and a signed one needs its secret
  set again;
- every skill from a file or a link arrives as a **draft**, out of every bot's index
  until a person has read it and marked it ready, because a skill is instructions. Only
  the runtime's own catalogue — text in this repository, reviewed like code — brings
  skills ready (`plan(skills_ready=True)`), and even then the person sees each one;
- suggested apps are suggestions: names from the marketplace the person can install,
  never an address a template supplies, and nothing is installed by importing;
- the person sees all of it before the bot exists (the preview is the same plan the
  import carries out), and may leave any skill or routine out (`LeaveOut`).

The format is versioned. A file from a newer runtime is refused with that reason rather
than half-understood. A template without skills or apps is still written as version 1
(`version_for`), so an older runtime can read everything it could before.
"""

from __future__ import annotations

import re
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, ValidationError, field_validator

from runtime.domain.bot_memory import BotBrief
from runtime.domain.bots import BotAppearance, Decision
from runtime.domain.routines import MAX_ROUTINES_PER_BOT, RoutineSpec
from runtime.domain.skills import SkillBody, SkillError, check_name

FORMAT: Literal["agent-org/bot-template"] = "agent-org/bot-template"
VERSION = 2
"""1: profile, look, brief, rules, routines. 2 adds `skills` and `apps`."""
MAX_RULES = 200
MAX_TEMPLATE_SKILLS = 20
MAX_APPS = 8

_APP_KEY = re.compile(r"^[a-z0-9][a-z0-9-]{0,38}[a-z0-9]$")


class TemplateRule(BaseModel):
    model_config = ConfigDict(extra="forbid")

    action_type: str = Field(min_length=1, max_length=32)
    host: str = Field(default="", max_length=253)
    decision: Decision


class TemplateSkill(SkillBody):
    """A skill the bot comes with: a name and the body a person would write."""

    name: str = Field(min_length=3, max_length=60)

    @field_validator("name")
    @classmethod
    def _name(cls, value: str) -> str:
        try:
            return check_name(value)
        except SkillError as exc:
            raise ValueError(str(exc)) from exc

    def body(self) -> SkillBody:
        return SkillBody.model_validate(self.model_dump(exclude={"name"}))


class BotTemplate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    format: Literal["agent-org/bot-template"] = FORMAT
    version: int = VERSION
    name: str = Field(min_length=1, max_length=80)
    label: str = Field(default="", max_length=80)
    description: str = Field(default="", max_length=2_000)
    avatar: str = Field(default="", max_length=16)
    appearance: BotAppearance | None = None
    brief: BotBrief = Field(default_factory=BotBrief)
    auto_review: bool = False
    rules: list[TemplateRule] = Field(default_factory=list, max_length=MAX_RULES)
    routines: list[RoutineSpec] = Field(default_factory=list, max_length=MAX_ROUTINES_PER_BOT)
    skills: list[TemplateSkill] = Field(default_factory=list, max_length=MAX_TEMPLATE_SKILLS)
    """The bot's own skills. From a file or link they arrive as drafts (`plan`)."""
    apps: list[str] = Field(default_factory=list, max_length=MAX_APPS)
    """Marketplace connector keys the bot works best with — suggestions to install,
    checked against the marketplace (`org.templates.preview`), never URLs."""

    @field_validator("apps")
    @classmethod
    def _apps(cls, value: list[str]) -> list[str]:
        keys = [v.strip().lower() for v in value if v.strip()]
        for key in keys:
            if not _APP_KEY.match(key):
                raise ValueError(f"{key!r} is not an app's marketplace name")
        return list(dict.fromkeys(keys))


def version_for(template: BotTemplate) -> int:
    """The oldest format that holds this template, so a file without skills or apps
    stays readable by a runtime that only reads version 1."""
    return 2 if template.skills or template.apps else 1


class TemplateError(ValueError):
    """A template that cannot be imported. The message is shown to the person."""


def parse(raw: object) -> BotTemplate:
    """A template from a file or a request, or `TemplateError` saying, in words, why it
    is not one this runtime can import. The version is checked before the shape, so a
    newer file says it is newer instead of listing the fields it does not know."""
    if not isinstance(raw, dict) or raw.get("format") != FORMAT:
        raise TemplateError("this is not a bot template")
    version = raw.get("version")
    if not isinstance(version, int) or version < 1:
        raise TemplateError("this bot template has no version this app can read")
    if version > VERSION:
        raise TemplateError(
            f"this template was made by a newer version of the app (format {version}; "
            f"this one reads up to {VERSION})"
        )
    try:
        template = BotTemplate.model_validate(raw)
    except ValidationError as exc:
        problems = [
            f"{'.'.join(str(p) for p in e['loc']) or 'template'}: {e['msg']}"
            for e in exc.errors()[:3]
        ]
        raise TemplateError("this bot template is damaged — " + "; ".join(problems)) from exc
    return readable(template)


def readable(template: BotTemplate) -> BotTemplate:
    """The template as this runtime will import it, or `TemplateError` saying why not."""
    if template.version > VERSION:
        raise TemplateError(
            f"this template was made by a newer version of the app (format {template.version}; "
            f"this one reads up to {VERSION})"
        )
    names = [r.name.strip().lower() for r in template.routines]
    if len(names) != len(set(names)):
        raise TemplateError("two of its routines have the same name")
    skills = [s.name for s in template.skills]
    if len(skills) != len(set(skills)):
        raise TemplateError("two of its skills have the same name")
    for skill in template.skills:
        if not skill.steps:
            raise TemplateError(f"its skill /{skill.name} has no steps")
    return template


class LeaveOut(BaseModel):
    """What the person unticked in the preview: skills and routines by name."""

    model_config = ConfigDict(extra="forbid")

    skills: list[str] = Field(default_factory=list, max_length=MAX_TEMPLATE_SKILLS)
    routines: list[str] = Field(default_factory=list, max_length=MAX_ROUTINES_PER_BOT)


class PlannedSkill(BaseModel):
    name: str
    body: SkillBody
    status: Literal["draft", "ready"]


class ImportPlan(BaseModel):
    """What importing a template will do — shown before, carried out after."""

    rules: list[TemplateRule]
    """The rules that will be written: every *ask* and *deny*, and the *allow* rules
    only when the person chose to keep them."""
    allows: list[TemplateRule]
    """The template's *allow* rules — for the person to see, and choose."""
    routines: list[RoutineSpec]
    """Every routine the person kept, paused."""
    skills: list[PlannedSkill] = Field(default_factory=list)
    """Every skill the person kept: ready only from the runtime's own catalogue."""
    apps: list[str] = Field(default_factory=list)
    """Suggested, not installed."""


def plan(
    template: BotTemplate,
    *,
    keep_allows: bool,
    skills_ready: bool = False,
    leave_out: LeaveOut | None = None,
) -> ImportPlan:
    """`skills_ready` is for the runtime's own catalogue only: a file or a link is
    someone else's instructions, so its skills arrive as drafts."""
    out = leave_out or LeaveOut()
    skip_skills = {check_name_or_none(n) for n in out.skills}
    skip_routines = {n.strip().lower() for n in out.routines}
    allows = [r for r in template.rules if r.decision == "allow"]
    rules = [r for r in template.rules if keep_allows or r.decision != "allow"]
    seen: set[tuple[str, str]] = set()
    unique: list[TemplateRule] = []
    for rule in rules:
        key = (rule.action_type, rule.host.strip().lower())
        if key not in seen:
            seen.add(key)
            unique.append(rule.model_copy(update={"host": key[1]}))
    return ImportPlan(
        rules=unique,
        allows=allows,
        routines=[
            r.model_copy(update={"active": False})
            for r in template.routines
            if r.name.strip().lower() not in skip_routines
        ],
        skills=[
            PlannedSkill(name=s.name, body=s.body(), status="ready" if skills_ready else "draft")
            for s in template.skills
            if s.name not in skip_skills
        ],
        apps=list(template.apps),
    )


def check_name_or_none(name: str) -> str | None:
    try:
        return check_name(name)
    except SkillError:
        return None


def file_name(template: BotTemplate) -> str:
    """`Research Scout.bot.json` — the name a download is saved as."""
    safe = "".join(c if c.isalnum() or c in " -_" else "_" for c in template.name).strip()
    return f"{safe or 'bot'}.bot.json"
