"""067 bot conversations — a bot's chats with its person, kept apart from its inner one

Revision ID: 067_bot_conversations
Revises: 066_gallery_templates

Until now a bot had one conversation: every message it was ever sent, by its person or
by another bot, in one stream. **`bot_conversations`** splits that stream. A bot has any
number of `chat` conversations with its person — "New chat" starts one, and the history
lists them — and at most one `inner` conversation, where other agents' messages to it and
its work for them land (`domain.levels`: a main agent handing a project agent work), so
agent-to-agent traffic never fills the person's history.

**`bot_messages.conversation_id`** is the conversation a message is in.
**`bots.conversation_id`** is the person's current chat with the bot: where their next
message goes, and what the chat screen opens on. **`bots.working_conversation_id`** is
the conversation the bot's current turn is in — set when a turn starts, so what the turn
says lands beside what started it, and what it reads as "the conversation so far" is that
conversation's alone.

Existing messages are kept: each live bot gets one chat holding everything its person
and it said, titled by the person's first message, and an inner conversation holding
what other bots sent it, if any did.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "067_bot_conversations"
down_revision: str | None = "066_gallery_templates"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "bot_conversations",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "bot_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bots.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("kind", sa.Text, nullable=False, server_default="chat"),
        sa.Column("title", sa.Text, nullable=False, server_default=""),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.Column(
            "updated_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
        sa.CheckConstraint("kind IN ('chat','inner')", name="ck_bot_conversation_kind"),
    )
    op.create_index("ix_bot_conversations_bot", "bot_conversations", ["bot_id", "updated_at"])
    # One inner conversation per bot, at most.
    op.create_index(
        "ux_bot_conversations_inner",
        "bot_conversations",
        ["bot_id"],
        unique=True,
        postgresql_where=sa.text("kind = 'inner'"),
    )
    op.add_column(
        "bot_messages",
        sa.Column(
            "conversation_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("bot_conversations.id", ondelete="SET NULL"),
            nullable=True,
        ),
    )
    op.create_index("ix_bot_messages_conversation", "bot_messages", ["conversation_id", "seq"])
    op.add_column("bots", sa.Column("conversation_id", postgresql.UUID(as_uuid=True)))
    op.add_column("bots", sa.Column("working_conversation_id", postgresql.UUID(as_uuid=True)))

    op.execute(
        """
        INSERT INTO bot_conversations (id, bot_id, kind, title, created_at, updated_at)
        SELECT gen_random_uuid(), b.id, 'chat',
               COALESCE((SELECT left(m.content, 80) FROM bot_messages m
                          WHERE m.bot_id = b.id AND m.role = 'user'
                            AND COALESCE(m.payload->>'peer', 'false') <> 'true'
                          ORDER BY m.seq LIMIT 1), ''),
               COALESCE((SELECT min(m.created_at) FROM bot_messages m
                          WHERE m.bot_id = b.id), b.created_at),
               COALESCE((SELECT max(m.created_at) FROM bot_messages m
                          WHERE m.bot_id = b.id), b.updated_at)
          FROM bots b
         WHERE b.deleted_at IS NULL
        """
    )
    op.execute(
        """
        INSERT INTO bot_conversations (id, bot_id, kind, title, created_at, updated_at)
        SELECT gen_random_uuid(), m.bot_id, 'inner', '', min(m.created_at), max(m.created_at)
          FROM bot_messages m
         WHERE m.payload->>'peer' = 'true'
         GROUP BY m.bot_id
        """
    )
    op.execute(
        """
        UPDATE bots b SET conversation_id = c.id, working_conversation_id = c.id
          FROM bot_conversations c
         WHERE c.bot_id = b.id AND c.kind = 'chat'
        """
    )
    op.execute(
        """
        UPDATE bot_messages m SET conversation_id = c.id
          FROM bot_conversations c
         WHERE c.bot_id = m.bot_id
           AND c.kind = CASE WHEN m.payload->>'peer' = 'true' THEN 'inner' ELSE 'chat' END
        """
    )


def downgrade() -> None:
    op.drop_column("bots", "working_conversation_id")
    op.drop_column("bots", "conversation_id")
    op.drop_index("ix_bot_messages_conversation", table_name="bot_messages")
    op.drop_column("bot_messages", "conversation_id")
    op.drop_index("ux_bot_conversations_inner", table_name="bot_conversations")
    op.drop_index("ix_bot_conversations_bot", table_name="bot_conversations")
    op.drop_table("bot_conversations")
