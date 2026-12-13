"""Collaboration settings (migration 083, `domain.collab`) and the split of the old
single inner conversation into one peer thread per pair of agents."""

from __future__ import annotations

import os
import subprocess
import sys
import uuid
from pathlib import Path
from typing import Any

import psycopg
import pytest

from runtime.domain.collab import (
    CollabError,
    apply_preset,
    clean_org,
    clean_patch,
    in_quiet_hours,
    resolve,
)
from runtime.org.collab import CollabService
from runtime.settings import Settings

REPO_ROOT = Path(__file__).resolve().parents[1]


# --- resolve order and clamping ---------------------------------------------------------


def test_the_scope_wins_over_the_organization_over_the_built_in_default() -> None:
    org = {"defaults": {"max_hops": 5, "wait_for_busy_minutes": 120}}
    found, sources = resolve({"max_hops": 9}, org)
    assert found.max_hops == 9 and sources["max_hops"] == "scope"
    assert found.wait_for_busy_minutes == 120 and sources["wait_for_busy_minutes"] == "org"
    assert found.max_review_rounds == 3 and sources["max_review_rounds"] == "default"


def test_an_organization_ceiling_wins_over_what_a_scope_asks_for() -> None:
    org = {"ceilings": {"max_hops": 8, "daily_bot_messages": 200}}
    found, sources = resolve({"max_hops": 12, "daily_bot_messages": 100}, org)
    assert found.max_hops == 8 and sources["max_hops"] == "org"
    assert found.daily_bot_messages == 100 and sources["daily_bot_messages"] == "scope"
    # A ceiling on a limit that is off by default caps it too.
    capped, _ = resolve({}, {"ceilings": {"budget_daily_cents": 500}})
    assert capped.budget_daily_cents == 500


def test_a_stored_value_that_no_longer_validates_falls_back_on_its_own() -> None:
    found, sources = resolve({"max_hops": 99, "digest": "morning", "gone": 1})
    assert found.max_hops == 6 and sources["max_hops"] == "default"
    assert found.digest == "morning"


def test_unknown_keys_and_out_of_range_values_are_refused() -> None:
    with pytest.raises(CollabError, match="no setting called 'max_hop'"):
        clean_patch({"max_hop": 3})
    with pytest.raises(CollabError, match="max_hops"):
        clean_patch({"max_hops": 0})
    with pytest.raises(CollabError, match="notify"):
        clean_patch({"notify": ["everything"]})
    with pytest.raises(CollabError, match="quiet_hours"):
        clean_patch({"quiet_hours": ["25:00", "07:00"]})
    assert clean_patch({"notify": ["dropped", "blocked"]}) == {"notify": ["blocked", "dropped"]}
    with pytest.raises(CollabError, match="cannot have a ceiling"):
        clean_org({"ceilings": {"digest": 1}})
    assert clean_org({"retention_days": 30, "ceilings": {"max_hops": 8}}) == {
        "retention_days": 30,
        "ceilings": {"max_hops": 8},
    }


def test_a_preset_is_a_patch_over_what_the_scope_has() -> None:
    patched = apply_preset({"max_review_rounds": 5}, "fast_team")
    assert patched["max_review_rounds"] == 5 and patched["max_hops"] == 10
    with pytest.raises(CollabError):
        apply_preset({}, "reckless")


def test_quiet_hours_wrap_past_midnight() -> None:
    quiet, _ = resolve({"quiet_hours": ["22:00", "07:00"]})
    assert in_quiet_hours(quiet, "23:30") and in_quiet_hours(quiet, "06:59")
    assert not in_quiet_hours(quiet, "07:00") and not in_quiet_hours(quiet, "12:00")


async def test_each_bot_works_under_its_scope(uow_factory: Any, organization_id: Any) -> None:
    """A project agent under its project; a main agent's helper under the main agent;
    a person's own bot under the defaults — each over the organization's."""
    from sqlalchemy import text

    from runtime.persistence.repositories.bots import BotRow

    async with uow_factory.transaction() as uow:
        await uow.session.execute(
            text("INSERT INTO organizations (id, name) VALUES (:id, 'o') ON CONFLICT DO NOTHING"),
            {"id": organization_id},
        )
        await uow.policies.save_collab(
            organization_id, {"defaults": {"stale_after_hours": 12}, "ceilings": {"max_hops": 8}}
        )
        project_id = uuid.uuid4()
        await uow.projects.create(project_id, organization_id, name="Spring")
        await uow.projects.set_settings(project_id, {"max_hops": 10, "digest": "morning"})

    async def make(name: str, project: uuid.UUID | None = None, **kw: Any) -> BotRow:
        bot_id = uuid.uuid4()
        async with uow_factory.transaction() as uow:
            await uow.bots.create(
                bot_id, organization_id, actor_name=f"bot-{bot_id}", name=name, **kw
            )
            if project is not None:
                await uow.bots.set_project(bot_id, project)
            row = await uow.bots.get(bot_id)
        assert row is not None
        return row

    agent = await make("Writer", project=project_id)
    chief = await make("Chief", kind="main")
    helper = await make("Chief helper", kind="main", parent_bot_id=chief.id)
    mine = await make("Mine")
    async with uow_factory.transaction() as uow:
        await uow.bots.set_settings(chief.id, {"wait_for_busy_minutes": 60})

    collab = CollabService(uow_factory)
    for_agent = await collab.for_bot(agent)
    assert for_agent.max_hops == 8, "the organization's ceiling"
    assert for_agent.digest == "morning" and for_agent.stale_after_hours == 12
    assert (await collab.for_bot(helper)).wait_for_busy_minutes == 60
    assert (await collab.for_bot(chief)).wait_for_busy_minutes == 60
    personal = await collab.for_bot(mine)
    assert personal.wait_for_busy_minutes == 360 and personal.stale_after_hours == 12


# --- the inner conversation split into peer threads --------------------------------------


def _alembic(args: list[str], url: str) -> None:
    subprocess.run(
        [sys.executable, "-m", "alembic", *args],
        cwd=REPO_ROOT,
        env={**os.environ, "RUNTIME_DATABASE_URL": url},
        check=True,
        capture_output=True,
    )


@pytest.fixture
def scratch_db(settings: Settings) -> Any:
    """A database of its own, so the migration runs down and up on real-shaped rows
    without touching the shared test database (or, ever, `runtime`)."""
    base = settings.database_url.replace("postgresql+psycopg", "postgresql")
    name = f"runtime_split_{uuid.uuid4().hex[:8]}"
    admin = base.rsplit("/", 1)[0] + "/postgres"
    with psycopg.connect(admin, autocommit=True) as conn:
        conn.execute(f'CREATE DATABASE "{name}"')
    url = base.rsplit("/", 1)[0] + "/" + name
    try:
        yield url
    finally:
        with psycopg.connect(admin, autocommit=True) as conn:
            conn.execute(f'DROP DATABASE "{name}" WITH (FORCE)')


@pytest.mark.integration
def test_the_inner_conversation_splits_into_one_thread_per_sender(scratch_db: str) -> None:
    sa_url = scratch_db.replace("postgresql://", "postgresql+psycopg://")
    _alembic(["upgrade", "082_push_level"], sa_url)
    org, writer, chief, scout = (uuid.uuid4() for _ in range(4))
    chat, inner = uuid.uuid4(), uuid.uuid4()
    with psycopg.connect(scratch_db) as conn:
        conn.execute("INSERT INTO organizations (id, name) VALUES (%s, 'o')", (org,))
        for bot, name in ((writer, "Writer"), (chief, "Chief"), (scout, "Scout")):
            conn.execute(
                "INSERT INTO bots (id, organization_id, actor_name, name, team_id) "
                "VALUES (%s, %s, %s, %s, %s)",
                (bot, org, f"bot-{bot}", name, bot),
            )
        conn.execute(
            "INSERT INTO bot_conversations (id, bot_id, kind) VALUES (%s, %s, 'chat'), "
            "(%s, %s, 'inner')",
            (chat, writer, inner, writer),
        )
        conn.execute(
            "UPDATE bots SET conversation_id = %s, working_conversation_id = %s WHERE id = %s",
            (chat, inner, writer),
        )
        said: list[tuple[str, str, str | None, uuid.UUID]] = [
            ("user", "Hi from you", None, chat),
            ("bot", "an orphan line before any sender", None, inner),
            ("user", "Chief: write the post", str(chief), inner),
            ("activity", "opened the editor", None, inner),
            ("bot", "Done: /post.md", None, inner),
            ("user", "Scout: any leads?", str(scout), inner),
            ("bot", "Three leads", None, inner),
            ("user", "Chief: thanks, one more", str(chief), inner),
            ("bot", "On it", None, inner),
        ]
        for role, content, sender, where in said:
            payload = (
                f'{{"peer": true, "from_bot_id": "{sender}", "from_bot_name": "x"}}'
                if sender
                else "{}"
            )
            conn.execute(
                "INSERT INTO bot_messages (id, bot_id, role, content, payload, conversation_id) "
                "VALUES (%s, %s, %s, %s, %s::jsonb, %s)",
                (uuid.uuid4(), writer, role, content, payload, where),
            )

    _alembic(["upgrade", "head"], sa_url)
    with psycopg.connect(scratch_db) as conn:
        threads = {
            (peer, title): cid
            for cid, peer, title in conn.execute(
                "SELECT id, peer_bot_id, title FROM bot_conversations "
                "WHERE bot_id = %s AND kind = 'peer'",
                (writer,),
            ).fetchall()
        }
        assert set(threads) == {(chief, ""), (scout, ""), (None, "Earlier messages")}

        def contents(cid: uuid.UUID) -> list[str]:
            rows = conn.execute(
                "SELECT content FROM bot_messages WHERE conversation_id = %s ORDER BY seq",
                (cid,),
            ).fetchall()
            return [r[0] for r in rows]

        assert contents(threads[(chief, "")]) == [
            "Chief: write the post",
            "opened the editor",
            "Done: /post.md",
            "Chief: thanks, one more",
            "On it",
        ]
        assert contents(threads[(scout, "")]) == ["Scout: any leads?", "Three leads"]
        assert contents(threads[(None, "Earlier messages")]) == ["an orphan line before any sender"]
        assert contents(chat) == ["Hi from you"]
        assert conn.execute(
            "SELECT count(*) FROM bot_conversations WHERE kind = 'inner'"
        ).fetchone() == (0,)
        (working,) = conn.execute(
            "SELECT working_conversation_id FROM bots WHERE id = %s", (writer,)
        ).fetchone()  # type: ignore[misc]
        assert working == chat, "a turn left in the inner conversation finishes in the chat"

    # And back: the threads merge into one inner conversation again, nothing lost.
    _alembic(["downgrade", "082_push_level"], sa_url)
    with psycopg.connect(scratch_db) as conn:
        (count,) = conn.execute(
            "SELECT count(*) FROM bot_messages m JOIN bot_conversations c "
            "ON c.id = m.conversation_id WHERE c.kind = 'inner'"
        ).fetchone()  # type: ignore[misc]
        assert count == 8


def test_a_ceiling_below_a_fields_minimum_holds_it_at_the_minimum() -> None:
    from runtime.domain.collab import resolve

    found, _ = resolve({}, {"ceilings": {"wait_for_busy_minutes": 10, "max_hops": 0}})
    assert found.wait_for_busy_minutes == 15 and found.max_hops == 1


def test_a_budget_of_zero_holds_everything() -> None:
    from runtime.org.collab import Spend

    assert Spend(today=0, month=0, daily_cap=0, monthly_cap=None).held
    assert not Spend(today=0, month=0, daily_cap=None, monthly_cap=None).held
