"""072 connectors that sign in — OAuth, and logins for built-in connectors

Revision ID: 072_connector_oauth
Revises: 071_memory_facts

**`bot_connectors.auth_kind`** gains `oauth` — the sealed secret is a token set (access
token, refresh token, when it expires, where to refresh it) from "Connect with …" — and
`login` — the sealed secret is a built-in connector's login fields as JSON, a mailbox's
address and app password say (`gateway.native`).

**`bot_connector_authorizations`** is a sign-in in progress: the browser has gone to the
provider and will come back to `/v1/connectors/oauth/callback` with `state`. It holds,
sealed, what finishing needs — the PKCE verifier and the client (registered with the
server for an MCP server that registers clients itself) — and whose sign-in it is. A row
is taken once and lives at most `AUTHORIZATION_TTL` (`gateway.connect_oauth`).
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "072_connector_oauth"
down_revision: str | None = "071_memory_facts"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.drop_constraint("ck_connector_auth", "bot_connectors", type_="check")
    op.create_check_constraint(
        "ck_connector_auth",
        "bot_connectors",
        "auth_kind IN ('none','bearer','header','oauth','login')",
    )
    op.create_table(
        "bot_connector_authorizations",
        sa.Column("state", sa.Text, primary_key=True),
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
        sa.Column("connector_id", postgresql.UUID(as_uuid=True), nullable=True),
        sa.Column("catalog_key", sa.Text, nullable=True),
        sa.Column("provider", sa.Text, nullable=False),
        sa.Column("url", sa.Text, nullable=False),
        sa.Column("title", sa.Text, nullable=False, server_default=""),
        sa.Column("name", sa.Text, nullable=False, server_default=""),
        sa.Column("return_to", sa.Text, nullable=False, server_default="/"),
        sa.Column("secret_key_id", sa.Text, nullable=False),
        sa.Column("secret_nonce", sa.LargeBinary, nullable=False),
        sa.Column("secret_ciphertext", sa.LargeBinary, nullable=False),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )


def downgrade() -> None:
    op.drop_table("bot_connector_authorizations")
    op.execute("DELETE FROM bot_connectors WHERE auth_kind IN ('oauth','login')")
    op.drop_constraint("ck_connector_auth", "bot_connectors", type_="check")
    op.create_check_constraint(
        "ck_connector_auth", "bot_connectors", "auth_kind IN ('none','bearer','header')"
    )
