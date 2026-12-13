"""066 gallery templates — each organization's template gallery, in the database

Revision ID: 066_gallery_templates
Revises: 065_bot_skill_scope

**`gallery_templates`** is the gallery a person picks a new bot from. The runtime's own
templates (`runtime.org.catalogue`) are copied in for every organization and marked
`built_in`, refreshed from the code on each start so an update reaches them; an admin may
hide one but not rewrite it. Anyone else's is a bot published from its Details: a
snapshot of its setup (`template`, a `BotTemplate`, and `helpers` for a team), which a
member's publish holds as `pending` until an owner or admin approves it, and an admin's
publishes straight away. `hidden` is out of the gallery, kept for an admin to show again.

`key` is what the apps and the import name a template by, unique among an
organization's live ones.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "066_gallery_templates"
down_revision: str | None = "065_bot_skill_scope"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "gallery_templates",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "organization_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("organizations.id"),
            nullable=False,
        ),
        sa.Column("key", sa.Text, nullable=False),
        sa.Column("category", sa.Text, nullable=False),
        sa.Column("blurb", sa.Text, nullable=False, server_default=""),
        sa.Column("mood", sa.Text, nullable=False, server_default="idle"),
        sa.Column("featured", sa.Boolean, nullable=False, server_default=sa.false()),
        sa.Column("position", sa.Integer, nullable=False, server_default="1000"),
        sa.Column("template", postgresql.JSONB, nullable=False),
        sa.Column(
            "helpers", postgresql.JSONB, nullable=False, server_default=sa.text("'[]'::jsonb")
        ),
        sa.Column("built_in", sa.Boolean, nullable=False, server_default=sa.false()),
        sa.Column("status", sa.Text, nullable=False, server_default="published"),
        sa.Column("source_bot_id", postgresql.UUID(as_uuid=True), nullable=True),
        sa.Column("published_by_member_id", postgresql.UUID(as_uuid=True), nullable=True),
        sa.Column("published_by_name", sa.Text, nullable=False, server_default=""),
        sa.Column("reviewed_by_name", sa.Text, nullable=False, server_default=""),
        sa.Column("reviewed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column(
            "updated_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True),
        sa.CheckConstraint(
            "status IN ('pending','published','hidden')", name="ck_gallery_template_status"
        ),
    )
    op.create_index(
        "ux_gallery_templates_live_key",
        "gallery_templates",
        ["organization_id", "key"],
        unique=True,
        postgresql_where=sa.text("deleted_at IS NULL"),
    )


def downgrade() -> None:
    op.drop_index("ux_gallery_templates_live_key", table_name="gallery_templates")
    op.drop_table("gallery_templates")
