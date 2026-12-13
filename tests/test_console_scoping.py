"""The operator console, with members: an admin of one company is nobody in another.

`/v1/observe` and `/v1/control` are mounted behind `require_admin`, which asks only
*what role*. These tests are the other half of the question — *of which organization*
— and each is a way an admin of org B could otherwise reach org A: read its runs,
stop its departments, run its actors. The answer to every one of them is the 404 a
missing organization gets, so the refusal does not confirm that A exists.

Sessions are faked at the one seam `current_member` reads through
(`app.state.members.member_for`): what is under test is the console's confinement, not
sign-in, which `test_bot_members.py` covers end to end.
"""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import httpx
import pytest
import pytest_asyncio
from sqlalchemy import text

from runtime.api.app import create_app
from runtime.domain.ids import OrganizationId
from runtime.domain.members import SESSION_COOKIE, Member
from runtime.domain.specs import StartRunRequest
from runtime.persistence.uow import UnitOfWorkFactory
from runtime.runtime.bootstrap import Registrar
from runtime.runtime.run_service import RunService
from runtime.settings import Settings
from tests.conftest_runtime import ECHO_SPEC

pytestmark = pytest.mark.integration

ORG_A = OrganizationId(uuid.UUID("00000000-0000-0000-0000-00000000000a"))
ORG_B = OrganizationId(uuid.UUID("00000000-0000-0000-0000-00000000000b"))
DEPARTMENT = "growth"


class _Sessions:
    """`MemberService.member_for` and nothing else: a token names a member."""

    def __init__(self) -> None:
        self.by_token: dict[str, Member] = {}

    async def member_for(self, token: str) -> Member | None:
        return self.by_token.get(token)


@dataclass
class Console:
    app: Any
    sessions: _Sessions
    run_id: uuid.UUID
    actor_id: uuid.UUID
    clients: list[httpx.AsyncClient]

    def as_(self, org: uuid.UUID, role: str) -> httpx.AsyncClient:
        token = uuid.uuid4().hex
        self.sessions.by_token[token] = Member(
            id=uuid.uuid4(),
            organization_id=org,
            email=f"{role}@{org.hex[-1]}.test",
            name="",
            role=role,  # type: ignore[arg-type]
        )
        client = httpx.AsyncClient(
            transport=httpx.ASGITransport(app=self.app),
            base_url="http://test",
            cookies={SESSION_COOKIE: token},
        )
        self.clients.append(client)
        return client


@pytest_asyncio.fixture
async def console(
    settings: Settings,
    uow_factory: UnitOfWorkFactory,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> AsyncIterator[Console]:
    """Two organizations; A has a department, an actor in it and one run."""
    (tmp_path / "config").mkdir()
    monkeypatch.chdir(tmp_path)
    members = settings.model_copy(
        update={
            "auth_mode": "members",
            "bots_organization_id": str(ORG_A),
            "ui_url": "http://ui.test",
            "spec_roots": "config",
            "spec_editable": True,
        }
    )
    app = create_app(members)
    app.state.settings = members
    app.state.uow = uow_factory
    service = RunService(uow_factory, settings=members)
    app.state.service = service
    sessions = _Sessions()
    app.state.members = sessions

    registrar = Registrar(uow_factory)
    await registrar.ensure_organization(ORG_A, "company-a")
    await registrar.ensure_organization(ORG_B, "company-b")
    actor = await registrar.publish_actor(ORG_A, ECHO_SPEC)
    department_id = uuid.uuid4()
    async with uow_factory.transaction() as uow:
        await uow.session.execute(
            text(
                """
                INSERT INTO departments (id, organization_id, name, head_actor_name,
                                         description, memory_scope_id)
                VALUES (:id, :org, :name, :head, 'ships things', :id)
                """
            ),
            {"id": department_id, "org": ORG_A, "name": DEPARTMENT, "head": ECHO_SPEC.name},
        )
        await uow.session.execute(
            text("UPDATE actors SET department = :name, department_id = :dept WHERE id = :id"),
            {"name": DEPARTMENT, "dept": department_id, "id": actor.actor_id},
        )
    run = await service.start_run(
        StartRunRequest(organization_id=ORG_A, actor_name=ECHO_SPEC.name, idempotency_key="a1")
    )

    c = Console(app, sessions, run.run_id, actor.actor_id, clients=[])
    try:
        yield c
    finally:
        for client in c.clients:
            await client.aclose()


async def _live_switches(uow_factory: UnitOfWorkFactory, org: uuid.UUID) -> int:
    async with uow_factory() as uow:
        return int(
            (
                await uow.session.execute(
                    text(
                        "SELECT count(*) FROM kill_switches"
                        " WHERE organization_id = :org AND disengaged_at IS NULL"
                    ),
                    {"org": org},
                )
            ).scalar_one()
        )


async def test_an_admin_of_b_cannot_read_or_stop_a(
    console: Console, uow_factory: UnitOfWorkFactory
) -> None:
    b = console.as_(ORG_B, "admin")

    run = await b.get(f"/v1/observe/runs/{console.run_id}")
    assert run.status_code == 404, run.text

    stop = await b.post(f"/v1/control/organizations/{ORG_A}/departments/{DEPARTMENT}/stop", json={})
    assert stop.status_code == 404, stop.text
    assert await _live_switches(uow_factory, ORG_A) == 0, "a refused stop engaged nothing"

    # The rest of the reach, each the same 404 a missing organization gets.
    for path in (
        f"/v1/observe/organizations/{ORG_A}/graph",
        f"/v1/observe/organizations/{ORG_A}/activity",
        f"/v1/observe/organizations/{ORG_A}/stream",
        f"/v1/observe/actors/{console.actor_id}",
        f"/v1/control/organizations/{ORG_A}/departments",
        f"/v1/control/organizations/{ORG_A}/history",
    ):
        response = await b.get(path)
        assert response.status_code == 404, (path, response.text)
    for path, body in (
        (f"/v1/control/organizations/{ORG_A}/departments/{DEPARTMENT}/start", {}),
        (f"/v1/control/organizations/{ORG_A}/tick", None),
        (f"/v1/control/organizations/{ORG_A}/actors/{ECHO_SPEC.name}/run", {}),
        (f"/v1/control/organizations/{ORG_A}/plan", {"path": "config/x"}),
        (f"/v1/control/organizations/{ORG_A}/apply", {"path": "config/x"}),
        (f"/v1/control/organizations/{ORG_A}/drift", {"path": "config/x"}),
    ):
        response = await b.post(path, json=body)
        assert response.status_code == 404, (path, response.text)

    listed = (await b.get("/v1/observe/organizations")).json()["organizations"]
    assert [o["id"] for o in listed] == [str(ORG_B)]


async def test_an_admin_of_a_still_reaches_a(
    console: Console, uow_factory: UnitOfWorkFactory
) -> None:
    """The confinement is to the member's organization, not away from everything."""
    a = console.as_(ORG_A, "admin")
    run = await a.get(f"/v1/observe/runs/{console.run_id}")
    assert run.status_code == 200, run.text
    actor = await a.get(f"/v1/observe/actors/{console.actor_id}")
    assert actor.status_code == 200, actor.text
    listed = (await a.get("/v1/observe/organizations")).json()["organizations"]
    assert [o["id"] for o in listed] == [str(ORG_A)]

    stop = await a.post(f"/v1/control/organizations/{ORG_A}/departments/{DEPARTMENT}/stop", json={})
    assert stop.status_code == 200, stop.text
    assert await _live_switches(uow_factory, ORG_A) == 1


async def test_only_an_owner_changes_the_shared_spec_files(console: Console) -> None:
    """`spec_roots` is the runtime's, not one organization's: an admin is refused with
    a 403 before the file is looked at; an owner gets past the role check to the
    ordinary answers (here, that the file does not exist)."""
    admin = console.as_(ORG_A, "admin")
    owner = console.as_(ORG_A, "owner")
    write = {"path": "config/x/a.yaml", "content": "", "base_sha256": "0" * 64}

    assert (await admin.put("/v1/control/specs/file", json=write)).status_code == 403
    assert (await admin.post("/v1/control/specs/file", json=write)).status_code == 403
    deleted = await admin.delete(
        "/v1/control/specs/file", params={"path": "config/x/a.yaml", "base_sha256": "0"}
    )
    assert deleted.status_code == 403

    assert (await owner.put("/v1/control/specs/file", json=write)).status_code == 404


async def test_only_an_owner_plans_applies_or_checks_drift_from_the_spec_files(
    console: Console,
) -> None:
    """A plan's diff shows what the documents at a path say, and an apply copies them in:
    an admin who could name another company's folder could read or take it."""
    admin = console.as_(ORG_A, "admin")
    owner = console.as_(ORG_A, "owner")
    for verb in ("plan", "apply", "drift"):
        path = f"/v1/control/organizations/{ORG_A}/{verb}"
        refused = await admin.post(path, json={"path": "config/other-company"})
        assert refused.status_code == 403, (verb, refused.text)
        allowed = await owner.post(path, json={"path": "config/other-company"})
        assert allowed.status_code != 403, (verb, allowed.text)
