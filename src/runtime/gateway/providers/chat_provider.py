"""The chat-completions provider — OpenAI's API, and every vendor that speaks it.

OpenAI, Google Gemini, xAI, Mistral, Groq, OpenRouter, Together, Fireworks, Perplexity,
Moonshot, Qwen and a local Ollama all answer `POST {base_url}/chat/completions` with the
same request and the same `choices[0].message.content`, so one provider serves them
all, configured by the `LLMProvider` entry in `domain.platform.LLM_PROVIDERS`. It is
spoken with httpx rather than a vendor SDK: the request this runtime makes is one system
block, one user turn (images first) and a text answer, and that much of the protocol is
small and has not changed in years.

**What it gives up against the Messages provider.** No server-side schema enforcement —
vendors differ on `json_schema` strictness, so the schema goes into the system prompt as
it does for DeepSeek (`SCHEMA_INSTRUCTION`), with `response_format: json_object` where
the vendor honours it. No server-side search, so `server_searches` is always zero and a
bot searches through the tool gateway like every other effect. Effort is read only where
the vendor has a dial (`reasoning_effort`); elsewhere it is accepted and ignored.

**A customer's own server is not the platform's.** On a hosted runtime a customer may
point `custom` or `ollama` at an address of their choosing, and a model call that could
reach `169.254.169.254` would read the cloud's metadata into a bot's answer. A base URL
that did not come from the operator therefore goes through the egress guard
(`gateway.egress`), exactly like `web.fetch`.
"""

from __future__ import annotations

import copy
import json
from collections import OrderedDict
from dataclasses import dataclass, field
from typing import Any

import httpx

from runtime.domain.enums import TrustLevel
from runtime.domain.errors import MissingCredentials, ModelCallNotAllowed, ProviderUnavailable
from runtime.domain.platform import LLMProvider
from runtime.domain.specs import ModelProfile
from runtime.gateway.egress import check_url, public_client
from runtime.gateway.models import ModelRequest, ModelResponse
from runtime.gateway.providers.anthropic_provider import (
    SCHEMA_INSTRUCTION,
    SCHEMA_REMINDER,
    STREAM_ABOVE_TOKENS,
    schema_text,
)
from runtime.gateway.streaming import TEXT_SINK
from runtime.observability.logging import get_logger

log = get_logger("gateway.chat")

TIMEOUT = httpx.Timeout(connect=15.0, read=600.0, write=60.0, pool=15.0)
MAX_CLIENTS = 64

REASONING_EFFORT = {"low": "low", "medium": "medium", "high": "high", "max": "high"}
"""`reasoning_effort` where a vendor reads it (OpenAI, Gemini): this runtime's four
efforts onto their three."""

NO_JSON_MODE = frozenset({"perplexity"})
"""Vendors that refuse `response_format: json_object` rather than ignore it."""


@dataclass
class ChatProvider:
    """One vendor's chat-completions endpoint."""

    spec: LLMProvider
    api_key: str | None = None
    base_url: str | None = None
    trusted_url: bool = True
    """Whether `base_url` is the operator's (the catalog's, or set in the environment or
    by a platform admin) rather than a customer's — only an untrusted one is held to
    public addresses."""
    transport: httpx.AsyncBaseTransport | None = None
    """A test's mock transport; None is the network."""
    _clients: OrderedDict[tuple[str, bool], httpx.AsyncClient] = field(
        default_factory=OrderedDict, repr=False
    )
    calls: int = 0
    name: str = ""

    def __post_init__(self) -> None:
        self.name = self.spec.name

    @property
    def url(self) -> str:
        return (self.base_url or self.spec.base_url).rstrip("/")

    def bound(
        self,
        secret: str | None,
        *,
        fingerprint: str = "",
        base_url: str | None = None,
        trusted_url: bool = True,
    ) -> ChatProvider:
        """This provider with an organization's key (and base URL) for one call. A copy,
        never a change to the shared instance: two organizations' calls in flight at
        once must each go out on their own key."""
        twin = copy.copy(self)
        if secret is not None:
            twin.api_key = secret
        if base_url:
            twin.base_url = base_url
            twin.trusted_url = trusted_url
            if not trusted_url:
                # A customer's own server gets the customer's own key or none — never
                # the one this provider resolved from the environment, the operator's.
                twin.api_key = secret
        return twin

    def _client(self) -> httpx.AsyncClient:
        key = (self.url, self.trusted_url)
        client = self._clients.get(key)
        if client is not None:
            self._clients.move_to_end(key)
            return client
        if self.transport is not None:
            client = httpx.AsyncClient(transport=self.transport, timeout=TIMEOUT)
        elif self.trusted_url:
            client = httpx.AsyncClient(timeout=TIMEOUT, trust_env=False)
        else:
            client = public_client(timeout=TIMEOUT)
        self._clients[key] = client
        while len(self._clients) > MAX_CLIENTS:
            self._clients.popitem(last=False)
        return client

    def _headers(self) -> dict[str, str]:
        headers = {"content-type": "application/json"}
        if self.spec.auth != "none":
            if not self.api_key:
                raise MissingCredentials(
                    f"no {self.spec.label} key is set. Add one under Settings → AI providers "
                    "(or ask the platform's admin to)."
                )
            headers["authorization"] = f"Bearer {self.api_key}"
        if self.spec.name == "openrouter":
            headers["x-title"] = "Orgbots"
        return headers

    def _body(self, profile: ModelProfile, req: ModelRequest) -> dict[str, Any]:
        if req.images and not self.spec.vision:
            raise ModelCallNotAllowed(
                f"{self.spec.label} model {profile.model!r} cannot read images; pick a "
                "vision-capable model for this agent"
            )
        system = req.system or ""
        text = req.prompt
        schema = req.metadata.get("json_schema")
        if schema is not None:
            instruction = SCHEMA_INSTRUCTION.format(schema=schema_text(schema))
            if system and req.metadata.get("schema_first"):
                # Ahead of the caller's instructions, where every caller that answers in
                # this schema shares it as a prefix (`anthropic_provider`).
                system = f"{instruction}\n\n{system}"
            else:
                system = f"{system}\n\n{instruction}" if system else instruction
            text += SCHEMA_REMINDER.format()
        content: str | list[dict[str, Any]] = text
        if req.images:
            content = [
                {
                    "type": "image_url",
                    "image_url": {"url": f"data:{img.media_type};base64,{img.data}"},
                }
                for img in req.images
            ] + [{"type": "text", "text": text}]
        messages: list[dict[str, Any]] = []
        if system:
            messages.append({"role": "system", "content": system})
        messages.append({"role": "user", "content": content})
        max_tokens = req.max_output_tokens or profile.max_output_tokens
        body: dict[str, Any] = {"model": profile.model, "messages": messages}
        if self.spec.name == "openai":
            # OpenAI's reasoning models refuse `max_tokens`; every model takes this.
            body["max_completion_tokens"] = max_tokens
        else:
            body["max_tokens"] = max_tokens
        if len(self.spec.efforts) > 1 and profile.effort:
            body["reasoning_effort"] = REASONING_EFFORT.get(profile.effort, "medium")
        elif profile.temperature:
            body["temperature"] = profile.temperature
        if schema is not None and self.spec.name not in NO_JSON_MODE:
            body["response_format"] = {"type": "json_object"}
        return body

    async def complete(self, profile: ModelProfile, req: ModelRequest) -> ModelResponse:
        body = self._body(profile, req)
        headers = self._headers()
        url = f"{self.url}/chat/completions"
        if not self.trusted_url:
            try:
                check_url(url)
            except httpx.ConnectError as exc:
                raise ModelCallNotAllowed(str(exc)) from exc
        sink = TEXT_SINK.get()
        if sink is not None:
            sink.restart()
        max_tokens = body.get("max_tokens") or body.get("max_completion_tokens") or 0
        try:
            if sink is not None or max_tokens >= STREAM_ABOVE_TOKENS:
                text, usage = await self._stream(url, headers, body, sink)
            else:
                response = await self._client().post(url, headers=headers, json=body)
                self._raise_for(response)
                data = response.json()
                text = _content(data)
                usage = data.get("usage") or {}
        except httpx.TimeoutException as exc:
            raise ProviderUnavailable(f"{self.name} timed out") from exc
        except httpx.TransportError as exc:
            raise ProviderUnavailable(f"{self.name} connection error: {exc}") from exc
        self.calls += 1
        prompt_tokens = int(usage.get("prompt_tokens") or 0)
        output_tokens = int(usage.get("completion_tokens") or 0)
        cached = min(_cached_tokens(usage), prompt_tokens)
        return ModelResponse(
            text=text,
            provider=self.name,
            model=profile.model,
            # This protocol counts cache hits inside `prompt_tokens`; the ledger counts
            # them apart (`cache_read_tokens`), as the Messages protocol does.
            input_tokens=prompt_tokens - cached,
            output_tokens=output_tokens,
            # Priced on every prompt token, hits included: vendors on this protocol
            # discount a hit anywhere from half to nine tenths, and the ledger is what a
            # hosted plan's allowance is held against, so it errs high, as it always has.
            cost_cents=(
                prompt_tokens * profile.input_cents_per_mtok
                + output_tokens * profile.output_cents_per_mtok
            )
            // 1_000_000,
            trust=TrustLevel.UNTRUSTED,
            cache_read_tokens=cached,
        )

    async def _stream(
        self, url: str, headers: dict[str, str], body: dict[str, Any], sink: Any
    ) -> tuple[str, dict[str, Any]]:
        body = {**body, "stream": True, "stream_options": {"include_usage": True}}
        parts: list[str] = []
        usage: dict[str, Any] = {}
        async with self._client().stream("POST", url, headers=headers, json=body) as response:
            if response.status_code >= 400:
                await response.aread()
                self._raise_for(response)
            async for line in response.aiter_lines():
                if not line.startswith("data:"):
                    continue
                payload = line[5:].strip()
                if payload == "[DONE]":
                    break
                try:
                    chunk = json.loads(payload)
                except json.JSONDecodeError:
                    continue
                if chunk.get("usage"):
                    usage = chunk["usage"]
                for choice in chunk.get("choices") or ():
                    delta = (choice.get("delta") or {}).get("content")
                    if not delta:
                        continue
                    parts.append(delta)
                    if sink is not None:
                        try:
                            await sink.feed(delta)
                        except Exception as exc:  # a preview may not fail the call
                            log.warning("model.text_sink_failed", error=str(exc)[:200])
        return "".join(parts), usage

    def _raise_for(self, response: httpx.Response) -> None:
        if response.status_code < 400:
            return
        detail = _error_text(response)
        if response.status_code in (401, 403):
            raise MissingCredentials(f"{self.spec.label} refused the key: {detail}")
        if response.status_code == 429 or response.status_code >= 500:
            raise ProviderUnavailable(f"{self.name} {response.status_code}: {detail}")
        raise ModelCallNotAllowed(f"{self.name} {response.status_code}: {detail}")

    async def list_models(self) -> list[str]:
        """The model ids the key can use (`GET /models`) — how a key is tested."""
        url = f"{self.url}/models"
        if not self.trusted_url:
            check_url(url)
        response = await self._client().get(url, headers=self._headers())
        self._raise_for(response)
        data = response.json()
        items = data.get("data") if isinstance(data, dict) else data
        return sorted(str(m.get("id")) for m in items or () if isinstance(m, dict) and m.get("id"))


def _content(data: dict[str, Any]) -> str:
    choices = data.get("choices") or []
    if not choices:
        return ""
    message = choices[0].get("message") or {}
    content = message.get("content")
    if isinstance(content, list):
        return "".join(p.get("text", "") for p in content if isinstance(p, dict))
    return str(content or "")


def _error_text(response: httpx.Response) -> str:
    try:
        data = response.json()
    except ValueError:
        return response.text[:300]
    error = data.get("error") if isinstance(data, dict) else None
    if isinstance(error, dict):
        return str(error.get("message") or error)[:300]
    if isinstance(data, list) and data and isinstance(data[0], dict):
        return _error_text_of(data[0])
    return str(error or data)[:300]


def _error_text_of(item: dict[str, Any]) -> str:
    error = item.get("error")
    return str(error.get("message") if isinstance(error, dict) else error or item)[:300]


def _cached_tokens(usage: dict[str, Any]) -> int:
    """Prompt tokens served from the vendor's cache, under whichever name it reports
    them: OpenAI's `prompt_tokens_details.cached_tokens` (most vendors on this protocol)
    or DeepSeek's `prompt_cache_hit_tokens`."""
    details = usage.get("prompt_tokens_details") or {}
    found = details.get("cached_tokens") if isinstance(details, dict) else None
    if found is None:
        found = usage.get("prompt_cache_hit_tokens")
    try:
        return max(0, int(found or 0))
    except (TypeError, ValueError):
        return 0
