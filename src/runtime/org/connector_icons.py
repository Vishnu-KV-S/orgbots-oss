"""How an app looks in a list: its brand mark on its colour, or its initial.

The apps' screens (web and phone) draw `icon()` as a rounded tile of `color` with the
white `mark` (one SVG path on a 24x24 canvas, `org.brand_marks`) or, with no mark, the
`letter`. A connector added by address gets a mark when its name matches one.
"""

from __future__ import annotations

import hashlib
import re
from typing import Any

from runtime.org.brand_marks import MARKS

_ALIASES = {
    "cloudflare-docs": "cloudflare",
    "google-calendar": "googlecalendar",
    "google-drive": "googledrive",
    "jira-confluence": "atlassian",
}

FALLBACK: dict[str, tuple[str, str]] = {
    "mail": ("#4F6B8A", "@"),
    "outlook-mail": ("#0078D4", "O"),
    "outlook-calendar": ("#0078D4", "O"),
    "onedrive": ("#0364B8", "O"),
    "teams": ("#5059C9", "T"),
    "microsoft-learn": ("#0078D4", "M"),
    "slack": ("#4A154B", "S"),
    "webhook": ("#3F4A5A", "W"),
    "deepwiki": ("#2563EB", "D"),
    "context7": ("#0F766E", "C"),
    "exa": ("#1F40ED", "E"),
}
"""The colour and initial of an app with no mark in the set."""

_TILE = ("#2F6FDB", "#7C3AED", "#0E9F6E", "#D97706", "#DB2777", "#0891B2", "#4B5563")


def icon(key: str | None, title: str) -> dict[str, Any]:
    slug = _ALIASES.get(key or "", re.sub(r"[^a-z0-9]", "", (key or title).lower()))
    if slug in MARKS:
        color, mark = MARKS[slug]
        return {"mark": mark, "color": color, "letter": title[:1].upper()}
    if key in FALLBACK:
        color, letter = FALLBACK[key]
        return {"mark": None, "color": color, "letter": letter}
    # Anything else: its initial, on a colour of its own that does not change.
    pick = int(hashlib.sha256((key or title).encode()).hexdigest(), 16) % len(_TILE)
    return {"mark": None, "color": _TILE[pick], "letter": (title.strip()[:1] or "?").upper()}
