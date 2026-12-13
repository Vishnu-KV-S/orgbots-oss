"""064 model catalog — the models an organization's admins offer, and each bot's pick

Revision ID: 064_model_catalog
Revises: 063_projects

**`model_catalog`**: a model an admin has made available to the organization's bots — a
name and a line on what it is for, the provider and model it calls, the efforts a
person may run it at, and its prices for the ledger. `position` orders the list a
person picks from; `is_default` marks the one shown first; a model that is not
`enabled` stays on the admin's list but is offered to nobody.

**`bots.model_id`** and **`bots.effort`** are what a person picked for one bot: a
catalog model, and an effort among that model's (`effort` NULL: the model's own
default). `model_id` NULL is the bot choosing for itself, step by step, as every bot
did before this — and deleting a catalog model puts its bots back there.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "064_model_catalog"
down_revision: str | None = "063_projects"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "model_catalog",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "organization_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("organizations.id"),
            nullable=False,
        ),
        sa.Column("name", sa.Text, nullable=False),
        sa.Column("description", sa.Text, nullable=False, server_default=""),
        sa.Column("provider", sa.Text, nullable=False),
        sa.Column("model", sa.Text, nullable=False),
        sa.Column("efforts", postgresql.ARRAY(sa.Text), nullable=False),
        sa.Column("default_effort", sa.Text, nullable=False),
        sa.Column("is_default", sa.Boolean, nullable=False, server_default=sa.false()),
        sa.Column("enabled", sa.Boolean, nullable=False, server_default=sa.true()),
        sa.Column("thinking", sa.Boolean, nullable=False, server_default=sa.false()),
        sa.Column("input_cents_per_mtok", sa.Integer, nullable=False, server_default="0"),
        sa.Column("output_cents_per_mtok", sa.Integer, nullable=False, server_default="0"),
        sa.Column("position", sa.Integer, nullable=False, server_default="0"),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column(
            "updated_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )
    op.create_index("ix_model_catalog_org", "model_catalog", ["organization_id", "position"])
    op.add_column(
        "bots",
        sa.Column(
            "model_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("model_catalog.id", ondelete="SET NULL"),
            nullable=True,
        ),
    )
    op.add_column("bots", sa.Column("effort", sa.Text, nullable=True))


def downgrade() -> None:
    op.drop_column("bots", "effort")
    op.drop_column("bots", "model_id")
    op.drop_index("ix_model_catalog_org", "model_catalog")
    op.drop_table("model_catalog")
