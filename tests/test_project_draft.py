"""`POST /v1/projects/draft`: a short chat in, a drafted project out — with the model
answered by a fake, so no provider is called."""

from __future__ import annotations

import uuid
from dataclasses import dataclass
from typing import Any

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from runtime.api import project_draft
from runtime.domain.enums import WorkClass
from runtime.org.department import PROJECT_DRAFT_PROFILE


@dataclass
class _Reply:
    text: str


class _FakeGateway:
    def __init__(self, text: str) -> None:
        self.text = text
        self.calls: list[dict[str, Any]] = []

    async def complete_detached(self, organization_id: Any, req: Any, **kw: Any) -> _Reply:
        self.calls.append({"org": organization_id, "req": req, **kw})
        return _Reply(self.text)


def _client(monkeypatch: pytest.MonkeyPatch, gateway: _FakeGateway) -> TestClient:
    org = uuid.uuid4()

    async def organization(_request: Any) -> Any:
        return org

    async def member(_request: Any) -> None:
        return None

    monkeypatch.setattr(project_draft, "_gateway", lambda _request: gateway)
    monkeypatch.setattr(project_draft, "_organization", organization)
    monkeypatch.setattr(project_draft, "current_member", member)
    app = FastAPI()
    app.include_router(project_draft.router)
    app.include_router(project_draft.agent_router)
    return TestClient(app)


def test_a_draft_comes_back_from_the_models_json(monkeypatch: pytest.MonkeyPatch) -> None:
    gateway = _FakeGateway(
        'Sure.\n```json\n{"reply": "Who is it for?", "name": "Spring Launch", '
        '"description": "Launching the spring line.", "instructions": "- Keep it short", '
        '"ready": false}\n```'
    )
    client = _client(monkeypatch, gateway)

    r = client.post(
        "/v1/projects/draft",
        json={"messages": [{"role": "user", "text": "We launch shoes in March"}]},
    )

    assert r.status_code == 200
    assert r.json() == {
        "reply": "Who is it for?",
        "name": "Spring Launch",
        "description": "Launching the spring line.",
        "instructions": "- Keep it short",
        "questions": [],
        "ready": False,
    }
    call = gateway.calls[0]
    assert call["profile"] == PROJECT_DRAFT_PROFILE
    assert PROJECT_DRAFT_PROFILE.model == "deepseek-v4-pro"
    assert call["work_class"] is WorkClass.GENERATION
    assert "We launch shoes in March" in call["req"].prompt


def test_fields_are_clipped_to_what_a_project_takes(monkeypatch: pytest.MonkeyPatch) -> None:
    gateway = _FakeGateway('{"reply": "Ready.", "name": "' + "x" * 200 + '", "ready": true}')
    r = _client(monkeypatch, gateway).post(
        "/v1/projects/draft", json={"messages": [{"role": "user", "text": "hi"}]}
    )
    assert r.status_code == 200
    assert len(r.json()["name"]) == 80
    assert r.json()["ready"] is True
    assert r.json()["description"] == ""


def test_an_unreadable_answer_is_a_502_not_a_crash(monkeypatch: pytest.MonkeyPatch) -> None:
    r = _client(monkeypatch, _FakeGateway("I can't do JSON today")).post(
        "/v1/projects/draft", json={"messages": [{"role": "user", "text": "hi"}]}
    )
    assert r.status_code == 502


def test_an_agent_draft_comes_back_with_its_brief(monkeypatch: pytest.MonkeyPatch) -> None:
    gateway = _FakeGateway(
        '{"reply": "Ready to review.", "name": "Price Watch", "label": "Pricing", '
        '"description": "Watches competitor prices.", "mission": "Tell me when prices change.", '
        '"duties": ["Check prices daily", "", 3], "boundaries": ["Never buy anything"], '
        '"style": "Short.", "escalation": "", "ready": true}'
    )
    r = _client(monkeypatch, gateway).post(
        "/v1/drafts/agent", json={"messages": [{"role": "user", "text": "watch prices"}]}
    )
    assert r.status_code == 200
    body = r.json()
    assert body["name"] == "Price Watch"
    assert body["duties"] == ["Check prices daily"]
    assert body["boundaries"] == ["Never buy anything"]
    assert body["ready"] is True
    assert gateway.calls[0]["call_site"] == "api.drafts.agent"


class _Models:
    def __init__(self, model: Any) -> None:
        self.model = model

    async def get(self, _id: Any) -> Any:
        return self.model


class _Uow:
    def __init__(self, model: Any) -> None:
        self.models = _Models(model)

    async def __aenter__(self) -> _Uow:
        return self

    async def __aexit__(self, *exc: Any) -> None:
        return None


def _catalog_model(org: Any, *, enabled: bool = True, thinking: bool = False) -> Any:
    from types import SimpleNamespace

    return SimpleNamespace(
        organization_id=org,
        enabled=enabled,
        provider="anthropic",
        model="claude-x",
        efforts=("low", "high"),
        default_effort="low",
        thinking=thinking,
        input_cents_per_mtok=1,
        output_cents_per_mtok=2,
    )


def test_a_picked_model_drafts_instead_of_the_default(monkeypatch: pytest.MonkeyPatch) -> None:
    gateway = _FakeGateway('{"reply": "ok", "name": "N", "ready": false}')
    client = _client(monkeypatch, gateway)
    org = uuid.uuid4()

    async def organization(_request: Any) -> Any:
        return org

    monkeypatch.setattr(project_draft, "_organization", organization)
    monkeypatch.setattr(project_draft, "_uow", lambda _r: lambda: _Uow(_catalog_model(org)))
    r = client.post(
        "/v1/projects/draft",
        json={
            "messages": [{"role": "user", "text": "hi"}],
            "model_id": str(uuid.uuid4()),
            "effort": "high",
        },
    )
    assert r.status_code == 200
    profile = gateway.calls[0]["profile"]
    assert (profile.provider, profile.model, profile.effort) == ("anthropic", "claude-x", "high")


def test_another_organizations_model_is_refused(monkeypatch: pytest.MonkeyPatch) -> None:
    client = _client(monkeypatch, _FakeGateway("{}"))
    monkeypatch.setattr(
        project_draft, "_uow", lambda _r: lambda: _Uow(_catalog_model(uuid.uuid4()))
    )
    r = client.post(
        "/v1/drafts/agent",
        json={"messages": [{"role": "user", "text": "hi"}], "model_id": str(uuid.uuid4())},
    )
    assert r.status_code == 404


def test_a_thinking_model_gets_room_to_think(monkeypatch: pytest.MonkeyPatch) -> None:
    gateway = _FakeGateway('{"reply": "ok", "ready": false}')
    client = _client(monkeypatch, gateway)
    org = uuid.uuid4()

    async def organization(_request: Any) -> Any:
        return org

    monkeypatch.setattr(project_draft, "_organization", organization)
    monkeypatch.setattr(
        project_draft, "_uow", lambda _r: lambda: _Uow(_catalog_model(org, thinking=True))
    )
    r = client.post(
        "/v1/drafts/agent",
        json={"messages": [{"role": "user", "text": "hi"}], "model_id": str(uuid.uuid4())},
    )
    assert r.status_code == 200
    profile = gateway.calls[0]["profile"]
    assert profile.thinking is True
    assert profile.max_output_tokens > 2_000


def test_a_disabled_model_is_refused(monkeypatch: pytest.MonkeyPatch) -> None:
    client = _client(monkeypatch, _FakeGateway("{}"))
    org = uuid.uuid4()

    async def organization(_request: Any) -> Any:
        return org

    monkeypatch.setattr(project_draft, "_organization", organization)
    monkeypatch.setattr(
        project_draft, "_uow", lambda _r: lambda: _Uow(_catalog_model(org, enabled=False))
    )
    r = client.post(
        "/v1/projects/draft",
        json={"messages": [{"role": "user", "text": "hi"}], "model_id": str(uuid.uuid4())},
    )
    assert r.status_code == 404


def test_questions_come_back_in_the_bots_shape_and_bad_ones_are_dropped(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    gateway = _FakeGateway(
        '{"reply": "A few things first.", "name": "", "ready": false, "questions": ['
        '{"question": "Who is it for?", "kind": "choice", "options": ["Shop owners", "Shoppers"]},'
        '{"question": "Which channels?", "kind": "multi", "options": ["Email", "Ads"]},'
        '{"question": "Is there a budget?", "kind": "confirm"},'
        '{"question": "When does it start?", "kind": "date", "hint": "2027-03-01"},'
        '{"question": "No kind, with options", "options": ["A", "B"]},'
        '{"question": "A choice with one option", "kind": "choice", "options": ["Yes"]},'
        '"not a question"]}'
    )
    r = _client(monkeypatch, gateway).post(
        "/v1/projects/draft", json={"messages": [{"role": "user", "text": "spring launch"}]}
    )
    assert r.status_code == 200
    asked = r.json()["questions"]
    assert [q["kind"] for q in asked] == ["choice", "multi", "confirm", "date", "choice"]
    assert asked[3]["hint"] == "2027-03-01"


def test_a_project_named_by_name_alone_is_read_as_its_draft() -> None:
    # "For add_to_project and create_bot: just its name" — models write the bare string.
    from runtime.domain.bots import BotStep

    step = BotStep.model_validate(
        {"thought": "t", "action": "add_to_project", "bot": "Lead", "project": "Broadcast"}
    )
    assert step.project is not None and step.project.name == "Broadcast"


def test_nulls_and_an_old_multi_flag_are_read_kindly(monkeypatch: pytest.MonkeyPatch) -> None:
    gateway = _FakeGateway(
        '{"reply": "", "questions": ['
        '{"question": "When?", "kind": "date", "options": null, "hint": null, "other": null},'
        '{"question": "Which channels?", "options": ["Email", "Ads"], "multi": true}]}'
    )
    r = _client(monkeypatch, gateway).post(
        "/v1/drafts/agent", json={"messages": [{"role": "user", "text": "hi"}]}
    )
    assert [q["kind"] for q in r.json()["questions"]] == ["date", "multi"]


def test_both_prompts_ask_with_kinds() -> None:
    for prompt in (project_draft.SYSTEM, project_draft.AGENT_SYSTEM):
        assert '"kind"' in prompt and '"multi" true' not in prompt
