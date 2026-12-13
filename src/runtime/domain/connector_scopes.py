"""The OAuth scopes each native connector asks its vendor for.

Here, below every layer, because both the connectors that use them
(`runtime.gateway.native`) and the catalog that shows them (`runtime.org.marketplace`)
need them, and `runtime.org` may not import `runtime.gateway`.
"""

from __future__ import annotations

GOOGLE_SCOPES: dict[str, tuple[str, ...]] = {
    "gmail": ("https://www.googleapis.com/auth/gmail.modify",),
    "google-calendar": ("https://www.googleapis.com/auth/calendar",),
    "google-drive": (
        "https://www.googleapis.com/auth/drive.readonly",
        "https://www.googleapis.com/auth/drive.file",
    ),
}
"""What each connector asks Google for. `gmail.modify` reads, labels, drafts and sends,
and cannot delete for good; Drive reads everything and writes only files it made."""

MICROSOFT_SCOPES: dict[str, tuple[str, ...]] = {
    "outlook-mail": ("Mail.ReadWrite", "Mail.Send"),
    "outlook-calendar": ("Calendars.ReadWrite",),
    "onedrive": ("Files.ReadWrite",),
    "teams": (
        "Chat.ReadWrite",
        "ChatMessage.Send",
        "Team.ReadBasic.All",
        "Channel.ReadBasic.All",
        "ChannelMessage.Send",
    ),
}
"""What each connector asks for, on top of `offline_access User.Read`. Reading channel
messages needs an admin's consent (`ChannelMessage.Read.All`), so Teams reads chats and
posts to channels; a tenant that consents can add it."""

SLACK_SCOPES: tuple[str, ...] = (
    "channels:read",
    "channels:history",
    "groups:read",
    "groups:history",
    "im:read",
    "im:history",
    "mpim:read",
    "mpim:history",
    "chat:write",
    "search:read",
    "users:read",
)
"""User scopes: the agent acts as the person who connected it, in what they can see."""
