"""063 projects — a person's bot teams gathered around one piece of work, and a main bot

Revision ID: 063_projects
Revises: 062_organization_profiles

**`bot_projects`**: a named piece of ongoing work — a description, and instructions every
bot in it works under — owned by a member like a group is (`owner_member_id`, None when
nobody signs in). A project holds whole teams: **`bots.project_id`** is set on a lead and
all of its helpers together, so a team's drive is always all in one project, and the
project's files are its teams' drives. A group chat may belong to one too
(**`bot_groups.project_id`**). Deleting a project (`deleted_at`) leaves its bots and
groups where they are, out of any project.

**`bots.kind`** is `bot`, or `main` for the one bot a person keeps above their projects:
the assistant that reads across every project, their bots' conversations and drives,
and answers from all of it. It is not listed with the other bots.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "063_projects"
down_revision: str | None = "062_organization_profiles"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "bot_projects",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "organization_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("organizations.id"),
            nullable=False,
        ),
        sa.Column(
            "owner_member_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("members.id"),
            nullable=True,
        ),
        sa.Column("name", sa.Text, nullable=False),
        sa.Column("description", sa.Text, nullable=False, server_default=""),
        sa.Column("instructions", sa.Text, nullable=False, server_default=""),
        sa.Column("pinned", sa.Boolean, nullable=False, server_default=sa.false()),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column(
            "updated_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True),
    )
    op.create_index(
        "ix_bot_projects_live",
        "bot_projects",
        ["organization_id", "updated_at"],
        postgresql_where=sa.text("deleted_at IS NULL"),
    )
    op.add_column(
        "bots",
        sa.Column(
            "project_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bot_projects.id", ondelete="SET NULL"),
            nullable=True,
        ),
    )
    op.create_index("ix_bots_project", "bots", ["project_id"])
    op.add_column("bots", sa.Column("kind", sa.Text, nullable=False, server_default="bot"))
    op.create_check_constraint("ck_bot_kind", "bots", "kind IN ('bot','main')")
    op.add_column(
        "bot_groups",
        sa.Column(
            "project_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bot_projects.id", ondelete="SET NULL"),
            nullable=True,
        ),
    )


def downgrade() -> None:
    op.drop_column("bot_groups", "project_id")
    op.drop_constraint("ck_bot_kind", "bots")
    op.drop_column("bots", "kind")
    op.drop_index("ix_bots_project", "bots")
    op.drop_column("bots", "project_id")
    op.drop_index("ix_bot_projects_live", "bot_projects")
    op.drop_table("bot_projects")
