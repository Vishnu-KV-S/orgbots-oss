"""059 big files — the largest file is the organization's choice, and plays in pieces

Revision ID: 059_big_files
Revises: 058_robot_heads

A team drive file was at most 10 MB, fixed in code: a bot that downloaded a 21 MB video
could keep it nowhere a person could see it. The limit is now the organization's policy
— **`org_policies.max_file_mb`**, 200 MB unless an admin sets it otherwise (at most
1000: one `bytea` value cannot pass 1 GB).

A file that size is watched, not read whole: a video player asks for a few megabytes at
a time as it plays and seeks, and `/raw` answers each with `substring(data ...)`. That
is cheap only when Postgres can fetch just the TOAST chunks a slice covers, which it can
for a value stored uncompressed — so **`team_file_blobs.data`** is set to `STORAGE
EXTERNAL`. Media is compressed already, and pglz rarely won anything on a PDF or an
image either; rows stored before keep their storage until rewritten, and still read
correctly (a slice of a compressed value decompresses it first).
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision: str = "059_big_files"
down_revision: str | None = "058_robot_heads"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column(
        "org_policies",
        sa.Column("max_file_mb", sa.Integer, nullable=False, server_default="200"),
    )
    op.execute("ALTER TABLE team_file_blobs ALTER COLUMN data SET STORAGE EXTERNAL")


def downgrade() -> None:
    op.execute("ALTER TABLE team_file_blobs ALTER COLUMN data SET STORAGE EXTENDED")
    op.drop_column("org_policies", "max_file_mb")
