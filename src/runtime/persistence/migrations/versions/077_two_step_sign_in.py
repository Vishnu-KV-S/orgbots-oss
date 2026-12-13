"""077 two-step sign-in with an authenticator app

Revision ID: 077_two_step_sign_in
Revises: 076_member_email_proof

On **`members`**: the authenticator secret, sealed with the credential cipher
(`totp_key_id`, `totp_nonce`, `totp_ciphertext`, bound to the member), when it was turned
on (`totp_enabled_at` — a secret without it is one being set up, not yet asked for), the
last 30-second step a code was used for (`totp_last_step`: a code works once), and the
wrong codes in a row (`totp_failures`) that lock the second step until
`totp_locked_until`.

**`member_recovery_codes`** — ten per member, for a lost phone: hashes only, each spent
once.

**`member_mfa_challenges`** — a sign-in that got as far as the first step and waits for
the code: its token's hash, the member, where to go after, and when it started.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "077_two_step_sign_in"
down_revision: str | None = "076_member_email_proof"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("members", sa.Column("totp_key_id", sa.Text, nullable=True))
    op.add_column("members", sa.Column("totp_nonce", sa.LargeBinary, nullable=True))
    op.add_column("members", sa.Column("totp_ciphertext", sa.LargeBinary, nullable=True))
    op.add_column(
        "members", sa.Column("totp_enabled_at", sa.DateTime(timezone=True), nullable=True)
    )
    op.add_column("members", sa.Column("totp_last_step", sa.BigInteger, nullable=True))
    op.add_column(
        "members",
        sa.Column("totp_failures", sa.Integer, nullable=False, server_default="0"),
    )
    op.add_column(
        "members", sa.Column("totp_locked_until", sa.DateTime(timezone=True), nullable=True)
    )
    op.create_table(
        "member_recovery_codes",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "member_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("members.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("code_hash", sa.LargeBinary, nullable=False),
        sa.Column("used_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )
    op.create_index("ix_member_recovery_codes_member", "member_recovery_codes", ["member_id"])
    op.create_table(
        "member_mfa_challenges",
        sa.Column("token_hash", sa.LargeBinary, primary_key=True),
        sa.Column(
            "member_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("members.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("return_to", sa.Text, nullable=False, server_default="/"),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )
    op.create_index("ix_member_mfa_challenges_member", "member_mfa_challenges", ["member_id"])


def downgrade() -> None:
    op.drop_index("ix_member_mfa_challenges_member", table_name="member_mfa_challenges")
    op.drop_table("member_mfa_challenges")
    op.drop_index("ix_member_recovery_codes_member", table_name="member_recovery_codes")
    op.drop_table("member_recovery_codes")
    for column in (
        "totp_locked_until",
        "totp_failures",
        "totp_last_step",
        "totp_enabled_at",
        "totp_ciphertext",
        "totp_nonce",
        "totp_key_id",
    ):
        op.drop_column("members", column)
