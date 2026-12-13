"""Agents working with agents (docs/plans/agent-collaboration.md): runs pinned to their
conversation, one thread per pair of agents, and every request between them a row
that cannot vanish.

These run the real `BotManager`, `BotService` and `GroupService` over Postgres. A run is
admitted but no worker executes it; what a run would write is written the way the graph
writes it — `BotService.record` with the run's id — which is exactly the path the fixes
are in.
"""

from __future__ import annotations

import uuid
from dataclasses import dataclass
from typing import Any

import pytest_asyncio

from runtime.org.bots import BotService
from runtime.org.groups import GroupService
from runtime.persistence.repositories.bots import BotRow
from runtime.runtime.bootstrap import Registrar
from runtime.runtime.bots import BotManager
from runtime.runtime.run_service import RunService


@dataclass
class World:
    uow: Any
    manager: BotManager
    service: BotService
    groups: GroupService
    organization_id: Any

    async def bot(
        self, name: str, *, kind: str = "bot", project: uuid.UUID | None = None
    ) -> BotRow:
        row = await self.manager.create(self.organization_id, name=name, kind=kind)
        if project is not None:
            async with self.uow.transaction() as uow:
                await uow.bots.set_project(row.id, project)
        return await self.manager.get(row.id)

    async def project(self, name: str = "Spring") -> uuid.UUID:
        project_id = uuid.uuid4()
        async with self.uow.transaction() as uow:
            await uow.projects.create(project_id, self.organization_id, name=name)
        return project_id

    async def chat(self, bot_id: uuid.UUID, conversation: uuid.UUID | None = None) -> list[str]:
        async with self.uow() as uow:
            where = conversation or await uow.bots.current_chat(bot_id)
            rows = await uow.bots.messages(bot_id, conversation_id=where)
        return [m.content for m in rows]

    async def wakes(self, bot_id: uuid.UUID) -> list[Any]:
        async with self.uow() as uow:
            return [w for w in await uow.groups.queued_wakes() if w.bot_id == bot_id]

    async def say_as_run(
        self, bot_id: uuid.UUID, run_id: Any, text: str, kind: str = "reply"
    ) -> None:
        await self.service.record(
            bot_id, run_id=run_id, step=1, kind=kind, role="bot", content=text
        )


@pytest_asyncio.fixture
async def world(uow_factory: Any, organization_id: Any, settings: Any) -> World:
    await Registrar(uow_factory).ensure_organization(organization_id, "collab")
    manager = BotManager(uow_factory, RunService(uow_factory, settings=settings))
    return World(
        uow=uow_factory,
        manager=manager,
        service=BotService(uow_factory),
        groups=GroupService(uow_factory),
        organization_id=organization_id,
    )


# --- 9.2 runs pinned to their conversation -------------------------------------------------


async def test_a_peer_turn_never_writes_into_the_persons_chat(world: World) -> None:
    """A1: you message Writer while it works for Chief; the rest of that turn, and its
    "switching" note, stay in Writer's thread with Chief."""
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    writer = await world.bot("Writer", project=project)
    await world.groups.message_bot(
        chief, "Writer", "Write the post", run_id=uuid.uuid4(), step=1, hops=1
    )
    (wake,) = await world.wakes(writer.id)
    peer_run = await world.manager.start_wake(wake)
    assert peer_run.admitted and peer_run.run_id is not None

    await world.manager.send(writer.id, "Use a friendly tone")
    await world.say_as_run(writer.id, peer_run.run_id, "Draft for Chief: ...")
    await world.service.record(
        writer.id,
        run_id=peer_run.run_id,
        step=2,
        kind="superseded",
        role="system",
        content="Switching to your newer instruction.",
    )

    assert await world.chat(writer.id) == ["Use a friendly tone"]
    async with world.uow() as uow:
        thread = await uow.bots.peer_conversation(writer.id, chief.id)
    assert await world.chat(writer.id, thread) == [
        "Write the post",
        "Draft for Chief: ...",
        "Switching to your newer instruction.",
    ]


async def test_the_switching_note_stays_in_the_chat_the_turn_started_in(world: World) -> None:
    """A4: a new chat opened mid-turn, and a message sent in it, leave the old turn's
    note in the old chat."""
    writer = await world.bot("Writer")
    first = await world.manager.send(writer.id, "Draft the launch post")
    async with world.uow.transaction() as uow:
        old_chat = await uow.bots.current_chat(writer.id)
        new_chat = await uow.bots.new_conversation(writer.id)
    await world.manager.send(writer.id, "Something else")
    await world.service.record(
        writer.id,
        run_id=first.run_id,
        step=3,
        kind="superseded",
        role="system",
        content="Switching to your newer instruction.",
    )
    assert await world.chat(writer.id, new_chat) == ["Something else"]
    assert await world.chat(writer.id, old_chat) == [
        "Draft the launch post",
        "Switching to your newer instruction.",
    ]


async def test_each_senders_turn_reads_only_its_own_thread(world: World) -> None:
    """A3: Chief's and Scout's messages to Writer are two threads; a turn for one never
    reads the other's."""
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    writer = await world.bot("Writer", project=project)
    scout = await world.bot("Scout", project=project)
    await world.groups.message_bot(
        chief, "Writer", "Chief asks for a post", run_id=uuid.uuid4(), step=1, hops=1
    )
    await world.groups.message_bot(
        scout, "Writer", "Scout asks for leads", run_id=uuid.uuid4(), step=1, hops=1
    )
    first, second = await world.wakes(writer.id)
    run_one = await world.manager.start_wake(first)
    pinned_one = await world.service.pin_run(writer.id, run_one.run_id, {})
    read_one = [m.content for m in await world.service.conversation(writer.id, pinned_one)]
    run_two = await world.manager.start_wake(second)
    pinned_two = await world.service.pin_run(writer.id, run_two.run_id, {})
    read_two = [m.content for m in await world.service.conversation(writer.id, pinned_two)]
    assert read_one == ["Chief asks for a post"]
    assert read_two == ["Scout asks for leads"]
    assert pinned_one != pinned_two


async def test_a_helpers_task_lands_in_its_thread_with_the_bot_that_asked(world: World) -> None:
    chief = await world.bot("Chief")
    helper = await world.bot("Helper")
    run_id = uuid.uuid4()
    pinned = await world.service.pin_run(
        helper.id, run_id, {"_delegation": {"objective": "x"}, "from_bot_id": str(chief.id)}
    )
    async with world.uow() as uow:
        thread = await uow.bots.peer_conversation(helper.id, chief.id)
    assert pinned == thread
    assert (
        await world.service.pin_run(helper.id, run_id, {"conversation_id": str(uuid.uuid4())})
        == thread
    ), "the first pin wins"


# --- 9.3 requests between agents -------------------------------------------------------------


async def _ask(world: World, sender: BotRow, name: str, text: str, **kw: Any) -> Any:
    await world.groups.message_bot(sender, name, text, run_id=uuid.uuid4(), step=1, hops=1, **kw)
    async with world.uow() as uow:
        (request,) = [
            r for r in await uow.requests.listing(world.organization_id) if r.summary == text
        ]
    return request


async def _request(world: World, request_id: uuid.UUID) -> Any:
    async with world.uow() as uow:
        return await uow.requests.get(request_id)


async def test_a_message_is_answered_and_the_answer_lands_where_it_was_asked(world: World) -> None:
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    writer = await world.bot("Writer", project=project)
    await world.manager.send(chief.id, "Get the post written")
    request = await _ask(world, await world.manager.get(chief.id), "Writer", "Write the post")
    assert request.state == "queued" and request.kind == "message"
    assert not (await world.manager.get(writer.id)).unread, "nothing new in the person's chat (C2)"

    (wake,) = await world.wakes(writer.id)
    assert wake.request_id == request.id
    sent = await world.manager.start_wake(wake)
    assert (await _request(world, request.id)).state == "working"
    assert (await _request(world, request.id)).run_id == sent.run_id

    writer_row = await world.manager.get(writer.id)
    async with world.uow() as uow:
        wake_row = await uow.groups.get_wake(wake.id)
    assert await world.groups.relay_reply(
        wake_row, writer_row, "Done: /post.md", run_id=sent.run_id
    )
    await world.service.run_ended(sent.run_id, "replied")
    assert (await _request(world, request.id)).state == "answered"
    assert (await world.chat(chief.id))[-1] == "Done: /post.md"


async def test_a_busy_recipient_drops_the_request_and_the_asker_is_told(world: World) -> None:
    """D1: past the recipient's wait, the request is dropped, the asker gets a line in
    the conversation it asked from, and a wake to act on it."""
    import datetime as dt

    from runtime.runtime.wakes import WakeRunner

    project = await world.project()
    async with world.uow.transaction() as uow:
        await uow.projects.set_settings(project, {"wait_for_busy_minutes": 60})
    chief = await world.bot("Chief", kind="main")
    writer = await world.bot("Writer", project=project)
    await world.manager.send(writer.id, "A long job of your own")  # Writer is now working
    request = await _ask(world, chief, "Writer", "Write the post")

    later = dt.datetime.now(dt.UTC) + dt.timedelta(minutes=30)
    waiting = await WakeRunner(world.uow, world.manager).tick(later)
    assert waiting.skipped == 0 and (await _request(world, request.id)).state == "queued"

    later = dt.datetime.now(dt.UTC) + dt.timedelta(minutes=61)
    dropped = await WakeRunner(world.uow, world.manager).tick(later)
    assert dropped.skipped == 1
    found = await _request(world, request.id)
    assert found.state == "dropped" and "Writer was working" in found.state_reason
    told = (await world.chat(chief.id))[-1]
    assert told.startswith("Writer was busy for 1 h and didn't take this") and "Retry" in told
    (notice,) = await world.wakes(chief.id)
    assert notice.task == "request_notice" and not notice.expects_reply


async def test_a_failed_turn_fails_its_request_and_tells_the_asker(world: World) -> None:
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    await world.bot("Writer", project=project)
    request = await _ask(world, chief, "Writer", "Write the post")
    writer = await world.manager.get(request.to_bot_id)
    (wake,) = await world.wakes(writer.id)
    sent = await world.manager.start_wake(wake)
    await world.service.run_ended(sent.run_id, "failed")
    found = await _request(world, request.id)
    assert found.state == "failed" and found.state_reason == "something went wrong"
    assert (await world.chat(chief.id))[-1].startswith("Writer stopped before finishing this")
    async with world.uow() as uow:
        link = await uow.bots.run_link(sent.run_id)
    assert link is not None and link.outcome == "failed"


async def test_an_abandoned_run_is_retried_once_quietly_then_fails_with_a_line(
    world: World,
) -> None:
    """C4 and L3: a crash is retried once without telling anyone; a second abandon fails
    the request, tells the asker, and writes "I stopped unexpectedly" where it worked."""
    from runtime.org.attention import AttentionService

    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    await world.bot("Writer", project=project)
    request = await _ask(world, chief, "Writer", "Write the post")
    attention = AttentionService(world.uow)
    (wake,) = await world.wakes(request.to_bot_id)
    first = await world.manager.start_wake(wake)
    await attention.run_abandoned(first.run_id)
    again = await _request(world, request.id)
    assert again.state == "queued" and again.state_reason == "restarted"
    assert (await world.chat(chief.id)) == [], "nobody told about a retry"
    (retry,) = [w for w in await world.wakes(request.to_bot_id) if w.id != wake.id]
    second = await world.manager.start_wake(retry)
    await attention.run_abandoned(second.run_id)
    assert (await _request(world, request.id)).state == "failed"
    async with world.uow() as uow:
        thread = await uow.bots.peer_conversation(request.to_bot_id, chief.id)
    assert (await world.chat(request.to_bot_id, thread))[-1].startswith("I stopped unexpectedly")
    assert (await world.manager.get(request.to_bot_id)).needs_attention


async def test_a_handoff_is_owned_after_its_turn_and_done_when_its_task_closes(
    world: World,
) -> None:
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    await world.bot("Writer", project=project)
    request = await _ask(world, chief, "Writer", "Own the launch post", handoff=True)
    assert request.kind == "handoff"
    (wake,) = await world.wakes(request.to_bot_id)
    sent = await world.manager.start_wake(wake)
    await world.service.run_ended(sent.run_id, "replied")
    assert (await _request(world, request.id)).state == "owned"


async def test_a_dropped_handoff_tells_the_asker_too(world: World) -> None:
    """D3: an owned-by-nobody hand-off is visible and the asker hears of it."""
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    await world.bot("Writer", project=project)
    request = await _ask(world, chief, "Writer", "Own the launch post", handoff=True)
    from runtime.org.requests import RequestService

    await RequestService(world.uow).drop(request.id, "Writer was working for 6 hours")
    assert (await _request(world, request.id)).state == "dropped"
    assert "didn't take this" in (await world.chat(chief.id))[-1]


async def test_task_notices_are_not_hops_and_dont_spend_the_allowance(world: World) -> None:
    """E1: a review loop of four rounds is never refused for hops."""
    project = await world.project()
    lead = await world.bot("Lead", project=project)
    await world.bot("Writer", project=project)
    for round_ in range(8):
        await world.groups.message_bot(
            lead,
            "Writer",
            f"Review round {round_}",
            run_id=uuid.uuid4(),
            step=1,
            hops=99,
            handoff=True,
            notice=True,
        )
    async with world.uow() as uow:
        assert await uow.groups.sent_today(lead.id) == 0
        kinds = {r.kind for r in await uow.requests.listing(world.organization_id)}
    assert kinds == {"task_notice"}


async def test_a_helper_that_parked_delivers_its_answer_once_approved(world: World) -> None:
    """D5: the helper parks for approval; its parent's turn has moved on. When the
    person approves, the helper resumes in its thread with the parent, and its answer
    reaches the parent's conversation and wakes it."""
    chief = await world.bot("Chief")
    helper = await world.bot("Buyer")
    await world.manager.send(chief.id, "Buy the stock photo")
    parent_run = uuid.uuid4()
    async with world.uow.transaction() as uow:
        await uow.bots.link_run(parent_run, chief.id, await uow.bots.current_chat(chief.id))
    request_id = await world.service.open_helper_request(
        await world.manager.get(chief.id), helper, "Buy the photo", run_id=parent_run, step=4
    )
    child_run = uuid.uuid4()
    child_input = {
        "bot_id": str(helper.id),
        "from_bot_id": str(chief.id),
        "request_id": str(request_id),
        "_delegation": {"objective": "Buy the photo"},
    }
    await world.service.pin_run(helper.id, child_run, child_input)
    assert (await _request(world, request_id)).state == "working"
    pending = await world.service.park(
        helper.id,
        run_id=child_run,
        step=3,
        action={"type": "click"},
        display={"type": "click"},
        reason="a purchase",
        thought="Buy the photo for $12",
    )
    await world.service.run_ended(child_run, "awaiting_approval", "I need approval first")
    assert (await _request(world, request_id)).state == "waiting_person"

    resumed = await world.manager.decide(helper.id, pending, "once")
    assert (await _request(world, request_id)).state == "working"
    await world.service.pin_run(helper.id, resumed.run_id, {})
    await world.service.run_ended(resumed.run_id, "replied", "Bought it: /photo.jpg")
    assert (await _request(world, request_id)).state == "answered"
    assert (await world.chat(chief.id))[-1] == "Bought it: /photo.jpg"
    (woken,) = await world.wakes(chief.id)
    assert not woken.expects_reply
    async with world.uow() as uow:
        thread = await uow.bots.peer_conversation(helper.id, chief.id)
    assert "Allowed once" in await world.chat(helper.id, thread)


async def test_a_helper_answer_after_its_parent_stopped_waiting_is_delivered(world: World) -> None:
    """D6: a helper's later chunk (not the delegated run the parent waited on) answers;
    nobody is waiting for it, so it is delivered and the parent woken."""
    chief = await world.bot("Chief")
    helper = await world.bot("Researcher")
    parent_run = uuid.uuid4()
    async with world.uow.transaction() as uow:
        await uow.bots.link_run(parent_run, chief.id, await uow.bots.current_chat(chief.id))
    request_id = await world.service.open_helper_request(
        await world.manager.get(chief.id), helper, "Find 10 vendors", run_id=parent_run, step=2
    )
    chunk = uuid.uuid4()
    await world.service.pin_run(
        helper.id, chunk, {"request_id": str(request_id), "chunk": 2, "conversation_id": None}
    )
    await world.service.run_ended(chunk, "replied", "Here are 10 vendors")
    assert (await _request(world, request_id)).state == "answered"
    assert (await world.chat(chief.id))[-1] == "Here are 10 vendors"


async def test_a_collected_helper_answer_is_not_delivered_twice(world: World) -> None:
    chief = await world.bot("Chief")
    helper = await world.bot("Researcher")
    parent_run = uuid.uuid4()
    request_id = await world.service.open_helper_request(
        await world.manager.get(chief.id), helper, "Find vendors", run_id=parent_run, step=1
    )
    child = uuid.uuid4()
    await world.service.pin_run(
        helper.id, child, {"request_id": str(request_id), "_delegation": {"objective": "x"}}
    )
    await world.service.run_ended(child, "replied", "10 vendors")
    await world.service.helper_answered(request_id, answered=True)
    assert (await _request(world, request_id)).state == "answered"
    assert "10 vendors" not in await world.chat(chief.id)


async def test_a_parent_waiting_on_a_helper_notices_stop_and_newer_turns(world: World) -> None:
    """D4: what `_await_child` polls between checks."""
    chief = await world.bot("Chief")
    turn = (await world.manager.get(chief.id)).turn
    assert not await world.service.turn_moved(chief.id, turn)
    await world.manager.stop(chief.id)
    assert await world.service.turn_moved(chief.id, turn)
    await world.manager.send(chief.id, "Never mind, do this instead")
    assert await world.service.turn_moved(chief.id, turn)


# --- 9.4 the person and an agent wanting the same bot; attention -------------------------------


async def _finish(world: World, run_id: Any) -> None:
    """The run ends, as a worker would leave it."""
    from sqlalchemy import text

    async with world.uow.transaction() as uow:
        await uow.session.execute(
            text("UPDATE runs SET status = 'SUCCESS' WHERE id = :id"), {"id": run_id}
        )


async def _peer_turn(world: World) -> tuple[BotRow, BotRow, Any, Any]:
    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    writer = await world.bot("Writer", project=project)
    request = await _ask(world, chief, "Writer", "Write the post")
    (wake,) = await world.wakes(writer.id)
    async with world.uow.transaction() as uow:
        await uow.groups.claim_wake(wake.id)
    sent = await world.manager.start_wake(wake)
    return chief, writer, request, sent


async def test_a_persons_message_waits_for_a_turn_for_another_agent(world: World) -> None:
    """A2: by default the person's message is queued, the peer turn finishes and its
    answer is not lost, then the person's turn runs in their chat."""
    from runtime.runtime.wakes import WakeRunner

    _chief, writer, request, peer = await _peer_turn(world)
    sent = await world.manager.send(writer.id, "Quick question for you")
    assert sent.queued and sent.run_id is None
    assert (await world.manager.get(writer.id)).turn == (await world.manager.get(writer.id)).turn
    async with world.uow() as uow:
        assert (await uow.requests.get(request.id)).state == "working"  # type: ignore[union-attr]
    blocked = await WakeRunner(world.uow, world.manager).tick()
    assert blocked.started == 0, "still working for Chief"

    await world.service.run_ended(peer.run_id, "replied")
    await _finish(world, peer.run_id)
    started = await WakeRunner(world.uow, world.manager).tick()
    assert started.started == 1
    row = await world.manager.get(writer.id)
    async with world.uow() as uow:
        link = await uow.bots.run_link(row.last_run_id)  # type: ignore[arg-type]
        chat = await uow.bots.current_chat(writer.id)
    assert link is not None and link.conversation_id == chat and link.source == "person"
    assert (await _request(world, request.id)).state == "done"


async def test_stop_it_and_answer_me_requeues_the_agents_request(world: World) -> None:
    _chief, writer, request, peer = await _peer_turn(world)
    assert (await world.manager.send(writer.id, "Drop that, help me")).queued
    sent = await world.manager.interrupt(writer.id)
    assert sent is not None and sent.admitted
    found = await _request(world, request.id)
    assert found.state == "queued" and found.state_reason == "interrupted"
    assert found.attempts == 1 and found.hops == request.hops, "a retry is not a hop"
    # The superseded peer turn ending later moves nothing more.
    await world.service.run_ended(peer.run_id, "superseded")
    assert (await _request(world, request.id)).state == "queued"
    again = [w for w in await world.wakes(writer.id) if w.request_id == request.id]
    assert len(again) == 1


async def test_interrupt_policy_interrupt_supersedes_but_keeps_the_request(world: World) -> None:
    _chief, writer, request, _peer = await _peer_turn(world)
    async with world.uow.transaction() as uow:
        await uow.projects.set_settings(writer.project_id, {"interrupt_policy": "interrupt"})
    sent = await world.manager.send(writer.id, "Now, please")
    assert not sent.queued and sent.run_id is not None
    assert (await _request(world, request.id)).state == "queued"


async def test_a_card_from_a_peer_turn_shows_in_the_persons_chat_with_its_origin(
    world: World, settings: Any
) -> None:
    """D2: an approval Writer asked for while working for Chief is answerable from the
    person's chat, labelled with whose work it is."""
    import httpx

    from runtime.api.app import create_app
    from runtime.api.bots import ORG_HEADER
    from runtime.runtime.run_service import RunService

    _chief, writer, request, peer = await _peer_turn(world)
    pending = await world.service.park(
        writer.id,
        run_id=peer.run_id,
        step=2,
        action={"type": "click"},
        display={"type": "click"},
        reason="a purchase",
        thought="Buy the stock photo",
    )
    assert (await _request(world, request.id)).state == "waiting_person"
    app = create_app(settings)
    app.state.settings, app.state.uow = settings, world.uow
    app.state.service = RunService(world.uow, settings=settings)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://t",
        headers={ORG_HEADER: str(world.organization_id)},
    ) as api:
        shown = (await api.get(f"/v1/bots/{writer.id}/messages")).json()
    (card,) = shown["cards"]
    assert card["id"] == str(pending) and card["kind"] == "approval"
    assert not card["here"] and card["origin"] == "From Writer's work for Chief"
    assert shown["working_for"] == "Chief"


async def test_a_group_post_and_a_persons_chat_message_leave_other_cards_alone(
    world: World,
) -> None:
    """D8: a group post naming the bot, or a message in its chat, does not expire a card
    it is waiting on in another conversation."""
    _chief, writer, _request, peer = await _peer_turn(world)
    pending = await world.service.park(
        writer.id,
        run_id=peer.run_id,
        step=2,
        action={"type": "click"},
        display={"type": "click"},
        reason="r",
        thought="t",
    )
    other = await world.bot("Other")
    group = await world.groups.create(world.organization_id, "Ops", [writer.id, other.id])
    await world.manager.post_group(group, "@Writer status?")
    async with world.uow() as uow:
        assert [p.id for p in await uow.bots.live_pending(writer.id)] == [pending]


async def test_a_new_turn_does_not_clear_waiting_for_you(world: World) -> None:
    """C3: after an ask_user, a check-in turn starting and ending quietly leaves the bot
    flagged — only the person answering clears it."""
    writer = await world.bot("Writer")
    first = await world.manager.send(writer.id, "Draft it")
    await world.service.record(
        writer.id,
        run_id=first.run_id,
        step=1,
        kind="reply",
        role="bot",
        content="Which tone?",
        payload={"kind": "ask_user"},
    )
    await world.service.end_turn(writer.id, needs_attention=True)
    check = await world.groups.check_back(
        await world.manager.get(writer.id),
        run_id=uuid.uuid4(),
        step=1,
        minutes=0,
        task="look",
        count=1,
    )
    await world.manager.start_wake(check)
    await world.service.end_turn(writer.id, unread=False)
    assert (await world.manager.get(writer.id)).needs_attention
    await world.manager.send(writer.id, "Friendly")
    assert not (await world.manager.get(writer.id)).needs_attention


async def test_pushes_follow_notify_quiet_hours_and_digest(world: World) -> None:
    import datetime as dt

    from runtime.org.attention import may_push

    project = await world.project()
    writer = await world.bot("Writer", project=project)
    async with world.uow.transaction() as uow:
        assert await may_push(uow, writer, "approval")
        assert not await may_push(uow, writer, "task_done")
        await uow.projects.set_settings(project, {"notify": ["blocked"]})
        assert not await may_push(uow, writer, "approval"), "needs_you is off"
        assert await may_push(uow, writer, "task")
        await uow.projects.set_settings(project, {"quiet_hours": ["22:00", "07:00"]})
        night = dt.datetime(2026, 1, 5, 23, 30, tzinfo=dt.UTC)
        noon = dt.datetime(2026, 1, 5, 12, 0, tzinfo=dt.UTC)
        assert not await may_push(uow, writer, "approval", now=night)
        assert await may_push(uow, writer, "approval", now=noon)
        await uow.projects.set_settings(project, {"digest": "morning"})
        assert not await may_push(uow, writer, "approval", now=noon), "collected for the digest"
        assert await may_push(uow, writer, "reply", now=noon)


async def test_an_answer_to_another_agent_is_not_pushed_or_unread() -> None:
    """C1, C2 in the graph: a turn answering another agent's message relays the answer
    and tells the person's devices nothing."""
    from tests.test_bot_groups import FakeGroups, _invoke, _Wake
    from tests.test_bots import FakeBots, FakePageGateway, ScriptedModel, _Bot, _Ctx, _Node, _Org

    bot = _Bot(id=uuid.uuid4(), name="Writer")
    sender = _Bot(id=uuid.uuid4(), name="Chief")
    asked = uuid.uuid4()
    groups = FakeGroups(wakes={asked: _Wake(asked, "message", sender.id, expects_reply=True)})
    bots = FakeBots(bot)
    bots.helpers_.append(sender)
    model = ScriptedModel([{"thought": "Answer", "action": "reply", "text": "Done."}])
    await _invoke(
        _Node(_Ctx(), FakePageGateway(), model, _Org(bots, groups=groups)),
        wake_id=str(asked),
        hops=1,
    )
    assert groups.relayed == ["Done."]
    assert bots.notified == [] and bots.quiet_ends == 1


# --- review fixes: each test fails without its fix -----------------------------------------


async def test_a_board_notice_or_outage_retry_is_not_the_person_waiting(world: World) -> None:
    """A notice from the board and a retry due later ride as `person` wakes, but they are
    not the person waiting: they never pause or supersede a turn for another agent."""
    import datetime as dt

    from runtime.org.requests import RequestService
    from runtime.runtime.wakes import WakeRunner

    _chief, writer, request, _peer = await _peer_turn(world)
    async with world.uow.transaction() as uow:
        task = await uow.projects.add_task(
            uuid.uuid4(), writer.project_id, title="Post", owner_bot_id=writer.id
        )
        await RequestService.tell_owner(uow, writer, task, "Moved to review", key="moved")
    await world.service.retry_later(writer.id, message_id=uuid.uuid4(), minutes=180, attempt=1)

    assert not await world.service.person_waiting(writer.id)
    assert await world.manager.interrupt(writer.id) is None
    later = dt.datetime.now(dt.UTC) + dt.timedelta(hours=1)
    await WakeRunner(world.uow, world.manager).tick(later)
    assert (await _request(world, request.id)).state == "working", "the turn kept its work"


async def test_interrupt_with_nothing_waiting_does_not_resend_the_request(world: World) -> None:
    _chief, writer, request, _peer = await _peer_turn(world)
    assert await world.manager.interrupt(writer.id) is None
    assert (await _request(world, request.id)).state == "working"
    assert [w for w in await world.wakes(writer.id) if w.request_id == request.id] == []


async def test_retry_pressed_twice_delivers_once(world: World) -> None:
    from runtime.org.requests import RequestService

    project = await world.project()
    chief = await world.bot("Chief", kind="main")
    writer = await world.bot("Writer", project=project)
    request = await _ask(world, chief, "Writer", "Write the post")
    service = RequestService(world.uow)
    await service.drop(request.id, "busy")
    assert (await _request(world, request.id)).state == "dropped"
    async with world.uow.transaction() as uow:
        for wake in await uow.groups.queued_for(writer.id):
            await uow.groups.cancel_wake(wake.id, "dropped")
    await service.retry(request.id)
    (wake,) = [w for w in await world.wakes(writer.id) if w.request_id == request.id]
    async with world.uow.transaction() as uow:
        await uow.groups.claim_wake(wake.id)
    await world.manager.start_wake(wake)
    assert (await _request(world, request.id)).state == "working"
    await service.retry(request.id)  # a second press, after the retry already started
    assert [w for w in await world.wakes(writer.id) if w.request_id == request.id] == []


async def test_a_task_given_to_a_new_owner_tells_the_new_owner(world: World) -> None:
    from runtime.org.requests import RequestService

    project = await world.project()
    writer = await world.bot("Writer", project=project)
    editor = await world.bot("Editor", project=project)
    async with world.uow.transaction() as uow:
        task = await uow.projects.add_task(uuid.uuid4(), project, title="Post")
        await RequestService.tell_owner(uow, writer, task, "You own #1", key="given")
        await RequestService.tell_owner(uow, editor, task, "You own #1", key="given")
    assert len(await world.wakes(writer.id)) == 1
    assert len(await world.wakes(editor.id)) == 1


async def test_a_helper_works_under_its_main_agents_settings(world: World) -> None:
    from sqlalchemy import text

    from runtime.org.collab import scope_of, settings_for

    chief = await world.bot("Chief", kind="main")
    helper = await world.bot("Researcher")
    async with world.uow.transaction() as uow:
        await uow.session.execute(
            text("UPDATE bots SET parent_bot_id = :p WHERE id = :id"),
            {"p": chief.id, "id": helper.id},
        )
        await uow.bots.set_settings(chief.id, {"max_continues": 2})
    helper = await world.manager.get(helper.id)
    async with world.uow() as uow:
        assert (await scope_of(uow, helper)).kind == "main"
        assert (await settings_for(uow, helper)).max_continues == 2


async def test_a_digest_outside_a_project_does_not_swallow_pushes(world: World) -> None:
    from runtime.org.attention import may_push

    chief = await world.bot("Chief", kind="main")
    async with world.uow.transaction() as uow:
        await uow.bots.set_settings(chief.id, {"digest": "morning"})
    chief = await world.manager.get(chief.id)
    async with world.uow() as uow:
        assert await may_push(uow, chief, "approval")


async def test_follow_up_marks_do_not_make_a_task_look_fresh(world: World) -> None:
    import datetime as dt

    project = await world.project()
    async with world.uow.transaction() as uow:
        task = await uow.projects.add_task(uuid.uuid4(), project, title="Post")
        assert task.last_activity_at is not None, "a new task's activity starts now"
        await uow.projects.update_task(task.id, {"nudged_at": dt.datetime.now(dt.UTC)})
        after = await uow.projects.task(task.id)
    assert after is not None and after.updated_at == task.updated_at


async def test_a_board_notice_is_not_the_person_answering(world: World) -> None:
    from runtime.org.requests import RequestService

    project = await world.project()
    writer = await world.bot("Writer", project=project)
    first = await world.manager.send(writer.id, "Draft it")
    await world.service.record(
        writer.id,
        run_id=first.run_id,
        step=1,
        kind="reply",
        role="bot",
        content="Which tone?",
        payload={"kind": "ask_user"},
    )
    async with world.uow.transaction() as uow:
        task = await uow.projects.add_task(uuid.uuid4(), project, title="Post")
        await RequestService.tell_owner(uow, writer, task, "Reminder", key="stale")
    async with world.uow() as uow:
        assert await uow.bots.waiting_on_person(writer.id)


async def test_a_message_carrying_another_bots_run_stays_in_its_own_bot(world: World) -> None:
    """A relayed answer carries the answering bot's run: it is never filed into that
    bot's conversation, only into one of the bot it is for."""
    _chief, _writer, _request, peer = await _peer_turn(world)
    other = await world.bot("Other")
    async with world.uow.transaction() as uow:
        await uow.bots.add_message(
            uuid.uuid4(), other.id, role="user", content="Answer", run_id=peer.run_id
        )
        writers = await uow.bots.run_conversation(peer.run_id)
    async with world.uow() as uow:
        row = (await uow.bots.messages(other.id))[-1]
    assert row.content == "Answer" and row.conversation_id != writers
