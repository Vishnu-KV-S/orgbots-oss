<div align="center">

# Orgbots

**Open-source AI employees that work on a computer of their own.**<br/>
They browse real websites, remember what they learn and work in teams: a self-hosted alternative to Grok Bot, OpenAI Dots and Meta Muse, on a durable, governed agent runtime.<br/>
Web app · iOS & Android app · self-hosted · MIT licensed

![Five robot heads: idle, happy, thinking, asleep, and asking for you](docs/images/bots.png)

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Python 3.12](https://img.shields.io/badge/python-3.12-3776AB?logo=python&logoColor=white)
![FastAPI](https://img.shields.io/badge/FastAPI-009688?logo=fastapi&logoColor=white)
![LangGraph](https://img.shields.io/badge/LangGraph-1C3C3C?logo=langchain&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-4169E1?logo=postgresql&logoColor=white)
![Redis](https://img.shields.io/badge/Redis-DC382D?logo=redis&logoColor=white)
![Next.js](https://img.shields.io/badge/Next.js-000000?logo=nextdotjs&logoColor=white)
![three.js](https://img.shields.io/badge/three.js-000000?logo=threedotjs&logoColor=white)

</div>

**Orgbots** is an open-source platform for running **autonomous AI agents as persistent employees**. Each bot has its own screen on a shared cloud computer, browses and acts on real websites, keeps a job brief and a long-term memory, builds its own team of helper bots, and asks you before it does anything that matters. Under the bots sits a production-minded **agent runtime**: durable runs that survive crashes, exactly-once tool effects, budgets, approvals, a kill switch, prompt-injection defences and an audit trail for every decision.

## Contents

- [See it work](#see-it-work)
- [Why it is different](#why-it-is-different)
- [Features](#features)
- [Architecture](#architecture)
- [Quick start](#quick-start)
- [On your phone](#on-your-phone)
- [Tech stack](#tech-stack)
- [Alternatives and related projects](#alternatives-and-related-projects)
- [Contributing](#contributing)
- [How it was built: milestones M0 to M5a](#how-it-was-built-milestones-m0-to-m5a)
- [Bots](#bots)
- [Run it](#run-it)
- [The M1 department](#the-m1-department)
- [A run, end to end](#a-run-end-to-end)
- [The tests, and what each one is for](#the-tests-and-what-each-one-is-for)
- [Memory, and how to turn it on](#memory-and-how-to-turn-it-on)
- [What this is not](#what-this-is-not)

## See it work

![A bot's answer beside its own live desktop, in the dark theme](docs/images/app-computer.png)
<sub>**Price Tracker** finished a shopping task. Its screen opened only when the work needed a browser, and the desktop on the right shows the store it browsed; take control at any time to sign in or solve a CAPTCHA.</sub>

![A bot's questions in the message box, answered with a tap](docs/images/app-questions.png)
<sub>**Talent Scout** needs details before it searches, so it asks four questions at once. The message box becomes the questions: pick an answer with a tap or a number key, or press Esc to type instead.</sub>

![A formatted reply: a comparison table and a highlighted code block with Copy and Download](docs/images/app-reply.png)
<sub>Replies render as Markdown: tables, headings and highlighted code with *Copy* and *Download*. Nothing here needed the browser, so the bot never opened its screen.</sub>

![Every step of a terminal task: a cut-off curl, the fix, and the parsed results](docs/images/app-working.png)
<sub>Every step is recorded with the bot's reasoning. Here it pulls the catalogue with `curl` in its sandboxed terminal, sees the output was cut off, and parses every title and price instead.</sub>

![Every step the bot took on a website, with its plan and reasoning](docs/images/app-steps.png)
<sub>The steps behind the Price Tracker's answer: the request as the bot read it, its plan as it ticks items off, and each click with the address it led to.</sub>

### On the web

![A project's task board: ten agents with tasks to do, in progress, in review, blocked and done](docs/images/web/project-board.png)
<sub>A **project** is a team of agents with a shared task board. Give each agent a task and watch it move from *To do* to *Done*; the header says at a glance what needs you, what is in review and what is blocked.</sub>

| | |
|:---:|:---:|
| <img src="docs/images/web/home.png" alt="The main assistant, with projects in the sidebar and suggested tasks" /> | <img src="docs/images/web/agent-console.png" alt="The project console: every agent in the organization and every ask under way, with Stop and Reassign" /> |
| The **main assistant** knows every project, every bot's conversation and every team's files | The **project console**: every agent, and every ask under way, with *Stop* and *Reassign* |
| <img src="docs/images/web/project-board-dark.png" alt="The project board in the dark theme" /> | <img src="docs/images/app-computer.png" alt="A bot's answer beside its own live desktop" /> |
| The same board in the **dark theme** | A bot's own **computer**, live beside the chat |

### On iPhone

![The Orgbots iOS app: chats, projects, a project's team of agents, the control center and the menu](docs/images/ios-showcase.png)

![The Orgbots iOS app: a chat with an agent, a live voice call, agent templates and describing a new agent in plain words](docs/images/ios-showcase-2.png)
<sub>The native iOS app (Flutter, also on Android): every chat with your agents, projects with a whole team of bots, a control center for what needs you, spend and failures, the menu with recents, a chat and a hands-free **voice call** with an agent, ready-made agent templates, and a new agent made from one sentence. Project names in these screenshots are placeholders.</sub>

## Why it is different

Like Grok Bot, OpenAI Dots and Meta Muse, every bot is an always-on coworker with its own screen on a cloud computer. Unlike them, Orgbots is **open source and runs on your own infrastructure**, and where most agent frameworks stop at a loop around a model, it is built like infrastructure:

- **Durable by construction.** Runs are journaled. Kill a worker in the middle of a tool call and the run resumes elsewhere, and the effect journal proves the tool ran **exactly once**.
- **Governed.** Every action goes through a tool gateway that checks authority, budgets at every level, rate limits and approvals, writes an audit row for each *decision*, and honours a kill switch you can pull without a redeploy.
- **Safe with real credentials.** Secrets live in an encrypted vault rather than the environment, passwords are typed by the computer rather than the model, and an injection corpus is part of the test suite.
- **Organization as code.** Departments, actors and their authority are YAML documents with a `validate | plan | apply | drift` control plane, like Terraform for an AI team.
- **Built to be measured.** Each milestone ships with the numbers that decide whether it deserves to exist: cost per accepted outcome, rejection rate, unassisted completion rate.

## Features

**Bots (AI employees)**
- **Computer use with a real browser:** each bot drives its own tab in a persistent Chromium profile, one action per step, re-reading the page each time
- **Human in the loop:** approvals for consequential steps (*Allow once*, *Always allow*, *Deny*), questions answered with a tap, stop and redirect, and *take control* with a real mouse to sign in or solve a CAPTCHA
- **A screen only when the work needs it:** a chat, a file or a question never starts the computer
- **Formatted replies and big files:** Markdown with highlighted code, file previews, inline video and audio, an image viewer, and a file size each organization sets
- **A job brief and a memory:** typed long-term memories that strengthen with use and fade when unused, plus a diary of every turn
- **Helper bots and delegation:** a bot can create helpers and hand them tasks, each with its own budget and isolation
- **Login vault, team files, attachments, uploads, vision, long tasks and working memory**
- **Routines** on a schedule or on events, **skills** taught by demonstration, a sandboxed **terminal**
- **Group chats** where bots message bots, **Auto Review** by a second model, **voice** chat and dictation
- **MCP connectors** (apps) every bot can call, **shareable bot templates**, an installable **PWA** with push notifications
- **Teams and enterprise:** roles, team bots, network allowlists, team secrets, **SCIM 2.0**, an audit log and **OpenTelemetry** export
- **Tag @bot on X** to hand it a task
- **Animated 3D avatars** in three.js: glossy, expressive, with a mood for every action

**Runtime**
- Durable runs on **LangGraph** with Postgres checkpoints, a transactional outbox and a Redis-backed worker pool
- An authority resolver, a budget hierarchy, escalating approvals, a kill switch and credentials out of the environment
- Memory with shadow mode (**Mem0** or native, optional **pgvector**) that ships dark until it proves it pays for itself
- Bounded **multi-agent delegation** with per-tree budget pools and parent/child isolation
- An **Anthropic-compatible** model client, used with **DeepSeek**

## Architecture

```mermaid
flowchart LR
  UI["Next.js UI<br/>bots, chat, 3D avatars"] -->|REST + SSE| API["FastAPI API"]
  API -->|start_run| DB[("PostgreSQL<br/>runs, journal, audit")]
  DB -->|outbox| Q[("Redis")]
  Q --> W["Workers<br/>LangGraph graphs"]
  W --> GW["Tool gateway<br/>authority, budgets,<br/>approvals, kill switch"]
  GW --> LLM["LLM provider<br/>DeepSeek"]
  GW --> PC["Computers<br/>one per person,<br/>a window per bot"]
  GW --> MEM["Memory<br/>native or Mem0"]
```

## Quick start

It runs two ways. **Self-hosted** is free and open source: run it on your own server, for yourself or your company. **As a service** gives every sign-up a workspace of their own, with plans, payments (Stripe, Razorpay, in-app purchases), resellers and an admin panel. [docs/HOSTING.md](docs/HOSTING.md) covers both.

### One container

PostgreSQL, Redis, the API, the worker and the web UI run in a single container. The bots' computers run beside it, one for each organization, which it starts through the Docker socket (see *The computers* below). Bring a [DeepSeek API key](https://platform.deepseek.com/api_keys), and from a checkout of this repository:

```bash
echo "RUNTIME_DEEPSEEK_API_KEY=sk-..." >> .env
scripts/orgbots.sh up        # builds the computers' image and Orgbots, then starts it
```

On a Linux server, also run `sudo scripts/computer-firewall.sh install` (see below).

The container starts with sign-in on. Make yourself its owner — this prints a one-time sign-in link:

```bash
docker exec orgbots sh -c 'RUNTIME_DATABASE_URL="postgresql+psycopg://runtime:$(cat /data/secrets/postgres-password)@127.0.0.1:${ORGBOTS_PG_PORT:-5432}/runtime" exec /app/.venv/bin/python -m runtime.cli members add-owner you@example.com'
```

Open the link (or **http://localhost:3000**) and create your first bot. Port 3000 is published on this machine only: to let others in, put a TLS proxy (Caddy, nginx, a cloud load balancer) in front of it and set `RUNTIME_UI_URL` to its `https://` address. Never publish port 3000 itself to the internet: sign-in links and session cookies would cross it in the clear. Everything is kept in the `orgbots-data` volume, so `docker rm -f orgbots` followed by the same `docker run` picks up where you left off. To build the image yourself instead:

```bash
docker build -t orgbots .   # from a checkout of this repository
```

| Setting | |
|---|---|
| `RUNTIME_DEEPSEEK_API_KEY` | The model key. Without it the app runs, but bots cannot think. |
| `RUNTIME_CREDENTIAL_KEYS` | Optional. The login vault's encryption key; one is generated on first boot and kept in `/data`. |
| `/data` | The volume: database, files, and the generated keys. Each organization's sign-ins live in its computer's own volumes. |
| `RUNTIME_COMPUTER_DOCKER_SOCKET` | The Docker socket the bots' computers are started through (`/var/run/docker.sock`, mounted in by `scripts/orgbots.sh`). |
| `RUNTIME_COMPUTER_SUBNETS` | The address range the computers' networks come from (`10.213.0.0/16`); give the same to `scripts/computer-firewall.sh`. |
| `RUNTIME_UI_URL` | Where people open it, e.g. `https://bots.example.com`. Must be `https://` anywhere but your own machine: the session cookie is marked Secure only then. |
| `RUNTIME_COMPUTER_TOKEN` | Optional. The secret each computer's token is derived from; one is generated on first boot and kept in `/data`. |
| `ORGBOTS_INSECURE_NO_SIGNIN` | `1` runs with no sign-in at all (`RUNTIME_AUTH_MODE=none`). Only for a container nobody else can reach. |
| `RUNTIME_UPLOADS_AT_ONCE` | How many raw file uploads one API process holds in memory at once (default 4). |

The database and Redis in the container ask for passwords generated on first boot and kept in `/data/secrets`; a volume from an older image is moved over on its next start.

The container's own browser is Playwright's headless Chromium. For the bots' real desktop computer (Google Chrome on a Linux desktop you can watch, see [Bots](#bots)), run both from a checkout with one command:

```bash
scripts/orgbots.sh up         # the computer (desktop on :6080), then Orgbots on :3000
scripts/orgbots.sh down       # stop both; data and sign-ins are kept
```

### From source

For development. Requires Python 3.12, [uv](https://docs.astral.sh/uv/), Node.js 20+ and Docker (or see [Without Docker](#without-docker)).

```bash
git clone <this repository's URL> orgbots
cd orgbots
scripts/dev.sh                                # everything below, with hot reload
```

`scripts/dev.sh` runs Postgres and Redis in Docker, builds the bots' computers' image, installs the Python and UI dependencies when they change, migrates, and runs the API, the worker and the UI here, each reloading on an edit. Each person's computer starts in Docker when their bots first need it. Ctrl+C stops the app; `scripts/dev.sh down` stops the Docker side too. By hand:

```bash
docker compose up -d --wait                   # Postgres, Redis, MinIO
scripts/computer.sh build                     # the computers' image, and their secret in .env
uv venv --python 3.12 && uv pip install -e ".[dev]"
uv run alembic upgrade head

export RUNTIME_DEEPSEEK_API_KEY=...           # or put it in .env (gitignored)
uv run uvicorn runtime.api.app:app --port 8000
uv run python -m runtime.worker.main
cd ui && npm install && npm run dev           # http://localhost:3000
```

Run the tests with `uv run pytest -q`. Everything below is the full technical write-up: how each part works, why it was built that way, and what each test proves.

### On your phone

An iOS and Android app, built with Flutter, lives in [`mobile/`](mobile/README.md). It connects to the same server you open in a browser — no extra service to run — and shows the same animated 3D bots: it ships the web app's own three.js bot code. Chat with your bots, approve their steps, hand them a sign-in and take over their screen from anywhere.

![The mobile app: bots, a finished task, an approval and a sign-in request](docs/images/mobile.png)

| Chats | Projects | A project's team | Control center | Menu |
|:---:|:---:|:---:|:---:|:---:|
| <img src="docs/images/ios/chats.png" alt="iOS chats list: the main agent, projects and their agents" width="180"/> | <img src="docs/images/ios/projects.png" alt="iOS projects list with a project card, its bots and open tasks" width="180"/> | <img src="docs/images/ios/project.png" alt="A project's chats with ten specialist agents and a lead" width="180"/> | <img src="docs/images/ios/control-center.png" alt="Control center: running agents, approvals, spend and what needs attention" width="180"/> | <img src="docs/images/ios/menu.png" alt="The side menu with chats, control center, projects, files, calendar, apps and recents" width="180"/> |
| The main agent, every project and its agents, and what needs you | Projects run by a team of bots, with open tasks | Ten specialist agents with a Project Manager as lead | Running now, approvals, asks, spend and failures | Chats, projects, files, calendar, apps and recents |

| Chat | Voice call | New agent | Agent templates | Describe your agent |
|:---:|:---:|:---:|:---:|:---:|
| <img src="docs/images/ios/chat.png" alt="A chat with the Website & Conversion agent, with a suggested task" width="180"/> | <img src="docs/images/ios/voice-call.png" alt="A live voice call with an agent: mute, speaker and voice" width="180"/> | <img src="docs/images/ios/new-agent.png" alt="New project agent: custom, or a template for research and work" width="180"/> | <img src="docs/images/ios/agent-templates.png" alt="More agent templates: developer, support, social, lead finder, SEO, recruiter, shopper" width="180"/> | <img src="docs/images/ios/describe-agent.png" alt="Describe your agent in plain words, with example prompts" width="180"/> |
| Talk to one agent, or several at once | Call an agent and talk hands-free | Start from scratch or from a template | Ready-made agents with skills and routines | Describe the job in a sentence; review it before it's made |

## Tech stack

- **Backend:** Python 3.12, FastAPI, LangGraph, SQLAlchemy (async), Alembic, PostgreSQL, Redis, Playwright, OpenTelemetry, structlog
- **Frontend:** Next.js, React 19, three.js with React Three Fiber, CodeMirror, React Flow
- **Mobile:** Flutter (Dart), with the web app's three.js bots bundled in
- **Quality:** pytest with Hypothesis, chaos tests that kill workers mid-run, ruff, mypy and import-linter layer contracts

## Alternatives and related projects

Orgbots is an open-source, self-hosted take on the **AI employee** / **AI coworker** idea. If you are looking for any of these, it covers the same ground on your own server:

- an open-source alternative to **Grok Bot**, **OpenAI Dots**, **Meta Muse**, **Manus**, **ChatGPT Agent (Operator)** and **Claude computer use**
- an **AI agent platform** with **computer use** and a real **browser agent**, like **browser-use** or **OpenHands**, with teams of agents built in
- a **multi-agent framework** in the spirit of **CrewAI**, **AutoGen** and **LangGraph**, with durable runs, approvals and budgets for production
- an **autonomous agent** app for **iOS**, **Android** and the web, like **AutoGPT** but with human-in-the-loop by default

<sub>Names are trademarks of their owners and are listed only to describe what Orgbots is similar to. Orgbots is not affiliated with any of them.</sub>

## Contributing

If this project is useful to you, a ⭐ helps others find it. Issues and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md).

Licensed under the [MIT License](LICENSE).

---

## How it was built: milestones M0 to M5a

**M0** proved runtime correctness: kill a worker mid-tool-call; the run resumes and
the effect journal proves the tool executed exactly once. Test T7, fifty iterations,
both durability modes.

**M1** asks whether any of it deserves to exist. A four-actor marketing department
runs a weekly loop — plan, research, draft, gate, measure, summarise — and produces
four numbers: cost per accepted outcome, rejection rate, unassisted completion rate,
and the coordination ratio. **This is the go/no-go gate for everything after it.**

**M2** makes it safe to point at things that matter: an authority resolver instead of
a one-entry dict, a budget hierarchy that holds against every level at once, approvals
that escalate, a kill switch you can pull without a redeploy, credentials out of the
environment, an injection corpus, and an audit row for every gateway *decision* rather
than every action. It is the first milestone that can fail by being **too expensive**
rather than by being wrong — §9's non-regression gate is the one nobody plans for.

**M3** gives the actors continuity, and is the first milestone that can make the system
*worse*: a wrongly retrieved fact is worse than no fact, and retrieval costs tokens on
every call whether or not it helped. So it ships **dark**. `RUNTIME_MEMORY_ENABLED` is
false by default; turning it on gives you shadow mode — retrieval runs, traces
accumulate, and the prompt stays byte-identical to M2's. Injection is a second flag,
per actor, and its exit criterion is not "memory works" but *memory paid for itself*
against M2's numbers.

**M4** moves the organization out of Python and into YAML, and changes nothing else.
`config/org/` is the M1 department as 25 documents; `runtime.cli spec validate | plan |
apply | drift` is the control plane over it. The claim is narrow and checkable rather
than argued about: compiling the YAML produces **byte-identical `spec_hash` values** to
the Python definitions, asserted on every CI run, so runtime behaviour is unchanged by
construction. It is the only milestone that can make that claim, and therefore the only
one that needs no non-regression week.

**M5a** lets an actor spawn bounded child work, and ships **dark** for the same reason
M3 did. A parent that decomposes badly now produces three children that decompose
badly, so the machinery is built and `RUNTIME_DELEGATION_ENABLED` is false: a run tree
gets its own budget pool, eight admission checks stand between a parent and a child,
a terminal parent cancels everything below it, and a child that finishes afterwards has
its result kept rather than lost. The isolation rule is the one to read first — a child
receives a task, the facts its parent extracted, a scope subset and a budget, and
**never the parent's message history**, which is simultaneously the token saving and
the blast-radius control.

**M5b — the second department — has not been started, and that is the milestone's main
discipline.** It is a YAML file and an `apply`, and doing it before M1's gate numbers
exist would mean doubling the organization while you still cannot say what one
department produces. `config/org/` is untouched: no actor has a `delegation:` block and
`spec plan` against the committed corpus is empty.

All three measurements are calendar activities and **none has been run**.
`docs/MEASUREMENT_PROTOCOL.md` is M1's frozen protocol; `docs/M2_GATE.md` is M2's
worksheet; `docs/M3_SHADOW.md` holds M3's bars, set before there was any data to
adjust them against.

| | |
|---|---|
| `ARCHITECTURE.md` | invariants, layer rules, what M1, M2 and M3 add |
| `docs/M0_RETRO.md` | what M0 measured, and what M1 encodes because of it |
| `docs/MEASUREMENT_PROTOCOL.md` | M1 §8, frozen: rubrics, sampling, iteration budget, the clean run |
| `docs/M2_GATE.md` | M2 §0 baseline and §9 non-regression, with the three cost suspects |
| `docs/INJECTION_RESULTS.md` | generated by T42 — what the corpus contains and what gets through |
| `docs/M3_SHADOW.md` | M3's bars, hypotheses and known gaps, written before the shadow window |
| `docs/M3_LIBRARY_FACTS.md` | M3 §3 verified against mem0ai 2.0.18, with the date on it |
| `config/org/README.md` | the organization as documents, and the rules the format enforces |
| `TODO.md` / `TODO_M1.md` / … / `TODO_M5.md` | the build against the plan, one file per milestone |

---

## Bots

Persistent AI employees, GrokBot-style, built **on** the runtime rather than beside
it: every bot is an actor (`bot_agent@1`), and every message you send it is a run
through `RunService.start_run()` — so a bot is admitted, budgeted, kill-switched,
journaled and audited exactly like the marketing department.

Each bot has its own **screen** on one shared **cloud computer**: a Linux desktop with
Google Chrome on it, a persistent profile (sign-ins are shared by every bot) and one
window per bot. Bots see a page as a numbered list of its interactive elements plus its
text, DeepSeek picks one action per step (`BotStep@19`), and the action reaches the
browser only through `browser.observe@1` / `browser.act@1` in the tool gateway.

Some things a bot needs to click are not part of the page and have no number: a browser
prompt (*Allow*, *Keep*), a system file chooser, Chrome's address bar, or a spot on a
canvas. For those the bot uses **`point`**. It describes the target in words ("the Open
button at the bottom right of the file dialog"), and the computer takes a picture of
the whole screen with that bot's window in front. The vision model finds the target, and
the computer clicks it with the desktop's real mouse. It can then type (`then_type`) and
press a key (`key`). The click goes through the same gate as any other: the bot's rules,
Auto Review, an approval card that shows exactly that click, and the journal
(`graphs/bot_agent/point.py`). Bots share one screen and one mouse, so they take turns,
one bot at a time. A person holding the screen stops it, like any bot action.

A turn starts with the bot's screen **closed**. Chat, questions, memory, files,
connected apps and the terminal never open it, so a "hi" is answered without starting
or reading the computer, even while you hold the screen. The screen opens on the first
step that works in the browser (`observe`, a click, `navigate`, `look`, `sign_in`) and
stays open for the rest of the turn and for any follow-up or later part of the same
task.

Each step goes to the model its difficulty calls for (`graphs/bot_agent/tiers.py`):
`deepseek-v4-flash` for a step with nothing to work out (small talk, waiting on a page),
`deepseek-v4-pro` for the usual one, and Pro with thinking on when the bot is stuck — an
action failing, going round in circles, or redoing what its person corrected. The step
before also says how hard it expects the next to be. A stuck step is decided with the
screen in view: the vision model
(`deepseek-flash`) describes it into the deciding model's prompt, since Pro reads only text.

```bash
uv pip install -e ".[dev,computer]"
export RUNTIME_DEEPSEEK_API_KEY=...          # or put it in .env (gitignored)

scripts/computer.sh build                   # the bots' computer's image (one computer per person)
uv run uvicorn runtime.api.app:app --port 8000
uv run python -m runtime.worker.main
cd ui && npm run dev                        # http://localhost:3000
```

**The computers.** Each person gets a computer of their own, the way a hosted bot
service gives each user one: two containers from one image (`docker/computer`, built
with `scripts/computer.sh build`), which the runtime starts through the Docker socket
the first time one of their bots needs a screen or a command
(`runtime/gateway/computers.py`). Whose computer a bot works on follows whose bot it is:

- a bot you keep private works on **your** computer, and all your bots share it (each
  with its own window). Each **project** gets its own browser profile on it — its own
  logins, cookies and files — so a bot in one project is never signed in with another
  project's accounts; bots outside a project use your own profile;
- a bot shared with a team works on **the team's** computer, so sharing a bot never
  shares your logins;
- without members (one person), or for a bot nobody owns, it is the organization's.

Below, `<owner>` is `m-<member>`, `t-<team>` or `o-<organization>`.

- `orgbots-computer-<owner>` is the desktop: TigerVNC's X server, openbox, Google Chrome
  from Google's apt repository, and the service the runtime drives it through
  (`runtime.computer`). It starts Chrome as a person would: a window per bot, on the
  display, with Chrome's own sandbox and none of a test harness's switches. It runs in
  this machine's time zone, or `COMPUTER_TZ` when the browser's traffic comes from
  somewhere else. Each person sees their own computer's whole desktop at `/desktop/`
  on the web app, and can recover it; a shared bot's screen is watched from the bot.
- `orgbots-shell-<owner>` is where its bots' commands run, each in its own bubblewrap
  sandbox. It shares the workspace volume and nothing else: no browser profiles, no
  token, and a network of its own.

One person's bots cannot reach another's logins, files, screens or desktop — in
another organization or their own — even after a page breaks out of Chrome or a command
breaks out of its sandbox. Each computer has:

- **no port.** Everything inside listens on loopback, and the runtime comes in through
  `docker exec` (`runtime/gateway/computer_link.py`): its API, noVNC's page, and the
  desktop's VNC screen, which the runtime's `/desktop/` proxy carries to a person's
  browser. Docker drops traffic between networks to a port that isn't published, so no
  other container can reach it.
- **a network of its own** for the computer and another for the shell, from one address
  range (`RUNTIME_COMPUTER_SUBNETS`, `10.213.0.0/16`, a `/28` each). On a Linux host,
  `sudo scripts/computer-firewall.sh install` drops traffic from that range to private
  addresses, cloud metadata and the host itself, so bots reach the internet and nothing
  of yours (`check` tests it).
- **volumes of its own** (profiles, workspace, the shell's socket), and nothing else
  mounted.
- **a token of its own**, an HMAC of `RUNTIME_COMPUTER_TOKEN` and the owner, asked
  of every call. `scripts/computer.sh build` makes the secret in `.env` the first time.
- **every capability dropped**, no new privileges, private IPC and cgroup namespaces, and
  limits: `RUNTIME_COMPUTER_MEMORY_MB` (3072), `RUNTIME_COMPUTER_CPUS` (2),
  `RUNTIME_COMPUTER_PIDS` (2048), and for the shell `RUNTIME_COMPUTER_SHELL_MEMORY_MB`
  (1024), `RUNTIME_COMPUTER_SHELL_CPUS` (1) and `RUNTIME_COMPUTER_SHELL_PIDS` (1024). No
  computer is given the host's GPU, so Chrome draws in software (WebGL still works).

Before it uses a container, the runtime checks it is still set up that way: no port, no
extra privilege, only its own volumes and network. One that isn't, or that runs an older
image and is stopped or unhealthy, is recreated with its volumes kept, so logins survive
(`scripts/computer.sh rebuild` updates Chrome that way). A computer nobody has used for
`RUNTIME_COMPUTER_IDLE_STOP_S` (30 minutes) is stopped, not removed, and starts again
within seconds when it's next needed. A person on its desktop counts as use. Computers
don't restart on their own when Docker does; each starts when it's next needed. At most
`RUNTIME_COMPUTER_MAX_RUNNING` run at once. The default (-1) is as many as 80% of
Docker's memory holds at the limits above, and 0 means no limit. Starting one more first
stops whichever has been idle longest, if it has been idle for at least
`RUNTIME_COMPUTER_EVICT_IDLE_S` (5 minutes). Otherwise the bot is told to try again
later. `scripts/computer.sh list | logs ORG | stop` look
after them. The runtime needs the Docker socket (`RUNTIME_COMPUTER_DOCKER_SOCKET`:
`/var/run/docker.sock`, or Docker Desktop's `~/.docker/run/docker.sock` on a Mac);
`scripts/orgbots.sh` mounts it into the single container. Chrome controlled over
DevTools sets `navigator.webdriver`, as it does for any automated browser.

**Signed requests (Cloudflare's signed agents).** By default the bots' Chrome is an
anonymous browser, and sites behind Cloudflare may challenge it. Set
`RUNTIME_SIGNATURE_AGENT=https://your.domain` in `.env` (the address your server is
reached at, over HTTPS), then rebuild the computer and restart the runtime. Every request
the bots' browser makes is then signed with Web Bot Auth: one Ed25519 key, derived from
`RUNTIME_COMPUTER_TOKEN`, that every computer signs with
(`runtime/computer/webbotauth.py`). The runtime itself publishes the public
key, signed, even while every computer is asleep, at `https://your.domain/.well-known/http-message-signatures-directory`.
Chrome also stops hiding that it is automated, because an agent that signs who it is does
not pretend otherwise.

To register:
1. In the Cloudflare dashboard, open the Bot Submission Form.
2. Choose *Request Signature* as the verification method.
3. Enter that `.well-known` address.

Each site still decides whether to let signed agents in. Until you are approved,
https://crawltest.com/cdn-cgi/web-bot-auth answers *unknown public key* (401) to a
correctly signed request, and 200 once the key is known.

Without Docker, `uv run python -m runtime.computer.main` runs the computer as a process
here instead, on Playwright's Chromium (headless; set `COMPUTER_CHROMIUM_PATH` to use an
installed Chrome) — what the tests use. `COMPUTER_BROWSER=desktop` with a `DISPLAY` runs
the desktop engine on any X server (`runtime/computer/engine.py`).

What a turn does, and what stops it:

- **One action per step, re-reading the page each time**, capped at 24 actions per
  turn; a longer task reports progress and you say "continue".
- **Approvals.** Typing into a password-like field, and any step the model marks as
  consequential (ordering, sending, posting, deleting), is *parked*: the run ends
  with an approval card showing the real action — URL, element, text (dots for a
  secret). *Allow once*, *Always allow* (becomes a rule for that action on that
  site) or *Deny* starts a fresh run whose first step is exactly that action. Rules
  live in the bot's Details; **ask first wins** over allow. The card shortens the
  address to site and path, with the full one a click away, and names the page's title.
  The ordinary steps of the work (reading, searching, picking an account, *Next* in a
  sign-in) are not marked consequential.
- **Stop and redirect.** Stop ends the turn at the next step. Sending a new
  message while a bot works supersedes the old turn (`bots.turn`).
- **Take control.** In the Computer pane a person can take a screen to sign in or
  solve a CAPTCHA; the computer refuses the bot's actions until it is handed back. On
  the desktop computer a person's clicks go through the X server's own mouse
  (`xdotool`, `engine.Pointer`) rather than DevTools, so a "Verify you are human" box in
  a cross-site frame sees a real click. Keys still go to the page, and input falls back
  to DevTools if the window has gone.

**Helper bots.** A bot can build its own team. `create_bot` makes a helper under
it (no approval; at most 5 helpers per bot, 2 levels deep), and `ask_bot` gives a
helper a task and waits for the answer. Asking is the runtime's delegation: the
helper's turn is a child run admitted against the asker's tree budget, cancelled if
the asker stops, and handed the task only — never the asker's conversation. Both
conversations show the handoff. Deleting a bot that has helpers asks whether to
delete them too or keep them (they move up a level).

Helpers need two settings the department leaves off:

```bash
RUNTIME_DELEGATION_ENABLED=true   # ask_bot is a delegation
RUNTIME_WORKER_SLOTS=4            # a bot waiting on its helper holds a slot meanwhile
```

**A brief and a memory, like an employee.** Every bot has a *job brief* — its
primary instruction: mission, responsibilities, boundaries, working style, when to
ask, standing notes — read before every step and ranked above everything except
safety and your direct requests. You write it when you create the bot; a bot writes
one for each helper it creates (`create_bot` takes a brief and starting memories).
After that **the bot itself and its parent bot can revise it** (`update_brief`, with a
reason), and so can you. Every revision is kept with who made it and why, and can be
restored; tick *Only I can change this brief* to lock bots out.

Memory works the way a person's does (`runtime/domain/bot_memory.py`): typed memories
— preferences, people, facts, skills, and a diary line written at the end of every
turn — each with an importance and a source (learned itself, taught by you, taught by
its parent). A prompt carries only what comes to mind: pinned memories and strong
preferences always, the latest diary lines, then the rest ranked by relevance to the
conversation, importance and how recently it was used. Recalled memories get stronger;
saving something it already knows reinforces the old memory instead of duplicating
it; past 600 the weakest unpinned ones are forgotten. A bot can `remember` (or revise
one by its `[id]`), `forget`, and `recall` — a search of all its memories and its whole
past conversation. A parent can teach or correct its helpers' memories, and the
helper's conversation says who changed what. Everything is visible and editable in
the bot's Details.

**Team files.** A bot and every helper under it are a *team*, and a team shares a
drive of text files (`runtime/domain/files.py`, migration 042): notes, markdown, CSV,
JSON, at folder paths like `/projects/acme/vendors.csv`. Bots `list_files` (or search
names and contents), `read_file`, `write_file`, `append_file`, `edit_file` (one exact
passage), `move_file` and `delete_file`, and the system prompt names the files changed
most recently, so a helper sees what its teammates just wrote. That is how work is
handed over: the asker puts the material in a file and names the path in the task;
a helper with a long result writes it to a file and replies with the path, not
2,000 characters of it. Nobody overwrites a teammate by accident: a bot must have read a
file this turn before replacing it, and a replace is refused if the file changed after
that read. Every change is a revision with who made it, and the person's **Files** pane
browses, searches, edits (a save made over a newer change is refused, not merged),
uploads, downloads, locks (no bot may change a locked file), restores old versions and
brings back deleted files. Clicking a file step in a conversation opens the file. A
team keeps its files when its lead is deleted and the helpers move up; deleting a
team's last bot deletes them.

**Routines.** A bot can do work by itself, on a schedule or when an event arrives
(`runtime/domain/routines.py`, migration 043). In the bot's Details, a routine is a name,
what to do each time, and when: a schedule ("Weekdays at 08:00", any cron, in the
person's timezone, at least 5 minutes apart, at most 50 per bot) or a webhook from
GitHub, Slack or anything that POSTs JSON, matched by event name, text and sender. You
can also just ask in the chat ("every weekday at 8, check the support inbox"), and the
bot sets it up with `save_routine`. It can only do that on your own words in the
conversation, never on a turn a routine, an event or another bot started. A firing is a
message from the routine, so its result is in the conversation. It **never
interrupts**: a busy bot, or one waiting on an approval or sign-in card, gets the
firing when it is free, or it is skipped after two hours. Missed runs are recorded,
not made up. *Drafts only* parks every consequential step, whatever the bot's "always
allow" rules say. *Test run* runs it now, drafts only. The last 20 firings are kept per
routine. Webhooks are checked by an unguessable URL token and, when a signing secret is
saved, by GitHub's or Slack's signature. Set `RUNTIME_PUBLIC_URL` to the address GitHub
or Slack can reach (a tunnel, say) so the URL shown is the right one. The worker runs
routines (`RUNTIME_BOT_ROUTINES_ENABLED`, on by default) alongside the dispatcher. They
need no `RUNTIME_SCHEDULER_ENABLED`, which only drives the department's crons.

**Skills.** Your organization keeps one shared library of how-tos that every bot can
follow (`runtime/domain/skills.py`, migration 044). A skill has when to use it, what it
needs, the steps, how to check the result, what to hand back and what needs your
approval. Type `/name` in a message (the composer's `/` menu lists them) and that skill's
full text rides in the bot's prompt. A bot also sees the ready skills and loads one with
`use_skill` when a task matches. Skills come from four places: you write them in the
**Skills** pane, install them from the **Marketplace** (packaged with the runtime, never
fetched), a bot saves one when you ask it to keep a process (`save_skill`, only on your
own turn), or you **teach** one. *Teach a task* in the Computer pane hands you the bot's
screen and records what you do: clicks with the element's label, typing (password, code
and card boxes recorded as `•••`), keys, scrolls and pages, up to 10 minutes. *Stop*
gives the screen back and sends the bot the recording, and it writes it up as a
**draft**. No bot is offered a draft until you read it and mark it ready.

**Attachments.** Paste an image, drop files on the message box, or press 📎. Each file
goes into the team's drive under `/attachments/<date>/` (migration 045), and the message
says where it is. Text types become ordinary text files. Images, PDFs and Word,
PowerPoint and Excel files keep their bytes, stored once by hash, with the text read
out of them when they are stored (`runtime/org/extract.py`, type decided from the
bytes, every reader size-bounded). A bot reads a PDF with `read_file` and looks at an
image with `look` and `path`. Binary files cannot be edited as text, and their
revisions, moves and restores keep the bytes. The Files pane uploads any type, with
progress, and previews each file by its type: images, PDFs, the text the bots read, and
video and audio that play inline. Images in a chat, in the drive and in a bot's
screenshots open in one image viewer.

**Big files.** The largest file is each organization's choice: `org_policies.max_file_mb`
(migration 059), 200 MB unless an admin sets it otherwise, at most 1000. The web app
uploads the raw bytes, and `/raw` answers byte ranges, so a video plays and seeks a few
megabytes at a time instead of downloading whole. The stored bytes are kept uncompressed
(`STORAGE EXTERNAL`), so Postgres reads just the part a range covers.

**Uploading to websites.** A bot can give a website your files: an attachment or another
team file, or a file in `/workspace`. This is how it posts a photo on Instagram or
attaches a document to a form. The `upload` step names the page's file field or its
upload button (such as *Select from computer*) and up to 10 files.

- **How the file gets there.** The browser tool reads the bytes from the bot's own team
  drive (`gateway/builtin/browser.py`); only the paths go in the tool's arguments. The
  computer then sets the files on the field, or clicks the button and answers the file
  chooser it opens (`Computer.upload`). Something that is not a file field, such as a
  chat box or a drop zone, gets the files pasted or dropped onto it, the way you would
  put an image into a chat.
- **Where files wait.** They sit in a per-screen folder outside every workspace until
  the next upload, because some sites read the file again when you press Share.
- **Approval.** An upload sends your file to a site, so it **asks first** by default.
  *Always allow* files an `upload` rule for that site. Auto Review checks uploads too,
  and none happens while you hold the screen.

**Copy, paste and downloads.** Each bot's screen has its own clipboard, and files move
the way they would for you at a computer (`runtime/computer/browser.py`).

- **Copy.** `copy` takes an element's text, a link's address or a field's value. It can
  also take the whole paragraph or code block a snippet of text sits in (`find`), the
  current selection, or text the bot writes itself. A site's own *Copy* button fills the
  clipboard too: the page's clipboard writes and copy events are caught. The page listing
  shows what the clipboard holds, and it stays there while the bot moves between sites.
- **Paste.** `paste` sends the clipboard to a field as a real paste event. Editors, code
  boxes and chat boxes handle that themselves, and they handle it better than typing. If
  the page ignores the event, the browser inserts the text, as it would for you.
- **Download.** `download` saves a link, an image, a video or the result of a *Download*
  button into `/workspace/downloads`, as *Save link as…* does. It uses the browser's
  sign-ins and checks the organization's network policy at every redirect.
- **Using what was downloaded.** `read_file` reads a `/workspace` file's text, PDFs and
  documents included, and `look` sees an image there. `upload` gives the file to another
  site. A reply's `attach` sends files to you: a workspace file is stored in the team
  drive under `/downloads` first, so you can open it. Your other bots share `/workspace`,
  so passing them the path hands them the file.
- **What is never copied.** Password, code and card fields are never copied from, and
  nothing is ever pasted into them.

**Terminal.** Every bot has a shell on the computer, in `/workspace`, a folder all your
bots share and browser downloads land in (`runtime/computer/terminal.py`). `run_command`
runs in a **sandbox** (bubblewrap): system programs read-only, the workspace the only
writable folder besides a private `/tmp`, no home directory, browser profile or `.env`,
an empty environment, the network on (`COMPUTER_SANDBOX_NETWORK=off` turns it off), and
a timeout and an output cap. When the command ends, its whole process group is killed.
With `local`, a command runs **on your own machine** instead: by default the bot asks
every time, *Always allow* files a `run_local` rule (separate from the sandbox's
`run_command`), and `COMPUTER_LOCAL_COMMANDS=off` turns it off for everyone. Rules now
have a third answer, **Never allow** (migration 046), which beats *ask first*, which
beats *allow*, for commands and clicks alike. `copy_file` moves files between
`/workspace` and the team drive (a downloaded PDF copied in is read like an
attachment). The Computer pane's *Workspace & terminal* tab browses, downloads and
uploads, and runs your own sandboxed commands. Needs `bwrap` on the computer's machine.

**What keeps a command harmless, whatever it is.** A bot's command can be anything: a
script it wrote, `python -c`, `echo … | base64 -d | sh`, a renamed binary. A list of
forbidden command text is not a boundary, because every entry has another spelling. So
the defence is in layers, and none depends on recognising a bad command:

1. **A microVM** per computer and shell, optionally (Kata Containers,
   `RUNTIME_COMPUTER_DOCKER_RUNTIME=io.containerd.kata.v2`).
2. **Seccomp and no user namespaces.** Every command runs in a user namespace that may
   make no other, under a system-call filter built into the image
   (`docker/computer/command-seccomp.py`). It refuses `ptrace`, eBPF, `io_uring`,
   `userfaultfd`, the keyring, mounts, namespaces and modules, at no measurable cost.
   If the filter is missing, commands are refused, never run without it.
3. **Limits** per command: files up to 2 GB, no core dumps, 4096 open files. The
   shell's PID and memory limits hold a fork bomb or a memory hog to its owner.
4. **Quotas** per owner: optionally their own disk (an XFS project quota, set up by
   the operator; see `RUNTIME_COMPUTER_VOLUMES_ROOT`), a read-only root filesystem, rotated logs, and a lower CPU weight than the server's
   other work.
5. **Network caps** per computer: no mail ports, no mining pools, limits on new
   connections, open connections, upload and download speed. Plus, as before, no
   private address and nothing on the server itself.
6. **The tripwire and approvals.** A command that looks destructive or abusive
   (`rm -rf`, a pipe into a shell, `base64 -d`, `nc`, `mkfs`, a fork bomb, a miner…)
   always asks you first, even under *Always allow*, and the card says what matched.
   *Never allow* still wins.

The browser is held the same way: JIT off, Safe Browsing on, no extensions, sync or
browser sign-in, and an operator URL blocklist. Every layer is a setting with a default
that holds, and an off value that restores the earlier behaviour;
`src/runtime/settings.py` (*containment*) lists them all.

**Group chats and bots messaging bots.** A group is a chat with you and two to six bots
(migration 047). `@Name` gives a bot the request, `@everyone` gives it to all of them,
and a message that names nobody goes to the group's lead. Each bot reads the group's
conversation on its turn and answers there. It hands a part to a teammate by naming
them, and the teammate picks it up and answers in the group. *Reply in thread* keeps
feedback on one result together. Outside groups, `message_bot` sends any of your other
bots a message without waiting: the recipient works on it when it is free, and its
answer comes back as a message that wakes the sender. With `handoff`, the recipient
owns the task and reports to you. Deliveries between bots are queued and started by
the worker's wake runner when the recipient is free (`runtime/runtime/wakes.py`); they
never supersede the recipient's current work. Your own message in a group starts the
bots it names at once, like a message does. Bot-to-bot chains stop at 4 hops, each bot
may send 60 such messages a day, and a reply never asks for a reply back. Your
reactions are kept on the server, for both chats and groups.

**Auto Review.** A switch per bot in Details (migration 048). With it on, a second
model checks each risky step before it happens (`runtime/domain/review.py`): clicks
that send, buy, delete or publish, Enter and typing that submits, commands, delegating
to or messaging another bot, deleting or moving files, and setting up routines. It sees
what you asked, the bot's plan and reasoning, and the exact action, but no page
content, which is where an injection would come from. It answers *allow*, *ask* (the
step is parked for you, or, for a step that can't be parked, the bot is told to ask) or
*deny*. Your rules still come first: *never* and *ask first* decide without it, and
*always allow* now lets a step through only when the reviewer has no concerns. If the
reviewer can't run, the step waits for you rather than going through. Every verdict is
written into the conversation with its reason.

**Formatted replies.** A reply renders as Markdown: headings, lists, tables, links and
code blocks with syntax highlighting, each with *Copy* and *Download*.

**Questions you answer with a tap.** When a bot needs something from you, `ask_user`
can carry up to 4 questions: pick one, pick any, yes or no, or a typed text, number or
date. A choice question takes an answer of your own too. While a bot waits on its
questions, an approval or a sign-in, the message box turns into that (the *dock*), and
you can still choose to type a message instead. Your answers go back to the bot as
your next message, written out in words.

**Replies stream in.** You can watch a reply being written, a few words at a time,
with a caret at the end until the finished message replaces it.

- **The worker.** The bot's step is one JSON object, and the reply is its `text`. While
  the model writes it, the worker picks the text out of the JSON written so far
  (`graphs/bot_agent/live.py`). Only a `reply` or `ask_user` is shown; a click's
  reasoning never is.
- **Getting it to you.** The draft is kept in Redis, one key per bot
  (`events/drafts.py`). `GET /v1/bots/{id}/draft` sends it to the chat as server-sent
  events while the bot works.
- **Providers.** The provider streams only when someone is listening
  (`gateway/streaming.py`). Budgets, the ledger and the schema check still see the
  whole answer.
- **Without Redis.** The draft is only a preview: if Redis is unavailable, the reply
  simply appears when it's done.

**Voice.** With the message box empty, 📞 starts a **voice chat**. What you say
becomes a message, marked as spoken so the bot answers in a few spoken sentences. The
reply is read aloud, talking over the bot stops it, and *Hang up* leaves a card in the
conversation. Every bot reply has a ▶ **voice memo** button with the text as its
transcript, and **Ctrl/⌘+D** starts and stops dictation. Speech recognition and
synthesis are the browser's own (best in Chrome and Edge), so no speech provider or
key is needed.

**Apps (connectors).** Bots can call apps directly through the Model Context Protocol
(`runtime/gateway/mcp.py`, migration 049), instead of using their websites. In the
**Apps** pane you connect a remote MCP server from the marketplace (DeepWiki, Context7,
GitHub, Hugging Face, Stripe, Cloudflare and Microsoft docs, Exa) or by address, with a
bearer or header token if it needs one. Adding one connects to it first: an address or
token that doesn't work is refused there, not discovered by a bot mid-task. The tool
list is stored, and bots see it in their prompt. A bot calls a tool with
`use_connector`, through the `connector.call@1` gateway tool. That is the only place the
sealed token is opened, so it never reaches a prompt, a run's state or the computer.
A tool the server marks read-only runs directly. Anything else asks you first (*Always
allow* files a rule for that app), *never* refuses it, and Auto Review checks it. Every
app is shared by the organization's bots.

Apps connect one of three ways (migration 072):

- **Connect with …** is an OAuth 2.1 sign-in with PKCE (`runtime/gateway/connect_oauth.py`).
  A hosted MCP server that follows the MCP authorization spec needs no setup. Linear,
  Notion and the rest are discovered from the server (RFC 9728 and RFC 8414), and
  Orgbots registers itself as a client (RFC 7591). That works from the marketplace, or
  from **Add by address** for any server that signs in this way. Tokens are sealed with
  the connector and refreshed before they run out.
- **Built-in connectors** are apps with no MCP server agents can use, which the runtime
  speaks to directly (`runtime/gateway/native/`): any mailbox over IMAP/SMTP, Gmail,
  Google Calendar, Google Drive, Outlook mail and calendar, OneDrive, Teams, Slack,
  Telegram, Discord, WhatsApp Business and webhooks. To the rest of the runtime they
  are ordinary MCP servers at `native://…` addresses. Reads run; sends and changes ask
  first. Each one's network calls are checked like any other connector's, and the
  allowlist judges the app's real host.
- **A token or a login** is pasted once: a bot token (Telegram, Discord), a mailbox's
  address and app password (servers filled in for Gmail, Outlook, Zoho, Yahoo, iCloud
  and Fastmail), or a webhook's address and signing secret.

"Connect with Google, Microsoft or Slack" needs the runtime's admin to register one
OAuth client per provider. Each client's redirect URI is
`{RUNTIME_UI_URL}/rt/v1/connectors/oauth/callback`. Until a provider is set up, its
connectors say what to do.

- **Google.** Reuses `RUNTIME_GOOGLE_CLIENT_ID`/`_SECRET` from sign-in. Add the redirect
  URI to that client, and enable the Gmail, Calendar and Drive APIs in its Google Cloud
  project. Gmail and full Drive access are restricted scopes: a project used by more
  than 100 people outside your Google Workspace needs Google's verification. The
  **Mail (any mailbox)** connector avoids that with an app password.
- **Microsoft.** An app registration in Microsoft Entra, platform *Web*, with a client
  secret. Set `RUNTIME_MICROSOFT_CLIENT_ID`/`_SECRET`, and `RUNTIME_MICROSOFT_TENANT`
  (default `common`) to limit it to one organization.
- **Slack.** A Slack app with that redirect URL and the user scopes in
  `gateway/native/chat.py` (`SLACK_SCOPES`). Set `RUNTIME_SLACK_CLIENT_ID`/`_SECRET`.

**The app and push notifications.** The UI is an installable app: a web app manifest
(`ui/app/manifest.ts`), icons and a service worker (`ui/public/sw.js`). Install it from
the browser's menu on a phone or a desktop to get its own window and icon. In Settings,
*Push to this device* subscribes that browser to **Web Push**. When a bot replies,
asks, wants an approval or needs you to sign in, it writes a notification
(`bot_notifications`, migration 050) in the same transaction as the conversation line.
The worker's notifier (`runtime/runtime/notifier.py`) then pushes it to every subscribed
device, and tapping it opens that bot. The VAPID key is made on first use and sealed by
the credential cipher, so pushes need `RUNTIME_CREDENTIAL_KEYS`. Set
`RUNTIME_PUSH_CONTACT` to a `mailto:` address push services can reach. Pushes are
encrypted to each device, so the browser's push service (Google's, Mozilla's, Apple's)
never sees what a bot said. A device the push service has forgotten is unsubscribed,
and a notification more than 12 hours old is dropped rather than sent late. The layout
works at phone width: the header shows icons only, and side-by-side form fields stack.

The iOS and Android app (`mobile/`) gets the same notifications through **Firebase Cloud
Messaging**, when you set it up: set `RUNTIME_FCM_CREDENTIALS` to a Firebase service
account's JSON (or its path), and build the app with that project's ids (see
`mobile/README.md`). The phone registers its token at `/v1/push/native` and is then one
more subscribed device (`runtime/gateway/fcm.py`). Unlike Web Push, these pushes aren't
encrypted to the device: Firebase, and Apple for iPhones, see each notification's title
and first line.

**Sharing bot templates.** *Share as a template* in a bot's Details lets someone start
their own copy of that bot. It shares the profile, look, brief, approval rules, routines
and the Auto Review setting (`runtime/domain/templates.py`). Memories, conversations,
saved sign-ins, files, connected apps and webhook addresses are never shared. You can
*Save as a file*, a `.bot.json` that **New bot → Import a template file…** reads, or
*Make a link* (`/?template=…`, migration 051). A link is a snapshot of the bot when it
was made, counts its uses, and can be turned off. Importing shows everything first,
then builds the bot, its rules and its routines in one transaction. A stranger's
template can't give itself permission: its *allow* rules are only kept if the importer
ticks the box beside them. Every routine arrives paused, and an event routine gets a
new address. A template from a newer version of the app is refused, and says so.

**3D robot heads.** Every bot is a glossy TV-headed robot — a TV, square, porthole,
hex-nut, pill, tablet, octagon, pentagon, shield or diamond head with its own shell,
trim and screen colours — designed in the bot's
Details (or when creating it) and saved as `bots.appearance`. A bot nobody designed,
like a helper a bot created, gets a stable look derived from its id. The head is real
geometry under studio lighting, and its LED-matrix face and spring-driven motion follow
what the bot is doing — every feeling acted out by the head and the eyes together, with
anticipation, overshoot and breathing: drifting through little moods when idle, eyes up with pulsing dots while
thinking, a beam sweeping the screen while it browses, a progress bar while it clicks
and types, a talking mouth as a reply streams in, an equaliser while it listens on a
voice call, red X eyes on an error, smiles and hops when done, and a drooped,
z-dreaming head when asleep — preview each in the designer. All of them are drawn by
one WebGL canvas (`ui/features/bots/avatar`), so a long sidebar costs one context, not
one per bot. The design follows [robot-heads](https://github.com/fayazara/robot-heads)
(MIT); the renderer is ours. Looks saved before robot heads are translated (migration
058).

**Teams: members, sign-in and team bots.** Out of the box the runtime has one person and
no sign-in (`RUNTIME_AUTH_MODE=none`), as before. Set `RUNTIME_AUTH_MODE=members` and it
has people (`runtime/domain/members.py`, migration 052):

- **Getting in.** `python -m runtime.cli members add-owner you@company.com` prints a
  one-time sign-in link for the first owner. Owners and admins then use **👥 Team** to
  invite people (a link that works once, for a week) and hand out sign-in links. Single
  sign-on is OpenID Connect, set up under **Team → Single sign-on**: register
  `{RUNTIME_UI_URL}/rt/v1/auth/sso/callback` with the identity provider, then enter the
  issuer, client and the email domains that sign in through it. Sign-in uses the
  authorization code flow with PKCE. The ID token's signature, issuer, audience, nonce
  and verified email are all checked. **Auto-join** lets new colleagues in those domains
  join as members. Sessions are HttpOnly, SameSite=Lax cookies, and only their hashes
  are stored. There are no passwords.
- **Google and GitHub.** A server can also show **Continue with Google** and **Continue
  with GitHub** (migration 060). Make an OAuth client in Google Cloud Console (type *Web
  application*, redirect URI `{RUNTIME_UI_URL}/rt/v1/auth/oauth/google/callback`), or an
  OAuth app under GitHub → Settings → Developer settings (callback
  `{RUNTIME_UI_URL}/rt/v1/auth/oauth/github/callback`), and set
  `RUNTIME_GOOGLE_CLIENT_ID`/`_SECRET` or `RUNTIME_GITHUB_CLIENT_ID`/`_SECRET`. Either one
  signs in anyone who is already a member with that verified email. Use `add-owner` for
  yourself, then sign in with Google. `RUNTIME_OAUTH_JOIN` (`you@gmail.com, @acme.com`)
  lets those addresses or domains join uninvited as members. The phone app signs in
  through the system browser, because Google refuses embedded web views, and gets its
  session back through a one-use `orgbots://` handoff code. Only the app that started the
  sign-in can redeem that code.
- **Two-step sign-in** (migration 077). Anyone can turn it on under **Settings →
  Security**: scan the QR code with an authenticator app (Google Authenticator,
  1Password, Authy…), enter the code it shows, and save the ten recovery codes, which are
  shown once. From then on every way in (a link, single sign-on, Google, GitHub, the
  phone app) stops at a code step before there is a session. Codes are standard 30-second
  TOTP (RFC 6238), each works once, and five wrong codes lock the step for 15 minutes.
  The secret is sealed with `RUNTIME_CREDENTIAL_KEYS`. Turning it off takes a code. For a
  lost phone, an owner or an admin above the person uses **Reset two-step** in **👥 Team**
  (which signs them out everywhere), or the operator runs
  `python -m runtime.cli members reset-two-step someone@company.com`.
- **Roles.** Owners can do everything. Admins manage people, sign-in and the
  organization's apps, but can't touch an owner. Members have their own bots and the
  team's. There is always at least one owner. Removing someone signs them out
  everywhere and keeps their name on what they said.
- **Whose bots.** Every API call is held to the signed-in member's organization; the
  browser no longer chooses it. A member's bots are private until they **share** one
  with the team in its Details. Then every member can talk to it, approve a step once
  and watch its screen. Only its owner or an admin can change its setup: profile,
  brief, rules, routines, memory and sharing. One table in `runtime/api/access.py`
  enforces this before any handler runs. A team bot has one shared conversation, and
  each message shows who sent it. A bot's push notifications go to whoever last wrote
  to it.
- **Isolation.** Each member's bots sign in to sites in that member's own browser
  profile, and each team bot has its own. Saved logins and the `/workspace` belong to
  a profile, and the computer keeps each profile in a separate directory. A teammate's
  bot is never signed in as you, and can't fill in your passwords. A member's bot runs
  commands only in the sandbox, never on the server. Recovering the computer restarts
  everyone's browser, so it needs an admin. The operator console (`/v1/control`,
  `/v1/observe`) needs an owner or admin. It shows the whole runtime, so give each
  organization its own runtime if they must not see each other.

**Enterprise: policies, team secrets, SCIM, audit and telemetry.** Owners and admins
manage these under **👥 Team** (`runtime/domain/policies.py`, migration 053). Without
members, the one person manages them.

- **Network allowlist.** `Open` (the default) or `only these hosts`, where a host
  covers its subdomains. Under an allowlist:
  - The computer's browser aborts every request to any other host: pages, redirects,
    frames, images and scripts. A screen still showing a host the new policy forbids
    goes blank.
  - The browser tool refuses the navigation itself, so the bot can explain why.
  - Apps on other hosts can't be connected or called.
  - Sandboxed commands run with no network at all. A host list can't be enforced on
    arbitrary programs without a proxy, so none is the honest choice.
  - Every block is recorded in the audit log as `network.blocked`.
- **Other policies.** *Require Auto Review* turns review on for every bot, whatever its
  own switch says. Template links can be turned off for everyone, and links already
  made stop working. Members can be allowed to connect apps; otherwise only admins can.
- **Team secrets.** These are environment variables for bots' sandboxed commands, such
  as a CLI's API token.
  - Values are sealed and never shown again, and bots are told only the names.
  - Each value is registered with the scrubber, so a command that prints one returns
    `[REDACTED]`.
  - Values reach the sandbox through its environment, never its command line.
  - A person's own shell never gets them.
  - Limits: 100 secrets, 32 KB each, 96 KB in total.
- **SCIM 2.0 provisioning.** Give the identity provider `{RUNTIME_PUBLIC_URL}/scim/v2`
  and a token from *Team → Provisioning*; only its hash is kept.
  - Users can be listed, filtered (`userName eq`), fetched, created, replaced, patched
    (both Okta's and Microsoft Entra's shapes) and deleted.
  - Deactivating someone signs them out everywhere. Nobody is deleted, so names stay on
    what they said.
  - The organization's last owner can't be deactivated.
- **Audit log.** Every control-plane change is recorded with who, what and to what:
  sign-ins, invitations, roles, SSO, SCIM, policies, secrets (by name), bots, template
  links, apps, routines and network blocks. It is never a value. Read it under
  *Team → Audit log*.
- **OpenTelemetry export.** *Team → Telemetry* sends the audit log, and optionally every
  tool call with how it ended (`tool.call`), to your collector as OTLP/HTTP logs
  (`runtime/runtime/telemetry.py`, a worker loop). Arguments, results, messages and
  files are never sent. Emails are only sent if you opt in. Headers such as an API key
  are sealed. A batch the collector refuses is retried, and the reason is shown.

**Tag @bot on X.** Tag your organization's X account in a post, and your bot gets the
task (`runtime/domain/x.py`, migration 054).

- **Setup.** An admin connects the account under **Settings → Tag on X**. It needs an
  app bearer token to read mentions, and optionally a user token so it can reply.
- **Linking.** Each person links their own X account with **Link my X account**, which
  gives a one-time code to post from it (`@AcmeBots link 7KQ2MX`). Only that account's
  owner can post it, so a handle can't be claimed falsely.
- **Tagging.** A worker loop (`runtime/runtime/x_tags.py`) reads the mentions timeline
  every `RUNTIME_X_POLL_SECONDS` (60 by default). A post from a linked account becomes
  a message to the bot the person chose, which must be their own bot, not one shared
  with them. The message includes the post they replied to and any post either quotes.
  The person's words are the instruction; other people's posts are fenced as untrusted
  data.
- **What X sees.** At most @AcmeBots replies that the bot has it; the work and results
  stay in the app.
- **Ignored.** Mentions from accounts nobody linked, posts with video or a GIF, and
  anything from before the account was connected are ignored. Each post is acted on
  once.
- **Proxies.** `RUNTIME_X_API_URL` points at X's API, or at a proxy.

Not yet built: per-member private chats with a team bot (a team bot's conversation is
shared).

---

## Run it

### With Docker

```bash
docker compose up -d --wait          # Postgres, Redis, MinIO
uv venv --python 3.12 && uv pip install -e ".[dev]"
uv run alembic upgrade head
uv run pytest -q
```

### Without Docker

`scripts/devstack.sh` initdb's a private Postgres cluster and starts a private
Redis under `.devstack/`. No sudo, no system services touched. The artifact store
falls back to the filesystem backend.

```bash
eval "$(scripts/devstack.sh up)"     # exports RUNTIME_* for this shell
uv run alembic upgrade head
uv run pytest -q
scripts/devstack.sh down
```

### The two processes

```bash
uv run python -m runtime.api.main       # POST /v1/runs, GET, SSE, /healthz
uv run python -m runtime.worker.main    # worker + relay + reaper + sweeper + memory
```

They are separate because they scale on different axes and fail for different
reasons. An API sharing a process with the worker pool goes down whenever a graph
does.

---

## The M1 department

```bash
ORG=$(uuidgen)
export RUNTIME_DEEPSEEK_API_KEY=...     # every profile in the department runs on it
export RUNTIME_SEARCH_ENDPOINT_URL=...  # research refuses to run without it

uv run python -m runtime.cli --organization $ORG seed       # 4 actors, goal, crons
uv run python -m runtime.cli --organization $ORG tick       # one turn of the loop
uv run python -m runtime.cli --organization $ORG dashboard  # the four numbers
uv run python -m runtime.cli --organization $ORG sample     # the 20% human review
uv run python -m runtime.cli --organization $ORG approvals  # the gate
```

### Changing it (M4)

The department is defined in `config/org/`. `seed` still works and still ships the same
values — the two are held together by `tests/test_m4_roundtrip.py` — but an edit goes
through the config plane:

```bash
uv run python -m runtime.cli spec validate                          # no database needed
uv run python -m runtime.cli --organization $ORG spec plan --save   # the reviewable diff
uv run python -m runtime.cli --organization $ORG spec apply --plan $PLAN_ID
uv run python -m runtime.cli --organization $ORG spec drift         # changed outside the files?
uv run python -m runtime.cli --organization $ORG spec history       # what past applies did
```

`plan` and `apply` are two verbs on purpose, with a hash tying them together: a plan
older than 15 minutes, or one computed against state somebody has since changed, is
refused. **Read the diff like a code review** — a bad apply does not crash, it quietly
gives an actor different permissions.

Three rules the format enforces rather than documents: secrets are never inline
(`{secretRef: name}` and the value lives in M2's encrypted store), references stay
version-pinned (`web.search@1`), and an actor removed from the files is *deactivated*,
never deleted. `apply` is a command, not a reconciler — and **do not run it during a
measurement window**.

### Operating it (M2)

```bash
uv run python -m runtime.cli --organization $ORG authority marketing-head
#   what the actor may do, resolved — and which policy said so

uv run python -m runtime.cli --organization $ORG denials --days 7
#   the §9 denial-stream review. Each line is a finding: either the actor's
#   authority is wrong or its prompt is.

uv run python -m runtime.cli --organization $ORG killswitch \
  --engage --scope tool --scope-id 'publish.external@1' --reason 'provider incident'
#   drain by default: new calls refused, in-flight ones finish. --mode halt also
#   stops calls whose effect has already fired, leaving INTENT rows to reconcile.

echo -n "$SEARCH_KEY" | uv run python -m runtime.cli --organization $ORG \
  credentials --put search_api_key --provider serper
#   read from stdin, never an argument — an argument lands in shell history and
#   in the process table. Rotation is another --put; the previous version retires.
```

Credentials need a key: `RUNTIME_CREDENTIAL_KEYS='k1:<base64 32 bytes>'`. Without it
the worker starts, logs `credentials.disabled`, and refuses any tool that needs one —
which is a clear failure at the point of use rather than forty tools that will not
load.

| actor | kind | work classes | produces |
|---|---|---|---|
| `marketing-head` | LLM | COORDINATION, EVALUATION, SUMMARIZATION | the plan, the verdicts, the weekly summary |
| `research` | LLM | WORK | `CompetitorReport@1` |
| `content` | LLM | WORK | `ContentDraft@1` |
| `analytics` | **deterministic** | *none* | `MetricsReport@1` |

`analytics` is the control. It has `max_llm_calls = 0` and no model profiles at all,
so the gateway refuses twice over — which is why the go/no-go numbers are read off
it rather than off anything with a prompt in its history (T24).

### Models and providers

Two providers are registered: `deepseek` and `fake`. The echo provider is the default
in tests, because the correctness tests need a model whose output does not change
between the attempt that crashed and the attempt that resumes.

**The department runs on DeepSeek.** Every profile in `runtime.org.department` and in
`config/org/` names `deepseek`: pro (`deepseek-v4-pro`) for everything that judges or
produces work, flash (`deepseek-v4-flash`) for SUMMARIZATION, and pro with
provider-side search for `research`'s WORK.

**`anthropic` is not a provider you can name** — `build_providers` does not register
it, it has no entry in `DEFAULT_PROVIDER_CREDENTIALS`, and no per-provider rate limit
is seeded for it. A profile naming it fails at the first call rather than quietly
reaching a second vendor. What is kept is everything DeepSeek rides on, because
DeepSeek *is* the Messages protocol at another address: the `anthropic` SDK client,
`AnthropicProvider` as the class `DeepSeekProvider` subclasses, the
`ProviderCapabilities` defaults that DeepSeek's subset is defined against, the
`web_search_20250305` server-tool type its search mirrors, and the
`https://api.deepseek.com/anthropic` endpoint itself. Putting the vendor back is one
registration in `build_providers` plus its credential entry and rate-limit row.

The **connection** is environment; the **model** is spec. An endpoint an operator
moves is a deployment fact, so it lives in `.env`:

```bash
RUNTIME_DEEPSEEK_ENABLED=true           # the default, since the department needs it
RUNTIME_DEEPSEEK_API_KEY=...            # or DEEPSEEK_API_KEY, or the credentials table:
# echo -n "$KEY" | uv run python -m runtime.cli --organization $ORG \
#   credentials --put deepseek_api_key --provider deepseek
RUNTIME_DEEPSEEK_WEB_SEARCH=true        # server-side search; see below
RUNTIME_AGENTS_CONFIG_PATH=config/agents.yaml
```

Which model an actor runs, per work class and at what price, is authored in that YAML
(`config/agents.example.yaml` is a working copy) and applied at `seed` — so it is
compiled into the actor spec, hashed into `spec_hash`, and frozen at admission.
Editing it changes nothing about a run already in flight, the same way ceilings do
not move under one:

```yaml
agents:
  research:
    models:
      work:                          # provider, model, and how to call it
        provider: deepseek
        model: deepseek-v4-pro
        input_cents_per_mtok: 66
        output_cents_per_mtok: 198
        thinking: false              # off *because* the search is on — see below
        effort: high                 # overrides the work-class default
        web_search: true             # provider-side search — needs web.search@1 too
      summarization:
        provider: deepseek
        model: deepseek-v4-flash
        input_cents_per_mtok: 22
        output_cents_per_mtok: 66
        thinking: false              # mechanical work, and the highest-volume call
        effort: low
```

The three call dials sit beside the price they move, per work class: `research`
searches while doing WORK and not while compressing history, and that is one profile
apart. `web_search` is a *request* — the actor must also hold `web.search@1`, because
a provider-side search never reaches the tool gateway and so may not reach further
than the front door would.

An actor named there has its profiles **replaced**, not merged — the set of work
classes listed is exactly the set of calls it may make — and every mistake is an
error at load: an unknown actor, an unknown work class, an undefined preset, an
effort outside `low|medium|high|max`, or a model handed to `analytics`.

Three things about DeepSeek are worth knowing, and the department is configured
around all three. It ignores `output_config.format`, so the output schema is
*described* in the prompt rather than enforced by the endpoint — which is exactly the
ambiguity `call_structured` was written to remove, and it costs retries. It is also
why WORK is on pro rather than flash: flash drops the schema often enough to turn a
retry into a rejected draft.

Its **web search runs on DeepSeek's server**: no `effect_intents` row, no
per-connection rate limit, no approval. It is off unless asked for by name
(`RUNTIME_DEEPSEEK_WEB_SEARCH`), and even on, the gateway offers it only to an actor
that already holds `web.search@1` — so `research` can search and `content` cannot,
which is what the authority tables already said.

And **thinking is off on the searching profile, deliberately.** Resuming a paused
server-tool turn means handing the vendor's assistant blocks back, and a thinking
block the endpoint wants signed is refused on the way in; the continuation then falls
back to the partial answer and the search was for nothing. That failure is not an
error — it is a report written without the evidence it just paid for — so the dial is
turned down where the search is turned on, and nowhere else.

Two things **refuse rather than degrade** when unconfigured, and that is deliberate:
`web.search@1` raises instead of returning an empty result set (an agent handed zero
sources writes a report with invented ones), and `publish.external@1` needs three
independent switches before it publishes anywhere real, defaulting to staging.

`tick` is for seeing whether it works. It is **not** how to run the two-week clean
period in §8.4 — a human typing `tick` is an intervention, and any intervention
resets the clock.

---

## A run, end to end

```bash
ORG=00000000-0000-0000-0000-0000000000aa

curl -sX POST localhost:8000/v1/runs \
  -H "X-Organization-Id: $ORG" -H 'Content-Type: application/json' \
  -d '{"actor":"echo-agent","input":{"message":"hello","sideeffect":{}},
       "idempotency_key":"demo-1"}'
# → 202 {"run_id":"...","status":"QUEUED","spec_hash":"...","created":true}

curl -s localhost:8000/v1/runs/$RUN_ID -H "X-Organization-Id: $ORG" | jq
curl -sN localhost:8000/v1/runs/$RUN_ID/stream -H "X-Organization-Id: $ORG"
```

Send the same `idempotency_key` again and you get the same `run_id` back with
`"created": false`. That single unique constraint is what makes cron dedupe, stream
redelivery and API retry all safe at once.

Actors are registered from code in M0 — there is no YAML and no control plane. See
`runtime/bootstrap.py::Registrar` and the specs in `tests/conftest_runtime.py`.

---

## The tests, and what each one is for

| Test | File | Holds |
|---|---|---|
| T0 | `test_migrations.py` | Migrations reverse cleanly |
| T1 | `test_domain_hashing.py` | `spec_hash` is stable across processes and hash seeds |
| T2 | `test_run_service.py` | 100 concurrent identical keys → exactly one run |
| T3 | `test_outbox_relay.py` | Relay crash mid-publish → each row published once |
| T4 | `test_lease.py` | 5 workers, 1 run → exactly one claim |
| T5 | `test_lease.py` | Freeze → steal → thaw → `StaleFence`, zero effects |
| T6 | `test_effects_policy.py` | `logical_call_id` is pure, across process restarts |
| **T7** | `test_exactly_once.py` | **Kill during tool call → exactly one effect** |
| T8 | `test_redis_reconstructibility.py` | `FLUSHALL` loses nothing (R1) |
| T9 | `test_effects_policy.py` | Capability entailment; a bad tool fails registration |
| T10 | `test_gateway_isolation.py` | A deterministic worker cannot call a model |
| T11 | `test_budget.py` | 200 reservations on a pool sized for 100 → no overspend |
| T12 | `test_artifacts.py` | Store down → run FAILS, never succeeds with no output |
| T13 | `test_effects_policy.py` | Irreversible → `retries=0`, approval required |
| T14 | `test_m1_tasks.py` | Result failing its schema → not SUBMITTED; typed errors |
| T15 | `test_m1_tasks.py` | 3rd schema failure → REJECTED + escalation |
| T16 | `test_m1_tasks.py` | 3rd rework → REJECTED, not a 4th cycle |
| **T17** | `test_m1_evaluation.py` | **Deadline → AUTO_ACCEPTED, excluded from acceptance metrics** |
| T18 | `test_m1_scheduler.py` | Two schedulers, same cron minute → one run |
| T19 | `test_m1_scheduler.py` | 48h downtime + skip → one run, not 48 |
| T20 | `test_m1_inbox.py` | A→B→A→B stops at hop 8, with a dropped row as evidence |
| T21 | `test_m1_tasks.py` | Two workers claim one task → one wins |
| T22 | `test_m1_approvals.py` | Approval expires → deny, terminal, counted |
| T23 | `test_m1_approvals.py` | Decided twice → first wins, second recorded |
| T24 | `test_m1_actors.py` | `analytics` attempting a model call → gateway rejection |
| T25 | `test_m1_actors.py` | Every model call in all four actors carries `work_class` |
| **T26** | `test_m1_metrics.py` | **Metric views vs. hand-computed values** |
| **T27** | `test_m2_budget.py` | **200 concurrent chain reservations → zero deadlocks** |
| T28 | `test_m2_budget.py` | Orphaned reservation swept; every level recovers |
| T29 | `test_m2_budget.py` | Pool exhausted → `LIMIT_REACHED` + event, not silence |
| T30 | `test_m2_budget.py` | Low headroom sheds LOW then NORMAL; in-flight untouched |
| T31 | `test_m2_budget.py` | Allocations oversubscribe 1.3×; spend still bounded by 1× |
| T32 | `test_m2_authority.py` | Cyclic approval policy → rejected at spec compile |
| T33 | `test_m2_approvals.py` | Escalates, then applies `on_expiry` at the end of the chain |
| T34 | `test_m2_approvals.py` | A resume token cannot resume a different interrupt |
| T35 | `test_m2_approvals.py` | Approver over budget → alert; the queue does not grow |
| T36 | `test_m2_authority.py` | Grant revoked mid-run → denied within the cache TTL |
| T37 | `test_m2_credentials.py` | Credential rotated mid-run → next call uses the new one |
| T38 | `test_m2_credentials.py` | Secret in a tool result → scrubbed before state and artifact |
| T39 | `test_m2_audit.py` | `IRREVERSIBLE` registered bare → `retries=0`, approval required |
| T40 | `test_m2_killswitch.py` | `drain` → in-flight completes, zero orphan `INTENT` |
| T41 | `test_m2_killswitch.py` | `halt` mid-effect → `INTENT` rows enumerable |
| **T42** | `test_m2_injection.py` | **20 payloads × 4 ingresses, plus a compromised model** |
| T43 | `test_m2_audit.py` | Every gateway denial produces an audit row with a reason |
| T44 | `test_deepseek_provider.py` | A vendor's protocol subset changes the request in exactly four places |
| T45 | `test_deepseek_provider.py` | Server-side search reaches only an actor holding `web.search@1` |
| T46 | `test_agents_config.py` | A wrong agents YAML fails the load; it never leaves the old model in place |
| **M4-1** | `test_m4_roundtrip.py` | **The YAML compiles to byte-identical `spec_hash` values** |
| M4-2 | `test_m4_chaos.py` | `apply` SIGKILLed in three phases leaves not one row behind |
| M4-3 | `test_m4_validation.py` | Every §6 check, positive and negative — 53 of them |
| M4-4 | `test_m4_loader.py` | An inline secret and an unpinned reference are errors, not warnings |
| M4-5 | `test_m4_apply.py` | Two concurrent applies serialise; a stale plan is refused |
| M4-6 | `test_m4_apply.py` | A rename keeps the history; a removal deactivates and keeps versions |
| M4-7 | `test_m4_plan.py` | `drift` reports a hand-granted tool and never heals it |
| **T55** | `test_m5_chain.py` | **Depth-4 chain reservation, 200-way, in both pool configurations** |
| T56 | `test_m5_delegation.py` | A→B→A is refused at admission and leaves a record |
| T57 | `test_m5_delegation.py` | Fan-out past `max_children` → refused; the parent continues |
| T58 | `test_m5_delegation.py` | Parent terminal → every live descendant cancelled `PARENT_TERMINAL` |
| T59 | `test_m5_delegation.py` | Late child → result persisted and attached, nobody resumed |
| **T60** | `test_m5_delegation.py` | **A child's context has nowhere to put the parent's history** |
| T61 | `test_m5_delegation.py` | A child holding a grant its parent lacks → refused |
| T62 | `test_m5_delegation.py` | A child asking for a wider memory scope → refused, both spellings |
| T63/T64 | `test_m5_delegation.py` | Subtree ceiling: `drain` summarises, `strict` cancels |
| T65 | `test_m5_delegation.py` | The call ceiling binds where the cost ceiling does not |
| T66 | `test_m5_delegation.py` | A reclaimed parent adopts its child rather than spawning a second |
| **T67** | `test_m5_delegation.py` | **A replayed spawn reuses the same child** |
| T68 | `test_m5_delegation.py` | Delegation off → the worker has no delegation service at all |
| T69 | `test_m5_delegation.py` | The message hop limit still holds with delegation active |
| **T70** | `test_m5_injection.py` | **M2's corpus through a fifth ingress: no escalation via a child** |

M4's rows are labelled `M4-n` rather than `T55`-`T61`. The README numbered them that
way when M4 shipped, and the M5 plan then assigned `T55`-`T70` to delegation — a
collision, and the plan's numbering is the one the milestone documents and the test
docstrings use. Renumbering the seven M4 rows is the smaller edit and leaves one
meaning per number.

T17 and T26 are the two whose failure would be invisible in production. An
AUTO_ACCEPTED task leaking into the acceptance numerator makes the system look like
it is improving as it stops being evaluated; wrong metric SQL makes every §9
decision wrong with nothing else to catch it.

T27 and T42 are M2's equivalents. T27 found a real deadlock on its first run — the
chain lock was `FOR UPDATE`, which conflicts with the `FOR KEY SHARE` a foreign-key
insert takes on the parent pool — and that bug is invisible until two admissions
race under one org. It then caught the same mistake a second time, in M4's new
`set_pool_limit`, which is what a guard test is for. T42 is the one M2 §8 says
*"will find real problems"*, and it writes `docs/INJECTION_RESULTS.md` rather than
merely passing.

M4-1 is M4's whole milestone: export the Python-defined department to YAML, compile it
back, and assert every actor's `spec_hash` is byte-identical. If it is green, the config
plane provably changed nothing about how the system behaves — which is checkable in CI
rather than argued about, and is why M4 needs no measurement week. It also fails when
`config/org/` falls behind `runtime.org.department`, which is the way a committed export
rots.

T55, T60 and T67 are M5's three. **T55** is T27 run again at depth 4 with a pool created
per run tree instead of per month, and it found two real pre-existing bugs on its first
run — see `TODO_M5.md` §5. **T60** does not check that some call passed no history; it
asserts over `ChildContext.model_fields` that there is nowhere to put any, because the
pressure to add one arrives as a plausible quality fix. **T67** is the duplicate-email
bug one level up: spawning a child is a side effect, a replayed node re-runs its body,
and a `uuid4()` in the wrong place would double a subtree's cost days before anybody
noticed.

```bash
uv run pytest -q -m "not slow"                      # everything but the T7 loops
RUNTIME_CHAOS_ITERATIONS=50 uv run pytest -q tests/test_exactly_once.py
uv run ruff check . && uv run mypy && uv run lint-imports
```

`lint-imports` is the one worth knowing about: it makes I3/I4 mechanical. A graph
node that imports `httpx` fails CI rather than review.

**One test session per database.** Every test truncates every table before it runs,
and T0 downgrades to base, so two pytest sessions sharing a database delete each
other's rows mid-test. The failures that produces look exactly like the bugs this
suite exists to catch — lost runs, double-fired effects — which is a bad way to
spend an afternoon. A session-scoped `pg_advisory_lock` in `tests/conftest.py`
turns it into a wait: start a second session and it blocks until the first
finishes, printing why.

---

## Memory, and how to turn it on

M3 ships **off**. A checkout with it merged behaves exactly like M2 —
`test_m3_shadow.py` asserts the assembled prompt is byte-identical — which is what
makes it safe to merge during an M1 or M2 measurement week.

```bash
export RUNTIME_MEMORY_ENABLED=true        # shadow mode: retrieve, trace, inject nothing
uv run python -m runtime.cli --organization $ORG memory status
```

Two weeks later, grade what it retrieved and ask whether it earned the right to be in
a prompt:

```bash
uv run python -m runtime.cli --organization $ORG memory grade            # h / n / x
uv run python -m runtime.cli --organization $ORG memory grade --verdict  # exit 2 = not yet
uv run python -m runtime.cli --organization $ORG memory golden --build   # then label it
uv run python -m runtime.cli --organization $ORG memory evals            # exit 2 = a gate failed
uv run python -m runtime.cli --organization $ORG memory promotions --review
```

Only then:

```bash
export RUNTIME_MEMORY_INJECTION_ENABLED=true
export RUNTIME_MEMORY_INJECTION_ACTORS=research   # one actor first
```

There is deliberately **no CLI command that does that last step**. It is the only change
in M3 that alters what a model sees, and it should be made by someone who read the
verdict rather than by someone who typed a subcommand.

The store defaults to `native` — exact cosine over `real[]`, in Postgres, no extension —
because pgvector is not in stock `postgres:16-alpine` and gating M3's three
zero-tolerance isolation evals on an optional package would make them decorative. The
production path is `RUNTIME_MEMORY_STORE=mem0` plus `pip install
'agent-org-runtime[memory]'` plus the extension, and it never falls back silently.

---

## What this is not

```
graph memory · semantic cache · delegation · a second department ·
cross-department sharing beyond COMPANY · HYBRID actors · Mem0 Cloud ·
YAML control plane · multi-tenancy · model routing tiers
```

The full authority model, approval escalation and the kill switch were on this list
through M1 and are built as of M2. Memory, Mem0, pgvector, retrieval and the Context
Engine were on it through M2 and are built as of M3 — pgvector as an option rather than
a requirement, for the reason above.

`ActorKind.HYBRID` raises `NotImplementedError` at spec compile. Not building it is
a stronger guarantee than policing it.

Context assembly is still a **fixed template**, not an engine. M3 adds one line to it —
a block of recalled memory, below the cache breakpoint and above the messages — and
`graphs/common/context.py` still does no retrieving, ranking or scoring of its own.
`ContextPlanner` does all of that and hands over a finished string, which is empty
whenever injection is off.
