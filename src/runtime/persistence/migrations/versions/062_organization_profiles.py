"""062 organization profiles — saved logins follow ownerless bots to their organization's profile

Revision ID: 062_organization_profiles
Revises: 061_sign_in_hardening

An ownerless bot outside the bots organization (`Settings.bots_organization_id`) now runs
in a browser profile of its own organization's, `o-<organization>`, instead of the one
shared profile `""` that every organization's ownerless bots used to share. Its saved
logins in **`vault_entries`** are already its organization's alone (each row and its AAD
name the organization), so they move to that profile with it; otherwise the login card
would refuse them as another profile's. The bots organization's keep `""`.

Downgrade puts them back in `""`.
"""

from __future__ import annotations

from alembic import op
from sqlalchemy import text

from runtime.settings import get_settings

revision: str = "062_organization_profiles"
down_revision: str | None = "061_sign_in_hardening"
branch_labels: str | None = None
depends_on: str | None = None


def upgrade() -> None:
    op.get_bind().execute(
        text(
            "update vault_entries"
            " set profile = 'o-' || replace(organization_id::text, '-', '')"
            " where profile = '' and organization_id <> cast(:shared as uuid)"
        ),
        {"shared": get_settings().bots_organization_id},
    )


def downgrade() -> None:
    op.execute("update vault_entries set profile = '' where profile like 'o-%'")
