"""078 when a member's email domain was proven theirs

Revision ID: 078_member_domain_proof
Revises: 077_two_step_sign_in

**`members.email_domain_proven_at`** is set only when someone outside the organization
vouched that the member's address belongs to an account the domain itself manages:
Google signed them in with a Workspace account whose hosted domain (`hd`) is the
address's domain, or the operator vouched for them from the CLI.

A proven address (`email_verified_at`, migration 076) says the person holds that mailbox,
not that they run the company: anyone can make a consumer Google or GitHub account for
their work address. On a hosted runtime, routing a domain's sign-ins to an
organization's single sign-on needs an owner whose domain is proven this way.

Nothing is backfilled: the audit trail does not record the hosted domain.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision: str = "078_member_domain_proof"
down_revision: str | None = "077_two_step_sign_in"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column(
        "members", sa.Column("email_domain_proven_at", sa.DateTime(timezone=True), nullable=True)
    )


def downgrade() -> None:
    op.drop_column("members", "email_domain_proven_at")
