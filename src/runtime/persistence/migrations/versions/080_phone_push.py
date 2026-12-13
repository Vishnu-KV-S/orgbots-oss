"""080 phone push: agents a person muted, and the phone's Live Activity tokens

Revision ID: 080_phone_push
Revises: 079_usage_tokens

Two tables for the iPhone app's notifications:

- **`push_mutes`** — an agent a person doesn't want pushes from. The notifier skips that
  person's devices for that agent's notes; the conversation still has everything. One
  row per (agent, person); `member_id` NULL is the one person of a runtime without
  members. Goes with the agent (`ON DELETE CASCADE`).
- **`live_activity_tokens`** — Apple's tokens for the app's Live Activities, per device
  (`push_subscriptions`, so a device that goes takes its tokens with it). `kind` is
  `start` (the push-to-start token: the server may begin a Live Activity on this phone)
  or `activity` (one running Live Activity's token, to update or end it), which names
  its agent and its `purpose`: `needs_you` (the agent waits on the person) or `working`
  (a task the person is watching). One start token per device; one activity token per
  device, agent and purpose.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "080_phone_push"
down_revision: str | None = "079_usage_tokens"
branch_labels = None
depends_on = None

NOBODY = "00000000-0000-0000-0000-000000000000"


def upgrade() -> None:
    op.create_table(
        "push_mutes",
        sa.Column("organization_id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("member_id", postgresql.UUID(as_uuid=True)),
        sa.Column(
            "bot_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bots.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )
    op.execute(
        "CREATE UNIQUE INDEX ux_push_mutes ON push_mutes "
        f"(bot_id, COALESCE(member_id, '{NOBODY}'::uuid))"
    )

    op.create_table(
        "live_activity_tokens",
        sa.Column(
            "subscription_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("push_subscriptions.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("kind", sa.Text(), nullable=False),
        sa.Column(
            "bot_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bots.id", ondelete="CASCADE"),
        ),
        sa.Column("purpose", sa.Text(), nullable=False, server_default=""),
        sa.Column("token", sa.Text(), nullable=False),
        sa.Column(
            "updated_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.CheckConstraint("kind IN ('start', 'activity')", name="ck_live_activity_kind"),
        sa.CheckConstraint(
            "(kind = 'start') = (bot_id IS NULL)", name="ck_live_activity_names_its_agent"
        ),
    )
    op.execute(
        "CREATE UNIQUE INDEX ux_live_activity_tokens ON live_activity_tokens "
        f"(subscription_id, kind, COALESCE(bot_id, '{NOBODY}'::uuid), purpose)"
    )
    op.create_index("ix_live_activity_tokens_bot", "live_activity_tokens", ["bot_id"])


def downgrade() -> None:
    op.drop_index("ix_live_activity_tokens_bot", table_name="live_activity_tokens")
    op.execute("DROP INDEX IF EXISTS ux_live_activity_tokens")
    op.drop_table("live_activity_tokens")
    op.execute("DROP INDEX IF EXISTS ux_push_mutes")
    op.drop_table("push_mutes")
