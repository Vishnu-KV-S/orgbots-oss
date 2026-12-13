"""Bot templates over HTTP: export a bot, share it by link, and make a bot from one.

`/v1/bots/{bot_id}/template` is the bot as a template — the UI saves it as a file.
`/v1/bots/{bot_id}/template-links` are its share links: each a snapshot, listed until
turned off. `/v1/templates/preview` checks a template (a file someone opened) and says
what importing it will do; `/v1/templates/shared/{token}` does the same for a link;
`/v1/templates/import` makes the bot, from a file's template, a link's token or a
gallery key, in the caller's organization. `/v1/templates/catalogue` is the
organization's gallery (`org.gallery`): cards, each template's kit as importing it will
make it, and an admin's review. `/v1/bots/{bot_id}/publish` puts a bot in it.

The token is the whole of a link's authority, so it is long and random, and a turned-off
link answers 410 with that reason rather than a 404 that reads like a typo. The rules
for what an import keeps — allow rules only when asked, routines paused — are in
`domain.templates`; nothing here relaxes them.
"""

from __future__ import annotations

from typing import Any, Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request, status
from pydantic import BaseModel, Field

from runtime.api.bots import _bot_or_404, _bot_view, _manager, _organization, _own_project, _uow
from runtime.api.identity import current_member
from runtime.api.platform import agent_slot
from runtime.api.trail import audit
from runtime.domain.bot_memory import BotBrief
from runtime.domain.bots import BotAppearance
from runtime.domain.templates import BotTemplate, LeaveOut, TemplateError, file_name, parse
from runtime.org.catalogue import CATEGORIES, level_of_category
from runtime.org.gallery import GalleryError, GalleryService, Viewer, card, templates_of
from runtime.org.marketplace import catalog_connector
from runtime.org.routines import describe
from runtime.org.skills import SkillService
from runtime.org.templates import Preview, ShareRevokedError, TemplateService, preview
from runtime.persistence.repositories.gallery import GalleryRow
from runtime.persistence.repositories.skills import SkillRow
from runtime.persistence.repositories.templates import ShareRow

router = APIRouter(prefix="/v1/bots", tags=["bots"])
templates_router = APIRouter(prefix="/v1/templates", tags=["bots"])


def _service(request: Request) -> TemplateService:
    service = getattr(request.app.state, "templates", None)
    if service is None:
        service = TemplateService(_uow(request))
        request.app.state.templates = service
    return service


def _link_view(row: ShareRow) -> dict[str, Any]:
    return {
        "id": str(row.id),
        "token": row.token,
        "name": str(row.template.get("name", "")),
        "uses": row.uses,
        "created_at": row.created_at.isoformat(),
    }


def _preview_view(shown: Preview, library: dict[str, SkillRow] | None = None) -> dict[str, Any]:
    """What importing will do. With `library` (the organization's skills by name), each
    skill also says whether the import will create it or use the one already there."""
    plan = shown.plan
    known = library or {}
    return {
        "template": shown.template.model_dump(mode="json"),
        "file_name": file_name(shown.template),
        "plan": {
            "rules": [r.model_dump() for r in plan.rules],
            "allows": [r.model_dump() for r in plan.allows],
            "routines": [
                {
                    "name": r.name,
                    "kind": r.kind,
                    "when": describe(r.cron, r.timezone)
                    if r.kind == "schedule"
                    else f"when a {r.source} event arrives",
                    "instruction": r.instruction,
                }
                for r in plan.routines
            ],
            "skills": [
                {
                    "name": s.name,
                    **s.body.model_dump(),
                    "status": s.status,
                    "existing": (
                        {"status": known[s.name].status, "for_everyone": not known[s.name].bot_ids}
                        if s.name in known
                        else None
                    ),
                }
                for s in plan.skills
            ],
            "apps": [_app_view(key) for key in plan.apps],
        },
    }


def _app_view(key: str) -> dict[str, Any]:
    app = catalog_connector(key)
    assert app is not None  # `preview` refuses an unknown one
    return {
        "key": app.key,
        "title": app.title,
        "blurb": app.blurb,
        "needs_token": app.auth_kind != "none" and not app.optional_token,
    }


def _checked(
    template: BotTemplate | dict[str, Any],
    keep_allows: bool = False,
    *,
    skills_ready: bool = False,
    leave_out: LeaveOut | None = None,
) -> Preview:
    try:
        parsed = template if isinstance(template, BotTemplate) else parse(template)
        return preview(
            parsed, keep_allows=keep_allows, skills_ready=skills_ready, leave_out=leave_out
        )
    except TemplateError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc


async def _library(request: Request, organization_id: Any) -> dict[str, SkillRow]:
    return {s.name: s for s in await SkillService(_uow(request)).library(organization_id)}


def _gallery(request: Request) -> GalleryService:
    return GalleryService(_uow(request))


async def _viewer(request: Request) -> Viewer:
    """Without members there is one person, and the gallery is theirs to run."""
    member = await current_member(request)
    if member is None:
        return Viewer()
    return Viewer(member_id=member.id, name=member.shown, admin=member.is_admin)


async def _entry_or_404(request: Request, organization_id: Any, key: str) -> GalleryRow:
    """An entry this person may see — any, for an admin; else published or their own."""
    found = await _gallery(request).entry(organization_id, key)
    viewer = await _viewer(request)
    if found is None or not (
        viewer.admin
        or found.status == "published"
        or (found.status == "pending" and found.published_by_member_id == viewer.member_id)
    ):
        raise HTTPException(status_code=404, detail=f"no template {key!r} in the gallery")
    return found


def _catalogue_view(
    found: GalleryRow, library: dict[str, SkillRow], keep_allows: bool = False
) -> dict[str, Any]:
    template, helpers = templates_of(found)
    return {
        **card(found),
        **_preview_view(_checked(template, keep_allows, skills_ready=True), library),
        "helpers": [
            _preview_view(_checked(h, keep_allows, skills_ready=True), library) for h in helpers
        ],
    }


async def _links_allowed(request: Request, organization_id: Any) -> bool:
    async with _uow(request)() as uow:
        return (await uow.policies.get(organization_id)).template_links


async def _shared(request: Request, token: str) -> tuple[ShareRow, BotTemplate]:
    try:
        found = await _service(request).shared(token)
    except ShareRevokedError as exc:
        raise HTTPException(status_code=status.HTTP_410_GONE, detail=str(exc)) from exc
    if found is None:
        raise HTTPException(status_code=404, detail="no template at this link")
    if not await _links_allowed(request, found[0].organization_id):
        raise HTTPException(
            status_code=status.HTTP_410_GONE,
            detail="the organization that shared this turned its template links off",
        )
    return found


class PreviewBody(BaseModel):
    template: dict[str, Any]
    """As read from a file — checked by `domain.templates.parse`, which says what is
    wrong in words a person can act on."""


class PublishBody(BaseModel):
    category: str = Field(min_length=1, max_length=32)
    blurb: str = Field(default="", max_length=200)
    """One line on the gallery card; the bot's description when empty."""
    mood: str = Field(default="idle", max_length=32)


class ReviewBody(BaseModel):
    status: str = Field(pattern="^(published|hidden)$")
    """`published` approves a pending one or shows a hidden one; `hidden` takes it out."""


class ImportBody(BaseModel):
    """One of `template` (a file), `token` (a link) or `catalog` (a gallery key)."""

    template: dict[str, Any] | None = None
    token: str | None = Field(default=None, min_length=8, max_length=64)
    catalog: str | None = Field(default=None, min_length=1, max_length=64)
    name: str | None = Field(default=None, max_length=80)
    keep_allows: bool = False
    """Write the template's allow rules too. The person saw them in the preview."""
    level: Literal["main", "project"] | None = None
    """For a file or a link, the level to make it at; a gallery template is made at its
    shelf's level and this must agree, when sent."""
    project_id: UUID | None = None
    """The project to make a project-level template's agent (and its team) in."""
    leave_out: LeaveOut = Field(default_factory=LeaveOut)
    """Skills and routines the person unticked in the preview."""
    # The person's own edits in the setup step, over the template's.
    label: str | None = Field(default=None, max_length=80)
    description: str | None = Field(default=None, max_length=2_000)
    avatar: str | None = Field(default=None, max_length=16)
    brief: BotBrief | None = None
    appearance: BotAppearance | None = None

    def edits(self) -> dict[str, Any]:
        return {
            k: getattr(self, k)
            for k in ("label", "description", "avatar", "brief", "appearance")
            if getattr(self, k) is not None
        }


# --- a bot's template and links ----------------------------------------------------------


@router.get("/{bot_id}/template")
async def export_template(bot_id: UUID, request: Request) -> dict[str, Any]:
    bot = await _bot_or_404(request, bot_id)
    template = await _service(request).export(bot)
    return {"template": template.model_dump(mode="json"), "file_name": file_name(template)}


@router.get("/{bot_id}/template-links")
async def list_links(bot_id: UUID, request: Request) -> dict[str, Any]:
    await _bot_or_404(request, bot_id)
    return {"links": [_link_view(r) for r in await _service(request).links(bot_id)]}


@router.post("/{bot_id}/template-links", status_code=status.HTTP_201_CREATED)
async def make_link(bot_id: UUID, request: Request) -> dict[str, Any]:
    bot = await _bot_or_404(request, bot_id)
    if not await _links_allowed(request, bot.organization_id):
        raise HTTPException(
            status_code=403,
            detail="your organization's admins turned template links off; save a file instead",
        )
    try:
        row = await _service(request).share(bot)
    except TemplateError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    await audit(request, "template_link.made", bot.name, {"bot_id": str(bot.id)})
    return _link_view(row)


@router.post("/{bot_id}/publish", status_code=status.HTTP_201_CREATED)
async def publish_to_gallery(bot_id: UUID, body: PublishBody, request: Request) -> dict[str, Any]:
    """The bot, as it is now, in the organization's gallery — waiting for an admin's
    approval unless an admin published it."""
    bot = await _bot_or_404(request, bot_id)
    try:
        row = await _gallery(request).publish(
            bot, await _viewer(request), category=body.category, blurb=body.blurb, mood=body.mood
        )
    except GalleryError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    await audit(request, "template.published", bot.name, {"key": row.key, "status": row.status})
    return card(row)


@router.delete("/{bot_id}/template-links/{link_id}")
async def revoke_link(bot_id: UUID, link_id: UUID, request: Request) -> dict[str, Any]:
    bot = await _bot_or_404(request, bot_id)
    if not await _service(request).revoke(bot_id, link_id):
        raise HTTPException(status_code=404, detail="no such link")
    await audit(request, "template_link.revoked", bot.name, {"link_id": str(link_id)})
    return {"revoked": str(link_id)}


# --- making a bot from one ---------------------------------------------------------------


@templates_router.get("/catalogue")
async def catalogue(
    request: Request, level: Literal["main", "project"] | None = None
) -> dict[str, Any]:
    """The organization's gallery: a card per template this person may see. The kit
    itself comes with one (below). `level` keeps only main-level or project-level
    shelves (`org.catalogue`) and their templates."""
    org = await _organization(request)
    viewer = await _viewer(request)
    rows = await _gallery(request).visible(org, viewer)
    if level is not None:
        rows = [r for r in rows if level_of_category(r.category) == level]
    return {
        "categories": [
            {"id": k, "label": label, "level": level_of_category(k)}
            for k, label in CATEGORIES
            if level is None or level_of_category(k) == level
        ],
        "templates": [card(r) for r in rows],
        "can_review": viewer.admin,
    }


@templates_router.get("/catalogue/{key}")
async def catalogue_template(key: str, request: Request) -> dict[str, Any]:
    """One gallery template as importing it will make it — every skill, routine, rule
    and app — with which of its skills the library already has."""
    org = await _organization(request)
    found = await _entry_or_404(request, org, key)
    return _catalogue_view(found, await _library(request, org))


@templates_router.post("/catalogue/{key}/review")
async def review_template(key: str, body: ReviewBody, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    found = await _entry_or_404(request, org, key)
    try:
        row = await _gallery(request).review(found, body.status, await _viewer(request))
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    except GalleryError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    await audit(request, f"template.{body.status}", row.template.get("name", key), {"key": key})
    return card(row)


@templates_router.delete("/catalogue/{key}")
async def remove_template(key: str, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    found = await _entry_or_404(request, org, key)
    try:
        await _gallery(request).remove(found, await _viewer(request))
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    except GalleryError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    await audit(request, "template.removed", found.template.get("name", key), {"key": key})
    return {"removed": key}


@templates_router.post("/preview")
async def preview_template(body: PreviewBody, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    return _preview_view(_checked(body.template), await _library(request, org))


@templates_router.get("/shared/{token}")
async def shared_template(token: str, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    row, template = await _shared(request, token)
    return {**_preview_view(_checked(template), await _library(request, org)), "uses": row.uses}


@templates_router.post("/import", status_code=status.HTTP_201_CREATED)
async def import_template(body: ImportBody, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    if sum(x is not None for x in (body.template, body.token, body.catalog)) != 1:
        raise HTTPException(
            status_code=422, detail="send a template, a link's token or a gallery template"
        )
    share: ShareRow | None = None
    helpers: tuple[BotTemplate, ...] = ()
    level = body.level or "project"
    if body.token is not None:
        share, raw = await _shared(request, body.token)
        source = "link"
    elif body.catalog is not None:
        found = await _entry_or_404(request, org, body.catalog)
        if found.status != "published":
            raise HTTPException(
                status_code=409,
                detail="this template is waiting for an admin's approval"
                if found.status == "pending"
                else "this template is hidden from the gallery",
            )
        raw, helpers = templates_of(found)
        source = "gallery"
        level = "main" if level_of_category(found.category) == "main" else "project"
        if body.level is not None and body.level != level:
            raise HTTPException(
                status_code=422, detail=f"{body.catalog!r} is a {level}-level template"
            )
    else:
        assert body.template is not None
        raw, source = _checked(body.template).template, "template file"
    if body.project_id is not None:
        if level == "main":
            raise HTTPException(
                status_code=422, detail="a main-level agent works above projects, not in one"
            )
        await _own_project(request, body.project_id)
    # Only the gallery brings its skills ready — the runtime's own templates, or ones an
    # admin approved: a file or a link is someone else's unread instructions, and its
    # skills arrive as drafts.
    trusted = source == "gallery"
    await agent_slot(request, await _organization(request))
    template = raw.model_copy(update=body.edits()) if body.edits() else raw
    shown = _checked(template, body.keep_allows, skills_ready=trusted, leave_out=body.leave_out)
    try:
        member = await current_member(request)
        bot = await _manager(request).create_from_template(
            org,
            shown.template,
            name=body.name,
            keep_allows=body.keep_allows,
            owner_member_id=member.id if member else None,
            skills_ready=trusted,
            leave_out=body.leave_out,
            helpers=helpers,
            kind="main" if level == "main" else "bot",
            project_id=body.project_id,
        )
    except TemplateError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    if share is not None:
        async with _uow(request).transaction() as uow:
            await uow.template_shares.used(share.id)
    await audit(
        request,
        "bot.created",
        bot.name,
        {
            "bot_id": str(bot.id),
            "from": source,
            **({"template": body.catalog} if body.catalog else {}),
        },
    )
    return _bot_view(bot)
