"""A bot's conversations (migration 067): chats with its person, kept apart from the
inner conversation other agents write to it in."""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest_asyncio

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.org.groups import GroupService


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


async def _say(uow_factory: Any, bot_id: uuid.UUID, role: str, text: str, **kw: Any) -> None:
    async with uow_factory.transaction() as uow:
        await uow.bots.add_message(uuid.uuid4(), bot_id, role=role, content=text, **kw)


async def test_a_new_chat_starts_empty_and_an_old_one_can_be_opened_again(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    bot = (await api.post("/v1/bots", json={"name": "Writer"})).json()
    bot_id = uuid.UUID(bot["id"])
    await _say(uow_factory, bot_id, "user", "Draft the launch post")
    await _say(uow_factory, bot_id, "bot", "Here is a draft.")

    listed = (await api.get(f"/v1/bots/{bot['id']}/conversations")).json()
    (first,) = listed["conversations"]
    assert first["title"] == "Draft the launch post" and first["messages"] == 2
    assert first["current"] and listed["inner"] is None

    made = (await api.post(f"/v1/bots/{bot['id']}/conversations")).json()
    assert made["id"] != first["id"]
    again = (await api.post(f"/v1/bots/{bot['id']}/conversations")).json()
    assert again["id"] == made["id"], "an empty chat is reused, not piled up"
    assert (await api.get(f"/v1/bots/{bot['id']}/messages")).json()["messages"] == []
    # The next turn starts in the new chat, and reads nothing said before it.
    async with uow_factory.transaction() as uow:
        await uow.bots.set_working(bot_id, uuid.UUID(made["id"]))
        assert await uow.bots.recent_conversation(bot_id, 20) == []

    await _say(uow_factory, bot_id, "user", "Something else")
    old = (
        await api.get(f"/v1/bots/{bot['id']}/messages", params={"conversation": first["id"]})
    ).json()
    assert [m["content"] for m in old["messages"]] == ["Draft the launch post", "Here is a draft."]

    opened = await api.post(f"/v1/bots/{bot['id']}/conversations/{first['id']}/open")
    assert opened.status_code == 200
    now = (await api.get(f"/v1/bots/{bot['id']}/messages")).json()
    assert now["conversation_id"] == first["id"] and len(now["messages"]) == 2
    titles = [
        c["title"]
        for c in (await api.get(f"/v1/bots/{bot['id']}/conversations")).json()["conversations"]
    ]
    assert sorted(titles) == ["Draft the launch post", "Something else"]
    missing = await api.post(f"/v1/bots/{bot['id']}/conversations/{uuid.uuid4()}/open")
    assert missing.status_code == 404


async def test_agents_talk_in_the_inner_conversation_and_answers_come_back_to_the_chat(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    chief = (await api.post("/v1/bots", json={"name": "Chief", "kind": "main"})).json()
    project = (await api.post("/v1/projects", json={"name": "Launch"})).json()
    writer = (
        await api.post("/v1/bots", json={"name": "Writer", "project_id": project["id"]})
    ).json()
    chief_id, writer_id = uuid.UUID(chief["id"]), uuid.UUID(writer["id"])
    await _say(uow_factory, chief_id, "user", "Get the launch post written")
    await _say(uow_factory, writer_id, "user", "Use a friendly tone")
    async with uow_factory() as uow:
        sender = await uow.bots.get(chief_id)
        asked_in = sender.conversation_id if sender else None
    assert sender is not None and asked_in is not None

    groups = GroupService(uow_factory)
    await groups.message_bot(
        sender, "Writer", "Write the post", run_id=uuid.uuid4(), step=1, hops=1
    )
    convs = (await api.get(f"/v1/bots/{writer['id']}/conversations")).json()
    assert [c["title"] for c in convs["conversations"]] == ["Use a friendly tone"]
    assert convs["inner"] is not None and convs["inner"]["messages"] == 1
    (thread,) = convs["peers"]
    assert thread["peer_name"] == "Chief" and thread["title"] == "With Chief"
    assert thread["id"] == convs["inner"]["id"], "older phones open the newest thread"
    shown = (await api.get(f"/v1/bots/{writer['id']}/messages")).json()["messages"]
    assert [m["content"] for m in shown] == ["Use a friendly tone"], "your chat, not theirs"
    listed = {
        b["name"]: b for b in (await api.get("/v1/bots", params={"level": "all"})).json()["bots"]
    }
    assert listed["Writer"]["last_message"]["content"] == "Use a friendly tone"

    async with uow_factory() as uow:
        (wake,) = [w for w in await uow.groups.queued_wakes() if w.bot_id == writer_id]
        writer_row = await uow.bots.get(writer_id)
    assert writer_row is not None
    assert await groups.relay_reply(wake, writer_row, "Done: /post.md", run_id=uuid.uuid4())
    back = (await api.get(f"/v1/bots/{chief['id']}/messages")).json()["messages"]
    assert [m["content"] for m in back] == ["Get the launch post written", "Done: /post.md"]
    assert back[-1]["conversation_id"] == str(asked_in)


async def test_a_chat_can_be_deleted_with_everything_said_in_it(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    bot = (await api.post("/v1/bots", json={"name": "Writer"})).json()
    bot_id = uuid.UUID(bot["id"])
    await _say(uow_factory, bot_id, "user", "Draft the launch post")
    await _say(uow_factory, bot_id, "bot", "Here is a draft.")
    (old,) = (await api.get(f"/v1/bots/{bot['id']}/conversations")).json()["conversations"]
    said = (await api.get(f"/v1/bots/{bot['id']}/messages")).json()["messages"]
    reacted = await api.post(
        f"/v1/bots/{bot['id']}/messages/{said[-1]['id']}/reactions",
        json={"emoji": "👍", "on": True},
    )
    assert reacted.status_code == 200
    await api.post(f"/v1/bots/{bot['id']}/conversations")
    await _say(uow_factory, bot_id, "user", "Something else")

    r = await api.delete(f"/v1/bots/{bot['id']}/conversations/{old['id']}")
    assert r.status_code == 200 and r.json() == {"deleted": old["id"]}
    titles = [
        c["title"]
        for c in (await api.get(f"/v1/bots/{bot['id']}/conversations")).json()["conversations"]
    ]
    assert titles == ["Something else"]
    gone = await api.get(f"/v1/bots/{bot['id']}/messages", params={"conversation": old["id"]})
    assert gone.json()["messages"] == []
    async with uow_factory() as uow:
        assert await uow.groups.reactions([uuid.UUID(m["id"]) for m in said]) == {}
    assert (await api.delete(f"/v1/bots/{bot['id']}/conversations/{old['id']}")).status_code == 404

    # Deleting the chat you are in: the next message starts a new one.
    current = (await api.get(f"/v1/bots/{bot['id']}/messages")).json()["conversation_id"]
    assert (await api.delete(f"/v1/bots/{bot['id']}/conversations/{current}")).status_code == 200
    fresh = (await api.get(f"/v1/bots/{bot['id']}/messages")).json()
    assert fresh["conversation_id"] != current and fresh["messages"] == []


async def test_a_thread_with_another_agent_is_not_the_persons_to_delete(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    bot = (await api.post("/v1/bots", json={"name": "Writer"})).json()
    other = (await api.post("/v1/bots", json={"name": "Chief"})).json()
    async with uow_factory.transaction() as uow:
        inner = await uow.bots.peer_conversation(uuid.UUID(bot["id"]), uuid.UUID(other["id"]))
    assert (await api.delete(f"/v1/bots/{bot['id']}/conversations/{inner}")).status_code == 404


async def test_the_whole_history_can_be_deleted_but_not_a_chat_still_being_worked_in(
    api: httpx.AsyncClient, uow_factory: Any, monkeypatch: Any
) -> None:
    import runtime.api.bots as bots_api

    bot = (await api.post("/v1/bots", json={"name": "Writer"})).json()
    bot_id = uuid.UUID(bot["id"])
    await _say(uow_factory, bot_id, "user", "First")
    await api.post(f"/v1/bots/{bot['id']}/conversations")
    await _say(uow_factory, bot_id, "user", "Second")
    busy = uuid.UUID((await api.get(f"/v1/bots/{bot['id']}/messages")).json()["conversation_id"])

    async def working_here(request: Any, found: Any) -> uuid.UUID:
        return busy

    monkeypatch.setattr(bots_api, "_busy_chat", working_here)
    refused = await api.delete(f"/v1/bots/{bot['id']}/conversations/{busy}")
    assert refused.status_code == 409 and "Stop it first" in refused.json()["detail"]

    cleared = (await api.delete(f"/v1/bots/{bot['id']}/conversations")).json()
    assert cleared == {"deleted": 1, "kept": str(busy)}
    titles = [
        c["title"]
        for c in (await api.get(f"/v1/bots/{bot['id']}/conversations")).json()["conversations"]
    ]
    assert titles == ["Second"]

    monkeypatch.undo()
    assert (await api.delete(f"/v1/bots/{bot['id']}/conversations")).json() == {
        "deleted": 1,
        "kept": None,
    }
    left = (await api.get(f"/v1/bots/{bot['id']}/conversations")).json()["conversations"]
    assert all(c["messages"] == 0 for c in left), "nothing said is left"
