"""Sheets: spreadsheets a project or a person's main space keeps. See migration 070.

A sheet is read and changed whole — its tabs are one JSON value — under a row lock
(`for_update`), so two edits at once are applied one after the other to the sheet as it
then is, and neither is lost."""

from __future__ import annotations

import json
import uuid
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from runtime.domain.ids import OrganizationId

_SHEET = (
    "id, organization_id, project_id, owner_member_id, name, tabs, version, created_by, "
    "updated_by, created_at, updated_at"
)
_BRIEF = _SHEET.replace(
    "tabs,",
    "COALESCE((SELECT jsonb_agg(jsonb_build_object('name', t->'name')) "
    "FROM jsonb_array_elements(tabs) t), '[]'::jsonb) AS tabs,",
)
"""A sheet without its cells: each tab's name only. What a listing needs, at the cost of
a listing rather than of every sheet's every cell."""
_SPACE = (
    "organization_id = :org AND deleted_at IS NULL AND "
    "project_id IS NOT DISTINCT FROM CAST(:project AS uuid) AND "
    "(CAST(:project AS uuid) IS NOT NULL OR "
    "owner_member_id IS NOT DISTINCT FROM CAST(:owner AS uuid))"
)
"""One space: a project's sheets, or — no project — one person's main ones."""


@dataclass(frozen=True, slots=True)
class SheetRow:
    id: uuid.UUID
    organization_id: OrganizationId
    project_id: uuid.UUID | None
    owner_member_id: uuid.UUID | None
    name: str
    tabs: list[dict[str, Any]]
    version: int
    created_by: str
    updated_by: str
    created_at: datetime
    updated_at: datetime


def _sheet(r: Any) -> SheetRow:
    return SheetRow(
        id=r.id,
        organization_id=OrganizationId(r.organization_id),
        project_id=r.project_id,
        owner_member_id=r.owner_member_id,
        name=r.name,
        tabs=list(r.tabs or []),
        version=int(r.version),
        created_by=r.created_by,
        updated_by=r.updated_by,
        created_at=r.created_at,
        updated_at=r.updated_at,
    )


def _space(
    organization_id: OrganizationId, project_id: uuid.UUID | None, owner: uuid.UUID | None
) -> dict[str, Any]:
    return {"org": organization_id, "project": project_id, "owner": owner}


class SheetRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    async def create(
        self,
        sheet_id: uuid.UUID,
        organization_id: OrganizationId,
        *,
        project_id: uuid.UUID | None,
        owner_member_id: uuid.UUID | None,
        name: str,
        tabs: list[dict[str, Any]],
        created_by: str,
    ) -> None:
        await self._s.execute(
            text(
                "INSERT INTO bot_sheets (id, organization_id, project_id, owner_member_id, name,"
                " tabs, created_by, updated_by) VALUES (:id, :org, :project, :owner, :name,"
                " CAST(:tabs AS jsonb), :by, :by) ON CONFLICT (id) DO NOTHING"
            ),
            {
                "id": sheet_id,
                "org": organization_id,
                "project": project_id,
                "owner": owner_member_id,
                "name": name,
                "tabs": json.dumps(tabs),
                "by": created_by,
            },
        )

    async def get(self, sheet_id: uuid.UUID, *, for_update: bool = False) -> SheetRow | None:
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_SHEET} FROM bot_sheets WHERE id = :id AND deleted_at IS NULL"
                    + (" FOR UPDATE" if for_update else "")
                ),
                {"id": sheet_id},
            )
        ).first()
        return _sheet(row) if row else None

    async def in_space(
        self,
        organization_id: OrganizationId,
        project_id: uuid.UUID | None,
        owner_member_id: uuid.UUID | None,
    ) -> list[SheetRow]:
        """A space's sheets, the most recently changed first — tab names only, no cells."""
        rows = (
            await self._s.execute(
                text(f"SELECT {_BRIEF} FROM bot_sheets WHERE {_SPACE} ORDER BY updated_at DESC"),
                _space(organization_id, project_id, owner_member_id),
            )
        ).all()
        return [_sheet(r) for r in rows]

    async def named(
        self,
        organization_id: OrganizationId,
        project_id: uuid.UUID | None,
        owner_member_id: uuid.UUID | None,
        name: str,
        *,
        for_update: bool = False,
    ) -> SheetRow | None:
        """A sheet by its name in a space, without regard to case — how agents name one."""
        row = (
            await self._s.execute(
                text(
                    f"SELECT {_SHEET} FROM bot_sheets WHERE {_SPACE} AND lower(name) = lower(:name)"
                    " ORDER BY updated_at DESC LIMIT 1" + (" FOR UPDATE" if for_update else "")
                ),
                {**_space(organization_id, project_id, owner_member_id), "name": name.strip()},
            )
        ).first()
        return _sheet(row) if row else None

    async def save(
        self, sheet_id: uuid.UUID, *, tabs: list[dict[str, Any]], updated_by: str
    ) -> int:
        """Store the sheet's new tabs; returns its new version."""
        row = (
            await self._s.execute(
                text(
                    "UPDATE bot_sheets SET tabs = CAST(:tabs AS jsonb), version = version + 1,"
                    " updated_by = :by, updated_at = now() WHERE id = :id RETURNING version"
                ),
                {"id": sheet_id, "tabs": json.dumps(tabs), "by": updated_by},
            )
        ).first()
        return int(row.version) if row else 0

    async def rename(self, sheet_id: uuid.UUID, name: str, updated_by: str) -> None:
        await self._s.execute(
            text(
                "UPDATE bot_sheets SET name = :name, version = version + 1, updated_by = :by,"
                " updated_at = now() WHERE id = :id"
            ),
            {"id": sheet_id, "name": name, "by": updated_by},
        )

    async def delete(self, sheet_id: uuid.UUID) -> None:
        await self._s.execute(
            text("UPDATE bot_sheets SET deleted_at = now() WHERE id = :id"), {"id": sheet_id}
        )
