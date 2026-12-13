"""`/v1/connectors` — the organization's apps: MCP servers its bots can call.

Adding one **connects to it first**: `initialize` and `tools/list` over
`runtime.gateway.mcp`, with the token the person typed. A server that cannot be reached,
refuses the token, or lists no tools is not saved — the person sees why and fixes the
address or the token, rather than a bot finding out mid-task. What is saved is the
address, the auth kind, the token sealed under the credential cipher, and the tool list
a bot's prompt names. *Refresh* reconnects (with the stored token) and replaces the
list, for a server that added tools.

No response carries a token, only whether one is set. The marketplace's connectors are
`/v1/marketplace/connectors/{key}`: the catalog entry's address and auth, and the
person's token — or a built-in connector's login fields — when it needs one.

**"Connect with …"** is a sign-in, not a form (`gateway.connect_oauth`):
`POST …/{key}/authorize` (or `/v1/connectors/authorize` for any MCP server that signs
in, by address, or `/{id}/reconnect`) returns the provider's link; the browser goes
there, and the provider sends it back to `/v1/connectors/oauth/callback`, which trades
the code for tokens, connects, and sends the browser on to where it started with
`?connected=<name>` or `?connect_error=<why>`. The callback is the one route here a
browser reaches without a session — the phone app's sign-in comes back through the
system browser — so it trusts nothing but its `state`: unguessable, used once, fifteen
minutes old at most, and carrying whose organization the app is for.
"""

from __future__ import annotations

import datetime as dt
import json
import uuid
from typing import Any
from urllib.parse import urlencode, urlparse
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request, status
from fastapi.responses import RedirectResponse
from pydantic import BaseModel, Field, SecretStr

from runtime.api.bots import _organization, _settings, _uow
from runtime.api.identity import current_member, member_service, two_step_missing
from runtime.api.trail import audit
from runtime.domain.connectors import MAX_CONNECTORS, ConnectorError, connector_name
from runtime.domain.members import SESSION_COOKIE, Member
from runtime.domain.policies import Policy
from runtime.gateway import connect_oauth as oauth
from runtime.gateway.builtin.connectors import open_secret, token_aad, usable_auth
from runtime.gateway.egress import EgressError, check_url
from runtime.gateway.mcp import Auth, Connect, MCPError, connect
from runtime.gateway.native import NativeError, address_for, is_native
from runtime.gateway.native.mail import settings_for
from runtime.gateway.vault import VaultUnavailableError, load_cipher
from runtime.observability.logging import get_logger
from runtime.org.audit import record
from runtime.org.connector_icons import icon
from runtime.org.marketplace import CONNECTORS, CatalogConnector, catalog_connector
from runtime.persistence.repositories.connectors import AuthorizationRow, ConnectorRow

log = get_logger("api.connectors")

router = APIRouter(prefix="/v1/connectors", tags=["connectors"])
marketplace_router = APIRouter(prefix="/v1/marketplace", tags=["connectors"])
callback_router = APIRouter(prefix="/v1/connectors", tags=["connectors"])
"""The OAuth callback alone: mounted without the session check (see the module's note)."""


def _connect(request: Request) -> Connect:
    return getattr(request.app.state, "mcp_connect", None) or connect


def _view(row: ConnectorRow) -> dict[str, Any]:
    return {
        "id": str(row.id),
        "name": row.name,
        "title": row.title,
        "url": row.url,
        "auth_kind": row.auth_kind,
        "header_name": row.header_name,
        "has_token": row.has_secret,
        "server_name": row.server_name,
        "status": row.status,
        "last_error": row.last_error,
        "enabled": row.enabled,
        "catalog_key": row.catalog_key,
        "built_in": is_native(row.url),
        "icon": icon(row.catalog_key or row.name, row.title),
        "connect": "oauth"
        if row.auth_kind == "oauth"
        else "login"
        if row.auth_kind == "login"
        else "token",
        "tools": [
            {
                "name": t.get("name"),
                "description": " ".join(str(t.get("description") or "").split())[:300],
                "read_only": bool((t.get("annotations") or {}).get("readOnlyHint")),
            }
            for t in row.tools
        ],
        "created_at": row.created_at.isoformat(),
        "updated_at": row.updated_at.isoformat(),
    }


async def _probe(request: Request, url: str, auth: Auth) -> tuple[str, list[dict[str, Any]]]:
    try:
        async with _connect(request)(url, auth) as session:
            tools = await session.list_tools()
            server = str(session.server.get("name") or "")
    except MCPError as exc:
        raise HTTPException(status_code=422, detail=f"could not connect: {exc}") from exc
    if not tools:
        raise HTTPException(status_code=422, detail="the server lists no tools")
    return server, tools


def _seal(request: Request, row_like: Any, token: str) -> dict[str, Any]:
    try:
        cipher = load_cipher(_settings(request))
    except VaultUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc).splitlines()[0]) from exc
    key_id, nonce, ciphertext = cipher.encrypt(token, aad=token_aad(row_like))
    return {"secret_key_id": key_id, "secret_nonce": nonce, "secret_ciphertext": ciphertext}


class _Ref:
    def __init__(self, organization_id: uuid.UUID, connector_id: uuid.UUID) -> None:
        self.organization_id = organization_id
        self.id = connector_id


async def _may_manage(request: Request) -> Policy:
    """Apps are the organization's, and their tokens are: with members, owners and
    admins connect and change them, unless the policy lets members too."""
    org = await _organization(request)
    async with _uow(request)() as uow:
        policy = await uow.policies.get(org)
    member = await current_member(request)
    if member is not None and not member.is_admin and not policy.members_add_apps:
        raise HTTPException(
            status_code=403,
            detail="your organization's admins connect apps; ask one of them",
        )
    return policy


async def _add(
    request: Request,
    *,
    title: str,
    url: str,
    name: str,
    auth_kind: str,
    header_name: str,
    token: str,
    catalog_key: str | None,
    org: uuid.UUID | None = None,
) -> ConnectorRow:
    """`org` is given by the OAuth callback, which has no session: whoever started the
    sign-in was checked then (`_start`), and the organization is the one it was for."""
    from_callback = org is not None
    if org is None:
        org = await _organization(request)
        policy = await _may_manage(request)
    else:
        async with _uow(request)() as uow:
            policy = await uow.policies.get(org)
    try:
        slug = connector_name(name or title)
    except ConnectorError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    native = is_native(url)
    if native and catalog_key is None:
        raise HTTPException(
            status_code=422, detail="a built-in connector comes from the marketplace"
        )
    if not native and not url.startswith(("https://", "http://")):
        raise HTTPException(status_code=422, detail="the address must start with https://")
    if not native and not _settings(request).egress_allow_private:
        # The connection itself is checked too (`gateway.egress`); this answers the
        # obvious case — `http://127.0.0.1`, `http://169.254.169.254` — before a probe.
        try:
            check_url(url)
        except EgressError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
    where = address_for(url, Auth(kind=auth_kind, token=token)) if native else url
    if not policy.url_allowed(where):
        raise HTTPException(
            status_code=422,
            detail="your organization's network allowlist does not include "
            f"{urlparse(where).hostname}",
        )
    async with _uow(request)() as uow:
        if await uow.connectors.by_name(org, slug) is not None:
            raise HTTPException(status_code=409, detail=f"there is already a connector {slug!r}")
        if len(await uow.connectors.for_organization(org)) >= MAX_CONNECTORS:
            raise HTTPException(status_code=409, detail=f"at most {MAX_CONNECTORS} connectors")
    kind = auth_kind if token else "none"
    probe_auth = Auth(kind=kind, header=header_name, token=token)
    if kind == "oauth":
        probe_auth = Auth(kind="bearer", token=str(json.loads(token).get("access_token") or ""))
    server, tools = await _probe(request, url, probe_auth)
    connector_id = uuid.uuid4()
    async with _uow(request).transaction() as uow:
        await uow.connectors.create(
            connector_id,
            org,
            name=slug,
            title=title.strip() or slug,
            url=url.strip(),
            auth_kind=kind,
            header_name=header_name.strip(),
            catalog_key=catalog_key,
        )
        fields: dict[str, Any] = {"tools": tools, "server_name": server}
        if token:
            fields.update(_seal(request, _Ref(org, connector_id), token))
        await uow.connectors.update(connector_id, fields)
        row = await uow.connectors.get(connector_id)
    assert row is not None
    detail = {"url": row.url, "catalog_key": catalog_key}
    if from_callback:
        async with _uow(request).transaction() as uow:
            await record(
                uow, org, "connector.added", actor_label="a sign-in", target=slug, detail=detail
            )
    else:
        await audit(request, "connector.added", slug, detail)
    return row


async def _own(request: Request, connector_id: UUID) -> ConnectorRow:
    org = await _organization(request)
    async with _uow(request)() as uow:
        row = await uow.connectors.get(connector_id)
    if row is None or row.organization_id != org:
        raise HTTPException(status_code=404, detail=f"no connector {connector_id}")
    return row


class AddBody(BaseModel):
    title: str = Field(min_length=1, max_length=80)
    url: str = Field(min_length=8, max_length=500)
    name: str = Field(default="", max_length=40)
    auth_kind: str = Field(default="none", pattern="^(none|bearer|header)$")
    header_name: str = Field(default="", max_length=80)
    token: SecretStr | None = Field(default=None, max_length=4_000)


class PatchBody(BaseModel):
    title: str | None = Field(default=None, min_length=1, max_length=80)
    enabled: bool | None = None
    token: SecretStr | None = Field(default=None, max_length=4_000)
    fields: dict[str, SecretStr] | None = Field(default=None, max_length=12)
    """A login connector's changed fields; the ones left out stay as they were."""


class InstallBody(BaseModel):
    token: SecretStr | None = Field(default=None, max_length=4_000)
    fields: dict[str, SecretStr] | None = Field(default=None, max_length=12)
    """A login connector's form (`CatalogConnector.fields`)."""


class AuthorizeBody(BaseModel):
    return_to: str = Field(default="/", max_length=500)
    """Where in the app the browser goes when the sign-in is done: a path, like /bots."""
    app: bool = False
    """Started by the phone app: the provider's answer goes back to the app
    (`orgbots://connected`), which finishes at `POST /v1/connectors/oauth/finish`."""


class AuthorizeUrlBody(AuthorizeBody):
    url: str = Field(min_length=8, max_length=500)
    title: str = Field(min_length=1, max_length=80)
    name: str = Field(default="", max_length=40)


@router.get("")
async def list_connectors(request: Request) -> dict[str, Any]:
    org = await _organization(request)
    async with _uow(request)() as uow:
        rows = await uow.connectors.for_organization(org)
    return {"connectors": [_view(r) for r in rows]}


@router.post("", status_code=status.HTTP_201_CREATED)
async def add_connector(body: AddBody, request: Request) -> dict[str, Any]:
    row = await _add(
        request,
        title=body.title,
        url=body.url,
        name=body.name,
        auth_kind=body.auth_kind,
        header_name=body.header_name,
        token=body.token.get_secret_value() if body.token else "",
        catalog_key=None,
    )
    return _view(row)


@router.post("/{connector_id}/refresh")
async def refresh_connector(connector_id: UUID, request: Request) -> dict[str, Any]:
    row = await _own(request, connector_id)
    await _may_manage(request)
    try:
        auth = await usable_auth(row, _settings(request), _uow(request))
    except ValueError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=503, detail="the stored token could not be opened") from exc
    try:
        async with _connect(request)(row.url, auth) as session:
            tools = await session.list_tools()
            server = str(session.server.get("name") or row.server_name)
        fields: dict[str, Any] = {
            "tools": tools,
            "server_name": server,
            "status": "ok",
            "last_error": "",
        }
    except MCPError as exc:
        fields = {"status": "error", "last_error": str(exc)[:300]}
    async with _uow(request).transaction() as uow:
        await uow.connectors.update(row.id, fields)
        fresh = await uow.connectors.get(row.id)
    assert fresh is not None
    return _view(fresh)


@router.patch("/{connector_id}")
async def update_connector(connector_id: UUID, body: PatchBody, request: Request) -> dict[str, Any]:
    row = await _own(request, connector_id)
    await _may_manage(request)
    fields: dict[str, Any] = {}
    if body.title is not None:
        fields["title"] = body.title.strip()
    if body.enabled is not None:
        fields["enabled"] = body.enabled
    if body.fields is not None:
        if row.auth_kind != "login":
            raise HTTPException(status_code=422, detail="only a login connector has fields")
        try:
            known = json.loads(open_secret(row, _settings(request)))
        except Exception as exc:
            raise HTTPException(
                status_code=503, detail="the stored login could not be opened"
            ) from exc
        changed = {k: v.get_secret_value() for k, v in body.fields.items()}
        login = json.dumps(_login(catalog_connector(row.catalog_key or ""), {**known, **changed}))
        await _probe(request, row.url, Auth(kind="login", token=login))
        fields.update(_seal(request, row, login), status="ok", last_error="")
    elif body.token is not None and row.auth_kind in ("oauth", "login"):
        raise HTTPException(
            status_code=422,
            detail="this app is connected by signing in; reconnect it instead"
            if row.auth_kind == "oauth"
            else "this app's login is changed with `fields`",
        )
    elif body.token is not None:
        token = body.token.get_secret_value()
        if token:
            kind = row.auth_kind if row.auth_kind != "none" else "bearer"
            await _probe(request, row.url, Auth(kind=kind, header=row.header_name, token=token))
            fields.update(_seal(request, row, token), auth_kind=kind, status="ok", last_error="")
        else:
            fields.update(
                secret_key_id=None, secret_nonce=None, secret_ciphertext=None, auth_kind="none"
            )
    async with _uow(request).transaction() as uow:
        await uow.connectors.update(row.id, fields)
        fresh = await uow.connectors.get(row.id)
    assert fresh is not None
    return _view(fresh)


@router.delete("/{connector_id}")
async def delete_connector(connector_id: UUID, request: Request) -> dict[str, Any]:
    row = await _own(request, connector_id)
    await _may_manage(request)
    async with _uow(request).transaction() as uow:
        await uow.connectors.soft_delete(connector_id)
    await audit(request, "connector.removed", row.name)
    return {"deleted": str(connector_id)}


@marketplace_router.get("/connectors")
async def marketplace_connectors(request: Request) -> dict[str, Any]:
    org = await _organization(request)
    settings = _settings(request)
    async with _uow(request)() as uow:
        installed = {r.catalog_key for r in await uow.connectors.for_organization(org)}
    return {
        "connectors": [
            {
                "key": c.key,
                "title": c.title,
                "category": c.category,
                "blurb": c.blurb,
                "url": c.url,
                "auth_kind": c.auth_kind,
                "key_help": c.key_help,
                "needs_token": c.auth_kind != "none" and not c.optional_token,
                "takes_token": c.auth_kind != "none",
                "checked": c.checked,
                "installed": c.key in installed,
                "connect": c.connect,
                "built_in": is_native(c.url),
                "icon": icon(c.key, c.title),
                "oauth": c.oauth,
                "fields": [
                    {
                        "key": f.key,
                        "label": f.label,
                        "secret": f.secret,
                        "optional": f.optional,
                        "placeholder": f.placeholder,
                        "help": f.help,
                    }
                    for f in c.fields
                ],
                "ready": oauth.ready(c.oauth, settings) if c.connect == "oauth" else True,
                "setup": (
                    oauth.not_ready(c.title)
                    if c.connect == "oauth" and not oauth.ready(c.oauth, settings)
                    else ""
                ),
            }
            for c in CONNECTORS
        ]
    }


@marketplace_router.post("/connectors/{key}", status_code=status.HTTP_201_CREATED)
async def install_connector(key: str, body: InstallBody, request: Request) -> dict[str, Any]:
    item = catalog_connector(key)
    if item is None:
        raise HTTPException(status_code=404, detail=f"no connector {key!r} in the marketplace")
    if item.connect == "oauth":
        raise HTTPException(
            status_code=422,
            detail=f"{item.title} is connected by signing in: POST …/{key}/authorize",
        )
    if item.connect == "login":
        given = {k: v.get_secret_value() for k, v in (body.fields or {}).items()}
        token = json.dumps(_login(item, given))
    else:
        token = body.token.get_secret_value() if body.token else ""
    if item.auth_kind != "none" and not item.optional_token and not token:
        raise HTTPException(status_code=422, detail=f"{item.title} needs a token: {item.key_help}")
    row = await _add(
        request,
        title=item.title,
        url=item.url,
        name=item.key,
        auth_kind=item.auth_kind,
        header_name=item.header_name,
        token=token,
        catalog_key=item.key,
    )
    return _view(row)


def _login(item: CatalogConnector | None, given: dict[str, str]) -> dict[str, str]:
    """A login connector's fields, checked against its form; a mailbox's servers are
    filled in for the providers that are known."""
    if item is None:
        raise HTTPException(status_code=422, detail="this connector has no login form")
    known = {f.key for f in item.fields}
    out = {k: str(v).strip() for k, v in given.items() if k in known and str(v).strip()}
    missing = [f.label for f in item.fields if not f.optional and not out.get(f.key)]
    if missing:
        raise HTTPException(status_code=422, detail=f"{item.title} needs: {', '.join(missing)}")
    if item.key == "mail":
        try:
            out = {k: str(v) for k, v in settings_for(out).items()}
        except NativeError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
    return out


# --- "Connect with …" ---------------------------------------------------------------------------


def _return_path(value: str) -> str:
    """Only a path in this app: a sign-in must not be a way to send a browser elsewhere."""
    value = (value or "/").strip()
    if not value.startswith("/") or value.startswith("//") or "\\" in value:
        return "/"
    return value


async def _start(
    request: Request,
    *,
    provider: str,
    url: str,
    title: str,
    name: str,
    scopes: tuple[str, ...],
    catalog_key: str | None,
    connector_id: uuid.UUID | None,
    return_to: str,
    app: bool = False,
) -> dict[str, Any]:
    settings = _settings(request)
    org = await _organization(request)
    await _may_manage(request)
    member = await current_member(request)
    redirect_uri = oauth.callback_url(settings)
    try:
        async with oauth.http_client(settings) as http:
            if provider == "mcp":
                endpoints = await oauth.discover(url, http)
                client_id, client_secret = await oauth.register(endpoints, redirect_uri, http)
            else:
                if not oauth.ready(provider, settings):
                    # The person is told only to ask their admin; the admin finds what
                    # to set in the server's log (and the README).
                    log.warning(
                        "connector.sign_in_not_set_up",
                        provider=provider,
                        app=title,
                        fix=oauth.SETUP_HELP[provider].format(callback=redirect_uri),
                    )
                    raise oauth.OAuthError(oauth.not_ready(title))
                endpoints = oauth.endpoints_for(provider, scopes, settings)
                client_id, client_secret = oauth.client_for(provider, settings)
                client_secret = ""  # read from settings again when finishing
    except oauth.OAuthError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    verifier, challenge = oauth.pkce()
    state = oauth.new_state()
    try:
        cipher = load_cipher(settings)
    except VaultUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc).splitlines()[0]) from exc
    key_id, nonce, ciphertext = cipher.encrypt(
        oauth.sealed_flow(verifier, client_id, client_secret, endpoints),
        aad=f"connector-authorization:{state}".encode(),
    )
    async with _uow(request).transaction() as uow:
        await uow.connector_authorizations.add(
            AuthorizationRow(
                state=state,
                organization_id=org,
                member_id=member.id if member is not None else None,
                connector_id=connector_id,
                catalog_key=catalog_key,
                provider=provider,
                url=url,
                title=title,
                name=name,
                return_to=APP_CALLBACK if app else _return_path(return_to),
                secret_key_id=key_id,
                secret_nonce=nonce,
                secret_ciphertext=ciphertext,
                created_at=dt.datetime.now(dt.UTC),
            )
        )
    link = oauth.authorize_link(
        endpoints, client_id=client_id, redirect_uri=redirect_uri, state=state, challenge=challenge
    )
    return {"authorize_url": link}


@marketplace_router.post("/connectors/{key}/authorize")
async def authorize_catalog(key: str, body: AuthorizeBody, request: Request) -> dict[str, Any]:
    item = catalog_connector(key)
    if item is None or item.connect != "oauth":
        raise HTTPException(
            status_code=404, detail=f"no sign-in connector {key!r} in the marketplace"
        )
    return await _start(
        request,
        provider=item.oauth,
        url=item.url,
        title=item.title,
        name=item.key,
        scopes=item.scopes,
        catalog_key=item.key,
        connector_id=None,
        return_to=body.return_to,
        app=body.app,
    )


@router.post("/authorize")
async def authorize_url(body: AuthorizeUrlBody, request: Request) -> dict[str, Any]:
    """Any MCP server that signs in the MCP way, by its address."""
    if not body.url.startswith("https://"):
        raise HTTPException(status_code=422, detail="the address must start with https://")
    try:
        check_url(body.url)
    except EgressError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    return await _start(
        request,
        provider="mcp",
        url=body.url.strip(),
        title=body.title.strip(),
        name=body.name,
        scopes=(),
        catalog_key=None,
        connector_id=None,
        return_to=body.return_to,
        app=body.app,
    )


@router.post("/{connector_id}/reconnect")
async def reconnect(connector_id: UUID, body: AuthorizeBody, request: Request) -> dict[str, Any]:
    """Sign in to a connected app again — its sign-in ran out, or was taken back."""
    row = await _own(request, connector_id)
    if row.auth_kind != "oauth":
        raise HTTPException(
            status_code=422, detail="only an app connected by signing in reconnects"
        )
    item = catalog_connector(row.catalog_key or "")
    return await _start(
        request,
        provider=item.oauth if item is not None else "mcp",
        url=row.url,
        title=row.title,
        name=row.name,
        scopes=item.scopes if item is not None else (),
        catalog_key=row.catalog_key,
        connector_id=row.id,
        return_to=body.return_to,
        app=body.app,
    )


@callback_router.get("/oauth/callback")
async def oauth_callback(
    request: Request, code: str = "", state: str = "", error: str = ""
) -> RedirectResponse:
    """Where the provider sends the browser back.

    The sign-in finishes only for whoever started it: otherwise anyone could start a
    "Connect with Google" in their own organization, send the provider's link to
    someone else, and have that person's mailbox connected to the sender's bots when
    they approve. With members, the browser's session must be the starting member's.
    A browser with no session — the phone app signs in through the system browser,
    which has none — is sent to the app (`orgbots://connected`), which finishes at
    `POST /v1/connectors/oauth/finish` with its own session; a link that reached
    someone else ends in their app, under their session, and is refused there.
    """
    settings = _settings(request)
    cut = dt.datetime.now(dt.UTC) - oauth.AUTHORIZATION_TTL

    def back(path: str, **params: str) -> RedirectResponse:
        joiner = "&" if "?" in path else "?"
        return RedirectResponse(path + joiner + urlencode(params), status_code=303)

    def to_app() -> RedirectResponse:
        params = {"state": state, "code": code} if not error else {"state": state, "error": error}
        return RedirectResponse(APP_CALLBACK + "?" + urlencode(params), status_code=303)

    async with _uow(request)() as uow:
        waiting = await uow.connector_authorizations.peek(state, newer_than=cut) if state else None
    if waiting is None:
        return back("/", connect_error="that sign-in has expired or was already used; start again")
    if waiting.return_to == APP_CALLBACK:
        # Started in the phone app: it finishes under its own session, whatever
        # session this browser happens to hold.
        return to_app()
    member: Member | None = None
    if settings.auth_mode == "members":
        member = await member_service(request).member_for(request.cookies.get(SESSION_COOKIE, ""))
        if member is None:
            # An older phone app, which didn't say it started the sign-in.
            return to_app()
        if await two_step_missing(request, member):
            return back("/", connect_error="turn on two-step sign-in first")

    async with _uow(request).transaction() as uow:
        pending = await uow.connector_authorizations.take(state, newer_than=cut) if state else None

    if pending is None:
        return back("/", connect_error="that sign-in has expired or was already used; start again")
    if not _started_by(pending, member):
        log.warning("connector.oauth_foreign_callback", provider=pending.provider)
        return back(
            "/",
            connect_error="that sign-in was started by someone else; start it again yourself",
        )
    if error:
        said = request.query_params.get("error_description") or error
        return back(pending.return_to, connect_error=f"{pending.title}: {said[:200]}")
    try:
        row = await _complete(request, pending, code)
    except HTTPException as exc:
        return back(pending.return_to, connect_error=f"{pending.title}: {str(exc.detail)[:200]}")
    return back(pending.return_to, connected=row.name)


class FinishBody(BaseModel):
    state: str = Field(min_length=1, max_length=200)
    code: str = Field(default="", max_length=4000)
    error: str = Field(default="", max_length=500)


@router.post("/oauth/finish")
async def oauth_finish(body: FinishBody, request: Request) -> dict[str, Any]:
    """The phone app's end of a "Connect with …": the `state` and `code` its
    `orgbots://connected` link brought, finished under the app's own session — and only
    if that session's member started the sign-in."""
    member = await current_member(request)
    cut = dt.datetime.now(dt.UTC) - oauth.AUTHORIZATION_TTL
    async with _uow(request).transaction() as uow:
        pending = await uow.connector_authorizations.take(body.state, newer_than=cut)
    if pending is None:
        raise HTTPException(
            status_code=410, detail="that sign-in has expired or was already used; start again"
        )
    if not _started_by(pending, member):
        log.warning("connector.oauth_foreign_finish", provider=pending.provider)
        raise HTTPException(
            status_code=403, detail="that sign-in was started by someone else; start it again"
        )
    if body.error:
        raise HTTPException(status_code=422, detail=f"{pending.title}: {body.error[:200]}")
    row = await _complete(request, pending, body.code)
    return {"connected": row.name}


APP_CALLBACK = "orgbots://connected"


def _started_by(pending: AuthorizationRow, member: Member | None) -> bool:
    """Is `member` (None: no sign-in on this runtime) who started this sign-in?"""
    if member is None:
        return pending.member_id is None
    return pending.member_id == member.id and pending.organization_id == member.organization_id


async def _complete(request: Request, pending: AuthorizationRow, code: str) -> ConnectorRow:
    """Trade the provider's `code` for tokens and connect with them."""
    settings = _settings(request)
    try:
        flow = json.loads(
            load_cipher(settings).decrypt(
                pending.secret_key_id,
                pending.secret_nonce,
                pending.secret_ciphertext,
                aad=f"connector-authorization:{pending.state}".encode(),
            )
        )
        secret = (
            flow.get("client_secret", "")
            if pending.provider == "mcp"
            else oauth.client_for(pending.provider, settings)[1]
        )
        async with oauth.http_client(settings) as http:
            tokens = await oauth.exchange(
                provider=pending.provider,
                token_url=flow["token_url"],
                code=code,
                verifier=flow["verifier"],
                redirect_uri=oauth.callback_url(settings),
                client_id=flow["client_id"],
                client_secret=secret,
                resource=flow.get("resource", ""),
                http=http,
            )
    except (oauth.OAuthError, VaultUnavailableError, ValueError, KeyError) as exc:
        raise HTTPException(status_code=422, detail=str(exc)[:200]) from exc
    return await _finish(request, pending, json.dumps(tokens))


async def _finish(request: Request, pending: AuthorizationRow, tokens: str) -> ConnectorRow:
    """Connect with the new tokens: a new connector, or new tokens for one reconnecting.
    Done as the organization in `state`, since nobody is signed in on this request."""
    if pending.connector_id is None:
        return await _add(
            request,
            title=pending.title,
            url=pending.url,
            name=pending.name or pending.title,
            auth_kind="oauth",
            header_name="",
            token=tokens,
            catalog_key=pending.catalog_key,
            org=pending.organization_id,
        )
    access = str(json.loads(tokens).get("access_token") or "")
    server, tools = await _probe(request, pending.url, Auth(kind="bearer", token=access))
    ref = _Ref(pending.organization_id, pending.connector_id)
    async with _uow(request).transaction() as uow:
        await uow.connectors.update(
            pending.connector_id,
            {
                **_seal(request, ref, tokens),
                "tools": tools,
                "server_name": server,
                "status": "ok",
                "last_error": "",
            },
        )
        row = await uow.connectors.get(pending.connector_id)
    assert row is not None
    return row
