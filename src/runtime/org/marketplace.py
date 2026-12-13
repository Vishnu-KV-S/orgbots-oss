"""The marketplace — packaged skills, and connectors to well-known apps.

Shipped with the runtime as data, not fetched: a catalog that came from the network
would be instructions every bot follows, written by whoever controls that network.
Installing copies the skill into the organization's library as a `ready` skill the
person can then read and change like any other; nothing here runs on its own.

**Connectors** are the apps agents can use (`domain.connectors`), connected one of four
ways:

- **a token** the person pastes (`bearer` or `header`), or none at all;
- **"Connect with …"** (`oauth`): the person signs in to the app and approves what the
  connector asks for (`gateway.connect_oauth`). `oauth = "mcp"` is a hosted MCP server
  that registers clients itself; `google`, `microsoft` and `slack` are the runtime's own
  OAuth clients, set up by its admin;
- **a login** (`login`): a built-in connector's few fields — a mailbox's address and app
  password, a webhook's address (`fields`).

Most are MCP servers their makers run. The ones at `native://…` the runtime speaks
itself (`gateway.native`): mail over IMAP, Google Workspace, Microsoft 365, Slack,
Telegram, Discord, WhatsApp and webhooks. `checked` marks an entry this runtime has been
connected to; the others are as their vendors document them.
"""

from __future__ import annotations

from dataclasses import dataclass, field

from runtime.domain.connector_scopes import GOOGLE_SCOPES, MICROSOFT_SCOPES, SLACK_SCOPES
from runtime.domain.skills import SkillBody


@dataclass(frozen=True, slots=True)
class CatalogSkill:
    key: str
    name: str
    category: str
    blurb: str
    body: SkillBody = field(default_factory=SkillBody)


def _skill(key: str, category: str, blurb: str, **body: object) -> CatalogSkill:
    return CatalogSkill(
        key=key, name=key, category=category, blurb=blurb, body=SkillBody.model_validate(body)
    )


SKILLS: tuple[CatalogSkill, ...] = (
    _skill(
        "research-brief",
        "Research",
        "A sourced one-page brief on any topic.",
        title="Research brief",
        when="Asked to research a topic, company, product or question and report back.",
        inputs="The topic and what the person wants to decide with it; any sources to prefer.",
        steps=[
            "Restate the question in one line and note what a good answer must cover.",
            "Search the web; open at least four independent, recent sources.",
            "Note each claim with its source link in your notes as you go.",
            "Look for disagreement between sources and note which is more credible and why.",
            "Write the brief to /research/<topic>.md: summary, key findings, open questions, "
            "sources.",
        ],
        checks="Every finding has a link to a page you actually opened; nothing is invented.",
        output="A 5-line summary in the chat and the path of the full brief.",
        approvals="None — research only reads.",
    ),
    _skill(
        "compare-products",
        "Shopping",
        "A side-by-side comparison table with prices and reviews.",
        title="Compare products",
        when="Asked to find or compare products, plans or vendors against criteria.",
        inputs="What is being bought, the budget, must-haves and nice-to-haves.",
        steps=[
            "List the criteria from the request; ask if the budget or must-haves are missing.",
            "Find 4-6 candidates from reputable retailers or the makers' sites.",
            "For each, record price (with currency and date), key specs and the review score.",
            "Drop candidates that miss a must-have, and say why.",
            "Write the table to /shopping/<item>.csv.",
        ],
        checks="Prices come from the product page itself, read today.",
        output="The top pick with one-line reasons, then the table's path.",
        approvals="Never add to cart or buy without asking.",
    ),
    _skill(
        "inbox-triage",
        "Productivity",
        "Sort an inbox into urgent, reply-needed and FYI.",
        title="Inbox triage",
        when="Asked to go through an email inbox or support queue.",
        inputs="Which inbox (signed in on the computer) and how far back to look.",
        steps=[
            "Open the inbox and list unread messages from the period asked about.",
            "Classify each: urgent, needs a reply, FYI, or junk.",
            "For each urgent or needs-a-reply message, note the sender, the ask and a "
            "suggested reply in one or two lines.",
            "Draft replies only where the person asked for drafts; leave them unsent.",
        ],
        checks="No message is marked read or archived unless the person asked for that.",
        output="Urgent items first with links, then reply-needed, then a count of FYI.",
        approvals="Sending, archiving or deleting any email.",
    ),
    _skill(
        "competitor-scan",
        "Research",
        "What changed on competitors' sites this week.",
        title="Competitor scan",
        when="Asked to watch competitors' websites, pricing or announcements.",
        inputs="The competitors and what to watch (pricing, features, blog, jobs).",
        steps=[
            "Read /competitors/last-scan.md for what was seen last time, if it exists.",
            "Visit each competitor's pricing page, product updates or blog, and news.",
            "Note anything new or changed since the last scan, with links.",
            "Overwrite /competitors/last-scan.md with what you saw today.",
        ],
        checks="A change is only reported if it differs from the last scan's notes.",
        output="A short list of changes per competitor; 'no change' is a valid answer.",
        approvals="None.",
    ),
    _skill(
        "price-watch",
        "Shopping",
        "Check a list of products for price drops.",
        title="Price watch",
        when="Asked to watch prices on specific product pages.",
        inputs="The product links and target prices, kept in /shopping/watch.csv.",
        steps=[
            "Read /shopping/watch.csv (link, target price, last price).",
            "Open each link and read the current price and availability.",
            "Update the last price column and append a dated line to /shopping/price-history.csv.",
        ],
        checks="The price read is the item's own price, not a bundle or a related item.",
        output="Only the items at or below their target, with links; otherwise one line.",
        approvals="Never buy.",
    ),
    _skill(
        "lead-list",
        "Sales",
        "Build a list of prospects that fit a profile.",
        title="Lead list",
        when="Asked to find companies or people matching an ideal customer profile.",
        inputs="The profile (industry, size, region, role) and how many leads.",
        steps=[
            "Confirm the profile and the number wanted.",
            "Search directories, company sites and news for matches.",
            "For each lead: company, website, size estimate, why it fits, and a public "
            "contact route (no guessing of personal emails).",
            "Append rows to /sales/leads.csv, skipping companies already in it.",
        ],
        checks="Each row's 'why it fits' cites something on a page you opened.",
        output="The count added and the file path.",
        approvals="Contacting anyone.",
    ),
    _skill(
        "meeting-actions",
        "Productivity",
        "Turn meeting notes into owners, actions and dates.",
        title="Meeting actions",
        when="Given meeting notes or a transcript to turn into follow-ups.",
        inputs="The notes (pasted, or a path in the team files).",
        steps=[
            "Read the notes once fully before extracting anything.",
            "List decisions made, then actions with an owner and due date where stated.",
            "Mark actions with no owner or date as 'unassigned' rather than guessing.",
            "Write /meetings/<date>-actions.md.",
        ],
        checks="Every action traces to a sentence in the notes.",
        output="Decisions and actions in the chat, and the file path.",
        approvals="Sending the actions to anyone.",
    ),
    _skill(
        "expense-receipts",
        "Finance",
        "Collect receipts from an inbox into an expense sheet.",
        title="Expense receipts",
        when="Asked to gather receipts or invoices for a period.",
        inputs="The inbox or portal (signed in) and the period.",
        steps=[
            "Search for receipts and invoices in the period.",
            "For each: date, vendor, amount, currency, category and a link.",
            "Append to /finance/expenses-<period>.csv, skipping duplicates by vendor, "
            "date and amount.",
        ],
        checks="Totals in the sheet match the receipts' totals.",
        output="Count and total per currency, and the file path.",
        approvals="Submitting an expense claim or paying anything.",
    ),
)


def catalog_skill(key: str) -> CatalogSkill | None:
    return next((s for s in SKILLS if s.key == key), None)


@dataclass(frozen=True, slots=True)
class LoginField:
    """One field of a login connector's form."""

    key: str
    label: str
    secret: bool = False
    optional: bool = False
    placeholder: str = ""
    help: str = ""


@dataclass(frozen=True, slots=True)
class CatalogConnector:
    key: str
    title: str
    category: str
    blurb: str
    url: str
    auth_kind: str = "none"
    header_name: str = ""
    key_help: str = ""
    """What to paste, and where to get it, for a server that needs a token."""
    optional_token: bool = False
    checked: bool = False
    sites: tuple[str, ...] = ()
    """The app's own website, by host. A bot that lands there while the app is connected
    is told the connector does it in one call (`domain.connectors.covers`)."""
    oauth: str = ""
    """For `auth_kind="oauth"`: `mcp`, `google`, `microsoft` or `slack`."""
    scopes: tuple[str, ...] = ()
    """What an `oauth` connector of one of our providers asks for."""
    fields: tuple[LoginField, ...] = ()
    """For `auth_kind="login"`: the form the person fills in."""

    @property
    def connect(self) -> str:
        """How the person connects it: `oauth`, `login`, `token` or `none`."""
        if self.auth_kind in ("oauth", "login"):
            return self.auth_kind
        return "none" if self.auth_kind == "none" else "token"


_MAIL_FIELDS = (
    LoginField("email", "Email address", placeholder="you@company.com"),
    LoginField(
        "password",
        "App password",
        secret=True,
        help="Not your usual password: an app password from your mail provider's security "
        "settings (Gmail: myaccount.google.com/apppasswords; Outlook, Zoho, Yahoo and iCloud "
        "have the same).",
    ),
    LoginField("name", "Your name on sent mail", optional=True),
    LoginField(
        "imap_host",
        "IMAP server",
        optional=True,
        placeholder="imap.company.com",
        help="Filled in for Gmail, Outlook, Yahoo, Zoho, iCloud and Fastmail.",
    ),
    LoginField("imap_port", "IMAP port", optional=True, placeholder="993"),
    LoginField("smtp_host", "SMTP server", optional=True, placeholder="smtp.company.com"),
    LoginField("smtp_port", "SMTP port", optional=True, placeholder="465 or 587"),
)


def _google(key: str, title: str, blurb: str, sites: tuple[str, ...]) -> CatalogConnector:
    return CatalogConnector(
        key,
        title,
        "Google Workspace",
        blurb,
        f"native://{key}",
        auth_kind="oauth",
        oauth="google",
        scopes=GOOGLE_SCOPES[key],
        sites=sites,
    )


def _microsoft(key: str, title: str, blurb: str, sites: tuple[str, ...]) -> CatalogConnector:
    return CatalogConnector(
        key,
        title,
        "Microsoft 365",
        blurb,
        f"native://{key}",
        auth_kind="oauth",
        oauth="microsoft",
        scopes=MICROSOFT_SCOPES[key],
        sites=sites,
    )


BUILT_IN: tuple[CatalogConnector, ...] = (
    CatalogConnector(
        "mail",
        "Mail (any mailbox)",
        "Communication",
        "Read, search and send email from any mailbox over IMAP and SMTP — Gmail, Outlook, "
        "Zoho, Yahoo, iCloud or your company's own mail server.",
        "native://mail",
        auth_kind="login",
        fields=_MAIL_FIELDS,
    ),
    _google(
        "gmail",
        "Gmail",
        "Search, read, draft and send Gmail; label and archive.",
        ("mail.google.com",),
    ),
    _google(
        "google-calendar",
        "Google Calendar",
        "Read the calendar, find free time, and create, move or cancel events with Meet links.",
        ("calendar.google.com",),
    ),
    _google(
        "google-drive",
        "Google Drive",
        "Find and read Docs, Sheets, Slides and PDFs; create Docs and Sheets.",
        ("drive.google.com", "docs.google.com"),
    ),
    _microsoft(
        "outlook-mail",
        "Outlook Mail",
        "Search, read, send and reply to Outlook and Microsoft 365 mail.",
        ("outlook.office.com", "outlook.live.com", "outlook.office365.com"),
    ),
    _microsoft(
        "outlook-calendar",
        "Outlook Calendar",
        "Read the calendar, find free time, and book meetings with Teams links.",
        (),
    ),
    _microsoft(
        "onedrive",
        "OneDrive",
        "Find and read Word, Excel, PowerPoint and PDF files; write text files.",
        ("onedrive.live.com",),
    ),
    _microsoft(
        "teams",
        "Microsoft Teams",
        "Read and send chats, and post in channels, as you.",
        ("teams.microsoft.com", "teams.live.com"),
    ),
    CatalogConnector(
        "slack",
        "Slack",
        "Communication",
        "Read channels and DMs, search what was said, and post as you.",
        "native://slack",
        auth_kind="oauth",
        oauth="slack",
        scopes=SLACK_SCOPES,
        sites=("slack.com", "app.slack.com"),
    ),
    CatalogConnector(
        "telegram",
        "Telegram",
        "Communication",
        "Read and send messages as your Telegram bot.",
        "native://telegram",
        auth_kind="bearer",
        key_help="A bot token from @BotFather in Telegram (/newbot), like 123456:ABC-DEF…",
        sites=("web.telegram.org",),
    ),
    CatalogConnector(
        "discord",
        "Discord",
        "Communication",
        "Read and post in your servers' channels as your Discord bot.",
        "native://discord",
        auth_kind="bearer",
        key_help="A bot token from the Discord Developer Portal (Applications → Bot → Reset "
        "Token), with the bot invited to your server.",
        sites=("discord.com",),
    ),
    CatalogConnector(
        "whatsapp",
        "WhatsApp Business",
        "Communication",
        "Send WhatsApp messages and approved templates from your business number.",
        "native://whatsapp",
        auth_kind="login",
        fields=(
            LoginField(
                "token",
                "Access token",
                secret=True,
                help="A permanent token for a system user, from Meta Business Settings.",
            ),
            LoginField(
                "phone_number_id",
                "Phone number ID",
                help="From WhatsApp Manager → API setup (not the phone number itself).",
            ),
        ),
    ),
    CatalogConnector(
        "webhook",
        "Webhook",
        "Automation",
        "Send events to Zapier, Make, n8n or your own system — and through them to "
        "thousands of apps.",
        "native://webhook",
        auth_kind="login",
        fields=(
            LoginField("url", "Webhook address", placeholder="https://hooks.zapier.com/…"),
            LoginField(
                "secret",
                "Signing secret",
                secret=True,
                optional=True,
                help="If set, each post is signed (X-Orgbots-Signature: sha256=…) so the "
                "receiver can check it came from here.",
            ),
        ),
    ),
)
"""The connectors the runtime speaks itself (`gateway.native`)."""


HOSTED: tuple[CatalogConnector, ...] = (
    CatalogConnector(
        "deepwiki",
        "DeepWiki",
        "Developer",
        "Ask questions about any public GitHub repository's code and docs.",
        "https://mcp.deepwiki.com/mcp",
        checked=True,
        sites=("deepwiki.com",),
    ),
    CatalogConnector(
        "context7",
        "Context7",
        "Developer",
        "Up-to-date documentation and code examples for libraries.",
        "https://mcp.context7.com/mcp",
        auth_kind="header",
        header_name="CONTEXT7_API_KEY",
        key_help="Optional: an API key from context7.com for higher limits.",
        optional_token=True,
        sites=("context7.com",),
    ),
    CatalogConnector(
        "github",
        "GitHub",
        "Developer",
        "Issues, pull requests, code search and repositories.",
        "https://api.githubcopilot.com/mcp/",
        auth_kind="bearer",
        key_help="A GitHub personal access token (Settings → Developer settings).",
        sites=("github.com",),
    ),
    CatalogConnector(
        "huggingface",
        "Hugging Face",
        "AI",
        "Search models, datasets, Spaces and papers.",
        "https://huggingface.co/mcp",
        auth_kind="bearer",
        key_help="Optional: a Hugging Face access token.",
        optional_token=True,
        sites=("huggingface.co",),
    ),
    CatalogConnector(
        "stripe",
        "Stripe",
        "Finance",
        "Customers, payments, invoices and the Stripe docs.",
        "https://mcp.stripe.com",
        auth_kind="bearer",
        key_help="A Stripe restricted API key (rk_…), scoped to what bots may touch.",
        sites=("dashboard.stripe.com", "docs.stripe.com"),
    ),
    CatalogConnector(
        "cloudflare-docs",
        "Cloudflare Docs",
        "Developer",
        "Search Cloudflare's documentation.",
        "https://docs.mcp.cloudflare.com/mcp",
        sites=("developers.cloudflare.com",),
    ),
    CatalogConnector(
        "microsoft-learn",
        "Microsoft Learn",
        "Developer",
        "Search Microsoft's official documentation.",
        "https://learn.microsoft.com/api/mcp",
        sites=("learn.microsoft.com",),
    ),
    CatalogConnector(
        "exa",
        "Exa",
        "Research",
        "Web search and page contents, built for agents.",
        "https://mcp.exa.ai/mcp",
    ),
)


CONNECTORS: tuple[CatalogConnector, ...] = BUILT_IN + HOSTED


def catalog_connector(key: str) -> CatalogConnector | None:
    return next((c for c in CONNECTORS if c.key == key), None)
