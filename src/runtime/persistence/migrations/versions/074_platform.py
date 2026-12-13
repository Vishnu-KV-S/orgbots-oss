"""074 platform — plans, subscriptions, resellers and the platform's API keys

Revision ID: 074_platform
Revises: 073_calendar

The tables a hosted runtime sells from (`domain.platform`). Every one is new; no
existing table gains a column, so a server still on 073's code reads and writes exactly
what it did.

**`platform_settings`** is the platform's one page of API keys: a value per key, the
secret ones sealed with the vault's cipher (`gateway.vault`, AAD `platform:<key>`) and
only a hint of them kept in the clear. AI keys are not here — they are credentials
(`credentials`) of the platform organization, fetched per call like a customer's own.

**`platform_admins`** are the people besides `Settings.platform_admins` who may open the
platform panel, by email.

**`resellers`** sell under their own name, link (`code`) and domain; **`reseller_staff`**
are the people who may open a reseller's panel, by email.

**`plans`** are what an organization may be on: the platform's (`reseller_id` NULL) and a
reseller's own, which resell one of the platform's (`base_plan_id`) at their own price.

**`org_accounts`** is an organization's place on the platform: whose customer it is
(`reseller_id`), whether it is suspended, and the payment provider's customer ids. An
organization with no row is an active, direct customer on the free plan.

**`subscriptions`** are an organization's plans over time, the live one being the newest
in a live status; **`payments`** are the money that came in, with the reseller's
commission fixed at the moment it was paid; **`billing_events`** are the webhook events
already handled, so a provider's retry is a no-op.

**`usage_ledger`** gains an index on `(organization_id, created_at)` for the month's AI
spend a plan's allowance is held to.
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "074_platform"
down_revision: str | None = "073_calendar"
branch_labels = None
depends_on = None

PLATFORM_ORGANIZATION = "00000000-0000-4000-8000-0000000000a0"


def _uuid(name: str, *args: object, **kw: object) -> sa.Column:
    return sa.Column(name, postgresql.UUID(as_uuid=True), *args, **kw)  # type: ignore[arg-type]


def _at(name: str) -> sa.Column:
    return sa.Column(name, sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now())


def _jsonb(name: str, default: str) -> sa.Column:
    return sa.Column(name, postgresql.JSONB, nullable=False, server_default=sa.text(default))


def upgrade() -> None:
    op.execute(
        "INSERT INTO organizations (id, name) "
        f"VALUES ('{PLATFORM_ORGANIZATION}', 'Platform') ON CONFLICT (id) DO NOTHING"
    )

    op.create_table(
        "platform_settings",
        sa.Column("key", sa.Text, primary_key=True),
        sa.Column("value", sa.Text, nullable=False, server_default=""),
        sa.Column("key_id", sa.Text, nullable=True),
        sa.Column("nonce", sa.LargeBinary, nullable=True),
        sa.Column("ciphertext", sa.LargeBinary, nullable=True),
        sa.Column("hint", sa.Text, nullable=False, server_default=""),
        sa.Column("updated_by", sa.Text, nullable=False, server_default=""),
        _at("updated_at"),
    )

    op.create_table(
        "platform_admins",
        sa.Column("email", sa.Text, primary_key=True),
        sa.Column("added_by", sa.Text, nullable=False, server_default=""),
        _at("created_at"),
    )

    op.create_table(
        "resellers",
        _uuid("id", primary_key=True),
        sa.Column("name", sa.Text, nullable=False),
        sa.Column("code", sa.Text, nullable=False, unique=True),
        sa.Column("status", sa.Text, nullable=False, server_default="active"),
        sa.Column("contact_email", sa.Text, nullable=False, server_default=""),
        sa.Column("domain", sa.Text, nullable=True, unique=True),
        _jsonb("brand", "'{}'::jsonb"),
        sa.Column("commission_pct", sa.Integer, nullable=False, server_default="20"),
        sa.Column("notes", sa.Text, nullable=False, server_default=""),
        _at("created_at"),
        _at("updated_at"),
        sa.CheckConstraint("status IN ('active', 'suspended')", name="ck_reseller_status"),
        sa.CheckConstraint("commission_pct BETWEEN 0 AND 100", name="ck_reseller_commission"),
    )

    op.create_table(
        "reseller_staff",
        _uuid(
            "reseller_id",
            sa.ForeignKey("resellers.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("email", sa.Text, primary_key=True),
        sa.Column("role", sa.Text, nullable=False, server_default="owner"),
        _at("created_at"),
        sa.CheckConstraint("role IN ('owner', 'staff')", name="ck_reseller_staff_role"),
    )
    op.create_index("ix_reseller_staff_email", "reseller_staff", ["email"])

    op.create_table(
        "plans",
        _uuid("id", primary_key=True),
        _uuid("reseller_id", sa.ForeignKey("resellers.id", ondelete="CASCADE"), nullable=True),
        _uuid("base_plan_id", sa.ForeignKey("plans.id"), nullable=True),
        sa.Column("code", sa.Text, nullable=False),
        sa.Column("name", sa.Text, nullable=False),
        sa.Column("description", sa.Text, nullable=False, server_default=""),
        sa.Column("price_cents", sa.Integer, nullable=False, server_default="0"),
        sa.Column("yearly_price_cents", sa.Integer, nullable=False, server_default="0"),
        sa.Column("currency", sa.Text, nullable=False, server_default="usd"),
        sa.Column("trial_days", sa.Integer, nullable=False, server_default="0"),
        _jsonb("limits", "'{}'::jsonb"),
        _jsonb("features", "'[]'::jsonb"),
        sa.Column("public", sa.Boolean, nullable=False, server_default=sa.true()),
        sa.Column("active", sa.Boolean, nullable=False, server_default=sa.true()),
        sa.Column("position", sa.Integer, nullable=False, server_default="0"),
        _jsonb("provider_ids", "'{}'::jsonb"),
        _at("created_at"),
        _at("updated_at"),
        sa.CheckConstraint(
            "price_cents >= 0 AND yearly_price_cents >= 0 AND trial_days >= 0",
            name="ck_plan_prices",
        ),
    )
    op.execute(
        "CREATE UNIQUE INDEX uq_plan_code ON plans "
        "(COALESCE(reseller_id, '00000000-0000-0000-0000-000000000000'::uuid), code)"
    )

    op.create_table(
        "org_accounts",
        _uuid("organization_id", sa.ForeignKey("organizations.id"), primary_key=True),
        _uuid("reseller_id", sa.ForeignKey("resellers.id"), nullable=True),
        sa.Column("status", sa.Text, nullable=False, server_default="active"),
        sa.Column("suspended_reason", sa.Text, nullable=False, server_default=""),
        sa.Column("owner_email", sa.Text, nullable=False, server_default=""),
        sa.Column("signup_source", sa.Text, nullable=False, server_default=""),
        _jsonb("customer_ids", "'{}'::jsonb"),
        _at("created_at"),
        _at("updated_at"),
        sa.CheckConstraint("status IN ('active', 'suspended')", name="ck_org_account_status"),
    )
    op.create_index("ix_org_accounts_reseller", "org_accounts", ["reseller_id"])

    op.create_table(
        "subscriptions",
        _uuid("id", primary_key=True),
        _uuid("organization_id", sa.ForeignKey("organizations.id"), nullable=False),
        _uuid("plan_id", sa.ForeignKey("plans.id"), nullable=False),
        sa.Column("status", sa.Text, nullable=False),
        sa.Column("interval", sa.Text, nullable=False, server_default="month"),
        sa.Column("provider", sa.Text, nullable=False),
        sa.Column("provider_ref", sa.Text, nullable=False, server_default=""),
        sa.Column("current_period_end", sa.DateTime(timezone=True), nullable=True),
        sa.Column("cancel_at_period_end", sa.Boolean, nullable=False, server_default=sa.false()),
        _at("created_at"),
        _at("updated_at"),
        sa.CheckConstraint(
            "status IN ('pending', 'trialing', 'active', 'past_due', 'canceled', 'expired')",
            name="ck_subscription_status",
        ),
        sa.CheckConstraint("interval IN ('month', 'year')", name="ck_subscription_interval"),
    )
    op.create_index(
        "ix_subscriptions_org", "subscriptions", ["organization_id", sa.text("created_at DESC")]
    )
    op.execute(
        "CREATE UNIQUE INDEX uq_subscription_ref ON subscriptions (provider, provider_ref) "
        "WHERE provider_ref <> ''"
    )

    op.create_table(
        "payments",
        _uuid("id", primary_key=True),
        _uuid("organization_id", sa.ForeignKey("organizations.id"), nullable=False),
        _uuid("subscription_id", sa.ForeignKey("subscriptions.id"), nullable=True),
        _uuid("reseller_id", sa.ForeignKey("resellers.id"), nullable=True),
        sa.Column("provider", sa.Text, nullable=False),
        sa.Column("provider_ref", sa.Text, nullable=False),
        sa.Column("amount_cents", sa.BigInteger, nullable=False),
        sa.Column("currency", sa.Text, nullable=False),
        sa.Column("status", sa.Text, nullable=False, server_default="paid"),
        sa.Column("commission_cents", sa.BigInteger, nullable=False, server_default="0"),
        sa.Column("description", sa.Text, nullable=False, server_default=""),
        _at("occurred_at"),
        sa.UniqueConstraint("provider", "provider_ref", name="uq_payment_ref"),
    )
    op.create_index("ix_payments_occurred", "payments", [sa.text("occurred_at DESC")])
    op.create_index("ix_payments_reseller", "payments", ["reseller_id"])

    op.create_table(
        "billing_events",
        sa.Column("provider", sa.Text, primary_key=True),
        sa.Column("event_id", sa.Text, primary_key=True),
        _at("received_at"),
    )

    op.create_index("ix_usage_org_created", "usage_ledger", ["organization_id", "created_at"])


def downgrade() -> None:
    op.drop_index("ix_usage_org_created", table_name="usage_ledger")
    for table in (
        "billing_events",
        "payments",
        "subscriptions",
        "org_accounts",
        "plans",
        "reseller_staff",
        "resellers",
        "platform_admins",
        "platform_settings",
    ):
        op.drop_table(table)
