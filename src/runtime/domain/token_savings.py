"""The platform's token-saving switches: how a bot's prompt is laid out so a provider can
serve most of it from its cache. Platform-wide, set by a platform admin on the platform
panel (`runtime.platform.PlatformService.save_token_savings`), and both on unless turned
off. Stored as two rows of `platform_settings` ("on" / "off"); a missing row is on.

- **Steady times** (`stable_prompt_times`): the drive's files and routines' next runs are
  clock times ("changed at 2026-12-11 14:05 UTC", "next at 18:00") instead of relative
  ones ("2m ago", "next in 3h"), which change from minute to minute and so stop a
  provider from reusing the prompt's start.
- **Cache-friendly order** (`cache_friendly_prompts`): a bot's memory and recent files
  come after the conversation instead of before it, so the rules and the conversation,
  the same on every step of a task, form a start a provider reuses at the cached price.
  And where a model is told its output schema in the prompt, the schema comes before the
  rules instead of after them: with the rules every bot shares, it is then one start for
  every step of every bot, not one per bot.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass

SETTING_KEYS: dict[str, str] = {
    "stable_prompt_times": "token_saving.stable_prompt_times",
    "cache_friendly_prompts": "token_saving.cache_friendly_prompts",
}
"""Each switch's row in `platform_settings`."""


@dataclass(frozen=True, slots=True)
class TokenSavings:
    stable_prompt_times: bool = True
    cache_friendly_prompts: bool = True

    @classmethod
    def from_settings(cls, saved: Mapping[str, str]) -> TokenSavings:
        """From `platform_settings` values by key; a switch with no row is on."""
        return cls(
            **{
                name: saved.get(key, "on").strip().lower() != "off"
                for name, key in SETTING_KEYS.items()
            }
        )

    def view(self) -> dict[str, bool]:
        return {
            "stable_prompt_times": self.stable_prompt_times,
            "cache_friendly_prompts": self.cache_friendly_prompts,
        }
