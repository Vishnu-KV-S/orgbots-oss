"""Each organization's template gallery. See migration 060."""

from __future__ import annotations

import datetime as dt
import json
import uuid
from dataclasses import dataclass
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

_COLUMNS = """
    id, organization_id, key, category, blurb, mood, featured, position, template, helpers,
    built_in, status, source_bot_id, published_by_member_id, published_by_name,
    reviewed_by_name, reviewed_at, created_at, updated_at
"""

EDITABLE = frozenset(
    {"category", "blurb", "mood", "featured", "position", "template", "helpers", "status"}
)


@dataclass(frozen=True, slots=True)
class GalleryRow:
    id: uuid.UUID
    organization_id: uuid.UUID
    key: str
    category: str
    blurb: str
    mood: str
    featured: bool
    position: int
    template: dict[str, Any]
    helpers: list[dict[str, Any]]
    built_in: bool
    status: str
    source_bot_id: uuid.UUID | None
    published_by_member_id: uuid.UUID | None
    published_by_name: str
    reviewed_by_name: str
    reviewed_at: dt.datetime | None
    created_at: dt.datetime
    updated_at: dt.datetime


def _row(r: Any) -> GalleryRow:
    return GalleryRow(
        id=r.id,
        organization_id=r.organization_id,
        key=r.key,
        category=r.category,
        blurb=r.blurb,
        mood=r.mood,
        featured=r.featured,
        position=r.position,
        template=dict(r.template or {}),
        helpers=list(r.helpers or []),
        built_in=r.built_in,
        status=r.status,
        source_bot_id=r.source_bot_id,
        published_by_member_id=r.published_by_member_id,
        published_by_name=r.published_by_name,
        reviewed_by_name=r.reviewed_by_name,
        reviewed_at=r.reviewed_at,
        created_at=r.created_at,
        updated_at=r.updated_at,
    )


class GalleryRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    async def for_organization(self, organization_id: uuid.UUID) -> list[GalleryRow]:
        """Every live entry, in gallery order: built-in ones as the code orders them,
        then published ones, newest first."""
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_COLUMNS} FROM gallery_templates WHERE organization_id = :org "
                    "AND deleted_at IS NULL ORDER BY position, created_at DESC"
                ),
                {"org": organization_id},
            )
        ).all()
        return [_row(r) for r in rows]

    async def get(self, entry_id: uuid.UUID) -> GalleryRow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_COLUMNS} FROM gallery_templates WHERE id = :id "
                    "AND deleted_at IS NULL"
                ),
                {"id": entry_id},
            )
        ).first()
        return None if row is None else _row(row)

    async def by_key(self, organization_id: uuid.UUID, key: str) -> GalleryRow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_COLUMNS} FROM gallery_templates WHERE organization_id = :org "
                    "AND key = :key AND deleted_at IS NULL"
                ),
                {"org": organization_id, "key": key},
            )
        ).first()
        return None if row is None else _row(row)

    async def create(
        self,
        entry_id: uuid.UUID,
        organization_id: uuid.UUID,
        *,
        key: str,
        category: str,
        blurb: str,
        mood: str,
        template: dict[str, Any],
        helpers: list[dict[str, Any]],
        status: str,
        built_in: bool = False,
        featured: bool = False,
        position: int = 1000,
        source_bot_id: uuid.UUID | None = None,
        published_by_member_id: uuid.UUID | None = None,
        published_by_name: str = "",
        reviewed_by_name: str = "",
    ) -> None:
        await self._s.execute(
            text(
                """
                INSERT INTO gallery_templates (
                    id, organization_id, key, category, blurb, mood, featured, position,
                    template, helpers, built_in, status, source_bot_id,
                    published_by_member_id, published_by_name, reviewed_by_name, reviewed_at
                ) VALUES (
                    :id, :org, :key, :category, :blurb, :mood, :featured, :position,
                    CAST(:template AS jsonb), CAST(:helpers AS jsonb), :built_in, :status,
                    :bot, :member, :by, :reviewer,
                    CASE WHEN :reviewer = '' THEN NULL ELSE now() END
                )
                """
            ),
            {
                "id": entry_id,
                "org": organization_id,
                "key": key,
                "category": category,
                "blurb": blurb,
                "mood": mood,
                "featured": featured,
                "position": position,
                "template": json.dumps(template),
                "helpers": json.dumps(helpers),
                "built_in": built_in,
                "status": status,
                "bot": source_bot_id,
                "member": published_by_member_id,
                "by": published_by_name,
                "reviewer": reviewed_by_name,
            },
        )

    async def update(self, entry_id: uuid.UUID, fields: dict[str, Any]) -> None:
        unknown = set(fields) - EDITABLE
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return
        jsonb = {"template", "helpers"}
        assignments = ", ".join(
            f"{name} = CAST(:{name} AS jsonb)" if name in jsonb else f"{name} = :{name}"
            for name in sorted(fields)
        )
        params = {k: json.dumps(v) if k in jsonb else v for k, v in fields.items()}
        await self._s.execute(
            text(f"UPDATE gallery_templates SET {assignments}, updated_at = now() WHERE id = :id"),
            {**params, "id": entry_id},
        )

    async def review(self, entry_id: uuid.UUID, status: str, reviewer: str) -> None:
        await self._s.execute(
            text(
                "UPDATE gallery_templates SET status = :status, reviewed_by_name = :by, "
                "reviewed_at = now(), updated_at = now() WHERE id = :id"
            ),
            {"id": entry_id, "status": status, "by": reviewer},
        )

    async def soft_delete(self, entry_id: uuid.UUID) -> None:
        await self._s.execute(
            text("UPDATE gallery_templates SET deleted_at = now() WHERE id = :id"),
            {"id": entry_id},
        )
