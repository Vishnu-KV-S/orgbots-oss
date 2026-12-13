# Token usage and token efficiency

## Seeing it

Every model call goes through `ModelGateway`, and every call writes one row to
`usage_ledger`: uncached input, output, **cache reads**, **cache writes** (both new in
migration 079), cost, model, the call site, and the **actor** (also new). A bot is an
actor, so this attributes every call to a bot.

| Where | What |
|---|---|
| `GET /v1/usage?days=N` | Totals, one row per bot (every bot, used or not), one per day, one per model. `days=0` is all time. |
| `GET /v1/usage/bots/{id}?days=N` | One bot: totals, per day, per model, and per activity (the call site: working steps, reviews, memory, vision…). |
| Web: Settings → **Usage** | Tiles, a per-day chart, agents (click one for its breakdown), other work, models. |
| iOS: Settings → **Usage** | The same, with an agent's page one tap in. |

An admin sees the whole organization, plus the calls no current bot made (deleted bots,
department actors, background jobs) under "Other work". Anyone else sees only the bots
they can see, and totals summed over just those.

`cache_hit_rate` is cache reads ÷ all prompt tokens. It shows how well the prompt
layout below is working, and a drop in it means something started changing the stable
prefix on every call.

Costs are estimates from the catalog's per-model prices. On the Messages protocol, cache
reads are now priced at 0.1× input and cache writes at 1.25×. Before 079 both were left
out, so cached calls were under-counted. On the OpenAI-style protocol, cache hits are
recorded but still priced as full input (vendors discount them anywhere from 50% to
90%), so the ledger errs high, as it always did.

Because a call's cost can now include cache writes, the budget hold taken before each
call (`_estimate_cents`) prices the prompt at 1.25× input, the worst case. Otherwise
reconcile could charge more than was held and hit the pool's CHECK (I8) after the call
had already been made. The extra is returned at reconcile.

## What changed to spend fewer tokens (same prompts, same behaviour)

The bot's step prompt is the hot path: one call per step, and a task can take dozens
of steps.

**The system prompt's cache breakpoint sat after its per-step tail.** The drive listing
("changed 2 minutes ago") and the memory recalled for *this* step sit at the end of the
system prompt, and the whole prompt carried one `cache_control` marker. So on an
endpoint that caches, every step paid a 1.25× cache *write* for the whole system prompt
and read nothing back. The bot now marks where the stable part ends
(`ModelRequest.system_cache_at`), and the provider caches only that part and sends the
tail after it uncached.

That is an offset into the same string. The text the model receives is byte-for-byte
what it was (`tests/test_token_usage.py` checks this), and endpoints without caching
get the same plain string as before.

In the original order the conversation gets no breakpoint of its own. A cache entry
covers everything before it, and the system tail comes before the conversation and
changes nearly every step, so a breakpoint there would be a 1.25× write with few reads.
The switches below change that.

This breakpoint only takes effect on endpoints declared with `prompt_caching`
(Anthropic). DeepSeek, the default, is declared without it: it caches matching prefixes
automatically on its own side, with no markers. Where its responses report cache hits,
they are now recorded, so its hit rate shows on the usage page too.

## The token-saving switches (platform admin panel)

Platform admins control two switches on the platform panel's **Token savings** page
(`/platform`, `GET/PUT /v1/platform/token-savings`). They apply to every organization
and are kept in `platform_settings`. Both are **on** unless turned off. Each change is
recorded in the platform's audit trail, and bots pick it up within 15 seconds.
Organizations' own admins and members don't see these switches.

- **Steady times.** The drive's files and routines' next runs show as clock times
  ("changed at 2026-12-11 14:05 UTC", "next at 18:00 UTC") instead of "2m ago" and
  "next in 3h", which change from minute to minute. The current time is given in the
  part that changes every step anyway.
- **Cache-friendly order.** A bot's memory and recent files come after the conversation,
  under a label saying the conversation wins where it is newer. The rules and the
  conversation then repeat on every step of a task. DeepSeek serves that repeated start
  from its cache automatically; on Anthropic, a breakpoint after the conversation does
  the same.

With both off, a bot's prompt is exactly what it was before
(`tests/test_token_usage.py`). The Usage page's "Cached" figure shows the effect.

## Further options, not taken because they change behaviour

Ranked by likely saving. Each needs a measurement before and after, and the usage page
above is that measurement.

- **Batch the background work.** Memory extraction, promotion review and session
  summaries are not latency-sensitive. Providers' batch APIs bill about 50% less.
  Results would arrive minutes later instead of seconds.
- **Lower effort on overhead classes.** `EFFORT_BY_WORK_CLASS` already runs
  summarisation at `low` and evaluation and coordination at `medium`. Check
  `bot_agent.review` on the per-activity breakdown before lowering anything further.
- **Trim the page listing.** `PAGE_CHARS = 16_000` is the largest per-step part that
  can't be cached. Bots that work in the browser show up as "Working (each step)" with
  high input tokens.
- **History windowing / summarisation (LangGraph `trim_messages`-style).** This is
  already in place: `MAX_HISTORY_MESSAGES`, `LOG_KEEP`, session summaries and the M2
  fixed template bound every prompt part. No change is needed.
