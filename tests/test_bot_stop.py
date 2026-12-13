"""A main agent stops agents itself (`stop_bot`), without messaging them: a message wakes
each one to read it and answer, which is the opposite of stopping it.

The service runs on Postgres (`runtime_features_test`); the graph turn on the fakes from
`test_bots.py`.
"""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest
import pytest_asyncio
from sqlalchemy import text

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.graphs.registry import get_graph
from runtime.org.bots import BotService, ProjectRefusedError, Stopped
from runtime.org.groups import GroupService
from tests.test_bots import FakeBots, FakePageGateway, ScriptedModel, _Bot, _Ctx, _Node, _Org

DONE = {"thought": "Done", "action": "reply", "text": "Stopped."}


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


async def test_stopping_a_project_drops_its_agents_work_without_a_message(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None
    run = uuid.uuid4()
    await service.create_project(main, run_id=run, step=1, name="AeonCast")
    await service.create_project(main, run_id=run, step=2, name="Other")
    writer, _, _ = await service.create_project_agent(
        main, run_id=run, step=3, project="AeonCast", name="Writer", label="", role="Write"
    )
    editor, _, _ = await service.create_project_agent(
        main, run_id=run, step=4, project="AeonCast", name="Editor", label="", role="Edit"
    )
    elsewhere, _, _ = await service.create_project_agent(
        main, run_id=run, step=5, project="Other", name="Scout", label="", role="Scout"
    )

    # The writer has an ask waiting from the editor, and a check-in of its own to come.
    groups = GroupService(uow_factory)
    await groups.message_bot(
        editor, "Writer", "Draft the intro", run_id=uuid.uuid4(), step=1, hops=1
    )
    await groups.check_back(
        writer, run_id=uuid.uuid4(), step=1, minutes=30, task="look again", count=1
    )
    async with uow_factory() as uow:
        assert await uow.groups.queued_for(writer.id)
        assert await uow.requests.open_for(writer.id)

    stopped = await service.stop_agents(main, who="aeoncast")

    assert sorted(s.name for s in stopped) == ["Editor", "Writer"]
    async with uow_factory() as uow:
        assert await uow.groups.queued_for(writer.id) == [], "nothing left to wake it"
        assert await uow.requests.open_for(writer.id) == []
        assert await uow.requests.open_from(editor.id) == []
        for bot in (writer, editor):
            row = await uow.bots.get(bot.id)
            assert row is not None and row.stop_requested
        other = await uow.bots.get(elsewhere.id)
        assert other is not None and not other.stop_requested, "another project goes on"
        # No message was put in anyone's thread to tell them.
        said = await uow.bots.messages(writer.id, after_seq=0)
        assert [m.content for m in said] == ["Draft the intro"]
    writer_line = next(s for s in stopped if s.name == "Writer")
    assert sum(s.asks for s in stopped) == 1, "the one ask between them, cancelled once"
    assert writer_line.dropped >= 1

    # Everyone: the other project's agent too — never the main agent itself.
    everyone = await service.stop_agents(main, who="everyone")
    assert "Scout" in {s.name for s in everyone} and main.name not in {s.name for s in everyone}

    with pytest.raises(ProjectRefusedError, match="no agent or project called 'Nobody'"):
        await service.stop_agents(main, who="Nobody")
    # A project's member may stop only its own helpers.
    with pytest.raises(ProjectRefusedError, match="only your own helpers"):
        await service.stop_agents(editor, who="Writer")


async def test_a_project_lead_stops_its_projects_agents_and_no_one_else(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None
    run = uuid.uuid4()
    await service.create_project(main, run_id=run, step=1, name="Shop")
    await service.create_project(main, run_id=run, step=2, name="Blog")
    lead, _, _ = await service.create_project_agent(
        main, run_id=run, step=3, project="Shop", name="Manager", label="", role="Run it"
    )
    clerk, _, _ = await service.create_project_agent(
        main, run_id=run, step=4, project="Shop", name="Clerk", label="", role="Sell"
    )
    await service.create_project_agent(
        main, run_id=run, step=5, project="Shop", name="Packer", label="", role="Pack"
    )
    await service.create_project_agent(
        main, run_id=run, step=6, project="Blog", name="Author", label="", role="Write"
    )
    await service.assign_role(main, agent="Manager", role="lead")
    await service.assign_role(main, agent="Clerk", role="member")
    async with uow_factory() as uow:
        lead = await uow.bots.get(lead.id)
        clerk = await uow.bots.get(clerk.id)
    assert lead is not None and clerk is not None

    # A member stops no teammate.
    with pytest.raises(ProjectRefusedError, match="only your own helpers"):
        await service.stop_agents(clerk, who="Packer")

    # The lead: one by name, then everyone here — never itself, nor another project's.
    (one,) = await service.stop_agents(lead, who="packer")
    assert one.name == "Packer"
    everyone = {s.name for s in await service.stop_agents(lead, who="everyone")}
    assert everyone == {"Clerk", "Packer"}
    assert {s.name for s in await service.stop_agents(lead, who="Shop")} == everyone
    with pytest.raises(ProjectRefusedError, match="no agent or project called 'Author'"):
        await service.stop_agents(lead, who="Author")
    with pytest.raises(ProjectRefusedError, match="no agent or project called 'Blog'"):
        await service.stop_agents(lead, who="Blog")
    async with uow_factory() as uow:
        manager = await uow.bots.get(lead.id)
    assert manager is not None and not manager.stop_requested

    # And it is told how.
    told = await service.project_context(lead, uuid.uuid4())
    assert "use stop_bot" in told and "Never message_bot an agent to tell it to stop" in told
    assert "use stop_bot" not in await service.project_context(clerk, uuid.uuid4())


async def test_the_main_agent_sees_who_is_working_and_is_told_to_stop_not_message(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None
    run = uuid.uuid4()
    await service.create_project(main, run_id=run, step=1, name="Launch")
    await service.create_project_agent(
        main, run_id=run, step=2, project="Launch", name="Poster", label="", role="Post"
    )
    told = await service.project_context(main, uuid.uuid4())
    assert "use stop_bot" in told and "Never message_bot an agent to tell it to stop" in told
    assert "Poster" in told and "idle" in told


async def test_a_lead_answering_an_ask_does_not_stop_itself_by_stopping_everyone(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    """Stopping an agent cancels the asks it made; a cancelled ask stops whoever is
    working on it. That is never the bot taking the step: a lead answering its clerk's
    question, told to stop everyone, would otherwise end its own turn mid-stop."""
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None
    run = uuid.uuid4()
    await service.create_project(main, run_id=run, step=1, name="Shop")
    lead, _, _ = await service.create_project_agent(
        main, run_id=run, step=2, project="Shop", name="Manager", label="", role="Run it"
    )
    clerk, _, _ = await service.create_project_agent(
        main, run_id=run, step=3, project="Shop", name="Clerk", label="", role="Sell"
    )
    await service.assign_role(main, agent="Manager", role="lead")
    await service.assign_role(main, agent="Clerk", role="member")
    await GroupService(uow_factory).message_bot(
        clerk, "Manager", "Which price?", run_id=uuid.uuid4(), step=1, hops=1
    )
    answering = uuid.uuid4()
    async with uow_factory.transaction() as uow:
        (ask,) = await uow.requests.open_for(lead.id)
        await uow.session.execute(
            text("UPDATE bot_requests SET run_id = :r WHERE id = :i"), {"r": answering, "i": ask.id}
        )
        await uow.session.execute(
            text("UPDATE bots SET last_run_id = :r WHERE id = :i"), {"r": answering, "i": lead.id}
        )
    async with uow_factory() as uow:
        lead = await uow.bots.get(lead.id)
    assert lead is not None

    stopped = await service.stop_agents(lead, who="everyone")

    assert [s.name for s in stopped] == ["Clerk"]
    async with uow_factory() as uow:
        manager = await uow.bots.get(lead.id)
        assert await uow.requests.open_for(lead.id) == [], "the clerk's ask is cancelled"
    assert manager is not None and not manager.stop_requested, "the lead goes on"


async def test_an_agent_working_on_a_cancelled_ask_is_reported_as_stopped(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None
    run = uuid.uuid4()
    await service.create_project(main, run_id=run, step=1, name="Ads")
    await service.create_project(main, run_id=run, step=2, name="Site")
    buyer, _, _ = await service.create_project_agent(
        main, run_id=run, step=3, project="Ads", name="Buyer", label="", role="Buy"
    )
    dev, _, _ = await service.create_project_agent(
        main, run_id=run, step=4, project="Site", name="Dev", label="", role="Build"
    )
    await GroupService(uow_factory).message_bot(
        main, "Dev", "Add the banner", run_id=uuid.uuid4(), step=1, hops=1
    )
    async with uow_factory.transaction() as uow:
        (ask,) = await uow.requests.open_for(dev.id)
        busy = uuid.uuid4()
        await uow.session.execute(
            text("UPDATE bot_requests SET from_bot_id = :b, run_id = :r WHERE id = :i"),
            {"b": buyer.id, "r": busy, "i": ask.id},
        )
        await uow.session.execute(
            text("UPDATE bots SET last_run_id = :r WHERE id = :i"), {"r": busy, "i": dev.id}
        )

    stopped = await service.stop_agents(main, who="Buyer")

    assert {s.name for s in stopped} == {"Buyer", "Dev"}, "nobody stopped without a word"
    assert next(s for s in stopped if s.name == "Dev").was_working


async def test_a_short_or_shared_name_is_refused_not_guessed(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None
    run = uuid.uuid4()
    await service.create_project(main, run_id=run, step=1, name="Research")
    await service.create_project_agent(
        main, run_id=run, step=2, project="Research", name="Reader", label="", role="Read"
    )
    await service.create_project_agent(
        main, run_id=run, step=3, project="Research", name="Readout", label="", role="Summarise"
    )
    await service.create_project(main, run_id=run, step=4, name="Writer")
    await service.create_project_agent(
        main, run_id=run, step=5, project="Writer", name="Writer", label="", role="Write"
    )

    # Too short to mean one agent; and a beginning two names share.
    with pytest.raises(ProjectRefusedError, match="no agent or project called 're'"):
        await service.stop_agents(main, who="re")
    with pytest.raises(ProjectRefusedError, match="could be any of"):
        await service.stop_agents(main, who="rea")
    # A unique beginning, and a whole name, still work.
    assert [s.name for s in await service.stop_agents(main, who="reado")] == ["Readout"]
    # A project and an agent of one name: said which, not guessed.
    with pytest.raises(ProjectRefusedError, match="both a project and an agent"):
        await service.stop_agents(main, who="Writer")
    assert [s.name for s in await service.stop_agents(main, who="project Writer")] == ["Writer"]
    assert {s.name for s in await service.stop_agents(main, who="Research")} == {
        "Reader",
        "Readout",
    }


# --- the turn ---------------------------------------------------------------------------


async def _invoke(node: _Node) -> dict[str, Any]:
    graph = get_graph("bot_agent@1")().compile()
    result = await graph.ainvoke(
        {"input": {"bot_id": str(node.org.bots.bot.id)}},
        config={"recursion_limit": 60},
        context=node,
    )
    return dict(result.get("output", {}))


async def test_stop_bot_stops_them_and_the_bot_is_told_who_was_working() -> None:
    class Stopping(FakeBots):
        def __init__(self, bot: _Bot) -> None:
            super().__init__(bot)
            self.asked: list[str] = []

        async def stop_agents(self, bot: Any, *, who: str) -> list[Stopped]:
            self.asked.append(who)
            return [Stopped("Writer", True, 2, 1), Stopped("Editor", False, 0, 0)]

    bots = Stopping(_Bot(id=uuid.uuid4()))
    step = {"thought": "They said stop everything", "action": "stop_bot", "bot": "everyone"}
    model = ScriptedModel([step, DONE])
    await _invoke(_Node(_Ctx(), FakePageGateway(), model, _Org(bots)))

    assert bots.asked == ["everyone"]
    told = model.prompts[1]
    assert "stopped 2 agent(s): Writer, Editor" in told
    assert "Writer was working" in told and "cancelled 1 open ask(s)" in told
    shown = [
        m for m in bots.said("activity") if m.payload.get("action", {}).get("type") == "stop_bot"
    ]
    assert shown and shown[0].payload["ok"] is True
