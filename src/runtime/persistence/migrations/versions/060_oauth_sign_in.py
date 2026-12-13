"""060 oauth sign-in — Google and GitHub, and handing a sign-in to the phone app

Revision ID: 060_oauth_sign_in
Revises: 059_big_files

A person can sign in with Google or GitHub when the server's operator registered an app
with them (`RUNTIME_GOOGLE_CLIENT_ID`, `RUNTIME_GITHUB_CLIENT_ID`). Those sign-ins are
in flight in **`oidc_states`** like single sign-on's, so it gains **`provider`** (`sso`,
`google`, `github`) and **`app_challenge`**: set when the phone app started the sign-in
in the system browser, which cannot give the app its cookie.

Such a sign-in ends in an **`auth_handoffs`** row instead: a one-use code the browser
passes back to the app by its `orgbots://` link, redeemable only with the verifier whose
SHA-256 is the challenge — so another app that catches the link gets nothing. Only the
code's hash is kept, and a handoff is good for minutes.
"""

from __future__ import annotations

from typing import Any

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "060_oauth_sign_in"
down_revision: str | None = "059_big_files"
branch_labels = None
depends_on = None


def _uuid(name: str, *args: Any, **kw: Any) -> sa.Column[Any]:
    return sa.Column(name, postgresql.UUID(as_uuid=True), *args, **kw)


def upgrade() -> None:
    op.add_column(
        "oidc_states", sa.Column("provider", sa.Text, nullable=False, server_default="sso")
    )
    op.add_column("oidc_states", sa.Column("app_challenge", sa.Text, nullable=True))
    op.create_table(
        "auth_handoffs",
        sa.Column("code_hash", sa.LargeBinary, primary_key=True),
        _uuid("member_id", sa.ForeignKey("members.id", ondelete="CASCADE"), nullable=False),
        sa.Column("challenge", sa.Text, nullable=False),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )


def downgrade() -> None:
    op.drop_table("auth_handoffs")
    op.drop_column("oidc_states", "app_challenge")
    op.drop_column("oidc_states", "provider")
