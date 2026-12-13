"""Voice calls through the voice service: the offer is checked here and passed on.

The voice service itself (`voice/`) is stood in for: what this runtime owns is that
only someone who may talk to the bot gets a call, that the service is given the
caller's session and nothing more, and that a call is bound to its owner. Postgres is
`runtime_features_test`.
"""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest
import pytest_asyncio

from runtime.api import voice as voice_api
from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER


class FakeVoiceService:
    def __init__(self) -> None:
        self.calls: list[tuple[str, str, dict[str, str], dict[str, Any] | None]] = []

    async def __call__(
        self, method: str, url: str, headers: dict[str, str], body: dict[str, Any] | None = None
    ) -> Any:
        self.calls.append((method, url, headers, body))
        if url.endswith("/voices"):
            return {
                "ready": True,
                "voices": [{"id": "af_heart", "name": "Heart", "accent": "American"}],
                "default_voice": "af_heart",
                "styles": [{"id": "natural", "name": "Natural"}, {"id": "droid", "name": "Droid"}],
                "default_style": "natural",
                "ice_servers": [{"urls": ["stun:stun.example:3478"]}],
            }
        if method == "POST":
            return {"sdp": "v=0 answer", "type": "answer", "pc_id": "pc-1"}
        return {"status": "ok"}


async def _client(settings: Any, uow_factory: Any, organization_id: Any) -> httpx.AsyncClient:
    from runtime.runtime.run_service import RunService

    app = create_app(settings)
    app.state.settings = settings
    app.state.uow = uow_factory
    app.state.service = RunService(uow_factory, settings=settings)
    return httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={ORG_HEADER: str(organization_id), "x-timezone": "Asia/Kolkata"},
        cookies={"aor_session": "the-session", "other": "not-for-the-voice-service"},
    )


@pytest_asyncio.fixture
async def service(monkeypatch: pytest.MonkeyPatch) -> FakeVoiceService:
    fake = FakeVoiceService()
    monkeypatch.setattr(voice_api, "_call", fake)
    return fake


@pytest_asyncio.fixture
async def api(
    settings: Any, uow_factory: Any, organization_id: Any
) -> AsyncIterator[httpx.AsyncClient]:
    configured = settings.model_copy(
        update={"voice_url": "http://127.0.0.1:3200", "voice_secret": "shh"}
    )
    async with await _client(configured, uow_factory, organization_id) as http:
        yield http


async def test_without_a_voice_service_calls_stay_on_the_phone(
    settings: Any, uow_factory: Any, organization_id: Any, service: FakeVoiceService
) -> None:
    async with await _client(settings, uow_factory, organization_id) as http:
        bot = (await http.post("/v1/bots", json={"name": "Talker"})).json()
        found = (await http.get(f"/v1/bots/{bot['id']}/voice")).json()
        assert found == {"available": False, "reason": "not_configured"}
        offer = await http.post(
            f"/v1/bots/{bot['id']}/voice/offer", json={"sdp": "v=0", "type": "offer"}
        )
        assert offer.status_code == 404
    assert service.calls == []


async def test_voices_and_relays_come_from_the_service(
    api: httpx.AsyncClient, service: FakeVoiceService
) -> None:
    bot = (await api.post("/v1/bots", json={"name": "Talker"})).json()
    found = (await api.get(f"/v1/bots/{bot['id']}/voice")).json()
    assert found["available"] is True
    assert found["voices"][0]["id"] == "af_heart"
    assert found["ice_servers"] == [{"urls": ["stun:stun.example:3478"]}]
    method, url, headers, _ = service.calls[0]
    assert (method, url) == ("GET", "http://127.0.0.1:3200/voices")
    assert headers == {"X-Voice-Secret": "shh"}


async def test_an_offer_goes_on_with_the_callers_session_and_nothing_more(
    api: httpx.AsyncClient, service: FakeVoiceService
) -> None:
    bot = (await api.post("/v1/bots", json={"name": "Talker"})).json()
    r = await api.post(
        f"/v1/bots/{bot['id']}/voice/offer",
        json={
            "sdp": "v=0 offer",
            "type": "offer",
            "request_data": {"voice": "bm_george", "style": "droid", "bot_id": "x"},
        },
    )
    assert r.status_code == 200
    assert r.json() == {"sdp": "v=0 answer", "type": "answer", "pc_id": "pc-1"}
    method, url, headers, body = service.calls[-1]
    assert (method, url) == ("POST", "http://127.0.0.1:3200/offer")
    assert headers == {"X-Voice-Secret": "shh"}
    assert body is not None
    data = body["request_data"]
    # The bot is the one in the path, whatever the phone said.
    assert data["bot_id"] == bot["id"]
    assert data["voice"] == "bm_george" and data["style"] == "droid"
    # The session cookie alone: not the caller's other cookies.
    assert data["headers"]["cookie"] == "aor_session=the-session"
    assert data["headers"]["x-timezone"] == "Asia/Kolkata"
    assert "other" not in data["headers"]["cookie"]
    assert len(data["owner"]) == 64


async def test_the_phone_may_choose_the_voice_in_the_query(
    api: httpx.AsyncClient, service: FakeVoiceService
) -> None:
    bot = (await api.post("/v1/bots", json={"name": "Talker"})).json()
    r = await api.post(
        f"/v1/bots/{bot['id']}/voice/offer?voice=af_sky&style=retro",
        json={"sdp": "v=0", "type": "offer", "pc_id": None, "restart_pc": False},
    )
    assert r.status_code == 200
    data = service.calls[-1][3]["request_data"]  # type: ignore[index]
    assert data["voice"] == "af_sky" and data["style"] == "retro"
    # A style name past any real one's length is refused here; an unknown one the voice
    # service turns into its default.
    assert (
        await api.post(
            f"/v1/bots/{bot['id']}/voice/offer?style={'x' * 40}",
            json={"sdp": "v=0", "type": "offer"},
        )
    ).status_code == 422


async def test_candidates_carry_the_same_owner_as_the_offer(
    api: httpx.AsyncClient, service: FakeVoiceService
) -> None:
    bot = (await api.post("/v1/bots", json={"name": "Talker"})).json()
    await api.post(f"/v1/bots/{bot['id']}/voice/offer", json={"sdp": "v=0", "type": "offer"})
    owner = service.calls[-1][3]["request_data"]["owner"]  # type: ignore[index]
    r = await api.patch(
        f"/v1/bots/{bot['id']}/voice/offer",
        json={
            "pc_id": "pc-1",
            "candidates": [
                {
                    "candidate": "candidate:1 1 udp 1 1.2.3.4 5 typ host",
                    "sdp_mid": "0",
                    "sdp_mline_index": 0,
                }
            ],
        },
    )
    assert r.status_code == 200
    method, _, _, body = service.calls[-1]
    assert method == "PATCH"
    assert body is not None and body["owner"] == owner and body["pc_id"] == "pc-1"


async def test_another_organizations_bot_gets_no_call(
    api: httpx.AsyncClient, service: FakeVoiceService
) -> None:
    bot = (await api.post("/v1/bots", json={"name": "Talker"})).json()
    r = await api.post(
        f"/v1/bots/{bot['id']}/voice/offer",
        json={"sdp": "v=0", "type": "offer"},
        headers={ORG_HEADER: str(uuid.uuid4())},
    )
    assert r.status_code == 404
    assert all(c[0] != "POST" for c in service.calls)
