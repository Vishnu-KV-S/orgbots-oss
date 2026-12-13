"""What a turn knows, and whether it is getting anywhere (`domain.progress`).

A bot asked whether it might post, was told "Yes, post everything", and thirty steps
later had posted nothing: it had opened the same folder five times and argued at almost
every step whether it might. The runtime had dropped what it knew — the answer started a
turn with no plan, notes or steps; what it had read was pushed out after three more
reads — and nothing but a count of 72 steps would have stopped it.

Pure functions first; then the graph, on the fakes from `test_bots.py`.
"""

from __future__ import annotations

import datetime as dt
import uuid
from typing import Any

from runtime.domain import progress
from runtime.domain.bots import BotRule
from runtime.domain.progress import (
    AGAIN,
    IDLE_STOP,
    IDLE_WARN,
    RESULTS_KEEP,
    SINCE,
    advance,
    again,
    answered,
    hold,
    page_sig,
    render_settled,
    settled,
    since,
)
from tests.test_bots import (
    FakeBots,
    ScriptedModel,
    _Bot,
    _Ctx,
    _Message,
    _Node,
    _Org,
    _Result,
    _turn,
)

# --- what was read ---------------------------------------------------------------------------

CHAT = "Mira's recent conversation with your person:\n- (2026-12-10, person) Freeze lifted."
LISTING = "Files in /content (3):\n- /content/a.mp4 (video, 12.0 MB, updated 2m ago by you)"
LISTING_LATER = LISTING.replace("2m ago", "9m ago")


def test_reading_the_same_thing_again_costs_one_place_and_is_marked() -> None:
    held = hold([CHAT, LISTING, LISTING_LATER, LISTING_LATER])
    assert len(held) == 2 and held[0] == CHAT, "the chat is still there"
    assert held[1].splitlines()[0].endswith(AGAIN.strip()), "the listing says it is unchanged"
    assert "9m ago" in held[1], "the newest reading is the one kept"
    assert again([CHAT, LISTING, LISTING_LATER]) and not again([CHAT, LISTING])


def test_a_changed_listing_and_another_window_of_a_file_are_new_results() -> None:
    changed = LISTING + "\n- /content/b.mp4 (video, 3.0 MB, updated just now by you)"
    assert len(hold([LISTING, changed])) == 2 and not again([LISTING, changed])
    first = "/notes/long.md (v1, 400 lines):\n<<<FILE\nlines 1 to 200\nFILE>>>"
    second = "/notes/long.md (v1, 400 lines):\n<<<FILE\nlines 201 to 400\nFILE>>>"
    assert hold([first, second]) == [first, second]


def test_a_command_run_again_with_the_same_output_is_one_result() -> None:
    once = (
        "You ran 'ls /workspace' in the sandbox (exit 0, 0.21s). Output:\n<<<OUTPUT\na\nOUTPUT>>>"
    )
    twice = once.replace("0.21s", "0.19s")
    assert len(hold([once, twice])) == 1


def test_results_are_kept_newest_first_within_a_count_and_a_size() -> None:
    many = [f"You searched the web: question {i}\nanswer {i}" for i in range(9)]
    assert hold(many) == many[-RESULTS_KEEP:]
    big = [f"You searched the web: big {i}\n" + "x" * 6_000 for i in range(4)]
    kept = hold(big)
    assert kept[-1] == big[-1] and sum(len(t) for t in kept) <= progress.RESULTS_CHARS


# --- what is settled -------------------------------------------------------------------------


def _asked(text: str, **payload: Any) -> _Message:
    return _Message("bot", text, {"kind": "ask_user", **payload})


def test_a_question_and_its_answer_are_read_from_the_conversation() -> None:
    conversation = [
        _Message("user", "Post the three videos"),
        _asked("Posting was frozen on Monday. May I post again?"),
        _Message("user", "Yes, post everything"),
        _Message("bot", "On it.", {"kind": "reply"}),
        _asked("Which caption for clip-2?"),
    ]
    (one,) = settled(conversation)
    assert one.question.startswith("Posting was frozen") and one.answer == "Yes, post everything"
    assert one.by == "your person"
    lines = render_settled([one])
    assert lines[0].startswith("SETTLED") and "do not argue it again" in lines[0]
    assert "“Yes, post everything”" in lines[1]
    assert render_settled([]) == []


def test_an_answer_from_another_agent_says_whose_it_is() -> None:
    conversation = [
        _asked("Which Page do I post to?"),
        _Message("user", "The AeonCast Page.", {"from_bot_name": "Mira"}),
    ]
    assert settled(conversation)[0].by == "Mira"


def test_working_memory_is_picked_up_only_from_a_last_line_that_was_answered() -> None:
    working = {"plan": ["[x] look", "[ ] post"], "notes": "3 posts on the Page", "log": ["1. x"]}
    question = _asked("May I post again?", working=working)
    assert answered([question]) is None, "nobody has answered yet"
    assert answered([question, _Message("user", "Yes")]) == working
    done = _Message("bot", "Posted.", {"kind": "reply"})
    assert answered([question, _Message("user", "Yes"), done, _Message("user", "Thanks")]) is None


def test_steps_since_an_answer_are_the_ones_held_against_trying_again() -> None:
    assert since(["1. a", "2. b"]) == ["1. a", "2. b"]
    assert since(["1. a", SINCE, "1. b"]) == ["1. b"]


# --- whether anything is new -----------------------------------------------------------------

PAGE_A = {"url": "https://x.test/a", "elements": [{"id": 1, "tag": "a", "label": "Edit"}]}
PAGE_B = {"url": "https://x.test/b", "elements": [{"id": 4, "tag": "button", "label": "Save"}]}


def test_a_page_is_the_same_page_whatever_numbers_its_elements_have() -> None:
    renumbered = {"url": PAGE_A["url"], "elements": [{"id": 9, "tag": "a", "label": "Edit"}]}
    assert page_sig(PAGE_A) == page_sig(renumbered) != page_sig(PAGE_B)
    assert page_sig({}) == "" and page_sig(None) == ""


def test_a_step_is_new_by_a_new_page_a_new_result_or_a_new_deed() -> None:
    visited, idle = advance([], 0, last="1. click [1] 'Edit' → ok", page=PAGE_A, answers=[])
    assert idle == 0
    # Back and forth between two pages it has seen: each step is one more of nothing.
    visited, idle = advance(visited, idle, last="2. click [4] 'Save' → ok", page=PAGE_B, answers=[])
    assert idle == 0
    visited, idle = advance(visited, idle, last="3. click [1] 'Edit' → ok", page=PAGE_A, answers=[])
    visited, idle = advance(visited, idle, last="4. click [7] 'Save' → ok", page=PAGE_B, answers=[])
    assert idle == 2, "the element's number is not what makes a step new"
    # The same thing read again is not new; a failure is not; waiting is neither.
    visited, idle = advance(
        visited, idle, last="5. listed /content", page=PAGE_B, answers=[LISTING]
    )
    assert idle == 0
    again_ = "6. listed /content: 3 file(s)" + progress.SAME_READ
    visited, idle = advance(visited, idle, last=again_, page=PAGE_B, answers=[LISTING_LATER])
    visited, idle = advance(
        visited, idle, last="7. press ctrl+a → FAILED: x", page=PAGE_B, answers=[LISTING]
    )
    assert idle == 2
    visited, idle = advance(visited, idle, last="8. wait 20s → ok", page=PAGE_B, answers=[LISTING])
    assert idle == 2, "waiting is not being stuck"
    typed = "9. type 'Our showreel' into [3] 'Caption' → ok"
    visited, idle = advance(visited, idle, last=typed, page=PAGE_B, answers=[LISTING])
    assert idle == 0, "something given that was not given before"


# --- the graph -------------------------------------------------------------------------------


class Library:
    """A page that never changes, and a computer that refuses one key."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def execute(self, ctx: Any, call: Any) -> _Result:
        self.calls.append({"tool": call.tool, **call.args})
        page = {
            "ok": True,
            "url": "https://facebook.com/page/posts",
            "title": "Posts",
            "controller": "bot",
            "rendered": "[1] button 'Edit post'",
            "elements": [{"id": 1, "tag": "button", "label": "Edit post"}],
        }
        if call.tool == "browser.act@1" and call.args["action"].get("key") == "F13":
            return _Result({**page, "ok": False, "error": "'F13' is not a key. Use Enter"})
        return _Result(page)


READ_MIRA = {"thought": "Is the freeze lifted?", "action": "read_chat", "bot": "Mira"}
EDIT = {"thought": "Open the editor", "action": "click", "element": 1}
DONE = {"thought": "Done", "action": "reply", "text": "Done."}


def _team() -> tuple[_Bot, FakeBots]:
    bot = _Bot(id=uuid.uuid4(), name="Poster")
    bots = FakeBots(bot)
    mira = _Bot(id=uuid.uuid4(), name="Mira")
    bots.readable = [mira]
    day = dt.datetime(2026, 12, 10, tzinfo=dt.UTC)
    bots.chats[mira.id] = [_Message("user", "The posting freeze is lifted.", created_at=day)]
    return bot, bots


async def test_an_answer_picks_the_work_up_where_the_question_left_it() -> None:
    bot, bots = _team()
    request = {
        "goal": "Post the three videos on the Page",
        "assumed": ["Posting may still be frozen"],
    }
    first = ScriptedModel(
        [
            {
                **READ_MIRA,
                "request": request,
                "plan": ["[x] check the Page", "[ ] post showreel.mp4"],
                "notes": "Page has 3 posts; showreel is the 6-second one",
            },
            {
                "thought": "Ask before posting",
                "action": "ask_user",
                "text": "Posting was frozen on Monday. May I post again?",
            },
        ]
    )
    bots.person_says("Post the three videos")
    out = await _turn(_Node(_Ctx(), Library(), first, _Org(bots)), bot.id, screen=True)
    assert out["kind"] == "ask_user"
    question = bots.said("bot")[-1]
    assert question.payload["working"]["notes"].startswith("Page has 3 posts")

    bots.person_says("Yes, post everything")
    second = ScriptedModel([EDIT, DONE])
    await _turn(_Node(_Ctx(), Library(), second, _Org(bots)), bot.id)
    prompt = second.prompts[0]
    # What it knew: the request, the plan, the notes, the steps, what it had read.
    assert "Post the three videos on the Page" in prompt
    assert "[ ] post showreel.mp4" in prompt and "showreel is the 6-second one" in prompt
    assert "read Mira's conversation" in prompt and "asked: Posting was frozen" in prompt
    assert "The posting freeze is lifted." in prompt, "the chat it read is still held"
    assert "This turn starts with the answer to what you last said" in prompt
    # What is settled: said as settled, and its own guess about it no longer open.
    assert "SETTLED" in prompt
    assert "“Posting was frozen on Monday. May I post again?”" in prompt
    assert "your person answered: “Yes, post everything”" in prompt
    assert "Assumed, not confirmed" not in prompt and "Ask about them now" not in prompt
    # And its screen is where it was: the page is listed, not "closed".
    assert "[1] button 'Edit post'" in prompt and "Your screen: closed" not in prompt


async def test_a_turn_that_is_not_an_answer_starts_clean() -> None:
    bot, bots = _team()
    bots.person_says("Post the three videos")
    first = ScriptedModel([{**DONE, "notes": "old notes", "plan": ["[x] old plan"]}])
    await _turn(_Node(_Ctx(), Library(), first, _Org(bots)), bot.id)
    bots.person_says("Now tidy the drive")
    second = ScriptedModel([DONE])
    await _turn(_Node(_Ctx(), Library(), second, _Org(bots)), bot.id)
    assert "old notes" not in second.prompts[0] and "SETTLED" not in second.prompts[0]


async def test_the_same_read_again_is_said_so_and_pushes_nothing_out() -> None:
    bot, bots = _team()
    bots.person_says("Check whether we may post")
    model = ScriptedModel([READ_MIRA, READ_MIRA, READ_MIRA, DONE])
    await _turn(_Node(_Ctx(), Library(), model, _Org(bots)), bot.id)
    last = model.prompts[-1]
    assert last.count("Mira's recent conversation with your person") == 1
    assert AGAIN.strip() in last
    assert "the SAME as when you last read it" in last, "said on the step's line too"


async def test_the_next_step_is_told_what_the_last_one_was_thinking() -> None:
    bot, bots = _team()
    bots.person_says("Check whether we may post")
    model = ScriptedModel([READ_MIRA, DONE])
    await _turn(_Node(_Ctx(), Library(), model, _Org(bots)), bot.id)
    assert "What you were thinking at your last step" in model.prompts[1]
    assert "Is the freeze lifted?" in model.prompts[1]
    assert "What you were thinking" not in model.prompts[0]


async def test_a_key_that_keeps_failing_is_not_pressed_a_third_time() -> None:
    bot, bots = _team()
    bots.person_says("Replace the caption")
    press = {"thought": "Select all", "action": "press", "key": "F13"}
    model = ScriptedModel([press, press, press, press, press])
    gateway = Library()
    out = await _turn(_Node(_Ctx(), gateway, model, _Org(bots)), bot.id, screen=True)
    pressed = [c for c in gateway.calls if c["tool"] == "browser.act@1"]
    assert len(pressed) == 2, "the third and later tries never reach the computer"
    assert "press F13 NOT RUN — it already failed 2 times" in model.prompts[3]
    assert "is not a key" in model.prompts[3], "with why, in the computer's own words"
    assert out["status"] == "stuck"
    assert "press F13 kept failing" in bots.said("bot")[-1].content


async def test_steps_that_establish_nothing_are_said_so_then_end_the_turn() -> None:
    bot, bots = _team()
    bots.person_says("Edit the showreel caption")
    model = ScriptedModel([EDIT] * (IDLE_STOP + 3))
    out = await _turn(_Node(_Ctx(), Library(), model, _Org(bots)), bot.id, screen=True)

    # Step 1 found the page; every click after it left the bot where it had been.
    assert out["status"] == "stuck" and out["steps"] == IDLE_STOP + 1
    assert len(model.prompts) == IDLE_STOP + 1, "it stopped; the script did not run out"
    assert "STUCK" not in model.prompts[IDLE_WARN]
    warned = model.prompts[IDLE_WARN + 1]
    assert f"STUCK: your last {IDLE_WARN} steps established nothing new" in warned
    said = bots.said("bot")[-1]
    assert f"my last {IDLE_STOP} steps got nowhere" in said.content
    assert said.payload["resume"]["kind"] == "stuck" and said.payload["working"]["log"]

    # "continue" is an answer: the work is picked up, and it has a fresh run at it.
    bots.person_says("continue — use the Edit button in the post's menu")
    again_ = ScriptedModel([EDIT, DONE])
    out = await _turn(_Node(_Ctx(), Library(), again_, _Org(bots)), bot.id)
    assert out["status"] == "replied"
    assert "click [1] 'Edit post'" in again_.prompts[0] and SINCE in again_.prompts[0]
    assert "STUCK" not in again_.prompts[1]


async def test_only_the_most_pressing_nudges_reach_one_prompt() -> None:
    """Each nudge was added for a failure of its own; four at once, pulling four ways,
    are four that go unread. STUCK says all a WARNING about repeating would."""
    from tests.test_bot_web_search import SearchingModel

    bot, bots = _team()
    bots.person_says("Edit the showreel caption")
    guess = {"goal": "Edit the caption", "assumed": ["The first post is the showreel"]}
    search = {"thought": "How?", "action": "web_search", "text": "edit a Facebook caption"}
    steps = [{**EDIT, "request": guess}, search, *([EDIT] * (IDLE_WARN + 2)), DONE]
    model = SearchingModel(steps, searches=1)
    await _turn(_Node(_Ctx(), Library(), model, _Org(bots)), bot.id, screen=True)

    # After the search: a guess still open, and a lesson not yet saved — both are said.
    early = model.prompts[2]
    assert "OPEN — your request lists" in early and "You looked up how to do" in early
    # Stuck as well: the two most pressing are said, and STUCK stands in for WARNING.
    crowded = model.prompts[-1]
    assert "STUCK: your last" in crowded and "OPEN — your request lists" in crowded
    assert "WARNING: you" not in crowded
    assert "You looked up how to do something on the web" not in crowded


async def test_a_new_message_from_the_person_is_news() -> None:
    bot, bots = _team()
    bots.person_says("Edit the showreel caption")

    class Talkative(ScriptedModel):
        async def complete(self, ctx, req, *, work_class, call_site):  # type: ignore[no-untyped-def]
            if len(self.prompts) == IDLE_WARN + 1:
                bots.person_says("It is the second post, not the first")
            return await super().complete(ctx, req, work_class=work_class, call_site=call_site)

    model = Talkative([*([EDIT] * (IDLE_WARN + 3)), DONE])
    bot.turn = 1
    out = await _turn(_Node(_Ctx(), Library(), model, _Org(bots)), bot.id, screen=True, turn=1)
    assert out["status"] == "replied"
    assert "STUCK" in model.prompts[IDLE_WARN + 1]
    assert "STUCK" not in model.prompts[IDLE_WARN + 2], "their message started the count again"


async def test_a_message_that_arrives_as_the_limit_is_reached_is_read_not_cut_off() -> None:
    bot, bots = _team()
    bots.person_says("Edit the showreel caption")

    class Talkative(ScriptedModel):
        async def complete(self, ctx, req, *, work_class, call_site):  # type: ignore[no-untyped-def]
            if len(self.prompts) == IDLE_STOP:
                bots.person_says("It is the second post, not the first")
            return await super().complete(ctx, req, work_class=work_class, call_site=call_site)

    model = Talkative([*([EDIT] * (IDLE_STOP + 1)), DONE])
    bot.turn = 1
    out = await _turn(_Node(_Ctx(), Library(), model, _Org(bots)), bot.id, screen=True, turn=1)
    assert out["status"] == "replied", "the correction was read, not left behind 'I've stopped'"
    assert "It is the second post, not the first" in model.prompts[-1]


class Flaky(Library):
    """A caption box and a Post button whose click goes through, then something after
    it times out."""

    async def execute(self, ctx: Any, call: Any) -> _Result:
        result = await super().execute(ctx, call)
        page = {
            **result.value,
            "rendered": "[1] button 'Post'\n[2] div(role=textbox) 'Caption'",
            "elements": [
                {"id": 1, "tag": "button", "label": "Post"},
                {"id": 2, "tag": "div", "role": "textbox", "label": "Caption"},
            ],
        }
        if call.tool == "browser.act@1" and call.args["action"]["type"] == "click":
            return _Result({**page, "ok": False, "unsure": True, "error": "click timed out"})
        return _Result(page)


async def test_a_send_that_broke_part_way_is_written_down_as_one_that_may_have_gone() -> None:
    bot, bots = _team()
    bots._rules = (BotRule("*", "", "allow"),)  # posting is allowed here
    bots.person_says("Post it")
    caption = {
        "thought": "Caption",
        "action": "type",
        "element": 2,
        "text": "Our 2026 showreel: a year of live shows",
    }
    post = {"thought": "Post", "action": "click", "element": 1, "sensitive": True}
    page = Flaky()
    model = ScriptedModel([caption, post, post, DONE])
    await _turn(_Node(_Ctx(), page, model, _Org(bots)), bot.id, screen=True)

    told = model.prompts[2]
    assert "UNKNOWN: click timed out — it broke part-way and may have gone through" in told
    assert "MAY or may not have happened" in told
    (sent,) = [e for e in await bots.ledger(bot.id) if e.kind == "sent"]
    assert sent.sure is False and "Our 2026 showreel" in sent.given[0].show
    clicks = [c for c in page.calls if c.get("action", {}).get("type") == "click"]
    assert len(clicks) == 1, "pressing Post again is held back, not retried blind"


def test_the_app_is_not_sent_a_turns_working_memory() -> None:
    from runtime.api.bots import _message_view
    from runtime.persistence.repositories.bots import BotMessageRow

    row = BotMessageRow(
        id=uuid.uuid4(),
        seq=3,
        bot_id=uuid.uuid4(),
        role="bot",
        content="May I post again?",
        payload={"kind": "ask_user", "working": {"notes": "x" * 3_000}},
        run_id=None,
        reply_to=None,
        created_at=dt.datetime.now(dt.UTC),
    )
    assert _message_view(row)["payload"] == {"kind": "ask_user"}
