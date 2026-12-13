"""071 memory facts — what is true now, where it came from, and what a team knows

Revision ID: 071_memory_facts
Revises: 070_sheets

Running a project like a company showed three ways a bot's memory misled it: a fact
that had changed was still recalled as current ("0 signed" became "1 signed" and stayed
so), a bot's own earlier report was trusted over the record it summarised, and what one
agent learned (a delivery date) never reached the teammate who needed it.

**A fact about something** (`bot_memories.subject`, `.aspect`) — "Moonlight Diner" ·
"stage" — is current until a newer one about the same thing replaces it. The old one is
kept for history: `invalid_at` says when it stopped being true and `superseded_by` what
replaced it (a bi-temporal fact, after Zep/Graphiti); prompts carry only current ones.

**Where it came from** (`source_ref`): a file and the version it was read at, a teammate
who said it, the person — so a memory whose file has changed since is flagged to be
re-read, and a bot's own report is never mistaken for a source.

**`consolidated_at`** marks a diary line already folded into facts by the between-turns
review (`graphs.bot_agent.recall`), so it is not reviewed twice.

**`project_memories`** is what a project's agents know together — decisions, approvals,
dates, numbers — each with who recorded it, superseded the same way.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "071_memory_facts"
down_revision: str | None = "070_sheets"
branch_labels = None
depends_on = None


def _fact_columns() -> list[sa.Column]:
    return [
        sa.Column("subject", sa.Text, nullable=False, server_default=""),
        sa.Column("aspect", sa.Text, nullable=False, server_default=""),
        sa.Column("invalid_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("superseded_by", postgresql.UUID(as_uuid=True), nullable=True),
        sa.Column(
            "source_ref", postgresql.JSONB, nullable=False, server_default=sa.text("'{}'::jsonb")
        ),
    ]


def upgrade() -> None:
    for column in _fact_columns():
        op.add_column("bot_memories", column)
    op.add_column(
        "bot_memories", sa.Column("consolidated_at", sa.DateTime(timezone=True), nullable=True)
    )
    op.create_index(
        "ix_bot_memories_current_fact",
        "bot_memories",
        ["bot_id", sa.text("lower(subject)"), sa.text("lower(aspect)")],
        postgresql_where=sa.text("invalid_at IS NULL AND subject <> ''"),
    )
    op.create_table(
        "project_memories",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "project_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bot_projects.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("content", sa.Text, nullable=False),
        sa.Column("importance", sa.Integer, nullable=False, server_default="3"),
        sa.Column(
            "author_bot_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bots.id", ondelete="SET NULL"),
            nullable=True,
        ),
        sa.Column("author_name", sa.Text, nullable=False, server_default=""),
        *_fact_columns(),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )
    op.create_index(
        "ix_project_memories_current",
        "project_memories",
        ["project_id", "created_at"],
        postgresql_where=sa.text("invalid_at IS NULL"),
    )


def downgrade() -> None:
    op.drop_index("ix_project_memories_current", table_name="project_memories")
    op.drop_table("project_memories")
    op.drop_index("ix_bot_memories_current_fact", table_name="bot_memories")
    for name in (
        "consolidated_at",
        "source_ref",
        "superseded_by",
        "invalid_at",
        "aspect",
        "subject",
    ):
        op.drop_column("bot_memories", name)
