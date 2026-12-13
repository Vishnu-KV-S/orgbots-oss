"""The model catalog and a bot's pick (migration 064, `api.models`, `org.bots.chosen_profiles`,
`graphs.bot_agent.tiers.picked`)."""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest
import pytest_asyncio

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.domain.bots import CHOSEN_THINK_TIER, CHOSEN_TIER
from runtime.domain.enums import WorkClass
from runtime.domain.hashing import canonical_hash
from runtime.domain.members import Member
from runtime.domain.specs import ActorSpec
from runtime.graphs.bot_agent.tiers import QUICK, THINK, picked
from runtime.org.bots import bot_actor_spec
from runtime.org.department import FLASH, PRO


@pytest_asyncio.fixture
async def api(
    settings: Any, uow_factory: Any, organization_id: Any
) -> AsyncIterator[httpx.AsyncClient]:
    from runtime.runtime.run_service import RunService

    app = create_app(settings)
    app.state.settings = settings
    app.state.uow = uow_factory
    app.state.service = RunService(uow_factory, settings=settings)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={ORG_HEADER: str(organization_id)},
    ) as http:
        yield http


async def _spec(uow_factory: Any, organization_id: Any, bot: dict[str, Any]) -> Any:
    async with uow_factory() as uow:
        return await uow.actors.resolve_active(organization_id, bot["actor_name"])


async def test_the_catalog_starts_with_the_models_bots_always_ran_on(
    api: httpx.AsyncClient,
) -> None:
    first = (await api.get("/v1/models")).json()
    again = (await api.get("/v1/models")).json()
    assert first == again, "seeded once"
    assert first["can_manage"] is True
    assert [(m["name"], m["model"], m["is_default"]) for m in first["models"]] == [
        ("DeepSeek V4 Pro", PRO, True),
        ("DeepSeek V4 Flash", FLASH, False),
    ]
    assert first["models"][0]["efforts"] == ["low", "high", "max"]
    assert first["models"][0]["default_effort"] == "high"


async def test_admins_add_order_and_hide_models(api: httpx.AsyncClient) -> None:
    await api.get("/v1/models")
    refused = await api.post(
        "/v1/models", json={"name": "Elsewhere", "provider": "elsewhere", "model": "x"}
    )
    assert refused.status_code == 422, "only a provider the gateway registers"

    made = await api.post(
        "/v1/models",
        json={
            "name": "Pro, thinking",
            "description": "For your toughest challenges",
            "provider": "deepseek",
            "model": PRO,
            "efforts": ["max", "high"],
            "default_effort": "low",
            "thinking": True,
            "is_default": True,
        },
    )
    assert made.status_code == 201, made.text
    model = made.json()
    # The provider's order, and a default among the efforts offered.
    assert model["efforts"] == ["high", "max"] and model["default_effort"] == "high"
    assert model["position"] == 2

    listed = (await api.get("/v1/models")).json()["models"]
    assert [m["is_default"] for m in listed] == [False, False, True], "one default"

    await api.patch(f"/v1/models/{model['id']}", json={"position": 0, "enabled": False})
    assert "Pro, thinking" not in [
        m["name"] for m in (await api.get("/v1/models")).json()["models"]
    ]
    managed = (await api.get("/v1/models/manage")).json()["models"]
    assert managed[0]["name"] == "Pro, thinking" and managed[0]["enabled"] is False


async def test_only_admins_change_the_catalog(
    api: httpx.AsyncClient, organization_id: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    model_id = (await api.get("/v1/models")).json()["models"][0]["id"]
    someone = Member(
        id=uuid.uuid4(), organization_id=organization_id, email="m@b.test", name="", role="member"
    )

    async def member(request: Any) -> Member:
        return someone

    import runtime.api.identity as identity
    import runtime.api.models as models

    monkeypatch.setattr(identity, "current_member", member)
    monkeypatch.setattr(models, "current_member", member)

    assert (await api.get("/v1/models")).json()["can_manage"] is False
    assert (await api.get("/v1/models/manage")).status_code == 403
    assert (
        await api.post("/v1/models", json={"name": "X", "provider": "deepseek", "model": PRO})
    ).status_code == 403
    assert (await api.patch(f"/v1/models/{model_id}", json={"name": "Y"})).status_code == 403
    assert (await api.delete(f"/v1/models/{model_id}")).status_code == 403


async def test_a_pick_becomes_the_bots_declared_tiers(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any
) -> None:
    pro, flash = (await api.get("/v1/models")).json()["models"]
    bot = (await api.post("/v1/bots", json={"name": "Picky"})).json()
    plain = await _spec(uow_factory, organization_id, bot)
    assert plain.spec_hash == canonical_hash(bot_actor_spec(bot["actor_name"]))

    assert (
        await api.patch(
            f"/v1/bots/{bot['id']}", json={"name": "Renamed", "model_id": str(uuid.uuid4())}
        )
    ).status_code == 422
    # A refused pick refuses the whole change: nothing else in it was saved.
    assert (await api.get(f"/v1/bots/{bot['id']}")).json()["name"] == "Picky"
    assert (
        await api.patch(f"/v1/bots/{bot['id']}", json={"model_id": flash["id"], "effort": "medium"})
    ).status_code == 422, "DeepSeek reads no medium"

    changed = await api.patch(
        f"/v1/bots/{bot['id']}", json={"model_id": flash["id"], "effort": "max"}
    )
    assert changed.status_code == 200, changed.text
    assert (changed.json()["model_id"], changed.json()["effort"]) == (flash["id"], "max")

    spec = ActorSpec.model_validate((await _spec(uow_factory, organization_id, bot)).spec)
    usual = spec.model_profiles.for_work_class(WorkClass.WORK, CHOSEN_TIER)
    stuck = spec.model_profiles.for_work_class(WorkClass.WORK, CHOSEN_THINK_TIER)
    assert (usual.model, usual.effort, usual.thinking) == (FLASH, "max", False)
    assert (stuck.model, stuck.effort, stuck.thinking) == (FLASH, "max", True)
    assert usual.input_cents_per_mtok == 22

    # Another model alone starts at its default effort.
    moved = (await api.patch(f"/v1/bots/{bot['id']}", json={"model_id": pro["id"]})).json()
    assert (moved["model_id"], moved["effort"]) == (pro["id"], None)
    spec = ActorSpec.model_validate((await _spec(uow_factory, organization_id, bot)).spec)
    usual = spec.model_profiles.for_work_class(WorkClass.WORK, CHOSEN_TIER)
    assert (usual.model, usual.effort) == (PRO, "high")

    # Deleting the model puts the bot back to choosing for itself, spec and all.
    assert (await api.delete(f"/v1/models/{pro['id']}")).status_code == 204
    back = (await api.get(f"/v1/bots/{bot['id']}")).json()
    assert (back["model_id"], back["effort"]) == (None, None)
    assert (await _spec(uow_factory, organization_id, bot)).spec_hash == plain.spec_hash


async def test_clearing_a_pick_restores_the_spec_it_had(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any
) -> None:
    pro = (await api.get("/v1/models")).json()["models"][0]
    bot = (await api.post("/v1/bots", json={"name": "Undecided"})).json()
    plain = (await _spec(uow_factory, organization_id, bot)).spec_hash
    await api.patch(f"/v1/bots/{bot['id']}", json={"model_id": pro["id"], "effort": "low"})
    assert (await _spec(uow_factory, organization_id, bot)).spec_hash != plain
    cleared = (await api.patch(f"/v1/bots/{bot['id']}", json={"model_id": None})).json()
    assert (cleared["model_id"], cleared["effort"]) == (None, None)
    assert (await _spec(uow_factory, organization_id, bot)).spec_hash == plain


def test_a_pick_overrides_the_graphs_placement() -> None:
    assert picked(None, has_pick=False, auto_effort=True) is None
    assert picked(THINK, has_pick=False, auto_effort=True) == THINK
    assert picked(None, has_pick=True, auto_effort=True) == CHOSEN_TIER
    assert picked(THINK, has_pick=True, auto_effort=False) == CHOSEN_THINK_TIER
    # An easy step keeps the quick model only while the effort is the bot's to choose.
    assert picked(QUICK, has_pick=True, auto_effort=True) == QUICK
    assert picked(QUICK, has_pick=True, auto_effort=False) == CHOSEN_TIER
