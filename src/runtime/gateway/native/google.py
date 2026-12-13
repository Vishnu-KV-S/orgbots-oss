"""`native://gmail`, `native://google-calendar`, `native://google-drive` — Google
Workspace, through Google's own REST APIs, with the person's OAuth token.

Three connectors, not one, so a person can give agents their calendar without their
mail. Each is connected with "Connect with Google" (`gateway.connect_oauth`), asking
only for its own scopes.
"""

from __future__ import annotations

import base64
import email.policy
import json
import uuid
from email.message import EmailMessage
from typing import Any
from urllib.parse import quote

from runtime.gateway.native import Call, Kind, NativeError, tool
from runtime.gateway.native.mail import html_to_text
from runtime.org.extract import READ_SECONDS, read_bounded
from runtime.org.extract import _pdf as pdf_text

GMAIL = "https://gmail.googleapis.com/gmail/v1/users/me"
CALENDAR = "https://www.googleapis.com/calendar/v3"
DRIVE = "https://www.googleapis.com/drive/v3"
UPLOAD = "https://www.googleapis.com/upload/drive/v3"
BODY_CHARS = 20_000
FILE_CHARS = 30_000


# --- Gmail -------------------------------------------------------------------------------


def _header(message: dict[str, Any], name: str) -> str:
    for h in (message.get("payload") or {}).get("headers") or []:
        if str(h.get("name", "")).lower() == name.lower():
            return str(h.get("value") or "")
    return ""


def _decode(data: str) -> str:
    return base64.urlsafe_b64decode(data + "=" * (-len(data) % 4)).decode("utf-8", errors="replace")


def _body(part: dict[str, Any]) -> tuple[str, str]:
    """(plain, html) found anywhere in a message's parts."""
    plain = html = ""
    kind = part.get("mimeType", "")
    data = (part.get("body") or {}).get("data")
    if data and kind == "text/plain":
        plain = _decode(data)
    elif data and kind == "text/html":
        html = _decode(data)
    for sub in part.get("parts") or []:
        p, h = _body(sub)
        plain, html = plain or p, html or h
    return plain, html


def _attachments(part: dict[str, Any]) -> list[str]:
    names = [part["filename"]] if part.get("filename") else []
    for sub in part.get("parts") or []:
        names += _attachments(sub)
    return names


def _brief(m: dict[str, Any]) -> dict[str, Any]:
    labels = m.get("labelIds") or []
    return {
        "id": m.get("id"),
        "thread_id": m.get("threadId"),
        "date": _header(m, "Date"),
        "from": _header(m, "From"),
        "to": _header(m, "To"),
        "subject": _header(m, "Subject"),
        "snippet": m.get("snippet", ""),
        "unread": "UNREAD" in labels,
        "labels": labels,
    }


async def _gmail_search(call: Call) -> Any:
    limit = max(1, min(int(call.arg("limit", 20)), 50))
    found = await call.api(
        "GET", f"{GMAIL}/messages", params={"q": call.arg("query", ""), "maxResults": limit}
    )
    out = []
    for item in found.get("messages") or []:
        m = await call.api(
            "GET",
            f"{GMAIL}/messages/{item['id']}",
            params=[("format", "metadata")]
            + [("metadataHeaders", h) for h in ("From", "To", "Subject", "Date")],
        )
        out.append(_brief(m))
    return out or "no messages match"


async def _gmail_read(call: Call) -> Any:
    m = await call.api(
        "GET", f"{GMAIL}/messages/{quote(str(call.need('id')))}", params={"format": "full"}
    )
    plain, markup = _body(m.get("payload") or {})
    text = plain or html_to_text(markup)
    return {
        **_brief(m),
        "cc": _header(m, "Cc"),
        "message_id": _header(m, "Message-ID"),
        "body": text[:BODY_CHARS] + ("\n… (cut)" if len(text) > BODY_CHARS else ""),
        "attachments": _attachments(m.get("payload") or {}),
    }


async def _compose(call: Call) -> dict[str, Any]:
    message = EmailMessage(policy=email.policy.SMTP)
    message["To"] = call.need("to")
    if call.arg("cc"):
        message["Cc"] = call.arg("cc")
    if call.arg("bcc"):
        message["Bcc"] = call.arg("bcc")
    message["Subject"] = str(call.arg("subject", ""))
    body: dict[str, Any] = {}
    reply = call.arg("reply_to_id")
    if reply:
        original = await call.api(
            "GET",
            f"{GMAIL}/messages/{quote(str(reply))}",
            params=[("format", "metadata"), ("metadataHeaders", "Message-ID")],
        )
        ref = _header(original, "Message-ID")
        if ref:
            message["In-Reply-To"] = ref
            message["References"] = ref
        body["threadId"] = original.get("threadId")
    message.set_content(str(call.arg("body", "")))
    body["raw"] = base64.urlsafe_b64encode(message.as_bytes()).decode()
    return body


async def _gmail_send(call: Call) -> Any:
    sent = await call.api("POST", f"{GMAIL}/messages/send", json=await _compose(call))
    return f"sent (id {sent.get('id')})"


async def _gmail_draft(call: Call) -> Any:
    draft = await call.api("POST", f"{GMAIL}/drafts", json={"message": await _compose(call)})
    return f"draft saved (id {draft.get('id')}); the person can open and send it from Gmail"


async def _gmail_labels(call: Call) -> Any:
    found = await call.api("GET", f"{GMAIL}/labels")
    return [{"id": lab["id"], "name": lab["name"]} for lab in found.get("labels") or []]


async def _gmail_modify(call: Call) -> Any:
    body = {
        "addLabelIds": list(call.arg("add_labels", [])),
        "removeLabelIds": list(call.arg("remove_labels", [])),
    }
    if call.arg("read") is not None:
        (body["removeLabelIds"] if call.args["read"] else body["addLabelIds"]).append("UNREAD")
    if call.arg("archive"):
        body["removeLabelIds"].append("INBOX")
    if not (body["addLabelIds"] or body["removeLabelIds"]):
        raise NativeError("say what to change: read, archive, add_labels or remove_labels")
    await call.api("POST", f"{GMAIL}/messages/{quote(str(call.need('id')))}/modify", json=body)
    return "done"


async def _gmail_check(call: Call) -> None:
    await call.api("GET", f"{GMAIL}/profile")


_MAIL_ID = {"type": "string", "description": "The message's id, from search_mail."}
_COMPOSE = {
    "to": {"type": "string", "description": "Addresses, comma-separated."},
    "cc": {"type": "string"},
    "bcc": {"type": "string"},
    "subject": {"type": "string"},
    "body": {"type": "string", "description": "Plain text."},
    "reply_to_id": {"type": "string", "description": "A message id, to reply in its thread."},
}

# --- Calendar ------------------------------------------------------------------------------


def _when(value: Any, zone: str | None) -> dict[str, Any]:
    text = str(value)
    if len(text) == 10:
        return {"date": text}
    out: dict[str, Any] = {"dateTime": text}
    if zone:
        out["timeZone"] = zone
    return out


def _event(e: dict[str, Any]) -> dict[str, Any]:
    start, end = e.get("start") or {}, e.get("end") or {}
    return {
        "id": e.get("id"),
        "summary": e.get("summary", ""),
        "start": start.get("dateTime") or start.get("date"),
        "end": end.get("dateTime") or end.get("date"),
        "location": e.get("location", ""),
        "attendees": [a.get("email") for a in e.get("attendees") or []],
        "meet": (e.get("hangoutLink") or ""),
        "link": e.get("htmlLink", ""),
        "status": e.get("status", ""),
    }


def _cal(call: Call) -> str:
    return quote(str(call.arg("calendar_id", "primary")), safe="")


async def _cal_list(call: Call) -> Any:
    found = await call.api("GET", f"{CALENDAR}/users/me/calendarList")
    return [
        {"id": c["id"], "name": c.get("summary"), "primary": c.get("primary", False)}
        for c in found.get("items") or []
    ]


async def _cal_events(call: Call) -> Any:
    params: dict[str, Any] = {
        "singleEvents": "true",
        "orderBy": "startTime",
        "maxResults": max(1, min(int(call.arg("limit", 25)), 100)),
        "timeMin": call.need("start"),
    }
    if call.arg("end"):
        params["timeMax"] = call.arg("end")
    if call.arg("query"):
        params["q"] = call.arg("query")
    found = await call.api("GET", f"{CALENDAR}/calendars/{_cal(call)}/events", params=params)
    return [_event(e) for e in found.get("items") or []] or "no events in that time"


def _event_body(call: Call) -> dict[str, Any]:
    zone = call.arg("timezone")
    body: dict[str, Any] = {}
    for key in ("summary", "description", "location"):
        if call.arg(key) is not None:
            body[key] = call.arg(key)
    if call.arg("start"):
        body["start"] = _when(call.arg("start"), zone)
    if call.arg("end"):
        body["end"] = _when(call.arg("end"), zone)
    if call.arg("attendees"):
        people = call.arg("attendees")
        people = people if isinstance(people, list) else str(people).split(",")
        body["attendees"] = [{"email": p.strip()} for p in people if str(p).strip()]
    if call.arg("meet"):
        body["conferenceData"] = {"createRequest": {"requestId": uuid.uuid4().hex}}
    return body


async def _cal_create(call: Call) -> Any:
    call.need("summary")
    call.need("start")
    call.need("end")
    made = await call.api(
        "POST",
        f"{CALENDAR}/calendars/{_cal(call)}/events",
        params={
            "conferenceDataVersion": 1,
            "sendUpdates": "all" if call.arg("notify", True) else "none",
        },
        json=_event_body(call),
    )
    return _event(made)


async def _cal_update(call: Call) -> Any:
    body = _event_body(call)
    if not body:
        raise NativeError("say what changes: summary, start, end, location, description, attendees")
    done = await call.api(
        "PATCH",
        f"{CALENDAR}/calendars/{_cal(call)}/events/{quote(str(call.need('event_id')))}",
        params={
            "conferenceDataVersion": 1,
            "sendUpdates": "all" if call.arg("notify", True) else "none",
        },
        json=body,
    )
    return _event(done)


async def _cal_delete(call: Call) -> Any:
    await call.api(
        "DELETE",
        f"{CALENDAR}/calendars/{_cal(call)}/events/{quote(str(call.need('event_id')))}",
        params={"sendUpdates": "all" if call.arg("notify", True) else "none"},
    )
    return "event deleted"


async def _cal_busy(call: Call) -> Any:
    people = call.arg("emails", ["primary"])
    people = people if isinstance(people, list) else str(people).split(",")
    found = await call.api(
        "POST",
        f"{CALENDAR}/freeBusy",
        json={
            "timeMin": call.need("start"),
            "timeMax": call.need("end"),
            "items": [{"id": p.strip()} for p in people],
        },
    )
    return {k: v.get("busy", []) for k, v in (found.get("calendars") or {}).items()}


async def _cal_check(call: Call) -> None:
    await call.api("GET", f"{CALENDAR}/users/me/calendarList", params={"maxResults": 1})


_EVENT = {
    "calendar_id": {"type": "string", "description": "Default: the primary calendar."},
    "summary": {"type": "string"},
    "start": {
        "type": "string",
        "description": "2026-12-10T15:00:00+05:30, or 2026-12-10 for all day.",
    },
    "end": {"type": "string"},
    "timezone": {"type": "string", "description": "e.g. Asia/Colombo"},
    "description": {"type": "string"},
    "location": {"type": "string"},
    "attendees": {"type": "string", "description": "Emails, comma-separated."},
    "meet": {"type": "boolean", "description": "Add a Google Meet link."},
    "notify": {"type": "boolean", "description": "Email the attendees (default true)."},
}

# --- Drive ---------------------------------------------------------------------------------

_EXPORT = {
    "application/vnd.google-apps.document": "text/plain",
    "application/vnd.google-apps.spreadsheet": "text/csv",
    "application/vnd.google-apps.presentation": "text/plain",
}


async def _drive_search(call: Call) -> Any:
    words = str(call.arg("query", "")).replace("\\", "\\\\").replace("'", "\\'")
    q = "trashed = false" + (
        f" and (name contains '{words}' or fullText contains '{words}')" if words else ""
    )
    params = {
        "q": q,
        "pageSize": max(1, min(int(call.arg("limit", 20)), 50)),
        "fields": "files(id,name,mimeType,modifiedTime,webViewLink)",
        "supportsAllDrives": "true",
        "includeItemsFromAllDrives": "true",
    }
    if not words:
        # Drive cannot order a full-text search; with no words, newest first.
        params["orderBy"] = "modifiedTime desc"
    found = await call.api("GET", f"{DRIVE}/files", params=params)
    return [
        {
            "id": f["id"],
            "name": f["name"],
            "type": f["mimeType"],
            "modified": f.get("modifiedTime"),
            "link": f.get("webViewLink"),
        }
        for f in found.get("files") or []
    ] or "no files match"


async def _drive_read(call: Call) -> Any:
    file_id = quote(str(call.need("file_id")))
    meta = await call.api(
        "GET",
        f"{DRIVE}/files/{file_id}",
        params={"fields": "id,name,mimeType,size", "supportsAllDrives": "true"},
    )
    kind = meta.get("mimeType", "")
    if kind in _EXPORT:
        data = await call.api(
            "GET", f"{DRIVE}/files/{file_id}/export", params={"mimeType": _EXPORT[kind]}
        )
    elif kind.startswith("application/vnd.google-apps"):
        raise NativeError(
            f"{meta.get('name')} is a {kind.rsplit('.', 1)[-1]}, which has no text to read"
        )
    else:
        if int(meta.get("size") or 0) > 10 * 1024 * 1024:
            raise NativeError(f"{meta.get('name')} is over 10 MB; open it in Drive")
        data = await call.api(
            "GET", f"{DRIVE}/files/{file_id}", params={"alt": "media", "supportsAllDrives": "true"}
        )
    # Off the event loop, on the file readers' own threads and against a deadline: a
    # crafted PDF can take a long while to read.
    try:
        text = await read_bounded(_file_text, data, kind)
    except TimeoutError as exc:
        raise NativeError(
            f"{meta.get('name')} took over {READ_SECONDS:.0f}s to read; open it in Drive"
        ) from exc
    return (
        f"{meta.get('name')} ({kind}):\n"
        + text[:FILE_CHARS]
        + ("\n… (cut)" if len(text) > FILE_CHARS else "")
    )


def _file_text(data: Any, kind: str) -> str:
    if isinstance(data, dict | list):
        return json.dumps(data, ensure_ascii=False)[:FILE_CHARS]
    raw = bytes(data)
    if kind == "application/pdf" or raw[:5] == b"%PDF-":
        try:
            return pdf_text(raw)  # at most PDF_PAGES pages, as the drive reads them
        except Exception as exc:
            raise NativeError(f"the PDF's text could not be read ({type(exc).__name__})") from exc
    if kind.startswith("text/") or kind in ("application/json", "application/xml", "text/csv"):
        return raw.decode("utf-8", errors="replace")
    raise NativeError(f"a {kind} file has no text to read here")


async def _drive_create(call: Call) -> Any:
    name = str(call.need("name"))
    as_doc = call.arg("as", "doc")
    target = {
        "doc": ("application/vnd.google-apps.document", "text/plain"),
        "sheet": ("application/vnd.google-apps.spreadsheet", "text/csv"),
        "text": ("text/plain", "text/plain"),
    }.get(as_doc)
    if target is None:
        raise NativeError("`as` is doc, sheet (CSV text) or text")
    meta: dict[str, Any] = {"name": name, "mimeType": target[0]}
    if call.arg("folder_id"):
        meta["parents"] = [call.arg("folder_id")]
    boundary = "orgbots-upload-boundary"
    parts = [("application/json", json.dumps(meta)), (target[1], str(call.arg("text", "")))]
    body = (
        "".join(
            f"--{boundary}\r\nContent-Type: {kind}; charset=UTF-8\r\n\r\n{data}\r\n"
            for kind, data in parts
        )
        + f"--{boundary}--"
    ).encode()
    made = await call.api(
        "POST",
        f"{UPLOAD}/files",
        params={"uploadType": "multipart", "fields": "id,name,webViewLink"},
        headers={"Content-Type": f"multipart/related; boundary={boundary}"},
        content=body,
    )
    return {"id": made.get("id"), "name": made.get("name"), "link": made.get("webViewLink")}


async def _drive_check(call: Call) -> None:
    await call.api("GET", f"{DRIVE}/about", params={"fields": "user"})


KINDS = {
    "gmail": Kind(
        title="Gmail",
        tools=[
            tool(
                "search_mail",
                "Find messages with Gmail's search syntax (from:, to:, subject:, is:unread, "
                "newer_than:2d, has:attachment, label:…), newest first.",
                {"query": {"type": "string"}, "limit": {"type": "integer", "description": "≤50"}},
                read_only=True,
            ),
            tool(
                "read_mail",
                "One message: headers, text, attachment names.",
                {"id": _MAIL_ID},
                ("id",),
                read_only=True,
            ),
            tool(
                "send_mail",
                "Send an email from this Gmail account.",
                _COMPOSE,
                ("to", "subject", "body"),
            ),
            tool(
                "draft_mail",
                "Save an email as a draft for the person to check and send.",
                _COMPOSE,
                ("to", "subject", "body"),
            ),
            tool("list_labels", "The account's labels.", read_only=True),
            tool(
                "update_mail",
                "Mark read or unread, archive, or add and remove labels.",
                {
                    "id": _MAIL_ID,
                    "read": {"type": "boolean"},
                    "archive": {"type": "boolean"},
                    "add_labels": {"type": "array", "items": {"type": "string"}},
                    "remove_labels": {"type": "array", "items": {"type": "string"}},
                },
                ("id",),
            ),
        ],
        handlers={
            "search_mail": _gmail_search,
            "read_mail": _gmail_read,
            "send_mail": _gmail_send,
            "draft_mail": _gmail_draft,
            "list_labels": _gmail_labels,
            "update_mail": _gmail_modify,
        },
        check=_gmail_check,
    ),
    "google-calendar": Kind(
        title="Google Calendar",
        tools=[
            tool("list_calendars", "The calendars this account sees.", read_only=True),
            tool(
                "list_events",
                "Events between start and end (ISO times), soonest first.",
                {
                    "calendar_id": _EVENT["calendar_id"],
                    "start": _EVENT["start"],
                    "end": _EVENT["end"],
                    "query": {"type": "string", "description": "Words to find in events."},
                    "limit": {"type": "integer"},
                },
                ("start",),
                read_only=True,
            ),
            tool(
                "create_event",
                "Add an event, inviting attendees.",
                _EVENT,
                ("summary", "start", "end"),
            ),
            tool(
                "update_event",
                "Change an event: only the fields given.",
                {"event_id": {"type": "string"}, **_EVENT},
                ("event_id",),
            ),
            tool(
                "delete_event",
                "Cancel an event.",
                {
                    "event_id": {"type": "string"},
                    "calendar_id": _EVENT["calendar_id"],
                    "notify": _EVENT["notify"],
                },
                ("event_id",),
            ),
            tool(
                "free_busy",
                "When people are busy between start and end — to find a time that suits all.",
                {"start": _EVENT["start"], "end": _EVENT["end"], "emails": {"type": "string"}},
                ("start", "end"),
                read_only=True,
            ),
        ],
        handlers={
            "list_calendars": _cal_list,
            "list_events": _cal_events,
            "create_event": _cal_create,
            "update_event": _cal_update,
            "delete_event": _cal_delete,
            "free_busy": _cal_busy,
        },
        check=_cal_check,
    ),
    "google-drive": Kind(
        title="Google Drive",
        tools=[
            tool(
                "search_files",
                "Find files by name or contents (most recently changed first with no query).",
                {"query": {"type": "string"}, "limit": {"type": "integer"}},
                read_only=True,
            ),
            tool(
                "read_file",
                "A file's text: Docs and Slides as text, Sheets as CSV, PDFs and text files.",
                {"file_id": {"type": "string"}},
                ("file_id",),
                read_only=True,
            ),
            tool(
                "create_file",
                "Make a Google Doc (as=doc), a Sheet from CSV text (as=sheet) or a text file.",
                {
                    "name": {"type": "string"},
                    "text": {"type": "string"},
                    "as": {"type": "string", "enum": ["doc", "sheet", "text"]},
                    "folder_id": {"type": "string"},
                },
                ("name", "text"),
            ),
        ],
        handlers={
            "search_files": _drive_search,
            "read_file": _drive_read,
            "create_file": _drive_create,
        },
        check=_drive_check,
    ),
}
