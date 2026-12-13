"""068 project roles, permissions and tasks — a project run like a company's

Revision ID: 068_project_roles
Revises: 067_bot_conversations

**`bots.role`** is what an agent is in its project (`domain.roles`): its `lead`, who runs
it; a `member`, who does the work; or a `reviewer`, who signs work off. One lead per
project at most — a new one demotes the old — kept by the service, not an index, since a
helper on the lead's team is in the project too. Main agents are above every project and
have no project role; their `role` is never read.

**`bot_projects.permissions`** is the project's own changes to what each role may do:
`{"member": {"create_tasks": false}}` takes one permission from members there. Empty is
the defaults (`domain.roles.DEFAULTS`).

**`bot_project_tasks`** is a project's task board: what is to be done, by whom, by when,
and how far it has got — `todo`, `doing`, `review`, `done` or `blocked`.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "068_project_roles"
down_revision: str | None = "067_bot_conversations"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("bots", sa.Column("role", sa.Text, nullable=False, server_default="member"))
    op.create_check_constraint("ck_bot_role", "bots", "role IN ('lead','member','reviewer')")
    op.add_column(
        "bot_projects",
        sa.Column(
            "permissions",
            postgresql.JSONB,
            nullable=False,
            server_default=sa.text("'{}'::jsonb"),
        ),
    )
    op.create_table(
        "bot_project_tasks",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "project_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bot_projects.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("number", sa.Integer, nullable=False),
        sa.Column("title", sa.Text, nullable=False),
        sa.Column("detail", sa.Text, nullable=False, server_default=""),
        sa.Column("status", sa.Text, nullable=False, server_default="todo"),
        sa.Column(
            "owner_bot_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bots.id", ondelete="SET NULL"),
            nullable=True,
        ),
        sa.Column("created_by", sa.Text, nullable=False, server_default=""),
        sa.Column("notes", sa.Text, nullable=False, server_default=""),
        sa.Column("due_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column(
            "updated_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column("done_at", sa.DateTime(timezone=True), nullable=True),
        sa.CheckConstraint(
            "status IN ('todo','doing','review','done','blocked')", name="ck_project_task_status"
        ),
    )
    op.create_index(
        "ux_project_tasks_number", "bot_project_tasks", ["project_id", "number"], unique=True
    )
    op.create_index("ix_project_tasks_owner", "bot_project_tasks", ["owner_bot_id"])


def downgrade() -> None:
    op.drop_index("ix_project_tasks_owner", table_name="bot_project_tasks")
    op.drop_index("ux_project_tasks_number", table_name="bot_project_tasks")
    op.drop_table("bot_project_tasks")
    op.drop_column("bot_projects", "permissions")
    op.drop_constraint("ck_bot_role", "bots", type_="check")
    op.drop_column("bots", "role")
