# Agent collaboration — follow-up plan for what is not done yet

Follows [`agent-collaboration.md`](agent-collaboration.md) and
[`agent-collaboration-verified.md`](agent-collaboration-verified.md). Every claim below
was checked against branch `claude/tender-fermi-kr11kz` (file:line are leads, as before).

Nine items, in the order to build them: the small, independent ones first, so they ship
even if the L1 work takes longer. Each has what is wrong, what the code already has, the
fix, and the tests that would fail without it.

| # | Item | Size | Touches |
|---|---|---|---|
| 1 | `project_agents_may_ask_main` | S | domain, org, tests |
| 2 | Task activity from the owner's own work | S | org, graph, tests |
| 3 | Deep links: `/?inbox=<item>` and pushes that open the right place | M | backend, web, iOS, Flutter |
| 4 | Budget push at 80% | S | task watcher, tests |
| 5 | Outages grouped by cause in the Inbox (L2) | M | graph, inbox, tests |
| 6 | "Asked Writer · 1m 12s ›" on the web | M | web only |
| 7 | Agents section in the web sidebar | S | web only |
| 8 | **L1: a waiting parent gives its worker back** | L | worker, runs, delegation, graph |
| 9 | D4 — follows from 8, no work of its own | — | — |

---

## 1. `project_agents_may_ask_main` does nothing

**Now.** `domain/levels.py:47` `may_message(src, dst)` is pure and knows no settings:
`if there == MAIN: return False` for every project agent. It is called from
`org/groups.py:299` (`message_bot`, who may be messaged) and `:419` (`peers`, who is
listed in the prompt). `may_read`/`may_write_drive` build on it.

**Fix.** Keep the rule pure; pass the exception in.
- `may_message(src, dst, *, project_may_ask_main: bool = False)`: when `here == PROJECT`
  and `there == MAIN` and the flag is on, allow it **only for the main agent of the
  project's owner** (`dst.owner_member_id == src.owner_member_id` — never another person's
  main agent). `may_read` and `may_write_drive` keep calling it **without** the flag:
  messaging up is not reading up.
- `GroupService.message_bot` and `peers` resolve the *sender's* settings once
  (`settings_for(uow, sender)`, already used two lines below for limits) and pass
  `project_may_ask_main=…`. `why_not` says "this project lets its agents ask the main
  agent" in the off case, so the agent learns it is a setting, not a wall.
- The agent's prompt: `peers` decides who is listed, so the main agent appears among a
  project agent's contacts only when the setting is on — no prompt edit needed.

**Tests.** Off: a project agent's `message_bot("Chief")` is refused and Chief is not in
`peers`. On: it is delivered, opens a `message` request, and Chief appears in `peers`.
On, but Chief belongs to another member: still refused. `may_read` stays False either way.

## 2. A task an agent is quietly working on is nudged as stale

**Now.** `last_activity_at` moves only on `ProjectRepository.update_task` (any edit) and
`touch_task` — which exists (`persistence/repositories/projects.py`) and nothing calls.
The task watcher's stale rule reads it (`runtime/task_watch.py` `_late`). An owner doing
hours of browser work on task #3 without editing it gets "Reminder… stale".

**Fix — two signals, both cheap and certain:**
1. **A run working on a request that names a task** (`bot_requests.task_id`: task
   notices, hand-offs from `_board`): touch it when the run starts (`RequestService.started`)
   and when it ends (`run_ended`). Exact; no guessing.
2. **The owner's own turns:** at the end of a turn (`BotService.run_ended`, which already
   runs for every turn), touch the owner's open `doing`/`review` tasks whose `#number` or
   title appears in what the turn did — its step log, notes and reply, which `_settle`
   already has in `state`. One regex over a few KB, once per turn, scoped to the bot's own
   project's open tasks; no model call.

Not per step: a step-level write would put a task update on every browser click.

**Tests.** A request turn on task #3 moves its `last_activity_at`; an owner turn whose log
says "… #3 …" moves #3 and not #4; a turn mentioning nothing moves nothing; the watcher
does not nudge a touched task.

## 3. Pushes and links that open the right place

**Now — three gaps, one of them a real bug:**
- No `/?inbox=<item>`: the web reads `?inbox` (`BotsScreen.tsx:214`) but not an item.
- The task watcher's pushes use `/?project=<id>` (`task_watch.py:216, 295`). **The iOS app
  only reads `bot` and `pending` from a push's url** (`Core/Push.swift:200, 237`,
  `PushActions.swift:44`) — so on the phone, tapping an overdue or digest push opens
  nothing in particular. The Flutter app the same.
- The routine-failed push opens the bot, not the stopped message.

**Fix.**
- **One link format**, built by one helper (`org/attention.py`: `link(item_id=…, bot=…,
  project=…, conversation=…)`) so no caller writes a url by hand: `/?inbox=<item_id>` for
  anything that is an Inbox item (approval, question, stopped turn, dropped request,
  budget, overdue), `/?bot=<id>&conversation=<id>` for a reply in a chat.
- The **Inbox item id is already stable** (`approval:<id>`, `request:<id>`, `task:<id>`…),
  so the link can be built when the push is written.
- **Web:** `?inbox=<id>` opens the Inbox, scrolls to that row and outlines it; if it is
  gone (dealt with elsewhere) a quiet line says so. `?project=` already works.
- **iOS:** a `PushLink` enum parsed in one place (`Core/Push.swift`) — `.bot(id, pending?,
  conversation?)`, `.inbox(item)`, `.project(id)` — and `Session.openLink` routes it:
  Inbox item → `InboxView` scrolled to it; project → `ProjectView`. The in-app banner
  (`Design/Banner.swift`) uses the same router. The Live Activity buttons keep working off
  `pending`.
- **Flutter:** the same three cases in `push.dart`.

**Tests.** Backend: each push kind carries the expected link (approval, overdue, digest,
budget, dropped). Web: none in this repo for routing — check by hand. iOS/Flutter: a link
parser unit test with the three shapes.

## 4. No phone push at 80% of a budget

**Now.** `org/collab.py` `Spend.warn` drives an Inbox item (`org/inbox_items.py`), and
`busy()` holds agent turns at 100%. Nothing pushes.

**Fix.** In the task watcher's tick (it already walks every project; add main agents):
when a scope is at ≥80%, push once per scope per period — idempotent by
`uuid5(scope, f"budget80:{day or month}")`, the same pattern as the digest — through
`may_push(…, "budget")` so quiet hours and the digest apply. A second, louder one at
100% ("Agents in Spring stopped starting work: budget used").

**Tests.** 79% → no push; 81% → one push; another tick → still one; 100% → the second;
quiet hours → none, Inbox item still there.

## 5. One Inbox item per outage, not one per agent (L2)

**Now.** `_recover` (`graphs/bot_agent/graph.py`) retries 4 times, then writes a stopped
message per bot with `resume.kind = "outage"`. The errors do carry a cause:
`ProviderUnavailable(f"{self.name} {status}: …")` (`gateway/providers/anthropic_provider.py`),
`ToolTimeout`, `NodeTimeoutError`.

**Fix.**
- Record the cause on the message: `resume.cause` = a short key —
  `model:<provider>` for `ProviderUnavailable`, `tool:<tool>` for a `ToolTimeout`, `step`
  for a node timeout. Add `provider: str` to `ProviderUnavailable` (constructor keyword,
  default "") rather than parsing the text.
- `inbox_items.items_for` folds stopped messages with `resume.kind == "outage"` by
  `cause`: one item "DeepSeek wasn't answering · 7 agents stopped", with **Retry all**
  (`act` id `outage:<cause>` → `BotManager.resume` for each message) and the agents' faces.
- While an outage is being retried by itself (attempts left), no Inbox item at all —
  already true.

**Tests.** Three bots stop on the same provider → one item listing three; one stops on a
tool → its own item; Retry all resumes all three in their own conversations.

## 6. "Asked Writer · 1m 12s ›" on the web

**Now.** Both phone apps already group a bot's turns with other agents into one quiet line
(`mobile/ios-native/Orgbots/Features/Chat/TalksView.swift`, Flutter `talk_view.dart`): an
`ask_bot` activity opens a talk, its `ask_bot_answer` closes it; several back to back
become "Worked with Researcher and Writer". The web's `group()`
(`ui/features/bots/components/MessageList.tsx:47`) only makes `work` blocks, so these
steps show inside the work block as plain activity.

**Fix — a port, not a redesign:**
- `group()` gains a `talks` item kind, built by the same rules as `Core/Conversation.swift`
  `Item.group` (`talks` case): open on `ask_bot`, close on the matching `ask_bot_answer`
  (by helper name/id), merge consecutive ones. Also `message_bot` with its request: "Sent
  Writer a message · answered" (the reply arrives as a `from_bot_name` user message).
- A `TalksLine` component: overlapping faces, the line, the duration from ask to answer,
  shimmering while open. Click → the pair thread already built for Agents at work
  (`PairThread` in `CollabViews.tsx`) in a popover; several → a short list first.

**Check.** By hand, against the phone's rendering of the same conversation.

## 7. Agents section in the web sidebar

**Now.** The sidebar has the Inbox and "Agents at work" entries; no list of live pairs.

**Fix.** The sidebar polls `listRequests` (already a client) every few seconds; groups
**open** requests by pair (`from_bot_id`, `to_bot_id`); under the chats, a collapsed
"Agents" section with one row per pair — both faces, "Chief ↔ Writer · working…",
"· waiting for you" in amber — capped at 5 with "All agents at work". A row opens Agents
at work with that pair's request expanded (`?agents=<request_id>`). Hidden when there are
none, so a person with one bot never sees it.

**Check.** By hand; the data path is the tested `/v1/requests`.

## 8. L1 — a parent waiting on a helper gives its worker back

### What the code already has (the fix is mostly assembly)

- **Resuming from a checkpoint already works.** `worker/executor.py:14-27`: a run with a
  checkpoint is invoked with no input and LangGraph carries on from where it stopped;
  shutdown uses `RunControl.request_drain` → `GraphDrained` → `RunRepository.yield_run`
  (`persistence/repositories/runs.py:211`), which puts the run back as QUEUED without
  counting a lease expiry.
- **Spawning a child is idempotent.** `runtime/delegation.py` derives the child's key from
  (parent run, node, checkpoint namespace, ordinal, target); a replayed node finds the
  same child instead of making a second (T67).
- **The child's end is already a hook.** `executor.py:484` calls
  `DelegationService.attach_child_result` inside the child's terminal transaction, for
  every child, whether anyone waits.
- **Budget holds are per model call**, not per run (`budget/service.py` `reserve`), so a
  paused run holds no money.

### What stands in the way

1. **Replaying a node re-asks the model.** Model calls are not cached on replay. Today
   `ask_bot` runs *inside* `_pass`, after the model's decision in the same node — so
   resuming that node would pay for, and possibly change, the decision.
2. **`WAITING_CHILD` means "still leased"** (`domain/enums.py:36`): `claim`, `claimable`,
   `heartbeat` and `reap_expired` all treat it as a live, leased run. A run that let go of
   its lease must not look like that, or the next poll would claim it straight back.
3. **Nothing wakes a parent** when its child finishes; the parent polls.

### The design

**A new run status, `SUSPENDED`**: non-terminal, no lease, no worker, not claimable. It
is in `LIVE_RUN_STATUSES` (the bot still shows as working, `busy()` still holds wakes) but
in none of the claim/heartbeat/reap SQL. Migration: the status check constraint and the
partial indexes (`002_runs.py:65`, `035_delegation.py:68`) gain it. A `suspended_until`
column (the helper's deadline) so a sweeper can wake it.

**Split the decision from the wait.** In `graphs/bot_agent`:
- `_pass`, on `ask_bot`, does **not** delegate. It records the ask (activity line, helper
  request — as now) and returns `{"pending_delegation": {helper, task, request_id}}`.
  The node ends; **the checkpoint now holds the model's decision**.
- A new node, `delegate`, after `step` when `pending_delegation` is set. It calls
  `node.delegate(…, suspend=True)`:
  - spawns the child (idempotent),
  - if the child is terminal → collects the answer, clears `pending_delegation`, routes
    back to `step` with the answer in `answers` (as today);
  - if not → raises `SuspendForChild(child_run_id, deadline)`.
- **The executor** catches `SuspendForChild` like `GraphDrained`: one fence-guarded
  statement, `RunRepository.suspend(run_id, worker_id, fence, until)` → `SUSPENDED`,
  `worker_id = NULL`, `lease_until = NULL`, `suspended_until = deadline`. The heartbeater
  stops. **The worker is free.**

**Waking the parent** — three ways, all through one statement
`RunRepository.wake(run_id, reason)` (`SUSPENDED → QUEUED`, conditional, plus the outbox
`run.queued` announcement, same as the reaper's requeue):
1. **The child ends:** `attach_child_result`, already in the child's terminal
   transaction, calls `wake(parent)` when the parent is `SUSPENDED`.
2. **The deadline passes:** the `GovernanceSweeper` (already ticking in
   `worker/main.py`) wakes `SUSPENDED` runs past `suspended_until`. The resumed `delegate`
   node sees the deadline passed and does what `_abandon_child` does today: cancel the
   child, return "the helper took too long".
3. **The person:** Stop, or a newer message (`bump_turn`) on a bot whose `last_run_id` is
   `SUSPENDED` wakes it; the resumed node sees `turn_moved` and cancels the child, as the
   poll does today (D4).

**On resume** the `delegate` node re-runs from its start — exactly the replay case the
idempotent spawn exists for — finds the child terminal, collects, and goes on. No model
call is repeated, because the decision is in the checkpoint before this node.

**Claim order (the other half of L1).** `claimable` already orders by `priority DESC,
created_at`. Set the priorities so the order the plan asks for holds: a person's message
(`BOT_TURN_PRIORITY`) > a resumed parent (new `RESUME_PRIORITY`, just below) > agent
requests and wakes (`ROUTINE_PRIORITY`) > routines and check-ins (lower). A woken parent
must not wait behind a queue of check-ins.

**Scope it.** `suspend=True` only from `bot_agent`'s `delegate` node. The department
`delegator` graph (`graphs/delegator/graph.py:120, 158`) keeps polling: its loops spawn
several children in one node, and moving them is a separate change with its own tests.

### Risks, and what to check first

- **Status sets are spread out.** Grep every `IN ('QUEUED', 'RUNNING', 'WAITING_CHILD')`,
  `LIVE_RUN_STATUSES`, `is_terminal`, the observe API and the UI's run-status chips;
  each needs a decision for `SUSPENDED`. Write that list before any code.
- **The cascade (T58).** A `SUSPENDED` parent is not terminal, so it does not cancel its
  child — right. Cancelling a suspended parent (kill switch, Stop on a department) must
  still cascade: the cancel path has to include `SUSPENDED`.
- **The reaper** must never touch `SUSPENDED` (no lease to expire).
- **`RunControl`/checkpoint**: confirm with LangGraph 1.2.13 that an exception raised
  inside a node after the previous node's checkpoint leaves that checkpoint as the resume
  point (it does for `GraphDrained` at a boundary; an exception *inside* a node needs a
  test). If not, raise it at the node boundary instead: the `delegate` node returns
  `{"suspend": …}` and a conditional edge to END with the executor reading the state.
- **Chaos.** A worker killed between `suspend` and commit; a child finishing in the same
  instant the parent suspends (the child's `wake` must see `SUSPENDED` or the parent must
  re-check the child before letting go — do the second: suspend conditionally on "child
  still not terminal" in one statement).

### Tests (the plan's own, made concrete)

- **The L1 test:** `worker_slots = 4`, six parents each `ask_bot` a helper whose turn
  takes a few seconds; all six finish, and at no point are four workers busy with
  suspended parents (count `RUNNING` vs `SUSPENDED` while it runs).
- A parent suspends, its child succeeds → the parent wakes and its answer contains the
  child's; **the model was called once for the decision** (a counting fake model).
- The child fails → the parent wakes with "(no answer — …)".
- The deadline passes → the sweeper wakes the parent; the child is cancelled.
- Stop / a newer message while suspended → the parent wakes, cancels the child, ends.
- A worker dies right after suspending → nothing is lost: the run is `SUSPENDED` with no
  lease and wakes normally.
- The child finishes before the parent manages to suspend → the parent never suspends.
- `test_m5_*` and `test_bot*` unchanged.

## 9. D4 — the helper is cancelled when the parent stops waiting

Built that way on purpose, and correct: a finished parent cancels its subtree (T58), so a
helper left running would be cancelled the moment the parent's turn ended. With L1 done
there is nothing left to fix: a parent no longer "stops waiting" by ending its turn — it
suspends, and is woken. What remains is a choice for the person, not a bug: on **Stop**
the helper is cancelled (Stop means stop); on a **newer message** the parent could
instead wake, tell the model "your helper is still on it" and carry on later. Decide that
when L1 lands; it is one branch in the `delegate` node.

---

## Order of work

1. Items 1, 2, 4 — one commit each, backend only, with their tests.
2. Item 5 — backend, then the Inbox rows on web and iOS.
3. Item 3 — backend link helper, then web, iOS, Flutter routing.
4. Items 6 and 7 — web.
5. Item 8 — its own branch: first the status audit (written, reviewed), then the migration
   and repository statements with tests, then the executor, then the graph split, then
   the chaos tests. Behind a setting (`bot_suspend_for_helpers`, default on in dev, off
   in production until it has run for a while).
6. Item 9 — the one decision, once 8 is in.

Until 8 ships: `RUNTIME_WORKER_SLOTS` of 8–16 (default 4 in `docker/start.sh`) makes the
freeze far less likely.
