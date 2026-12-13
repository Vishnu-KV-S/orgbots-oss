"""What a turn knows, and whether it is getting anywhere. The values. Pure.

A bot was asked to post some videos. It asked whether it might; its person said "Yes,
post everything". Thirty steps later it had posted nothing, opened the same folder five
times, and argued at almost every step whether it might post — once that a teammate's
chat showed it could not, later that the same chat showed it could. Nothing in its
judgement was broken. Each step is decided by a model that is shown the conversation, a
line per step taken, its notes, and the last few things it read; and

- its person's answer started a *new* turn, which began with no plan, no notes and no
  steps (only an approval carried them over);
- the answer itself sat in the conversation like any other line, with nothing to say it
  was the end of a question;
- what it read was kept three results deep, so the chat it had read was gone after three
  more reads, leaving "read the conversation: 12 messages" — and it read again, or
  reasoned from memory;
- and nothing but a count of 72 steps would have stopped it.

Most failed runs of long tasks already hold the evidence against their error and do not
act on it (*Dependable Long-Horizon LLM Agents*, arXiv 2611.13254: 72% held it, 88% of
those ignored it), and leaving an agent to decide by itself when to stop is the root of
its endless loops (*When Agents Do Not Stop*, arXiv 2607.01641). So, as with what went
out (`domain.ledger`), the runtime — not the model — keeps three more things:

1. **What is settled** (`settled`). A question the bot asked and the answer it got, read
   from the conversation itself and recited at the end of every prompt as decided. It
   cannot be lost, reworded or dropped by the model, because the model never held it.
2. **What was read** (`hold`). Results are kept by what they are, not by how recent: the
   same thing read again takes the place of the first reading — and is marked as
   unchanged — instead of pushing something else out.
3. **Whether anything is new** (`advance`). Every step is judged by what it established:
   a page not seen this turn, a result not read before, something given or written that
   was not already. A run of steps that established nothing is said so, and then ended
   with what is in the way (the thresholds are OpenHands' stuck detector's, a step at a
   time: three or four of the same before it counts).

A turn that ends on a question also leaves its working memory on that question
(`answered`), as one that parks an action for approval always has
(`domain.bots.working_memory`).
"""

from __future__ import annotations

import hashlib
import re
from collections.abc import Sequence
from dataclasses import dataclass
from typing import Any

# --- what was read -----------------------------------------------------------------------

RESULTS_KEEP = 5
"""Results a turn holds at once (a chat read, a listing, a file, a command's output, a
look). Three was one round of looking round: the fourth read pushed out the first, and a
bot that had not written down what the first one settled went and read it again."""

RESULTS_CHARS = 14_000
"""All of them together, in a prompt. Past it the oldest go first."""

AGAIN = " [the same as the last time — nothing changed since: use it, do not do it again]"
"""Put on a result's first line when it repeats one already held."""

_PAREN = re.compile(r"\([^)]*\)")
_WHEN = re.compile(r"\b(just now|\d+\s?(?:s|m|h|d|min) ago)\b")


def _digest(*parts: str) -> str:
    return hashlib.sha256("\x1f".join(parts).encode()).hexdigest()[:12]


def result_sig(text: str) -> str:
    """What a result is, for "have I read this already": its first line without what
    changes from one reading to the next (how long a command took, "3m ago"), and its
    body without those ages. Two windows of one file are two results; the same listing
    read twice is one."""
    head, _, body = text.replace(AGAIN, "").partition("\n")
    head = " ".join(_PAREN.sub("", head).split())
    body = " ".join(_WHEN.sub("", body).split())
    return _digest(head.casefold(), body)


LEFT_CHARS = 6_000
"""Results a turn leaves on its last message for the turn its answer starts
(`answered`): the newest, within this — the message is read back with the conversation
on every step, so what rides on it is kept small."""


def hold(answers: Sequence[str], chars: int = RESULTS_CHARS) -> list[str]:
    """The results a turn carries to its next step, oldest first: the newest
    `RESULTS_KEEP`, each thing once. A result that repeats one already held replaces it
    — marked `AGAIN` — so reading the same folder five times costs one place, not the
    place of the chat that was read before it."""
    kept: dict[str, str] = {}
    for text in answers:
        sig = result_sig(text)
        if kept.pop(sig, None) is not None and AGAIN not in text:
            head, sep, body = text.partition("\n")
            text = f"{head}{AGAIN}{sep}{body}"
        kept[sig] = text
    out = list(kept.values())[-RESULTS_KEEP:]
    while len(out) > 1 and sum(len(t) for t in out) > chars:
        out.pop(0)
    return out


def again(answers: Sequence[str]) -> bool:
    """Whether the newest result repeats one read earlier this turn."""
    if len(answers) < 2:
        return False
    newest = result_sig(answers[-1])
    return any(result_sig(text) == newest for text in answers[:-1])


SAME_READ = " — the SAME as when you last read it: nothing changed. Use it; do not read it again"
"""Added to the step line of a read that repeated an earlier one."""


# --- what is settled ---------------------------------------------------------------------

SETTLED_SHOWN = 5
QUESTION_CHARS = 240
ANSWER_CHARS = 320

SETTLED_HEAD = (
    "SETTLED — questions you asked, and the answers you got. Each is decided: act on it. "
    "Do not ask it again, do not argue it again, and do not look in your memory or a "
    "teammate's chat for a second opinion — the answer here is newer than both. Only a "
    "new message from whoever answered reopens one."
)


@dataclass(frozen=True, slots=True)
class Settled:
    """One question the bot asked and what it was answered."""

    question: str
    answer: str
    by: str
    """Who answered, as a line names them: `your person`, or another agent's name."""


def _words(text: str, limit: int) -> str:
    words = " ".join(str(text).split())
    return words if len(words) <= limit else words[: limit - 1] + "…"


def _asked(message: Any) -> bool:
    payload = getattr(message, "payload", None) or {}
    return getattr(message, "role", "") == "bot" and payload.get("kind") == "ask_user"


def settled(conversation: Sequence[Any]) -> list[Settled]:
    """Every question of the bot's in the conversation that was answered — by the
    messages that came between it and the bot's next line — newest last."""
    out: list[Settled] = []
    asked: Any = None
    said: list[Any] = []

    def close() -> None:
        if asked is None or not said:
            return
        sender = (getattr(said[-1], "payload", None) or {}).get("from_bot_name")
        out.append(
            Settled(
                question=_words(asked.content, QUESTION_CHARS),
                answer=_words(" / ".join(m.content for m in said), ANSWER_CHARS),
                by=str(sender) if sender else "your person",
            )
        )

    for message in conversation:
        role = getattr(message, "role", "")
        if role == "bot":
            close()
            asked, said = (message if _asked(message) else None), []
        elif role == "user" and asked is not None:
            said.append(message)
    close()
    return out[-SETTLED_SHOWN:]


def render_settled(items: Sequence[Settled]) -> list[str]:
    """The settled questions as every prompt recites them; [] when there are none."""
    if not items:
        return []
    return [
        SETTLED_HEAD,
        *(f"- You asked: “{s.question}” → {s.by} answered: “{s.answer}”" for s in items),
    ]


def answered(conversation: Sequence[Any]) -> dict[str, Any] | None:
    """The working memory a turn left on the message it ended with (a question, or "I
    got stuck — tell me how to go on"), when the conversation since is the answer: only
    messages to the bot, and at least one. None when the bot's last line left nothing,
    or nobody has answered it."""
    replies = 0
    for message in reversed(conversation):
        role = getattr(message, "role", "")
        if role == "user":
            replies += 1
            continue
        if role != "bot":
            continue
        working = (getattr(message, "payload", None) or {}).get("working")
        return dict(working) if replies and isinstance(working, dict) and working else None
    return None


SINCE = "(answered here — the steps below are since the answer)"
"""A line put in the step log where a turn picks its work back up after an answer: what
failed before it was before whoever answered had their say ("continue", "yes, go on"),
and is not held against trying again (`since`)."""


def since(steps: Sequence[str]) -> list[str]:
    """The steps taken since the last answer — all of them when there was none."""
    for i in range(len(steps) - 1, -1, -1):
        if steps[i] == SINCE:
            return list(steps[i + 1 :])
    return list(steps)


ANSWERED = (
    "This turn starts with the answer to what you last said. Your request, plan, notes, "
    "steps and results from before are above, kept for you: carry on from where you "
    "stopped. Do not start the task over, and do not look up again what your notes and "
    "results already hold. If the answer is a new request instead, rewrite `request` and "
    "your plan. The page may have moved on since: look at it before relying on what your "
    "notes say about it."
)


# --- whether anything is new ---------------------------------------------------------------

IDLE_WARN = 5
"""Steps in a row that established nothing new before the bot is told so, and its next
decision is made carefully (`tiers`)."""

IDLE_STOP = 10
"""… before the turn ends with what is in the way. Far below the three 24-step parts
that used to be the only stop (`graphs.bot_agent`): a person watching gave up at 30."""

VISITED_KEEP = 160

_NUMBER = re.compile(r"\s*\[\d+\]")
_NOW_AT = re.compile(r"\s*\(now at [^)]*\)$")
_STEP_NO = re.compile(r"^\d+\.\s+")

_NOTHING_DONE = (
    "failed",
    "FAILED",
    "NOT DONE",
    "NOT RUN",
    "NOT SENT",
    "NOT SCHEDULED",
    "refused",
    "could not",
    "UNKNOWN",
    "nothing on the page changed",
    "the SAME as when you last read it",
)
"""Words of a step's line that say it did not do, or did not find, anything new."""

_STANDING = (
    "wait ",
    "looked at the page",
    "opened your screen",
    "(your decision could not be read",
)
"""Steps that are neither progress nor being stuck: waiting on something slow is a state
of its own (`graphs.bot_agent._progress`), bounded by the part it is in."""


def step_text(line: str) -> str:
    """A step's line without what changes when the same step is taken again: its
    number, the page's element numbers, and where it landed."""
    return _NOW_AT.sub("", _NUMBER.sub("", _STEP_NO.sub("", line)))


def page_sig(page: dict[str, Any] | None) -> str:
    """What a page is, for "have I been here this turn": where it is and what can be
    done on it — not its text, which a clock or a feed changes by itself."""
    if not page or not page.get("url"):
        return ""
    parts = [str(page.get("url", ""))]
    for e in page.get("elements") or []:
        parts.append(
            "|".join(
                str(e.get(k) or "")
                for k in ("tag", "label", "near", "value", "disabled", "checked")
            )
        )
    return "p:" + _digest(*parts)


def advance(
    visited: Sequence[str],
    idle: int,
    *,
    last: str,
    page: dict[str, Any] | None,
    answers: Sequence[str],
) -> tuple[list[str], int]:
    """`(visited, idle)` after the step whose line is `last`: what the turn has seen
    with what that step added, and how many steps in a row have added nothing.

    A step is new when it left the bot somewhere it has not been this turn (`page_sig`),
    read something it had not read (`result_sig`), or did something — typed, wrote, sent
    — that it had not already done in those words. A step that failed is not new by
    its own line; one that only waited or looked changes nothing either way."""
    seen = set(visited)
    found = [page_sig(page), *(f"r:{result_sig(text)}" for text in answers)]
    text = step_text(last)
    standing = text.startswith(_STANDING)
    if text and not standing and not any(word in text for word in _NOTHING_DONE):
        found.append("s:" + _digest(text))
    fresh = [sig for sig in dict.fromkeys(found) if sig and sig not in seen]
    kept = [*visited, *fresh][-VISITED_KEEP:]
    if not text or standing:
        return kept, idle
    return kept, 0 if fresh else idle + 1


def idle_note(idle: int) -> str:
    """What a bot is told once several steps in a row have established nothing."""
    return (
        f"STUCK: your last {idle} steps established nothing new — no page you had not "
        "seen, no result you had not read, nothing given or written that was not already. "
        "Going on like this ends the turn. Choose now, and say which in your thought: "
        "(1) a different way you have NOT tried (write it in your plan); (2) ask_user, with "
        "exactly what you need to know or have; (3) reply with what is done and what is "
        "blocking you. What is SETTLED is settled: do not weigh it again."
    )
