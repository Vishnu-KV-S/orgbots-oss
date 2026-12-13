"""`native://slack`, `native://telegram`, `native://discord`, `native://whatsapp`,
`native://webhook` — where teams talk, and a door to everything else.

- **Slack**, with the person's own token ("Connect with Slack"): read and post in their
  channels and DMs, search what was said.
- **Telegram** and **Discord**, with a bot's token the person made (BotFather, the
  Discord developer portal): the agent posts and reads as that bot.
- **WhatsApp Business** (Meta's Cloud API): send a message or an approved template from
  the business's number. Reading needs Meta's webhooks, which a later version adds.
- **Webhook**: post JSON to an address — Zapier, Make, n8n or a company's own system —
  which reaches thousands of apps without a connector of their own.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
from typing import Any

from runtime.gateway.egress import EgressError, check_url
from runtime.gateway.native import Call, Kind, NativeError, tool
from runtime.settings import get_settings

SLACK = "https://slack.com/api"
TELEGRAM = "https://api.telegram.org"
"""Telegram puts a bot's token in the address, so httpx's request log — which names the
address — is kept below INFO: a token must never reach a log line."""
logging.getLogger("httpx").setLevel(max(logging.getLogger("httpx").level, logging.WARNING))
DISCORD = "https://discord.com/api/v10"
WHATSAPP = "https://graph.facebook.com/v21.0"


# --- Slack ----------------------------------------------------------------------------------


async def _slack(call: Call, method: str, **params: Any) -> dict[str, Any]:
    """Slack answers 200 with `ok: false` for its errors."""
    verb = "POST" if method in ("chat.postMessage", "conversations.open") else "GET"
    sent: dict[str, Any] = {"json": params} if verb == "POST" else {"params": params}
    body: dict[str, Any] = await call.api(
        verb,
        f"{SLACK}/{method}",
        headers={"Content-Type": "application/json; charset=utf-8"} if verb == "POST" else None,
        **sent,
    )
    if not body.get("ok"):
        raise NativeError(f"Slack said: {body.get('error') or body}")
    return body


async def _slack_channels(call: Call) -> Any:
    body = await _slack(
        call,
        "conversations.list",
        types="public_channel,private_channel,im,mpim",
        exclude_archived="true",
        limit=200,
    )
    return [
        {
            "id": c["id"],
            "name": c.get("name") or c.get("user") or "",
            "private": c.get("is_private", False),
        }
        for c in body.get("channels") or []
    ]


async def _slack_read(call: Call) -> Any:
    body = await _slack(
        call,
        "conversations.replies" if call.arg("thread_ts") else "conversations.history",
        channel=call.need("channel"),
        limit=max(1, min(int(call.arg("limit", 20)), 100)),
        **({"ts": call.arg("thread_ts")} if call.arg("thread_ts") else {}),
    )
    return [
        {
            "ts": m.get("ts"),
            "user": m.get("user") or m.get("username") or "",
            "text": m.get("text", ""),
            "replies": m.get("reply_count", 0),
        }
        for m in body.get("messages") or []
    ]


async def _slack_post(call: Call) -> Any:
    params: dict[str, Any] = {"channel": call.need("channel"), "text": call.need("text")}
    if call.arg("thread_ts"):
        params["thread_ts"] = call.arg("thread_ts")
    body = await _slack(call, "chat.postMessage", **params)
    return f"posted (ts {body.get('ts')})"


async def _slack_search(call: Call) -> Any:
    body = await _slack(
        call,
        "search.messages",
        query=call.need("query"),
        count=max(1, min(int(call.arg("limit", 20)), 50)),
    )
    return [
        {
            "channel": (m.get("channel") or {}).get("name"),
            "user": m.get("username"),
            "ts": m.get("ts"),
            "text": m.get("text", ""),
            "link": m.get("permalink"),
        }
        for m in (body.get("messages") or {}).get("matches") or []
    ] or "nothing matches"


async def _slack_users(call: Call) -> Any:
    body = await _slack(call, "users.list", limit=200)
    return [
        {"id": u["id"], "name": u.get("real_name") or u.get("name"), "handle": u.get("name")}
        for u in body.get("members") or []
        if not u.get("deleted") and not u.get("is_bot")
    ]


async def _slack_dm(call: Call) -> Any:
    opened = await _slack(call, "conversations.open", users=call.need("user"))
    channel = (opened.get("channel") or {}).get("id")
    body = await _slack(call, "chat.postMessage", channel=channel, text=call.need("text"))
    return f"sent (ts {body.get('ts')})"


async def _slack_check(call: Call) -> None:
    await _slack(call, "auth.test")


# --- Telegram -------------------------------------------------------------------------------


async def _tg(call: Call, method: str, **params: Any) -> Any:
    token = call.auth.token
    body = await call.api("POST", f"{TELEGRAM}/bot{token}/{method}", json=params, auth_header="")
    if not body.get("ok"):
        raise NativeError(f"Telegram said: {body.get('description') or body}")
    return body.get("result")


async def _tg_updates(call: Call) -> Any:
    updates = await _tg(
        call, "getUpdates", limit=max(1, min(int(call.arg("limit", 30)), 100)), timeout=0
    )
    out = []
    for u in updates or []:
        m = u.get("message") or u.get("channel_post") or {}
        if not m:
            continue
        chat = m.get("chat") or {}
        out.append(
            {
                "chat_id": chat.get("id"),
                "chat": chat.get("title") or chat.get("username") or chat.get("first_name"),
                "from": (m.get("from") or {}).get("username")
                or (m.get("from") or {}).get("first_name"),
                "text": m.get("text") or m.get("caption") or "",
                "at": m.get("date"),
            }
        )
    return out or "no new messages (Telegram keeps a bot's messages for 24 hours)"


async def _tg_send(call: Call) -> Any:
    done = await _tg(call, "sendMessage", chat_id=call.need("chat_id"), text=call.need("text"))
    return f"sent (message {done.get('message_id')})"


async def _tg_check(call: Call) -> None:
    await _tg(call, "getMe")


# --- Discord --------------------------------------------------------------------------------


def _bot(call: Call) -> str:
    return f"Bot {call.auth.token}"


async def _dc_guilds(call: Call) -> Any:
    guilds = await call.api("GET", f"{DISCORD}/users/@me/guilds", auth_header=_bot(call))
    out = []
    for g in guilds or []:
        channels = await call.api(
            "GET", f"{DISCORD}/guilds/{g['id']}/channels", auth_header=_bot(call)
        )
        out.append(
            {
                "server": g.get("name"),
                "channels": [
                    {"channel_id": c["id"], "name": c.get("name")}
                    for c in channels or []
                    if c.get("type") in (0, 5)  # text and announcement channels
                ],
            }
        )
    return out


async def _dc_read(call: Call) -> Any:
    messages = await call.api(
        "GET",
        f"{DISCORD}/channels/{call.need('channel_id')}/messages",
        params={"limit": max(1, min(int(call.arg("limit", 20)), 100))},
        auth_header=_bot(call),
    )
    return [
        {
            "id": m["id"],
            "from": (m.get("author") or {}).get("username"),
            "text": m.get("content", ""),
            "at": m.get("timestamp"),
        }
        for m in messages or []
    ]


async def _dc_send(call: Call) -> Any:
    done = await call.api(
        "POST",
        f"{DISCORD}/channels/{call.need('channel_id')}/messages",
        json={"content": str(call.need("text"))[:2000]},
        auth_header=_bot(call),
    )
    return f"sent (message {done.get('id')})"


async def _dc_check(call: Call) -> None:
    await call.api("GET", f"{DISCORD}/users/@me", auth_header=_bot(call))


# --- WhatsApp Business -----------------------------------------------------------------------


def _wa(call: Call) -> tuple[str, str]:
    fields = call.login()
    token, number = str(fields.get("token") or ""), str(fields.get("phone_number_id") or "")
    if not token or not number:
        raise NativeError("WhatsApp needs the access token and the phone number id from Meta")
    return token, number


async def _wa_send(call: Call) -> Any:
    token, number = _wa(call)
    to = "".join(ch for ch in str(call.need("to")) if ch.isdigit())
    if call.arg("template"):
        message: dict[str, Any] = {
            "type": "template",
            "template": {
                "name": call.arg("template"),
                "language": {"code": call.arg("language", "en")},
            },
        }
    else:
        message = {"type": "text", "text": {"body": str(call.need("text"))}}
    done = await call.api(
        "POST",
        f"{WHATSAPP}/{number}/messages",
        json={"messaging_product": "whatsapp", "to": to, **message},
        auth_header=f"Bearer {token}",
    )
    return f"sent (id {(done.get('messages') or [{}])[0].get('id')})"


async def _wa_check(call: Call) -> None:
    token, number = _wa(call)
    await call.api("GET", f"{WHATSAPP}/{number}", auth_header=f"Bearer {token}")


# --- webhook --------------------------------------------------------------------------------


def _hook(call: Call) -> tuple[str, str]:
    fields = call.login()
    url, secret = str(fields.get("url") or ""), str(fields.get("secret") or "")
    if not url.startswith("https://") and not get_settings().egress_allow_private:
        raise NativeError("the webhook's address must start with https://")
    try:
        check_url(url)
    except EgressError as exc:
        raise NativeError(str(exc)) from exc
    return url, secret


async def _hook_send(call: Call) -> Any:
    url, secret = _hook(call)
    payload = call.arg("data", {})
    if not isinstance(payload, dict | list):
        payload = {"text": str(payload)}
    body = json.dumps(
        {"event": call.arg("event", "orgbots"), "data": payload}, ensure_ascii=False
    ).encode()
    headers = {"Content-Type": "application/json"}
    if secret:
        # Signed like GitHub's and Stripe's: the receiver checks the body came from here.
        headers["X-Orgbots-Signature"] = (
            "sha256=" + hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()
        )
    answer = await call.api("POST", url, content=body, headers=headers, auth_header="")
    if isinstance(answer, bytes):
        answer = answer.decode("utf-8", errors="replace")[:4_000]
    return {"delivered": True, "answer": answer}


async def _hook_check(call: Call) -> None:
    _hook(call)


KINDS = {
    "slack": Kind(
        title="Slack",
        tools=[
            tool("list_channels", "The channels and DMs the person is in.", read_only=True),
            tool(
                "read_channel",
                "A channel's latest messages, or a thread's (thread_ts).",
                {
                    "channel": {
                        "type": "string",
                        "description": "A channel id from list_channels.",
                    },
                    "thread_ts": {"type": "string"},
                    "limit": {"type": "integer"},
                },
                ("channel",),
                read_only=True,
            ),
            tool(
                "post_message",
                "Post in a channel as the person, or reply in a thread (thread_ts).",
                {
                    "channel": {"type": "string"},
                    "text": {"type": "string"},
                    "thread_ts": {"type": "string"},
                },
                ("channel", "text"),
            ),
            tool(
                "search_messages",
                "Search what was said (Slack's search syntax).",
                {"query": {"type": "string"}, "limit": {"type": "integer"}},
                ("query",),
                read_only=True,
            ),
            tool("list_people", "The workspace's people, with their ids.", read_only=True),
            tool(
                "send_dm",
                "Send someone a direct message.",
                {
                    "user": {"type": "string", "description": "A user id."},
                    "text": {"type": "string"},
                },
                ("user", "text"),
            ),
        ],
        handlers={
            "list_channels": _slack_channels,
            "read_channel": _slack_read,
            "post_message": _slack_post,
            "search_messages": _slack_search,
            "list_people": _slack_users,
            "send_dm": _slack_dm,
        },
        check=_slack_check,
    ),
    "telegram": Kind(
        title="Telegram",
        tools=[
            tool(
                "read_messages",
                "Messages people sent the bot, and posts in its groups (last 24 hours).",
                {"limit": {"type": "integer"}},
                read_only=True,
            ),
            tool(
                "send_message",
                "Send a message as the bot (chat_id from read_messages).",
                {"chat_id": {"type": "string"}, "text": {"type": "string"}},
                ("chat_id", "text"),
            ),
        ],
        handlers={"read_messages": _tg_updates, "send_message": _tg_send},
        check=_tg_check,
    ),
    "discord": Kind(
        title="Discord",
        tools=[
            tool(
                "list_channels",
                "The servers the bot is in, and their text channels.",
                read_only=True,
            ),
            tool(
                "read_channel",
                "A channel's latest messages.",
                {"channel_id": {"type": "string"}, "limit": {"type": "integer"}},
                ("channel_id",),
                read_only=True,
            ),
            tool(
                "send_message",
                "Post in a channel as the bot.",
                {"channel_id": {"type": "string"}, "text": {"type": "string"}},
                ("channel_id", "text"),
            ),
        ],
        handlers={"list_channels": _dc_guilds, "read_channel": _dc_read, "send_message": _dc_send},
        check=_dc_check,
    ),
    "whatsapp": Kind(
        title="WhatsApp Business",
        tools=[
            tool(
                "send_message",
                "Send a WhatsApp message from the business number: text (only within 24 hours of "
                "the customer's last message) or an approved template.",
                {
                    "to": {
                        "type": "string",
                        "description": "The number with country code, e.g. 919876543210",
                    },
                    "text": {"type": "string"},
                    "template": {"type": "string", "description": "An approved template's name."},
                    "language": {
                        "type": "string",
                        "description": "The template's language code (default en).",
                    },
                },
                ("to",),
            ),
        ],
        handlers={"send_message": _wa_send},
        check=_wa_check,
    ),
    "webhook": Kind(
        title="Webhook",
        tools=[
            tool(
                "send",
                "Post JSON to the connected address (a Zapier, Make or n8n trigger, or a company's "
                "own system): event = a name for what happened, data = the details.",
                {"event": {"type": "string"}, "data": {"type": "object"}},
                ("data",),
            ),
        ],
        handlers={"send": _hook_send},
        check=_hook_check,
    ),
}
