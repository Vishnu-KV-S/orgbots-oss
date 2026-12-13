"""061 sign-in hardening — the browser a sign-in started in, who set up SSO, and whose IdP account

Revision ID: 061_sign_in_hardening
Revises: 060_oauth_sign_in

A sign-in in flight (**`oidc_states`**) gains **`browser_hash`**: the SHA-256 of a random
value the start set in a short-lived cookie in the browser that started it. The callback
is refused unless the same browser brings the same value back, so a link to another
person's half-finished sign-in cannot sign a victim's browser in as the attacker (login
CSRF), and a phone-app sign-in cannot be finished by a click in someone else's browser.

**`sso_configs.saved_by`** is the member who last saved the organization's single sign-on.
Only an owner may now save it, and an owner or admin signs in through it only while the
member who saved it is still an active owner: an identity provider an admin pointed the
organization at could otherwise vouch for the owner's email and hand out the owner's
session. Configurations saved before this have none, and let in members only until an
owner saves them again.

**`members.sso_issuer` / `sso_subject`** bind a member to the identity provider account
(`iss`, `sub`) that first signed them in by single sign-on; afterwards that provider must
name the same account. An email that the provider reassigns to someone else does not
carry the member's access with it.
"""

from __future__ import annotations

from typing import Any

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "061_sign_in_hardening"
down_revision: str | None = "060_oauth_sign_in"
branch_labels = None
depends_on = None


def _uuid(name: str, *args: Any, **kw: Any) -> sa.Column[Any]:
    return sa.Column(name, postgresql.UUID(as_uuid=True), *args, **kw)


def upgrade() -> None:
    op.add_column("oidc_states", sa.Column("browser_hash", sa.LargeBinary, nullable=True))
    op.add_column(
        "sso_configs",
        _uuid("saved_by", sa.ForeignKey("members.id", ondelete="SET NULL"), nullable=True),
    )
    op.add_column("members", sa.Column("sso_issuer", sa.Text, nullable=True))
    op.add_column("members", sa.Column("sso_subject", sa.Text, nullable=True))


def downgrade() -> None:
    op.drop_column("members", "sso_subject")
    op.drop_column("members", "sso_issuer")
    op.drop_column("sso_configs", "saved_by")
    op.drop_column("oidc_states", "browser_hash")
