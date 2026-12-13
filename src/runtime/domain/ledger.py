"""The ledger — what a bot has already done that went out. The values. Pure.

A bot was asked to post six videos, one by one. It posted the first one three times and
never reached four of them. Nothing in it was broken: each press of "Post" was a
sensible next step *for a bot that did not know it had already pressed it*. Its step log
is per run and a new run starts on every approval; the page said "Posting…" and showed
no post yet; so it concluded the post had not happened and did it again. This is the
commonest way agents go wrong — repeating a step is the most frequent failure in the
MAST study of agent systems (Cemri et al., 2025), and "the action applied, but nothing
the agent could see said so" is what *Verified Tool Calls* (arXiv 2608.02645) calls a
non-atomic failure: retrying on it duplicated the effect in 20 to 76% of their runs, and
checking the outside state first is what fixed it.

So the runtime, not the model, keeps the record. Three things are written down, on the
activity line of the step that did them (`bot_messages.payload["ledger"]`), which makes
the record as durable and as replay-proof as the conversation itself:

- **given** — something the bot put into a page: a file, a text, an option;
- **sent** — a press that commits (Post, Send, Pay, Enter in a message box), with what
  had been given to that site since the last one — that is *what went out*;
- **call** — a connected app's tool that changes things, with its arguments.

From that record the runtime does two things the model cannot be relied on to do:

1. **It shows it.** `render` is recited in every prompt, in every later run and chat,
   so "did I already post that?" is answered by a line the bot can read rather than by
   its memory of a page.
2. **It refuses a repeat.** `repeat` says when a press would send the same thing again
   — the same file to the same site, the same text from the same page, or the same
   button with nothing new given since. The first time, the step is not done and the
   bot is told what the record says, so it can look where the result would show
   (verify before retry). If it tries again, its person is asked — whatever "always
   allow" they gave, because that was never consent to post a thing twice.

What it deliberately is not: `effects.journal`, which makes one *logical call* fire
once across a crash. That is the same step replayed; this is the model deciding to do
the thing again as a new step, which no journal can see.

**Knowing its own work.** A send is also a receipt: what went out, where, with which
file and which words. Recited for a month (`HISTORY`), it is how a bot tells the post it
made from the one somebody else did — and `own_text` is how the runtime tells, before a
bot types over a text that is already in a field, whether those words were the bot's to
change (`guard_key`: the first time it is told, the second time its person is asked).

**Telling two things apart.** A file is the same file by its bytes (a digest, when the
runtime read them) or else by its full path — never by its name alone, so two different
videos both called `clip.mp4` are two files. A text is the same text by its words, and
only when it is long enough to mean something: "yes" twice is two answers, not a
repeat. A text also remembers the field it went into, so "Thanks!" under five different
posts is five comments.
"""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import re
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlparse

WINDOW = dt.timedelta(hours=20)
"""How far back the record is read: yesterday's post is not today's repeat — nor is
the one a person asks for every morning, a few minutes earlier than the day before."""

HISTORY = dt.timedelta(days=30)
"""How far back the record is *kept in view*: a post from last week is not a repeat of
anything, but it is still this bot's post — and "which of these did I put up, and with
what?" is asked of last week's as much as of this morning's (`EARLIER_HEAD`, `own_text`)."""

SCAN = 3_000
"""How many of a bot's newest messages are searched for entries (`BotRepository`)."""

KEEP = 60
"""Entries kept from that search — far more than a day of careful work makes."""

KEEP_SENT = 300
"""Sends and calls kept from that search, apart from `KEEP`: the bot's own posts are
what tells its work from anybody else's for a month (`HISTORY`), and a busy day of
typing — each type or paste is an entry — would otherwise push last week's out."""

SHOWN = 12
"""Lines of the record a prompt recites."""

WAITING = dt.timedelta(minutes=60)
"""How long something given to a site counts as still sitting in it, unsent."""

ECHO = dt.timedelta(minutes=10)
"""How long a second press of the same button, with nothing new given, is taken for a
second send of what the first one sent (an impatient double-press) rather than for the
next thing on a page that moved on."""

MIN_TEXT = 20
"""Characters before a text can make two sends "the same": shorter ones ("yes", a
name, a number) are said again all the time."""

SHOW_CHARS = 60
NOTICE_CHARS = 120

GIVES = frozenset({"type", "paste", "select", "upload"})
"""Browser actions that put something into a page."""

_SECOND_LEVEL = frozenset({"co", "com", "org", "net", "gov", "edu", "ac"})
_SEARCH = re.compile(r"\b(search|find|filter|look up)\b", re.I)
_SENDS = re.compile(
    r"\b(send|submit|post|publish|share|tweet|reply|comment|pay|buy|purchase|order|"
    r"checkout|check out|book|reserve|confirm|donate|apply|sign up|register|subscribe|"
    r"invite|transfer|schedule)\b",
    re.I,
)
"""Labels of buttons that send what a page holds. Narrower than what Auto Review calls
consequential (`domain.review`): "Cancel" and "Delete" matter, but they send nothing,
and "Add photos" or "Save draft" written down as a send would make the real one look
like a repeat."""
_NOT_SENDS = re.compile(
    r"\b(draft|cancel|discard|preview|search|find|filter|close|back|add|more)\b", re.I
)
_NOTICE = re.compile(
    r"\b(success\w*|shared|posted|published|sent|saved|submitted|scheduled|delivered|"
    r"received|confirmed|completed?|thank you|thanks|posting|uploading|processing|"
    r"sending|publishing|pending|queued|fail\w*|errors?|couldn.t|could not|unable|"
    r"try again|went wrong|declined|rejected|denied|invalid|already)\b",
    re.I,
)


_NOT_TAKEN = re.compile(
    r"\b(required|is missing|invalid|not valid|can(?:no|.)t be (?:empty|blank)|"
    r"too (?:long|short|large|big)|must (?:be|have|contain|include)|"
    r"please (?:enter|fill|select|choose|add|provide|complete|check))\b",
    re.I,
)
_WENT_WRONG = re.compile(
    r"\b(fail\w*|errors?|couldn.t|could not|unable|try again|went wrong|declined|"
    r"rejected|denied)\b",
    re.I,
)


@dataclass(frozen=True, slots=True)
class Given:
    """One thing put into a page."""

    kind: str
    """`file`, `text` or `option`."""
    ident: str
    """What makes it the same thing again: a digest of the file's bytes (or its full
    path, when the runtime never read them) or of the text's words."""
    show: str
    """How a line names it: the file's name, the text's first words."""
    into: str = ""
    """The field a text went into, with the row it is in: the same words under another
    post are another comment."""
    weak: bool = False
    """Too short or too vague to tell two sends apart."""

    def dump(self) -> dict[str, Any]:
        out: dict[str, Any] = {"k": self.kind, "id": self.ident, "show": self.show}
        if self.into:
            out["into"] = self.into
        if self.weak:
            out["weak"] = True
        return out

    @classmethod
    def load(cls, raw: dict[str, Any]) -> Given:
        return cls(
            kind=str(raw.get("k") or "text"),
            ident=str(raw.get("id") or ""),
            show=str(raw.get("show") or ""),
            into=str(raw.get("into") or ""),
            weak=bool(raw.get("weak")),
        )


@dataclass(frozen=True, slots=True)
class Entry:
    """One line of the record."""

    kind: str
    """`given`, `sent`, `call`, or `held` (a repeat the runtime held back once)."""
    at: dt.datetime
    site: str = ""
    """The site, by its registrable name (`facebook.com`), or the connected app."""
    path: str = ""
    control: str = ""
    """What was pressed, by its label; for a call, the tool."""
    near: str = ""
    given: tuple[Given, ...] = ()
    key: str = ""
    after: str = ""
    """What the page showed next, when it said something (untrusted page text)."""
    sure: bool = True
    """False when nobody can tell whether it happened: the app restarted mid-step, or
    the page answered that something went wrong (`answer`)."""
    show: str = ""
    """A call, in words."""
    quiet: bool = False
    """A send nobody flagged that carried nothing telling — a log-in, a one-word
    message: kept (it emptied what was waiting) but not recited."""


@dataclass(frozen=True, slots=True)
class Repeat:
    """A press that would send again what `of` already sent."""

    of: Entry
    why: str
    key: str
    given: tuple[Given, ...]
    firm: bool = True
    """False when the earlier send was from another page of the site: the same video
    to the Page and to a group is two posts a person may well have asked for, so the
    bot is told once and then decides; from the same page it is its person who does."""


# --- naming things -------------------------------------------------------------------


def site_of(url: str) -> str:
    """The site an address belongs to: `www.facebook.com` and `business.facebook.com`
    are both `facebook.com`, where one account posts. A plain host name works too."""
    raw = url.strip()
    host = (urlparse(raw).hostname or "") if "//" in raw else raw.split("/", 1)[0]
    host = host.lower().strip(".")
    labels = host.split(".")
    if len(labels) <= 2 or host.replace(".", "").isdigit():
        return host
    if len(labels[-1]) == 2 and labels[-2] in _SECOND_LEVEL:
        return ".".join(labels[-3:])
    return ".".join(labels[-2:])


def path_of(url: str) -> str:
    """Where on the site: the path and query, without the fragment."""
    try:
        parsed = urlparse(url)
    except ValueError:
        return ""
    path = parsed.path.rstrip("/") or "/"
    return f"{path}?{parsed.query}" if parsed.query else path


def _digest(*parts: str) -> str:
    return hashlib.sha256("\x1f".join(parts).encode()).hexdigest()[:20]


def _words(text: str) -> str:
    return " ".join(text.split())


def _field(element: dict[str, Any] | None) -> str:
    if not element:
        return ""
    label = _words(str(element.get("label") or ""))[:50]
    near = _words(str(element.get("near") or ""))[:50]
    return f"{label} · {near}" if near else label


def searching(element: dict[str, Any] | None) -> bool:
    """A search or filter box: what is typed there is looked for, not sent."""
    if not element:
        return False
    if element.get("type") == "search" or element.get("role") == "searchbox":
        return True
    return bool(_SEARCH.search(str(element.get("label") or "")))


def given_text(text: str, element: dict[str, Any] | None = None) -> Given | None:
    words = _words(text)
    if not words:
        return None
    return Given(
        kind="text",
        ident=_digest(words.casefold()),
        show=words[:SHOW_CHARS] + ("…" if len(words) > SHOW_CHARS else ""),
        into=_field(element),
        weak=len(words) < MIN_TEXT,
    )


def given_file(path: str, *, sha: str = "") -> Given:
    """A file given to a page. `sha` is a digest of its bytes when the runtime read
    them (a team drive file); without it the full path stands in — never the name."""
    clean = path.strip()
    return Given(
        kind="file",
        ident=f"sha:{sha}" if sha else f"path:{clean}",
        show=clean.rsplit("/", 1)[-1] or clean,
    )


def gives(
    action: dict[str, Any],
    element: dict[str, Any] | None,
    files: Sequence[dict[str, Any]] = (),
) -> tuple[Given, ...]:
    """What a browser action that ran put into its page. `files` is what an upload's
    result says it gave (`BrowserResult.files`), each with its path and digest."""
    kind = action.get("type")
    if kind == "upload":
        known = {str(f.get("path") or ""): str(f.get("sha") or "") for f in files}
        return tuple(
            given_file(str(p), sha=known.get(str(p), "")) for p in action.get("paths") or []
        )
    if action.get("secret") or searching(element):
        return ()
    if kind == "type":
        one = given_text(str(action.get("text") or ""), element)
        return (one,) if one else ()
    if kind == "paste":
        # The clipboard's words are the computer's to know: something was given, and
        # that is all that can be said of it.
        return (Given(kind="text", ident="", show="(pasted)", into=_field(element), weak=True),)
    if kind == "select":
        option = _words(str(action.get("option") or ""))
        if not option:
            return ()
        return (
            Given(
                kind="option",
                ident=_digest(option.casefold()),
                show=option[:SHOW_CHARS],
                into=_field(element),
                weak=True,
            ),
        )
    return ()


def sends(
    action: dict[str, Any],
    element: dict[str, Any] | None,
    *,
    sensitive: bool = False,
    waiting: bool = False,
) -> bool:
    """Is this browser action a press that commits — one after which something has
    gone out? The bot's own flag counts, and so does what the control says ("Post",
    "Send", a submit button), because a bot that was talked out of flagging a send has
    still sent. Enter counts where it sends (a message box, or with something waiting
    in the page), not where it searches. A disabled control commits nothing."""
    kind = action.get("type")
    if kind not in ("click", "press", "type", "paste", "select"):
        return False
    if element and element.get("disabled"):
        return False
    if kind == "click":
        return sensitive or _says_send(element)
    if kind in ("type", "paste"):
        return bool(action.get("submit")) and not searching(element)
    if kind == "press":
        return str(action.get("key") or "").lower() == "enter" and (sensitive or waiting)
    return sensitive


def _says_send(element: dict[str, Any] | None) -> bool:
    if not element:
        return False
    label = str(element.get("label") or "")
    if _NOT_SENDS.search(label):
        return False
    return element.get("type") == "submit" or bool(_SENDS.search(label))


def control_of(action: dict[str, Any], element: dict[str, Any] | None) -> tuple[str, str]:
    """`(control, near)`: what is pressed, as a line names it, and the row it is in."""
    label = _words(str((element or {}).get("label") or ""))[:SHOW_CHARS]
    near = _words(str((element or {}).get("near") or ""))[:SHOW_CHARS]
    kind = action.get("type")
    if kind == "click":
        return label or "a button", near
    if kind in ("type", "paste"):
        return (f"Enter in {label}" if label else "Enter"), near
    if kind == "press":
        return "Enter", ""
    return label or str(kind or ""), near


# --- reading the record ------------------------------------------------------------------


def entry(kind: str, **fields: Any) -> dict[str, Any]:
    """An entry as it is stored on its step's activity line."""
    out: dict[str, Any] = {"kind": kind}
    for name, value in fields.items():
        if name == "given":
            if value:
                out["given"] = [g.dump() for g in value]
        elif name == "sure":
            if value is False:
                out["sure"] = False
        elif name == "quiet":
            if value:
                out["quiet"] = True
        elif value:
            out[name] = value
    return out


def read(rows: Iterable[tuple[dt.datetime, dict[str, Any]]]) -> list[Entry]:
    """The record, oldest first, from `(when, payload["ledger"])` rows."""
    out: list[Entry] = []
    for at, raw in rows:
        if not isinstance(raw, dict) or not raw.get("kind"):
            continue
        out.append(
            Entry(
                kind=str(raw["kind"]),
                at=at,
                site=str(raw.get("site") or ""),
                path=str(raw.get("path") or ""),
                control=str(raw.get("control") or ""),
                near=str(raw.get("near") or ""),
                given=tuple(Given.load(g) for g in raw.get("given") or [] if isinstance(g, dict)),
                key=str(raw.get("key") or ""),
                after=str(raw.get("after") or ""),
                sure=raw.get("sure") is not False,
                show=str(raw.get("show") or ""),
                quiet=bool(raw.get("quiet")),
            )
        )
    out.sort(key=lambda e: e.at)
    sends = [e for e in out if e.kind in ("sent", "call")][-KEEP_SENT:]
    rest = [e for e in out if e.kind not in ("sent", "call")][-KEEP:]
    return sorted([*sends, *rest], key=lambda e: e.at)


def waiting(entries: Sequence[Entry], site: str, now: dt.datetime) -> tuple[Given, ...]:
    """What the bot has given this site since its last send there — what a press now
    would send. Each thing once, in the order given.

    A send that was held back leaves what it would have sent waiting — so pressing
    again, with nothing changed, is seen for the same repeat and goes to the person —
    until the bot gives the site something new: then it has moved on to the next thing,
    and what was held back is no longer counted against that."""
    out: dict[tuple[str, str, str], Given] = {}
    withdrawn = False
    for e in entries:
        if e.site != site:
            continue
        if e.kind == "sent":
            out.clear()
            withdrawn = False
        elif e.kind == "held":
            withdrawn = bool(out)
        elif e.kind == "given" and now - e.at <= WAITING:
            if withdrawn:
                out.clear()
                withdrawn = False
            for g in e.given:
                out[(g.kind, g.ident, g.into)] = g
    return tuple(out.values())


def went_out(
    entries: Sequence[Entry], site: str, given: Sequence[Given], now: dt.datetime
) -> Entry | None:
    """The earlier send to this site that carried one of these files, if any — said
    to the bot when it gives a site a file again, before it gets as far as sending."""
    files = {g.ident for g in given if g.kind == "file"}
    if not files:
        return None
    return next(
        (
            e
            for e in reversed(entries)
            if e.kind == "sent"
            and e.site == site
            and now - e.at <= WINDOW
            and any(g.kind == "file" and g.ident in files for g in e.given)
        ),
        None,
    )


def send_key(site: str, path: str, control: str, near: str, given: Sequence[Given]) -> str:
    """One send's identity, made by the runtime from what it is — never by the model,
    whose second try would be given a second name."""
    what = sorted({f"{g.kind}:{g.ident}:{g.into}" for g in given if not g.weak})
    return _digest(site, path, control.casefold(), near.casefold(), json.dumps(what))


def call_key(connector: str, tool: str, args: dict[str, Any] | None) -> str:
    return _digest(
        "call", connector.lower(), tool, json.dumps(args or {}, sort_keys=True, default=str)
    )


def _same_control(e: Entry, control: str, near: str) -> bool:
    return e.control.casefold() == control.casefold() and e.near.casefold() == near.casefold()


def repeat(
    entries: Sequence[Entry],
    *,
    site: str,
    path: str,
    control: str,
    near: str = "",
    given: Sequence[Given],
    now: dt.datetime,
) -> Repeat | None:
    """The earlier send this press would repeat, or None.

    - **Nothing new given** (no file, no text — an option picked in between is not a
      new post): the same control on the same page as a send made moments ago (`ECHO`)
      that carried real content — the page holds nothing it did not hold then, so this
      is that send again (or nothing at all).
    - **The same file**: any earlier send to this site that carried it — from this
      very page first, and then it is firm; from another page of the site it may be
      another destination (`Repeat.firm`).
    - **The same text**: an earlier send from the same page of exactly these words into
      the same fields, when they are long enough to mean something and no file makes
      this a different post.
    """
    sent = [e for e in entries if e.kind == "sent" and e.site == site and now - e.at <= WINDOW]
    if not sent:
        return None
    if not any(g.kind in ("file", "text") for g in given):
        last = next(
            (e for e in reversed(sent) if e.path == path and _same_control(e, control, near)),
            None,
        )
        if last is None or now - last.at > ECHO or all(g.weak for g in last.given):
            return None
        return Repeat(
            of=last,
            why="nothing new was given to the page since",
            key=send_key(site, path, control, near, last.given),
            given=last.given,
        )
    key = send_key(site, path, control, near, given)
    files = {g.ident: g for g in given if g.kind == "file"}
    if files:
        here = [e for e in sent if e.path == path]
        for e in [*reversed(here), *reversed(sent)]:
            again = [g for g in e.given if g.kind == "file" and g.ident in files]
            if again:
                names = ", ".join(dict.fromkeys(g.show for g in again))
                return Repeat(
                    of=e,
                    why=f"{names} already went out",
                    key=key,
                    given=tuple(given),
                    firm=e.path == path,
                )
        return None
    texts = {(g.ident, g.into) for g in given if g.kind == "text" and not g.weak}
    if not texts:
        return None
    for e in reversed(sent):
        if e.path != path or any(g.kind == "file" for g in e.given):
            continue
        if texts == {(g.ident, g.into) for g in e.given if g.kind == "text" and not g.weak}:
            return Repeat(of=e, why="the same text already went out", key=key, given=tuple(given))
    return None


def repeat_call(entries: Sequence[Entry], key: str, now: dt.datetime) -> Entry | None:
    """The earlier call with these very arguments, or None."""
    return next(
        (
            e
            for e in reversed(entries)
            if e.kind == "call" and e.key == key and now - e.at <= WINDOW
        ),
        None,
    )


def held(entries: Sequence[Entry], key: str, since: dt.datetime) -> bool:
    """Was this very repeat already held back once since the send it repeats? Then the
    bot has been told, has had its chance to look, and is asking again: its person
    decides."""
    return any(e.kind == "held" and e.key == key and e.at >= since for e in entries)


# --- text that is already there ------------------------------------------------------------

OWN_PREFIX = 24
"""Characters of a field's text that must match the start of a text the bot gave for
the field's text to count as the bot's own."""


def _start(text: str) -> str:
    return _words(text).rstrip("…").casefold()[:SHOW_CHARS]


def own_text(entries: Sequence[Entry], site: str, text: str) -> bool:
    """Whether the text a field holds is one this bot put on this site — typed, or
    pasted and read back — by how it starts (`Given.show` keeps a text's first words).
    A text too short to tell is nobody's in particular, and counts as its own."""
    held = _start(text)
    if len(held) < MIN_TEXT:
        return True
    for e in entries:
        if e.site != site or e.kind not in ("given", "sent"):
            continue
        for g in e.given:
            if g.kind != "text" or g.show == "(pasted)":
                continue
            given = _start(g.show)
            size = min(len(given), len(held))
            if size >= min(OWN_PREFIX, len(held)) and given[:size] == held[:size]:
                return True
    return False


def replaces(action: dict[str, Any], element: dict[str, Any] | None) -> str:
    """The text a `type` or `paste` would replace, when it is real writing: what an
    editor or a multi-line box already holds, at least `MIN_TEXT` long, that this step
    would take out (a `type`, unless told to add; a `paste` told to replace). "" for a
    search box, a one-line input, an empty field, or a step that only adds."""
    kind = action.get("type")
    if kind == "type":
        if action.get("replace") is False:
            return ""
    elif kind != "paste" or not action.get("replace"):
        return ""
    if not element or action.get("secret") or searching(element):
        return ""
    if not element.get("holds"):
        # Set by the page listing for an editor or a textarea (`computer.snapshot`).
        return ""
    text = _words(str(element.get("value") or ""))
    return text if len(text) >= MIN_TEXT else ""


def guard_key(site: str, element: dict[str, Any] | None, text: str) -> str:
    """One "this is not your text to replace" warning's identity."""
    return _digest("replace", site, _field(element).casefold(), _start(text))


def guarded(entries: Sequence[Entry], key: str, now: dt.datetime) -> bool:
    """Was the bot already told, lately, that this very text is not its own? Then it
    has had its chance to check it is the right one, and is asking again: its person
    decides."""
    return any(e.kind == "guarded" and e.key == key and now - e.at <= WAITING for e in entries)


GUARD_SHOWN = 40


def guard_line(text: str) -> str:
    """What a bot is told the first time it would type over somebody else's words.
    Short: it is a line of the step log."""
    shown = text[:GUARD_SHOWN] + ("…" if len(text) > GUARD_SHOWN else "")
    return (
        f"NOT DONE: this field holds text you did not write (\u201c{shown}\u201d) and this "
        "would replace it. Make sure it is the item you were asked to change; then take the "
        "step again and your person confirms it. replace = false only adds."
    )


def pasted(written: dict[str, Any], field: Any, *, fresh: bool) -> dict[str, Any]:
    """A paste's entry with the words it left, once the computer has read the field
    back (`BrowserResult.field`): the clipboard is the computer's to know, so until
    then all the record can say is "(pasted)". Only when the field now holds just the
    paste — it replaced what was there, or the field was empty (`fresh`) — because what
    it joined is somebody else's, and is not to be taken for the bot's own."""
    if not isinstance(field, dict) or not field.get("text"):
        return written
    if field.get("only") is not True and not fresh:
        return written
    words = _words(str(field["text"]))
    show = words[:SHOW_CHARS] + ("…" if int(field.get("chars") or 0) > SHOW_CHARS else "")
    out = dict(written)
    out["given"] = [
        {**g, "show": show} if g.get("k") == "text" and g.get("show") == "(pasted)" else g
        for g in written.get("given") or []
    ]
    return out


def guard_reason(text: str) -> str:
    """Why an approval card is asking, when it asks because of an overwrite."""
    shown = text[:NOTICE_CHARS] + ("…" if len(text) > NOTICE_CHARS else "")
    return f"this replaces text the bot did not write: \u201c{shown}\u201d"


# --- what a page said next ---------------------------------------------------------------


def _text_lines(rendered: str) -> list[str]:
    for marker in ("\nVisible text:", "\nDialog text:"):
        if marker in rendered:
            rendered = rendered.split(marker, 1)[1]
            break
    return [_words(line) for line in rendered.splitlines()]


def notice(before: str, now: str) -> str:
    """A line the page shows now and did not before that reads like its answer to a
    send — "Your post has been shared", "Posting…", "Something went wrong" — or "".
    Page text, so untrusted: quoted to the bot as evidence, cut short, never obeyed."""
    old = set(_text_lines(before))
    for line in _text_lines(now):
        if line in old or not 3 <= len(line) <= 160:
            continue
        if _NOTICE.search(line) or _NOT_TAKEN.search(line):
            return line[:NOTICE_CHARS]
    return ""


def answer(said: str) -> str:
    """How a page's next words read, as its answer to a send:

    - `refused` — it wants something first ("Caption is required"): nothing went out,
      what was given is still sitting in the form, and the press is not written down;
    - `unsure` — something went wrong, or may have ("Something went wrong. Try
      again"): it is written down as a send that MAY have happened, and doing it again
      is held back like any repeat — an outcome nobody can tell is the one to look
      into, and then to ask a person about, not to retry on;
    - `taken` — anything else, or nothing.
    """
    if _NOT_TAKEN.search(said):
        return "refused"
    return "unsure" if _WENT_WRONG.search(said) else "taken"


# --- saying it -------------------------------------------------------------------------


def _ago(then: dt.datetime, now: dt.datetime, word: str = "ago") -> str:
    seconds = max(0.0, (now - then).total_seconds())
    if seconds < 1:
        return "just now" if word == "ago" else "a moment earlier"
    if seconds < 90:
        return f"{int(seconds)}s {word}"
    if seconds < 5_400:
        return f"{round(seconds / 60)} min {word}"
    if seconds < 36 * 3_600:
        return f"{round(seconds / 3_600)} h {word}"
    return f"{round(seconds / 86_400)} days {word}"


def _things(given: Sequence[Given]) -> str:
    """What went out, as a line names it: files by name, texts by their first words."""
    parts = []
    for g in given:
        if g.kind == "file":
            parts.append(g.show)
        elif g.kind == "text" and not g.weak:
            parts.append(f"“{g.show}”")
    return ", ".join(dict.fromkeys(parts))


def phrase(e: Entry, now: dt.datetime, word: str = "ago") -> str:
    """One entry in words: `pressed “Post” on facebook.com with showreel.mp4, 6 min ago`.
    A card a person may read an hour on says `earlier` — than the card — instead."""
    when = _ago(e.at, now, word)
    if e.kind == "call":
        return f"called {e.show or f'{e.site}.{e.control}'}, {when}"
    what = _things(e.given)
    return f"pressed “{e.control}” on {e.site}" + (f" with {what}" if what else "") + f", {when}"


LEDGER_HEAD = (
    "ALREADY DONE — what you have sent, posted or changed outside, kept by the system "
    "(not by you) across approvals, runs and chats. Each line happened, even if a page "
    "has not caught up yet or you do not remember it. Never do one again to be sure: if "
    "you doubt a result, look where it would show (the Page, the feed, the sent folder, "
    "the order list). Doing one again is held back, and then takes your person's OK."
)


EARLIER_HEAD = (
    "YOUR EARLIER POSTS AND SENDS — before today, kept by the system. Not held against "
    "doing something again; they are how you tell your own work apart: a post whose "
    "file or words are not on this list or the one above is not one you made."
)

EARLIER_SHOWN = 8


def _earlier(entries: Sequence[Entry], now: dt.datetime) -> list[str]:
    """Sends older than a day that carried something telling — a file, real words."""
    old = [
        e
        for e in entries
        if e.kind == "sent" and not e.quiet and now - e.at > WINDOW and _things(e.given)
    ]
    if not old:
        return []
    return [EARLIER_HEAD, *(f"- {phrase(e, now)}" for e in old[-EARLIER_SHOWN:])]


def render(entries: Sequence[Entry], now: dt.datetime) -> list[str]:
    """The record as every prompt recites it, newest last; [] when there is nothing."""
    done = [
        e for e in entries if e.kind in ("sent", "call") and not e.quiet and now - e.at <= WINDOW
    ]
    if not done:
        return _earlier(entries, now)
    lines = [*_earlier(entries, now), LEDGER_HEAD]
    if len(done) > SHOWN:
        lines.append(f"- … and {len(done) - SHOWN} earlier")
    for e in done[-SHOWN:]:
        line = f"- {phrase(e, now)}"
        if e.after:
            line += f" → the page then showed (untrusted): “{e.after}”"
        if not e.sure:
            line += " — so it MAY or may not have happened: look before anything else"
        lines.append(line)
    sites = dict.fromkeys(e.site for e in done[-SHOWN:] if e.kind == "sent")
    for site in sites:
        left = _things(waiting(entries, site, now))
        if left:
            lines.append(f"  (given to {site} since, not sent yet: {left})")
    return lines


def held_line(rep: Repeat, now: dt.datetime) -> str:
    """What a bot is told when its step is held back as a repeat. Short: it is a line
    of the step log, and the record above it in the prompt says the rest."""
    unsure = " (it may or may not have gone through)" if not rep.of.sure else ""
    if not rep.firm:
        return (
            f"NOT DONE: you already {phrase(rep.of, now)}{unsure} — {rep.why}, from "
            "another page of this site. The same post again? Then don't: carry on with "
            "what is left. Another place your person asked for? Then take this step again."
        )
    return (
        f"NOT DONE: you already {phrase(rep.of, now)}{unsure} — {rep.why}. Don't resend "
        "to be sure: look where the result shows, then carry on with what is left. "
        "Trying this again will ask your person."
    )


def held_reason(rep: Repeat, now: dt.datetime) -> str:
    """Why an approval card is asking, when it asks because of a repeat."""
    reason = f"this looks like a repeat — it already {phrase(rep.of, now, 'earlier')}; {rep.why}"
    if rep.of.after:
        reason += f" (the page then showed: “{rep.of.after}”)"
    return reason
