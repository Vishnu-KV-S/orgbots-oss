"""The template gallery in the database: built-ins kept in step with the code, anyone
publishes, an admin approves.

Postgres is `runtime_features_test`, never the dev database. The members half runs the
API with `RUNTIME_AUTH_MODE=members` (the `team` fixture from `test_bot_members.py`).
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
from tests.test_bot_members import Team, keys, team  # noqa: F401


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


async def test_the_built_in_templates_are_rows_kept_in_step_with_the_code(
    uow_factory: Any, organization_id: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    import runtime.org.gallery as gallery_module
    from runtime.org.catalogue import CATALOGUE
    from runtime.org.gallery import GalleryService, Viewer
    from runtime.runtime.bootstrap import Registrar

    await Registrar(uow_factory).ensure_organization(organization_id, "gallery")
    service = GalleryService(uow_factory)
    await service.ensure_built_ins(organization_id)
    rows = await service.visible(organization_id, Viewer())
    assert [r.key for r in rows] == [e.key for e in CATALOGUE]
    assert all(r.built_in and r.status == "published" for r in rows)

    # An admin hid one; someone tampered with another's text. A restart restores the
    # text and keeps the hiding.
    researcher = next(r for r in rows if r.key == "researcher")
    shopper = next(r for r in rows if r.key == "shopper")
    async with uow_factory.transaction() as uow:
        await uow.gallery.review(researcher.id, "hidden", "Olive")
        await uow.gallery.update(shopper.id, {"blurb": "changed in the database"})
    await service.ensure_built_ins(organization_id)
    after = {r.key: r for r in await service.visible(organization_id, Viewer())}
    assert after["researcher"].status == "hidden"
    assert after["shopper"].blurb == next(e.blurb for e in CATALOGUE if e.key == "shopper")

    # A template the code no longer ships leaves the gallery.
    monkeypatch.setattr(gallery_module, "CATALOGUE", CATALOGUE[1:])
    await service.ensure_built_ins(organization_id)
    keys_now = [r.key for r in await service.visible(organization_id, Viewer())]
    assert CATALOGUE[0].key not in keys_now and len(keys_now) == len(CATALOGUE) - 1


async def test_a_published_bot_is_a_gallery_template_with_its_own_skills_ready(
    api: httpx.AsyncClient,
) -> None:
    bot = (
        await api.post(
            "/v1/bots",
            json={
                "name": "Vendor Scout",
                "description": "Finds vendors",
                "brief": {"mission": "Find vendors.", "boundaries": ["Never buy"]},
            },
        )
    ).json()
    await api.post(
        "/v1/skills",
        json={
            "title": "Vendor sweep",
            "steps": ["Search", "List"],
            "status": "draft",
            "bot_ids": [bot["id"]],
        },
    )
    published = await api.post(
        f"/v1/bots/{bot['id']}/publish", json={"category": "work", "blurb": "Finds vendors for you"}
    )
    assert published.status_code == 201, published.text
    entry = published.json()
    assert (entry["key"], entry["status"], entry["built_in"]) == (
        "vendor-scout",
        "published",
        False,
    )

    listed = (await api.get("/v1/templates/catalogue")).json()
    assert "vendor-scout" in {t["key"] for t in listed["templates"]}
    assert listed["can_review"] is True, "without members, the one person runs the gallery"
    kit = (await api.get("/v1/templates/catalogue/vendor-scout")).json()
    assert [(s["name"], s["status"]) for s in kit["plan"]["skills"]] == [("vendor-sweep", "ready")]

    made = await api.post(
        "/v1/templates/import", json={"catalog": "vendor-scout", "name": "Scout two"}
    )
    assert made.status_code == 201, made.text
    library = {s["name"]: s for s in (await api.get("/v1/skills")).json()["skills"]}
    assert set(library["vendor-sweep"]["bot_ids"]) == {bot["id"], made.json()["id"]}
    assert library["vendor-sweep"]["status"] == "draft", "the library's own copy stays a draft"

    again = (await api.post(f"/v1/bots/{bot['id']}/publish", json={"category": "work"})).json()
    assert again["key"] == "vendor-scout-2"
    wrong = await api.post(f"/v1/bots/{bot['id']}/publish", json={"category": "nowhere"})
    assert wrong.status_code == 422


async def test_a_members_template_waits_for_an_admin_and_only_admins_review(
    team: Team,  # noqa: F811
) -> None:
    owner = team.owner
    mia = await team.invite("mia@acme.test", "Mia")
    sam = await team.invite("sam@acme.test", "Sam")
    bot = (
        await mia.post(
            "/v1/bots", json={"name": "Grant Hunter", "brief": {"mission": "Find grants."}}
        )
    ).json()

    sent = await mia.post(f"/v1/bots/{bot['id']}/publish", json={"category": "work"})
    assert sent.status_code == 201, sent.text
    assert sent.json()["status"] == "pending" and sent.json()["published_by_name"]
    key = sent.json()["key"]

    def keys_of(listing: httpx.Response) -> set[str]:
        return {t["key"] for t in listing.json()["templates"]}

    assert key in keys_of(await mia.get("/v1/templates/catalogue")), "its publisher sees it"
    assert key not in keys_of(await sam.get("/v1/templates/catalogue"))
    assert (await sam.get(f"/v1/templates/catalogue/{key}")).status_code == 404
    waiting = await mia.post("/v1/templates/import", json={"catalog": key})
    assert waiting.status_code == 409 and "approval" in waiting.json()["detail"]
    assert (
        await mia.post(f"/v1/templates/catalogue/{key}/review", json={"status": "published"})
    ).status_code == 403

    listing = (await owner.get("/v1/templates/catalogue")).json()
    assert listing["can_review"] is True and key in {t["key"] for t in listing["templates"]}
    approved = await owner.post(
        f"/v1/templates/catalogue/{key}/review", json={"status": "published"}
    )
    assert approved.status_code == 200 and approved.json()["status"] == "published"
    assert key in keys_of(await sam.get("/v1/templates/catalogue"))
    made = await sam.post("/v1/templates/import", json={"catalog": key})
    assert made.status_code == 201, made.text

    # An admin hides a built-in one: gone for members, kept for admins; never removed.
    await owner.post("/v1/templates/catalogue/shopper/review", json={"status": "hidden"})
    assert "shopper" not in keys_of(await sam.get("/v1/templates/catalogue"))
    assert "shopper" in keys_of(await owner.get("/v1/templates/catalogue"))
    hidden = await sam.post("/v1/templates/import", json={"catalog": "shopper"})
    assert hidden.status_code == 404
    assert (await owner.delete("/v1/templates/catalogue/shopper")).status_code == 422
    assert (await sam.delete(f"/v1/templates/catalogue/{key}")).status_code == 403
    assert (await owner.delete(f"/v1/templates/catalogue/{key}")).status_code == 200
    assert key not in keys_of(await owner.get("/v1/templates/catalogue"))


async def test_a_team_is_published_with_its_helpers(api: httpx.AsyncClient) -> None:
    lead = (
        await api.post("/v1/templates/import", json={"catalog": "sales-desk", "name": "My desk"})
    ).json()
    published = (await api.post(f"/v1/bots/{lead['id']}/publish", json={"category": "work"})).json()
    assert published["category"] == "teams", "a bot with helpers is a team"
    assert sorted(m["name"] for m in published["team"]) == [
        "Account researcher",
        "Outreach writer",
        "Prospector",
    ]
    helper = next(
        b for b in (await api.get("/v1/bots")).json()["bots"] if b["parent_bot_id"] == lead["id"]
    )
    refused = await api.post(f"/v1/bots/{helper['id']}/publish", json={"category": "work"})
    assert refused.status_code == 422 and "helper" in refused.json()["detail"]
    assert uuid.UUID(published["id"])
