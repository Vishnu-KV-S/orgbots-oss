"""Starter kits: skills in templates, and the gallery the runtime ships.

A template's skills arrive as drafts from a file or a link and ready only from the
runtime's own gallery (`org.catalogue`); a name the library already has is reused; a
kit is made whole or not at all; a team is a lead and its helpers, made together.
Everything else an import does is `test_bot_templates.py`'s. Postgres is
`runtime_features_test`, never the dev database.
"""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest
import pytest_asyncio

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.domain.routines import RoutineSpec
from runtime.domain.templates import BotTemplate, LeaveOut, TemplateSkill, plan

SOMEONE_ELSE = {ORG_HEADER: str(uuid.UUID("00000000-0000-4000-8000-00000000e15e"))}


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


# --- skills in templates ------------------------------------------------------------------


def test_skills_from_a_file_arrive_as_drafts_and_only_the_gallery_brings_them_ready() -> None:
    template = BotTemplate(
        name="Kit",
        skills=[
            TemplateSkill(name="do-thing", steps=["one"]),
            TemplateSkill(name="other-thing", steps=["two"]),
        ],
        routines=[
            RoutineSpec(name="Daily", instruction="go", cron="0 8 * * *"),
            RoutineSpec(name="Weekly", instruction="go", cron="0 8 * * 1"),
        ],
    )
    assert [s.status for s in plan(template, keep_allows=False).skills] == ["draft", "draft"]
    trusted = plan(template, keep_allows=False, skills_ready=True)
    assert [s.status for s in trusted.skills] == ["ready", "ready"]
    left = plan(
        template,
        keep_allows=False,
        skills_ready=True,
        leave_out=LeaveOut(skills=["/Other-Thing"], routines=["weekly"]),
    )
    assert [s.name for s in left.skills] == ["do-thing"]
    assert [r.name for r in left.routines] == ["Daily"]


async def test_a_bots_own_skills_travel_in_its_template_and_arrive_as_drafts(
    api: httpx.AsyncClient,
) -> None:
    source = (await api.post("/v1/bots", json={"name": "Scout"})).json()
    plain = (await api.get(f"/v1/bots/{source['id']}/template")).json()["template"]
    assert plain["version"] == 1, "no skills: still readable by a version-1 runtime"
    await api.post("/v1/skills", json={"title": "Org wide", "steps": ["a"]})
    await api.post(
        "/v1/skills",
        json={"title": "Paper sweep", "steps": ["Read arXiv"], "bot_ids": [source["id"]]},
    )
    template = (await api.get(f"/v1/bots/{source['id']}/template")).json()["template"]
    assert template["version"] == 2
    assert [s["name"] for s in template["skills"]] == ["paper-sweep"], "only its own"

    shown = await api.post(
        "/v1/templates/preview", json={"template": template}, headers=SOMEONE_ELSE
    )
    assert [(s["name"], s["status"], s["existing"]) for s in shown.json()["plan"]["skills"]] == [
        ("paper-sweep", "draft", None)
    ]
    made = await api.post("/v1/templates/import", json={"template": template}, headers=SOMEONE_ELSE)
    assert made.status_code == 201, made.text
    (skill,) = (await api.get("/v1/skills", headers=SOMEONE_ELSE)).json()["skills"]
    assert (skill["name"], skill["status"], skill["source"]) == (
        "paper-sweep",
        "draft",
        "template",
    ), "someone else's skill waits for a person to read it"
    assert skill["bot_ids"] == [made.json()["id"]]


# --- the gallery --------------------------------------------------------------------------


def test_every_gallery_template_is_a_real_kit_that_imports_by_the_usual_rules() -> None:
    """Content rules for the catalogue, so a new entry cannot ship as a costume."""
    from runtime.org.catalogue import CATALOGUE, CATEGORIES, level_of_category
    from runtime.org.marketplace import catalog_connector
    from runtime.org.templates import preview

    keys = [e.key for e in CATALOGUE]
    assert len(keys) == len(set(keys))
    categories = {c for c, _ in CATEGORIES}
    for entry in CATALOGUE:
        assert entry.category in categories, entry.key
        # A project-level team is on the Teams shelf; a main-level one stays on its
        # main shelf, which is what makes it main.
        if level_of_category(entry.category) == "project":
            assert (entry.category == "teams") == bool(entry.helpers), entry.key
        for template in (entry.template, *entry.helpers):
            shown = preview(template, skills_ready=True)  # what the import runs
            brief = template.brief
            assert brief.mission and brief.boundaries, template.name
            assert "Done when:" in brief.notes, f"{template.name} has no definition of done"
            assert all(r.active is False for r in shown.plan.routines)
            assert all(catalog_connector(a) for a in template.apps)
            for skill in template.skills:
                assert len(skill.steps) >= 3, skill.name
                assert skill.when and skill.checks and skill.output and skill.approvals
        if not entry.helpers:
            assert entry.template.skills, f"{entry.key} has no skills"
        for helper in entry.helpers:
            assert helper.name.lower() in entry.template.brief.render().lower(), (
                f"{entry.key}'s lead does not say what {helper.name} is for"
            )


async def test_the_gallery_lists_cards_and_shows_a_kit_with_what_the_library_has(
    api: httpx.AsyncClient,
) -> None:
    listed = (await api.get("/v1/templates/catalogue")).json()
    assert {c["id"] for c in listed["categories"]} >= {"research", "advanced", "teams"}
    cards = {t["key"]: t for t in listed["templates"]}
    assert cards["researcher"]["kit"]["skills"] == 2 and "brief" not in cards["researcher"]
    assert [m["name"] for m in cards["content-studio"]["team"]] == [
        "Writer",
        "SEO editor",
        "Social editor",
    ]

    await api.post("/v1/marketplace/skills/research-brief")
    kit = (await api.get("/v1/templates/catalogue/researcher")).json()
    skills = {s["name"]: s for s in kit["plan"]["skills"]}
    assert skills["research-brief"]["existing"] == {"status": "ready", "for_everyone": True}
    assert skills["source-check"]["existing"] is None
    assert all(s["status"] == "ready" for s in skills.values())
    (app,) = kit["plan"]["apps"]
    assert (app["key"], app["needs_token"]) == ("exa", False)
    assert (await api.get("/v1/templates/catalogue/nope")).status_code == 404


async def test_a_gallery_template_makes_a_bot_with_its_kit_in_one_go(
    api: httpx.AsyncClient,
) -> None:
    installed = (await api.post("/v1/marketplace/skills/compare-products")).json()
    made = await api.post(
        "/v1/templates/import",
        json={
            "catalog": "shopper",
            "name": "Bargain",
            "brief": {
                "mission": "Find me a good deal on headphones.",
                "boundaries": ["Never buy anything"],
            },
            "leave_out": {"skills": ["price-watch"]},
        },
    )
    assert made.status_code == 201, made.text
    bot = made.json()
    assert bot["name"] == "Bargain" and bot["brief"]["mission"].startswith("Find me a good")
    assert bot["appearance"]["shape"] == "square", "the template's look, kept"
    base = f"/v1/bots/{bot['id']}"
    routines = (await api.get(f"{base}/routines")).json()["routines"]
    assert [(r["name"], r["active"]) for r in routines] == [("Daily price watch", False)]
    rules = (await api.get(f"{base}/rules")).json()["rules"]
    assert ("run_local", "deny") in {(r["action_type"], r["decision"]) for r in rules}

    library = {s["name"]: s for s in (await api.get("/v1/skills")).json()["skills"]}
    assert set(library) == {"compare-products"}, "price-watch was left out; no duplicates"
    assert library["compare-products"]["id"] == installed["id"]
    assert library["compare-products"]["bot_ids"] == [], "the library's copy stays everyone's"

    again = (await api.post("/v1/templates/import", json={"catalog": "researcher"})).json()
    library = {s["name"]: s for s in (await api.get("/v1/skills")).json()["skills"]}
    assert library["source-check"]["status"] == "ready"
    assert library["source-check"]["bot_ids"] == [again["id"]]


async def test_a_team_template_makes_the_lead_and_its_helpers_together(
    api: httpx.AsyncClient,
) -> None:
    made = await api.post("/v1/templates/import", json={"catalog": "content-studio"})
    assert made.status_code == 201, made.text
    lead = made.json()
    bots = (await api.get("/v1/bots")).json()["bots"]
    helpers = [b for b in bots if b["parent_bot_id"] == lead["id"]]
    assert sorted(h["name"] for h in helpers) == ["SEO editor", "Social editor", "Writer"]
    assert {h["team_id"] for h in helpers} == {lead["team_id"]}
    library = {s["name"]: s for s in (await api.get("/v1/skills")).json()["skills"]}
    writer = next(h for h in helpers if h["name"] == "Writer")
    assert library["draft-from-notes"]["bot_ids"] == [writer["id"]]


async def test_a_kit_that_cannot_be_made_whole_makes_nothing(
    api: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    import runtime.org.skills as skills_module

    await api.post("/v1/skills", json={"title": "Only one", "steps": ["a"]})
    monkeypatch.setattr(skills_module, "MAX_SKILLS", 2)  # room for one of its two skills
    refused = await api.post("/v1/templates/import", json={"catalog": "developer"})
    assert refused.status_code == 422 and "library is full" in refused.json()["detail"]
    assert (await api.get("/v1/bots")).json()["bots"] == []
    assert [s["name"] for s in (await api.get("/v1/skills")).json()["skills"]] == ["only-one"]
    both = await api.post("/v1/templates/import", json={"catalog": "developer", "token": "x" * 20})
    assert both.status_code == 422
