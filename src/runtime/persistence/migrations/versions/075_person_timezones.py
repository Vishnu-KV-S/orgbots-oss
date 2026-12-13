"""075 where a person is — their time zone, as their phone or browser says

Revision ID: 075_person_timezones
Revises: 074_platform

**`person_timezones`** is the zone a person's app last reported (`X-Timezone`), one row
per person — or per organization when nobody signs in (`member_id` NULL). Agents are told
it, and make events in it unless told otherwise: an agent that does not know where its
person is guesses, and "10:00" in the wrong zone is 21:30 in the right one.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "075_person_timezones"
down_revision: str | None = "074_platform"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "person_timezones",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "organization_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("organizations.id"),
            nullable=False,
        ),
        sa.Column(
            "member_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("members.id", ondelete="CASCADE"),
            nullable=True,
        ),
        sa.Column("timezone", sa.Text, nullable=False),
        sa.Column(
            "updated_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )
    op.create_index(
        "ux_person_timezones",
        "person_timezones",
        [sa.text("organization_id"), sa.text("coalesce(member_id, organization_id)")],
        unique=True,
    )


def downgrade() -> None:
    op.drop_index("ux_person_timezones", table_name="person_timezones")
    op.drop_table("person_timezones")
