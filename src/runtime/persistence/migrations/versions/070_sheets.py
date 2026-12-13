"""070 sheets — spreadsheets kept in Orgbots, a project's or a person's main space's

Revision ID: 070_sheets
Revises: 069_task_cancelled

**`bot_sheets`** is one spreadsheet (`domain.sheets`). It belongs to a project
(`project_id`), where the project's people and agents share it, or — `project_id` NULL —
to a person's main space (`owner_member_id`; NULL when nobody signs in), which their main
agents keep for them. `tabs` is what was typed, per tab, with formats and column
widths; values are worked out on every read, never stored, so no total goes stale.
`version` counts edits, which is how an open grid knows someone else changed the sheet.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "070_sheets"
down_revision: str | None = "069_task_cancelled"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "bot_sheets",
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
        sa.Column("name", sa.Text, nullable=False),
        sa.Column("tabs", postgresql.JSONB, nullable=False, server_default=sa.text("'[]'::jsonb")),
        sa.Column("version", sa.Integer, nullable=False, server_default="1"),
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
        "ix_bot_sheets_space",
        "bot_sheets",
        ["organization_id", "project_id", "owner_member_id"],
        postgresql_where=sa.text("deleted_at IS NULL"),
    )


def downgrade() -> None:
    op.drop_index("ix_bot_sheets_space", table_name="bot_sheets")
    op.drop_table("bot_sheets")
