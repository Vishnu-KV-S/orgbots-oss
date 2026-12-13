"""065 bot skill scope — a skill can belong to particular bots, and come with a template

Revision ID: 065_bot_skill_scope
Revises: 064_model_catalog

**`bot_skills.bot_ids`** says who a skill is for. Empty — every skill until now, and
the default — means every bot in the organization, exactly as before. A list means
those bots only: a QA tester's "browser regression pass" is not a skill the meal
planner should have to read past in its prompt. An array rather than a join table
because the scope is read with the skill on every pass of every turn and written
rarely, and because a bot is soft-deleted, so a foreign key would hold nothing a
filter does not.

**`source = 'template'`** marks a skill that arrived with a template — the runtime's
own catalogue (ready, because it ships in the repo and the person reviewed it before
the bot existed) or a file or link (always a draft until a person marks it ready).

Downgrade folds `template` back into `marketplace`, its nearest sibling, and drops the
scope — every skill becomes everyone's again, which is what the older code expects.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "065_bot_skill_scope"
down_revision: str | None = "064_model_catalog"
branch_labels = None
depends_on = None

_SOURCES_OLD = "source IN ('person','bot','demonstration','marketplace')"
_SOURCES_NEW = "source IN ('person','bot','demonstration','marketplace','template')"


def upgrade() -> None:
    op.add_column(
        "bot_skills",
        sa.Column(
            "bot_ids",
            postgresql.ARRAY(postgresql.UUID(as_uuid=True)),
            nullable=False,
            server_default=sa.text("'{}'::uuid[]"),
        ),
    )
    op.create_index(
        "ix_bot_skills_bot_ids",
        "bot_skills",
        ["bot_ids"],
        postgresql_using="gin",
        postgresql_where=sa.text("deleted_at IS NULL"),
    )
    op.drop_constraint("ck_bot_skill_source", "bot_skills", type_="check")
    op.create_check_constraint("ck_bot_skill_source", "bot_skills", _SOURCES_NEW)


def downgrade() -> None:
    op.drop_constraint("ck_bot_skill_source", "bot_skills", type_="check")
    op.execute(sa.text("UPDATE bot_skills SET source = 'marketplace' WHERE source = 'template'"))
    op.create_check_constraint("ck_bot_skill_source", "bot_skills", _SOURCES_OLD)
    op.drop_index("ix_bot_skills_bot_ids", table_name="bot_skills")
    op.drop_column("bot_skills", "bot_ids")
