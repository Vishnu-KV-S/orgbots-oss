"""073 calendar — events a project or a person's main space keeps

Revision ID: 073_calendar
Revises: 072_connector_oauth

**`bot_events`** is one event, or a repeating series (`domain.calendar`). It belongs to
a project (`project_id`) or, with none, to a person's main space (`owner_member_id`;
NULL when nobody signs in), like a sheet (migration 070). `starts_at`/`ends_at` are the
first occurrence in UTC and `timezone` where it happens, so a repeat (`rrule`) is
expanded in that place's wall-clock time; `skipped` lists occurrences cancelled one at
a time. `attendees` are people and agents; `reminders` minutes before each occurrence.

**`bot_event_alerts`** is what the alert runner (`runtime.calendar`) has done for an
occurrence — a reminder pushed, an attending agent woken — keyed by the occurrence and
what was done, so two runners, or one restarted, do it once.

**`bot_wakes.kind`** gains `event`: an attending agent's turn at an event's start.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "073_calendar"
down_revision: str | None = "072_connector_oauth"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "bot_events",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "organization_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("organizations.id"),
            nullable=False,
        ),
        sa.Column(
            "project_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bot_projects.id", ondelete="CASCADE"),
            nullable=True,
        ),
        sa.Column(
            "owner_member_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("members.id"),
            nullable=True,
        ),
        sa.Column("title", sa.Text, nullable=False),
        sa.Column("starts_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("ends_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("timezone", sa.Text, nullable=False, server_default="UTC"),
        sa.Column("all_day", sa.Boolean, nullable=False, server_default=sa.false()),
        sa.Column("rrule", sa.Text, nullable=False, server_default=""),
        sa.Column("repeat_until", sa.DateTime(timezone=True), nullable=True),
        sa.Column(
            "skipped", postgresql.JSONB, nullable=False, server_default=sa.text("'[]'::jsonb")
        ),
        sa.Column("location", sa.Text, nullable=False, server_default=""),
        sa.Column("notes", sa.Text, nullable=False, server_default=""),
        sa.Column(
            "attendees", postgresql.JSONB, nullable=False, server_default=sa.text("'[]'::jsonb")
        ),
        sa.Column(
            "reminders", postgresql.JSONB, nullable=False, server_default=sa.text("'[10]'::jsonb")
        ),
        sa.Column("color", sa.Text, nullable=False, server_default=""),
        sa.Column("created_by", sa.Text, nullable=False, server_default=""),
        sa.Column("updated_by", sa.Text, nullable=False, server_default=""),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column(
            "updated_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True),
    )
    op.create_index(
        "ix_bot_events_space",
        "bot_events",
        ["organization_id", "project_id", "owner_member_id", "starts_at"],
        postgresql_where=sa.text("deleted_at IS NULL"),
    )
    op.create_table(
        "bot_event_alerts",
        sa.Column(
            "event_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bot_events.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("occurrence_at", sa.DateTime(timezone=True), primary_key=True),
        sa.Column("what", sa.Text, primary_key=True),
        sa.Column(
            "done_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )
    op.drop_constraint("ck_bot_wake_kind", "bot_wakes", type_="check")
    op.create_check_constraint(
        "ck_bot_wake_kind", "bot_wakes", "kind IN ('group','message','check','event')"
    )


def downgrade() -> None:
    op.execute("DELETE FROM bot_wakes WHERE kind = 'event'")
    op.drop_constraint("ck_bot_wake_kind", "bot_wakes", type_="check")
    op.create_check_constraint(
        "ck_bot_wake_kind", "bot_wakes", "kind IN ('group','message','check')"
    )
    op.drop_table("bot_event_alerts")
    op.drop_index("ix_bot_events_space", table_name="bot_events")
    op.drop_table("bot_events")
