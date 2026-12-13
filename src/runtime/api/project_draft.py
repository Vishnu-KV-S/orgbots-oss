"""`POST /v1/projects/draft` and `POST /v1/drafts/agent` — describe a project, or an agent,
in a few messages, and the model fills in what the form asks for.

The phone app's new-project sheet holds a short chat: the person says what the work is,
the model answers with at most one short question and, each time, its best draft of the
three fields. Nothing is created here — the person reviews the draft in the form and
creates the project with `POST /v1/projects` as before.

The call goes through `ModelGateway.complete_detached`, the governed path for a model call
outside any run: the kill switch, the rate limit, the organization's own provider key
(`CredentialBroker`), secret scrubbing and the usage ledger all apply. It is tagged
`WorkClass.GENERATION`, so its spend is overhead in the coordination numbers, never work.
The model is DeepSeek V4 Pro (`PROJECT_DRAFT_PROFILE`).
"""

from __future__ import annotations

import json
import re
from typing import Any, Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request, status
from pydantic import BaseModel, Field, ValidationError

from runtime.api.bots import _organization, _uow
from runtime.api.identity import current_member
from runtime.budget.service import BudgetService
from runtime.domain.bots import CHOSEN_TIER, Question
from runtime.domain.enums import WorkClass
from runtime.domain.errors import ModelCallNotAllowed
from runtime.domain.specs import ModelProfile
from runtime.gateway.models import ModelGateway, ModelRequest
from runtime.gateway.providers import build_providers
from runtime.gateway.ratelimit import RateLimiter
from runtime.observability.logging import get_logger
from runtime.org.bots import chosen_profiles
from runtime.org.department import PROJECT_DRAFT_PROFILE
from runtime.org.killswitch import KillSwitchService
from runtime.settings import Settings

log = get_logger("api.project_draft")

router = APIRouter(prefix="/v1/projects", tags=["projects"])
agent_router = APIRouter(prefix="/v1/drafts", tags=["bots"])

SYSTEM = """\
You help a person set up a project in Orgbots, an app where teams of AI agents work for \
them. A project gathers agent teams around one piece of ongoing work, and has:
- name: short, 2 to 5 words, Title Case, no quotes (at most 80 characters);
- description: one or two plain sentences saying what the work is (at most 400 characters);
- instructions: what every agent in the project should know and follow — goals, audience, \
tone, constraints, what to ask the person about, what never to do — as short lines \
starting with "- " (at most 1500 characters).

Read the conversation. Each time, return your best draft of all three fields from what \
you know so far, and a short reply to the person. The things most worth asking about \
are the goal, who it is for, the deadline or rhythm, and limits. Never invent facts the \
person did not give; leave a field empty rather than guess. Be warm and brief.

Asking: when something important is unclear, do not guess — ask, as many questions \
as you need (the most important first; the person answers them one at a time). Give \
each a "kind": "choice" (pick one of "options"), "multi" (pick any of "options"), \
"confirm" (yes or no), or "text", "number" or "date" (typed; "hint" is an example \
answer). Choices take 2 to 8 short options, the one you recommend first; the person can \
always type their own. Prefer choices and yes/no — they are a tap. Keep "reply" to one \
short sentence when asking. When nothing important is left, "questions" is empty and \
"reply" says the draft is ready to review.


Return only a JSON object, no other text:
{"reply": string, "name": string, "description": string, "instructions": string, \
"questions": [{"question": string, "kind": string, "options": [string], "hint": string}], \
"ready": boolean}
"""


class DraftMessage(BaseModel):
    role: Literal["user", "assistant"]
    text: str = Field(min_length=1, max_length=4_000)


class DraftBody(BaseModel):
    messages: list[DraftMessage] = Field(min_length=1, max_length=30)
    model_id: UUID | None = None
    """A model from the organization's catalog to draft with; DeepSeek V4 Pro when none."""
    effort: str | None = Field(default=None, max_length=20)
    name: str = Field(default="", max_length=80)
    description: str = Field(default="", max_length=2_000)
    instructions: str = Field(default="", max_length=8_000)
    """The form as it stands, so the model refines what the person already typed."""


def _gateway(request: Request) -> ModelGateway:
    """One gateway for the API process, built as the worker builds its own (minus the
    run machinery a detached call does not use), on first use."""
    state = request.app.state
    gateway: ModelGateway | None = getattr(state, "draft_models", None)
    if gateway is None:
        from runtime.worker.worker import _build_credential_broker

        settings: Settings = state.settings
        uow = state.uow
        gateway = ModelGateway(
            uow,
            providers=build_providers(settings),
            budget=BudgetService(reservation_ttl_seconds=settings.reservation_ttl_seconds),
            settings=settings,
            kill_switches=KillSwitchService(uow),
            rate_limiter=RateLimiter(uow, state.streams.client),
            credentials=_build_credential_broker(uow, settings),
        )
        state.draft_models = gateway
    return gateway


def _parse(text: str) -> dict[str, Any]:
    """The model's JSON, from a reply that may wrap it in a code fence or a sentence."""
    match = re.search(r"\{.*\}", text, re.DOTALL)
    if match is None:
        raise ValueError("no JSON object in the reply")
    value = json.loads(match.group(0))
    if not isinstance(value, dict):
        raise ValueError("the reply is not an object")
    return value


def _clip(value: Any, limit: int) -> str:
    return value.strip()[:limit] if isinstance(value, str) else ""


MAX_DRAFT_QUESTIONS = 20
"""Not a limit the assistant is told about — it asks what it needs — but a bound on what
one answer can put in front of the person."""


def _questions(value: Any) -> list[dict[str, Any]]:
    """What the model asks, in the same shape a bot's `ask_user` uses (`domain.bots.
    Question`: choice, multi, confirm, text, number, date), so the apps answer both with
    one card. Anything that does not validate is dropped rather than shown."""
    out: list[dict[str, Any]] = []
    for q in value if isinstance(value, list) else []:
        if not isinstance(q, dict):
            continue
        # Only the fields given: a model fills the ones it doesn't use with null.
        fields = {
            k: q[k]
            for k in ("question", "kind", "options", "other", "hint")
            if q.get(k) is not None
        }
        if fields.get("kind") not in ("choice", "multi", "confirm", "text", "number", "date"):
            # Options and no kind: a choice, or several if it says so; neither: typed.
            if q.get("options"):
                fields["kind"] = "multi" if q.get("multi") is True else "choice"
            else:
                fields["kind"] = "text"
        try:
            question = Question.model_validate(fields)
        except ValidationError:
            continue
        if question.question.strip():
            out.append(question.model_dump(exclude_none=True))
        if len(out) == MAX_DRAFT_QUESTIONS:
            break
    return out


async def _profile(request: Request, model_id: UUID | None, effort: str | None) -> ModelProfile:
    """The model to draft with: the person's pick from the organization's catalog — only
    an enabled one of their own organization — else DeepSeek V4 Pro."""
    if model_id is None:
        return PROJECT_DRAFT_PROFILE
    organization_id = await _organization(request)
    async with _uow(request)() as uow:
        model = await uow.models.get(model_id)
    if model is None or not model.enabled or model.organization_id != organization_id:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=f"no model {model_id}")
    picked = chosen_profiles(model, effort)[CHOSEN_TIER]
    # A thinking model's reasoning counts against the cap: at 2,000 it can spend them
    # all thinking and come back with half a JSON object. The cap is a ceiling, not a
    # target — only the tokens written are billed.
    cap = 16_000 if picked.thinking else 2_000
    return picked.model_copy(update={"max_output_tokens": cap, "temperature": 0.3})


async def _ask(
    request: Request,
    system: str,
    form: str,
    messages: list[DraftMessage],
    *,
    call_site: str,
    profile: ModelProfile = PROJECT_DRAFT_PROFILE,
) -> dict[str, Any]:
    """One governed call with the form and the chat; its JSON back."""
    organization_id = await _organization(request)
    member = await current_member(request)
    said = "\n\n".join(
        f"{'Person' if m.role == 'user' else 'You'}: {m.text.strip()}" for m in messages
    )
    prompt = f"## The form so far\n{form}\n\n## The conversation\n{said}\n\nReturn the JSON."
    try:
        response = await _gateway(request).complete_detached(
            organization_id,
            ModelRequest(prompt=prompt, system=system),
            profile=profile,
            work_class=WorkClass.GENERATION,
            call_site=call_site,
            actor_name=member.name if member is not None else None,
        )
    except ModelCallNotAllowed as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)
        ) from exc
    except Exception as exc:  # a stop, a limit, a missing key: say so, don't 500
        log.warning("draft.failed", call_site=call_site, error=str(exc)[:300])
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=f"The assistant couldn't answer just now: {str(exc)[:200]}",
        ) from exc
    try:
        return _parse(response.text)
    except (ValueError, json.JSONDecodeError) as exc:
        log.warning("draft.unreadable", call_site=call_site, error=str(exc))
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="The assistant's answer couldn't be read. Try again.",
        ) from exc


@router.post("/draft")
async def draft_project(body: DraftBody, request: Request) -> dict[str, Any]:
    form = (
        f"Name: {body.name or '(empty)'}\n"
        f"Description: {body.description or '(empty)'}\n"
        f"Instructions: {body.instructions or '(empty)'}"
    )
    profile = await _profile(request, body.model_id, body.effort)
    value = await _ask(
        request, SYSTEM, form, body.messages, call_site="api.projects.draft", profile=profile
    )
    return {
        "reply": _clip(value.get("reply"), 600) or "Here's a draft to review.",
        "name": _clip(value.get("name"), 80),
        "description": _clip(value.get("description"), 2_000),
        "instructions": _clip(value.get("instructions"), 8_000),
        "questions": _questions(value.get("questions")),
        "ready": value.get("ready") is True,
    }


# --- agents ----------------------------------------------------------------------------

AGENT_SYSTEM = """\
You help a person set up a new AI agent in Orgbots. The agent works on its own computer \
with a browser, files, apps and memory, for the person. It has:
- name: a short friendly name, 1 to 3 words (at most 60 characters);
- label: what it does in 1 to 3 words, like "Web research" (at most 40 characters);
- description: one plain sentence, shown in lists (at most 200 characters);
- mission: its main instruction, one or two sentences (at most 600 characters);
- duties: 2 to 6 short responsibilities;
- boundaries: things it must never do or must ask before doing (may be empty);
- style: how it should write and report, one sentence (may be empty);
- escalation: when it should stop and ask the person, one sentence (may be empty).

Read the conversation. Each time, return your best draft of every field from what you \
know so far, and a short reply. The things most worth asking about are what it should \
do, for whom, how often, what it may decide alone and what it must never do. Never \
invent facts the person did not give; leave a field empty rather than guess. Be warm \
and brief.

Asking: when something important is unclear, do not guess — ask, as many questions \
as you need (the most important first; the person answers them one at a time). Give \
each a "kind": "choice" (pick one of "options"), "multi" (pick any of "options"), \
"confirm" (yes or no), or "text", "number" or "date" (typed; "hint" is an example \
answer). Choices take 2 to 8 short options, the one you recommend first; the person can \
always type their own. Prefer choices and yes/no — they are a tap. Keep "reply" to one \
short sentence when asking. When nothing important is left, "questions" is empty and \
"reply" says the draft is ready to review.


Return only a JSON object, no other text:
{"reply": string, "name": string, "label": string, "description": string, \
"mission": string, "duties": [string], "boundaries": [string], "style": string, \
"escalation": string, \
"questions": [{"question": string, "kind": string, "options": [string], "hint": string}], \
"ready": boolean}
"""


class AgentDraftBody(BaseModel):
    messages: list[DraftMessage] = Field(min_length=1, max_length=30)
    model_id: UUID | None = None
    effort: str | None = Field(default=None, max_length=20)
    name: str = Field(default="", max_length=60)
    label: str = Field(default="", max_length=40)
    description: str = Field(default="", max_length=400)
    mission: str = Field(default="", max_length=2_000)


def _lines(value: Any, limit: int = 8) -> list[str]:
    if not isinstance(value, list):
        return []
    return [v.strip()[:200] for v in value if isinstance(v, str) and v.strip()][:limit]


@agent_router.post("/agent")
async def draft_agent(body: AgentDraftBody, request: Request) -> dict[str, Any]:
    form = (
        f"Name: {body.name or '(empty)'}\n"
        f"Label: {body.label or '(empty)'}\n"
        f"Description: {body.description or '(empty)'}\n"
        f"Mission: {body.mission or '(empty)'}"
    )
    profile = await _profile(request, body.model_id, body.effort)
    value = await _ask(
        request, AGENT_SYSTEM, form, body.messages, call_site="api.drafts.agent", profile=profile
    )
    return {
        "reply": _clip(value.get("reply"), 600) or "Here's a draft to review.",
        "name": _clip(value.get("name"), 60),
        "label": _clip(value.get("label"), 40),
        "description": _clip(value.get("description"), 400),
        "mission": _clip(value.get("mission"), 2_000),
        "duties": _lines(value.get("duties")),
        "boundaries": _lines(value.get("boundaries")),
        "style": _clip(value.get("style"), 500),
        "escalation": _clip(value.get("escalation"), 500),
        "questions": _questions(value.get("questions")),
        "ready": value.get("ready") is True,
    }
