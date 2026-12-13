"""`native://outlook-mail`, `native://outlook-calendar`, `native://onedrive`,
`native://teams` — Microsoft 365, through Microsoft Graph, with the person's OAuth token.

The work Teams and Outlook hold — the inbox, the meetings, the files, the chats — reached
by agents without a seat of anything: Graph is Microsoft's own API, and the token is the
person's own sign-in ("Connect with Microsoft", `gateway.connect_oauth`).
"""

from __future__ import annotations

from typing import Any
from urllib.parse import quote

from runtime.gateway.native import Call, Kind, NativeError, tool
from runtime.gateway.native.mail import html_to_text
from runtime.org.extract import READ_SECONDS, read_bounded
from runtime.org.extract import _pdf as pdf_text

GRAPH = "https://graph.microsoft.com/v1.0"
BODY_CHARS = 20_000
FILE_CHARS = 30_000


_TEXT = {"Prefer": 'outlook.body-content-type="text"'}


def _people(value: Any) -> list[dict[str, Any]]:
    items = value if isinstance(value, list) else str(value or "").split(",")
    return [{"emailAddress": {"address": str(a).strip()}} for a in items if str(a).strip()]


def _who(entry: dict[str, Any] | None) -> str:
    address = (entry or {}).get("emailAddress") or {}
    name, mail = address.get("name") or "", address.get("address") or ""
    return f"{name} <{mail}>" if name and mail and name != mail else mail or name


# --- Outlook mail ------------------------------------------------------------------------------


def _brief(m: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": m.get("id"),
        "date": m.get("receivedDateTime"),
        "from": _who(m.get("from")),
        "to": ", ".join(_who(r) for r in m.get("toRecipients") or []),
        "subject": m.get("subject", ""),
        "preview": m.get("bodyPreview", ""),
        "unread": not m.get("isRead", True),
    }


async def _mail_search(call: Call) -> Any:
    folder = quote(str(call.arg("folder", "inbox")))
    params: dict[str, Any] = {
        "$top": max(1, min(int(call.arg("limit", 20)), 50)),
        "$select": "id,receivedDateTime,from,toRecipients,subject,bodyPreview,isRead",
    }
    if call.arg("query"):
        # $search cannot be combined with $filter or $orderby; it is newest first anyway.
        params["$search"] = '"' + str(call.arg("query")).replace('"', "") + '"'
    else:
        params["$orderby"] = "receivedDateTime desc"
        if call.arg("unread_only"):
            params["$filter"] = "isRead eq false"
    found = await call.api("GET", f"{GRAPH}/me/mailFolders/{folder}/messages", params=params)
    return [_brief(m) for m in found.get("value") or []] or "no messages match"


async def _mail_read(call: Call) -> Any:
    m = await call.api(
        "GET",
        f"{GRAPH}/me/messages/{quote(str(call.need('id')))}",
        headers=_TEXT,
        params={"$expand": "attachments($select=name,contentType)"},
    )
    body = (m.get("body") or {}).get("content") or ""
    if (m.get("body") or {}).get("contentType") == "html":
        body = html_to_text(body)
    return {
        **_brief(m),
        "cc": ", ".join(_who(r) for r in m.get("ccRecipients") or []),
        "body": body[:BODY_CHARS] + ("\n… (cut)" if len(body) > BODY_CHARS else ""),
        "attachments": [a.get("name") for a in m.get("attachments") or []],
    }


async def _mail_send(call: Call) -> Any:
    message = {
        "subject": str(call.arg("subject", "")),
        "body": {"contentType": "Text", "content": str(call.arg("body", ""))},
        "toRecipients": _people(call.need("to")),
        "ccRecipients": _people(call.arg("cc")),
        "bccRecipients": _people(call.arg("bcc")),
    }
    await call.api(
        "POST", f"{GRAPH}/me/sendMail", json={"message": message, "saveToSentItems": True}
    )
    return "sent"


async def _mail_reply(call: Call) -> Any:
    which = "replyAll" if call.arg("all") else "reply"
    await call.api(
        "POST",
        f"{GRAPH}/me/messages/{quote(str(call.need('id')))}/{which}",
        json={"comment": str(call.need("body"))},
    )
    return "replied"


async def _mail_update(call: Call) -> Any:
    mid = quote(str(call.need("id")))
    done = []
    if call.arg("read") is not None:
        await call.api(
            "PATCH", f"{GRAPH}/me/messages/{mid}", json={"isRead": bool(call.args["read"])}
        )
        done.append("marked " + ("read" if call.args["read"] else "unread"))
    if call.arg("move_to"):
        await call.api(
            "POST", f"{GRAPH}/me/messages/{mid}/move", json={"destinationId": call.arg("move_to")}
        )
        done.append(f"moved to {call.arg('move_to')}")
    if not done:
        raise NativeError(
            "say what to change: read, or move_to (a folder: archive, deleteditems, …)"
        )
    return "; ".join(done)


async def _mail_folders(call: Call) -> Any:
    found = await call.api("GET", f"{GRAPH}/me/mailFolders", params={"$top": 50})
    return [
        {"id": f["id"], "name": f.get("displayName"), "unread": f.get("unreadItemCount")}
        for f in found.get("value") or []
    ]


async def _me(call: Call) -> None:
    await call.api("GET", f"{GRAPH}/me", params={"$select": "id"})


_COMPOSE = {
    "to": {"type": "string", "description": "Addresses, comma-separated."},
    "cc": {"type": "string"},
    "bcc": {"type": "string"},
    "subject": {"type": "string"},
    "body": {"type": "string", "description": "Plain text."},
}
_MAIL_ID = {"type": "string", "description": "The message's id, from search_mail."}

# --- Outlook calendar --------------------------------------------------------------------------


def _event(e: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": e.get("id"),
        "subject": e.get("subject", ""),
        "start": (e.get("start") or {}).get("dateTime"),
        "end": (e.get("end") or {}).get("dateTime"),
        "timezone": (e.get("start") or {}).get("timeZone"),
        "location": (e.get("location") or {}).get("displayName", ""),
        "attendees": [_who(a) for a in e.get("attendees") or []],
        "online_meeting": ((e.get("onlineMeeting") or {}).get("joinUrl")) or "",
        "organizer": _who(e.get("organizer")),
        "link": e.get("webLink", ""),
    }


def _zone(call: Call) -> str:
    return str(call.arg("timezone", "UTC"))


async def _cal_events(call: Call) -> Any:
    found = await call.api(
        "GET",
        f"{GRAPH}/me/calendarView",
        headers={"Prefer": f'outlook.timezone="{_zone(call)}"'},
        params={
            "startDateTime": call.need("start"),
            "endDateTime": call.need("end"),
            "$top": max(1, min(int(call.arg("limit", 25)), 100)),
            "$orderby": "start/dateTime",
            "$select": "id,subject,start,end,location,attendees,onlineMeeting,organizer,webLink",
        },
    )
    return [_event(e) for e in found.get("value") or []] or "no events in that time"


def _event_body(call: Call) -> dict[str, Any]:
    zone = _zone(call)
    body: dict[str, Any] = {}
    if call.arg("subject") is not None:
        body["subject"] = call.arg("subject")
    if call.arg("body") is not None:
        body["body"] = {"contentType": "Text", "content": call.arg("body")}
    if call.arg("start"):
        body["start"] = {"dateTime": call.arg("start"), "timeZone": zone}
    if call.arg("end"):
        body["end"] = {"dateTime": call.arg("end"), "timeZone": zone}
    if call.arg("location"):
        body["location"] = {"displayName": call.arg("location")}
    if call.arg("attendees"):
        body["attendees"] = [{**p, "type": "required"} for p in _people(call.arg("attendees"))]
    if call.arg("teams_meeting"):
        body["isOnlineMeeting"] = True
        body["onlineMeetingProvider"] = "teamsForBusiness"
    return body


async def _cal_create(call: Call) -> Any:
    for key in ("subject", "start", "end"):
        call.need(key)
    return _event(await call.api("POST", f"{GRAPH}/me/events", json=_event_body(call)))


async def _cal_update(call: Call) -> Any:
    body = _event_body(call)
    if not body:
        raise NativeError("say what changes: subject, start, end, location, attendees, body")
    return _event(
        await call.api("PATCH", f"{GRAPH}/me/events/{quote(str(call.need('event_id')))}", json=body)
    )


async def _cal_cancel(call: Call) -> Any:
    eid = quote(str(call.need("event_id")))
    await call.api(
        "POST", f"{GRAPH}/me/events/{eid}/cancel", json={"comment": str(call.arg("comment", ""))}
    )
    return "event cancelled; attendees were told"


async def _cal_schedule(call: Call) -> Any:
    people = [p["emailAddress"]["address"] for p in _people(call.need("emails"))]
    found = await call.api(
        "POST",
        f"{GRAPH}/me/calendar/getSchedule",
        json={
            "schedules": people,
            "startTime": {"dateTime": call.need("start"), "timeZone": _zone(call)},
            "endTime": {"dateTime": call.need("end"), "timeZone": _zone(call)},
            "availabilityViewInterval": 30,
        },
    )
    return [
        {
            "who": s.get("scheduleId"),
            "busy": [
                {
                    "start": i["start"]["dateTime"],
                    "end": i["end"]["dateTime"],
                    "status": i.get("status"),
                }
                for i in s.get("scheduleItems") or []
            ],
        }
        for s in found.get("value") or []
    ]


_EVENT = {
    "subject": {"type": "string"},
    "start": {"type": "string", "description": "2026-12-10T15:00:00 (in `timezone`)"},
    "end": {"type": "string"},
    "timezone": {
        "type": "string",
        "description": "e.g. Sri Lanka Standard Time or Asia/Colombo; default UTC",
    },
    "body": {"type": "string"},
    "location": {"type": "string"},
    "attendees": {"type": "string", "description": "Emails, comma-separated."},
    "teams_meeting": {"type": "boolean", "description": "Add a Teams meeting link."},
}

# --- OneDrive ----------------------------------------------------------------------------------


def _item(i: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": i.get("id"),
        "name": i.get("name"),
        "folder": "folder" in i,
        "size": i.get("size"),
        "modified": i.get("lastModifiedDateTime"),
        "link": i.get("webUrl"),
    }


async def _drive_search(call: Call) -> Any:
    words = str(call.arg("query", "")).replace("'", "''")
    if words:
        found = await call.api(
            "GET", f"{GRAPH}/me/drive/root/search(q='{quote(words)}')", params={"$top": 25}
        )
    else:
        found = await call.api("GET", f"{GRAPH}/me/drive/recent", params={"$top": 25})
    return [_item(i) for i in found.get("value") or []] or "no files match"


async def _drive_read(call: Call) -> Any:
    iid = quote(str(call.need("file_id")))
    meta = await call.api(
        "GET", f"{GRAPH}/me/drive/items/{iid}", params={"$select": "name,size,file"}
    )
    name = str(meta.get("name") or "")
    kind = ((meta.get("file") or {}).get("mimeType")) or ""
    lower = name.lower()
    if lower.endswith((".docx", ".doc", ".pptx", ".ppt", ".xlsx", ".xls", ".odt", ".rtf")):
        # Graph converts Office files to PDF; the PDF's text is what an agent can read.
        data = await call.api(
            "GET", f"{GRAPH}/me/drive/items/{iid}/content", params={"format": "pdf"}
        )
        kind = "application/pdf"
    else:
        if int(meta.get("size") or 0) > 10 * 1024 * 1024:
            raise NativeError(f"{name} is over 10 MB; open it in OneDrive")
        data = await call.api("GET", f"{GRAPH}/me/drive/items/{iid}/content")
    raw = data if isinstance(data, bytes | bytearray) else str(data).encode()
    if kind == "application/pdf" or raw[:5] == b"%PDF-":
        try:
            # Off the event loop, on the file readers' own threads, against a deadline
            # and at most PDF_PAGES pages: a crafted PDF can take a long while to read.
            text = await read_bounded(pdf_text, bytes(raw))
        except TimeoutError as exc:
            raise NativeError(
                f"{name} took over {READ_SECONDS:.0f}s to read; open it in OneDrive"
            ) from exc
        except Exception as exc:
            raise NativeError(f"the file's text could not be read ({type(exc).__name__})") from exc
    elif kind.startswith("text/") or lower.endswith(
        (".txt", ".md", ".csv", ".json", ".xml", ".html")
    ):
        text = bytes(raw).decode("utf-8", errors="replace")
    else:
        raise NativeError(f"{name} ({kind or 'unknown type'}) has no text to read here")
    return f"{name}:\n" + text[:FILE_CHARS] + ("\n… (cut)" if len(text) > FILE_CHARS else "")


async def _drive_write(call: Call) -> Any:
    path = str(call.need("path")).strip("/")
    made = await call.api(
        "PUT",
        f"{GRAPH}/me/drive/root:/{quote(path)}:/content",
        headers={"Content-Type": "text/plain; charset=utf-8"},
        content=str(call.arg("text", "")).encode(),
    )
    return _item(made)


# --- Teams -------------------------------------------------------------------------------------


def _message(m: dict[str, Any]) -> dict[str, Any]:
    body = (m.get("body") or {}).get("content") or ""
    if (m.get("body") or {}).get("contentType") == "html":
        body = html_to_text(body)
    sender = ((m.get("from") or {}).get("user") or {}).get("displayName") or ""
    return {"id": m.get("id"), "from": sender, "at": m.get("createdDateTime"), "text": body[:2_000]}


async def _teams_chats(call: Call) -> Any:
    found = await call.api(
        "GET",
        f"{GRAPH}/me/chats",
        params={"$top": 30, "$expand": "members"},
    )
    return [
        {
            "id": c["id"],
            "topic": c.get("topic")
            or ", ".join(m.get("displayName", "") for m in c.get("members") or []),
            "type": c.get("chatType"),
        }
        for c in found.get("value") or []
    ]


async def _teams_read_chat(call: Call) -> Any:
    found = await call.api(
        "GET",
        f"{GRAPH}/me/chats/{quote(str(call.need('chat_id')))}/messages",
        params={"$top": max(1, min(int(call.arg("limit", 20)), 50))},
    )
    return [_message(m) for m in found.get("value") or [] if m.get("messageType") == "message"]


async def _teams_send_chat(call: Call) -> Any:
    await call.api(
        "POST",
        f"{GRAPH}/me/chats/{quote(str(call.need('chat_id')))}/messages",
        json={"body": {"content": str(call.need("text"))}},
    )
    return "sent"


async def _teams_teams(call: Call) -> Any:
    found = await call.api("GET", f"{GRAPH}/me/joinedTeams")
    teams = []
    for t in found.get("value") or []:
        channels = await call.api(
            "GET", f"{GRAPH}/teams/{t['id']}/channels", params={"$select": "id,displayName"}
        )
        teams.append(
            {
                "team_id": t["id"],
                "team": t.get("displayName"),
                "channels": [
                    {"channel_id": c["id"], "name": c.get("displayName")}
                    for c in channels.get("value") or []
                ],
            }
        )
    return teams


async def _teams_post(call: Call) -> Any:
    team, channel = quote(str(call.need("team_id"))), quote(str(call.need("channel_id")))
    await call.api(
        "POST",
        f"{GRAPH}/teams/{team}/channels/{channel}/messages",
        json={"body": {"content": str(call.need("text"))}},
    )
    return "posted"


KINDS = {
    "outlook-mail": Kind(
        title="Outlook Mail",
        tools=[
            tool(
                "search_mail",
                "Messages in a folder, newest first; query searches subject, body and people.",
                {
                    "query": {"type": "string"},
                    "folder": {
                        "type": "string",
                        "description": "inbox (default), sentitems, archive, or an id",
                    },
                    "unread_only": {"type": "boolean"},
                    "limit": {"type": "integer"},
                },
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
                "Send an email from this Outlook account.",
                _COMPOSE,
                ("to", "subject", "body"),
            ),
            tool(
                "reply_mail",
                "Reply to a message in its thread (all = reply to everyone).",
                {"id": _MAIL_ID, "body": {"type": "string"}, "all": {"type": "boolean"}},
                ("id", "body"),
            ),
            tool(
                "update_mail",
                "Mark read or unread, or move to a folder.",
                {"id": _MAIL_ID, "read": {"type": "boolean"}, "move_to": {"type": "string"}},
                ("id",),
            ),
            tool("list_folders", "The mail folders, with unread counts.", read_only=True),
        ],
        handlers={
            "search_mail": _mail_search,
            "read_mail": _mail_read,
            "send_mail": _mail_send,
            "reply_mail": _mail_reply,
            "update_mail": _mail_update,
            "list_folders": _mail_folders,
        },
        check=_me,
    ),
    "outlook-calendar": Kind(
        title="Outlook Calendar",
        tools=[
            tool(
                "list_events",
                "Events between start and end, soonest first.",
                {
                    "start": _EVENT["start"],
                    "end": _EVENT["end"],
                    "timezone": _EVENT["timezone"],
                    "limit": {"type": "integer"},
                },
                ("start", "end"),
                read_only=True,
            ),
            tool(
                "create_event",
                "Add an event and invite attendees; teams_meeting adds a Teams link.",
                _EVENT,
                ("subject", "start", "end"),
            ),
            tool(
                "update_event",
                "Change an event: only the fields given.",
                {"event_id": {"type": "string"}, **_EVENT},
                ("event_id",),
            ),
            tool(
                "cancel_event",
                "Cancel an event the person organizes; attendees are told.",
                {"event_id": {"type": "string"}, "comment": {"type": "string"}},
                ("event_id",),
            ),
            tool(
                "find_free_time",
                "Who is busy when, between start and end — to find a time that suits all.",
                {
                    "emails": {"type": "string"},
                    "start": _EVENT["start"],
                    "end": _EVENT["end"],
                    "timezone": _EVENT["timezone"],
                },
                ("emails", "start", "end"),
                read_only=True,
            ),
        ],
        handlers={
            "list_events": _cal_events,
            "create_event": _cal_create,
            "update_event": _cal_update,
            "cancel_event": _cal_cancel,
            "find_free_time": _cal_schedule,
        },
        check=_me,
    ),
    "onedrive": Kind(
        title="OneDrive",
        tools=[
            tool(
                "search_files",
                "Find files by name or contents; no query lists recent files.",
                {"query": {"type": "string"}},
                read_only=True,
            ),
            tool(
                "read_file",
                "A file's text: Word, PowerPoint, Excel and PDFs (through PDF), and text files.",
                {"file_id": {"type": "string"}},
                ("file_id",),
                read_only=True,
            ),
            tool(
                "write_file",
                "Create or replace a text file at a path, like Reports/summary.md.",
                {"path": {"type": "string"}, "text": {"type": "string"}},
                ("path", "text"),
            ),
        ],
        handlers={
            "search_files": _drive_search,
            "read_file": _drive_read,
            "write_file": _drive_write,
        },
        check=_me,
    ),
    "teams": Kind(
        title="Microsoft Teams",
        tools=[
            tool(
                "list_chats",
                "The person's recent chats (one-to-one, group, meeting).",
                read_only=True,
            ),
            tool(
                "read_chat",
                "A chat's latest messages.",
                {"chat_id": {"type": "string"}, "limit": {"type": "integer"}},
                ("chat_id",),
                read_only=True,
            ),
            tool(
                "send_chat",
                "Send a message in a chat, as the person.",
                {"chat_id": {"type": "string"}, "text": {"type": "string"}},
                ("chat_id", "text"),
            ),
            tool(
                "list_channels", "The teams the person is in, and their channels.", read_only=True
            ),
            tool(
                "post_to_channel",
                "Post a message in a team's channel, as the person.",
                {
                    "team_id": {"type": "string"},
                    "channel_id": {"type": "string"},
                    "text": {"type": "string"},
                },
                ("team_id", "channel_id", "text"),
            ),
        ],
        handlers={
            "list_chats": _teams_chats,
            "read_chat": _teams_read_chat,
            "send_chat": _teams_send_chat,
            "list_channels": _teams_teams,
            "post_to_channel": _teams_post,
        },
        check=_me,
    ),
}
