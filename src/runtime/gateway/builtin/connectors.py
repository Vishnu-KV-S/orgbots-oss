"""`connector.call@1` — call a tool on an MCP server the organization connected.

The bot names a connector and a tool; this looks the connector up in the calling run's
own organization, opens its token with the credential cipher, makes the call over
`runtime.gateway.mcp`, and returns the result as text — the token goes from ciphertext
to a request header and is dropped, so a run's state, the journal, the audit row and
the model never hold it.

It reads its connector's row itself, the one exception `ToolContext` makes beside the
vault's fill and for the same reason: what it opens is a secret, and the only way to
keep a secret out of a run is to never put it in the call's arguments.

**REVERSIBLE / `manual`, no retries.** An MCP tool can be anything from a search to a
payment; the runtime cannot tell which from outside, so a replay after a crash
mid-call leaves an INTENT row for a person rather than calling twice. Whether a call
needed approval was the bot's gate's decision (read-only tools run, others ask unless
allowed), made before this tool was called.
"""

from __future__ import annotations

import json
import uuid
from typing import Any

import httpx
from pydantic import BaseModel, Field

from runtime.domain.enums import BlastRadius, RecoveryPolicy
from runtime.gateway.builtin.profiles import org_policy, record_block, refusal
from runtime.gateway.connect_oauth import OAuthError, expiring, http_client, refresh
from runtime.gateway.mcp import Auth, Connect, MCPError, connect, result_text
from runtime.gateway.native import address_for, is_native
from runtime.gateway.tools import EffectCapabilities, ToolContext, ToolDef, ToolRegistry
from runtime.gateway.vault import VaultUnavailableError, load_cipher
from runtime.persistence.repositories.connectors import ConnectorRow
from runtime.persistence.uow import UnitOfWorkFactory
from runtime.settings import Settings


def token_aad(row: ConnectorRow | Any) -> bytes:
    """What a connector's sealed token is bound to: its organization and its id, so a
    row copied anywhere else does not open."""
    return f"connector:{row.organization_id}:{row.id}".encode()


def open_secret(row: ConnectorRow, settings: Settings) -> str:
    cipher = load_cipher(settings)
    return cipher.decrypt(
        row.secret_key_id or "",
        row.secret_nonce or b"",
        row.secret_ciphertext or b"",
        aad=token_aad(row),
    )


def seal_secret(row_like: Any, secret: str, settings: Settings) -> dict[str, Any]:
    """A connector's secret sealed to it, as the row's three secret columns."""
    key_id, nonce, ciphertext = load_cipher(settings).encrypt(secret, aad=token_aad(row_like))
    return {"secret_key_id": key_id, "secret_nonce": nonce, "secret_ciphertext": ciphertext}


def open_auth(row: ConnectorRow, settings: Settings) -> Auth:
    """The credentials as sealed. An OAuth connector's are a token set; `usable_auth`
    is what refreshes it and hands over just the access token."""
    if row.auth_kind == "none" or row.secret_ciphertext is None:
        return Auth()
    return Auth(kind=row.auth_kind, header=row.header_name, token=open_secret(row, settings))


async def usable_auth(
    row: ConnectorRow, settings: Settings, uow_factory: UnitOfWorkFactory | None
) -> Auth:
    """The credentials a call is made with. An OAuth token about to run out is renewed
    first and the renewed set sealed back on the row, so the next call has it too.

    The renewal holds the row locked: a provider that rotates refresh tokens takes each
    one once, so two calls renewing together would have the second refused. Whoever
    waits on the lock finds the set already renewed and uses it."""
    auth = open_auth(row, settings)
    if row.auth_kind != "oauth":
        return auth
    tokens = _tokens(auth.token)
    if not expiring(tokens):
        return Auth(kind="bearer", token=str(tokens.get("access_token") or ""))
    if uow_factory is None:
        try:
            tokens = await _renew(tokens, settings)
        except OAuthError as exc:
            raise ValueError(f"the connector's sign-in could not be renewed: {exc}") from exc
        return Auth(kind="bearer", token=str(tokens.get("access_token") or ""))
    failed: OAuthError | None = None
    async with uow_factory.transaction() as uow:
        locked = await uow.connectors.get(row.id, for_update=True)
        if locked is None:
            raise ValueError("the connector was removed")
        tokens = _tokens(open_secret(locked, settings))
        if expiring(tokens):
            try:
                tokens = await _renew(tokens, settings)
            except OAuthError as exc:
                failed = exc
                await uow.connectors.update(
                    row.id, {"status": "error", "last_error": f"sign-in ran out: {exc}"}
                )
            else:
                await uow.connectors.update(
                    row.id, seal_secret(locked, json.dumps(tokens), settings)
                )
    if failed is not None:
        raise ValueError(f"the connector's sign-in could not be renewed: {failed}") from failed
    return Auth(kind="bearer", token=str(tokens.get("access_token") or ""))


def _tokens(sealed: str) -> dict[str, Any]:
    try:
        tokens: dict[str, Any] = json.loads(sealed)
    except ValueError as exc:
        raise ValueError("the connector's sign-in is unreadable; reconnect it") from exc
    return tokens


RENEW_TIMEOUT_S = 10.0
"""How long a renewal may take. It runs with the connector's row locked and a pooled
connection held, so a slow token endpoint must not hold them for long."""


async def _renew(tokens: dict[str, Any], settings: Settings) -> dict[str, Any]:
    async with http_client(settings) as http:
        http.timeout = httpx.Timeout(RENEW_TIMEOUT_S)
        return await refresh(tokens, settings, http)


class CallArgs(BaseModel):
    connector: str = Field(min_length=1, max_length=40)
    tool: str = Field(min_length=1, max_length=200)
    arguments: dict[str, Any] = Field(default_factory=dict)


class CallResult(BaseModel):
    ok: bool
    error: str | None = None
    text: str = ""
    is_error: bool = False
    connector: str = ""
    tool: str = ""


def build(
    settings: Settings, uow_factory: UnitOfWorkFactory | None, open_session: Connect = connect
) -> tuple[ToolDef, Any]:
    async def call(ctx: ToolContext, args: Any) -> CallResult:
        typed: CallArgs = args
        base = {"connector": typed.connector, "tool": typed.tool}
        if uow_factory is None:
            return CallResult(ok=False, error="this gateway was built without connectors", **base)
        async with uow_factory() as uow:
            row = await uow.connectors.by_name(uuid.UUID(ctx.organization_id), typed.connector)
        if row is None or not row.enabled:
            return CallResult(ok=False, error=f"there is no connector {typed.connector!r}", **base)
        # A built-in connector's address is `native://…`; the allowlist judges where it
        # really goes — before any token is renewed, so a blocked host is sent nothing at
        # all. Only opening the token is answered as a token that could not be opened.
        try:
            where = (
                address_for(row.url, open_auth(row, settings)) if is_native(row.url) else row.url
            )
        except (VaultUnavailableError, ValueError) as exc:
            return CallResult(ok=False, error=str(exc).splitlines()[0], **base)
        except Exception:
            return CallResult(ok=False, error="the connector's token could not be opened", **base)
        refused = refusal(await org_policy(uow_factory, ctx), where)
        if refused:
            await record_block(uow_factory, ctx, where, "connector.call@1")
            return CallResult(ok=False, error=refused, **base)
        try:
            auth = await usable_auth(row, settings, uow_factory)
        except (VaultUnavailableError, ValueError) as exc:
            return CallResult(ok=False, error=str(exc).splitlines()[0], **base)
        except Exception:
            return CallResult(ok=False, error="the connector's token could not be opened", **base)
        try:
            async with open_session(row.url, auth) as session:
                result = await session.call_tool(typed.tool, typed.arguments)
        except MCPError as exc:
            return CallResult(ok=False, error=str(exc), **base)
        finally:
            del auth
        text, failed = result_text(result)
        return CallResult(ok=True, text=text, is_error=failed, **base)

    definition = ToolDef(
        name="connector.call",
        version=1,
        args_model=CallArgs,
        result_model=CallResult,
        capabilities=EffectCapabilities(
            mutates_external_state=True, max_blast_radius=BlastRadius.REVERSIBLE
        ),
        recovery_policy=RecoveryPolicy.MANUAL,
        timeout_s=90,
        max_retries=0,
    )
    return definition, call


def register(
    registry: ToolRegistry, settings: Settings, uow_factory: UnitOfWorkFactory | None = None
) -> None:
    definition, fn = build(settings, uow_factory)
    registry.register(definition, fn)
