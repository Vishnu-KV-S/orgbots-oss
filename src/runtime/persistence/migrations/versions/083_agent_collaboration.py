"""083 agent collaboration — peer threads, requests between agents, collaboration settings

Revision ID: 083_agent_collaboration
Revises: 082_push_level

Bots working with bots lost work in four ways: a run wrote to whatever conversation the
bot was in *now*; one `inner` conversation mixed every sender's messages; a message to a
busy or failing agent could vanish; and nothing told anyone. This migration is the data
half of fixing that (docs/plans/agent-collaboration.md).

- **Peer threads.** `bot_conversations.kind` gains `peer`, with **`peer_bot_id`**: one
  thread per pair of agents, on each side. Every `inner` conversation is split into
  threads by sender (below) and the `inner` kind goes. `summary`/`summary_seq` keep a
  short summary of a long thread's older messages, so a request reads its own chain and
  not an unrelated one from last month.
- **`bot_requests`** — every ask from one agent to another is a row with a state, so a
  request that was dropped, failed or never answered is always listed somewhere.
  `bot_wakes.request_id` links the wake that carries one.
- **`bot_run_links`** — which bot, conversation and request a run belongs to, fixed when
  it starts. Every message the run writes goes to that conversation, whatever the bot's
  current chat is by then; and a run that ends badly can be found, told and retried.
- **Settings** — `bot_projects.settings`, `bots.settings` (a main agent's), and
  `org_policies.collab` (defaults, ceilings, retention), all JSON checked by
  `domain.collab`.
- Small columns for follow-ups: task activity and escalation marks, a routine firing's
  `outcome`, a `person` wake (a person's message waiting for a peer turn to finish) and a
  `cancelled` wake status.

**Splitting `inner`.** A person-side (`user`) message in it carries `from_bot_id`, and
goes to the thread with that bot. Anything else — the bot's replies, its activity — goes
to the thread of the nearest earlier message that had a sender. What precedes every
sender goes to a thread with no peer, titled "Earlier messages". Downgrade merges the
threads back into one `inner` conversation per bot.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "083_agent_collaboration"
down_revision: str | None = "082_push_level"
branch_labels = None
depends_on = None

_UUID = postgresql.UUID(as_uuid=True)
_JSONB = postgresql.JSONB


def _now(name: str) -> sa.Column:  # type: ignore[type-arg]
    return sa.Column(name, sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now())


SPLIT_INNER = """
WITH inner_messages AS (
    SELECT m.id, m.seq, m.bot_id, m.conversation_id AS inner_id,
           CASE WHEN m.role = 'user' AND (m.payload->>'from_bot_id') ~
                     '^[0-9a-fA-F-]{36}$'
                THEN (m.payload->>'from_bot_id')::uuid END AS sender
      FROM bot_messages m
      JOIN bot_conversations c ON c.id = m.conversation_id AND c.kind = 'inner'
),
grouped AS (
    -- A running count of senders seen: each message belongs with the last one seen.
    SELECT *, count(sender) OVER (PARTITION BY inner_id ORDER BY seq) AS grp
      FROM inner_messages
),
owned AS (
    SELECT id, bot_id, inner_id,
           (max(sender::text) OVER (PARTITION BY inner_id, grp))::uuid AS peer
      FROM grouped
)
SELECT id, bot_id, inner_id, peer FROM owned
"""


def upgrade() -> None:
    # --- peer threads -------------------------------------------------------------
    op.add_column(
        "bot_conversations",
        sa.Column("peer_bot_id", _UUID, sa.ForeignKey("bots.id", ondelete="SET NULL")),
    )
    op.add_column(
        "bot_conversations", sa.Column("summary", sa.Text, nullable=False, server_default="")
    )
    op.add_column(
        "bot_conversations",
        sa.Column("summary_seq", sa.BigInteger, nullable=False, server_default="0"),
    )
    op.drop_constraint("ck_bot_conversation_kind", "bot_conversations", type_="check")
    op.create_check_constraint(
        "ck_bot_conversation_kind", "bot_conversations", "kind IN ('chat','inner','peer')"
    )
    op.execute(f"CREATE TEMP TABLE _split AS {SPLIT_INNER}")
    # One thread per (bot, peer); a NULL peer is the "Earlier messages" thread.
    op.execute(
        """
        CREATE TEMP TABLE _threads AS
        SELECT gen_random_uuid() AS id, bot_id, inner_id, peer
          FROM (SELECT DISTINCT bot_id, inner_id, peer FROM _split) d
        """
    )
    op.execute(
        """
        INSERT INTO bot_conversations (id, bot_id, kind, title, peer_bot_id,
                                       created_at, updated_at)
        SELECT t.id, t.bot_id, 'peer',
               CASE WHEN t.peer IS NULL THEN 'Earlier messages' ELSE '' END,
               (SELECT b.id FROM bots b WHERE b.id = t.peer),
               (SELECT min(m.created_at) FROM bot_messages m JOIN _split s ON s.id = m.id
                 WHERE s.inner_id = t.inner_id AND s.peer IS NOT DISTINCT FROM t.peer),
               (SELECT max(m.created_at) FROM bot_messages m JOIN _split s ON s.id = m.id
                 WHERE s.inner_id = t.inner_id AND s.peer IS NOT DISTINCT FROM t.peer)
          FROM _threads t
        """
    )
    op.execute(
        """
        UPDATE bot_messages m SET conversation_id = t.id
          FROM _split s JOIN _threads t
            ON t.inner_id = s.inner_id AND t.peer IS NOT DISTINCT FROM s.peer
         WHERE m.id = s.id
        """
    )
    # A turn that was working in an inner conversation finishes in its person's chat.
    op.execute(
        """
        UPDATE bots b SET working_conversation_id = b.conversation_id
         WHERE working_conversation_id IN (SELECT id FROM bot_conversations WHERE kind = 'inner')
        """
    )
    op.execute("DELETE FROM bot_conversations WHERE kind = 'inner'")
    op.execute("DROP TABLE _threads")
    op.execute("DROP TABLE _split")
    op.drop_index("ux_bot_conversations_inner", table_name="bot_conversations")
    op.drop_constraint("ck_bot_conversation_kind", "bot_conversations", type_="check")
    op.create_check_constraint(
        "ck_bot_conversation_kind", "bot_conversations", "kind IN ('chat','peer')"
    )
    op.create_index(
        "ux_bot_conversations_peer",
        "bot_conversations",
        ["bot_id", "peer_bot_id"],
        unique=True,
        postgresql_where=sa.text("kind = 'peer' AND peer_bot_id IS NOT NULL"),
    )

    # --- requests between agents ---------------------------------------------------
    op.create_table(
        "bot_requests",
        sa.Column("id", _UUID, primary_key=True),
        sa.Column(
            "organization_id",
            _UUID,
            sa.ForeignKey("organizations.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("project_id", _UUID, nullable=True),
        sa.Column("from_bot_id", _UUID, sa.ForeignKey("bots.id", ondelete="SET NULL")),
        sa.Column("to_bot_id", _UUID, sa.ForeignKey("bots.id", ondelete="CASCADE"), nullable=False),
        sa.Column("kind", sa.Text, nullable=False),
        sa.Column("task_id", _UUID, sa.ForeignKey("bot_project_tasks.id", ondelete="SET NULL")),
        sa.Column("message_id", _UUID, nullable=True),
        sa.Column("reply_conversation_id", _UUID, nullable=True),
        sa.Column("summary", sa.Text, nullable=False, server_default=""),
        sa.Column("state", sa.Text, nullable=False, server_default="queued"),
        sa.Column("state_reason", sa.Text, nullable=False, server_default=""),
        sa.Column("run_id", _UUID, nullable=True),
        sa.Column("hops", sa.Integer, nullable=False, server_default="0"),
        sa.Column("attempts", sa.Integer, nullable=False, server_default="0"),
        sa.Column("due_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("nudged_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("escalated_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("dismissed_at", sa.DateTime(timezone=True), nullable=True),
        _now("created_at"),
        _now("updated_at"),
        sa.Column("finished_at", sa.DateTime(timezone=True), nullable=True),
        sa.CheckConstraint(
            "kind IN ('message','handoff','helper','task_notice','group_mention')",
            name="ck_bot_request_kind",
        ),
        sa.CheckConstraint(
            "state IN ('queued','working','waiting_person','answered','owned','done',"
            "'dropped','failed','cancelled')",
            name="ck_bot_request_state",
        ),
    )
    op.create_index("ix_bot_requests_to", "bot_requests", ["to_bot_id", "state"])
    op.create_index("ix_bot_requests_from", "bot_requests", ["from_bot_id", "state"])
    op.create_index(
        "ix_bot_requests_project", "bot_requests", ["project_id", "state", "updated_at"]
    )
    op.create_index("ix_bot_requests_org", "bot_requests", ["organization_id", "updated_at"])
    op.add_column("bot_wakes", sa.Column("request_id", _UUID, nullable=True))
    op.drop_constraint("ck_bot_wake_kind", "bot_wakes", type_="check")
    op.create_check_constraint(
        "ck_bot_wake_kind", "bot_wakes", "kind IN ('group','message','check','event','person')"
    )
    op.drop_constraint("ck_bot_wake_status", "bot_wakes", type_="check")
    op.create_check_constraint(
        "ck_bot_wake_status", "bot_wakes", "status IN ('queued','started','skipped','cancelled')"
    )
    op.create_index("ix_bot_wakes_finished", "bot_wakes", ["status", "created_at"])

    # --- runs pinned to a conversation ---------------------------------------------
    op.create_table(
        "bot_run_links",
        sa.Column("run_id", _UUID, primary_key=True),
        sa.Column("bot_id", _UUID, sa.ForeignKey("bots.id", ondelete="CASCADE"), nullable=False),
        sa.Column(
            "conversation_id",
            _UUID,
            sa.ForeignKey("bot_conversations.id", ondelete="SET NULL"),
            nullable=True,
        ),
        sa.Column("request_id", _UUID, nullable=True),
        sa.Column("source", sa.Text, nullable=False, server_default="person"),
        sa.Column("outcome", sa.Text, nullable=False, server_default=""),
        sa.Column("acknowledged_at", sa.DateTime(timezone=True), nullable=True),
        _now("created_at"),
    )
    op.create_index("ix_bot_run_links_bot", "bot_run_links", ["bot_id", "created_at"])

    # --- settings ------------------------------------------------------------------
    op.add_column(
        "bot_projects",
        sa.Column("settings", _JSONB, nullable=False, server_default=sa.text("'{}'::jsonb")),
    )
    op.add_column(
        "bots", sa.Column("settings", _JSONB, nullable=False, server_default=sa.text("'{}'::jsonb"))
    )
    op.add_column(
        "org_policies",
        sa.Column("collab", _JSONB, nullable=False, server_default=sa.text("'{}'::jsonb")),
    )

    # --- small columns -------------------------------------------------------------
    op.add_column("bot_project_tasks", sa.Column("last_activity_at", sa.DateTime(timezone=True)))
    op.execute("UPDATE bot_project_tasks SET last_activity_at = updated_at")
    op.add_column("bot_project_tasks", sa.Column("nudged_at", sa.DateTime(timezone=True)))
    op.add_column("bot_project_tasks", sa.Column("escalated_at", sa.DateTime(timezone=True)))
    op.add_column(
        "bot_project_tasks",
        sa.Column("review_rounds", sa.Integer, nullable=False, server_default="0"),
    )
    op.add_column("bot_project_tasks", sa.Column("block_reason", sa.Text, server_default=""))
    op.add_column(
        "bot_routine_runs", sa.Column("outcome", sa.Text, nullable=False, server_default="")
    )


def downgrade() -> None:
    op.drop_column("bot_routine_runs", "outcome")
    for column in (
        "block_reason",
        "review_rounds",
        "escalated_at",
        "nudged_at",
        "last_activity_at",
    ):
        op.drop_column("bot_project_tasks", column)
    op.drop_column("org_policies", "collab")
    op.drop_column("bots", "settings")
    op.drop_column("bot_projects", "settings")
    op.drop_index("ix_bot_run_links_bot", table_name="bot_run_links")
    op.drop_table("bot_run_links")
    op.drop_index("ix_bot_wakes_finished", table_name="bot_wakes")
    op.execute("DELETE FROM bot_wakes WHERE kind = 'person'")
    op.execute("UPDATE bot_wakes SET status = 'skipped' WHERE status = 'cancelled'")
    op.drop_constraint("ck_bot_wake_status", "bot_wakes", type_="check")
    op.create_check_constraint(
        "ck_bot_wake_status", "bot_wakes", "status IN ('queued','started','skipped')"
    )
    op.drop_constraint("ck_bot_wake_kind", "bot_wakes", type_="check")
    op.create_check_constraint(
        "ck_bot_wake_kind", "bot_wakes", "kind IN ('group','message','check','event')"
    )
    op.drop_column("bot_wakes", "request_id")
    for index in (
        "ix_bot_requests_org",
        "ix_bot_requests_project",
        "ix_bot_requests_from",
        "ix_bot_requests_to",
    ):
        op.drop_index(index, table_name="bot_requests")
    op.drop_table("bot_requests")

    # Peer threads merge back into one inner conversation per bot.
    op.drop_index("ux_bot_conversations_peer", table_name="bot_conversations")
    op.drop_constraint("ck_bot_conversation_kind", "bot_conversations", type_="check")
    op.create_check_constraint(
        "ck_bot_conversation_kind", "bot_conversations", "kind IN ('chat','inner','peer')"
    )
    op.execute(
        """
        INSERT INTO bot_conversations (id, bot_id, kind, title, created_at, updated_at)
        SELECT gen_random_uuid(), bot_id, 'inner', '', min(created_at), max(updated_at)
          FROM bot_conversations WHERE kind = 'peer' GROUP BY bot_id
        """
    )
    op.execute(
        """
        UPDATE bot_messages m SET conversation_id = i.id
          FROM bot_conversations p JOIN bot_conversations i
            ON i.bot_id = p.bot_id AND i.kind = 'inner'
         WHERE m.conversation_id = p.id AND p.kind = 'peer'
        """
    )
    op.execute(
        """
        UPDATE bots b SET working_conversation_id = b.conversation_id
         WHERE working_conversation_id IN (SELECT id FROM bot_conversations WHERE kind = 'peer')
        """
    )
    op.execute("DELETE FROM bot_conversations WHERE kind = 'peer'")
    op.drop_constraint("ck_bot_conversation_kind", "bot_conversations", type_="check")
    op.create_check_constraint(
        "ck_bot_conversation_kind", "bot_conversations", "kind IN ('chat','inner')"
    )
    op.create_index(
        "ux_bot_conversations_inner",
        "bot_conversations",
        ["bot_id"],
        unique=True,
        postgresql_where=sa.text("kind = 'inner'"),
    )
    op.drop_column("bot_conversations", "summary_seq")
    op.drop_column("bot_conversations", "summary")
    op.drop_column("bot_conversations", "peer_bot_id")
