"""079 token usage per bot: cache tokens and the actor on every usage row

Revision ID: 079_usage_tokens
Revises: 078_member_domain_proof

Three columns on `usage_ledger`, so "how many tokens has each bot used" is one indexed
query rather than a join through `runs` on every read:

- **`actor_id`** — the actor whose run made the call. A bot is an actor (`bots.actor_name
  = actors.name`), so this is what attributes a row to a bot. Backfilled from `runs`;
  NULL only for a row whose run no longer exists.
- **`cache_read_tokens`** / **`cache_write_tokens`** — prompt-cache traffic, which
  providers report apart from `input_tokens` and bill at a fraction (a read) or a
  premium (a write) of the input price. Until now it was logged and dropped, so neither
  the bill nor the hit rate could be read back. Existing rows have 0: nothing recorded it.

Two indexes for the usage pages: by organization over time, and by actor over time.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "079_usage_tokens"
down_revision: str | None = "078_member_domain_proof"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("usage_ledger", sa.Column("actor_id", postgresql.UUID(as_uuid=True)))
    op.add_column(
        "usage_ledger",
        sa.Column("cache_read_tokens", sa.Integer(), nullable=False, server_default="0"),
    )
    op.add_column(
        "usage_ledger",
        sa.Column("cache_write_tokens", sa.Integer(), nullable=False, server_default="0"),
    )
    op.execute(
        "UPDATE usage_ledger u SET actor_id = r.actor_id FROM runs r "
        "WHERE r.id = u.run_id AND u.actor_id IS NULL"
    )
    op.create_index("ix_usage_org_time", "usage_ledger", ["organization_id", "created_at"])
    op.create_index("ix_usage_actor_time", "usage_ledger", ["actor_id", "created_at"])


def downgrade() -> None:
    op.drop_index("ix_usage_actor_time", table_name="usage_ledger")
    op.drop_index("ix_usage_org_time", table_name="usage_ledger")
    op.drop_column("usage_ledger", "cache_write_tokens")
    op.drop_column("usage_ledger", "cache_read_tokens")
    op.drop_column("usage_ledger", "actor_id")
