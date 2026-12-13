"""`native://mail` — any mailbox, over IMAP and SMTP.

Gmail, Outlook, Zoho, Yahoo, iCloud or a company's own mail server: anything that speaks
IMAP to read and SMTP to send, signed in with an app password. No Google or Microsoft
review, no per-seat licence — the mailbox's own protocols. Reading never marks a message
read (`BODY.PEEK`); marking is its own tool, so the person sees what an agent touched.

The login is a connector's sealed fields (`Call.login`): `email`, `password`, and the
IMAP and SMTP hosts — filled in from `PRESETS` for the common providers. The protocols
are blocking, so each call runs in a thread; both hosts are resolved to a public address
first, like every address a person chose (`gateway.egress`).
"""

from __future__ import annotations

import asyncio
import datetime as dt
import email
import email.policy
import email.utils
import html
import imaplib
import re
import smtplib
import ssl
from email.message import EmailMessage
from typing import Any, cast

from runtime.gateway.egress import EgressError, resolve_public
from runtime.gateway.native import Call, Kind, NativeError, tool
from runtime.settings import get_settings

TIMEOUT_S = 30
BODY_CHARS = 20_000
MAX_LIST = 50

PRESETS: dict[str, dict[str, Any]] = {
    "gmail.com": {"imap_host": "imap.gmail.com", "smtp_host": "smtp.gmail.com", "smtp_port": 465},
    "googlemail.com": {
        "imap_host": "imap.gmail.com",
        "smtp_host": "smtp.gmail.com",
        "smtp_port": 465,
    },
    "outlook.com": {
        "imap_host": "outlook.office365.com",
        "smtp_host": "smtp.office365.com",
        "smtp_port": 587,
    },
    "hotmail.com": {
        "imap_host": "outlook.office365.com",
        "smtp_host": "smtp.office365.com",
        "smtp_port": 587,
    },
    "live.com": {
        "imap_host": "outlook.office365.com",
        "smtp_host": "smtp.office365.com",
        "smtp_port": 587,
    },
    "yahoo.com": {
        "imap_host": "imap.mail.yahoo.com",
        "smtp_host": "smtp.mail.yahoo.com",
        "smtp_port": 465,
    },
    "zoho.com": {"imap_host": "imap.zoho.com", "smtp_host": "smtp.zoho.com", "smtp_port": 465},
    "zoho.in": {"imap_host": "imap.zoho.in", "smtp_host": "smtp.zoho.in", "smtp_port": 465},
    "icloud.com": {
        "imap_host": "imap.mail.me.com",
        "smtp_host": "smtp.mail.me.com",
        "smtp_port": 587,
    },
    "me.com": {"imap_host": "imap.mail.me.com", "smtp_host": "smtp.mail.me.com", "smtp_port": 587},
    "fastmail.com": {
        "imap_host": "imap.fastmail.com",
        "smtp_host": "smtp.fastmail.com",
        "smtp_port": 465,
    },
}
"""A mailbox's servers, by the domain of its address. Anything else is typed in."""


def settings_for(fields: dict[str, Any]) -> dict[str, Any]:
    """The login with its servers filled in from `PRESETS` where the person left them out."""
    address = str(fields.get("email") or "").strip()
    domain = address.rsplit("@", 1)[-1].lower() if "@" in address else ""
    out = {"imap_port": 993, "smtp_port": 465, **PRESETS.get(domain, {})}
    out.update({k: v for k, v in fields.items() if v not in (None, "")})
    out.setdefault("username", address)
    out["imap_port"] = int(out["imap_port"])
    out["smtp_port"] = int(out["smtp_port"])
    for key in ("email", "password", "imap_host", "smtp_host"):
        if not out.get(key):
            raise NativeError(
                f"the mail login needs `{key}`"
                + (
                    " — this provider's servers are not known; type them in"
                    if key.endswith("host")
                    else ""
                )
            )
    return out


async def _check_hosts(login: dict[str, Any]) -> None:
    if get_settings().egress_allow_private:
        return
    try:
        await resolve_public(login["imap_host"], login["imap_port"])
        await resolve_public(login["smtp_host"], login["smtp_port"])
    except EgressError as exc:
        raise NativeError(str(exc)) from exc


def _imap(login: dict[str, Any]) -> imaplib.IMAP4_SSL:
    try:
        box = imaplib.IMAP4_SSL(
            login["imap_host"],
            login["imap_port"],
            ssl_context=ssl.create_default_context(),
            timeout=TIMEOUT_S,
        )
    except (OSError, imaplib.IMAP4.error) as exc:
        raise NativeError(f"could not reach {login['imap_host']}: {exc}") from exc
    try:
        box.login(login["username"], login["password"])
    except imaplib.IMAP4.error as exc:
        box.logout()
        raise NativeError(
            "the mailbox refused the login — check the address and use an app password "
            f"(the provider said: {_said(exc)})"
        ) from exc
    return box


def _said(exc: Exception) -> str:
    text = exc.args[0] if exc.args else str(exc)
    if isinstance(text, bytes):
        text = text.decode(errors="replace")
    return str(text)[:200]


def _quote(text: str) -> str:
    return '"' + str(text).replace("\\", "\\\\").replace('"', '\\"') + '"'


def _folder(box: imaplib.IMAP4_SSL, name: str, *, write: bool = False) -> None:
    status, _ = box.select(_quote(name), readonly=not write)
    if status != "OK":
        raise NativeError(f"no folder {name!r} (list_folders shows them)")


def _imap_date(iso: str) -> str:
    try:
        day = dt.date.fromisoformat(str(iso)[:10])
    except ValueError as exc:
        raise NativeError(f"{iso!r} is not a date like 2026-12-01") from exc
    return day.strftime("%d-%b-%Y")


def _text_of(message: email.message.EmailMessage) -> str:
    part = message.get_body(preferencelist=("plain", "html"))
    if part is None:
        return ""
    content: str
    try:
        content = str(part.get_content())
    except (LookupError, ValueError):
        payload = part.get_payload(decode=True) or b""
        content = (
            payload.decode("utf-8", errors="replace")
            if isinstance(payload, bytes)
            else str(payload)
        )
    if part.get_content_type() == "text/html":
        content = html_to_text(content)
    return content.strip()


def html_to_text(markup: str) -> str:
    markup = re.sub(r"(?is)<(script|style|head)[^>]*>.*?</\1>", " ", markup)
    markup = re.sub(r"(?i)<br\s*/?>|</p>|</div>|</tr>|</li>|</h\d>", "\n", markup)
    text = html.unescape(re.sub(r"<[^>]+>", " ", markup))
    text = re.sub(r"[ \t\r\f\v]+", " ", text)
    return re.sub(r"\n\s*\n+", "\n\n", text).strip()


def _summary(uid: str, raw: bytes, flags: str) -> dict[str, Any]:
    message = email.message_from_bytes(raw, policy=email.policy.default)
    return {
        "uid": uid,
        "date": str(message.get("Date") or ""),
        "from": str(message.get("From") or ""),
        "to": str(message.get("To") or ""),
        "subject": str(message.get("Subject") or ""),
        "unread": "\\Seen" not in flags,
        "flagged": "\\Flagged" in flags,
    }


# --- the calls, each in a thread ------------------------------------------------------------


def _list_folders(login: dict[str, Any]) -> list[str]:
    box = _imap(login)
    try:
        _, rows = box.list()
        names = []
        for row in rows or []:
            line = row.decode(errors="replace") if isinstance(row, bytes) else str(row)
            match = re.search(r'"([^"]*)"\s*$|\s(\S+)$', line)
            if match:
                names.append(match.group(1) or match.group(2))
        return names
    finally:
        box.logout()


def _search(login: dict[str, Any], args: dict[str, Any]) -> list[dict[str, Any]]:
    criteria: list[str] = []
    wide: tuple[str, str] | None = None
    """One criterion in letters beyond ASCII, sent as the UTF-8 literal IMAP needs for
    it — imaplib sends one literal a command, so it goes last."""
    for key, word in (("from", "FROM"), ("to", "TO"), ("subject", "SUBJECT"), ("text", "TEXT")):
        value = str(args.get(key) or "")
        if not value:
            continue
        if value.isascii():
            criteria += [word, _quote(value)]
        elif wide is None:
            wide = (word, value)
        else:
            raise NativeError("search by at most one field in non-English letters at a time")
    if args.get("since"):
        criteria += ["SINCE", _imap_date(args["since"])]
    if args.get("before"):
        criteria += ["BEFORE", _imap_date(args["before"])]
    if args.get("unread_only"):
        criteria.append("UNSEEN")
    limit = max(1, min(int(args.get("limit") or 20), MAX_LIST))
    box = _imap(login)
    try:
        _folder(box, str(args.get("folder") or "INBOX"))
        try:
            if wide is not None:
                # imaplib sends `literal` (bytes) after the command; typeshed says str.
                cast(Any, box).literal = wide[1].encode()
                status, data = box.uid("SEARCH", "CHARSET", "UTF-8", *criteria, wide[0])
            else:
                status, data = box.uid("SEARCH", " ".join(criteria) or "ALL")
        except imaplib.IMAP4.error as exc:
            raise NativeError(f"the mailbox could not search that: {_said(exc)}") from exc
        uids = (data[0] or b"").split()[-limit:][::-1]
        out = []
        for uid in uids:
            status, parts = box.uid(
                "FETCH", uid.decode(), "(FLAGS BODY.PEEK[HEADER.FIELDS (DATE FROM TO SUBJECT)])"
            )
            if status != "OK" or not parts or not isinstance(parts[0], tuple):
                continue
            meta = parts[0][0].decode(errors="replace")
            out.append(_summary(uid.decode(), parts[0][1], meta))
        return out
    finally:
        box.logout()


def _read(login: dict[str, Any], args: dict[str, Any]) -> dict[str, Any]:
    uid = str(args["uid"])
    box = _imap(login)
    try:
        _folder(box, str(args.get("folder") or "INBOX"))
        status, parts = box.uid("FETCH", uid, "(FLAGS BODY.PEEK[])")
        if status != "OK" or not parts or not isinstance(parts[0], tuple):
            raise NativeError(f"no message {uid} in that folder")
        flags = parts[0][0].decode(errors="replace")
        message = email.message_from_bytes(parts[0][1], policy=email.policy.default)
        body = _text_of(message)
        files = [
            {"name": p.get_filename(), "type": p.get_content_type()}
            for p in message.iter_attachments()
        ]
        return {
            **_summary(uid, parts[0][1], flags),
            "cc": str(message.get("Cc") or ""),
            "message_id": str(message.get("Message-ID") or ""),
            "body": body[:BODY_CHARS] + ("\n… (cut)" if len(body) > BODY_CHARS else ""),
            "attachments": files,
        }
    finally:
        box.logout()


def _flag(login: dict[str, Any], args: dict[str, Any]) -> str:
    uid = str(args["uid"])
    box = _imap(login)
    try:
        _folder(box, str(args.get("folder") or "INBOX"), write=True)
        changed = []
        if args.get("read") is not None:
            box.uid("STORE", uid, "+FLAGS" if args["read"] else "-FLAGS", "(\\Seen)")
            changed.append("read" if args["read"] else "unread")
        if args.get("flagged") is not None:
            box.uid("STORE", uid, "+FLAGS" if args["flagged"] else "-FLAGS", "(\\Flagged)")
            changed.append("flagged" if args["flagged"] else "unflagged")
        if not changed:
            raise NativeError("say what to mark: read and/or flagged")
        return f"message {uid} marked {' and '.join(changed)}"
    finally:
        box.logout()


def _move(login: dict[str, Any], args: dict[str, Any]) -> str:
    uid, target = str(args["uid"]), str(args["to_folder"])
    box = _imap(login)
    try:
        _folder(box, str(args.get("folder") or "INBOX"), write=True)
        status, _ = box.uid("COPY", uid, _quote(target))
        if status != "OK":
            raise NativeError(f"could not move it to {target!r} (list_folders shows the folders)")
        box.uid("STORE", uid, "+FLAGS", "(\\Deleted)")
        box.expunge()
        return f"message {uid} moved to {target}"
    finally:
        box.logout()


def _send(login: dict[str, Any], args: dict[str, Any]) -> str:
    message = EmailMessage()
    message["From"] = email.utils.formataddr((str(login.get("name") or ""), login["email"]))
    message["To"] = _addresses(args["to"])
    if args.get("cc"):
        message["Cc"] = _addresses(args["cc"])
    message["Subject"] = str(args.get("subject") or "")
    message["Date"] = email.utils.formatdate(localtime=True)
    message["Message-ID"] = email.utils.make_msgid(domain=login["email"].rsplit("@", 1)[-1])
    if args.get("in_reply_to"):
        message["In-Reply-To"] = str(args["in_reply_to"])
        message["References"] = str(args["in_reply_to"])
    message.set_content(str(args.get("body") or ""))
    recipients = [
        a
        for _, a in email.utils.getaddresses(
            [_addresses(args.get(k) or "") for k in ("to", "cc", "bcc")]
        )
        if a
    ]
    if not recipients:
        raise NativeError("`to` needs at least one address")
    try:
        if login["smtp_port"] == 465:
            server: smtplib.SMTP = smtplib.SMTP_SSL(
                login["smtp_host"], 465, context=ssl.create_default_context(), timeout=TIMEOUT_S
            )
        else:
            server = smtplib.SMTP(login["smtp_host"], login["smtp_port"], timeout=TIMEOUT_S)
            server.starttls(context=ssl.create_default_context())
        with server:
            server.login(login["username"], login["password"])
            server.send_message(message, to_addrs=recipients)
    except smtplib.SMTPAuthenticationError as exc:
        raise NativeError(
            "the mail server refused the login for sending — check the app password"
        ) from exc
    except (smtplib.SMTPException, OSError) as exc:
        raise NativeError(f"could not send: {exc}") from exc
    return f"sent to {', '.join(recipients)}: {message['Subject']!s}"


def _addresses(value: Any) -> str:
    if isinstance(value, list):
        return ", ".join(str(v) for v in value)
    return str(value)


def _login_check(login: dict[str, Any]) -> None:
    _imap(login).logout()


# --- the connector ----------------------------------------------------------------------------


async def _run(call: Call, fn: Any, *extra: Any) -> Any:
    login = settings_for(call.login())
    await _check_hosts(login)
    return await asyncio.to_thread(fn, login, *extra)


async def _check(call: Call) -> None:
    await _run(call, _login_check)


_FOLDER = {"type": "string", "description": "The folder (default INBOX)."}
_UID = {"type": "string", "description": "The message's uid, from search_mail."}

KINDS = {
    "mail": Kind(
        title="Mail",
        tools=[
            tool("list_folders", "The mailbox's folders.", read_only=True),
            tool(
                "search_mail",
                "Find messages, newest first: by sender, recipient, subject, words, dates, or "
                "unread only. Returns uid, date, from, subject, unread.",
                {
                    "folder": _FOLDER,
                    "from": {"type": "string"},
                    "to": {"type": "string"},
                    "subject": {"type": "string"},
                    "text": {"type": "string", "description": "Words anywhere in the message."},
                    "since": {"type": "string", "description": "YYYY-MM-DD"},
                    "before": {"type": "string", "description": "YYYY-MM-DD"},
                    "unread_only": {"type": "boolean"},
                    "limit": {"type": "integer", "description": "At most 50; default 20."},
                },
                read_only=True,
            ),
            tool(
                "read_mail",
                "One message: headers, its text, and the names of its attachments. Does not "
                "mark it read.",
                {"uid": _UID, "folder": _FOLDER},
                ("uid",),
                read_only=True,
            ),
            tool(
                "send_mail",
                "Send an email from this mailbox. in_reply_to = the message_id of the message "
                "being answered, to thread the reply.",
                {
                    "to": {"type": "string", "description": "Addresses, comma-separated."},
                    "cc": {"type": "string"},
                    "bcc": {"type": "string"},
                    "subject": {"type": "string"},
                    "body": {"type": "string", "description": "Plain text."},
                    "in_reply_to": {"type": "string"},
                },
                ("to", "subject", "body"),
            ),
            tool(
                "mark_mail",
                "Mark a message read or unread, flagged or not.",
                {
                    "uid": _UID,
                    "folder": _FOLDER,
                    "read": {"type": "boolean"},
                    "flagged": {"type": "boolean"},
                },
                ("uid",),
            ),
            tool(
                "move_mail",
                "Move a message to another folder (Archive, Trash, …).",
                {"uid": _UID, "folder": _FOLDER, "to_folder": {"type": "string"}},
                ("uid", "to_folder"),
            ),
        ],
        handlers={
            "list_folders": lambda c: _run(c, _list_folders),
            "search_mail": lambda c: _run(c, _search, c.args),
            "read_mail": lambda c: _run(c, _read, {**c.args, "uid": c.need("uid")}),
            "send_mail": lambda c: _run(c, _send, {**c.args, "to": c.need("to")}),
            "mark_mail": lambda c: _run(c, _flag, {**c.args, "uid": c.need("uid")}),
            "move_mail": lambda c: _run(
                c, _move, {**c.args, "uid": c.need("uid"), "to_folder": c.need("to_folder")}
            ),
        },
        check=_check,
    ),
}
