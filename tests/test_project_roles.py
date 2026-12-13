"""Projects run like a company's (`domain.roles`, migration 068): roles, what each may do,
and the task board — who may move which task, and who hears of it."""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest
import pytest_asyncio

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.domain.roles import DEFAULTS, clean, granted, may
from runtime.org.bots import BotService, ProjectRefusedError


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


def test_a_project_changes_what_a_role_may_do_and_keeps_only_the_changes() -> None:
    assert granted("lead") == DEFAULTS["lead"]
    assert "assign_tasks" not in granted("member")
    changes = {"member": {"create_tasks": False, "assign_tasks": True, "nonsense": True}}
    assert granted("member", changes) == {"assign_tasks"}
    # Stored: only what differs from the defaults, for known roles and permissions.
    assert clean({**changes, "boss": {"x": True}, "lead": {"hire_agents": True}}) == {
        "member": {"create_tasks": False, "assign_tasks": True}
    }


async def _team(api: httpx.AsyncClient, uow_factory: Any) -> tuple[Any, dict[str, Any]]:
    """A project with a lead, two members and a reviewer, made by the main agent."""
    main_id = uuid.UUID((await api.get("/v1/main")).json()["id"])
    service = BotService(uow_factory)
    async with uow_factory() as uow:
        main = await uow.bots.get(main_id)
    assert main is not None
    run = uuid.uuid4()
    await service.create_project(main, run_id=run, step=1, name="Launch")
    rows: dict[str, Any] = {}
    for i, (name, role) in enumerate(
        [("Pat", "lead"), ("Mo", "member"), ("Ann", "member"), ("Rev", "reviewer")]
    ):
        rows[name], _, _ = await service.create_project_agent(
            main,
            run_id=run,
            step=10 + i,
            project="Launch",
            name=name,
            label=role,
            role="work",
            project_role=role,
        )
    return service, {"main": main, **rows}


async def test_roles_decide_who_runs_a_project_and_its_task_board(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    service, a = await _team(api, uow_factory)
    run = uuid.uuid4()
    assert [a[n].role for n in ("Pat", "Mo", "Rev")] == ["lead", "member", "reviewer"]

    # The lead hands out work: the owner is told, as a message that wakes them.
    made = await service.create_task(
        a["Pat"], run_id=run, step=1, project=None, title="Draft the post", owner="Mo"
    )
    assert made.task.number == 1 and made.task.owner_bot_id == a["Mo"].id
    assert [to.name for to, *_ in made.notices] == ["Mo"]
    assert "update_task" in made.notices[0][1]

    # Review is a stage of a task, not a task of its own.
    with pytest.raises(ProjectRefusedError, match="review is a stage"):
        await service.create_task(
            a["Pat"], run_id=run, step=9, project=None, title="Review the draft", owner="Rev"
        )

    # A member may add a task for itself, but not hand one to someone else.
    mine = await service.create_task(
        a["Ann"], run_id=run, step=2, project=None, title="Pick images", owner="me"
    )
    assert mine.task.owner_bot_id == a["Ann"].id and mine.notices == []
    with pytest.raises(ProjectRefusedError, match="member you may not give a task"):
        await service.create_task(a["Ann"], run_id=run, step=3, project=None, title="x", owner="Mo")
    # Nor move someone else's task, nor mark its own done while there is a reviewer.
    with pytest.raises(ProjectRefusedError, match="not your task"):
        await service.update_task(a["Ann"], project=None, number=1, status="doing")
    await service.update_task(a["Mo"], project=None, number=1, status="doing")
    with pytest.raises(ProjectRefusedError, match="send it to review"):
        await service.update_task(a["Mo"], project=None, number=1, status="done")

    # Sent to review: the reviewer hears of it, and passes it; the owner hears that.
    sent = await service.update_task(
        a["Mo"], project=None, number=1, status="review", notes="Draft in /post.md"
    )
    assert [to.name for to, *_ in sent.notices] == ["Rev"]
    passed = await service.update_task(a["Rev"], project=None, number=1, status="done")
    assert passed.task.status == "done" and passed.task.done_at is not None
    assert [to.name for to, *_ in passed.notices] == ["Mo"]
    # Passing is news, not work: it does not wake the owner for a turn.
    assert passed.notices[0][2] is False and sent.notices[0][2] is True
    assert "Mo: Draft in /post.md" in passed.task.notes
    # Finished work stays finished: it is not cancelled away.
    with pytest.raises(ProjectRefusedError, match="its work happened"):
        await service.update_task(a["Pat"], project=None, number=1, status="cancelled")
    # A second pass of the same work — a late notice — changes nothing.
    with pytest.raises(ProjectRefusedError, match="already done"):
        await service.update_task(a["Rev"], project=None, number=1, status="done", notes="ok")

    # The same work twice is refused while the first is open, and it is named.
    with pytest.raises(ProjectRefusedError, match=r"that is task #2 already"):
        await service.create_task(
            a["Pat"], run_id=run, step=4, project=None, title="pick images!", owner="Ann"
        )
    # Dropped work is cancelled, not done: by the lead or whoever added it — not a member
    # on someone else's — and the owner hears, without a turn.
    extra = await service.create_task(
        a["Pat"], run_id=run, step=5, project=None, title="Write a teaser", owner="Mo"
    )
    with pytest.raises(ProjectRefusedError, match="only the project's lead"):
        await service.update_task(a["Ann"], project=None, number=3, status="cancelled")
    dropped = await service.update_task(
        a["Pat"], project=None, number=extra.task.number, status="cancelled", notes="Not needed"
    )
    assert dropped.task.status == "cancelled" and dropped.task.done_at is not None
    assert [(to.name, wake) for to, _, wake in dropped.notices] == [("Mo", False)]

    # Blocked: the lead hears of it, and the person is notified.
    blocked = await service.update_task(
        a["Ann"], project=None, number=2, status="blocked", notes="No image rights"
    )
    assert [to.name for to, *_ in blocked.notices] == ["Pat"] and "blocked" in blocked.alert

    # Roles: a member cannot hand them out; a new lead replaces the old.
    with pytest.raises(ProjectRefusedError, match="give the project's agents their roles"):
        await service.assign_role(a["Mo"], agent="Ann", role="lead")
    ann, _ = await service.assign_role(a["Pat"], agent="Ann", role="lead")
    async with uow_factory() as uow:
        pat = await uow.bots.get(a["Pat"].id)
    assert ann.role == "lead" and pat is not None and pat.role == "member"

    # A lead edits its project; a member, its project's agents' briefs, not.
    async with uow_factory() as uow:
        mo = await uow.bots.get(a["Mo"].id)
    assert mo is not None
    assert await service.may_edit(ann, mo) and not await service.may_edit(mo, ann)
    project, changed = await service.update_project(ann, name="", instructions="Ship Friday")
    assert changed == ["instructions"] and project.instructions == "Ship Friday"
    with pytest.raises(ProjectRefusedError, match="only a main agent"):
        await service.update_project(ann, name="", new_name="Other")

    # A departing agent's work is handed over: its files go to the lead's drive — under
    # its own folder where the lead already has a file at that path.
    from runtime.domain.files import Editor, team_of
    from runtime.org.files import TeamDrive

    drive = TeamDrive(uow_factory)
    person = Editor("person", None, "you", None)
    await drive.create(team_of(a["Rev"]), "/notes.md", "Rev's checklist", editor=person)
    await drive.create(team_of(a["Rev"]), "/review/log.md", "passed #1", editor=person)
    await drive.create(team_of(ann), "/notes.md", "Ann's own", editor=person)
    gone, heir = await service.delete_agent(ann, agent="Rev")
    assert gone == a["Rev"].id and heir == "Ann"

    async def text(path: str) -> str | None:
        found = await drive.find(team_of(ann), path)
        return None if found is None else found.content

    assert await text("/review/log.md") == "passed #1" and await text("/notes.md") == "Ann's own"
    assert await text("/from-rev/notes.md") == "Rev's checklist"

    # Every agent sees its role, what it may do, and the board.
    told = await service.project_context(mo)
    assert "Your role here: MEMBER" in told and "Pat — member" in told
    assert "#2 [blocked] Pick images — Ann" in told and "#1 [done] Draft the post —" not in told
    assert "(1 open, 2 closed)" in told
    assert "Recently closed" in told and "#3 [cancelled] Write a teaser" in told
    assert "Hand out work as tasks" not in told
    assert "Hand out work as tasks" in await service.project_context(ann)


async def test_a_project_s_permissions_and_board_through_the_api(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    _, a = await _team(api, uow_factory)
    pid = str(a["Pat"].project_id)
    view = (await api.get(f"/v1/projects/{pid}")).json()
    assert {b["name"]: b["role"] for b in view["bots"]}["Rev"] == "reviewer"
    assert "assign_tasks" not in view["permissions"]["member"]

    # The person gives members a permission: from then on, a member may hand out work.
    patched = await api.patch(
        f"/v1/projects/{pid}", json={"permissions": {"member": {"assign_tasks": True}}}
    )
    assert "assign_tasks" in patched.json()["permissions"]["member"]
    async with uow_factory() as uow:
        project = await uow.projects.get(uuid.UUID(pid))
    assert project is not None
    assert may(a["Mo"], "assign_tasks", project.id, project.permissions)

    made = await api.post(
        f"/v1/projects/{pid}/tasks", json={"title": "Plan", "owner_bot_id": str(a["Mo"].id)}
    )
    assert made.status_code == 201 and made.json()["owner_name"] == "Mo"
    moved = await api.patch(
        f"/v1/projects/{pid}/tasks/1", json={"status": "blocked", "note": "Waiting on legal"}
    )
    assert moved.json()["status"] == "blocked" and moved.json()["notes"] == "you: Waiting on legal"
    board = (await api.get(f"/v1/projects/{pid}/tasks")).json()["tasks"]
    assert [t["number"] for t in board] == [1]

    role = await api.patch(f"/v1/bots/{a['Mo'].id}", json={"role": "reviewer"})
    assert role.json()["role"] == "reviewer"


async def test_a_new_hire_joins_the_project_s_team_chat(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    service, a = await _team(api, uow_factory)
    pid = str(a["Pat"].project_id)
    team = [str(a[n].id) for n in ("Pat", "Mo", "Ann", "Rev")]
    group = (await api.post("/v1/groups", json={"name": "Floor", "members": team})).json()
    await api.patch(f"/v1/projects/{pid}", json={"add_groups": [group["id"]]})
    dana, _, _ = await service.create_project_agent(
        a["Pat"],
        run_id=uuid.uuid4(),
        step=1,
        project=None,
        name="Dana",
        label="Onboarding",
        role="Onboard accounts",
    )
    async with uow_factory() as uow:
        members = [m for m, *_ in await uow.groups.members(uuid.UUID(group["id"]))]
    assert dana.id in members and len(members) == 5
