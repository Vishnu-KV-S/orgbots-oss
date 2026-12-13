"""Token usage: what the ledger records (079), what `/v1/usage` reads back, and the
prompt-cache layout that keeps the bill down without changing a byte the model reads."""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Any

import httpx
import pytest
import pytest_asyncio
from sqlalchemy import text

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.domain.enums import WorkClass
from runtime.domain.members import Member
from runtime.domain.specs import ModelProfile
from runtime.gateway.models import ModelRequest
from runtime.gateway.providers.anthropic_provider import (
    AnthropicProvider,
    ProviderCapabilities,
    _cost_cents,
)
from runtime.gateway.providers.chat_provider import _cached_tokens
from runtime.graphs.bot_agent.graph import _system_tail

PROFILE = ModelProfile(
    provider="anthropic",
    model="claude-opus-5-5",
    max_output_tokens=1_000,
    input_cents_per_mtok=400,
    output_cents_per_mtok=2_000,
)


# --- the provider: where the cache breakpoints go -----------------------------------


@dataclass
class _Block:
    type: str
    text: str = ""


@dataclass
class _Usage:
    input_tokens: int = 100
    output_tokens: int = 10
    cache_read_input_tokens: int = 5_000
    cache_creation_input_tokens: int = 800


@dataclass
class _Message:
    content: list[_Block] = field(default_factory=lambda: [_Block("text", "ok")])
    usage: _Usage = field(default_factory=_Usage)
    stop_reason: str = "end_turn"
    stop_details: Any = None


class _Messages:
    def __init__(self) -> None:
        self.params: dict[str, Any] = {}

    async def create(self, **params: Any) -> Any:
        self.params = params
        return _Message()


class _Client:
    def __init__(self) -> None:
        self.messages = _Messages()


def _provider(caching: bool = True) -> AnthropicProvider:
    return AnthropicProvider(
        client=_Client(), capabilities=ProviderCapabilities(prompt_caching=caching)
    )


def _joined(blocks: Any) -> str:
    return blocks if isinstance(blocks, str) else "".join(b["text"] for b in blocks)


async def test_the_stable_system_prefix_is_cached_and_the_per_step_tail_is_not() -> None:
    system = "RULES that never change.\n\nmemory recalled for this step"
    provider = _provider()
    await provider.complete(
        PROFILE,
        ModelRequest(
            prompt="Conversation so far…\nWhat you have done…",
            system=system,
            system_cache_at=len("RULES that never change.\n\n"),
            metadata={"work_class": WorkClass.WORK.value},
        ),
    )
    params = provider.client.messages.params
    blocks = params["system"]
    assert _joined(blocks) == system, "the model reads exactly what it read before"
    assert blocks[0]["cache_control"] == {"type": "ephemeral"}
    assert blocks[0]["text"] == "RULES that never change.\n\n"
    assert "cache_control" not in blocks[1], "a tail that changes every step is never written"

    # No breakpoint in the conversation: a cache entry would cover the system tail before
    # it, which changes every step, so it would be written and never read.
    assert params["messages"] == [
        {"role": "user", "content": "Conversation so far…\nWhat you have done…"}
    ]


async def test_without_offsets_the_request_is_what_it_always_was() -> None:
    provider = _provider()
    await provider.complete(
        PROFILE,
        ModelRequest(prompt="hi", system="sys", metadata={"work_class": WorkClass.WORK.value}),
    )
    params = provider.client.messages.params
    assert params["system"] == [
        {"type": "text", "text": "sys", "cache_control": {"type": "ephemeral"}}
    ]
    assert params["messages"] == [{"role": "user", "content": "hi"}]


async def test_an_endpoint_without_caching_gets_plain_strings() -> None:
    provider = _provider(caching=False)
    await provider.complete(
        PROFILE,
        ModelRequest(
            prompt="conversation|step",
            system="stable|tail",
            system_cache_at=7,
            metadata={"work_class": WorkClass.WORK.value},
        ),
    )
    params = provider.client.messages.params
    assert params["system"] == "stable|tail"
    assert params["messages"] == [{"role": "user", "content": "conversation|step"}]


async def test_cache_tokens_are_counted_and_priced() -> None:
    response = await _provider().complete(
        PROFILE, ModelRequest(prompt="hi", metadata={"work_class": WorkClass.WORK.value})
    )
    assert (response.input_tokens, response.output_tokens) == (100, 10)
    assert response.cache_read_tokens == 5_000
    assert response.cache_write_tokens == 800


def test_cache_reads_cost_a_tenth_and_writes_a_quarter_more() -> None:
    million = 1_000_000
    assert _cost_cents(PROFILE, million, 0) == 400
    assert _cost_cents(PROFILE, 0, 0, cache_read_tokens=million) == 40
    assert _cost_cents(PROFILE, 0, 0, cache_write_tokens=million) == 500
    assert _cost_cents(PROFILE, 0, million) == 2_000


def test_cached_tokens_under_each_vendors_name() -> None:
    assert _cached_tokens({"prompt_tokens_details": {"cached_tokens": 12}}) == 12
    assert _cached_tokens({"prompt_cache_hit_tokens": 7, "prompt_cache_miss_tokens": 3}) == 7
    assert _cached_tokens({}) == 0
    assert _cached_tokens({"prompt_tokens_details": None}) == 0


# --- the bot's system prompt -----------------------------------------------------------


def test_the_system_tail_is_what_changes_per_step() -> None:
    assert _system_tail("DRIVE", "") == "DRIVE\n\nYou have no memories yet.\n"
    assert _system_tail("DRIVE", "MEM") == "DRIVE\n\nMEM\n"


# --- /v1/usage ------------------------------------------------------------------------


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


async def _record(
    uow_factory: Any,
    organization_id: Any,
    actor_id: uuid.UUID | None,
    *,
    tokens: tuple[int, int, int, int],
    cents: int,
    call_site: str = "bot_agent.step",
    model: str = "deepseek-v4-pro",
) -> None:
    run_id = uuid.uuid4()
    async with uow_factory.transaction() as uow:
        await uow.budget.record_usage(
            organization_id=organization_id,
            run_id=run_id,
            root_run_id=run_id,
            pool_id=None,
            reservation_id=None,
            kind="model",
            work_class=WorkClass.WORK.value,
            call_site=call_site,
            provider="deepseek",
            model=model,
            input_tokens=tokens[0],
            output_tokens=tokens[1],
            cache_read_tokens=tokens[2],
            cache_write_tokens=tokens[3],
            cost_cents=cents,
            actor_id=actor_id,
        )


async def _actor(uow_factory: Any, organization_id: Any, bot: dict[str, Any]) -> uuid.UUID:
    async with uow_factory() as uow:
        found = await uow.usage.actor_ids_by_name(organization_id, [bot["actor_name"]])
    return found[bot["actor_name"]]


async def test_usage_per_bot_per_day_and_per_model(
    api: httpx.AsyncClient, uow_factory: Any, organization_id: Any
) -> None:
    busy = (await api.post("/v1/bots", json={"name": "Busy"})).json()
    idle = (await api.post("/v1/bots", json={"name": "Idle"})).json()
    actor = await _actor(uow_factory, organization_id, busy)
    await _record(uow_factory, organization_id, actor, tokens=(1_000, 200, 3_000, 0), cents=5)
    await _record(
        uow_factory,
        organization_id,
        actor,
        tokens=(500, 100, 0, 400),
        cents=2,
        call_site="bot_agent.review",
        model="deepseek-v4-flash",
    )
    # A call no bot made: a department's actor, or a run that is gone.
    await _record(uow_factory, organization_id, None, tokens=(10, 1, 0, 0), cents=1)
    # Two actors whose rows are gone: each keeps a row, and a label, of its own.
    gone = [uuid.uuid4(), uuid.uuid4()]
    for actor_id in gone:
        await _record(uow_factory, organization_id, actor_id, tokens=(1, 1, 0, 0), cents=0)

    got = await api.get("/v1/usage", params={"days": 7})
    assert got.status_code == 200, got.text
    body = got.json()
    assert body["scope"] == "organization"
    assert body["totals"]["input_tokens"] == 1_512
    assert body["totals"]["output_tokens"] == 303
    assert body["totals"]["cache_read_tokens"] == 3_000
    assert body["totals"]["cache_write_tokens"] == 400
    assert body["totals"]["total_tokens"] == 1_512 + 303 + 3_000 + 400
    assert body["totals"]["calls"] == 5
    assert body["totals"]["cost_cents"] == 8

    rows = {r["name"]: r for r in body["bots"]}
    assert rows["Busy"]["total_tokens"] == 1_500 + 300 + 3_000 + 400
    assert rows["Busy"]["calls"] == 2
    assert rows["Busy"]["cache_hit_rate"] == round(3_000 / (1_500 + 3_000 + 400), 4)
    assert rows["Idle"]["total_tokens"] == 0, "every bot is listed, used or not"
    assert body["bots"][0]["name"] == "Busy", "costliest first"
    labels = [o["actor"] for o in body["other"]]
    assert len(labels) == 3 and len(set(labels)) == 3, "every row keyed by a label of its own"
    assert "(unattributed)" in labels
    assert {f"(deleted actor {str(a)[:8]})" for a in gone} <= set(labels)

    assert len(body["daily"]) == 7, "every day of the window, the quiet ones at zero"
    assert body["daily"][-1]["total_tokens"] == body["totals"]["total_tokens"]
    assert {m["model"] for m in body["models"]} == {"deepseek-v4-pro", "deepseek-v4-flash"}

    one = (await api.get(f"/v1/usage/bots/{busy['id']}", params={"days": 0})).json()
    assert one["name"] == "Busy"
    assert one["totals"]["total_tokens"] == rows["Busy"]["total_tokens"]
    assert {a["call_site"] for a in one["activities"]} == {"bot_agent.step", "bot_agent.review"}
    assert one["daily"][-1]["calls"] == 2

    assert (await api.get(f"/v1/usage/bots/{idle['id']}")).json()["totals"]["calls"] == 0
    assert (await api.get(f"/v1/usage/bots/{uuid.uuid4()}")).status_code == 404
    assert (await api.get("/v1/usage", params={"days": 9_999})).status_code == 422


async def test_a_member_sees_only_the_bots_they_can_see(
    api: httpx.AsyncClient,
    uow_factory: Any,
    organization_id: Any,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    mine = (await api.post("/v1/bots", json={"name": "Mine"})).json()
    theirs = (await api.post("/v1/bots", json={"name": "Theirs"})).json()
    await _record(
        uow_factory,
        organization_id,
        await _actor(uow_factory, organization_id, mine),
        tokens=(100, 10, 0, 0),
        cents=1,
    )
    await _record(
        uow_factory,
        organization_id,
        await _actor(uow_factory, organization_id, theirs),
        tokens=(9_000, 900, 0, 0),
        cents=9,
    )
    await _record(uow_factory, organization_id, None, tokens=(5, 5, 0, 0), cents=0)

    me = Member(
        id=uuid.uuid4(), organization_id=organization_id, email="m@b.test", name="", role="member"
    )
    someone_else = uuid.uuid4()
    async with uow_factory.transaction() as uow:
        await uow.session.execute(
            text(
                "INSERT INTO members (id, organization_id, email, role) "
                "VALUES (:o, :org, 'other@b.test', 'member')"
            ),
            {"o": someone_else, "org": organization_id},
        )
        await uow.session.execute(
            text("UPDATE bots SET owner_member_id = :o, visibility = 'private' WHERE id = :b"),
            {"o": someone_else, "b": uuid.UUID(theirs["id"])},
        )

    async def member(request: Any) -> Member:
        return me

    import runtime.api.bots as bots_api
    import runtime.api.identity as identity
    import runtime.api.usage as usage_api

    for module in (identity, bots_api, usage_api):
        monkeypatch.setattr(module, "current_member", member)

    body = (await api.get("/v1/usage")).json()
    assert body["scope"] == "mine"
    assert [r["name"] for r in body["bots"]] == ["Mine"]
    assert body["totals"]["total_tokens"] == 110, "totals over what they can see, no more"
    assert body["other"] == []
    assert (await api.get(f"/v1/usage/bots/{theirs['id']}")).status_code == 404


# --- the token-saving switches (080) ----------------------------------------------------


def test_steady_times_are_clock_times_that_do_not_tick() -> None:
    import datetime as dt
    from types import SimpleNamespace

    from runtime.domain.files import render_drive
    from runtime.org.routines import render_routines

    changed = dt.datetime(2026, 12, 11, 14, 5, tzinfo=dt.UTC)
    f = SimpleNamespace(
        path="/notes.md",
        chars=120,
        version=2,
        updated_at=changed,
        locked=False,
        media_type="text/markdown",
        bytes=120,
        updated_by_kind="person",
        updated_by_bot_id=None,
        updated_by_name="",
    )
    early = changed + dt.timedelta(minutes=3)
    later = changed + dt.timedelta(minutes=40)
    relative = [render_drive(1, [f], viewer=None, now=n) for n in (early, later)]
    steady = [render_drive(1, [f], viewer=None, now=n, steady=True) for n in (early, later)]
    assert relative[0] != relative[1], "relative times change from step to step"
    assert steady[0] == steady[1], "clock times do not"
    assert "at 2026-12-11 14:05 UTC" in steady[0]

    routine = SimpleNamespace(
        name="Sweep",
        kind="schedule",
        cron="0 18 * * *",
        timezone="UTC",
        source="",
        active=True,
        next_fire_at=changed.replace(hour=18, minute=0),
        instruction="Sweep",
    )
    assert "next at 2026-12-11 18:00 UTC" in render_routines([routine], early, steady=True)
    assert "next in" in render_routines([routine], early)


def _savings_node(policy: Any) -> Any:
    from tests.test_bots import (
        FakeBots,
        FakePageGateway,
        Savings,
        ScriptedModel,
        _Bot,
        _Ctx,
        _Node,
        _Org,
    )

    bot = _Bot(id=uuid.uuid4())
    model = ScriptedModel([{"thought": "Answer", "action": "reply", "text": "Hello."}])
    node = _Node(
        _Ctx(), FakePageGateway(), model, _Org(FakeBots(bot), token_savings=Savings(policy))
    )
    return bot, model, node


async def test_by_default_memory_and_drive_follow_the_conversation() -> None:
    from runtime.domain.token_savings import TokenSavings
    from runtime.graphs.bot_agent.graph import BACKGROUND_HEAD
    from tests.test_bots import _turn

    bot, model, node = _savings_node(TokenSavings())
    assert (await _turn(node, bot.id))["status"] == "replied"
    system, prompt = model.system[0], model.prompts[0]
    assert "You have no memories yet." not in system
    assert "YOUR TEAM DRIVE" not in system
    conversation = prompt.index("Conversation so far")
    background = prompt.index(BACKGROUND_HEAD)
    assert conversation < background < prompt.index("What you have done so far")
    assert "You have no memories yet." in prompt[background:]
    assert "The time now is" in prompt[background:], "clock times come with the clock"


def test_every_bot_shares_the_start_of_its_system_prompt() -> None:
    """The rules every bot follows come first and are the same text for all of them —
    the part a provider's prefix cache serves whoever is asking. A bot's own part (its
    name, brief, team, routines, apps) follows under YOUR JOB, with the skills index,
    which is re-ranked to each request, last of all."""
    from types import SimpleNamespace

    from runtime.graphs.bot_agent.graph import STATIC_RULES, _system

    def bot(name: str, label: str) -> Any:
        return SimpleNamespace(
            name=name, label=label, description="", brief={}, brief_locked=False, parent_bot_id=None
        )

    skills = "Your own skills (load one with use_skill before following it):\n- /vendor-check"
    routines = "Your routines (work that starts on its own):\n- Sweep: Weekdays at 08:00"
    scout = _system(
        bot("Scout", "Research"),
        [bot("Pip", "Helper")],
        depth_ok=True,
        delegated_by=None,
        memory="",
        routines=routines,
        skills=skills,
        environment="No posting after 22:00.",
        tail=False,
    )
    writer = _system(bot("Writer", "Copy"), [], depth_ok=False, delegated_by="Scout", memory="")

    assert "{" not in STATIC_RULES and len(STATIC_RULES) > 15_000
    assert scout.startswith(STATIC_RULES) and writer.startswith(STATIC_RULES)
    own = scout[len(STATIC_RULES) :]
    assert own.lstrip().startswith("YOUR JOB\nYou are Scout (Research)")
    assert "Scout" not in STATIC_RULES and "Today is" not in STATIC_RULES
    order = [
        own.index(part) for part in ("YOUR PRIMARY INSTRUCTION", "Your helpers: Pip", routines)
    ]
    order += [own.index("Your organization's rules"), own.index(skills), own.index("Today is")]
    assert order == sorted(order), "steadiest first; the re-ranked skills index last"
    assert "This turn is a task from Scout" in writer and "cannot create helpers" in writer


async def test_a_bots_step_schema_leads_its_prompt_under_the_cache_friendly_order() -> None:
    from runtime.domain.token_savings import TokenSavings
    from tests.test_bots import _turn

    seen: list[dict[str, Any]] = []
    for policy in (TokenSavings(), TokenSavings(cache_friendly_prompts=False)):
        bot, model, node = _savings_node(policy)
        asked = model.complete

        async def complete(ctx: Any, req: Any, *, work_class: Any, call_site: str) -> Any:
            seen.append(dict(req.metadata))
            return await asked(ctx, req, work_class=work_class, call_site=call_site)  # noqa: B023

        model.complete = complete  # type: ignore[method-assign]
        assert (await _turn(node, bot.id))["status"] == "replied"
    assert seen[0].get("schema_first") is True
    assert "schema_first" not in seen[1], "switched off, the request is as it was"


async def test_switched_off_the_prompt_is_as_it_was() -> None:
    from runtime.domain.token_savings import TokenSavings
    from runtime.graphs.bot_agent.graph import BACKGROUND_HEAD
    from tests.test_bots import _turn

    off = TokenSavings(stable_prompt_times=False, cache_friendly_prompts=False)
    bot, model, node = _savings_node(off)
    assert (await _turn(node, bot.id))["status"] == "replied"
    system, prompt = model.system[0], model.prompts[0]
    assert system.rstrip().endswith("You have no memories yet.")
    assert "YOUR TEAM DRIVE" in system
    assert BACKGROUND_HEAD not in prompt
    assert "The time now is" not in system + prompt


async def test_platform_admins_switch_token_savings(
    api: httpx.AsyncClient, uow_factory: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    """On the platform panel, for every organization; nobody else can read or change them."""
    from runtime.org.token_savings import TokenSavingsService

    assert (await api.get("/v1/platform/token-savings")).json() == {
        "stable_prompt_times": True,
        "cache_friendly_prompts": True,
    }
    off = await api.put("/v1/platform/token-savings", json={"cache_friendly_prompts": False})
    assert off.json() == {"stable_prompt_times": True, "cache_friendly_prompts": False}
    assert (await TokenSavingsService(uow_factory).current()).cache_friendly_prompts is False
    again = await api.put("/v1/platform/token-savings", json={"stable_prompt_times": False})
    assert again.json() == {"stable_prompt_times": False, "cache_friendly_prompts": False}
    async with uow_factory() as uow:
        trail = await uow.session.execute(
            text("SELECT action, target FROM org_audit_events WHERE action LIKE 'platform.token%'")
        )
        assert {(r.action, r.target) for r in trail} == {
            ("platform.token_saving_off", "cache_friendly_prompts"),
            ("platform.token_saving_off", "stable_prompt_times"),
        }

    # Not a platform admin: refused, reading included.
    someone = Member(
        id=uuid.uuid4(),
        organization_id=uuid.uuid4(),
        email="owner@customer.test",
        name="",
        role="owner",
    )

    async def member(request: Any) -> Member:
        return someone

    import runtime.api.identity as identity
    import runtime.api.platform as platform_api

    for module in (identity, platform_api):
        monkeypatch.setattr(module, "current_member", member, raising=False)
    assert (await api.get("/v1/platform/token-savings")).status_code == 403
    refused = await api.put("/v1/platform/token-savings", json={"stable_prompt_times": True})
    assert refused.status_code == 403
