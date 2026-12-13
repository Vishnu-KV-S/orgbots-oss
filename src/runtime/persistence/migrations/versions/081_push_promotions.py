"""081 push promotions: a device's opt-in to promotional notes, and which notes are

Revision ID: 081_push_promotions
Revises: 080_phone_push

App Review (guideline 4.5.4) allows push for promotions only to people who opted in, in
the app, and can opt out there. Two flags:

- **`push_subscriptions.promotions`** — this device opted in to announcements and offers.
  Off for every device, existing and new, until the person turns it on.
- **`bot_notifications.promotional`** — a note (a platform broadcast) that is promotion,
  not service: it goes only to devices that opted in. Every other note is not.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision: str = "081_push_promotions"
down_revision: str | None = "080_phone_push"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column(
        "push_subscriptions",
        sa.Column("promotions", sa.Boolean(), nullable=False, server_default=sa.false()),
    )
    op.add_column(
        "bot_notifications",
        sa.Column("promotional", sa.Boolean(), nullable=False, server_default=sa.false()),
    )


def downgrade() -> None:
    op.drop_column("bot_notifications", "promotional")
    op.drop_column("push_subscriptions", "promotions")
