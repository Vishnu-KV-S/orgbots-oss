# Parity with OpenMausBot and Rakazo

Work list from comparing orgbots with two Apache-2.0 projects:
[OpenMausBot](https://github.com/milind-soni/OpenMausBot) for how bots talk to each other
and decide, and [Rakazo](https://github.com/elie222/rakazo) for the computer and the
mobile app. Both are TypeScript, so each item is a port into our Python, Next.js and
Flutter, not a copy. Anything ported carries a "Derived from …, Apache-2.0, modified"
header and an entry in a root `NOTICE`. OpenMausBot's `enterprise/` folder is not open
source and is never used.

Done items are marked ✅.

## 1. Sign-in for a deployed server
- ✅ Google and GitHub sign-in (web, phone app via system browser + handoff), `RUNTIME_OAUTH_JOIN`. Migration 060.

## 2. Bots talking to each other, and deciding

Ours is ahead on single-bot reasoning: a structured `BotStep`, tiers chosen from
evidence, loop detection, checkpoints and fenced effects. We are behind on coordination
between bots. In order:

1. **G1, bug: a delegate's question is relayed as its answer.** At `graph.py` ~1496-1551, a `message_bot` turn that ends in `ask_user`/`check_back` calls `relay_reply`.
   - Instead, tell the sender "X is waiting on its person".
   - Keep a `pending_reply_wake_id` and relay the real answer later.
2. **G2, security: a turn woken by another bot runs with the person's authority.** It uses "always allow" rules, and Auto Review judges the other bot's text.
   - Treat peer turns like drafts-only (ask rules only).
   - Carry `origin_message_id` on wakes so review judges the person's own words.
   - Wrap peer text as data.
3. **G4: a message that names nobody goes to the lead.**
   - Route it to the bot with a pending question, then the thread's root author, then the bot last named, then the lead.
   - Show question cards in groups.
4. **G5: weak loop guards.**
   - Ignore @mentions in code and quotes.
   - Skip bots that already answered in the chain, and refuse A→B→C→A rings.
   - Refuse duplicate wakes within 60 s.
   - After 2 bot-only rounds, ask the person.
5. **G3: results never come back to the bot that asked in a group.** Add `await_teammates`: once every named teammate has answered, wake the author once to post one combined answer.
6. **G6: `@everyone` makes every bot answer, possibly in parallel.**
   - Add a `pass` action for broadcast turns.
   - Run recipients one after another so each sees earlier replies.
7. **G7: an "Auto" responder.** A quick-tier classifier picks who answers.
   - Within 1.5 s and at confidence ≥ 0.7, otherwise the lead.
   - Stamp the choice on the reply.
8. **G8: `ask_bot` blocks and runs one helper at a time.** Make it asynchronous (up to 4 at once); results come back as a wake.
9. Later: a group task board (G9), and a `decide` tool (G10).

## 3. The computer (Rakazo's)

1. **Image:** Rakazo's `infra/sandboxes/computer` (Xvfb, fluxbox, noVNC, `control.py`, `xcapture.c`, agent-browser, `page_secrets.py`). Keep Google Chrome.
2. **One display and one Chrome per bot** (`desktop-runtime.ts`, `screens.ts`), instead of one shared desktop.
3. **Pixel tools:** `desktop.observe` and `desktop.act` (up to 24 actions), `launch_app`, and a vision tier for text-only models.
4. **Element-reference page tools** (agent-browser) as a second backend, behind a flag.
5. **Streaming:** per-screen noVNC behind a sealed, revocable link through our proxy. Stop publishing the unauthenticated :6080.
6. **Take control:** 409 while a run is live, plus a `request_takeover` checkpoint (Needs you / I'm done / Skip).
7. **Live terminal (PTY):** while holding control, run in our shell container.
8. **Provider interface:** compose, docker (with limits) and fake first, then e2b and daytona. Plus a token-guarded supervisor.
9. **Team and private computers.**
10. **Idle sleep and home checkpoints.**
11. **Restricted outbound network.**

Keep from ours:
- the gateway as the only path to the computer;
- the bubblewrap shell container;
- per-member sign-in isolation;
- teach-by-demonstration;
- the network allowlist;
- screen-on-demand.

## 4. The mobile app (Rakazo's features, in our Flutter app)

The server already supports most of these:

1. Streaming replies (`/bots/{id}/draft` SSE).
2. Native push: needs a server sender for APNs/FCM and token endpoints.
3. Full Markdown: tables, code blocks with copy.
4. Group chats.
5. Any file as an attachment, plus media viewers.
6. Routines.
7. Voice: dictation and calls.
8. Bot profile and settings.
9. Files and pages.
10. Reply/quote, search, history paging.
11. Offline cache and outbox.
12. Memory, rules, vault, skills and integrations screens.
13. Tablet split view.
14. Multiple servers.
15. Share extension and deep links.
16. Computer key bar and reset.
17. Members.

Skipped: Rakazo's paid-service features (billing, wallet, spaces, phone calls, bot email).
