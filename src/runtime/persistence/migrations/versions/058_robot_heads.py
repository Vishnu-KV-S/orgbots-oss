"""058 robot heads — every bot's body becomes a robot head

Revision ID: 058_robot_heads
Revises: 057_bot_steering

Bots are drawn as TV-headed robots now (`ui/features/bots/avatar/head`) instead of 3D
bodies, and `bots.appearance` speaks the head's vocabulary: `shape` (rectangle, square,
circle, hexagon, pill, tablet, octagon, pentagon, shield, diamond), `body`, `trim` and
`screen`. Each stored look is rewritten the way
`runtime.domain.bots.translate_legacy_appearance` reads one: the old body keeps its
outline, its glow becomes the screen, and eyes, top and finish are dropped. An empty
object still means "derive one from the bot's id".

Template links keep the snapshot they were made with; it is translated when read.
Downgrade maps the outlines back and keeps the colours it can.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision: str = "058_robot_heads"
down_revision: str | None = "057_bot_steering"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute(
        sa.text(
            """
            UPDATE bots SET appearance = (
                (appearance - 'glow' - 'eyes' - 'top' - 'finish')
                || CASE appearance->>'shape'
                     WHEN 'orb' THEN '{"shape": "circle"}'::jsonb
                     WHEN 'cube' THEN '{"shape": "square"}'::jsonb
                     WHEN 'capsule' THEN '{"shape": "rectangle"}'::jsonb
                     WHEN 'pod' THEN '{"shape": "hexagon"}'::jsonb
                     WHEN 'tv' THEN '{"shape": "rectangle"}'::jsonb
                     ELSE '{}'::jsonb
                   END
                || CASE WHEN appearance ? 'glow' AND NOT appearance ? 'screen'
                        THEN jsonb_build_object('screen', appearance->'glow')
                        ELSE '{}'::jsonb END
            )
            WHERE appearance ?| array['glow', 'eyes', 'top', 'finish']
               OR appearance->>'shape' IN ('orb', 'cube', 'capsule', 'pod', 'tv')
            """
        )
    )


def downgrade() -> None:
    op.execute(
        sa.text(
            """
            UPDATE bots SET appearance = (
                (appearance - 'trim' - 'screen')
                || CASE appearance->>'shape'
                     WHEN 'circle' THEN '{"shape": "orb"}'::jsonb
                     WHEN 'square' THEN '{"shape": "cube"}'::jsonb
                     WHEN 'hexagon' THEN '{"shape": "pod"}'::jsonb
                     WHEN 'rectangle' THEN '{"shape": "tv"}'::jsonb
                     WHEN 'pill' THEN '{"shape": "capsule"}'::jsonb
                     WHEN 'tablet' THEN '{"shape": "tv"}'::jsonb
                     WHEN 'octagon' THEN '{"shape": "orb"}'::jsonb
                     WHEN 'pentagon' THEN '{"shape": "pod"}'::jsonb
                     WHEN 'shield' THEN '{"shape": "pod"}'::jsonb
                     WHEN 'diamond' THEN '{"shape": "cube"}'::jsonb
                     ELSE '{}'::jsonb
                   END
                || CASE WHEN appearance ? 'screen'
                        THEN jsonb_build_object('glow', appearance->'screen')
                        ELSE '{}'::jsonb END
            )
            WHERE appearance ?| array['trim', 'screen', 'shape']
            """
        )
    )
