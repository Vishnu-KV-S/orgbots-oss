"""The platform's token-saving switches, as a bot's turn reads them (`domain.token_savings`).

Read-only: a platform admin changes them on the platform panel
(`runtime.platform.PlatformService.save_token_savings`). Read on every step of every bot,
so the value is kept for a few seconds rather than fetched each time; a change applies
within `TTL_SECONDS`.
"""

from __future__ import annotations

import time

from runtime.domain.token_savings import SETTING_KEYS, TokenSavings
from runtime.persistence.uow import UnitOfWorkFactory

TTL_SECONDS = 15.0


class TokenSavingsService:
    def __init__(self, uow_factory: UnitOfWorkFactory) -> None:
        self._uow = uow_factory
        self._cached: tuple[float, TokenSavings] | None = None

    async def current(self) -> TokenSavings:
        now = time.monotonic()
        if self._cached is not None and self._cached[0] > now:
            return self._cached[1]
        keys = set(SETTING_KEYS.values())
        async with self._uow() as uow:
            saved = {r.key: r.value for r in await uow.platform.settings() if r.key in keys}
        value = TokenSavings.from_settings(saved)
        self._cached = (now + TTL_SECONDS, value)
        return value
