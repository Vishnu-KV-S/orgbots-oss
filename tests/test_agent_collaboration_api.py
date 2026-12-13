"""Long-running projects and the person's view of agents working together
(docs/plans/agent-collaboration.md §4.7-§4.9, §7, §10): task follow-ups, the Inbox, the
Agents view, settings, check-ins, resume, budgets and retention."""

from __future__ import annotations

import datetime as dt
import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest_asyncio
from sqlalchemy import text

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.persistence.repositories.bots import BotRow
from runtime.runtime.run_service import RunService
from runtime.runtime.task_watch import TaskWatcher
from tests.test_agent_collaboration import World, _ask, _peer_turn, _request, world

__all__ = ["world"]

NOW = dt.datetime(2026, 6, 1, 12, 0, tzinfo=dt.UTC)


@pytest_asyncio.fixture
async def api(world: World, settings: Any) -> AsyncIterator[httpx.AsyncClient]:
    app = create_app(settings)
    app.state.settings, app.state.uow = settings, world.uow
    app.state.service = RunService(world.uow, settings=settings)
    app.state.bots = world.manager
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://t",
        headers={ORG_HEADER: str(world.organization_id)},
    ) as http:
        yield http


async def _team(world: World, owners: int = 1) -> tuple[uuid.UUID, BotRow, list[BotRow]]:
    project = await world.project()
    lead = await world.bot("Lead", project=project)
    async with world.uow.transaction() as uow:
        await uow.bots.set_role(lead.id, "lead")
    lead = await world.manager.get(lead.id)
    team = [await world.bot(f"Agent{i}", project=project) for i in range(owners)]
    return project, lead, team


async def _task(
    world: World,
    project: uuid.UUID,
    owner: BotRow | None,
    title: str,
    *,
    due: dt.datetime | None = None,
    touched: dt.datetime | None = None,
    status: str = "doing",
) -> Any:
    async with world.uow.transaction() as uow:
        task = await uow.projects.add_task(
            uuid.uuid4(),
            project,
            title=title,
            detail="",
            owner_bot_id=owner.id if owner else None,
            created_by="you",
            due_at=due,
        )
        await uow.session.execute(
            text(
                "UPDATE bot_project_tasks SET status = :s, last_activity_at = :t, "
                "updated_at = :t WHERE id = :id"
            ),
            {"s": status, "t": touched or NOW, "id": task.id},
        )
        return await uow.projects.task(task.id)


async def _said_to(world: World, bot_id: uuid.UUID) -> list[str]:
    return await world.chat(bot_id)


# --- 9.5 tasks ---------------------------------------------------------------------------------


async def test_an_overdue_task_climbs_the_ladder_once_each(world: World) -> None:
    project, lead, (owner,) = await _team(world)
    async with world.uow.transaction() as uow:
        await uow.projects.set_settings(project, {"escalate_after_minutes": 60})
    task = await _task(world, project, owner, "Launch post", due=NOW - dt.timedelta(hours=1))
    watcher = TaskWatcher(world.uow)

    first = await watcher.tick(NOW)
    assert first.nudged == ["Agent0"] and first.escalated == []
    again = await watcher.tick(NOW + dt.timedelta(minutes=5))
    assert again.nudged == [] and again.escalated == [], "each rung once"
    assert "Reminder" in (await _said_to(world, owner.id))[-1]

    up = await watcher.tick(NOW + dt.timedelta(minutes=61))
    assert up.escalated == [f'#{task.number} "Launch post"']
    assert "did not move them" in (await _said_to(world, lead.id))[-1]

    person = await watcher.tick(NOW + dt.timedelta(minutes=122))
    assert person.to_person == [f'#{task.number} "Launch post"']
    async with world.uow() as uow:
        from runtime.org.inbox_items import items_for

        items = await items_for(
            uow, list(await uow.bots.in_project(project)), now=NOW + dt.timedelta(minutes=122)
        )
    assert [i.kind for i in items] == ["overdue"]


async def test_forty_stale_tasks_are_one_message_and_few_escalations(world: World) -> None:
    """L5: batched — one message per owner per tick, at most max_escalations_per_hour."""
    project, lead, (owner,) = await _team(world)
    old = NOW - dt.timedelta(days=3)
    for i in range(40):
        await _task(world, project, owner, f"Task {i}", touched=old)
    watcher = TaskWatcher(world.uow)
    first = await watcher.tick(NOW)
    assert first.nudged == ["Agent0"]
    reminders = [m for m in await _said_to(world, owner.id) if m.startswith("Reminder")]
    assert len(reminders) == 1 and reminders[0].count("\n- ") == 40
    later = await watcher.tick(NOW + dt.timedelta(hours=3))
    assert len(later.escalated) == 5
    assert len([m for m in await _said_to(world, lead.id) if "did not move" in m]) == 1


async def test_a_deleted_owners_task_goes_back_to_todo_and_the_lead_is_told(world: World) -> None:
    project, lead, (owner,) = await _team(world)
    task = await _task(world, project, owner, "Copy")
    await world.manager.delete(owner.id, with_helpers=False)
    out = await TaskWatcher(world.uow).tick(NOW)
    assert out.reassigned == [f'#{task.number} "Copy"']
    async with world.uow() as uow:
        after = await uow.projects.task(task.id)
    assert after is not None and after.status == "todo" and after.owner_bot_id is None
    assert "lost its owner" in (await _said_to(world, lead.id))[-1]


async def test_a_persons_task_change_tells_the_owner_without_superseding_it(
    world: World, api: httpx.AsyncClient
) -> None:
    """E2: the owner is working; the person moves its task. The owner's turn goes on,
    and the notice waits for it as a queued message."""
    project, _lead, (owner,) = await _team(world)
    task = await _task(world, project, owner, "Landing page")
    working = await world.manager.send(owner.id, "Work on the landing page")
    turn = (await world.manager.get(owner.id)).turn
    r = await api.patch(
        f"/v1/projects/{project}/tasks/{task.number}",
        json={"status": "review", "note": "Looks done"},
    )
    assert r.status_code == 200
    row = await world.manager.get(owner.id)
    assert row.turn == turn and row.last_run_id == working.run_id, "not superseded"
    told = (await _said_to(world, owner.id))[-1]
    assert "moved it to review" in told and "Looks done" in told
    (waiting,) = [w for w in await world.wakes(owner.id) if w.kind == "person"]
    assert waiting.request_id is not None


async def test_cancelling_a_task_stops_the_owner_working_on_it(
    world: World, api: httpx.AsyncClient
) -> None:
    """E4."""
    project, lead, (owner,) = await _team(world)
    task = await _task(world, project, owner, "Old plan")
    await world.groups.message_bot(
        lead,
        owner.name,
        "Do the old plan",
        run_id=uuid.uuid4(),
        step=1,
        hops=0,
        task_id=task.id,
        handoff=True,
    )
    (wake,) = await world.wakes(owner.id)
    await world.manager.start_wake(wake)
    r = await api.patch(f"/v1/projects/{project}/tasks/{task.number}", json={"status": "cancelled"})
    assert r.status_code == 200
    assert (await world.manager.get(owner.id)).stop_requested
    async with world.uow() as uow:
        found = await uow.requests.listing(world.organization_id, project_id=project)
    (handoff,) = [r for r in found if r.kind == "handoff"]
    assert handoff.state == "cancelled"


async def test_a_review_loop_blocks_the_task_after_max_rounds(world: World) -> None:
    """E1: a review that bounces past max_review_rounds blocks the task for the person."""
    project, lead, (owner,) = await _team(world)
    async with world.uow.transaction() as uow:
        await uow.projects.set_settings(project, {"max_review_rounds": 2})
    task = await _task(world, project, owner, "Post", status="review")
    for round_ in range(3):
        change = await world.service.update_task(
            lead, project=None, number=task.number, status="doing", notes=f"fix {round_}"
        )
        if change.task.status == "blocked":
            break
        await world.service.update_task(owner, project=None, number=task.number, status="review")
    assert change.task.status == "blocked" and change.task.block_reason == "review loop"
    assert change.task.review_rounds == 3 and "review loop" in change.alert


# --- 4.8 check-ins, routines, calendar ---------------------------------------------------------


async def test_check_ins_can_be_listed_and_cancelled(world: World, api: httpx.AsyncClient) -> None:
    bot = await world.bot("Watcher")
    check = await world.groups.check_back(
        bot, run_id=uuid.uuid4(), step=1, minutes=30, task="look", count=1
    )
    listed = (await api.get(f"/v1/bots/{bot.id}/checks")).json()["checks"]
    assert [c["id"] for c in listed] == [str(check.id)] and listed[0]["task"] == "look"
    assert (await api.delete(f"/v1/bots/{bot.id}/checks/{check.id}")).status_code == 200
    assert (await api.get(f"/v1/bots/{bot.id}/checks")).json()["checks"] == []
    assert (await api.delete(f"/v1/bots/{bot.id}/checks/{check.id}")).status_code == 404


async def test_a_routine_firing_records_how_its_turn_ended(world: World) -> None:
    """C5."""
    bot = await world.bot("Reporter")
    sent = await world.manager.send(bot.id, "Weekly report")
    routine_id, fire_id = uuid.uuid4(), uuid.uuid4()
    async with world.uow.transaction() as uow:
        await uow.routines.create(
            routine_id,
            organization_id=world.organization_id,
            bot_id=bot.id,
            name="Weekly",
            instruction="Report",
            kind="schedule",
            cron="0 9 * * 1",
            timezone="UTC",
            source=None,
            match={},
            token=None,
            inputs="",
            output="",
            approval="default",
            when_missing="",
            active=True,
            created_by_kind="person",
            created_by_bot_id=None,
            next_fire_at=None,
        )
        await uow.routines.add_run(
            fire_id, routine_id=routine_id, bot_id=bot.id, trigger="schedule"
        )
        await uow.routines.finish_run(fire_id, status="started", run_id=sent.run_id)
        await uow.session.execute(
            text("UPDATE bot_run_links SET source = 'routine' WHERE run_id = :r"),
            {"r": sent.run_id},
        )
    await world.service.run_ended(sent.run_id, "unavailable")
    async with world.uow() as uow:
        fired = await uow.routines.get_run(fire_id)
    assert fired is not None and fired.status == "started" and fired.outcome == "failed"


async def test_a_late_calendar_start_is_reported_missed(world: World) -> None:
    """D9: an agent's event start found 2 hours late is not run, but said and listed."""
    from runtime.runtime.calendar import CalendarAlerts

    bot = await world.bot("Assistant")
    start = NOW - dt.timedelta(hours=2)
    async with world.uow.transaction() as uow:
        await uow.session.execute(
            text(
                "INSERT INTO bot_events (id, organization_id, title, starts_at, ends_at, timezone, "
                "attendees) VALUES (:id, :org, 'Weekly report', :s, :e, 'UTC', CAST(:a AS jsonb))"
            ),
            {
                "id": uuid.uuid4(),
                "org": world.organization_id,
                "s": start,
                "e": start + dt.timedelta(minutes=30),
                "a": f'[{{"kind": "agent", "id": "{bot.id}", "name": "Assistant"}}]',
            },
        )
    out = await CalendarAlerts(world.uow).tick(NOW)
    assert out.missed == 1 and out.woken == 0
    assert (await world.chat(bot.id))[-1].startswith("I missed “Weekly report”")
    assert (await world.manager.get(bot.id)).needs_attention
    again = await CalendarAlerts(world.uow).tick(NOW + dt.timedelta(minutes=1))
    assert again.missed == 0


# --- 4.9 resume ----------------------------------------------------------------------------------


async def test_continue_resumes_in_the_conversation_the_turn_stopped_in(
    world: World, api: httpx.AsyncClient
) -> None:
    """F1."""
    bot = await world.bot("Writer")
    first = await world.manager.send(bot.id, "Write the long report")
    stop = await world.service.record(
        bot.id,
        run_id=first.run_id,
        step=24,
        kind="budget",
        role="bot",
        content="I've used this turn's step budget.",
        payload={"resume": {"kind": "budget", "run_id": str(first.run_id)}},
    )
    async with world.uow.transaction() as uow:
        old_chat = await uow.bots.current_chat(bot.id)
        await uow.bots.new_conversation(bot.id)
    r = await api.post(f"/v1/bots/{bot.id}/resume", json={"message_id": str(stop)})
    assert r.status_code == 202 and r.json()["admitted"]
    async with world.uow() as uow:
        link = await uow.bots.run_link(uuid.UUID(r.json()["run_id"]))
    assert link is not None and link.conversation_id == old_chat
    assert (await world.chat(bot.id, old_chat))[-1] == "Continue where you left off."
    assert (
        await api.post(f"/v1/bots/{bot.id}/resume", json={"message_id": str(stop)})
    ).status_code == 404


# --- 10 long-running ------------------------------------------------------------------------------


async def _spend(world: World, bot: BotRow, run_id: Any, cents: int) -> None:
    async with world.uow.transaction() as uow:
        actors = await uow.usage.actor_ids_by_name(world.organization_id, [bot.actor_name])
        await uow.budget.record_usage(
            organization_id=world.organization_id,
            run_id=run_id,
            root_run_id=run_id,
            pool_id=None,
            reservation_id=None,
            kind="model",
            work_class=None,
            call_site=None,
            provider="x",
            model="y",
            input_tokens=1,
            output_tokens=1,
            cost_cents=cents,
            actor_id=actors[bot.actor_name],
        )


async def test_a_budget_warns_at_80_and_holds_agent_turns_at_100(world: World) -> None:
    """L7: agent-started turns are held over budget; the person's own messages run."""
    from runtime.org.collab import spend_of

    project, _lead, (agent,) = await _team(world)
    async with world.uow.transaction() as uow:
        await uow.projects.set_settings(project, {"budget_daily_cents": 100})
    sent = await world.manager.send(agent.id, "Go")
    await _spend(world, agent, sent.run_id, 85)
    async with world.uow() as uow:
        spent = await spend_of(uow, agent)
    assert spent.warn and not spent.held
    await _spend(world, agent, sent.run_id, 20)
    async with world.uow() as uow:
        assert (await spend_of(uow, agent)).held
    from tests.test_agent_collaboration import _finish

    await _finish(world, sent.run_id)
    assert await world.manager.busy(agent) == "over its budget"
    assert await world.manager.busy(agent, person=True) is None


async def test_retention_removes_only_finished_old_rows(world: World) -> None:
    """L9."""
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    await world.bot("Writer", project=project)
    finished = await _ask(world, chief, "Writer", "Old and done")
    still_open = await _ask(world, chief, "Writer", "Old and open")
    from runtime.org.requests import RequestService

    await RequestService(world.uow).drop(finished.id, "busy")
    async with world.uow.transaction() as uow:
        await uow.session.execute(
            text("UPDATE bot_requests SET updated_at = now() - interval '200 days'")
        )
        await uow.session.execute(
            text("UPDATE bot_wakes SET created_at = now() - interval '200 days'")
        )
    gone = await TaskWatcher(world.uow).prune(dt.datetime.now(dt.UTC))
    assert gone >= 1
    assert await _request(world, finished.id) is None
    assert (await _request(world, still_open.id)) is not None
    assert [w.id for w in await world.wakes(still_open.to_bot_id)], "a queued wake is kept"


async def test_an_owned_handoff_left_alone_is_followed_up(world: World) -> None:
    """L6."""
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    writer = await world.bot("Writer", project=project)
    await world.manager.send(chief.id, "start")
    request = await _ask(world, chief, "Writer", "Own the post", handoff=True)
    (wake,) = await world.wakes(writer.id)
    sent = await world.manager.start_wake(wake)
    await world.service.run_ended(sent.run_id, "replied")
    async with world.uow.transaction() as uow:
        await uow.session.execute(
            text("UPDATE bot_requests SET updated_at = now() - interval '3 days' WHERE id = :id"),
            {"id": request.id},
        )
    now = dt.datetime.now(dt.UTC)
    first = await TaskWatcher(world.uow).tick(now)
    assert first.nudged == ["Writer"]
    second = await TaskWatcher(world.uow).tick(now + dt.timedelta(hours=3))
    assert second.escalated and "has not finished it" in (await world.chat(chief.id))[-1]


# --- 9.6 the Inbox and the Agents view --------------------------------------------------


async def test_the_inbox_lists_and_resolves_each_kind(world: World, api: httpx.AsyncClient) -> None:
    _chief, writer, _asked, peer = await _peer_turn(world)
    pending = await world.service.park(
        writer.id,
        run_id=peer.run_id,
        step=2,
        action={"type": "click"},
        display={"type": "click"},
        reason="a purchase",
        thought="Buy it",
    )
    asker = await world.bot("Helper")
    question = await world.manager.send(asker.id, "Draft it")
    await world.service.record(
        asker.id,
        run_id=question.run_id,
        step=1,
        kind="reply",
        role="bot",
        content="Which tone?",
        payload={"kind": "ask_user"},
    )
    items = (await api.get("/v1/inbox")).json()["items"]
    kinds = {i["kind"]: i for i in items}
    assert kinds["approval"]["title"] == "Writer (working for Chief) needs approval"
    assert kinds["question"]["detail"] == "Which tone?"

    done = await api.post(f"/v1/inbox/approval:{pending}/act", json={"action": "approve"})
    assert done.status_code == 200
    answered = await api.post(
        f"/v1/inbox/{kinds['question']['id']}/act", json={"action": "answer", "text": "Friendly"}
    )
    assert answered.status_code == 200
    left = {i["kind"] for i in (await api.get("/v1/inbox")).json()["items"]}
    assert "approval" not in left and "question" not in left


async def test_a_dropped_request_is_in_the_inbox_and_can_be_retried(
    world: World, api: httpx.AsyncClient
) -> None:
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    await world.bot("Writer", project=project)
    copy = await world.bot("Copy", project=project)
    request = await _ask(world, chief, "Writer", "Write the post")
    from runtime.org.requests import RequestService

    await RequestService(world.uow).drop(request.id, "Writer was working for 6 hours")
    (item,) = [i for i in (await api.get("/v1/inbox")).json()["items"] if i["kind"] == "request"]
    assert item["actions"] == ["retry", "reassign", "dismiss"]
    moved = await api.post(
        f"/v1/inbox/{item['id']}/act", json={"action": "reassign", "to_bot_id": str(copy.id)}
    )
    assert moved.status_code == 200
    assert not [i for i in (await api.get("/v1/inbox")).json()["items"] if i["kind"] == "request"]
    listed = (await api.get("/v1/requests", params={"bot": str(copy.id)})).json()["requests"]
    assert [(r["to_name"], r["state"], r["summary"]) for r in listed] == [
        ("Copy", "queued", "Write the post")
    ]


async def test_the_agents_view_filters_and_acts(world: World, api: httpx.AsyncClient) -> None:
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    writer = await world.bot("Writer", project=project)
    first = await _ask(world, chief, "Writer", "One")
    second = await _ask(world, chief, "Writer", "Two")
    assert {
        r["summary"]
        for r in (await api.get("/v1/requests", params={"project": str(project)})).json()[
            "requests"
        ]
    } == {"One", "Two"}
    cancelled = await api.post(f"/v1/requests/{first.id}/cancel")
    assert cancelled.json()["state"] == "cancelled"
    open_only = (await api.get("/v1/requests", params={"state": "queued"})).json()["requests"]
    assert [r["id"] for r in open_only] == [str(second.id)]
    retried = await api.post(f"/v1/requests/{first.id}/retry")
    assert retried.json()["state"] == "queued" and retried.json()["attempts"] == 0
    assert (await api.post(f"/v1/requests/{second.id}/retry")).status_code == 409
    assert {w.request_id for w in await world.wakes(writer.id)} >= {first.id, second.id}


async def test_signins_for_one_site_are_one_item(world: World, api: httpx.AsyncClient) -> None:
    """L10."""
    from runtime.domain.vault import CredentialField

    bots = [await world.bot(n) for n in ("A", "B", "C")]
    for bot in bots:
        sent = await world.manager.send(bot.id, "Check orders")
        await world.service.request_credentials(
            await world.manager.get(bot.id),
            run_id=sent.run_id,
            step=1,
            host="shop.example.com",
            page_url="https://shop.example.com/login",
            purpose="sign_in",
            fields=[CredentialField(key="email", kind="email", label="Email")],
            ask={"email"},
            thought="Sign in",
            saved=[],
            retry=False,
            reason="",
        )
    items = [i for i in (await api.get("/v1/inbox")).json()["items"] if i["kind"] == "sign_in"]
    assert len(items) == 1
    assert items[0]["title"] == "Sign in to shop.example.com · 3 agents waiting"
    assert len(items[0]["bots"]) == 3


async def test_an_agent_near_its_daily_allowance_shows_and_can_be_raised(
    world: World, api: httpx.AsyncClient
) -> None:
    """L11."""
    project = await world.project()
    async with world.uow.transaction() as uow:
        await uow.projects.set_settings(project, {"daily_bot_messages": 5})
    lead = await world.bot("Lead", project=project)
    await world.bot("Writer", project=project)
    for i in range(4):
        await world.groups.message_bot(lead, "Writer", f"m{i}", run_id=uuid.uuid4(), step=1, hops=0)
    (item,) = [i for i in (await api.get("/v1/inbox")).json()["items"] if i["kind"] == "allowance"]
    assert item["title"] == "Lead has sent 4 of its 5 messages to other agents today"
    raised = await api.post(f"/v1/inbox/{item['id']}/act", json={"action": "raise_limit"})
    assert raised.json()["daily_bot_messages"] == 7


async def test_project_settings_patch_presets_and_refusals(
    world: World, api: httpx.AsyncClient
) -> None:
    project = await world.project()
    got = (await api.get(f"/v1/projects/{project}/settings")).json()
    assert got["settings"]["max_hops"] == 6 and got["source"]["max_hops"] == "default"
    bad = await api.patch(f"/v1/projects/{project}/settings", json={"settings": {"max_hop": 3}})
    assert bad.status_code == 422 and "max_hop" in bad.json()["detail"]
    far = await api.patch(f"/v1/projects/{project}/settings", json={"settings": {"max_hops": 99}})
    assert far.status_code == 422
    saved = await api.patch(
        f"/v1/projects/{project}/settings",
        json={"preset": "fast_team", "settings": {"max_review_rounds": 5}},
    )
    body = saved.json()
    assert body["settings"]["max_hops"] == 10 and body["settings"]["max_review_rounds"] == 5
    assert body["source"]["max_hops"] == "scope"
    assert (
        await api.put("/v1/admin/collab", json={"ceilings": {"max_hops": 8}})
    ).status_code == 200
    capped = (await api.get(f"/v1/projects/{project}/settings")).json()
    assert capped["settings"]["max_hops"] == 8 and capped["source"]["max_hops"] == "org"
    assert (await api.get("/v1/admin/policy")).json()["collab"]["ceilings"] == {"max_hops": 8}
    main = (await api.get("/v1/main")).json()
    assert (await api.patch("/v1/main/settings", json={"settings": {"digest": "evening"}})).json()[
        "settings"
    ]["digest"] == "evening"
    assert main["kind"] == "main"


async def test_the_project_timeline_is_one_feed(world: World, api: httpx.AsyncClient) -> None:
    project, lead, (owner,) = await _team(world)
    await _task(world, project, owner, "Landing page")
    await world.groups.message_bot(
        lead, owner.name, "Check copy", run_id=uuid.uuid4(), step=1, hops=0
    )
    events = (await api.get(f"/v1/projects/{project}/timeline")).json()["events"]
    assert {e["kind"] for e in events} == {"task", "request"}
    assert any("Lead → Agent0" in e["text"] for e in events)


async def test_an_outage_retry_starts_the_turn_again_where_it_stopped(world: World) -> None:
    """L2: the retry wake waits until due, then starts a turn in the same conversation
    carrying the attempt count."""
    from runtime.runtime.wakes import WakeRunner
    from tests.test_agent_collaboration import _finish

    bot = await world.bot("Writer")
    first = await world.manager.send(bot.id, "Draft it")
    said = await world.service.record(
        bot.id, run_id=first.run_id, step=3, kind="failed", role="system", content="paused"
    )
    await world.service.retry_later(bot.id, message_id=said, minutes=5, attempt=1)
    await _finish(world, first.run_id)
    assert (await WakeRunner(world.uow, world.manager).tick()).started == 0, "not due yet"
    async with world.uow.transaction() as uow:
        await uow.session.execute(text("UPDATE bot_wakes SET due_at = now() - interval '1 minute'"))
        chat = await uow.bots.current_chat(bot.id)
    assert (await WakeRunner(world.uow, world.manager).tick()).started == 1
    row = await world.manager.get(bot.id)
    async with world.uow() as uow:
        spec = await uow.runs.get_spec(row.last_run_id)  # type: ignore[arg-type]
        link = await uow.bots.run_link(row.last_run_id)  # type: ignore[arg-type]
    assert spec is not None and spec.spec["input"]["outage_attempt"] == 1
    assert link is not None and link.conversation_id == chat


async def test_each_bot_shows_one_live_status(world: World, api: httpx.AsyncClient) -> None:
    """§6.3: needs you > working for {asker} > working > queued > checks back > idle."""
    _chief, writer, _asked, _peer = await _peer_turn(world)
    await world.manager.send(writer.id, "Me next")
    watcher = await world.bot("Watcher")
    await world.groups.check_back(
        watcher, run_id=uuid.uuid4(), step=1, minutes=30, task="t", count=1
    )
    listed = {
        b["name"]: b for b in (await api.get("/v1/bots", params={"level": "all"})).json()["bots"]
    }
    assert listed["Writer"]["status"] == "working_for"
    assert listed["Writer"]["working_for"] == "Chief" and listed["Writer"]["queued"] == 1
    assert listed["Watcher"]["status"] == "checks_back" and listed["Watcher"]["next_check_at"]


async def test_raising_an_allowance_stops_at_the_organizations_limit(
    world: World, api: httpx.AsyncClient
) -> None:
    """Raising reports what applies, which the org's ceiling caps — not a number past it."""
    project = await world.project()
    async with world.uow.transaction() as uow:
        await uow.projects.set_settings(project, {"daily_bot_messages": 5})
        await uow.policies.save_collab(
            world.organization_id, {"ceilings": {"daily_bot_messages": 6}}
        )
    lead = await world.bot("Lead", project=project)
    await world.bot("Writer", project=project)
    for i in range(4):
        await world.groups.message_bot(lead, "Writer", f"m{i}", run_id=uuid.uuid4(), step=1, hops=0)
    (item,) = [i for i in (await api.get("/v1/inbox")).json()["items"] if i["kind"] == "allowance"]
    raised = await api.post(f"/v1/inbox/{item['id']}/act", json={"action": "raise_limit"})
    assert raised.json()["daily_bot_messages"] == 6
    again = await api.post(f"/v1/inbox/{item['id']}/act", json={"action": "raise_limit"})
    assert again.status_code == 409
