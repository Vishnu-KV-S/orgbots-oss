"""`/v1/models` — the models an organization's admins offer its bots, and which a person
picks from for each bot (`PATCH /v1/bots/{id}` with `model_id` and `effort`).

Every member reads the enabled list; only admins see the rest of it and change it. An
organization starts with the two models every bot ran on before there was a catalog
(`org.bots.CATALOG_SEED`), made the first time anyone asks. A model names a provider
the gateway registers (`org.bots.PROVIDER_EFFORTS`) and the efforts that provider
reads: a model a person may pick must be one a call can actually reach.

A pick is frozen into its bot's actor (`org.bots.chosen_profiles`), so editing a model
republishes the bots running on it, and deleting one puts them back to choosing for
themselves.
"""

from __future__ import annotations

import uuid
from typing import Any, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Request, Response, status
from pydantic import BaseModel, Field

from runtime.api.bots import _manager, _organization, _uow, audit
from runtime.api.identity import current_member, require_admin
from runtime.org.bots import CATALOG_SEED, PROVIDER_EFFORTS
from runtime.persistence.repositories.models import CatalogModel

router = APIRouter(prefix="/v1/models", tags=["models"])

Effort = Literal["low", "medium", "high", "max"]


class ModelBody(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    description: str = Field(default="", max_length=300)
    provider: str = Field(min_length=1, max_length=40)
    model: str = Field(min_length=1, max_length=120)
    efforts: list[Effort] | None = None
    """The provider's own, in its order, when left out."""
    default_effort: Effort | None = None
    is_default: bool = False
    enabled: bool = True
    thinking: bool = False
    input_cents_per_mtok: int = Field(default=0, ge=0)
    output_cents_per_mtok: int = Field(default=0, ge=0)


class ModelPatch(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=80)
    description: str | None = Field(default=None, max_length=300)
    provider: str | None = Field(default=None, min_length=1, max_length=40)
    model: str | None = Field(default=None, min_length=1, max_length=120)
    efforts: list[Effort] | None = None
    default_effort: Effort | None = None
    is_default: bool | None = None
    enabled: bool | None = None
    thinking: bool | None = None
    input_cents_per_mtok: int | None = Field(default=None, ge=0)
    output_cents_per_mtok: int | None = Field(default=None, ge=0)
    position: int | None = Field(default=None, ge=0)


def _view(m: CatalogModel, *, manage: bool = False) -> dict[str, Any]:
    out: dict[str, Any] = {
        "id": str(m.id),
        "name": m.name,
        "description": m.description,
        "provider": m.provider,
        "model": m.model,
        "efforts": list(m.efforts),
        "default_effort": m.default_effort,
        "is_default": m.is_default,
    }
    if manage:
        out |= {
            "enabled": m.enabled,
            "position": m.position,
            "thinking": m.thinking,
            "input_cents_per_mtok": m.input_cents_per_mtok,
            "output_cents_per_mtok": m.output_cents_per_mtok,
        }
    return out


def _checked(fields: dict[str, Any], current: CatalogModel | None = None) -> dict[str, Any]:
    """`fields` made whole and consistent: a provider the gateway has, efforts that
    provider reads, a default effort among them."""
    provider = fields.get("provider", current.provider if current else None)
    if provider not in PROVIDER_EFFORTS:
        raise HTTPException(
            status_code=422,
            detail=f"no provider {provider!r}; the gateway has {', '.join(PROVIDER_EFFORTS)}",
        )
    reads = PROVIDER_EFFORTS[provider]
    efforts = fields.get("efforts")
    if efforts is None:
        efforts = list(current.efforts) if current and "provider" not in fields else list(reads)
    efforts = [e for e in reads if e in efforts]
    if not efforts:
        raise HTTPException(
            status_code=422, detail=f"{provider} reads the efforts {', '.join(reads)}"
        )
    default = fields.get("default_effort") or (current.default_effort if current else None)
    if default not in efforts:
        default = "high" if "high" in efforts else efforts[-1]
    return {**fields, "efforts": efforts, "default_effort": default}


async def _seeded(request: Request) -> None:
    org = await _organization(request)
    async with _uow(request).transaction() as uow:
        if await uow.models.any_for(org):
            return
        for i, seed in enumerate(CATALOG_SEED):
            await uow.models.create(uuid.uuid4(), org, {**seed, "position": i})


async def _model_or_404(request: Request, model_id: UUID) -> CatalogModel:
    org = await _organization(request)
    async with _uow(request)() as uow:
        model = await uow.models.get(model_id)
    if model is None or model.organization_id != org:
        raise HTTPException(status_code=404, detail=f"no model {model_id}")
    return model


@router.get("")
async def list_models(request: Request) -> dict[str, Any]:
    """The models a person may pick for a bot, in the admins' order."""
    await _seeded(request)
    member = await current_member(request)
    async with _uow(request)() as uow:
        models = await uow.models.list_for(await _organization(request))
    return {
        "models": [_view(m) for m in models],
        "can_manage": member is None or member.is_admin,
    }


@router.get("/manage", dependencies=[Depends(require_admin)])
async def manage_models(request: Request) -> dict[str, Any]:
    """Every model on the list, the ones offered to nobody too."""
    await _seeded(request)
    async with _uow(request)() as uow:
        models = await uow.models.list_for(await _organization(request), enabled_only=False)
    return {"models": [_view(m, manage=True) for m in models]}


@router.post("", status_code=201, dependencies=[Depends(require_admin)])
async def add_model(body: ModelBody, request: Request) -> dict[str, Any]:
    await _seeded(request)
    org = await _organization(request)
    model_id = uuid.uuid4()
    fields = _checked(body.model_dump())
    async with _uow(request).transaction() as uow:
        await uow.models.create(model_id, org, fields)
    await audit(request, "model.added", body.name, {"model_id": str(model_id)})
    return _view(await _model_or_404(request, model_id), manage=True)


@router.patch("/{model_id}", dependencies=[Depends(require_admin)])
async def update_model(model_id: UUID, body: ModelPatch, request: Request) -> dict[str, Any]:
    current = await _model_or_404(request, model_id)
    fields = body.model_dump(exclude_unset=True, exclude_none=True)
    if fields.keys() & {"provider", "efforts", "default_effort"}:
        fields = _checked(fields, current)
    async with _uow(request).transaction() as uow:
        await uow.models.update(model_id, fields)
        running = [b.id for b in await uow.bots.on_model(model_id)]
        if "efforts" in fields:
            # A bot's effort the model no longer offers goes back to the default.
            for b in await uow.bots.on_model(model_id):
                if b.effort is not None and b.effort not in fields["efforts"]:
                    await uow.bots.set_model(b.id, model_id, None)
    await _manager(request).refresh_for_model(running)
    await audit(request, "model.changed", current.name, {"model_id": str(model_id)})
    return _view(await _model_or_404(request, model_id), manage=True)


@router.delete("/{model_id}", status_code=204, dependencies=[Depends(require_admin)])
async def delete_model(model_id: UUID, request: Request) -> Response:
    current = await _model_or_404(request, model_id)
    async with _uow(request).transaction() as uow:
        running = [b.id for b in await uow.bots.on_model(model_id)]
        await uow.models.delete(model_id)
    await _manager(request).refresh_for_model(running)
    await audit(request, "model.removed", current.name, {"model_id": str(model_id)})
    return Response(status_code=status.HTTP_204_NO_CONTENT)
