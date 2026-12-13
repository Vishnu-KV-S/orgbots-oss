"""The platform — what a hosted runtime sells, and to whom.

A runtime is one of two editions (`Settings.edition`). **Self-hosted** is what it has
always been: one organization or one company, every feature on, no plans, no billing;
whoever runs it pays their model vendor directly. **SaaS** is the same runtime offered
to the public: anyone may sign up (with Google or GitHub), each sign-up gets an
organization of their own, and an organization's **plan** decides how many agents and
people it may have and how much AI it may spend a month on the platform's keys.

Three kinds of people run a SaaS runtime, and each has a panel of their own:

- **Platform admins** (`Settings.platform_admins`, and those they add) see every
  organization, set plans and prices, manage resellers, and keep the one page of API
  keys the platform runs on (`INTEGRATIONS`).
- **Resellers** sell the platform under their own name: customers who sign up through a
  reseller's link or domain are theirs, on the reseller's prices, and the reseller earns
  a commission on what those customers pay.
- **Customers** — an organization's owners and admins — choose a plan, pay, and may
  bring their own AI keys (`LLM_PROVIDERS`) when their plan allows.

Pure: no I/O. The tables are migration 074; the rules that touch them are
`runtime.runtime.platform`.
"""

from __future__ import annotations

import hashlib
import hmac
import re
import time
from dataclasses import dataclass, field
from typing import Any, Literal

Edition = Literal["self_hosted", "saas"]
AccountStatus = Literal["active", "suspended"]
SubscriptionStatus = Literal["trialing", "active", "past_due", "canceled", "expired"]
PaymentProvider = Literal["stripe", "razorpay", "revenuecat", "manual"]

PLATFORM_ORGANIZATION = "00000000-0000-4000-8000-0000000000a0"
"""The organization the platform's own credentials are kept under — its AI keys, in the
credential store (`gateway.credentials`) beside every customer's own. Never a customer's:
nobody signs in to it, and its row exists only so the store's foreign key holds."""

LIVE_STATUSES: frozenset[str] = frozenset({"trialing", "active", "past_due"})
"""A subscription in one of these gives its plan; any other falls back to the free plan.
`past_due` keeps the plan while the payment provider retries — cutting someone off on
the first declined card loses customers a retry would have kept."""


class PlatformError(ValueError):
    """A request the platform's rules refuse. The message is shown to the person."""


class PlanLimitError(PlatformError):
    """An organization asked for more than its plan gives."""


# --- plans ------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Limits:
    """What a plan gives. None is unlimited."""

    max_agents: int | None = None
    max_members: int | None = None
    monthly_ai_cents: int | None = None
    """AI spend a month on the platform's keys, in **US cents** whatever the plan's
    currency — model prices, and so the usage ledger it is held against, are in USD.
    Spend on the organization's
    own keys is never counted: they pay their vendor themselves."""
    byok: bool = True
    """Whether the organization may add its own AI keys."""

    @classmethod
    def of(cls, raw: dict[str, Any] | None) -> Limits:
        raw = raw or {}

        def num(name: str) -> int | None:
            value = raw.get(name)
            if value is None or value == "":
                return None
            n = int(value)
            if n < 0:
                raise PlatformError(f"{name} can't be negative")
            return n

        return cls(
            max_agents=num("max_agents"),
            max_members=num("max_members"),
            monthly_ai_cents=num("monthly_ai_cents"),
            byok=bool(raw.get("byok", True)),
        )

    def as_dict(self) -> dict[str, Any]:
        return {
            "max_agents": self.max_agents,
            "max_members": self.max_members,
            "monthly_ai_cents": self.monthly_ai_cents,
            "byok": self.byok,
        }


UNLIMITED = Limits()
"""A self-hosted runtime's limits, and a platform admin's view of any organization."""

FREE_PLAN_CODE = "free"

DEFAULT_PLANS: tuple[dict[str, Any], ...] = (
    {
        "code": FREE_PLAN_CODE,
        "name": "Free",
        "description": "Try it out with a couple of agents.",
        "price_cents": 0,
        "yearly_price_cents": 0,
        "limits": {"max_agents": 2, "max_members": 1, "monthly_ai_cents": 100, "byok": True},
        "features": ["2 agents", "$1 of AI a month", "Bring your own AI keys"],
    },
    {
        "code": "pro",
        "name": "Pro",
        "description": "For one person who works with agents every day.",
        "price_cents": 2000,
        "yearly_price_cents": 20000,
        "limits": {"max_agents": 20, "max_members": 1, "monthly_ai_cents": 1500, "byok": True},
        "features": ["20 agents", "$15 of AI a month", "Every model", "Bring your own AI keys"],
    },
    {
        "code": "team",
        "name": "Team",
        "description": "For a team sharing agents, projects and a drive.",
        "price_cents": 6000,
        "yearly_price_cents": 60000,
        "limits": {"max_agents": 100, "max_members": 10, "monthly_ai_cents": 5000, "byok": True},
        "features": ["100 agents", "10 people", "$50 of AI a month", "Admin controls"],
    },
)
"""The plans a new SaaS runtime starts with, made the first time anyone asks. Platform
admins change them from there; nothing reads this tuple after the first seed."""

_CODE = re.compile(r"^[a-z0-9][a-z0-9-]{0,39}$")


def check_code(value: str, what: str = "code") -> str:
    code = value.strip().lower()
    if not _CODE.match(code):
        raise PlatformError(
            f"a {what} is lowercase letters, digits and dashes, up to 40 (got {value!r})"
        )
    return code


def month_start(now_epoch: float | None = None) -> tuple[int, int]:
    """(year, month) of the calendar month in UTC — the window a plan's AI allowance is
    counted over."""
    t = time.gmtime(now_epoch if now_epoch is not None else time.time())
    return t.tm_year, t.tm_mon


# --- resellers --------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Brand:
    """How a reseller's customers see the product."""

    app_name: str = ""
    logo_url: str = ""
    accent: str = ""
    """A CSS colour, `#rrggbb`."""
    support_email: str = ""

    @classmethod
    def of(cls, raw: dict[str, Any] | None) -> Brand:
        raw = raw or {}
        accent = str(raw.get("accent") or "").strip()
        if accent and not re.fullmatch(r"#[0-9a-fA-F]{6}", accent):
            raise PlatformError("the accent colour is #rrggbb")
        logo = str(raw.get("logo_url") or "").strip()
        if logo and not logo.startswith("https://"):
            raise PlatformError("the logo is an https:// address")
        return cls(
            app_name=str(raw.get("app_name") or "").strip()[:60],
            logo_url=logo[:500],
            accent=accent,
            support_email=str(raw.get("support_email") or "").strip()[:254],
        )

    def as_dict(self) -> dict[str, str]:
        return {
            "app_name": self.app_name,
            "logo_url": self.logo_url,
            "accent": self.accent,
            "support_email": self.support_email,
        }


def clean_domain(value: str) -> str:
    """A host name a reseller serves the product on — no scheme, no path, no port."""
    host = value.strip().lower().removeprefix("https://").removeprefix("http://")
    host = host.split("/", 1)[0]
    if not host:
        return ""
    if not re.fullmatch(r"[a-z0-9.-]{3,253}", host) or "." not in host:
        raise PlatformError(f"{value!r} is not a domain name")
    return host


def commission_cents(amount_cents: int, commission_pct: int) -> int:
    """A reseller's share of a payment, rounded down — a cent never paid twice."""
    return amount_cents * max(0, min(commission_pct, 100)) // 100


# --- the API keys page --------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Integration:
    """One value on the platform's API keys page.

    `setting` names the `Settings` field it fills in, when there is one: a saved value
    takes the place of the environment's in the API at once and in the worker at its
    next start (`applies`). An integration without a setting is read where it is used —
    the payment providers, and every AI key, which the model gateway fetches per call."""

    key: str
    label: str
    group: str
    secret: bool = True
    setting: str | None = None
    help: str = ""
    placeholder: str = ""
    applies: Literal["now", "restart"] = "now"


INTEGRATION_GROUPS: tuple[tuple[str, str], ...] = (
    ("signin", "Sign-in"),
    ("payments", "Payments"),
    ("ai", "AI providers"),
    ("apps", "Connected apps"),
    ("tools", "Search, embeddings and push"),
)

INTEGRATIONS: tuple[Integration, ...] = (
    # sign-in
    Integration(
        "google_client_id",
        "Google client ID",
        "signin",
        secret=False,
        setting="google_client_id",
        help="Google Cloud Console → APIs & Services → Credentials → OAuth client (Web). "
        "Redirect URI: {ui_url}/rt/v1/auth/oauth/google/callback",
    ),
    Integration(
        "google_client_secret", "Google client secret", "signin", setting="google_client_secret"
    ),
    Integration(
        "github_client_id",
        "GitHub client ID",
        "signin",
        secret=False,
        setting="github_client_id",
        help="GitHub → Settings → Developer settings → OAuth Apps. "
        "Callback: {ui_url}/rt/v1/auth/oauth/github/callback",
    ),
    Integration(
        "github_client_secret", "GitHub client secret", "signin", setting="github_client_secret"
    ),
    # payments
    Integration(
        "stripe_secret_key",
        "Stripe secret key",
        "payments",
        help="Stripe Dashboard → Developers → API keys (sk_live_… or sk_test_…).",
        placeholder="sk_live_…",
    ),
    Integration(
        "stripe_webhook_secret",
        "Stripe webhook signing secret",
        "payments",
        help="Add an endpoint at {public_url}/v1/billing/webhooks/stripe for checkout.session."
        "completed, invoice.paid, customer.subscription.updated and .deleted.",
        placeholder="whsec_…",
    ),
    Integration(
        "razorpay_key_id",
        "Razorpay key ID",
        "payments",
        secret=False,
        help="Razorpay Dashboard → Account & Settings → API keys.",
        placeholder="rzp_live_…",
    ),
    Integration("razorpay_key_secret", "Razorpay key secret", "payments"),
    Integration(
        "razorpay_webhook_secret",
        "Razorpay webhook secret",
        "payments",
        help="Webhooks → {public_url}/v1/billing/webhooks/razorpay with the subscription.* events.",
    ),
    Integration(
        "revenuecat_webhook_secret",
        "RevenueCat webhook auth header",
        "payments",
        help="In-app purchases on iOS and Android. RevenueCat → Integrations → Webhooks → "
        "{public_url}/v1/billing/webhooks/revenuecat, with this as its Authorization header.",
    ),
    Integration(
        "revenuecat_ios_key",
        "RevenueCat iOS public key",
        "payments",
        secret=False,
        placeholder="appl_…",
    ),
    Integration(
        "revenuecat_android_key",
        "RevenueCat Android public key",
        "payments",
        secret=False,
        placeholder="goog_…",
    ),
    Integration(
        "billing_currency",
        "Default currency",
        "payments",
        secret=False,
        help="Three letters, e.g. usd or inr. A plan may set its own.",
        placeholder="usd",
    ),
    # connected apps
    Integration(
        "microsoft_client_id",
        "Microsoft client ID",
        "apps",
        secret=False,
        setting="microsoft_client_id",
        help="Outlook, OneDrive and Teams. Redirect: {ui_url}/rt/v1/connectors/oauth/callback",
    ),
    Integration(
        "microsoft_client_secret",
        "Microsoft client secret",
        "apps",
        setting="microsoft_client_secret",
    ),
    Integration(
        "slack_client_id",
        "Slack client ID",
        "apps",
        secret=False,
        setting="slack_client_id",
        help="api.slack.com/apps. Redirect: {ui_url}/rt/v1/connectors/oauth/callback",
    ),
    Integration(
        "slack_client_secret", "Slack client secret", "apps", setting="slack_client_secret"
    ),
    # tools
    Integration(
        "search_endpoint_url",
        "Web search endpoint",
        "tools",
        secret=False,
        setting="search_endpoint_url",
        help="A JSON search API taking ?q= and returning {results: [{title, url, snippet}]}.",
        applies="restart",
    ),
    Integration(
        "search_api_key", "Web search API key", "tools", setting="search_api_key", applies="restart"
    ),
    Integration(
        "embedding_endpoint_url",
        "Embeddings endpoint",
        "tools",
        secret=False,
        setting="embedding_endpoint_url",
        applies="restart",
    ),
    Integration(
        "embedding_api_key",
        "Embeddings API key",
        "tools",
        setting="embedding_api_key",
        applies="restart",
    ),
    Integration(
        "fcm_credentials",
        "Firebase service account (JSON)",
        "tools",
        setting="fcm_credentials",
        help="Push notifications to the Android and iOS apps.",
        applies="restart",
    ),
)

INTEGRATIONS_BY_KEY: dict[str, Integration] = {i.key: i for i in INTEGRATIONS}


# --- AI providers ---------------------------------------------------------------------------


Protocol_ = Literal["messages", "chat"]
"""How a provider is spoken to: `messages` is Anthropic's Messages API (and the vendors
that publish a compatible endpoint); `chat` is the OpenAI chat-completions API, which
nearly every other vendor speaks."""


@dataclass(frozen=True, slots=True)
class LLMProvider:
    name: str
    label: str
    protocol: Protocol_
    base_url: str
    efforts: tuple[str, ...] = ("high",)
    """What a catalog model on this provider may run at (`api.models`). A provider with
    no effort dial reads one, and ignores it."""
    auth: Literal["api_key", "bearer", "none"] = "bearer"
    key_hint: str = ""
    signup_url: str = ""
    suggested: tuple[str, ...] = ()
    """Model ids to offer when adding a model; a person may type any other."""
    vision: bool = True
    custom_url: bool = False
    """The base URL is the person's to set (a local Ollama, any compatible server)."""
    extra: dict[str, str] = field(default_factory=dict)

    @property
    def credential(self) -> str:
        """The credential-store name its key is kept under, per organization."""
        return f"{self.name}_api_key"

    @property
    def url_credential(self) -> str:
        return f"{self.name}_base_url"


LLM_PROVIDERS: tuple[LLMProvider, ...] = (
    LLMProvider(
        "deepseek",
        "DeepSeek",
        "messages",
        "https://api.deepseek.com/anthropic",
        efforts=("low", "high", "max"),
        key_hint="sk-…",
        signup_url="https://platform.deepseek.com/api_keys",
        suggested=("deepseek-v4-pro", "deepseek-v4-flash"),
    ),
    LLMProvider(
        "anthropic",
        "Anthropic (Claude)",
        "messages",
        "https://api.anthropic.com",
        efforts=("low", "medium", "high", "max"),
        auth="api_key",
        key_hint="sk-ant-…",
        signup_url="https://console.anthropic.com/settings/keys",
        suggested=("claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-1"),
    ),
    LLMProvider(
        "openai",
        "OpenAI",
        "chat",
        "https://api.openai.com/v1",
        efforts=("low", "medium", "high"),
        key_hint="sk-…",
        signup_url="https://platform.openai.com/api-keys",
        suggested=("gpt-5", "gpt-5-mini", "gpt-4.1"),
    ),
    LLMProvider(
        "gemini",
        "Google Gemini",
        "chat",
        "https://generativelanguage.googleapis.com/v1beta/openai",
        efforts=("low", "medium", "high"),
        key_hint="AIza…",
        signup_url="https://aistudio.google.com/apikey",
        suggested=("gemini-2.5-pro", "gemini-2.5-flash"),
    ),
    LLMProvider(
        "xai",
        "xAI (Grok)",
        "chat",
        "https://api.x.ai/v1",
        key_hint="xai-…",
        signup_url="https://console.x.ai",
        suggested=("grok-4", "grok-3-mini"),
    ),
    LLMProvider(
        "mistral",
        "Mistral",
        "chat",
        "https://api.mistral.ai/v1",
        signup_url="https://console.mistral.ai/api-keys",
        suggested=("mistral-large-latest", "mistral-medium-latest"),
    ),
    LLMProvider(
        "groq",
        "Groq",
        "chat",
        "https://api.groq.com/openai/v1",
        key_hint="gsk_…",
        signup_url="https://console.groq.com/keys",
        suggested=("llama-3.3-70b-versatile", "openai/gpt-oss-120b"),
        vision=False,
    ),
    LLMProvider(
        "openrouter",
        "OpenRouter",
        "chat",
        "https://openrouter.ai/api/v1",
        key_hint="sk-or-…",
        signup_url="https://openrouter.ai/keys",
        suggested=("anthropic/claude-sonnet-5-5", "openai/gpt-5", "google/gemini-2.5-pro"),
    ),
    LLMProvider(
        "together",
        "Together AI",
        "chat",
        "https://api.together.xyz/v1",
        signup_url="https://api.together.ai/settings/api-keys",
        suggested=("meta-llama/Llama-3.3-70B-Instruct-Turbo",),
        vision=False,
    ),
    LLMProvider(
        "fireworks",
        "Fireworks AI",
        "chat",
        "https://api.fireworks.ai/inference/v1",
        signup_url="https://fireworks.ai/account/api-keys",
        vision=False,
    ),
    LLMProvider(
        "perplexity",
        "Perplexity",
        "chat",
        "https://api.perplexity.ai",
        key_hint="pplx-…",
        signup_url="https://www.perplexity.ai/settings/api",
        suggested=("sonar-pro", "sonar"),
        vision=False,
    ),
    LLMProvider(
        "moonshot",
        "Moonshot (Kimi)",
        "chat",
        "https://api.moonshot.ai/v1",
        signup_url="https://platform.moonshot.ai/console/api-keys",
        suggested=("kimi-k2-0905-preview",),
        vision=False,
    ),
    LLMProvider(
        "qwen",
        "Alibaba Qwen",
        "chat",
        "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
        signup_url="https://modelstudio.console.alibabacloud.com",
        suggested=("qwen-max", "qwen-plus"),
    ),
    LLMProvider(
        "ollama",
        "Ollama (local)",
        "chat",
        "http://localhost:11434/v1",
        auth="none",
        custom_url=True,
        suggested=("llama3.3", "qwen3"),
    ),
    LLMProvider(
        "custom",
        "Other OpenAI-compatible",
        "chat",
        "",
        custom_url=True,
    ),
)

LLM_PROVIDERS_BY_NAME: dict[str, LLMProvider] = {p.name: p for p in LLM_PROVIDERS}


def check_base_url(value: str) -> str:
    url = value.strip().rstrip("/")
    if not re.match(r"^https?://[^\s/]+", url):
        raise PlatformError("a base URL starts with https:// (or http:// for a local server)")
    return url[:500]


def key_hint(secret: str) -> str:
    """What a page shows of a saved key: its last four characters."""
    return "…" + secret[-4:] if len(secret) > 8 else "…"


# --- webhook signatures ------------------------------------------------------------------


STRIPE_TOLERANCE_SECONDS = 300


def stripe_signature_ok(
    payload: bytes, header: str, secret: str, *, now: float | None = None
) -> bool:
    """Stripe's `Stripe-Signature`: `t=<ts>,v1=<hex>` where v1 is HMAC-SHA256 of
    `"{t}.{payload}"`, and a timestamp within five minutes so a captured request cannot
    be replayed later."""
    if not secret or not header:
        return False
    parts: dict[str, list[str]] = {}
    for item in header.split(","):
        k, _, v = item.strip().partition("=")
        parts.setdefault(k, []).append(v)
    try:
        stamp = int(parts.get("t", [""])[0])
    except ValueError:
        return False
    if abs((now if now is not None else time.time()) - stamp) > STRIPE_TOLERANCE_SECONDS:
        return False
    expected = hmac.new(secret.encode(), f"{stamp}.".encode() + payload, hashlib.sha256).hexdigest()
    return any(hmac.compare_digest(expected, sig) for sig in parts.get("v1", []))


def razorpay_signature_ok(payload: bytes, header: str, secret: str) -> bool:
    """Razorpay's `X-Razorpay-Signature`: hex HMAC-SHA256 of the raw body."""
    if not secret or not header:
        return False
    expected = hmac.new(secret.encode(), payload, hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, header.strip())


def bearer_ok(header: str, secret: str) -> bool:
    """RevenueCat sends the Authorization header it was given, verbatim."""
    if not secret or not header:
        return False
    given = header.strip().removeprefix("Bearer ").strip()
    return hmac.compare_digest(given.encode(), secret.strip().removeprefix("Bearer ").encode())
