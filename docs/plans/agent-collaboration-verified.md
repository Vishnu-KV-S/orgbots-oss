# Agent collaboration plan — verified against the code

The plan ([`agent-collaboration.md`](agent-collaboration.md)) was written against
`c96ca56`. This file records, for each problem ID, whether it is still true at the
branch point (`main` at `7cfbc65`), where it lives now, and how the fix had to adapt.
Paths are under `src/runtime/` unless they start with `ui/` or `mobile/`.

## Problems

| ID | Still true? | Current file:line | Note |
|---|---|---|---|
| A1 | partly | `org/bots.py:990-1012` (`record`), `persistence/repositories/bots.py:1087-1162` (`add_message`, `_conversation_for`), `runtime/bots.py:1019-1062` (`_start` → `set_working`), `graph.py:951-955` | The mechanism is as stated: a run's write without `conversation_id` goes to `working_conversation_id` *at write time*. But the superseded run checks `turn` at the top of every pass, so what leaks into the person's chat is the rest of the in-flight pass (activity, a card, the copy of a reply) plus "Switching to your newer instruction.", not the whole turn. Also happens on a routine test run and a group post. |
| A2 | yes | `runtime/bots.py:549-598` (`send`, `_steerable`), `runtime/wakes.py:96-102`, `graph.py:951-955`, `graph.py:3514` | A wake turn is never steerable; a person's message bumps the turn, the peer run ends "superseded" without `relay_reply`, and the wake was already finished as `started`. The asker was told "its answer will come to you later" and never hears back. |
| A3 | yes | `persistence/repositories/bots.py:1187-1202` (`inner_conversation`), `:1365-1389` (`recent_conversation`), `graph.py:1411-1415` | One `inner` per bot, every sender. The history limit is `MAX_HISTORY_MESSAGES = 24` (`domain/bots.py:63`), not 20. Lines are attributed per sender (`_speaker`), so it is mixing, not anonymity. Side finding: `person_messages_after` (`:1391`) is not scoped to a conversation, so a peer message can trigger a follow-up of a chat turn. |
| A4 | yes | `persistence/repositories/bots.py:1164-1185` (`new_conversation` COALESCE), `:1241` (`open_conversation`), `runtime/bots.py:595`, `graph.py:953` | As stated. |
| B1 | yes | `ui/features/bots/components/Conversation.tsx:107-115`, `mobile/lib/src/screens/chat.dart:206-228` | "Between agents · N messages" is the only entry point, and the view is read-only. |
| B2 | yes | `api/bots.py:235-278` (`_bot_view`) | Only `working`/`run_status`; nothing lists `bot_wakes` or says for whom a bot works. |
| B3 | partly | `ui/lib/api/bots.ts:1403-1463` | Web has no task board client, no roles/permissions UI and no per-agent model picker. It *does* have the admin model catalog (`ui/features/billing/ModelsPanel.tsx`). Mobile has all three (`project_tasks.dart`, `projects.dart:738`, `chat.dart:62`). |
| B4 | yes | `org/groups.py:376-399` | No API lists or cancels check-ins; only the bot itself (`cancel_check`) or Stop cancels one. |
| B5 | yes | — | No inbox endpoint or screen. Dropped deliveries live only in `bot_wakes.detail`. |
| C1 | yes | `graph.py:1769-1849` (`bots.notify` at :1829) | Only `delegation` is exempt; a peer reply pushes with url `/?bot=B`, which opens B's person chat where the reply is not. |
| C2 | yes | `org/groups.py:296-319` | `message_bot` sets `unread` on the recipient for a message the person's chat does not show. (`relay_reply` setting it on the asker is right: the answer lands in the chat that asked.) |
| C3 | yes (not for approval/sign-in cards, which `busy()` protects) | `persistence/repositories/bots.py:697-708` (`bump_turn`), `runtime/bots.py:970`, `org/bots.py:2274-2288` (`end_turn` default) | Cleared by every new turn and by any `end_turn` without `needs_attention=True`. |
| C4 | yes | `persistence/repositories/runs.py:173-209` (`reap_expired`), `worker/lease.py:163-216` | No hook after an abandon. |
| C5 | yes | `runtime/routines.py:175-194` | `started`/`refused` at start, never updated. |
| D1 | yes | `runtime/wakes.py:69-82`, `domain/groups.py:43` | Skipped with a reason on the row; nobody told. |
| D2 | partly | `api/bots.py:836-846`, `ui/features/bots/components/Conversation.tsx:66-74, 375-405` | True for approvals and `ask_user` (the web `ApprovalCard` decides only from the Dock, which a read-only view has none of). A sign-in card *can* be answered in the inner view (`CredentialCard` has its own form). The push url `&pending=` is ignored by the web app (`BotsScreen.tsx:194-224`). `bot_pending_actions` has no conversation column; its approval message does. |
| D3 | yes | `org/groups.py:290-320` | A hand-off is a payload flag and `bot_wakes.handoff`; no ownership record. |
| D4 | yes | `runtime/delegation.py:230-257` | Polls every 0.25 s for up to `delegation_child_timeout_seconds` (900); reads neither Stop nor the turn. |
| D5 | yes | `graph.py:1914-1946, 2264-2289, 2389-2400, 3583-3600`; `runtime/bots.py:600-645` | The helper ends with "I need the person's approval…", which the parent takes as the answer; `decide()` resumes it as an ordinary turn in its person's chat. |
| D6 | yes | `runtime/delegation.py:377-401`, `events/topics.py:32` | By design ("never resume"); no subscriber. |
| D7 | partly | `graph.py:1004, 1011-1092, 1659, 1710-1732` | `check_back` refused and no auto-continue for delegated turns, as stated. But at the step budget the parent *does* get "I ran out of steps before finishing. Progress so far: …". A schema failure returns no `reply` at all. |
| D8 | yes | `runtime/bots.py:932-945` | `post_group` expires every named bot's cards. |
| D9 | yes | `runtime/calendar.py:35, 83-90, 120-128` | Returns early, without even marking the occurrence. |
| E1 | partly | `graph.py:2786-2875` (`_board`), `org/groups.py:283`, `domain/groups.py:34` | As stated (about two review rounds from a person's turn). Also, the activity is recorded `ok: True` even when the notice was refused. |
| E2 | yes | `api/projects.py:343` (`_tell_owner`), `:390-436` | A PATCH tells nobody except a new owner, through `BotManager.send` (which supersedes unless steerable). |
| E3 | partly | `persistence/repositories/projects.py`, `org/bots.py:1793` (`delete_agent`) | `due_at` is only displayed. **Different:** bots are soft-deleted, so the owner is never set to NULL — the task keeps a deleted bot's id and shows as unassigned. |
| E4 | yes | `org/bots.py:2229-2237` | Cancel sends a `wake=False` notice into the inner conversation; nothing stops a working owner. |
| F1 | partly | `graph.py:1021-1092, 1652-1660, 1872-1880, 3662-3702, 794-893` | "Say continue" is the only way back, but running out of steps normally continues by itself (`continue_later`, 20 chunks); the step-budget message shows only when chunks run out or the turn is delegated. |
| L1 | yes | `docker/start.sh:206-208`, `runtime/delegation.py:230-257` | `WAITING_CHILD` exists but the parent keeps its lease and slot. |
| L2 | yes | `graph.py:3662-3702` (`_recover`) | 3 node attempts, then "Ask me to carry on". |
| L3 | mostly no | `persistence/repositories/runs.py:173-211`, `worker/lease.py:163-210` | A lapsed lease is already re-queued and resumed from its checkpoint; SIGTERM yields without counting. ABANDONED only after 3 expiries. So a restart does not fail every request; the plan's "re-queue once" applies only to the rare third expiry. |
| L4 | yes | `persistence/repositories/bots.py:1365`, `graph.py:1411-1415` | 24 messages, not 20. |
| L5, L6 | n/a | — | Design items for new code. |
| L7 | partly | `budget/service.py`, `org/bots.py:336`, `persistence/repositories/usage.py` | A monthly per-bot (actor) budget pool exists (`DEFAULT_ACTOR_LIMIT_CENTS`), plus a per-run cap. No per-project/per-main limit, no daily limit, no 80% warning. |
| L8 | no as stated | `runtime/bots.py:521-598` | Today a person's message *supersedes* (A2), so nothing waits. Once A2 queues the person's message, the wait is real, so the fix is still needed. **New finding:** a continuation chunk's input is only `{bot_id, turn, chunk, carried}`, so chunk 2+ of a peer turn loses `hops`, `wake_id` and group context and looks steerable. |
| L9 | partly | `runtime/routines.py:149, 197` | Routine runs are already trimmed (20 per routine). Messages, wakes are not. |
| L10 | yes | `persistence/repositories/vault.py:286-376` | One card per bot per site. The browser profile is shared per team/project, so one sign-in often serves all. |
| L11 | yes | `persistence/repositories/groups.py:440` (`sent_today`) | Rolling 24 h count of `bot_wakes.from_bot_id`, which also counts relayed replies and woken task notices. |

## Deviations from the plan, and why

| Plan | Done instead | Why |
|---|---|---|
| Migration `079_agent_collaboration` | `083_agent_collaboration` | `alembic heads` was `081_push_promotions`; after `main` gained `082_push_level` it became 083. |
| Pass `conversation_id` into every `record/say/add_message` (§4.1) | A new table `bot_run_links(run_id → bot, conversation, request)` written when a run starts; `add_message(run_id=…)` resolves the run's conversation from it. `record()` also takes an explicit `conversation_id`. | Writes come from many places that only know `run_id` (`park`, `request_credentials`, `continue_later`, signin, live, look…). Resolving in the one repository method every write passes through pins *all* of them, including ones added later, without threading a parameter through ~40 call sites and every graph test fake. Same table serves C4 (find an abandoned run's bot and conversation) and F1 (resume). |
| `inner` kept as a field in `/conversations` "set to the newest peer thread" | Done as written. | — |
| E3 "owner becomes NULL" | TaskWatcher treats an owner whose bot is soft-deleted as no owner. | Bots are soft-deleted. |
| L3 "abandoned after deploy fails every request" | An ABANDONED run (only after 3 lease expiries) re-queues its request once (`attempts`), then fails it. | The reaper already re-queues lapsed leases; ABANDONED is the rare case. |
| L1 "parent gives up its slot (WAITING_CHILD with no lease)" | **Not done.** Mitigated: a person's waiting message is claimed first (wake priority), a parent stops waiting on Stop or a newer turn, the wait is the scope's `helper_timeout_minutes`, and a helper's long task continues in its own runs (the parent is told it will hear later). | The executor's lease/fence protocol is load-bearing (ARCHITECTURE invariants); releasing the slot mid-node needs the parent suspended and resumed from a checkpoint at the tool call — a new run lifecycle, larger than this plan. |
| D4 "detach: the child keeps running" | The parent stops waiting and the child is **cancelled**, as on a timeout. A helper that *continues* (chunks) or *parks* delivers its answer later anyway (D5/D6). | A finished parent cancels its subtree (T58); a detached child would be cancelled the moment the parent's turn ended. |
| D6 "`late_child` event subscriber" | Late answers are delivered from the request (`RequestService.run_ended` → `_deliver`) when a run that nobody waits on answers a `helper`/`message` request. | Same outcome without a second consumer of the outbox stream; covers parked-then-approved helpers and continued chunks, which never emit `late_child`. |
| `/v1/admin/policy` gains `collab` | `GET /v1/admin/policy` returns `collab`; it is changed at `PUT /v1/admin/collab`. | Keeps `Policy`/`PolicyBody` (used by the gateway) unchanged. |
| §4.4 `inner_needs_person='ask_me'` | A question goes to the person's chat and the request waits; the person's answer in that chat carries the request on and its reply is delivered to the asker. | — |
| L2 "one Inbox item per outage cause, grouped across bots" | Retries at 5 min / 15 min / 1 h / 3 h are done; after them each bot's stopped turn is its own Inbox item (not grouped by cause). | No cause is recorded beyond "something I depend on is not answering"; grouping needs one. |
| L7 budget | Daily and monthly budgets per project / main agent, 80% Inbox item, 100% holds agent-started turns. No push at 80%. | — |
| L9 routine runs trimmed to 200 | Not changed: routines already keep 20. | Already stricter on `main`. |
| Web proxy | `ui/app/rt/[...path]/route.ts` forwards `/v1/inbox` and `/v1/requests`. | Found by using the app: the proxy allowlists routes. |
| Phone | The Flutter app (`mobile/lib`) and the native iOS app (`mobile/ios-native`) both got the screens. | The owner uses the native iOS app. The iOS code is not compiled here (no Xcode on this machine). |
| Migration number | `083_agent_collaboration` | `main` gained `082_push_level` during the work. |
