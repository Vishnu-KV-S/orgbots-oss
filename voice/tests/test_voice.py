"""The voice service's own logic, without models, network or a call."""

from __future__ import annotations

import base64
import hashlib
import hmac

import numpy as np
from fastapi.testclient import TestClient

from orgbots_voice.app import create_app
from orgbots_voice.bridge import ReplyState, _last_user_text, speakable
from orgbots_voice.config import Settings
from orgbots_voice.ice import coturn_credentials
from orgbots_voice.robot import DEFAULT_STYLE, STYLES, StyledVoice, style_id
from orgbots_voice.speech import DEFAULT_VOICE, spoken, voice_id

# --- the robot voice ------------------------------------------------------------------


def _tone(seconds: float = 1.0, rate: int = 24_000) -> np.ndarray:
    t = np.arange(int(seconds * rate)) / rate
    return (0.5 * np.sin(2 * np.pi * 220 * t)).astype(np.float32)


def _speechlike(seconds: float = 1.0, rate: int = 24_000) -> np.ndarray:
    """A voiced sound whose pitch glides, as speech does, with its harmonics."""
    t = np.arange(int(seconds * rate)) / rate
    f0 = 190 + 40 * np.sin(2 * np.pi * 1.5 * t)
    phase = 2 * np.pi * np.cumsum(f0) / rate
    return (0.3 * np.sin(phase) + 0.15 * np.sin(2 * phase) + 0.08 * np.sin(3 * phase)).astype(np.float32)


def _pitch_track(x: np.ndarray, rate: int = 24_000) -> np.ndarray:
    import pyworld

    d = x.astype(np.float64)
    f0, t = pyworld.dio(d, rate, frame_period=5.0)
    f0 = pyworld.stonemask(d, f0, t, rate)
    return f0[f0 > 0]


def test_natural_is_kokoros_own_voice_in_the_room() -> None:
    """Natural keeps the voice's own pitch; only the room is added."""
    x = _speechlike()
    out = StyledVoice("natural", 24_000).process(x)
    assert out.size == x.size
    assert not np.array_equal(out, x)  # the room
    assert abs(np.median(_pitch_track(out)) - np.median(_pitch_track(x))) / np.median(_pitch_track(x)) < 0.03


def test_every_robot_keeps_the_length_and_stays_in_range() -> None:
    x = _speechlike()
    for style in STYLES:
        out = StyledVoice(style["id"], 24_000).process(x)
        assert out.size == x.size, style["id"]
        assert np.isfinite(out).all() and np.abs(out).max() <= 1.0, style["id"]
        assert np.sqrt(np.mean(out**2)) > 0.02, style["id"]  # still a voice, not silence


def test_the_flat_robots_hold_one_pitch_and_the_droids_hop() -> None:
    x = _speechlike(1.5)
    spoken_pitch = _pitch_track(x)
    flat = _pitch_track(StyledVoice("ai", 24_000).process(x))
    # The voice glides; the AI robot holds steady, a little higher than the voice.
    assert np.std(flat) < 0.25 * np.std(spoken_pitch)
    assert np.median(flat) > np.median(spoken_pitch)
    # The droid sits on whole-tone notes from its own base, hopping rather than gliding:
    # most of the time its pitch is right on a note (measured before the room, whose echo
    # blurs each hop).
    droid = StyledVoice("droid", 24_000)
    stepped = _pitch_track(droid._rebuild(x, stepped=True))
    semis = 12 * np.log2(stepped / droid._base)
    on_a_note = np.abs(semis / 2 - np.round(semis / 2)) * 2 < 0.35
    assert on_a_note.mean() > 0.8
    assert np.unique(np.round(semis[on_a_note])).size >= 2  # more than one note


def test_the_robot_keeps_its_pitch_from_sentence_to_sentence() -> None:
    voice = StyledVoice("ai", 24_000)
    first = _pitch_track(voice.process(_speechlike(1.0)))
    # A second sentence, spoken lower: the robot still holds the call's pitch.
    t = np.arange(24_000) / 24_000
    lower = (0.3 * np.sin(2 * np.pi * 150 * t) + 0.1 * np.sin(2 * np.pi * 300 * t)).astype(np.float32)
    second = _pitch_track(voice.process(lower))
    assert abs(np.median(second) - np.median(first)) / np.median(first) < 0.03


def test_choices_fall_back_to_the_defaults() -> None:
    assert voice_id("bm_george") == "bm_george"
    assert voice_id("not-a-voice") == DEFAULT_VOICE
    assert voice_id(None) == DEFAULT_VOICE
    assert style_id("droid") == "droid"
    assert style_id("loud") == DEFAULT_STYLE == "natural"
    assert style_id(None) == DEFAULT_STYLE


# --- what is read aloud ---------------------------------------------------------------


def test_markdown_and_links_are_not_read_out() -> None:
    assert (
        spoken("**Done.** See [the report](https://x.y/z) or https://a.b")
        == "Done. See the report or (a link)"
    )
    assert spoken("Run:\n```\nls -la\n```\nthen wait.") == "Run: (code) then wait."


def test_a_code_block_being_written_is_held_back() -> None:
    assert speakable("Here it is: ```py\nprint(1)") == "Here it is:"
    assert speakable("Here: ```x``` done") == "Here: (code) done"


def test_the_last_thing_the_person_said_is_the_turn() -> None:
    messages = [
        {"role": "user", "content": "first"},
        {"role": "assistant", "content": "ok"},
        {"role": "user", "content": [{"type": "text", "text": "second"}, {"type": "text", "text": "part"}]},
    ]
    assert _last_user_text(messages) == "second part"
    assert _last_user_text([]) == ""


# --- following the reply --------------------------------------------------------------


def _draft(text: str, *, run: str = "r1", step: int = 1, kind: str = "reply") -> dict[str, object]:
    return {"run_id": run, "step": step, "kind": kind, "text": text}


def test_a_draft_is_spoken_as_it_grows_and_the_message_finishes_it() -> None:
    state = ReplyState(runs={"r1"})
    assert state.draft(_draft("Octopuses have")) == "Octopuses have"
    assert state.draft(_draft("Octopuses have three hearts.")) == " three hearts."
    assert state.draft(_draft("Octopuses have three hearts.")) == ""
    rest = state.landed({"run_id": "r1", "content": "Octopuses have three hearts. And blue blood."})
    assert rest == " And blue blood."
    # Finished: a late draft of that step isn't spoken again.
    assert state.draft(_draft("Octopuses have three hearts. And blue blood. More")) == ""


def test_drafts_of_other_runs_and_kinds_are_not_spoken() -> None:
    state = ReplyState(runs={"r1"})
    assert state.draft(_draft("someone else's", run="r2")) == ""
    assert state.draft(_draft("thinking", kind="think")) == ""
    assert state.draft(_draft("Which file?", kind="ask_user")) == "Which file?"


def test_a_reply_without_a_draft_is_spoken_whole() -> None:
    state = ReplyState()
    assert (
        state.landed({"run_id": "routine", "content": "Your **meeting** is at 3."}) == "Your meeting is at 3."
    )


def test_a_rewritten_draft_waits_for_the_message() -> None:
    state = ReplyState(runs={"r1"})
    state.draft(_draft("The answer is five"))
    assert state.draft(_draft("Sorry, the answer is four")) == ""
    assert (
        state.landed({"run_id": "r1", "content": "Sorry, the answer is four."})
        == "Sorry, the answer is four."
    )


def test_talking_over_the_bot_drops_the_rest_of_what_it_was_saying() -> None:
    state = ReplyState(runs={"r1"})
    state.draft(_draft("Fact one."))
    state.interrupt()
    assert state.draft(_draft("Fact one. Fact two.")) == ""
    assert state.landed({"run_id": "r1", "content": "Fact one. Fact two."}) == ""
    # The next step (the answer to what the person said instead) is spoken.
    assert state.draft(_draft("Four.", step=2)) == "Four."


# --- relays and the service's door ------------------------------------------------------


def test_coturn_credentials_follow_its_rest_scheme() -> None:
    user, password = coturn_credentials("secret", ttl=60, now=1000)
    assert user == "1060:orgbots-voice"
    expected = base64.b64encode(hmac.new(b"secret", user.encode(), hashlib.sha1).digest()).decode()
    assert password == expected


def _app() -> TestClient:
    # Not entered as a context manager: the lifespan (loading the models) doesn't run.
    return TestClient(create_app(Settings(secret="s3", stun_urls="", cf_turn_key_id="", turn_urls="")))


def test_only_orgbots_may_start_a_call() -> None:
    http = _app()
    r = http.post(
        "/offer", json={"sdp": "v=0", "type": "offer", "request_data": {"bot_id": "b", "owner": "o"}}
    )
    assert r.status_code == 403
    r = http.post(
        "/offer",
        headers={"X-Voice-Secret": "wrong"},
        json={"sdp": "v=0", "type": "offer", "request_data": {"bot_id": "b", "owner": "o"}},
    )
    assert r.status_code == 403


def test_a_call_is_refused_while_the_models_load() -> None:
    r = _app().post(
        "/offer",
        headers={"X-Voice-Secret": "s3"},
        json={"sdp": "v=0", "type": "offer", "request_data": {"bot_id": "b", "owner": "o"}},
    )
    assert r.status_code == 503


def test_someone_elses_call_cant_be_renegotiated_or_given_candidates() -> None:
    http = _app()
    headers = {"X-Voice-Secret": "s3"}
    r = http.post(
        "/offer",
        headers=headers,
        json={"sdp": "v=0", "type": "offer", "pc_id": "pc-x", "request_data": {"bot_id": "b", "owner": "o"}},
    )
    assert r.status_code == 404
    r = http.patch("/offer", headers=headers, json={"pc_id": "pc-x", "owner": "o", "candidates": []})
    assert r.status_code == 404


# --- the room ---------------------------------------------------------------------------


def test_the_room_is_subtle_and_rings_on() -> None:
    from orgbots_voice.robot import Room

    room = Room(24_000)
    click = np.zeros(24_000, dtype=np.float32)
    click[0] = 1.0
    out = room.process(click)
    assert np.isfinite(out).all()
    assert out[0] == 1.0  # the dry voice is untouched
    tail = np.abs(out[1:])
    assert 0 < tail.max() < 0.2  # an echo of the room, well under the voice
    assert np.abs(out[12_000:]).max() < np.abs(out[:12_000][1:]).max()  # and it dies away


def test_the_room_in_chunks_is_the_room_whole() -> None:
    from orgbots_voice.robot import Room

    x = _tone(0.6)
    whole = Room(24_000).process(x)
    chunked = Room(24_000)
    parts = np.concatenate([chunked.process(x[i : i + 1700]) for i in range(0, x.size, 1700)])
    assert np.abs(whole - parts).max() < 1e-5


def test_there_are_mens_and_womens_voices() -> None:
    from orgbots_voice.speech import VOICES

    genders = {v["gender"] for v in VOICES}
    assert genders == {"female", "male"}
    assert len({v["id"] for v in VOICES}) == len(VOICES)


# --- a turn the bot refuses -----------------------------------------------------------


class _Refusing:
    async def say(self, text: str) -> dict[str, object]:
        return {"message_id": "m", "run_id": None, "admitted": False, "refusal_reason": "Out of credit"}


class _Admitting:
    async def say(self, text: str) -> dict[str, object]:
        return {"message_id": "m", "run_id": "r9", "admitted": True}


def _told(client: object) -> list[dict[str, object]]:
    import asyncio

    from orgbots_voice.bridge import OrgbotsBridge

    bridge = OrgbotsBridge(client)  # type: ignore[arg-type]
    told: list[dict[str, object]] = []

    async def tell(data: dict[str, object]) -> None:
        told.append(data)

    bridge._tell = tell  # type: ignore[method-assign]
    asyncio.run(bridge._say("hello"))
    return told


def test_a_refused_turn_says_why_and_is_not_sent() -> None:
    assert _told(_Refusing()) == [{"type": "refused", "message": "Out of credit"}]


def test_an_admitted_turn_is_followed_by_its_run() -> None:
    assert _told(_Admitting()) == [{"type": "sent", "text": "hello"}]
