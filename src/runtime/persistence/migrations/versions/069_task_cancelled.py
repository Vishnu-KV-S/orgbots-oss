"""069 a cancelled task — work the project dropped, not work it did

Revision ID: 069_task_cancelled
Revises: 068_project_roles

A board task that will not be done — a duplicate, a plan that changed — had no way off
the board but `done`, which counts it as finished work. **`cancelled`** closes it without
that; like `done` it stamps `done_at` (when it was closed) and leaves the open count.
"""

from __future__ import annotations

from alembic import op

revision: str = "069_task_cancelled"
down_revision: str | None = "068_project_roles"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.drop_constraint("ck_project_task_status", "bot_project_tasks", type_="check")
    op.create_check_constraint(
        "ck_project_task_status",
        "bot_project_tasks",
        "status IN ('todo','doing','review','done','blocked','cancelled')",
    )


def downgrade() -> None:
    op.execute("UPDATE bot_project_tasks SET status = 'done' WHERE status = 'cancelled'")
    op.drop_constraint("ck_project_task_status", "bot_project_tasks", type_="check")
    op.create_check_constraint(
        "ck_project_task_status",
        "bot_project_tasks",
        "status IN ('todo','doing','review','done','blocked')",
    )
