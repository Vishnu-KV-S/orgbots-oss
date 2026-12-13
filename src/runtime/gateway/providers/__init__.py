"""Model providers.

**Every vendor in `domain.platform.LLM_PROVIDERS` is registered**, whether or not a key
is set for it: which vendors may see an organization's prompts is now the keys its admins
(or the platform's) have saved and the models its catalog offers, not this file. A
provider with no key refuses the call with `MissingCredentials` naming where to add one.
The history below is why DeepSeek is configured the way it is.

Kept in a subpackage so `runtime.gateway.models` — which every actor imports
transitively — does not pull the Messages SDK into a process that only needs the
echo provider. The tests, the CLI and the migration path all care about that.

`build_providers()` is the one place a provider is chosen, and it is deliberately
not configurable per actor: an actor names a *profile*, the profile names a
provider string, and this maps that string to an implementation. An actor that
could name a client could name an unaudited one.

**Two names, and `anthropic` is not one of them.** `deepseek` and `fake` are what a
profile may resolve to. `AnthropicProvider` is still imported and still does the
work — it is the Messages client `DeepSeekProvider` subclasses, and DeepSeek's
server-side search is that class's pause-and-continue loop driving an Anthropic
server-tool type — but it is no longer registered under a name of its own, so no
profile can route a call to `api.anthropic.com`. Putting it back is one line here
plus its entry in `DEFAULT_PROVIDER_CREDENTIALS`; leaving it out is what makes
"which vendor sees our prompts" answerable from this file alone.

That includes images. Bots' vision (`look`) sends a screenshot of a bot's screen to
`deepseek-flash`, the one model on this endpoint that reads them (`vision_models`);
an image addressed to any other DeepSeek model is refused before it is sent.
"""

from __future__ import annotations

import os
from typing import TYPE_CHECKING

from runtime.domain.platform import LLM_PROVIDERS
from runtime.gateway.models import EchoProvider, Provider
from runtime.observability.logging import get_logger
from runtime.settings import get_settings

VISION_MODELS = frozenset({"deepseek-flash"})
"""DeepSeek models that take image input (V4.1-Flash; `deepseek-v4-pro` does not)."""

if TYPE_CHECKING:  # pragma: no cover
    from runtime.domain.platform import LLMProvider
    from runtime.settings import Settings


def build_providers(settings: Settings | None = None) -> dict[str, Provider]:
    """Every provider this process can reach.

    The client is constructed lazily and its failure is not fatal: a developer
    running the deterministic actor and the test suite has no reason to need
    credentials, and a hard failure here would make `analytics` — the one actor that
    must never call a model — undeployable without an API key.
    """
    resolved = settings or get_settings()
    providers: dict[str, Provider] = {"fake": EchoProvider()}

    if resolved.deepseek_enabled:
        try:
            # `ProviderCapabilities` comes from the Anthropic module because it
            # describes the Messages protocol rather than a vendor: every field
            # defaults to what that endpoint honours, and DeepSeek is expressed as
            # the subset it does not.
            from runtime.gateway.providers.anthropic_provider import ProviderCapabilities
            from runtime.gateway.providers.deepseek_provider import DeepSeekProvider

            providers["deepseek"] = DeepSeekProvider(
                api_key=resolved.deepseek_api_key,
                base_url=resolved.deepseek_base_url,
                capabilities=ProviderCapabilities(
                    schema_format=False,
                    prompt_caching=False,
                    vision=True,
                    vision_models=VISION_MODELS,
                    # The one capability an operator turns on, and the only one that
                    # can reach the network outside the tool gateway. Absent unless
                    # asked for by name.
                    web_search_tool=(
                        resolved.deepseek_web_search_tool if resolved.deepseek_web_search else None
                    ),
                    web_search_max_uses=resolved.deepseek_web_search_max_uses,
                ),
            )
        except Exception as exc:  # pragma: no cover - depends on local credentials
            # Left absent rather than stubbed. `ModelGateway.complete` then raises
            # `ModelCallNotAllowed: provider 'deepseek' is not configured`, which names
            # the actual problem — a stub would produce plausible garbage and a week of
            # debugging prompts. Logged at warning so the absence is visible at startup
            # rather than at the first model call.
            get_logger("gateway.providers").warning(
                "provider.unavailable", provider="deepseek", error=str(exc)
            )

    for spec in LLM_PROVIDERS:
        if spec.name in providers or (spec.name == "deepseek" and not resolved.deepseek_enabled):
            continue
        try:
            providers[spec.name] = _provider_for(spec)
        except Exception as exc:  # pragma: no cover - depends on the SDK
            get_logger("gateway.providers").warning(
                "provider.unavailable", provider=spec.name, error=str(exc)
            )

    return providers


def _provider_for(spec: LLMProvider) -> Provider:
    """A vendor's provider, with the environment's key when there is one (the
    development path; the credential store wins at call time)."""
    env_key = os.environ.get(f"{spec.name.upper()}_API_KEY") or None
    env_url = os.environ.get(f"{spec.name.upper()}_BASE_URL") or None
    if spec.protocol == "messages":
        from runtime.gateway.providers.anthropic_provider import (
            AnthropicProvider,
            ProviderCapabilities,
        )

        return AnthropicProvider(
            name=spec.name,
            api_key=env_key,
            base_url=env_url or (spec.base_url if spec.name != "anthropic" else None),
            auth_style="api_key" if spec.auth == "api_key" else "bearer",
            env_var=f"{spec.name.upper()}_API_KEY",
            auth_help=(
                f"no {spec.label} key is set. Add one under Settings → AI providers "
                "(or ask the platform's admin to)."
            ),
            capabilities=ProviderCapabilities(vision=spec.vision),
        )
    from runtime.gateway.providers.chat_provider import ChatProvider

    return ChatProvider(spec=spec, api_key=env_key, base_url=env_url)


__all__ = ["build_providers"]
