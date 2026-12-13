""" "Connect with …" — OAuth 2.1 with PKCE, for connectors.

A person connects an app by signing in to it, not by pasting a token: the browser goes
to the provider, the person approves what the connector asks for, and comes back to
`/v1/connectors/oauth/callback` with a code this module trades for tokens. The tokens
are sealed with the connector (`builtin.connectors.seal_secret`) and refreshed here
before a call when they are about to run out, so an agent's mail does not stop working
an hour after it was connected.

**Two kinds of provider.**

- **Ours** (`google`, `microsoft`, `slack`): the built-in connectors' providers, with an
  OAuth client the runtime's admin registered (`Settings`), each connector asking for
  only its own scopes.
- **`mcp`**: a hosted MCP server that does sign-in the way the MCP authorization spec
  says — it names its authorization server (RFC 9728 protected-resource metadata), which
  publishes its endpoints (RFC 8414) and registers clients itself (RFC 7591). Nothing is
  set up in advance: Linear, Notion, Atlassian and the rest connect in one click.

Every request here goes through `public_client` (`gateway.egress`): an MCP server's
address, and the endpoints it points at, are someone else's choice.
"""

from __future__ import annotations

import base64
import datetime as dt
import hashlib
import json
import secrets
import time
from dataclasses import dataclass, field
from typing import Any
from urllib.parse import urlencode, urlparse

import httpx

from runtime.gateway.egress import public_client
from runtime.settings import Settings

AUTHORIZATION_TTL = dt.timedelta(minutes=15)
"""How long a sign-in may take between leaving for the provider and coming back."""

REFRESH_EARLY_S = 120
"""Refresh a token this long before it runs out, not after a call has failed with it."""

ASSUMED_LIFETIME_S = 3600
"""How long a renewed token is taken to last when the renewal doesn't say: the common
hour. Assuming forever would never renew it again once it had been renewed once."""

CLIENT_NAME = "Orgbots"


class OAuthError(Exception):
    """A sign-in that could not start or finish. Said to the person, as it is."""


@dataclass(frozen=True, slots=True)
class Endpoints:
    authorize_url: str
    token_url: str
    registration_url: str = ""
    scopes: tuple[str, ...] = ()
    resource: str = ""
    """RFC 8707: the MCP server's address, sent with the authorization and the token
    requests so a token is good for it and nothing else."""
    extra: dict[str, str] = field(default_factory=dict)
    """Parameters a provider wants on its authorize link (Google's `access_type`)."""
    scope_param: str = "scope"
    """Slack asks for a person's own token with `user_scope`."""


def callback_url(settings: Settings) -> str:
    """Where every provider sends the browser back: through the UI's proxy to the API,
    as the sign-in callbacks are (`api.auth`)."""
    return f"{settings.ui_url.rstrip('/')}/rt/v1/connectors/oauth/callback"


# --- our providers -------------------------------------------------------------------------


def client_for(provider: str, settings: Settings) -> tuple[str, str]:
    """The runtime's own OAuth client for one of our providers, or ("", "") unset."""
    if provider == "google":
        return settings.google_client_id, settings.google_client_secret
    if provider == "microsoft":
        return settings.microsoft_client_id, settings.microsoft_client_secret
    if provider == "slack":
        return settings.slack_client_id, settings.slack_client_secret
    return "", ""


SETUP_HELP = {
    "google": "set RUNTIME_GOOGLE_CLIENT_ID and RUNTIME_GOOGLE_CLIENT_SECRET (a Google Cloud "
    "OAuth client, with {callback} as a redirect URI and the Gmail, Calendar and Drive APIs "
    "turned on)",
    "microsoft": "set RUNTIME_MICROSOFT_CLIENT_ID and RUNTIME_MICROSOFT_CLIENT_SECRET (a "
    "Microsoft Entra app registration with {callback} as its redirect URI)",
    "slack": "set RUNTIME_SLACK_CLIENT_ID and RUNTIME_SLACK_CLIENT_SECRET (a Slack app with "
    "{callback} as a redirect URL)",
}
"""What an admin does to turn a provider on — for the README and the server's log, never
for a person in the app, who cannot act on setting names and addresses."""


def not_ready(title: str) -> str:
    """What a person is told about an app whose sign-in this server has not turned on."""
    return (
        f"Signing in to {title} isn't turned on for this server yet. Ask your admin to turn "
        "it on; until then, your agents can't use it."
    )


def ready(provider: str, settings: Settings) -> bool:
    return provider == "mcp" or all(client_for(provider, settings))


def endpoints_for(provider: str, scopes: tuple[str, ...], settings: Settings) -> Endpoints:
    if provider == "google":
        return Endpoints(
            authorize_url="https://accounts.google.com/o/oauth2/v2/auth",
            token_url="https://oauth2.googleapis.com/token",  # noqa: S106  a URL, not a secret
            scopes=scopes,
            # A refresh token, every time: Google gives one only with consent shown.
            extra={"access_type": "offline", "prompt": "consent", "include_granted_scopes": "true"},
        )
    if provider == "microsoft":
        tenant = settings.microsoft_tenant or "common"
        base = f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0"
        return Endpoints(
            authorize_url=f"{base}/authorize",
            token_url=f"{base}/token",
            scopes=("offline_access", "User.Read", *scopes),
            extra={"prompt": "select_account"},
        )
    if provider == "slack":
        return Endpoints(
            authorize_url="https://slack.com/oauth/v2/authorize",
            token_url="https://slack.com/api/oauth.v2.access",  # noqa: S106  a URL, not a secret
            scopes=scopes,
            scope_param="user_scope",
        )
    raise OAuthError(f"no provider {provider!r}")


# --- MCP servers that sign in themselves ----------------------------------------------------


async def discover(url: str, http: httpx.AsyncClient) -> Endpoints:
    """An MCP server's authorization endpoints: from the protected-resource metadata it
    names (a 401's `WWW-Authenticate`, or the well-known address), then its authorization
    server's metadata — or, for a server of the spec's first version, its own origin's."""
    parsed = urlparse(url)
    origin = f"{parsed.scheme}://{parsed.netloc}"
    path = parsed.path.rstrip("/")
    resource_meta: dict[str, Any] = {}
    candidates: list[str] = []
    try:
        probe = await http.post(
            url,
            json={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
            headers={"Accept": "application/json, text/event-stream"},
        )
        challenge = probe.headers.get("www-authenticate", "")
        marker = 'resource_metadata="'
        if marker in challenge:
            candidates.append(challenge.split(marker, 1)[1].split('"', 1)[0])
    except httpx.HTTPError as exc:
        raise OAuthError(f"could not reach {parsed.netloc} ({type(exc).__name__})") from exc
    candidates += [
        f"{origin}/.well-known/oauth-protected-resource{path}",
        f"{origin}/.well-known/oauth-protected-resource",
    ]
    for candidate in dict.fromkeys(candidates):
        found = await _json(http, candidate)
        if found.get("authorization_servers"):
            resource_meta = found
            break
    issuer = str((resource_meta.get("authorization_servers") or [origin])[0]).rstrip("/")
    meta = await _server_metadata(http, issuer)
    if not meta.get("authorization_endpoint") or not meta.get("token_endpoint"):
        if resource_meta:
            raise OAuthError(f"{issuer} publishes no sign-in endpoints")
        # The spec's first version: the server is its own authorization server, at the
        # default paths when it publishes nothing.
        meta = {
            "authorization_endpoint": f"{origin}/authorize",
            "token_endpoint": f"{origin}/token",
            "registration_endpoint": f"{origin}/register",
            **meta,
        }
    if "S256" not in (meta.get("code_challenge_methods_supported") or ["S256"]):
        raise OAuthError(f"{issuer} does not support PKCE, which a safe sign-in needs")
    return Endpoints(
        authorize_url=str(meta["authorization_endpoint"]),
        token_url=str(meta["token_endpoint"]),
        registration_url=str(meta.get("registration_endpoint") or ""),
        scopes=tuple(str(s) for s in resource_meta.get("scopes_supported") or ()),
        resource=str(resource_meta.get("resource") or url),
    )


async def _server_metadata(http: httpx.AsyncClient, issuer: str) -> dict[str, Any]:
    parsed = urlparse(issuer)
    origin = f"{parsed.scheme}://{parsed.netloc}"
    path = parsed.path.rstrip("/")
    for candidate in (
        f"{origin}/.well-known/oauth-authorization-server{path}",
        f"{origin}/.well-known/openid-configuration{path}",
        f"{issuer}/.well-known/openid-configuration",
        f"{origin}/.well-known/oauth-authorization-server",
    ):
        found = await _json(http, candidate)
        if found.get("authorization_endpoint"):
            return found
    return {}


async def _json(http: httpx.AsyncClient, url: str) -> dict[str, Any]:
    try:
        response = await http.get(url, headers={"Accept": "application/json"})
    except httpx.HTTPError:
        return {}
    if response.status_code != 200:
        return {}
    try:
        body = response.json()
    except ValueError:
        return {}
    return body if isinstance(body, dict) else {}


async def register(
    endpoints: Endpoints, redirect_uri: str, http: httpx.AsyncClient
) -> tuple[str, str]:
    """A client for this runtime at the server's authorization server (RFC 7591): a
    public one, PKCE in place of a secret, unless the server insists on a secret."""
    if not endpoints.registration_url:
        raise OAuthError(
            "this server does not register apps itself; it needs a token instead — add it by "
            "address with the token its makers give you"
        )
    try:
        response = await http.post(
            endpoints.registration_url,
            json={
                "client_name": CLIENT_NAME,
                "redirect_uris": [redirect_uri],
                "grant_types": ["authorization_code", "refresh_token"],
                "response_types": ["code"],
                "token_endpoint_auth_method": "none",
            },
        )
    except httpx.HTTPError as exc:
        raise OAuthError(f"could not register with the server ({type(exc).__name__})") from exc
    if response.status_code >= 400:
        raise OAuthError(f"the server would not register Orgbots: {_said(response)}")
    body = response.json()
    if not body.get("client_id"):
        raise OAuthError("the server registered Orgbots without a client id")
    return str(body["client_id"]), str(body.get("client_secret") or "")


# --- the flow --------------------------------------------------------------------------------


def pkce() -> tuple[str, str]:
    """A verifier and its S256 challenge."""
    verifier = secrets.token_urlsafe(48)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=")
    return verifier, challenge.decode()


def authorize_link(
    endpoints: Endpoints, *, client_id: str, redirect_uri: str, state: str, challenge: str
) -> str:
    params: dict[str, str] = {
        "response_type": "code",
        "client_id": client_id,
        "redirect_uri": redirect_uri,
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
        **endpoints.extra,
    }
    if endpoints.scopes:
        params[endpoints.scope_param] = (
            "," if endpoints.scope_param == "user_scope" else " "
        ).join(endpoints.scopes)
    if endpoints.resource:
        params["resource"] = endpoints.resource
    joiner = "&" if "?" in endpoints.authorize_url else "?"
    return endpoints.authorize_url + joiner + urlencode(params)


async def exchange(
    *,
    provider: str,
    token_url: str,
    code: str,
    verifier: str,
    redirect_uri: str,
    client_id: str,
    client_secret: str,
    resource: str = "",
    http: httpx.AsyncClient,
) -> dict[str, Any]:
    """The code for a token set: what is sealed with the connector."""
    form = {
        "grant_type": "authorization_code",
        "code": code,
        "redirect_uri": redirect_uri,
        "client_id": client_id,
        "code_verifier": verifier,
    }
    if client_secret:
        form["client_secret"] = client_secret
    if resource:
        form["resource"] = resource
    body = await _token_call(http, token_url, form)
    tokens = _normalize(provider, body)
    return {
        **tokens,
        "provider": provider,
        "token_url": token_url,
        "client_id": client_id,
        # Our providers' secrets come from settings at refresh time; a server's own
        # client's secret (rare: most register us as public) has to be kept.
        "client_secret": client_secret if provider == "mcp" else "",
        "resource": resource,
    }


def expiring(tokens: dict[str, Any], now: float | None = None) -> bool:
    expires = tokens.get("expires_at")
    if not expires:
        return False
    return float(expires) - REFRESH_EARLY_S <= (now or time.time())


async def refresh(
    tokens: dict[str, Any], settings: Settings, http: httpx.AsyncClient
) -> dict[str, Any]:
    """A fresh access token from the refresh token. The refresh token itself is kept
    unless the provider rotates it."""
    if not tokens.get("refresh_token"):
        raise OAuthError(
            "the sign-in has run out and the app gave no way to renew it; reconnect it"
        )
    provider = str(tokens.get("provider") or "mcp")
    client_id, client_secret = (
        (str(tokens.get("client_id") or ""), str(tokens.get("client_secret") or ""))
        if provider == "mcp"
        else client_for(provider, settings)
    )
    form = {
        "grant_type": "refresh_token",
        "refresh_token": str(tokens["refresh_token"]),
        "client_id": client_id,
    }
    if client_secret:
        form["client_secret"] = client_secret
    if tokens.get("resource"):
        form["resource"] = str(tokens["resource"])
    body = await _token_call(http, str(tokens["token_url"]), form)
    fresh = _normalize(provider, body)
    # A renewal without `expires_in` says nothing of when the new token runs out; the
    # old `expires_at` has passed, and keeping it would renew on every call — and
    # dropping it would never renew again. The common hour is assumed.
    expires = fresh["expires_at"] or time.time() + ASSUMED_LIFETIME_S
    return {**tokens, **{k: v for k, v in fresh.items() if v}, "expires_at": expires}


async def _token_call(http: httpx.AsyncClient, url: str, form: dict[str, str]) -> dict[str, Any]:
    try:
        response = await http.post(url, data=form, headers={"Accept": "application/json"})
    except httpx.HTTPError as exc:
        raise OAuthError(f"could not reach the sign-in server ({type(exc).__name__})") from exc
    if response.status_code >= 400:
        raise OAuthError(f"the sign-in server refused: {_said(response)}")
    try:
        body: dict[str, Any] = response.json()
    except ValueError as exc:
        raise OAuthError("the sign-in server did not answer in JSON") from exc
    if body.get("ok") is False:  # Slack's way of saying no
        raise OAuthError(f"Slack refused: {body.get('error')}")
    return body


def _normalize(provider: str, body: dict[str, Any]) -> dict[str, Any]:
    if provider == "slack":
        # A person's own token comes under `authed_user`; the app's bot token is not used.
        body = body.get("authed_user") or {}
    access = str(body.get("access_token") or "")
    if not access:
        raise OAuthError("the sign-in server sent no access token")
    expires_in = body.get("expires_in")
    return {
        "access_token": access,
        "refresh_token": str(body.get("refresh_token") or ""),
        "expires_at": time.time() + float(expires_in) if expires_in else None,
        "scope": str(body.get("scope") or ""),
    }


def _said(response: httpx.Response) -> str:
    try:
        body = response.json()
        return str(body.get("error_description") or body.get("error") or body)[:300]
    except ValueError:
        return " ".join(response.text.split())[:300] or response.reason_phrase


def http_client(settings: Settings) -> httpx.AsyncClient:
    return public_client(allow_private=settings.egress_allow_private, timeout=30.0)


def new_state() -> str:
    return secrets.token_urlsafe(32)


def sealed_flow(verifier: str, client_id: str, client_secret: str, endpoints: Endpoints) -> str:
    """What finishing a sign-in needs, as the JSON sealed in its authorization row."""
    return json.dumps(
        {
            "verifier": verifier,
            "client_id": client_id,
            "client_secret": client_secret,
            "token_url": endpoints.token_url,
            "resource": endpoints.resource,
        }
    )
