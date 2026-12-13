# Agent collaboration, waiting and unfinished work — implementation plan

One branch, one session. This plan fixes every problem found when bots work with other bots
(`message_bot`, `ask_bot` helpers, task notices, hand-offs, group posts), when bots wait (on a
busy peer, on the person, on a helper, on a check-in), and when work is left unfinished. It
then adds what a person running a large project needs to see and steer all of it. The last
part is a settings model that applies to projects and to main agents.

Base: current `main` (written against `c96ca56`; `6afaca7` and later merged since, so line
numbers can be off by a little). Next migration number: probably `079`; run `alembic heads` first.

What the code actually looks like now, and where this plan was adapted, is in
[`agent-collaboration-verified.md`](agent-collaboration-verified.md).

---

## 0. Ground rules for the implementer

- Tests run locally against `runtime_test` on :5432, never `runtime`:
  `RUNTIME_DATABASE_URL=postgresql+psycopg://runtime:runtime@127.0.0.1:5432/runtime_test RUNTIME_REDIS_URL=redis://127.0.0.1:6379/9 .venv/bin/python -m pytest tests/...`.
  CI is disabled on purpose; don't turn it back on.
- No `Co-Authored-By` or other attribution lines in commits or PR text.
- Write in the house style: docstrings explain *why*, and user-facing strings are short and
  plain ("Writer is finishing a task for Chief").
- Every behaviour change below has a test in **§9**. Existing tests in
  `tests/test_bot_conversations.py`, `test_bot_groups.py`, `test_m5_delegation.py` and
  `test_projects.py` must still pass, or be updated with a reason given in the commit.
- Web (`ui/`) and mobile (`mobile/lib`) ship together: every screen in §6 lands on both.
- `ui/` runs a Next.js with breaking changes. Read `ui/node_modules/next/dist/docs/` before
  touching routing.

---

## 1. Problems this plan fixes (with evidence)

### A. Conversations and conflicts
| # | Problem | Where |
|---|---|---|
| A1 | A run writes to whatever `bots.working_conversation_id` points at *now*, not the conversation it started in. If you message a bot mid inner-turn, the rest of that turn's output lands in your chat. | `org/bots.py:990` `record()` → `add_message` without `conversation_id`; `repositories/bots.py:1150` |
| A2 | Your message *supersedes* a bot's turn for another agent. The asking bot never gets an answer, and nothing retries the request. | `runtime/bots.py:550-566` (`_steerable` false → `bump_turn`) |
| A3 | Each bot has one `inner` conversation shared by every sender. B's turn for A reads B's last 20 messages with C, which mixes context and could leak between projects. | `repositories/bots.py:1187`, `recent_conversation` :1323 |
| A4 | Starting or reopening a chat and then sending mid-turn puts the old turn's "Switching to your newer instruction." into the new chat. | `graph.py:920` |

### B. Visibility
| # | Problem | Where |
|---|---|---|
| B1 | Bot-to-bot traffic is reachable only through "Between agents · N" at the bottom of each bot's history menu. No list shows it. | `Conversation.tsx:107`, `chat.dart:218` |
| B2 | No screen shows who is working for whom right now. | — |
| B3 | The web app has no task board, no roles/permissions UI and no model picker; mobile has all three. | `ui/lib/api/bots.ts` (only `tasks_open`) |
| B4 | Pending check-ins can't be seen or cancelled. | `org/groups.py:376-399` |
| B5 | No inbox across bots for approvals, questions, sign-ins, blocked or review tasks, dropped deliveries, failures. | — |

### C. Notifications and flags that mislead
| # | Problem | Where |
|---|---|---|
| C1 | B's reply to A sends a push to the person, linked to B's chat, which doesn't contain the reply. | `graph.py:1771` (only `delegation` exempted) |
| C2 | `message_bot` marks the recipient `unread`; your chat with it has nothing new. | `groups.py:318` |
| C3 | `bump_turn` clears `needs_attention` on *any* turn. A queued wake, check-in, event or routine erases "waiting for you" after an `ask_user`, a block or a failure. | `repositories/bots.py:703`, `runtime/bots.py:970` |
| C4 | A run the reaper marks ABANDONED leaves no chat line and sets no flag. The bot just stops looking busy. | `repositories/runs.py:173-198` |
| C5 | A routine run's record says "started" whatever the turn's outcome. | `runtime/routines.py:188-194` |

### D. Waiting and dead ends
| # | Problem | Where |
|---|---|---|
| D1 | A wake waiting on a busy bot is dropped after 6h. The sender is never told and waits forever. | `wakes.py:74-80` |
| D2 | An inner turn that needs an approval, sign-in or answer gets stuck: your chat hides the card (`pending` only "here") and the inner view is read-only with no dock. | `api/bots.py:839`, `Conversation.tsx:375` |
| D3 | A `handoff=True` hand-off has no ownership record. If the wake is dropped or the recipient fails, nobody owns the work. | `groups.py:300-317` |
| D4 | `ask_bot` parent polls up to 900s holding a worker slot, and ignores Stop and newer messages while it waits. | `runtime/delegation.py:230-257` |
| D5 | A helper that parks for approval: after you approve, its result lands only in its own chat and the parent never hears. | `graph.py:1858, 2220`; `runtime/bots.py:600-645` |
| D6 | A helper that finishes late emits `delegation.late_child`, and nothing listens. | `delegation.py:397` |
| D7 | Delegated turns can't `check_back` or auto-continue, and stop silently at the step budget. | `graph.py:1651, 1010, 987` |
| D8 | A group post naming a bot quietly expires that bot's open approval and sign-in cards. | `runtime/bots.py:942` |
| D9 | Calendar starts more than 15 min late are silently dropped. | `runtime/calendar.py:98-103` |

### E. Tasks
| # | Problem | Where |
|---|---|---|
| E1 | Each task notice adds a hop. With `MAX_HOPS=4` a review loop breaks after about two rounds; the only trace is "(not told: …)" in a step log. | `graph.py:2794-2812`, `groups.py:281` |
| E2 | Your own task changes tell no one, except an owner change, which goes through `BotManager.send` and *supersedes* the owner's turn and expires its cards. | `api/projects.py:343` |
| E3 | `due_at` is never read. No stale-task follow-up. If the owner bot is deleted, the owner becomes NULL and nobody is told. | `repositories/projects.py` |
| E4 | "Cancelled" doesn't stop an owner that is already working on it. | `graph.py` task notices (`wake=False`) |

### F. Resuming
| # | Problem | Where |
|---|---|---|
| F1 | The only way to resume after out-of-steps, blocked, outage or failure is to type "continue". | `graph.py:1041, 987, 3630, 840` |

---

## 2. Design in one picture

```
              ┌──────────── Settings (§5): org ceilings → project / main agent → defaults
              │
person ──chat──► Bot ◄──peer thread (per pair)── Bot
                 │  every run pinned to ONE conversation (A1)
                 │
         ┌───────┴────────┐
     bot_requests      Needs-you items
  (every ask between   (derived view: approvals, questions, sign-ins,
   agents is a row     blocked/review/overdue tasks, failed or
   with a state)        dropped requests, failed runs)
         │                    │
   Agents view (web+mobile)   Inbox (web+mobile), push only from here
```

There are three ideas:

1. **A run belongs to exactly one conversation.** It's fixed at start and every write uses
   it. This removes all of section A.
2. **Every request between agents is a row** (`bot_requests`) with an owner and a state. Waking, replying,
   hand-off, delegation, dropping and retrying all move that row. Nothing can disappear
   silently, because a row that isn't finished is always listed somewhere.
3. **One "Needs you" source.** Pushes, badges, the Inbox and `needs_attention` all come
   from the same rule, so they can't disagree.

---

## 3. Data model (migration `079_agent_collaboration`)

### 3.1 Peer threads replace the single inner conversation (A3)
- `bot_conversations.kind` allows `'chat' | 'peer'`. Add `peer_bot_id uuid NULL REFERENCES bots(id) ON DELETE SET NULL`.
- Add a unique index on `(bot_id, peer_bot_id) WHERE kind = 'peer'`, and drop `ux_bot_conversations_inner`.
- Data migration: for each `inner` conversation, split its messages by `payload->>'from_bot_id'`
  for user-role messages. Bot-role messages go into the thread of the `from_bot_id` that the
  `reply_to` / nearest previous peer message came from. If that can't be decided, use a
  thread with `peer_bot_id = NULL` titled "Earlier messages". Then delete the emptied
  `inner` rows, and change the check constraint to `kind IN ('chat','peer')`.
- One thread holds both directions: A's conversation with peer B and B's conversation with
  peer A are **two rows**, one per bot, as today. Each bot keeps its own side, and the UI pairs them.

### 3.2 `bot_requests` — every ask between agents (A2, D1, D3, D5, D6, E1)
```
id              uuid pk
organization_id uuid not null
project_id      uuid null            -- the asker's project, for filtering
from_bot_id     uuid null  -> bots   -- the asker (null for a person-made task notice)
to_bot_id       uuid not null -> bots
kind            text  -- 'message' | 'handoff' | 'helper' | 'task_notice' | 'group_mention'
task_id         uuid null -> bot_project_tasks
message_id      uuid null            -- the message in the recipient's peer thread
reply_conversation_id uuid null      -- where the answer goes back to (asker's chat or thread)
state           text  -- 'queued' | 'working' | 'waiting_person' | 'answered' | 'owned'
                      --  | 'done' | 'dropped' | 'failed' | 'cancelled'
state_reason    text default ''
run_id          uuid null            -- the recipient's run working on it
hops            int  not null default 0
due_at          timestamptz null     -- when it is considered late (settings: wait_for_busy)
created_at, updated_at, finished_at
```
Indexes: `(to_bot_id, state)`, `(from_bot_id, state)`, `(project_id, state, updated_at)`.

`bot_wakes` gets a `request_id` column so each wake that came from a request links back to it.

### 3.3 Settings columns (§5)
- `bot_projects.settings jsonb not null default '{}'`
- `bots.settings jsonb not null default '{}'` (read only for `kind='main'` top-level bots; ignored elsewhere)
- `org_policies.collab jsonb not null default '{}'` (org defaults and ceilings)

### 3.4 Small columns
- `bot_project_tasks`: `last_activity_at timestamptz`, `nudged_at timestamptz`,
  `review_rounds int default 0`, `escalated_at timestamptz`.
- `bot_routine_runs`: `outcome text default ''` (replied / failed / stopped / skipped), linked through `run_id` (C5).

---

## 4. Backend changes

### 4.1 Pin every run to its conversation (A1, A4)
- `BotManager._start(..., conversation)` puts `conversation_id` in the run input,
  always resolved: the person's chat, a peer thread, or a group.
- `graphs/bot_agent` reads `ctx.input["conversation_id"]` once and passes it to every
  `bots.record(...)`, `say(...)`, `add_message(...)` and `recent_conversation(...)`. Add a
  `conversation_id` parameter to `org/bots.py:record` and make it **required** for run
  writes (assert in tests). Keep `working_conversation_id` only for "is the bot busy *here*"
  in `/messages` and `_steerable`.
- `recent_conversation(bot_id, limit, conversation_id)` takes the conversation explicitly.
- The superseded/stopped notes go into the run's own conversation.

### 4.2 Request lifecycle (`org/requests.py`, new `RequestService`)
| Event | Request state | Side effects |
|---|---|---|
| `message_bot` / `handoff` / task notice / group mention | `queued` | Message goes into the recipient's **peer thread with the sender**; a wake is created with `request_id`. |
| Wake starts a turn | `working`, `run_id` set | Turn runs pinned to the peer thread. |
| Turn parks an approval, sign-in or `ask_user` | `waiting_person` | See §4.4. |
| Turn replies (`relay_reply`) | `answered` → `done` | Answer goes to `reply_conversation_id`; asker woken (as today). |
| Hand-off accepted (recipient's turn ends ok) | `owned` | Recipient is the owner; shown in Agents view until the recipient's `reply`/task `done` closes it as `done`. |
| Wake waited past `wait_for_busy_minutes` | `dropped` | Asker gets a system message in `reply_conversation_id` ("Writer was busy for 6 h and didn't take this — retry, or ask someone else") and is woken. The person gets an Inbox item if `notify.dropped`. |
| Turn failed / abandoned | `failed` | Same notice as dropped; Retry button (§6). |
| Person messages recipient mid-turn with `interrupt_policy='queue'` | stays `working` | §4.3. |
| Interrupted (`interrupt_policy='interrupt'`, or Stop) | back to `queued` with `state_reason='interrupted'` | Re-queued wake with no hop added; asker isn't told unless it later drops. |
| Task cancelled | `cancelled` | If the owner's turn is working on that task (`run_id` match), set `stop_requested` (E4). |

`WakeRunner._skip` and `start_wake` exceptions call `RequestService.drop/fail` (D1). The
`delegation.late_child` event subscriber calls `RequestService.answer` for `kind='helper'`
(D6). `decide()` on a helper's parked action resumes it *with* `_delegation` restored from the
request, and the result is delivered as a late answer (D5).

**Hops** (E1): only `kind='message'` replies count toward `max_hops`. Task notices and group
mentions from the system don't add hops and don't count against the daily allowance. A task's
own loop is limited by `max_review_rounds` (§5).

### 4.3 When the person and an agent want the same bot (A2)
`BotManager.send` when the bot's live turn is in a **peer thread**:
- `interrupt_policy = 'queue'` (default): don't supersede. Store the message in the person's
  chat, and queue a `person` wake that starts as soon as the peer turn ends (`busy()`
  already gates wakes). Return `Sent(queued=True)`. The chat shows a docked banner: "Writer
  is finishing a task for Chief · Stop it and answer me". The button calls
  `POST /v1/bots/{id}/interrupt`, which re-queues the request (above) and starts your turn.
- `interrupt_policy = 'interrupt'`: today's supersede, but through the re-queue path, so the
  request isn't lost.

A person's message never expires cards that belong to a **different** conversation. Only cards
in the same conversation are expired (fixes D8 for group posts too: group posts never expire 1:1 cards).

### 4.4 An inner turn that needs the person (D2)
`inner_needs_person` setting:
- `'ask_asker'` (default for project agents): `ask_user` in a peer turn becomes the reply to
  the asking bot (same as delegation does today). Approvals and sign-ins can't be answered by a bot,
  so they always go to the person.
- `'ask_me'`: the question goes to the person.

When it goes to the person: the card is created as today, plus an Inbox item "Writer (working for Chief) needs
approval: …". `/messages` returns pending cards for **any** conversation of that bot, each
tagged with its `conversation_id`. The chat screen shows the card from another conversation
as a dock with a header line ("From Writer's work for Chief"), so you can approve it from your
own chat, from the thread view (no longer read-only for cards) or from the Inbox.

### 4.5 One rule for "needs you" (C1, C2, C3, C4)
New `org/attention.py`: `needs_you(bot) -> list[Item]`, computed from these sources:
pending approvals, sign-in requests, the latest unanswered `ask_user` (message flag
`awaiting_person=true`, cleared when the person replies in that conversation), failed or
abandoned runs not yet acknowledged, blocked tasks, tasks waiting for the person's review,
dropped or failed requests whose asker is a main agent, and overdue tasks (if notify allows).
- `bots.needs_attention` becomes a cache refreshed from this rule, not something a later turn can clear (C3).
  Remove `needs_attention = false` from `bump_turn`. Clear it only when the item is resolved.
- `unread` is set **only** when something lands in a person-visible chat (C2).
- Pushes are sent only when a new needs-you item appears, or when a reply lands in the person's
  chat, and only if the per-scope `notify` setting allows it (C1). Peer-thread replies never push.
  Every push carries a deep link: `/?bot=<id>&conversation=<id>` or `/?inbox=<item>`.
- The reaper's ABANDONED marks call `attention.run_failed(run)`, which writes "I stopped unexpectedly"
  into the run's conversation with a Retry action, and fails its request (C4).

### 4.6 Delegation (`ask_bot`) fixes (D4, D7)
- `_await_child` polls `stop_requested` and `bot.turn` too. When either changes, it detaches:
  the child keeps running, the request stays `working`, and its answer later comes in through
  `late_child` (D6) into the parent's conversation, waking the parent.
- `helper_timeout_minutes` setting replaces the env-wide 900 s default (env stays as the ceiling).
- Delegated turns may auto-continue up to `max_continues` (setting). At the step budget they
  return "partial: …" to the parent with a note, instead of stopping silently.

### 4.7 Tasks (E1–E4)
- New `runtime/task_watch.py` (`TaskWatcher`), ticking with `WakeRunner`:
  - **Overdue** (`due_at < now`, not done or cancelled): nudge the owner once; after
    `escalate_after_minutes`, notify the project lead (or main agent if none), then the person (Inbox).
  - **Stale** (`doing`/`todo` with `last_activity_at` older than `stale_after_hours`): same ladder.
  - **Owner deleted**: the task goes back to `todo` with no owner, and the lead is notified.
- When the person changes a task in the UI (status, owner, notes), the owner is told through a
  `task_notice` **request** (a wake), never `BotManager.send` (E2).
- Each `review → doing` adds to `review_rounds`. Past `max_review_rounds`, the task goes to
  `blocked` with reason "review loop" and becomes a needs-you item.
- `last_activity_at` is updated on any task update and whenever its owner's run records a step
  that mentions the task id.

### 4.8 Check-ins, routines, calendar (B4, C5, D9)
- `GET /v1/bots/{id}/checks`, `DELETE /v1/bots/{id}/checks/{wake_id}`. The chat header shows
  "Checks back at 15:40 · Cancel".
- Routine runs store `outcome` when the turn ends (C5). A failed routine becomes a needs-you
  item if `notify.routine_failed` is on.
- Calendar: a start more than `LATE` late is recorded as `missed` and shown in the Inbox when the
  agent was an attendee (D9).

### 4.9 Resume without typing (F1)
- Every end-of-turn kind that can be resumed (`budget`, `blocked`, `outage`, `failed`, `abandoned`)
  writes a message payload `{"resume": {"kind": ..., "run_id": ...}}`.
- `POST /v1/bots/{id}/resume {message_id}` starts a turn whose input carries the earlier plan and notes
  (the same thing "continue" does today) in that message's conversation.
- The UI shows **Continue** / **Retry** buttons on those messages.

---

## 5. Settings: projects and main agents

### 5.1 Schema (`domain/collab.py`, a pydantic model with `extra="forbid"`)
```python
class CollabSettings(BaseModel):
    # Talking between agents
    max_hops: int = 6  # 1..12; replies between agents per chain
    daily_bot_messages: int = 60  # 0..500 per agent
    project_agents_may_ask_main: bool = False  # loosen levels.may_message for this project
    # Waiting
    wait_for_busy_minutes: int = 360  # 15..2880; before a request is dropped
    on_drop: Literal["tell_asker", "tell_asker_and_me"] = "tell_asker"
    interrupt_policy: Literal["queue", "interrupt"] = "queue"
    inner_needs_person: Literal["ask_asker", "ask_me"] = "ask_asker"
    helper_timeout_minutes: int = 15  # 1..120, capped by env
    max_continues: int = 3  # 0..20 automatic continues per task
    # Tasks
    stale_after_hours: int = 24  # 1..336; 0 = off
    escalate_after_minutes: int = 120  # owner → lead/main → person
    max_review_rounds: int = 3  # 1..10
    task_needs_person_review: bool = False  # 'review' tasks also go to the person
    # Notifications (what reaches the person's phone and Inbox)
    notify: set[
        Literal[
            "needs_you",
            "blocked",
            "task_done",
            "review",
            "overdue",
            "dropped",
            "routine_failed",
            "agent_replies",
        ]
    ] = {"needs_you", "blocked", "dropped"}
    quiet_hours: tuple[str, str] | None = None  # "22:00","07:00" in the person's time zone (075)
    digest: Literal["off", "morning", "evening"] = "off"  # one summary push instead of many
```

### 5.2 Where a bot's settings come from (`resolve(bot) -> CollabSettings`)
1. **Project agent** (`project_id` set): `bot_projects.settings`.
2. **Main agent and its helpers**: the main agent's `bots.settings`.
3. **Personal bot**: defaults.

Each level is merged over **org defaults** (`org_policies.collab.defaults`). Then every
number is clamped to **org ceilings** (`org_policies.collab.ceilings`, e.g. `max_hops ≤ 8`,
`daily_bot_messages ≤ 200`) and to plan limits in SaaS (`plans.limits`). A request
between two scopes (main agent → project agent) uses the **recipient's** waiting settings
and the **sender's** message limits.

Replace each hard-coded constant with `resolve(bot).<field>`: `MAX_HOPS`,
`DAILY_BOT_MESSAGES`, `MAX_WAIT_HOURS`, `delegation_child_timeout_seconds`. Keep the constants as defaults.

### 5.3 API
- `GET/PATCH /v1/projects/{id}/settings`: the merged value, plus `source` per field (default / org / project) and `ceilings`.
- `GET/PATCH /v1/main/settings`: the person's main agent.
- `GET/PUT /v1/admin/policy`: gains `collab: {defaults, ceilings}`.
- Only owners/admins may PATCH; project leads (bots) can read them but can't change them.

### 5.4 Presets (one tap, then fine-tune)
| Preset | For | Key values |
|---|---|---|
| **Hands-off** | Big projects you check daily | `interrupt_policy=queue`, `inner_needs_person=ask_asker`, `notify={needs_you,dropped}`, `digest=morning`, `stale_after_hours=24` |
| **Close watch** | New or risky projects | `inner_needs_person=ask_me`, `notify=all`, `task_needs_person_review=true`, `max_hops=4` |
| **Fast team** | Many agents, heavy back-and-forth | `max_hops=10`, `daily_bot_messages=200`, `wait_for_busy_minutes=60`, `stale_after_hours=6` |

---

## 6. User experience (web and mobile)

### 6.1 Inbox — "Needs you" (B5)
- Web: a new top-level sidebar item with a count. Mobile: a tab (or the top of Home) with a badge.
- One list from `GET /v1/inbox` (§4.5). Each row shows the bot's face, the project, what's
  needed, how long it has waited, and **actions inline**: Approve / Deny, Answer (text field),
  Sign in, Review (open task), Retry / Ask someone else (dropped or failed request), Continue,
  Open chat.
- Filters: All · per project · Main agent. Group by project when there's more than one.
- An Inbox item clears itself when the underlying thing is resolved, from wherever it was resolved.

### 6.2 Agents view — who's working with whom (B1, B2)
- Inside each project, and for the main agent: an **Agents** tab listing every
  `bot_request` that isn't finished, plus recently finished ones.
  `Chief → Writer · "Write the launch post" · working 4 m` / `answered` / `owned by Designer` / `dropped (busy 6 h) · Retry`.
- Tapping a row opens the **pair thread**: both bots' sides merged by time (mobile already
  has `showThread`; build the same for web). It's read-only except for cards and Retry/Stop.
- The chat list gets a collapsed **Agents** section under your chats: one row per active pair
  ("Chief ↔ Writer · working…"). The bot's history menu lists its peer threads by name
  instead of "Between agents".

### 6.3 Live status everywhere
Each bot row (sidebar, project screen, home) shows exactly one status, chosen in this order:
**Needs you** › **Working for {asker}** › **Working** › **Queued (n)** › **Checks back 15:40** › idle.
The chat header shows the same line, and the composer banner from §4.3 when your message is queued.

### 6.4 Project overview (big projects)
`/projects/{id}` (web) and `ProjectScreen` (mobile) get a top summary:
- Counters: Needs you · Blocked · In review · Overdue · Working now · Done this week.
- **Board** (web parity with mobile, B3): todo / doing / review / blocked / done columns, drag to
  change status or owner, due dates, a stale badge, and an "Ask the lead" button on each card.
- **Timeline**: the last 50 events (task changes, requests, drops, approvals) as one feed.
- **Roles & permissions** and **Collaboration settings** (§5) on web, with presets, matching mobile.

### 6.5 Messages
- Web shows the "Asked Writer · 1m 12s ›" line mobile has, instead of "From Writer (agent)".
- Resume buttons (§4.9) on budget, blocked, failed and abandoned messages.
- A card from another conversation is shown with its origin line (§4.4).

### 6.6 Real-world walk-through (what "done" feels like)
1. You tell Chief (main agent): "Launch the spring campaign." Chief creates 6 tasks in project
   *Spring*, and asks Writer and Designer. Your chat shows "Asked Writer, Designer · working".
2. You leave. Designer needs a stock-photo purchase approved. That's one push: "Designer (for Chief)
   needs approval". You approve from the lock-screen deep link into the Inbox, and Designer carries on.
3. Writer is busy for 7 h on another task. Its request from Chief drops, and Chief is told and
   re-asks Copywriter. You see it in the Agents tab; there was no push, since the Hands-off preset doesn't notify for drops.
4. A review bounces 3 times. The task goes to *blocked: review loop*, and your Inbox shows it with both versions linked.
5. In the morning, a digest push: "Spring: 4 done, 1 needs you, 1 overdue." Opening the project shows exactly those.
6. You message Writer while it's working for Chief. Your message waits ("Writer is finishing a
   task for Chief · Stop it and answer me"); nothing of Chief's work spills into your chat.

---

## 7. API summary (new or changed)
```
GET    /v1/inbox?project=&scope=main                  needs-you items
POST   /v1/inbox/{item_id}/act {action, text?}        approve|deny|answer|retry|reassign|continue|dismiss
GET    /v1/requests?project=&state=&bot=              agent requests (Agents view)
POST   /v1/requests/{id}/retry | /cancel | /reassign {to_bot_id}
GET    /v1/bots/{id}/conversations                    chats + peers[] (replaces `inner`)
GET    /v1/bots/{id}/messages?conversation=           pending cards for all conversations, tagged
POST   /v1/bots/{id}/interrupt                        stop the peer turn, run my queued message
POST   /v1/bots/{id}/resume {message_id}
GET    /v1/bots/{id}/checks     DELETE /v1/bots/{id}/checks/{wake_id}
GET/PATCH /v1/projects/{id}/settings     GET/PATCH /v1/main/settings
GET/POST/PATCH /v1/projects/{id}/tasks   (wire into ui/lib/api; exists on backend)
GET    /v1/projects/{id}/timeline
```
Keep `inner` in the `/conversations` response for one release (set to the newest peer thread),
so older mobile builds keep working.

---

## 8. Order of work inside the session
Each commit is in a working state:
1. Migration 079 + repository methods + `CollabSettings` and `resolve()`. Tests §9.1.
2. Run pinned to conversation (4.1). Tests §9.2.
3. `RequestService` + wiring into `message_bot`, `relay_reply`, `WakeRunner`, handoff, task notices, group mentions, `late_child` (4.2, 4.6). Tests §9.3.
4. Queue/interrupt (4.3), cards from another conversation (4.4), attention rule and pushes (4.5). Tests §9.4.
5. TaskWatcher, task notice changes, review rounds (4.7); checks, routines, calendar (4.8); resume (4.9). Tests §9.5.
6. API endpoints (§7) + settings endpoints. Tests §9.6.
7. Web: API client, Inbox, Agents view + pair thread, status line, project overview + board + settings, resume buttons.
8. Mobile: same screens; `api.dart` models; replace "Between agents" with peer threads.
9. Full backend suite, `npm run lint && npm run build` in `ui/`, `flutter analyze && flutter test` in `mobile/`.

---

## 9. Tests (backend, pytest)
### 9.1 Settings
- Resolve order and clamping: project > org default > built-in; org ceiling wins; a main agent's helpers use the main agent's settings.
- PATCH rejects unknown keys and values out of range.
### 9.2 Conversation pinning
- A peer turn running while the person sends: none of the peer turn's messages land in the person's chat (A1).
- A new chat started mid-turn: the "superseded" note stays in the old chat (A4).
- Two senders to one bot: each turn's `recent_conversation` contains only its pair's messages (A3).
- Migration split of a legacy inner conversation with two senders.
### 9.3 Requests
- message → working → answered → done; the reply lands in the asker's original chat.
- Busy past `wait_for_busy_minutes` → dropped; the asker gets the notice and a wake (D1).
- Recipient run fails or is abandoned → failed + notice (C4).
- Handoff → owned → done when the recipient replies; dropped handoff → notice (D3).
- Helper parks → approved → result delivered to the parent as a late answer (D5).
- `late_child` → answer delivered and parent woken (D6).
- Review loop with 4 rounds is not blocked by hops; stops at `max_review_rounds` (E1).
### 9.4 Conflicts and attention
- `interrupt_policy=queue`: person's message queued, peer turn completes, then the person's turn runs (A2).
- `interrupt` endpoint: request re-queued, not lost.
- A card parked in a peer turn appears in the person's `/messages` with its origin (D2).
- A group post doesn't expire 1:1 cards (D8).
- A wake after `ask_user` doesn't clear needs_attention (C3).
- Peer replies don't push, and don't set unread on the recipient (C1, C2).
- `notify` and `quiet_hours` respected; digest collects instead of pushing.
### 9.5 Tasks and the rest
- Overdue and stale ladder: owner nudged → lead → person, once each.
- Owner deleted → task back to todo, lead told.
- Person's status change tells the owner without superseding its turn (E2).
- Cancel stops the working owner (E4).
- Check-ins list and cancel; routine outcome recorded; late calendar start becomes an Inbox item.
- Resume endpoint continues in the right conversation (F1).
### 9.6 API
- `/v1/inbox` lists each kind of item and `act` resolves each.
- `/v1/requests` filters by project, state and bot; retry, cancel and reassign.

---

## 10. Long-running projects (weeks, unattended)

The sections above stop work from being *lost*. This section stops it from *stalling* or
*costing too much* over weeks. Each item has a test.

| # | Problem | Fix |
|---|---|---|
| L1 | 4 worker slots in total (`docker/start.sh:208`), and an `ask_bot` parent keeps its slot while it polls for up to 15 min (`runtime/delegation.py:230`). Four waiting parents fill every slot, so their helpers can't start and everything freezes. | The parent run gives up its slot: status WAITING_CHILD with no lease, resumed by the child's completion event (or the timeout). Turns are claimed in priority order: person message > needs-you resume > agent request > routine/check-in. Test: 6 parents each asking a helper with `worker_slots=4` all finish. |
| L2 | On a provider or tool outage the bot stops with "Ask me to carry on" (`graph.py:3630`). One night's outage stops every agent. | `outage_retry`: re-queue the turn automatically at 5 min, 15 min, 1 h, 3 h. After that, one Inbox item per outage cause (grouped across bots), not one per bot. Test: an outage that clears on the 2nd retry finishes with no Inbox item. |
| L3 | After a deploy or restart, the reaper marks running turns ABANDONED; §4.5 would then fail every request and notify. | An abandoned run's request is re-queued once automatically (`state_reason='restarted'`). It fails and notifies only if the retry is also abandoned. Test: abandon once → finishes on retry, no notice. |
| L4 | In a pair thread months long, "the last 20 messages" may be an unrelated older request. | A request turn reads its own request's message chain first, then a short summary of the pair's earlier history (stored on the peer conversation, refreshed when the thread grows by 40 messages). Test: an old request's text is not in the new request's prompt context except via the summary. |
| L5 | 40 tasks going stale on the same day → 40 nudges to the lead. | TaskWatcher batches: one nudge per owner per tick listing their tasks; at most `max_escalations_per_hour` (setting, default 5) per project to the lead or person; the rest go into the digest. Test: 40 stale tasks → 1 owner message, ≤5 escalations. |
| L6 | `owned` hand-offs that are never finished stay open forever. | Owned requests get the same stale → lead → person follow-up as tasks (`stale_after_hours`). Test. |
| L7 | No spending limit (self-hosted is unlimited; the daily cap counts messages, not cost). | Settings `budget_daily_cents` / `budget_monthly_cents` (null = off) per project and per main agent, metered from the existing run usage records. At 80%: an Inbox item and a push. At 100%: agent-started turns (requests, check-ins, routines, TaskWatcher) are held with reason "budget"; the person's own messages still run. Test both thresholds. |
| L8 | A queued person message can wait behind a long peer turn that keeps auto-continuing (up to 20 chunks). | Setting `max_queue_wait_minutes` (default 10). Past it, the peer turn is interrupted through the re-queue path (§4.2) and the person's turn runs. A peer turn never auto-continues while a person message is queued. Test. |
| L9 | Messages, wakes, routine runs and requests are never pruned (only memories at 180 days, screenshots and file revisions are). | A daily retention job: finished `bot_requests` and `bot_wakes` older than `retention_days` (org policy, default 90) are deleted, and routine runs are trimmed to their last 200 per routine. Messages are kept (they are the history). Indexes on the new tables as in §3.2. Test: the job removes only finished, old rows. |
| L10 | Over weeks saved sign-ins expire, and every agent using the site asks separately. | Sign-in requests for the same site and person are grouped into one Inbox item ("Sign in to Shopify again · 3 agents waiting"). Signing in once releases all of them. Test. |
| L11 | An agent hitting `daily_bot_messages` stops coordinating until the next day. | At 80% of the cap: shown on the bot in the Agents view, plus an Inbox item with "Raise the limit for today". Test. |

Add these to `CollabSettings` (§5.1): `outage_retry: bool = True`,
`max_escalations_per_hour: int = 5`, `budget_daily_cents: int | None = None`,
`budget_monthly_cents: int | None = None`, `max_queue_wait_minutes: int = 10`. Add
`retention_days` to `org_policies.collab`. Put L1, L2 and L3 in step 3–4 of §8 (they change the
same code), L4 in step 3, and the rest in step 5.

---

## 11. Out of scope
- Changing who may talk to whom beyond `project_agents_may_ask_main` (`domain/levels.py` stays as it is).
- The older department task lifecycle in `org/tasks.py`.
