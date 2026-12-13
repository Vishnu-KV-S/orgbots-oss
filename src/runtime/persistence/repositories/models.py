"""The model catalog: the models an organization's admins offer its bots.

See migration 064. Which model a bot runs on lives on the bot (`bots.model_id`,
`bots.effort`); what that means to the runtime is `org.bots.chosen_profiles`."""

from __future__ import annotations

import uuid
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from runtime.domain.ids import OrganizationId

_MODEL = (
    "id, organization_id, name, description, provider, model, efforts, default_effort, "
    "is_default, enabled, thinking, input_cents_per_mtok, output_cents_per_mtok, position, "
    "created_at, updated_at"
)

EDITABLE = frozenset(
    {
        "name",
        "description",
        "provider",
        "model",
        "efforts",
        "default_effort",
        "is_default",
        "enabled",
        "thinking",
        "input_cents_per_mtok",
        "output_cents_per_mtok",
        "position",
    }
)


@dataclass(frozen=True, slots=True)
class CatalogModel:
    id: uuid.UUID
    organization_id: OrganizationId
    name: str
    description: str
    provider: str
    model: str
    efforts: tuple[str, ...]
    """The efforts a person may run it at, in the order they are offered."""
    default_effort: str
    is_default: bool
    enabled: bool
    thinking: bool
    """Thinking on for its usual steps too, not only a stuck one's."""
    input_cents_per_mtok: int
    output_cents_per_mtok: int
    position: int
    created_at: datetime
    updated_at: datetime


def _model(r: Any) -> CatalogModel:
    return CatalogModel(
        id=r.id,
        organization_id=OrganizationId(r.organization_id),
        name=r.name,
        description=r.description,
        provider=r.provider,
        model=r.model,
        efforts=tuple(r.efforts),
        default_effort=r.default_effort,
        is_default=bool(r.is_default),
        enabled=bool(r.enabled),
        thinking=bool(r.thinking),
        input_cents_per_mtok=int(r.input_cents_per_mtok),
        output_cents_per_mtok=int(r.output_cents_per_mtok),
        position=int(r.position),
        created_at=r.created_at,
        updated_at=r.updated_at,
    )


class ModelCatalogRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    async def create(
        self,
        model_id: uuid.UUID,
        organization_id: OrganizationId,
        fields: dict[str, Any],
    ) -> None:
        """A new model, last on the list unless `fields` places it."""
        unknown = set(fields) - EDITABLE
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        values = {**fields}
        if "position" not in values:
            values["position"] = (
                await self._s.execute(
                    text(
                        "SELECT COALESCE(MAX(position) + 1, 0) FROM model_catalog "
                        "WHERE organization_id = :org"
                    ),
                    {"org": organization_id},
                )
            ).scalar_one()
        names = sorted(values)
        await self._s.execute(
            text(
                f"INSERT INTO model_catalog (id, organization_id, {', '.join(names)}) "
                f"VALUES (:id, :org, {', '.join(':' + n for n in names)})"
            ),
            {**values, "id": model_id, "org": organization_id},
        )
        if values.get("is_default"):
            await self._only_default(organization_id, model_id)

    async def get(self, model_id: uuid.UUID) -> CatalogModel | None:
        row = (
            await self._s.execute(
                text(f"SELECT {_MODEL} FROM model_catalog WHERE id = :id"), {"id": model_id}
            )
        ).first()
        return _model(row) if row else None

    async def list_for(
        self, organization_id: OrganizationId, *, enabled_only: bool = True
    ) -> list[CatalogModel]:
        rows = (
            await self._s.execute(
                text(
                    f"SELECT {_MODEL} FROM model_catalog WHERE organization_id = :org "
                    "AND (enabled OR NOT :enabled_only) ORDER BY position, created_at"
                ),
                {"org": organization_id, "enabled_only": enabled_only},
            )
        ).all()
        return [_model(r) for r in rows]

    async def any_for(self, organization_id: OrganizationId) -> bool:
        """Whether the organization has a catalog at all, enabled or not. Holds the
        organization's catalog lock to the end of the transaction, so two first reads
        cannot both seed it."""
        await self._s.execute(
            text("SELECT pg_advisory_xact_lock(hashtextextended('model_catalog:' || :org, 0))"),
            {"org": str(organization_id)},
        )
        return bool(
            (
                await self._s.execute(
                    text("SELECT 1 FROM model_catalog WHERE organization_id = :org LIMIT 1"),
                    {"org": organization_id},
                )
            ).first()
        )

    async def update(self, model_id: uuid.UUID, fields: dict[str, Any]) -> None:
        unknown = set(fields) - EDITABLE
        if unknown:
            raise ValueError(f"not editable: {sorted(unknown)}")
        if not fields:
            return
        sets = ", ".join(f"{name} = :{name}" for name in sorted(fields))
        row = (
            await self._s.execute(
                text(
                    f"UPDATE model_catalog SET {sets}, updated_at = now() WHERE id = :id "
                    "RETURNING organization_id"
                ),
                {**fields, "id": model_id},
            )
        ).first()
        if row is None:
            return
        org = OrganizationId(row.organization_id)
        if fields.get("is_default"):
            await self._only_default(org, model_id)
        if "position" in fields:
            await self._move(org, model_id, int(fields["position"]))

    async def delete(self, model_id: uuid.UUID) -> None:
        """Gone from the list; the bots that ran on it choose for themselves again."""
        await self._s.execute(
            text("UPDATE bots SET model_id = NULL, effort = NULL WHERE model_id = :id"),
            {"id": model_id},
        )
        await self._s.execute(text("DELETE FROM model_catalog WHERE id = :id"), {"id": model_id})

    async def _move(self, organization_id: OrganizationId, model_id: uuid.UUID, to: int) -> None:
        """Put a model at `to` on its organization's list and close the others up around
        it, so positions stay 0, 1, 2… however they are set."""
        rows = (
            await self._s.execute(
                text(
                    "SELECT id FROM model_catalog WHERE organization_id = :org AND id <> :id "
                    "ORDER BY position, created_at"
                ),
                {"org": organization_id, "id": model_id},
            )
        ).all()
        order = [r.id for r in rows]
        order.insert(min(to, len(order)), model_id)
        for position, each in enumerate(order):
            await self._s.execute(
                text("UPDATE model_catalog SET position = :position WHERE id = :id"),
                {"position": position, "id": each},
            )

    async def _only_default(self, organization_id: OrganizationId, model_id: uuid.UUID) -> None:
        await self._s.execute(
            text(
                "UPDATE model_catalog SET is_default = false "
                "WHERE organization_id = :org AND id <> :id AND is_default"
            ),
            {"org": organization_id, "id": model_id},
        )
