"""`point` — a bot clicks something on its whole screen that the page cannot number.

    observe (the whole screen, the bot's window in front) → one PERCEPTION call: where
    is it? → a `desktop_click` at that place, through `browser.act@1`

A browser's own prompts (Allow, Keep, Open), a system dialog such as a file chooser, a
native menu or a spot on a canvas have no [number] in the page listing, and the model
that decides reads text only. So the bot says what to click in words, and a vision model
finds it in a screenshot of the whole screen (`Pointer.capture` in the computer).

This module only *finds* it. What it returns is an ordinary browser action — a
`desktop_click` with its x and y, and what to type and press after — and the graph sends
it through the same gate as every other: the person's rules, Auto Review, an approval
card showing that click on the whole screen, the journal. An approved click is found
again before it is made — the person approved clicking what was described, and the screen
may have changed while they decided — and is not made if it is gone. The screenshot is
never put into state, like `look`'s.

Bots share one screen and one mouse, so the computer takes the screenshot and makes the
click each with that bot's window brought to the front, one bot at a time
(`Computer.desktop_lock`); a person holding the screen stops it like any bot action.
"""

from __future__ import annotations

import base64
from collections.abc import Callable
from typing import Any

from runtime.domain.enums import WorkClass
from runtime.domain.errors import (
    MissingCredentials,
    ModelCallNotAllowed,
    ProviderUnavailable,
    SpecError,
)
from runtime.domain.schemas import SCHEMAS
from runtime.domain.vision import BOT_POINT, POINT_SYSTEM, PointResult, jpeg_size, point_prompt
from runtime.gateway.models import ImageInput, ModelRequest
from runtime.gateway.tools import ToolCall
from runtime.graphs.bot_agent.look import CAPTCHA_HANDOFF
from runtime.graphs.common.state import whole
from runtime.graphs.common.structured import _as_object

POINT_MAX_OUTPUT_TOKENS = 600

UNAVAILABLE = (
    "point is not available (vision is not set up: {reason}). Use the page's [numbers], "
    "or ask the person."
)


class CaptchaSeenError(Exception):
    """The screen shows a human-verification check: a person takes it."""


async def locate(node: Any, bot: Any, step: Any) -> dict[str, Any] | str:
    """The `desktop_click` for what `step.text` describes, or why there is none."""
    target = (step.text or "").strip()
    seen = await node.gateway.execute(
        node.ctx,
        ToolCall(
            tool="browser.observe@1",
            args={
                "screen_id": str(bot.id),
                "label": bot.name,
                "screenshot": True,
                "desktop": True,
            },
        ),
    )
    page = await whole(seen.value, node.artifacts)
    shot = str(page.get("screenshot") or "")
    if page.get("controller") == "human":
        return "a person has taken control of your screen; wait for them to hand it back"
    if not page.get("ok", True) or not shot:
        return str(page.get("error") or "the computer returned no picture of the screen")
    # The frame header is near the start: 4,096 characters are 3 KB, whole base64 groups.
    size = jpeg_size(base64.b64decode(shot[:4096]))
    if size is None:
        return "the picture of the screen could not be read"
    width, height = size
    schema = SCHEMAS.get(BOT_POINT)
    try:
        response = await node.models.complete(
            node.ctx,
            ModelRequest(
                prompt=point_prompt(target, width, height),
                system=POINT_SYSTEM,
                images=(ImageInput(media_type="image/jpeg", data=shot),),
                max_output_tokens=POINT_MAX_OUTPUT_TOKENS,
                metadata={"json_schema": schema.json_schema, "schema_ref": BOT_POINT},
            ),
            work_class=WorkClass.PERCEPTION,
            call_site="bot_agent.point",
        )
    except (ModelCallNotAllowed, ProviderUnavailable, MissingCredentials, SpecError) as exc:
        return UNAVAILABLE.format(reason=str(exc).splitlines()[0][:200])
    payload = _as_object(response.text)
    if payload is None or schema.check(payload):
        return "the vision model's answer could not be read"
    result = PointResult.model_validate(payload)
    if result.captcha:
        raise CaptchaSeenError
    if not result.found:
        return f"not found on the screen: {result.why or 'nothing matched'}"
    if not (0 <= result.x < width and 0 <= result.y < height):
        return "the vision model pointed off the screen"
    action: dict[str, Any] = {"type": "desktop_click", "x": result.x, "y": result.y}
    action["aim"] = target[:200]
    if step.then_type:
        action["text"] = step.then_type
    if step.key:
        action["key"] = step.key
    return action


async def captcha(
    node: Any, bot: Any, *, say: Any, end: Callable[[dict[str, Any]], dict[str, Any]], n: int
) -> dict[str, Any]:
    """The same hand-off as `look`'s: reported, never solved."""
    await say("captcha", "system", CAPTCHA_HANDOFF, {"captcha": True})
    await node.org.bots.end_turn(bot.id, needs_attention=True)
    return end({"status": "human_needed", "steps": n, "reason": "captcha"})
