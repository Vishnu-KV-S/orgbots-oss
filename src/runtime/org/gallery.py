"""Each organization's template gallery, in the database (migration 060).

The runtime's own templates (`org.catalogue`) are the gallery's first entries: copied in
for every organization (`ensure_built_ins`, on the organization's first request after
each start) and refreshed from the code, so an update reaches them. An admin may hide
one; nobody can rewrite it.

**Anyone can publish a bot to the gallery; an owner or admin approves it.** Publishing
is a snapshot of the bot's setup — the same export a template file is
(`TemplateService.export`), its helpers too for a team — so it carries nothing the bot
learned or was given. A member's publish waits as `pending`, seen by its publisher and
the admins; an admin's is published at once. Hiding takes one out of the gallery
without losing it; removing deletes it (a built-in one can only be hidden).

What a published template brings is decided by the one import every template goes
through, with one difference from a file: its skills arrive **ready**, because an
admin has read it (or it ships in the repository). A pending one cannot be used.
"""

from __future__ import annotations

import re
import uuid
from dataclasses import dataclass
from typing import Any

from runtime.domain.templates import BotTemplate, TemplateError
from runtime.org.catalogue import CATALOGUE, CATEGORIES, CatalogueEntry, level_of_category
from runtime.org.templates import TemplateService, preview
from runtime.persistence.repositories.bots import BotRow
from runtime.persistence.repositories.gallery import GalleryRow
from runtime.persistence.uow import UnitOfWorkFactory

MOODS = frozenset(
    {
        "idle",
        "thinking",
        "browsing",
        "clicking",
        "typing",
        "speaking",
        "waiting",
        "happy",
        "creating",
        "delegating",
    }
)
BLURB_CHARS = 120


class GalleryError(ValueError):
    """A publish or review that cannot be done as asked. Shown to whoever asked."""


@dataclass(frozen=True, slots=True)
class Viewer:
    """Who is looking: an admin sees every entry; anyone else sees what is published
    and their own that wait for review. Without members, the one person is an admin."""

    member_id: uuid.UUID | None = None
    name: str = ""
    admin: bool = True


def templates_of(row: GalleryRow) -> tuple[BotTemplate, tuple[BotTemplate, ...]]:
    return (
        BotTemplate.model_validate(row.template),
        tuple(BotTemplate.model_validate(h) for h in row.helpers),
    )


def card(row: GalleryRow) -> dict[str, Any]:
    """What a gallery card needs — the kit is counted, not sent."""
    t = row.template
    helpers = row.helpers
    return {
        "id": str(row.id),
        "key": row.key,
        "category": row.category,
        "level": level_of_category(row.category),
        "blurb": row.blurb,
        "mood": row.mood,
        "featured": row.featured,
        "built_in": row.built_in,
        "status": row.status,
        "published_by_name": row.published_by_name,
        "name": t.get("name", ""),
        "label": t.get("label", ""),
        "description": t.get("description", ""),
        "avatar": t.get("avatar", ""),
        "appearance": t.get("appearance"),
        "kit": {
            "skills": len(t.get("skills") or []),
            "routines": len(t.get("routines") or []),
            "rules": len(t.get("rules") or []),
            "apps": len(t.get("apps") or []),
        },
        "team": [
            {
                "name": h.get("name", ""),
                "label": h.get("label", ""),
                "appearance": h.get("appearance"),
            }
            for h in helpers
        ],
    }


def _built_in_fields(entry: CatalogueEntry, position: int) -> dict[str, Any]:
    return {
        "category": entry.category,
        "blurb": entry.blurb,
        "mood": entry.mood,
        "featured": entry.featured,
        "position": position,
        "template": entry.template.model_dump(mode="json"),
        "helpers": [h.model_dump(mode="json") for h in entry.helpers],
    }


def _key_from(name: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:48].strip("-") or "agent"


class GalleryService:
    def __init__(self, uow_factory: UnitOfWorkFactory) -> None:
        self._uow = uow_factory

    async def ensure_built_ins(self, organization_id: uuid.UUID) -> None:
        """The runtime's own templates, as this version of the code has them. New ones
        are added, changed ones rewritten — keeping whether an admin hid them — and ones
        the code no longer ships are removed."""
        async with self._uow.transaction() as uow:
            rows = await uow.gallery.for_organization(organization_id)
            built = {r.key: r for r in rows if r.built_in}
            taken = {r.key for r in rows if not r.built_in}
            shipped = set()
            for position, entry in enumerate(CATALOGUE):
                shipped.add(entry.key)
                fields = _built_in_fields(entry, position)
                row = built.get(entry.key)
                if row is None:
                    if entry.key in taken:
                        continue  # someone published under that key first: theirs stays
                    await uow.gallery.create(
                        uuid.uuid4(),
                        organization_id,
                        key=entry.key,
                        status="published",
                        built_in=True,
                        published_by_name="Orgbots",
                        **fields,
                    )
                    continue
                changed = {k: v for k, v in fields.items() if getattr(row, k) != v}
                if changed:
                    await uow.gallery.update(row.id, changed)
            for key, row in built.items():
                if key not in shipped:
                    await uow.gallery.soft_delete(row.id)

    async def visible(self, organization_id: uuid.UUID, viewer: Viewer) -> list[GalleryRow]:
        async with self._uow() as uow:
            rows = await uow.gallery.for_organization(organization_id)
        if viewer.admin:
            return rows
        return [
            r
            for r in rows
            if r.status == "published"
            or (r.status == "pending" and r.published_by_member_id == viewer.member_id)
        ]

    async def entry(self, organization_id: uuid.UUID, key: str) -> GalleryRow | None:
        async with self._uow() as uow:
            return await uow.gallery.by_key(organization_id, key)

    async def publish(
        self,
        bot: BotRow,
        viewer: Viewer,
        *,
        category: str,
        blurb: str = "",
        mood: str = "idle",
    ) -> GalleryRow:
        """The bot as it is now, as a gallery template — with its helpers, for a team."""
        if category not in {c for c, _ in CATEGORIES}:
            raise GalleryError(f"{category!r} is not one of the gallery's shelves")
        if mood not in MOODS:
            mood = "idle"
        # A template's level is its shelf's, and a bot is published at its own: a main
        # agent's kit made into a project agent would be told it sees everything.
        level = "main" if bot.kind == "main" else "project"
        if level_of_category(category) != level:
            raise GalleryError(
                f"{bot.name} is a {level}-level agent; publish it to a {level}-level shelf"
            )
        if bot.parent_bot_id is not None:
            raise GalleryError(f"{bot.name} is a helper; publish the agent that leads its team")
        templates = TemplateService(self._uow)
        made = await templates.export(bot)
        async with self._uow() as uow:
            children = await uow.bots.children(bot.id)
        helpers = [await templates.export(child) for child in children]
        try:
            preview(made)
            for helper in helpers:
                preview(helper)
        except TemplateError as exc:
            raise GalleryError(f"{bot.name} cannot be a template yet: {exc}") from exc
        if helpers and level == "project" and category != "teams":
            category = "teams"
        entry_id = uuid.uuid4()
        async with self._uow.transaction() as uow:
            existing = {r.key for r in await uow.gallery.for_organization(bot.organization_id)}
            base = _key_from(bot.name)
            key, n = base, 2
            while key in existing or key in {e.key for e in CATALOGUE}:
                key, n = f"{base}-{n}", n + 1
            await uow.gallery.create(
                entry_id,
                bot.organization_id,
                key=key,
                category=category,
                blurb=" ".join(blurb.split())[:BLURB_CHARS] or made.description[:BLURB_CHARS],
                mood=mood,
                template=made.model_dump(mode="json"),
                helpers=[h.model_dump(mode="json") for h in helpers],
                status="published" if viewer.admin else "pending",
                source_bot_id=bot.id,
                published_by_member_id=viewer.member_id,
                published_by_name=viewer.name,
                reviewed_by_name=viewer.name if viewer.admin else "",
            )
            row = await uow.gallery.get(entry_id)
        assert row is not None
        return row

    async def review(self, row: GalleryRow, status: str, viewer: Viewer) -> GalleryRow:
        """Approve (`published`), hide or show one. Admins only."""
        if not viewer.admin:
            raise PermissionError("only owners and admins review the gallery")
        if status not in ("published", "hidden"):
            raise GalleryError("a template is published or hidden")
        async with self._uow.transaction() as uow:
            await uow.gallery.review(row.id, status, viewer.name or "an admin")
            updated = await uow.gallery.get(row.id)
        assert updated is not None
        return updated

    async def remove(self, row: GalleryRow, viewer: Viewer) -> None:
        """An admin removes any published template; a publisher withdraws their own
        while it waits. A built-in one can only be hidden."""
        if row.built_in:
            raise GalleryError("a built-in template can be hidden, not removed")
        mine = row.status == "pending" and row.published_by_member_id == viewer.member_id
        if not (viewer.admin or mine):
            raise PermissionError("only owners and admins remove gallery templates")
        async with self._uow.transaction() as uow:
            await uow.gallery.soft_delete(row.id)
