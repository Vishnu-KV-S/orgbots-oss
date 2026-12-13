"""Which model a bot's next step gets — by how hard it is.

    quick  (Flash)             a "hi", waiting on a slow page, a step the bot called easy —
                               the next item of its plan, the control a skill names
    normal (Pro)               everything else, a step after one that did not work, a
                               correction from the person
    think  (Pro, thinking on)  the bot is stuck: in circles, failing again and again, or
                               saying itself the next step is hard

Most of a turn is routine, and paying for the hardest step on every one is waste in one
direction while a stuck bot that never thinks harder is waste in the other: the same
cheap guess, again and again. So each pass is placed from two sources:

- **What happened**, read from the turn itself: an unreadable last decision, going
  round in circles, an action that failed or changed nothing, a person saying "not
  this" — before the turn or into it as it works. Evidence, so it decides upward and
  nothing overrides it downward.
- **The bot's own word** (`BotStep.next_step`): the step before says how hard it
  expects the next to be — it knows "now I just wait" or "I have no idea where this
  lives" better than any rule. It can ask for either tier; quick only when nothing in
  the evidence says otherwise.

Pure: a function of the turn's state, so a test can pin every placement.
"""

from __future__ import annotations

import re
from dataclasses import dataclass

from runtime.domain.bots import CHOSEN_THINK_TIER, CHOSEN_TIER

QUICK = "quick"
THINK = "think"
SEARCH = "search"
"""Not a step's tier: the one a `web_search` call runs on (`search`), whose model
searches the web on its provider's server."""

_SMALL_TALK = re.compile(
    r"^\s*(hi+|hello|hey|yo|thanks|thank you|thx|ty|ok(ay)?|cool|nice|great|got it|"
    r"good (morning|afternoon|evening|night)|bye|see you|👍|🙏)\W*\s*$",
    re.I,
)
_CORRECTION = re.compile(
    r"\b(not (this|that|what)|wrong|again|still|instead|i said|i mean|i meant|didn'?t|"
    r"doesn'?t|isn'?t|aren'?t|why (not|are you|you)|no,|that'?s not)\b",
    re.I,
)
_TROUBLE = ("FAILED", "nothing on the page changed", "NOT DONE", "refused", "could not be read")
_WAITING = ("wait ", "looked at the page again")


@dataclass(frozen=True, slots=True)
class Placement:
    tier: str | None
    """`quick`, `think`, or None for the actor's usual `WORK` profile."""
    reason: str


def place(
    *,
    n: int,
    steps: list[str],
    request: str,
    confused: int = 0,
    repeated: str = "",
    hint: str | None = None,
    has_plan: bool = False,
    check_in: bool = False,
    steered: bool = False,
) -> Placement:
    """The tier for the pass about to decide.

    `steps` is the turn's step log, `request` the latest message from the person (or
    whoever started the turn), `hint` what the previous step said of this one, and
    `steered` that the person has just sent a message into the turn as it worked.
    """
    last = steps[-1] if steps else ""
    if confused:
        # Down, not up: the thinking model on a long page is the one that drifts out of
        # JSON (into `<action>…</action>` tags, every try). A plainer model gets the
        # same step log, with what was wrong, and decides it.
        if confused >= 2:
            return Placement(QUICK, "two decisions in a row could not be read")
        return Placement(None, "the last decision could not be read")
    # Thinking is slow — reasoning at full effort, and a look at the screen first — so
    # it is kept for a bot that is really stuck: going round in circles, failing again
    # and again, or saying itself that it does not know what to do next. One click that
    # did nothing is not that: the usual model, told so in the step log, tries another.
    troubles = sum(1 for line in steps[-3:] if any(mark in line for mark in _TROUBLE))
    if repeated:
        return Placement(THINK, "going round in circles")
    if troubles >= 2:
        return Placement(THINK, "steps keep failing")
    if hint == "hard":
        return Placement(THINK, "the bot expected a hard step")
    if troubles:
        return Placement(None, "the last step did not work")
    if steered:
        return Placement(None, "the person changed the task as it was worked on")
    if n == 0 and _CORRECTION.search(request) and not _SMALL_TALK.match(request):
        return Placement(None, "the person corrected an earlier attempt")

    if n == 0 and not has_plan and not check_in and _SMALL_TALK.match(request):
        return Placement(QUICK, "small talk")
    if hint == "easy":
        return Placement(QUICK, "the bot expected an easy step")
    if n > 0 and last.split(". ", 1)[-1].startswith(_WAITING):
        return Placement(QUICK, "waiting on the page")
    return Placement(None, "a usual step")


def picked(tier: str | None, *, has_pick: bool, auto_effort: bool) -> str | None:
    """The tier a placement becomes on a bot whose person picked its model.

    A pick is the person's word on which model does the work, so it overrides the
    graph's own choice: the usual step runs on the picked model, a stuck one on the
    same model thinking. Only an easy step may still go to the quick tier, and only
    while the effort was left to the bot — a person who chose an effort chose it for
    every step. `has_pick` is whether the run's spec declares the pick's tiers — not
    whether the bot has a pick: a spec admitted before the pick, or after it was
    disabled, does not, and its steps are placed as any bot's are.
    """
    if not has_pick:
        return tier
    if tier == THINK:
        return CHOSEN_THINK_TIER
    if tier == QUICK and auto_effort:
        return QUICK
    return CHOSEN_TIER
