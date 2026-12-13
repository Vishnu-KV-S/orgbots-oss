"""Built-in connectors — apps Orgbots speaks to itself, behind the MCP interface.

Most apps are connected as MCP servers their makers run (`gateway.mcp`). Some that
people need every day have none an agent can use as they are — a company's own mailbox
over IMAP, Gmail, Outlook, Teams, Slack, Telegram — so the runtime speaks their APIs
itself. To the rest of the runtime a built-in connector is an MCP server like any
other: its address is `native://<kind>`, `connect()` hands back a `NativeSession` with
the same `list_tools` and `call_tool`, and its tools carry the same `readOnlyHint` the
bot's gate reads. A read runs; a send, a post or a change asks the person first unless
they allowed it — exactly as for GitHub's own server.

**Its credentials stay in the gateway.** A session is opened with the connector's
sealed secret already opened (`Auth`): an OAuth access token, a bot token, or a login
(a mailbox's address and app password, as JSON). Each call is made here and dropped;
nothing reaches a run's state or the model but the answer.

**Its network calls are the egress-checked ones** (`gateway.egress`): HTTPS through
`public_client`, and a mailbox's IMAP and SMTP host resolved to a public address before
a socket opens — the host is a person's choice, like an MCP server's address.
"""

from __future__ import annotations

import importlib
import json
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Any

import httpx

from runtime.gateway.egress import public_client
from runtime.gateway.mcp import Auth, MCPError
from runtime.settings import get_settings

SCHEME = "native://"
RESULT_CHARS = 40_000

_KINDS: dict[str, str] = {
    "mail": "mail",
    "gmail": "google",
    "google-calendar": "google",
    "google-drive": "google",
    "outlook-mail": "microsoft",
    "outlook-calendar": "microsoft",
    "onedrive": "microsoft",
    "teams": "microsoft",
    "slack": "chat",
    "telegram": "chat",
    "discord": "chat",
    "whatsapp": "chat",
    "webhook": "chat",
}
"""`native://<kind>` → the module under `gateway.native` that speaks it."""


class NativeError(Exception):
    """A call the app refused or could not answer. Becomes the tool's error text."""


_HOSTS = {
    "gmail": "https://gmail.googleapis.com",
    "google-calendar": "https://www.googleapis.com",
    "google-drive": "https://www.googleapis.com",
    "outlook-mail": "https://graph.microsoft.com",
    "outlook-calendar": "https://graph.microsoft.com",
    "onedrive": "https://graph.microsoft.com",
    "teams": "https://graph.microsoft.com",
    "slack": "https://slack.com",
    "telegram": "https://api.telegram.org",
    "discord": "https://discord.com",
    "whatsapp": "https://graph.facebook.com",
}


def address_for(url: str, auth: Auth) -> str:
    """Where a built-in connector really goes, for the organization's network allowlist:
    the app's API, or for a mailbox and a webhook the address in their login."""
    name = kind_of(url)
    if name in _HOSTS:
        return _HOSTS[name]
    try:
        fields = json.loads(auth.token or "{}")
    except ValueError:
        fields = {}
    if name == "webhook":
        return str(fields.get("url") or url)
    if name == "mail":
        from runtime.gateway.native.mail import settings_for

        try:
            return "https://" + str(settings_for(fields)["imap_host"])
        except NativeError:
            return url
    return url


def is_native(url: str) -> bool:
    return url.startswith(SCHEME)


def kind_of(url: str) -> str:
    return url[len(SCHEME) :].strip("/").lower()


def tool(
    name: str,
    description: str,
    properties: dict[str, dict[str, Any]] | None = None,
    required: tuple[str, ...] = (),
    *,
    read_only: bool = False,
) -> dict[str, Any]:
    """A tool as `tools/list` describes one."""
    return {
        "name": name,
        "description": description,
        "inputSchema": {
            "type": "object",
            "properties": properties or {},
            "required": list(required),
        },
        "annotations": {"readOnlyHint": read_only},
    }


def text_result(value: Any, *, error: bool = False) -> dict[str, Any]:
    """A `tools/call` result: text, or JSON for anything else, cut to a size a prompt
    can carry."""
    text = (
        value
        if isinstance(value, str)
        else json.dumps(value, ensure_ascii=False, default=str, indent=1)
    )
    if len(text) > RESULT_CHARS:
        text = text[:RESULT_CHARS] + "\n… (cut)"
    return {"content": [{"type": "text", "text": text}], "isError": error}


@dataclass
class Call:
    """What a module's handler gets: the arguments and an HTTP helper holding the
    credentials, so a handler never touches a token itself."""

    args: dict[str, Any]
    auth: Auth
    http: httpx.AsyncClient

    def arg(self, key: str, default: Any = None) -> Any:
        value = self.args.get(key, default)
        return default if value in (None, "") else value

    def need(self, key: str) -> Any:
        value = self.args.get(key)
        if value in (None, "", []):
            raise NativeError(f"`{key}` is required")
        return value

    def login(self) -> dict[str, Any]:
        """A login connector's fields (`mail`, `whatsapp`, `webhook`)."""
        try:
            fields = json.loads(self.auth.token or "{}")
        except ValueError as exc:
            raise NativeError(
                "this connector's saved login is unreadable; connect it again"
            ) from exc
        if not isinstance(fields, dict):
            raise NativeError("this connector's saved login is unreadable; connect it again")
        return fields

    async def api(
        self,
        method: str,
        url: str,
        *,
        headers: dict[str, str] | None = None,
        auth_header: str | None = None,
        **kwargs: Any,
    ) -> Any:
        """A JSON API call with the connector's token as a bearer (or `auth_header`, or
        none when it is ""), its error said in the app's own words."""
        # No `auth_header`: the token as a bearer. An empty one: no Authorization at all —
        # a webhook's address is not the app the token is for.
        sent = dict(headers or {})
        if auth_header is None:
            sent["Authorization"] = f"Bearer {self.auth.token}"
        elif auth_header:
            sent["Authorization"] = auth_header
        try:
            response = await self.http.request(method, url, headers=sent, **kwargs)
        except httpx.HTTPError as exc:
            raise NativeError(f"could not reach the app ({type(exc).__name__})") from exc
        if response.status_code in (401, 403):
            raise NativeError(
                f"the app refused the call ({response.status_code}: {_said(response)}); "
                "reconnect it, or check what it was allowed to do"
            )
        if response.status_code >= 400:
            raise NativeError(f"the app answered {response.status_code}: {_said(response)}")
        if not response.content:
            return {}
        if "json" in response.headers.get("content-type", ""):
            return response.json()
        return response.content


def _said(response: httpx.Response) -> str:
    try:
        body = response.json()
    except ValueError:
        return " ".join(response.text.split())[:300] or response.reason_phrase
    error = body.get("error") if isinstance(body, dict) else None
    if isinstance(error, dict):
        return str(error.get("message") or error.get("code") or error)[:300]
    if isinstance(body, dict) and body.get("description"):
        return str(body["description"])[:300]
    return str(error or body)[:300]


Handler = Callable[[Call], Awaitable[Any]]


@dataclass(frozen=True, slots=True)
class Kind:
    """One built-in connector: its tools, their handlers, and the check that its
    credentials work, run when it is connected."""

    title: str
    tools: list[dict[str, Any]]
    handlers: dict[str, Handler]
    check: Handler


def _kind(name: str) -> Kind:
    module = _KINDS.get(name)
    if module is None:
        raise MCPError(f"there is no built-in connector {name!r}")
    kinds: dict[str, Kind] = importlib.import_module(f"runtime.gateway.native.{module}").KINDS
    return kinds[name]


class NativeSession:
    """`MCPClient`'s interface over a built-in connector. Entering checks the
    credentials, so connecting with a wrong password fails where the person is."""

    def __init__(
        self, url: str, auth: Auth, *, transport: httpx.AsyncBaseTransport | None = None
    ) -> None:
        self._name = kind_of(url)
        self._auth = auth
        self._transport = transport
        self._http: httpx.AsyncClient | None = None
        self.kind = _kind(self._name)
        self.server: dict[str, Any] = {"name": f"Orgbots {self.kind.title}"}

    async def __aenter__(self) -> NativeSession:
        if self._transport is not None:
            self._http = httpx.AsyncClient(transport=self._transport, timeout=60.0, trust_env=False)
        else:
            self._http = public_client(
                allow_private=get_settings().egress_allow_private, timeout=60.0
            )
        try:
            await self.kind.check(Call({}, self._auth, self._http))
        except NativeError as exc:
            await self._http.aclose()
            raise MCPError(str(exc)) from exc
        except BaseException:
            await self._http.aclose()
            raise
        return self

    async def __aexit__(self, *exc: object) -> None:
        if self._http is not None:
            await self._http.aclose()

    async def list_tools(self) -> list[dict[str, Any]]:
        return list(self.kind.tools)

    async def call_tool(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        assert self._http is not None
        handler = self.kind.handlers.get(name)
        if handler is None:
            return text_result(f"{self._name} has no tool {name!r}", error=True)
        try:
            return text_result(await handler(Call(dict(arguments or {}), self._auth, self._http)))
        except NativeError as exc:
            return text_result(str(exc), error=True)
