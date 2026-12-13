# Running it: self-hosted or as a service

The same code runs two ways, chosen by one setting, `RUNTIME_EDITION`.

| | `self_hosted` (the default) | `saas` |
|---|---|---|
| Who it's for | You, or your company, on your own server | The public: anyone may sign up |
| Sign-in | Optional (`RUNTIME_AUTH_MODE=none` on your own machine) | Required (`RUNTIME_AUTH_MODE=members`) |
| Workspaces | One organization (people are invited into it) | Every sign-up gets a workspace of their own |
| Plans and billing | None. Every feature is on | Plans, Stripe, Razorpay and in-app purchases |
| AI keys | Yours, in the environment or on the API keys page | The platform's keys by default. Customers may add their own |
| Panels | The platform panel's API keys, AI providers, admins and audit | Everything, plus the reseller panels |

## Self-hosted (free, open source)

Follow the **Quick start** in the README: one container, or from source. Then:

1. Set `RUNTIME_CREDENTIAL_KEYS=k1:<base64 32 bytes>` (generate the key with
   `python -c "import os,base64;print(base64.b64encode(os.urandom(32)).decode())"`).
   It encrypts every saved key.
2. Open **`/platform` → API keys** and paste the keys you have: AI providers, Google
   sign-in, connected apps. Nothing else is needed.
3. To let colleagues in, set `RUNTIME_AUTH_MODE=members` and make the first owner with
   `python -m runtime.cli members add-owner you@company.com`. **Sign out** then appears in
   Settings.

## As a service (SaaS)

```bash
RUNTIME_EDITION=saas
RUNTIME_AUTH_MODE=members
RUNTIME_UI_URL=https://app.example.com          # https makes cookies Secure
RUNTIME_PLATFORM_ADMINS=you@example.com          # who opens /platform
RUNTIME_CREDENTIAL_KEYS=k1:<base64 32 bytes>
# RUNTIME_SIGNUP_OPEN=false                      # to pause new sign-ups
```

Run `alembic upgrade head` (migration `074_platform` adds the tables). Then sign in at
`/signin` with Google or GitHub. The server's own settings already list your email as a
platform admin, so **Platform admin** appears in the sidebar.

Platform admins and resellers' staff are recognised by email, so the address must be one
Google or GitHub vouched for (or that the CLI's `members add-owner` added): a member made
by an invitation, SCIM or an organization's own single sign-on is never taken for an
admin, whatever its address. After upgrading to migration `076_member_email_proof`, an
admin who last signed in some other way signs in with Google or GitHub once (or, on a
server without either, the operator runs `members prove-email their@address`).

### Before you open it to the public

- **TLS in front.** `RUNTIME_UI_URL` must be the `https://` address people open; the API
  refuses to start hosted otherwise. Publish only the proxy, never port 3000 or 8000.
- **A computer for each person, and the Docker socket.** The runtime starts each
  person's computer and shell (and a team's, for bots shared with it) as containers of
  their own, on first use, through the Docker
  socket (`scripts/orgbots.sh` mounts it in). They have no port, a network each, their
  own volumes and token, and no capabilities. Holding the Docker socket amounts to root
  on the host, so keep that host for Orgbots and its computers alone. A filtering
  socket proxy doesn't make that safer: the runtime must create containers and exec
  into them, and that is enough to create a privileged one. `RUNTIME_COMPUTER_DOCKER_SOCKET`
  takes a Unix socket path only.
- **Memory.** Each running computer may use `RUNTIME_COMPUTER_MEMORY_MB` (3072) plus its
  shell's `RUNTIME_COMPUTER_SHELL_MEMORY_MB` (1024). By default the runtime runs no more
  than 80% of Docker's memory holds at those limits (about 9 on a 48 GB host). Set
  `RUNTIME_COMPUTER_MAX_RUNNING` to choose the number yourself. When the limit is
  reached, the computer idle longest is stopped to make room, or the bot is told to try
  again later.
- **The computers reach the internet, and nothing of yours.** Run
  `sudo scripts/computer-firewall.sh install` on the Docker host at every boot (a systemd
  unit is in the script), then `scripts/computer-firewall.sh check`. It drops traffic
  from the computers' range (`RUNTIME_COMPUTER_SUBNETS`, `10.213.0.0/16`) to private,
  link-local and metadata addresses and to the host itself. Choose a range no network
  of yours uses. In the cloud, also require IMDSv2 or turn metadata off for that host.
- **Keys.** Set `RUNTIME_CREDENTIAL_KEYS` from your secret store and back it up: without
  it, every saved login and key is unreadable, and so is every member's two-step
  sign-in secret.
- **Two-step sign-in for the platform's admins.** Turn it on under **Settings → Security**
  before you go live: a platform admin's account reaches every customer.
- **Webhooks.** Set each provider's webhook secret before taking payments.

### The platform panel (`/platform`)

- **API keys** — one page for everything the platform connects to:
  - **Sign-in:** the Google and GitHub OAuth apps. The redirect URIs to register are
    shown on the page.
  - **Payments:**
    - **Stripe:** the secret key and the webhook secret.
    - **Razorpay:** the key ID, key secret and webhook secret.
    - **RevenueCat:** the webhook auth header and the two public SDK keys.
    - The default currency.
  - **AI providers:** DeepSeek, Anthropic, OpenAI, Gemini, xAI, Mistral, Groq,
    OpenRouter, Together, Fireworks, Perplexity, Moonshot, Qwen, Ollama, and any
    OpenAI-compatible server. These are the keys every customer runs on unless they add
    their own.
  - **Connected apps:** Microsoft and Slack.
  - **Tools:** web search, embeddings and push.

  Secrets are encrypted and are never shown again, only their last four characters.
  Most values take effect at once. The few the worker reads at start are marked.
- **Plans:**
  - Free, Pro and Team are made the first time the panel opens. Change them as you like.
  - **Prices:** a monthly and a yearly price per plan.
  - **Limits:** the number of agents and people, a monthly AI allowance on the
    platform's keys, and whether customers may add their own AI keys.
  - **App store:** the App Store and Play product ids for in-app purchases.
- **Organizations:**
  - Search every workspace and see its people, plan, payments and AI spend.
  - Suspend or restore a workspace. A suspended workspace can still open Billing to pay.
  - Put a workspace on a plan by hand.
  - Move a workspace to a reseller.
- **Resellers, Payments, People, Admins, Audit.**

### Payment webhooks

Point each provider at the runtime. Through the web app's proxy the base is
`https://app.example.com/rt`:

| Provider | URL | Events |
|---|---|---|
| Stripe | `/v1/billing/webhooks/stripe` | `checkout.session.completed`, `invoice.paid`, `customer.subscription.created`, `customer.subscription.updated`, `customer.subscription.deleted` |
| Razorpay | `/v1/billing/webhooks/razorpay` | `subscription.*` |
| RevenueCat | `/v1/billing/webhooks/revenuecat` | all. The Authorization header is the value on the API keys page |

A paid plan goes live **only** when its webhook arrives, and only once it is paid: a
checkout paid by a bank debit that has not cleared waits for the subscription's own
events. Every webhook is checked against the provider's signature, and an event that
arrives twice is handled once (Razorpay's by the body itself, since its event id header is
not signed). A free trial is offered once per organization. RevenueCat's sandbox
purchases buy nothing unless `RUNTIME_REVENUECAT_ALLOW_SANDBOX=true` (for staging).
Stripe needs no products or prices made in its dashboard, because the price is sent with
each checkout. Razorpay plans are made automatically the first time someone buys one.

### Customers

- A customer signs up with Google or GitHub, lands in their own workspace on the Free
  plan, and upgrades under **Settings → Billing**.
- Under **Settings → AI providers** they may add their own keys, if their plan allows.
  Calls on their own key are not counted against the plan's AI allowance.
- When the allowance runs out, their agents stop with a message that says how to fix it.

### Resellers

1. In **Platform → Resellers**, add the reseller. Give it:
   - a link code, e.g. `northwind`;
   - a commission percentage;
   - optionally a custom domain and a brand (name, logo, accent colour);
   - an owner's email.
2. The reseller's people sign in as usual and see **Reseller panel** in the sidebar. They
   can:
   - make their own plans, each reselling one of yours at their own price;
   - brand the product;
   - see their customers and payments, and the commission they've earned;
   - put a customer on a plan by hand, when they bill the customer themselves.
3. Anyone who signs up through `https://app.example.com/signin?ref=northwind`, or on the
   reseller's own domain, becomes the reseller's customer. They see the reseller's brand
   and plans.

Customers pay you, through your Stripe or Razorpay account. Each payment records the
reseller's commission at the moment it's paid, and you pay resellers out from the
Payments list.

### The phone apps

The apps show Billing and AI providers, and open checkout in the browser. Apple and
Google require their own in-app purchase for digital subscriptions bought *inside* an
app. Before you publish a build that sells plans:

1. Set up RevenueCat with your App Store and Play products.
2. Give each plan its product ids.
3. Swap the app's checkout for RevenueCat's paywall.

The server side of that (the RevenueCat webhook) is already done.
