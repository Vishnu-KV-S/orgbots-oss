"""The ledger (`domain.ledger`): a bot is shown what it already sent, and is not let
send it twice.

The story behind every test here: asked to post six videos one by one, a bot posted the
first one three times. Each approval started a new run that knew its plan and nothing
it had done; the page said "Posting…" and showed no post; so it uploaded the same file
and pressed Post again — and "Always allow" on the first Post let every later one go.

The pure rules first, then the graph against a small composer site (no computer, no
model: `tests.test_bots`' fakes).
"""

from __future__ import annotations

import datetime as dt
import uuid
from typing import Any

from runtime.domain import ledger
from runtime.domain.bots import BotRule, BotStep, take_up, working_memory
from tests.test_bot_connectors import AppGateway, FakeApps
from tests.test_bots import FakeBots, ScriptedModel, _Bot, _Ctx, _Node, _Org, _Result, _turn

NOW = dt.datetime(2026, 12, 12, 7, 30, tzinfo=dt.UTC)
SITE = "facebook.com"
PATH = "/post/create"
SHOWREEL = "/attachments/2026-12-12/showreel.mp4"
MOTION = "/attachments/2026-12-12/tile-motion.mp4"

POST = {"tag": "div", "role": "button", "label": "Post"}
CAPTION = {"tag": "div", "role": "textbox", "label": "Describe your post"}
LONG = "Real-time motion graphics, built in the Designer and rendered live."


def _ago(minutes: float) -> dt.datetime:
    return NOW - dt.timedelta(minutes=minutes)


def _sent(minutes: float, *given: ledger.Given, path: str = PATH, **more: Any) -> ledger.Entry:
    return ledger.Entry(
        kind="sent",
        at=_ago(minutes),
        site=SITE,
        path=path,
        control="Post",
        given=given,
        key=ledger.send_key(SITE, path, "Post", "", given),
        **more,
    )


def _given(minutes: float, *given: ledger.Given) -> ledger.Entry:
    return ledger.Entry(kind="given", at=_ago(minutes), site=SITE, path=PATH, given=given)


def _repeat(entries: list[ledger.Entry], *given: ledger.Given, **where: Any) -> Any:
    place = {"site": SITE, "path": PATH, "control": "Post", **where}
    return ledger.repeat(entries, given=given, now=NOW, **place)


# --- the rules ---------------------------------------------------------------------------


def test_a_site_is_named_by_where_one_account_posts() -> None:
    assert ledger.site_of("https://www.facebook.com/post/create") == "facebook.com"
    assert ledger.site_of("https://business.facebook.com/latest") == "facebook.com"
    assert ledger.site_of("https://www.bbc.co.uk/news") == "bbc.co.uk"
    assert ledger.site_of("http://127.0.0.1:8020/x") == "127.0.0.1"
    assert ledger.site_of("tracker") == "tracker", "a connected app, by its name"
    assert ledger.path_of("https://www.facebook.com/profile.php?id=61#top") == "/profile.php?id=61"


def test_what_counts_as_the_press_that_sends() -> None:
    click = {"type": "click", "element": 3}
    assert ledger.sends(click, POST), "by what the button says, whatever the bot thought"
    assert not ledger.sends(click, {"tag": "div", "role": "tab", "label": "Feed"})
    assert ledger.sends(click, {"tag": "div", "label": "Feed"}, sensitive=True)
    assert not ledger.sends(click, {**POST, "disabled": True}, sensitive=True)
    # Buttons that matter but send nothing, or only make ready: written down as a send,
    # they would make the real one look like a repeat.
    for label in ("Cancel", "Save as draft", "Add photos or videos", "Add more", "Preview post"):
        assert not ledger.sends(click, {"tag": "div", "role": "button", "label": label}), label
    for label in ("Share now", "Send", "Place order", "Publish", "Schedule"):
        assert ledger.sends(click, {"tag": "div", "role": "button", "label": label}), label
    assert ledger.sends(click, {"tag": "button", "type": "submit", "label": "Next"})
    assert not ledger.sends(click, {"tag": "button", "type": "submit", "label": "Search"})
    enter = {"type": "type", "element": 2, "text": "hello there", "submit": True}
    assert ledger.sends(enter, {"tag": "textarea", "label": "Message"})
    assert not ledger.sends(enter, {"tag": "input", "type": "search", "label": "Search Facebook"})
    assert not ledger.sends({**enter, "submit": False}, CAPTION)
    press = {"type": "press", "key": "Enter"}
    assert ledger.sends(press, None, waiting=True) and not ledger.sends(press, None)
    assert not ledger.sends({"type": "upload", "element": 1, "paths": [SHOWREEL]}, None)


def test_a_file_is_the_same_by_its_bytes_or_path_never_by_its_name() -> None:
    one = ledger.given_file(SHOWREEL, sha="abc")
    assert one.show == "showreel.mp4" and one.ident == "sha:abc"
    other_day = ledger.given_file("/attachments/2026-12-13/showreel.mp4", sha="def")
    sent = [_sent(6, one)]
    assert _repeat(sent, one).why == "showreel.mp4 already went out"
    assert _repeat(sent, other_day) is None, "two videos with one name are two videos"
    # With no digest (a /workspace file the computer opened), the full path stands in.
    assert ledger.given_file("/workspace/a/clip.mp4") != ledger.given_file("/workspace/b/clip.mp4")
    action = {"type": "upload", "element": 1, "paths": [SHOWREEL]}
    told = [{"path": SHOWREEL, "bytes": 10, "sha": "abc"}]
    assert ledger.gives(action, None, told) == (one,)
    assert ledger.gives(action, None)[0].ident == f"path:{SHOWREEL}"


def test_the_same_file_to_the_same_site_is_a_repeat_from_any_composer() -> None:
    showreel = ledger.given_file(SHOWREEL, sha="abc")
    motion = ledger.given_file(MOTION, sha="def")
    sent = [_sent(6, showreel)]
    assert _repeat(sent, showreel).firm, "from the same page: the person's to decide"
    # From another page of the site it may be another place they asked for: the bot is
    # told once, with the facts, and then it is its call.
    again = _repeat(sent, showreel, path="/groups/42", control="Share now")
    assert again is not None and again.of is sent[0] and not again.firm
    assert "Another place your person asked for?" in ledger.held_line(again, NOW)
    # With both to choose from, the send from this very page is the one it repeats.
    both = [_sent(9, showreel, path="/groups/42"), _sent(6, showreel)]
    assert _repeat(both, showreel).firm and _repeat(both, showreel).of is both[1]
    assert _repeat(sent, motion) is None, "the next file is the next post"
    assert _repeat(sent, showreel, site="linkedin.com") is None, "another site is another post"
    # A new caption does not make the same video a new post.
    caption = ledger.given_text(LONG, CAPTION)
    assert caption is not None and _repeat(sent, showreel, caption) is not None
    # Yesterday's post is not today's repeat — nor is the one asked for every morning.
    assert _repeat([_sent(60 * 23.9, showreel)], showreel) is None
    assert _repeat([_sent(60 * 19, showreel)], showreel) is not None


def test_a_second_press_with_nothing_new_is_the_first_send_again() -> None:
    showreel = ledger.given_file(SHOWREEL, sha="abc")
    echo = _repeat([_sent(1, showreel)])
    assert echo is not None and echo.why == "nothing new was given to the page since"
    assert echo.given == (showreel,), "what it would send is what the first one sent"
    assert echo.key == ledger.send_key(SITE, PATH, "Post", "", (showreel,))
    assert _repeat([_sent(11, showreel)]) is None, "later, the page has moved on"
    assert _repeat([_sent(1, showreel)], control="Next") is None, "another button"
    # An option picked in between is not a new post; a short message typed is.
    option = ledger.Given(kind="option", ident="o", show="Public", weak=True)
    assert _repeat([_sent(1, showreel)], option) is not None
    ok = ledger.given_text("ok", CAPTION)
    assert ok is not None and _repeat([_sent(1, showreel)], ok) is None
    # A queue of "Approve" presses, a log-in tried again: nothing real was sent with
    # the first, so there is nothing for the second to repeat.
    short = ledger.given_text("jane", {"label": "Username"})
    assert short is not None and short.weak
    assert _repeat([_sent(1)]) is None and _repeat([_sent(1, short)]) is None


def test_the_same_words_twice_are_a_repeat_only_when_they_mean_something() -> None:
    said = ledger.given_text(LONG, CAPTION)
    assert said is not None and not said.weak
    sent = [_sent(6, said)]
    assert _repeat(sent, said).why == "the same text already went out"
    assert _repeat(sent, ledger.given_text(LONG + " Now in 4K.", CAPTION)) is None
    assert _repeat(sent, said, path="/groups/42") is None, "the same words somewhere else"
    # "Thanks!" under five posts is five comments: the field's row tells them apart.
    reply = "Thank you so much for sharing this!"
    under_ana = ledger.given_text(reply, {"label": "Write a comment", "near": "Ana's post"})
    under_raj = ledger.given_text(reply, {"label": "Write a comment", "near": "Raj's post"})
    assert _repeat([_sent(2, under_ana)], under_raj) is None
    assert _repeat([_sent(2, under_ana)], under_ana) is not None
    # "yes" twice is two answers.
    yes = ledger.given_text("yes", CAPTION)
    assert yes is not None and _repeat([_sent(2, yes)], yes) is None
    # What is typed in a search box, or a secret, is not given to anybody.
    typed = {"type": "type", "element": 9, "text": LONG}
    assert ledger.gives(typed, {"tag": "input", "type": "search", "label": "Search"}) == ()
    assert ledger.gives({**typed, "secret": True}, CAPTION) == ()


def test_what_waits_in_a_site_is_what_was_given_since_its_last_send() -> None:
    showreel = ledger.given_file(SHOWREEL, sha="abc")
    motion = ledger.given_file(MOTION, sha="def")
    held = ledger.Entry(kind="held", at=_ago(3), site=SITE, key="k")
    assert ledger.waiting([_given(9, showreel)], SITE, NOW) == (showreel,)
    assert ledger.waiting([_given(9, showreel), _sent(8, showreel)], SITE, NOW) == ()
    assert ledger.waiting([_given(9, showreel)], "linkedin.com", NOW) == ()
    assert ledger.waiting([_given(90, showreel)], SITE, NOW) == (), "an hour on, it is gone"
    # Held back, it still waits — pressing again is the same repeat, for the person…
    assert ledger.waiting([_given(4, showreel), held], SITE, NOW) == (showreel,)
    # …until the bot gives the site the next thing: then it has moved on.
    moved_on = [_given(4, showreel), held, _given(2, motion)]
    assert ledger.waiting(moved_on, SITE, NOW) == (motion,)


def test_a_hold_is_remembered_once_per_send_it_repeats() -> None:
    first = _sent(6, ledger.given_file(SHOWREEL, sha="abc"))
    held = ledger.Entry(kind="held", at=_ago(3), site=SITE, key="k")
    assert ledger.held([first, held], "k", first.at)
    assert not ledger.held([first, held], "other", first.at)
    assert not ledger.held([held], "k", _ago(1)), "a hold from before that send does not count"


def test_what_the_page_said_next_and_how_it_reads() -> None:
    before = "URL: x\n\nInteractive elements:\n[3] button 'Post'\n\nVisible text:\nCreate post"
    shared = before + "\nYour post has successfully been shared with EVERYONE"
    assert ledger.notice(before, shared) == "Your post has successfully been shared with EVERYONE"
    assert ledger.notice(shared, shared) == "", "only what is new"
    assert ledger.notice(before, before + "\nAeonCast\n42 followers") == ""
    assert ledger.answer("Your post has successfully been shared") == "taken"
    assert ledger.answer("Posting…") == "taken"
    assert ledger.answer("Something went wrong. Try again.") == "unsure"
    assert ledger.answer("Caption is required") == "refused"
    assert ledger.answer("") == "taken"


def test_the_record_as_the_bot_reads_it() -> None:
    showreel = ledger.given_file(SHOWREEL, sha="abc")
    motion = ledger.given_file(MOTION, sha="def")
    assert ledger.render([], NOW) == []
    assert ledger.render([_given(3, showreel)], NOW) == [], "nothing has gone out yet"
    lines = ledger.render(
        [
            _sent(30, showreel, after="Your post has been shared"),
            _sent(5, sure=False),
            _given(2, motion),
        ],
        NOW,
    )
    assert lines[0].startswith("ALREADY DONE")
    assert "pressed “Post” on facebook.com with showreel.mp4, 30 min ago" in lines[1]
    assert "the page then showed (untrusted): “Your post has been shared”" in lines[1]
    assert "MAY or may not have happened" in lines[2]
    assert lines[3] == "  (given to facebook.com since, not sent yet: tile-motion.mp4)"
    # A log-in or a one-word message nobody flagged is kept, not recited.
    name = ledger.given_text("jane", {"label": "Username"})
    assert ledger.render([_sent(2, name, quiet=True)], NOW) == []
    call = ledger.Entry(kind="call", at=_ago(1), site="gmail", control="send", show="gmail.send()")
    assert ledger.render([call], NOW)[1] == "- called gmail.send(), 60s ago"
    stored = ledger.entry("sent", site=SITE, path=PATH, control="Post", given=(showreel,), key="k")
    (back,) = ledger.read([(NOW, stored)])
    assert back.given == (showreel,) and back.sure and back.control == "Post"
    assert ledger.read([(NOW, {"no": "kind"})]) == []


def test_a_parked_turn_keeps_its_log_and_request_as_well_as_its_plan() -> None:
    log = ["1. open the Page → ok", "2. upload showreel.mp4 → ok"]
    ask = {"goal": "Post six videos", "must": ["each its own post"]}
    working = working_memory(["[>] showreel"], "notes", log, ask)
    carry: dict[str, Any] = {}
    steps: list[str] = []
    mine: dict[str, Any] = {}
    take_up(working, carry, steps, mine)
    assert steps == log and mine == ask
    assert carry == {"plan": ["[>] showreel"], "notes": "notes", "ask": ask}
    # A card parked before this was kept gives back what it always did.
    old_steps: list[str] = []
    take_up({"plan": ["a"], "notes": "n"}, carry, old_steps, mine)
    assert old_steps == [] and mine == ask and carry["plan"] == ["a"]


# --- the graph ---------------------------------------------------------------------------


class Composer:
    """A site with one composer — a drop zone, a caption box, a Post button — that
    posts whatever it holds when Post is pressed and then, like the real one, shows no
    post anywhere: only "Posting…". Nothing on it tells a bot what it has posted."""

    def __init__(self) -> None:
        self.url = "https://www.facebook.com/post/create"
        self.calls: list[dict[str, Any]] = []
        self.holds: list[str] = []
        self.caption = ""
        self.posts: list[tuple[list[str], str]] = []
        self.notice = ""
        self.says_after_post = "Posting…"

    def _page(self) -> dict[str, Any]:
        text = "\n".join(["Create post", *[f"1 video: {name}" for name in self.holds], self.notice])
        return {
            "ok": True,
            "url": self.url,
            "title": "Create post | Facebook",
            "controller": "bot",
            "rendered": f"URL: {self.url}\n\nInteractive elements:\n(…)\n\nVisible text:\n{text}",
            "elements": [
                {"id": 1, "tag": "div", "role": "button", "label": "Add photos or videos"},
                {"id": 2, **CAPTION},
                {"id": 3, **POST},
            ],
        }

    async def execute(self, ctx, call):  # type: ignore[no-untyped-def]
        self.calls.append({"tool": call.tool, **call.args})
        extra: dict[str, Any] = {}
        if call.tool == "browser.act@1":
            action = call.args["action"]
            assert not {"ledger", "working", "target", "rule"} & set(action), (
                "what a card carries for the runtime must not reach the computer"
            )
            self.notice = ""
            if action["type"] == "upload":
                self.holds += [p.rsplit("/", 1)[-1] for p in action["paths"]]
                extra["files"] = [
                    {"path": p, "bytes": 10, "sha": f"sha-of-{p}"} for p in action["paths"]
                ]
            elif action["type"] == "type" and action["element"] == 2:
                self.caption = action["text"]
            elif action["type"] == "click" and action["element"] == 3:
                self.posts.append((list(self.holds), self.caption))
                self.holds, self.caption = [], ""
                self.notice = self.says_after_post
        return _Result({**self._page(), **extra})


ALWAYS = (
    BotRule("upload", "facebook.com", "allow"),
    BotRule("click:post", "facebook.com", "allow"),
)
"""What the person had allowed for good: uploads to the site, and its Post button."""


def _upload(path: str) -> dict[str, Any]:
    return {"thought": "Attach the video", "action": "upload", "element": 1, "path": path}


PRESS_POST = {"thought": "Post it", "action": "click", "element": 3, "sensitive": True}
REPLY = {"thought": "Done", "action": "reply", "text": "Done."}


def _acts(site: Composer) -> list[str]:
    return [c["action"]["type"] for c in site.calls if c["tool"] == "browser.act@1"]


async def test_the_same_video_is_not_posted_twice_and_the_next_one_is() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot, rules=ALWAYS)
    site = Composer()
    model = ScriptedModel(
        [
            _upload(SHOWREEL),
            PRESS_POST,
            # "The Page shows no post, so it did not go through": the same file, again.
            _upload(SHOWREEL),
            PRESS_POST,
            PRESS_POST,
        ]
    )
    out = await _turn(_Node(_Ctx(), site, model, _Org(bots)), bot.id, screen=True)

    assert site.posts == [(["showreel.mp4"], "")], "one post, whatever was always allowed"
    assert _acts(site) == ["upload", "click", "upload"], "neither repeat reached the page"
    # Giving the file again is said at once, before any press.
    assert "NOTE: this already went out" in model.prompts[3]
    # The first press is held back and the bot is told what the record says…
    assert (
        "NOT DONE: you already pressed “Post” on facebook.com with showreel.mp4"
        in (model.prompts[4])
    )
    assert "Trying this again will ask your person" in model.prompts[4]
    # …and its second try is its person's to decide, with the reason on the card.
    assert out["status"] == "awaiting_approval"
    (pending,) = bots.pendings.values()
    assert pending.reason.startswith("this looks like a repeat — it already pressed “Post”")
    assert "showreel.mp4 already went out" in pending.reason
    assert pending.action["rule"] == "click:post", "“Always allow” here stays the button's"
    # What the record holds, on the activity lines of the steps that did it.
    kinds = [e.kind for e in await bots.ledger(bot.id)]
    assert kinds == ["given", "sent", "given", "held"]

    # A later run — a new one, as after any approval — is shown the record, and the
    # next video goes out without anybody being asked. (The bot has been to look at the
    # Page meanwhile, and the composer it comes back to is an empty one.)
    site.holds = []
    later = ScriptedModel([_upload(MOTION), PRESS_POST, REPLY])
    await _turn(_Node(_Ctx(), site, later, _Org(bots)), bot.id, screen=True)
    assert "ALREADY DONE" in later.prompts[0]
    assert "pressed “Post” on facebook.com with showreel.mp4" in later.prompts[0]
    assert "the page then showed (untrusted): “Posting…”" in later.prompts[0]
    assert "NOTE: this already went out" not in later.prompts[1]
    assert site.posts == [(["showreel.mp4"], ""), (["tile-motion.mp4"], "")]
    assert len(bots.pendings) == 1, "nothing new to approve"


async def test_pressing_post_again_while_it_is_still_posting_is_held_back() -> None:
    """The page says "Posting…" and the button is still there: an impatient second
    press, with nothing new given, would be the same post again."""
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot, rules=ALWAYS)
    site = Composer()
    model = ScriptedModel([_upload(SHOWREEL), PRESS_POST, PRESS_POST, REPLY])
    await _turn(_Node(_Ctx(), site, model, _Org(bots)), bot.id, screen=True)
    assert len(site.posts) == 1
    assert "nothing new was given to the page since" in model.prompts[3]


async def test_an_approved_repeat_goes_out_and_is_written_down() -> None:
    """The person may well want it twice: their yes sends it, and the record says so."""
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot, rules=ALWAYS)
    site = Composer()
    model = ScriptedModel(
        [_upload(SHOWREEL), PRESS_POST, _upload(SHOWREEL), PRESS_POST, PRESS_POST]
    )
    await _turn(_Node(_Ctx(), site, model, _Org(bots)), bot.id, screen=True)
    (pending,) = bots.pendings.values()
    pending.status = "allowed"
    resumed = ScriptedModel([REPLY])
    await _turn(_Node(_Ctx(), site, resumed, _Org(bots)), bot.id, resume_pending_id=str(pending.id))
    assert [files for files, _ in site.posts] == [["showreel.mp4"], ["showreel.mp4"]]
    sent = [e for e in await bots.ledger(bot.id) if e.kind == "sent"]
    assert len(sent) == 2 and sent[0].key == sent[1].key


async def test_a_resumed_turn_knows_what_it_did_before_it_asked() -> None:
    """No "always allow": the upload and the Post each wait for the person, and each
    yes starts a new run. That run used to know its plan and not one step it had taken;
    the approved step was "click [3]" to it, a number from a page it never saw."""
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    site = Composer()
    request = {"goal": "Post showreel.mp4 on the Page", "must": ["its own post"]}
    first = ScriptedModel([{**_upload(SHOWREEL), "plan": ["[>] showreel"], "request": request}])
    out = await _turn(_Node(_Ctx(), site, first, _Org(bots)), bot.id, screen=True)
    assert out["status"] == "awaiting_approval" and site.holds == []

    (upload,) = bots.pendings.values()
    upload.status = "allowed"
    second = ScriptedModel([PRESS_POST])
    out = await _turn(
        _Node(_Ctx(), site, second, _Org(bots)), bot.id, resume_pending_id=str(upload.id)
    )
    assert out["status"] == "awaiting_approval" and site.holds == ["showreel.mp4"]
    assert "(approved by the person) upload showreel.mp4" in second.prompts[0]
    assert "Goal: Post showreel.mp4 on the Page" in second.prompts[0], "the request, as read"
    assert "[>] showreel" in second.prompts[0]

    post = next(p for p in bots.pendings.values() if p is not upload)
    post.status = "allowed"
    third = ScriptedModel([REPLY])
    await _turn(_Node(_Ctx(), site, third, _Org(bots)), bot.id, resume_pending_id=str(post.id))
    assert site.posts == [(["showreel.mp4"], "")]
    # The whole of what it did, in order, though three runs did it…
    seen = third.prompts[0]
    assert seen.index("upload showreel.mp4") < seen.index(
        "(approved by the person) click [3] 'Post'"
    )
    assert "— the page then showed: “Posting…”" in seen
    # …and the record of what went out, with the file by its bytes.
    assert "pressed “Post” on facebook.com with showreel.mp4" in seen
    (sent,) = [e for e in await bots.ledger(bot.id) if e.kind == "sent"]
    assert sent.given == (ledger.given_file(SHOWREEL, sha=f"sha-of-{SHOWREEL}"),)
    assert sent.after == "Posting…"


async def test_a_denied_step_still_gives_the_turn_its_memory_back() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot)
    site = Composer()
    first = ScriptedModel(
        [{**_upload(SHOWREEL), "plan": ["[>] showreel"], "notes": "Page: AeonCast"}]
    )
    await _turn(_Node(_Ctx(), site, first, _Org(bots)), bot.id, screen=True)
    (upload,) = bots.pendings.values()
    upload.status = "denied"
    second = ScriptedModel([REPLY])
    await _turn(_Node(_Ctx(), site, second, _Org(bots)), bot.id, resume_pending_id=str(upload.id))
    assert "The person DENIED the action" in second.prompts[0]
    assert "[>] showreel" in second.prompts[0] and "Page: AeonCast" in second.prompts[0]


async def test_a_send_the_page_refused_is_not_written_down_and_an_unclear_one_is() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot, rules=ALWAYS)
    site = Composer()
    site.says_after_post = "A caption is required"
    await _turn(
        _Node(_Ctx(), site, ScriptedModel([_upload(SHOWREEL), PRESS_POST, REPLY]), _Org(bots)),
        bot.id,
        screen=True,
    )
    assert [e.kind for e in await bots.ledger(bot.id)] == ["given"], "nothing went out"

    site.says_after_post = "Something went wrong. Try again."
    model = ScriptedModel([PRESS_POST, PRESS_POST, REPLY])
    await _turn(_Node(_Ctx(), site, model, _Org(bots)), bot.id, screen=True)
    sent = [e for e in await bots.ledger(bot.id) if e.kind == "sent"]
    assert len(sent) == 1 and not sent[0].sure
    # Nobody can tell whether it went: the record says so, and trying again is held
    # back — looked into first, then the person's to decide — not retried blind.
    assert "MAY or may not have happened" in model.prompts[1]
    assert "it may or may not have gone through" in model.prompts[2]


async def test_a_consequential_step_waits_while_part_of_the_task_is_a_guess() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot, rules=ALWAYS)
    site = Composer()
    guessed = {
        "goal": "Post showreel.mp4 on the Page",
        "assumed": ["No caption was given — post it without one"],
    }
    model = ScriptedModel(
        [
            {**_upload(SHOWREEL), "request": guessed},
            PRESS_POST,
            # Rewriting the request without the guess does not settle it.
            {**PRESS_POST, "request": {"goal": "Post showreel.mp4 on the Page"}},
            {
                "thought": "Ask about the caption",
                "action": "ask_user",
                "text": "Caption for showreel.mp4: “Our 2026 showreel” — OK, or post without one?",
            },
        ]
    )
    out = await _turn(_Node(_Ctx(), site, model, _Org(bots)), bot.id, screen=True)
    assert site.posts == [] and out["status"] != "awaiting_approval"
    assert "Assumed, not confirmed: No caption was given" in model.prompts[1]
    assert "Ask about them now" in model.prompts[1], "said at once, not when it is half done"
    assert "part of the task is your own guess" in model.prompts[2]
    assert "part of the task is your own guess" in model.prompts[3]
    assert bots.said("bot")[-1].content.startswith("Caption for showreel.mp4")

    # Their answer starts a new turn; the request, read again with it, has no guess left.
    bots.person_says("Yes, use that caption.")
    settled = {"goal": "Post showreel.mp4 on the Page", "must": ["caption: Our 2026 showreel"]}
    caption = {
        "thought": "Write the caption",
        "action": "type",
        "element": 2,
        "text": "Our 2026 showreel",
        "request": settled,
    }
    await _turn(
        _Node(_Ctx(), site, ScriptedModel([caption, PRESS_POST, REPLY]), _Org(bots)),
        bot.id,
        screen=True,
    )
    assert site.posts == [(["showreel.mp4"], "Our 2026 showreel")]


GREETING = "Good morning from AeonCast — we are live at nine today!"
TYPE_GREETING = {"thought": "Write it", "action": "type", "element": 2, "text": GREETING}


async def test_a_routine_may_send_what_its_last_firing_sent_but_not_twice_itself() -> None:
    """The same words every morning are the routine's whole point. Only what one firing
    has itself sent can be a repeat."""
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot, rules=ALWAYS)
    site = Composer()
    earlier = ScriptedModel([TYPE_GREETING, PRESS_POST, REPLY])
    await _turn(_Node(_Ctx(), site, earlier, _Org(bots)), bot.id, screen=True)
    assert site.posts == [([], GREETING)]

    fired = bots.person_says("Post the morning greeting on the Page.")
    fired.payload["routine"] = "Morning post"
    model = ScriptedModel([TYPE_GREETING, PRESS_POST, TYPE_GREETING, PRESS_POST, REPLY])
    await _turn(
        _Node(_Ctx(), site, model, _Org(bots)),
        bot.id,
        screen=True,
        routine_id=str(uuid.uuid4()),
        routine="Morning post",
    )
    assert site.posts == [([], GREETING), ([], GREETING)], "this firing's own, once"
    assert "the same text already went out" in model.prompts[4]
    # Outside a routine the same words are a repeat like any other — and this one was
    # already held back once, so it is the person's to decide.
    asked = ScriptedModel([TYPE_GREETING, PRESS_POST])
    out = await _turn(_Node(_Ctx(), site, asked, _Org(bots)), bot.id, screen=True)
    assert len(site.posts) == 2 and out["status"] == "awaiting_approval"
    (pending,) = bots.pendings.values()
    assert "the same text already went out" in pending.reason


async def test_the_same_file_to_another_place_on_the_site_is_the_bots_call() -> None:
    """To the Page and then to a group: told once that it already went out, the bot
    goes ahead — nobody is asked, and nothing is posted to one place twice."""
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot, rules=ALWAYS)
    site = Composer()
    await _turn(
        _Node(_Ctx(), site, ScriptedModel([_upload(SHOWREEL), PRESS_POST, REPLY]), _Org(bots)),
        bot.id,
        screen=True,
    )
    site.url = "https://www.facebook.com/groups/42"
    model = ScriptedModel([_upload(SHOWREEL), PRESS_POST, PRESS_POST, REPLY])
    out = await _turn(_Node(_Ctx(), site, model, _Org(bots)), bot.id, screen=True)
    assert "NOTE: this already went out" in model.prompts[1]
    assert "Another place your person asked for?" in model.prompts[2]
    assert out["status"] == "replied" and bots.pendings == {}
    assert [files for files, _ in site.posts] == [["showreel.mp4"], ["showreel.mp4"]]


def test_the_request_card_says_what_was_guessed() -> None:
    step = BotStep(
        thought="t",
        action="observe",
        request={"goal": "Post it", "assumed": ["No caption — post without one"]},
    )
    assert step.request is not None and step.request.assumed == ["No caption — post without one"]
    from runtime.domain.bots import render_ask

    assert render_ask(step.request.model_dump(exclude_none=True))[-1] == (
        "Assumed, not confirmed: No caption — post without one"
    )


async def test_the_same_call_to_a_connected_app_is_not_made_twice() -> None:
    """The same email, the same issue, a second time: held back, then the person's."""
    bot = _Bot(id=uuid.uuid4())
    bots = FakeBots(bot, rules=(BotRule("use_connector", "tracker", "allow"),))
    gateway = AppGateway()
    create = {
        "thought": "File it",
        "action": "use_connector",
        "connector": "tracker",
        "tool": "create_issue",
        "args": {"title": "Login broken"},
    }
    other = {**create, "args": {"title": "Sign-up broken"}}
    search = {**create, "tool": "search_issues", "args": {"query": "login"}}
    model = ScriptedModel([create, search, search, create, other, create])
    out = await _turn(_Node(_Ctx(), gateway, model, _Org(bots, connectors=FakeApps())), bot.id)

    made = [c for c in gateway.calls if c.get("gateway") == "connector.call@1"]
    assert [(c["tool"], c["arguments"].get("title")) for c in made] == [
        ("create_issue", "Login broken"),
        ("search_issues", None),
        ("search_issues", None),  # reading twice is nobody's business
        ("create_issue", "Sign-up broken"),  # other arguments are another issue
    ]
    assert "NOT DONE: you already called tracker.create_issue(" in model.prompts[4]
    assert "ALREADY DONE" in model.prompts[1] and "called tracker.create_issue(" in model.prompts[1]
    assert out["status"] == "awaiting_approval"
    (pending,) = bots.pendings.values()
    assert "this looks like a repeat" in pending.reason
    assert "the same call with the same arguments" in pending.reason


async def test_the_record_is_read_back_from_the_conversation_in_postgres(
    uow_factory: Any, organization_id: Any, settings: Any
) -> None:
    """The real service, the real query: entries ride on activity lines, are read back
    oldest first from every chat of the bot, and another bot's are not its own."""
    from runtime.org.bots import BotService
    from runtime.runtime.bots import BotManager
    from runtime.runtime.run_service import RunService

    manager = BotManager(uow_factory, RunService(uow_factory, settings=settings))
    await manager.ensure_organization(organization_id, "ledger")
    social = await manager.create(organization_id, name="Social Media")
    other = await manager.create(organization_id, name="Content")
    service = BotService(uow_factory)
    showreel = ledger.given_file(SHOWREEL, sha="abc")
    given = ledger.entry("given", site=SITE, path=PATH, given=(showreel,))
    sent = ledger.entry(
        "sent", site=SITE, path=PATH, control="Post", given=(showreel,), key="k", after="Posting…"
    )
    run = uuid.uuid4()
    for step, (bot, payload) in enumerate(
        [
            (social, {"action": {"type": "upload"}, "ok": True, "ledger": given}),
            (social, {"action": {"type": "click"}, "ok": True}),
            (social, {"action": {"type": "click"}, "ok": True, "ledger": sent}),
            (other, {"action": {"type": "click"}, "ok": True, "ledger": sent}),
        ]
    ):
        await service.record(
            bot.id, run_id=run, step=step, kind="act", role="activity", content="", payload=payload
        )

    mine = await service.ledger(social.id)
    assert [e.kind for e in mine] == ["given", "sent"]
    assert mine[1].given == (showreel,) and mine[1].after == "Posting…" and mine[1].key == "k"
    assert mine[0].at <= mine[1].at
    now = dt.datetime.now(dt.UTC)
    assert ledger.repeat(mine, site=SITE, path=PATH, control="Post", given=(showreel,), now=now)
    assert [e.kind for e in await service.ledger(other.id)] == ["sent"]
