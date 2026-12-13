"""076 when a member's email was proven, and by whom

Revision ID: 076_member_email_proof
Revises: 075_person_timezones

**`members.email_verified_at`** is set only when someone outside the organization vouched
for the address: Google or GitHub said the person signing in holds it (both report only
verified addresses), or the operator added the member from the CLI. An invitation, a
sign-in link, SCIM or an organization's own single sign-on proves nothing about the
address — whoever runs the organization chose it — so none of them sets it, and changing
the address clears it.

The runtime then trusts an address across organizations only where it is proven: the
platform's admins and a reseller's staff are recognised by email, and a Google or GitHub
sign-in lands in another organization's member only if that member's address is proven
there. Before this, an owner of any organization could add a member with someone else's
address, sign in as it, and be taken for them.

The backfill marks the members the audit trail shows were signed in by Google or GitHub,
or added as owners from the CLI. Anyone else proves their address by signing in with
Google or GitHub once.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision: str = "076_member_email_proof"
down_revision: str | None = "075_person_timezones"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column(
        "members", sa.Column("email_verified_at", sa.DateTime(timezone=True), nullable=True)
    )
    op.execute(
        """
        UPDATE members m SET email_verified_at = proof.at
        FROM (
            SELECT e.organization_id, lower(e.target) AS email, min(e.occurred_at) AS at
            FROM org_audit_events e
            WHERE (e.action IN ('member.signed_in', 'member.joined', 'account.signed_up')
                   AND e.detail->>'via' IN ('google', 'github'))
               OR e.action = 'member.owner_added' AND e.actor = 'cli'
            GROUP BY e.organization_id, lower(e.target)
        ) proof
        WHERE proof.organization_id = m.organization_id
          AND proof.email = lower(m.email)
        """
    )


def downgrade() -> None:
    op.drop_column("members", "email_verified_at")
