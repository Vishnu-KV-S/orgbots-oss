"""Projects and the main bot (migration 063, `api.projects`, `BotService.project_context`)."""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest
import pytest_asyncio

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.org.bots import BotService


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


async def _helper(uow_factory: Any, organization_id: Any, parent: str, name: str) -> uuid.UUID:
    """A helper on `parent`'s team, as a bot's create_bot would make one."""
    helper = uuid.uuid4()
    async with uow_factory.transaction() as uow:
        await uow.bots.create(
            helper,
            organization_id,
            actor_name=f"bot-{name.lower()}-{helper.hex[:6]}",
            name=name,
            parent_bot_id=uuid.UUID(parent),
            created_by="bot",
        )
    return helper


async def test_a_project_holds_whole_teams_and_lists_their_drives(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any
) -> None:
    lead = (await api.post("/v1/bots", json={"name": "Lead"})).json()
    other = (await api.post("/v1/bots", json={"name": "Loner"})).json()
    helper = await _helper(uow_factory, organization_id, lead["id"], "Scout")
    await api.post(f"/v1/bots/{lead['id']}/files", json={"path": "/plan.md", "content": "# Plan"})

    made = await api.post(
        "/v1/projects",
        json={
            "name": "Launch",
            "description": "Ship v2",
            "instructions": "Be brief.",
            "bots": [lead["id"]],
        },
    )
    assert made.status_code == 201, made.text
    project = made.json()
    # The lead brought its helper: a team is never split between projects.
    assert {b["name"] for b in project["bots"]} == {"Lead", "Scout"}
    assert (await api.get(f"/v1/bots/{helper}")).json()["project_id"] == project["id"]
    assert (await api.get(f"/v1/bots/{other['id']}")).json()["project_id"] is None

    listed = (await api.get("/v1/projects")).json()["projects"]
    assert [p["name"] for p in listed] == ["Launch"]

    files = (await api.get(f"/v1/projects/{project['id']}/files")).json()["teams"]
    assert len(files) == 1 and files[0]["lead"]["name"] == "Lead"
    assert [f["path"] for f in files[0]["files"]] == ["/plan.md"]

    changed = (
        await api.patch(
            f"/v1/projects/{project['id']}",
            json={"pinned": True, "add_bots": [other["id"]], "remove_bots": [str(helper)]},
        )
    ).json()
    assert changed["pinned"] is True
    # Taking the helper out takes its whole team out with it.
    assert {b["name"] for b in changed["bots"]} == {"Loner"}

    assert (await api.delete(f"/v1/projects/{project['id']}")).status_code == 204
    assert (await api.get(f"/v1/projects/{project['id']}")).status_code == 404
    assert (await api.get(f"/v1/bots/{other['id']}")).json()["project_id"] is None


async def test_the_main_bot_is_made_once_and_kept_out_of_the_bots_list(
    api: httpx.AsyncClient,
) -> None:
    first = (await api.get("/v1/main")).json()
    again = (await api.get("/v1/main")).json()
    assert first["id"] == again["id"] and first["kind"] == "main"
    await api.post("/v1/bots", json={"name": "Writer"})
    names = [b["name"] for b in (await api.get("/v1/bots")).json()["bots"]]
    assert names == ["Writer"]


async def test_the_main_bot_sees_every_project_and_reads_a_bots_chat(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    writer = (await api.post("/v1/bots", json={"name": "Writer", "label": "Copy"})).json()
    loner = (await api.post("/v1/bots", json={"name": "Loner"})).json()
    await api.post(
        "/v1/projects",
        json={"name": "Launch", "instructions": "Ship by Friday.", "bots": [writer["id"]]},
    )
    async with uow_factory.transaction() as uow:
        await uow.bots.add_message(
            uuid.uuid4(), uuid.UUID(writer["id"]), role="user", content="Draft the post"
        )
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
        writer_row = await uow.bots.get(uuid.UUID(writer["id"]))
    assert main is not None and writer_row is not None

    overview = await service.project_context(main)
    assert 'PROJECT "Launch"' in overview and "Writer (Copy)" in overview
    assert "Draft the post" in overview
    assert "NOT IN A PROJECT" in overview and "Loner" in overview

    other, said = await service.read_chat(main, "writer")
    assert other is not None and [m.content for m in said] == ["Draft the post"]

    # A bot in a project is told the project's instructions, and may read only its
    # project's other bots: Loner is not one of them.
    told = await service.project_context(writer_row)
    assert "Ship by Friday." in told
    assert (await service.read_chat(writer_row, "Loner"))[0] is None
    assert (await service.reachable(main, loner["name"])) is not None


async def test_a_project_only_lets_go_of_its_own_bots(api: httpx.AsyncClient) -> None:
    mine = (await api.post("/v1/bots", json={"name": "Mine"})).json()
    theirs = (await api.post("/v1/bots", json={"name": "Theirs"})).json()
    a = (await api.post("/v1/projects", json={"name": "A", "bots": [mine["id"]]})).json()
    b = (await api.post("/v1/projects", json={"name": "B", "bots": [theirs["id"]]})).json()

    refused = await api.patch(f"/v1/projects/{a['id']}", json={"remove_bots": [theirs["id"]]})
    assert refused.status_code == 422
    assert (await api.get(f"/v1/bots/{theirs['id']}")).json()["project_id"] == b["id"]


async def test_a_bot_is_found_by_its_name_before_an_id_that_starts_like_it(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    other = (await api.post("/v1/bots", json={"name": "Other"})).json()
    # Named like the start of Other's id: the name is what was meant.
    named = (await api.post("/v1/bots", json={"name": other["id"][:3]})).json()
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None

    found = await service.reachable(main, other["id"][:3])
    assert found is not None and str(found.id) == named["id"]
    found = await service.reachable(main, f"[{other['id'][:6]}]")
    assert found is not None and str(found.id) == other["id"]

    # The overview is read once a run: a bot made mid-run is in the next run's.
    run = uuid.uuid4()
    before = await service.project_context(main, run)
    await api.post("/v1/bots", json={"name": "Latecomer"})
    assert await service.project_context(main, run) == before
    assert "Latecomer" in await service.project_context(main, uuid.uuid4())


# --- levels: main agents above projects, project agents inside them ------------------------


async def test_main_agents_are_listed_on_their_own_and_project_agents_are_made_in_a_project(
    api: httpx.AsyncClient,
) -> None:
    first = (await api.get("/v1/main")).json()
    second = (await api.post("/v1/bots", json={"name": "Ops", "kind": "main"})).json()
    project = (await api.post("/v1/projects", json={"name": "Launch"})).json()
    inside = await api.post("/v1/bots", json={"name": "Writer", "project_id": project["id"]})
    assert inside.status_code == 201, inside.text
    assert inside.json()["project_id"] == project["id"] and inside.json()["level"] == "project"
    loose = (await api.post("/v1/bots", json={"name": "Loner"})).json()

    mains = (await api.get("/v1/bots", params={"level": "main"})).json()["bots"]
    assert {b["id"] for b in mains} == {first["id"], second["id"]}
    assert all(b["level"] == "main" for b in mains)
    personal = (await api.get("/v1/bots", params={"level": "personal"})).json()["bots"]
    assert [b["id"] for b in personal] == [loose["id"]]
    # The unfiltered list is what it always was: everything below the main level.
    assert {b["name"] for b in (await api.get("/v1/bots")).json()["bots"]} == {"Writer", "Loner"}

    refused = await api.post(
        "/v1/bots", json={"name": "Both", "kind": "main", "project_id": project["id"]}
    )
    assert refused.status_code == 422
    moved = await api.patch(f"/v1/projects/{project['id']}", json={"add_bots": [second["id"]]})
    assert moved.status_code == 422, "a main agent is never moved into a project"
    missing = await api.post("/v1/bots", json={"name": "X", "project_id": str(uuid.uuid4())})
    assert missing.status_code == 404


async def test_a_main_agents_helper_is_main_level_too(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any
) -> None:
    lead = (await api.post("/v1/bots", json={"name": "Chief", "kind": "main"})).json()
    helper = await _helper(uow_factory, organization_id, lead["id"], "Planner")
    assert (await api.get(f"/v1/bots/{helper}")).json()["level"] == "main"


async def test_main_reaches_down_and_a_project_agent_never_reaches_up(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    from runtime.domain.levels import may_message, may_read, may_write_drive
    from runtime.org.groups import GroupError, GroupService

    main = (await api.post("/v1/bots", json={"name": "Chief", "kind": "main"})).json()
    a = (await api.post("/v1/projects", json={"name": "A"})).json()
    b = (await api.post("/v1/projects", json={"name": "B"})).json()
    writer = (await api.post("/v1/bots", json={"name": "Writer", "project_id": a["id"]})).json()
    editor = (await api.post("/v1/bots", json={"name": "Editor", "project_id": a["id"]})).json()
    other = (await api.post("/v1/bots", json={"name": "Coder", "project_id": b["id"]})).json()
    async with uow_factory() as uow:
        rows = {
            r.name: r
            for r in await uow.bots.get_many(
                [uuid.UUID(x["id"]) for x in (main, writer, editor, other)]
            )
        }
    chief, w, e, c = rows["Chief"], rows["Writer"], rows["Editor"], rows["Coder"]

    assert may_message(chief, w) and may_read(chief, c) and may_write_drive(chief, w)
    assert may_message(w, e) and may_read(w, e) and not may_write_drive(w, e)
    assert not may_message(w, chief) and not may_read(w, chief)
    assert not may_message(w, c), "a project agent stays inside its project"

    service = BotService(uow_factory)
    assert (await service.reachable(w, "Chief")) is None
    assert (await service.reachable(chief, "Coder")) is not None
    told = await service.project_context(w)
    assert "PROJECT agent" in told and "Chief" not in told

    groups = GroupService(uow_factory)
    peers = {p.name for p in await groups.peers(w)}
    assert peers == {"Editor"}
    with pytest.raises(GroupError, match="main agent"):
        await groups.message_bot(w, "Chief", "hi", run_id=uuid.uuid4(), step=0, hops=1)
    with pytest.raises(GroupError, match="outside your project"):
        await groups.message_bot(w, "Coder", "hi", run_id=uuid.uuid4(), step=1, hops=1)
    sent = await groups.message_bot(chief, "Coder", "status?", run_id=uuid.uuid4(), step=2, hops=1)
    assert sent.recipient_name == "Coder"


async def test_the_gallery_keeps_main_and_project_templates_on_their_own_shelves(
    api: httpx.AsyncClient,
) -> None:
    mains = (await api.get("/v1/templates/catalogue", params={"level": "main"})).json()
    assert {c["id"] for c in mains["categories"]} == {"command", "oversight", "knowledge"}
    assert mains["templates"] and all(t["level"] == "main" for t in mains["templates"])
    projects = (await api.get("/v1/templates/catalogue", params={"level": "project"})).json()
    assert all(t["level"] == "project" for t in projects["templates"])
    assert "chief-of-staff" not in {t["key"] for t in projects["templates"]}

    chief = await api.post("/v1/templates/import", json={"catalog": "command-team"})
    assert chief.status_code == 201, chief.text
    assert chief.json()["level"] == "main"
    team = (await api.get("/v1/bots", params={"level": "main"})).json()["bots"]
    assert {b["name"] for b in team} >= {"Operations lead", "Planner", "Reviewer"}

    project = (await api.post("/v1/projects", json={"name": "Launch"})).json()
    made = await api.post(
        "/v1/templates/import", json={"catalog": "researcher", "project_id": project["id"]}
    )
    assert made.status_code == 201, made.text
    assert made.json()["project_id"] == project["id"]
    refused = await api.post(
        "/v1/templates/import", json={"catalog": "chief-of-staff", "project_id": project["id"]}
    )
    assert refused.status_code == 422

    # A main agent is published to a main shelf, and a project agent to a project one.
    wrong = await api.post(f"/v1/bots/{chief.json()['id']}/publish", json={"category": "research"})
    assert wrong.status_code == 422


async def test_a_main_agent_runs_the_app_making_projects_and_hiring_into_them(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    from runtime.org.bots import ProjectRefusedError

    loner = (await api.post("/v1/bots", json={"name": "Loner"})).json()
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
        loner_row = await uow.bots.get(uuid.UUID(loner["id"]))
    assert main is not None and loner_row is not None
    run = uuid.uuid4()

    made, created = await service.create_project(
        main, run_id=run, step=1, name="Northwind sales", description="Virtual set sales"
    )
    assert created
    # A replayed step finds the project it made; a second one by that name is refused.
    assert (await service.create_project(main, run_id=run, step=1, name="Northwind sales"))[
        0
    ].id == made.id
    with pytest.raises(ProjectRefusedError, match="already a project"):
        await service.create_project(main, run_id=run, step=2, name="northwind sales")

    agent, project, hired = await service.create_project_agent(
        main,
        run_id=run,
        step=3,
        project="northwind sales",
        name="Closer",
        label="Sales",
        role="Answer leads and close sales",
    )
    # A project agent of the person's, heading its own team there — not a helper.
    assert hired and project.id == made.id
    assert agent.project_id == made.id and agent.parent_bot_id is None and agent.kind == "bot"
    assert agent.owner_member_id == main.owner_member_id

    moved, _ = await service.add_to_project(main, agent="Loner", project="Northwind sales")
    assert moved.project_id == made.id

    renamed, changed = await service.update_project(
        main, name="Northwind sales", new_name="Northwind", instructions="Reply within a day."
    )
    assert renamed.name == "Northwind" and changed == ["instructions", "name"]

    # The main agent sees it at once, in the same run.
    overview = await service.project_context(main, run)
    assert 'PROJECT "Northwind"' in overview and "Closer (Sales)" in overview

    listed = (await api.get("/v1/projects")).json()["projects"]
    assert {b["name"] for b in listed[0]["bots"]} == {"Closer", "Loner"}

    # Only a main agent runs the app.
    with pytest.raises(ProjectRefusedError, match="only a main agent"):
        await service.create_project(loner_row, run_id=run, step=9, name="Mine")
    with pytest.raises(ProjectRefusedError, match="no project called"):
        await service.add_to_project(main, agent="Closer", project="Nowhere")


async def test_a_main_agents_helper_moves_down_into_a_project_and_agents_are_deleted(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    from runtime.org.bots import ProjectRefusedError

    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None
    run = uuid.uuid4()
    # What the main agent made before it could make projects: a helper of its own.
    helper, _ = await service.create_helper(
        main, run_id=run, step=1, name="northwind-sales-agent", label="Sales", role="Sell"
    )
    assert helper.kind == "main" and helper.team_id == main.team_id
    await service.create_project(main, run_id=run, step=2, name="Northwind")

    moved, project = await service.add_to_project(
        main, agent="northwind-sales-agent", project="Northwind"
    )
    # Out of the main agent's team, a project agent heading its own team in the project.
    assert moved.project_id == project.id and moved.kind == "bot"
    assert moved.parent_bot_id is None and moved.team_id == moved.id
    async with uow_factory() as uow:
        still = await uow.bots.get(main_id)
    assert still is not None and still.project_id is None and still.kind == "main"

    # The main agent's own person's main agents stay where they are.
    with pytest.raises(ProjectRefusedError, match="you stay above"):
        await service.add_to_project(main, agent=main.name, project="Northwind")

    assert await service.delete_agent(main, agent="northwind-sales-agent") == (moved.id, None)
    listed = (await api.get("/v1/projects")).json()["projects"]
    assert listed[0]["bots"] == []
    with pytest.raises(ProjectRefusedError, match="cannot delete yourself"):
        await service.delete_agent(main, agent=main.name)


async def test_a_main_agent_hires_from_a_template_and_adapts_it_to_the_project(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    from runtime.domain.bot_memory import BotBrief
    from runtime.org.bots import ProjectRefusedError, brief_of

    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None
    run = uuid.uuid4()
    await service.create_project(main, run_id=run, step=1, name="Launch")

    # The main agent is told how to staff a project, and what it may hire from.
    told = await service.project_context(main, run)
    assert "STAFFING A PROJECT" in told and "social — Social media" in told

    agent, _, _ = await service.create_project_agent(
        main,
        run_id=run,
        step=2,
        project="Launch",
        name="Instagram manager",
        label="",
        role="Grow the product's Instagram pages",
        brief=BotBrief(duties=["Post in the Facebook groups we joined"]),
        seed_memories=["The product makes broadcast graphics with an AI agent"],
        template="social",
    )
    brief = brief_of(agent)
    # The role is its mission here; the hirer's duties replace the kit's; the kit's
    # boundaries stay.
    assert brief.mission == "Grow the product's Instagram pages"
    assert brief.duties == ["Post in the Facebook groups we joined"]
    assert any("without asking me first" in b for b in brief.boundaries)
    assert agent.label == "Social media"
    # The kit's skills come with it; any routine waits for the person to turn it on.
    async with uow_factory() as uow:
        skills = {k.name for k in await uow.skills.scoped_to(agent.id)}
        routines = await uow.routines.for_bot(agent.id)
    assert "mention-sweep" in skills
    assert not any(r.active for r in routines)

    # A project with no lead yet makes its first hire the lead, unless told otherwise.
    assert agent.role == "lead"

    with pytest.raises(ProjectRefusedError, match="needs a name"):
        await service.create_project(main, run_id=run, step=4, name="  ")

    with pytest.raises(ProjectRefusedError, match="no template"):
        await service.create_project_agent(
            main,
            run_id=run,
            step=3,
            project="Launch",
            name="Ghost",
            label="",
            role="x",
            template="nope",
        )
