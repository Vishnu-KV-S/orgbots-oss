"""Deleting waits for the person (`DESTRUCTIVE_ACTIONS`): a card and a notification, and
then exactly the deletion they approved — whatever the bot's rules say."""

from __future__ import annotations

import uuid
from typing import Any

from runtime.graphs.registry import get_graph
from tests.test_bots import FakeBots, FakePageGateway, ScriptedModel, _Bot, _Ctx, _Node, _Org

DONE = {"thought": "Done", "action": "reply", "text": "Done."}


class MainBots(FakeBots):
    """A main agent's slice of `BotService`, recording what it deletes."""

    def __init__(self, bot: _Bot) -> None:
        super().__init__(bot)
        self.deleted: list[str] = []

    async def delete_project(self, bot: Any, *, name: str) -> Any:
        self.deleted.append(name)
        return type("P", (), {"id": uuid.uuid4(), "name": name})()


async def _invoke(node: _Node, **extra: Any) -> dict[str, Any]:
    graph = get_graph("bot_agent@1")().compile()
    result = await graph.ainvoke(
        {"input": {"bot_id": str(node.org.bots.bot.id), **extra}},
        config={"recursion_limit": 60},
        context=node,
    )
    return dict(result.get("output", {}))


async def test_deleting_a_project_waits_for_the_person_then_deletes_what_they_approved() -> None:
    bots = MainBots(_Bot(id=uuid.uuid4()))
    delete = {
        "thought": "They asked me to remove it",
        "action": "delete_project",
        "project": {"name": "Old launch"},
    }
    out = await _invoke(_Node(_Ctx(), FakePageGateway(), ScriptedModel([delete]), _Org(bots)))

    assert out["status"] == "awaiting_approval"
    assert bots.deleted == [], "nothing is deleted before the person says yes"
    ((pid, pending),) = bots.pendings.items()
    card = bots.said("approval")[-1]
    assert card.payload["action"]["type"] == "delete_project"
    assert card.payload["action"]["project"] == "Old launch"
    assert card.content == 'Delete the project "Old launch"?'

    pending.status = "allowed"
    await _invoke(
        _Node(_Ctx(), FakePageGateway(), ScriptedModel([DONE]), _Org(bots)),
        resume_pending_id=str(pid),
    )
    assert bots.deleted == ["Old launch"]


async def test_a_denied_deletion_is_not_done_and_the_bot_is_told() -> None:
    bots = MainBots(_Bot(id=uuid.uuid4()))
    delete = {"thought": "x", "action": "delete_project", "project": {"name": "Old"}}
    await _invoke(_Node(_Ctx(), FakePageGateway(), ScriptedModel([delete]), _Org(bots)))
    ((pid, pending),) = bots.pendings.items()

    pending.status = "denied"
    model = ScriptedModel([DONE])
    await _invoke(_Node(_Ctx(), FakePageGateway(), model, _Org(bots)), resume_pending_id=str(pid))
    assert bots.deleted == []
    assert "DENIED" in model.prompts[0]


async def test_deleting_an_agent_waits_for_the_person_too() -> None:
    class Deleting(MainBots):
        async def delete_agent(self, bot: Any, *, agent: str) -> tuple[uuid.UUID, str | None]:
            self.deleted.append(agent)
            return uuid.uuid4(), "Pat"

    bots = Deleting(_Bot(id=uuid.uuid4()))
    delete = {"thought": "Not needed", "action": "delete_bot", "bot": "Old sales agent"}
    out = await _invoke(_Node(_Ctx(), FakePageGateway(), ScriptedModel([delete]), _Org(bots)))
    assert out["status"] == "awaiting_approval" and bots.deleted == []
    ((pid, pending),) = bots.pendings.items()
    pending.status = "allowed"
    model = ScriptedModel([DONE])
    await _invoke(_Node(_Ctx(), FakePageGateway(), model, _Org(bots)), resume_pending_id=str(pid))
    assert bots.deleted == ["Old sales agent"]
    assert "its files are now in Pat's drive" in model.prompts[0]


async def test_moving_a_task_tells_whom_it_concerns_and_the_person_when_blocked() -> None:
    from types import SimpleNamespace

    from runtime.org.bots import TaskChange
    from tests.test_bots import NoGroups

    lead = SimpleNamespace(name="Pat")

    class Board(MainBots):
        async def update_task(self, bot: Any, **kw: Any) -> TaskChange:
            self.deleted.append(f"#{kw['number']} {kw['status']}")
            task = SimpleNamespace(
                id=uuid.uuid4(), number=kw["number"], title="Post", status="blocked"
            )
            project = SimpleNamespace(id=uuid.uuid4(), name="Launch")
            return TaskChange(
                task,
                project,
                [(lead, "Mo is blocked", True)],
                "Task is blocked",
                "task #2: blocked",
            )

    class Messages(NoGroups):
        def __init__(self) -> None:
            self.sent: list[tuple[str, str, int]] = []

        async def message_bot(
            self, sender, name, text, *, run_id, step, hops, handoff, wake=True, **_kw
        ):  # type: ignore[no-untyped-def]
            self.sent.append((name, text, step))

    bots = Board(_Bot(id=uuid.uuid4()))
    groups = Messages()
    move = {
        "thought": "Stuck",
        "action": "update_task",
        "ticket": {"number": 2, "status": "blocked", "notes": "No rights"},
    }
    await _invoke(
        _Node(_Ctx(), FakePageGateway(), ScriptedModel([move, DONE]), _Org(bots, groups=groups))
    )
    assert bots.deleted == ["#2 blocked"]
    assert [(n, t) for n, t, _ in groups.sent] == [("Pat", "Mo is blocked")]
    assert bots.notified and bots.notified[0][1] == "Task is blocked"


async def test_a_step_that_keeps_failing_the_same_way_is_stopped_not_repeated() -> None:
    from tests.test_bots import EmptyDrive

    class NoFiles(EmptyDrive):
        async def find(self, team: Any, path: str) -> None:
            return None

        async def listing(self, team: Any, folder: str = "/") -> list[Any]:
            return []

    bots = MainBots(_Bot(id=uuid.uuid4()))
    read = {"thought": "Read it", "action": "read_file", "path": "/sales/buyer-research.md"}
    model = ScriptedModel([read] * 8 + [DONE])
    out = await _invoke(_Node(_Ctx(), FakePageGateway(), model, _Org(bots, files=NoFiles())))

    # Two real tries, two refusals, then the turn ends with what is in the way.
    assert out["status"] == "stuck"
    assert "kept failing" in out["reply"] and "/sales/buyer-research.md" in out["reply"]
    assert "NOT RUN" in model.prompts[3]
    assert len(model.prompts) == 5, "it does not go on asking the model"
    assert bots.said("bot")[-1].content == out["reply"]


async def test_a_missing_file_a_teammate_has_says_whose_drive_it_is_in() -> None:
    from types import SimpleNamespace

    from runtime.graphs.bot_agent.files import _elsewhere

    me = SimpleNamespace(id=uuid.uuid4(), team_id=uuid.uuid4(), organization_id=uuid.uuid4())
    other = SimpleNamespace(
        id=uuid.uuid4(),
        team_id=uuid.uuid4(),
        organization_id=me.organization_id,
        parent_bot_id=None,
        name="Researcher",
    )

    class Bots:
        async def readable(self, bot: Any) -> list[Any]:
            return [other]

    class Files:
        async def listing(self, team: Any, folder: str = "/") -> list[Any]:
            return [SimpleNamespace(path="/research/buyer-research.md")]

    node = SimpleNamespace(org=SimpleNamespace(bots=Bots(), files=Files()))
    hint = await _elsewhere(node, me, "/northwind-virtual-set-sales/buyer-research.md")
    assert "read_file with bot = Researcher, path = /research/buyer-research.md" in hint


async def test_a_click_the_app_lost_track_of_is_looked_at_again_not_fatal() -> None:
    from runtime.domain.errors import EffectOrphaned

    class Restarted(FakePageGateway):
        async def execute(self, ctx, call):  # type: ignore[no-untyped-def]
            if call.tool == "browser.act@1" and call.args["action"]["type"] == "click":
                raise EffectOrphaned("browser.act@1: cannot determine whether the effect landed")
            return await super().execute(ctx, call)

    bots = MainBots(_Bot(id=uuid.uuid4()))
    go = {"thought": "Open", "action": "navigate", "url": "https://example.com"}
    click = {"thought": "Click", "action": "click", "element": 1}
    model = ScriptedModel([go, click, DONE])
    out = await _invoke(_Node(_Ctx(), Restarted(), model, _Org(bots)))
    assert out["status"] == "replied"
    assert "UNKNOWN: the app restarted" in model.prompts[2]


async def test_a_teammates_file_is_read_from_their_drive_when_it_is_not_in_ones_own() -> None:
    from types import SimpleNamespace

    from runtime.graphs.bot_agent.files import _from_teammate, _teammates_files

    project = uuid.uuid4()
    org = uuid.uuid4()

    def agent(name: str) -> Any:
        return SimpleNamespace(
            id=uuid.uuid4(),
            team_id=uuid.uuid4(),
            organization_id=org,
            project_id=project,
            parent_bot_id=None,
            name=name,
        )

    me, researcher, outsider = agent("Sales"), agent("Researcher"), agent("Other")
    outsider.project_id = uuid.uuid4()
    files = {researcher.team_id: ["/research/buyer-research.md"], outsider.team_id: ["/x.md"]}

    class Bots:
        async def readable(self, bot: Any) -> list[Any]:
            return [researcher, outsider]

    class Drive:
        async def listing(self, team: Any, folder: str = "/") -> list[Any]:
            return [SimpleNamespace(path=p) for p in files.get(team.team_id, [])]

        async def find(self, team: Any, path: str) -> Any:
            return SimpleNamespace(path=path) if path in files.get(team.team_id, []) else None

    node = SimpleNamespace(org=SimpleNamespace(bots=Bots(), files=Drive()))
    # By its name, under whatever folder the reader guessed.
    hit = await _from_teammate(node, me, "/northwind-virtual-set-sales/buyer-research.md")
    assert hit is not None and hit[0] is researcher
    assert hit[1].path == "/research/buyer-research.md"
    # Only the project's drives: another project's agent is not a teammate.
    assert await _from_teammate(node, me, "/x.md") is None
    listed = await _teammates_files(node, me)
    assert "Researcher: /research/buyer-research.md" in listed and "Other" not in listed


async def test_a_teammates_shared_file_is_edited_in_their_drive_not_copied() -> None:
    from types import SimpleNamespace

    from runtime.domain.bots import BotStep
    from runtime.graphs.bot_agent.files import file_step

    project, org = uuid.uuid4(), uuid.uuid4()

    def agent(name: str) -> Any:
        return SimpleNamespace(
            id=uuid.uuid4(),
            team_id=uuid.uuid4(),
            organization_id=org,
            project_id=project,
            parent_bot_id=None,
            name=name,
        )

    me, lead = agent("Priya"), agent("Maya")
    files = {lead.team_id: {"/sales/pipeline.md": "Brew & Bike: Outreach\n"}}
    edits: list[tuple[Any, str]] = []

    class Bots:
        async def readable(self, bot: Any) -> list[Any]:
            return [lead]

    class Drive:
        async def listing(self, team: Any, folder: str = "/") -> list[Any]:
            return [SimpleNamespace(path=p) for p in files.get(team.team_id, {})]

        async def find(self, team: Any, path: str) -> Any:
            text = files.get(team.team_id, {}).get(path)
            return None if text is None else SimpleNamespace(path=path, content=text)

        async def edit(self, team: Any, path: str, find: str, text: str, **_: Any) -> Any:
            mine = files[team.team_id]
            mine[path] = mine[path].replace(find, text)
            edits.append((team.team_id, path))
            f = SimpleNamespace(path=path, version=2, chars=len(mine[path]), id=uuid.uuid4())
            return SimpleNamespace(file=f, op="edit", previous_version=1)

    async def say(*_: Any) -> None:
        return None

    node = SimpleNamespace(
        org=SimpleNamespace(bots=Bots(), files=Drive()),
        ctx=SimpleNamespace(run_id=uuid.uuid4()),
    )
    step = BotStep(
        thought="Move the stage",
        action="edit_file",
        path="/sales/pipeline.md",
        find="Outreach",
        text="Negotiating",
    )
    line, _ = await file_step(node, me, step, n=1, files_read={}, say=say)
    assert edits == [(lead.team_id, "/sales/pipeline.md")]
    assert files[lead.team_id]["/sales/pipeline.md"] == "Brew & Bike: Negotiating\n"
    assert line.endswith("in Maya's drive")
