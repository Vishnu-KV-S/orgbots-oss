"""082 push level: how much each device hears.

Revision ID: 082_push_level
Revises: 081_push_promotions

`push_subscriptions.level`, chosen in the app's notification settings:

- **all** — every reply, task update and need (as before, the default for every device
  that never chose).
- **waiting** — needs (approvals, sign-ins, questions) as always; a reply or task update
  rings only when the person messaged that agent lately, and otherwise arrives silently.
- **needed** — only needs (and announcements); replies and task updates don't come.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision: str = "082_push_level"
down_revision: str | None = "081_push_promotions"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column(
        "push_subscriptions",
        sa.Column("level", sa.Text(), nullable=False, server_default="all"),
    )
    op.create_check_constraint(
        "push_subscriptions_level", "push_subscriptions", "level IN ('all', 'waiting', 'needed')"
    )


def downgrade() -> None:
    op.drop_constraint("push_subscriptions_level", "push_subscriptions", type_="check")
    op.drop_column("push_subscriptions", "level")
