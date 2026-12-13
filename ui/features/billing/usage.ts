import { request } from "@/lib/api/client";

/**
 * `/v1/usage` — tokens and spend, per bot, per day, per model (`runtime/api/usage.py`).
 * An admin reads the whole organization; anyone else, the bots they can see.
 */
const BASE = "/rt/v1/usage";

export interface UsageTotals {
  calls: number;
  /** Input the provider read fresh (not from its cache). */
  input_tokens: number;
  output_tokens: number;
  cache_read_tokens: number;
  cache_write_tokens: number;
  total_tokens: number;
  cost_cents: number;
  /** Share of prompt tokens served from the provider's cache, 0..1. */
  cache_hit_rate: number;
}

export interface UsageDay extends UsageTotals {
  day: string;
}

export interface UsageModel extends UsageTotals {
  provider: string;
  model: string;
}

export interface UsageBot extends UsageTotals {
  bot_id: string;
  name: string;
  label: string | null;
  avatar: string | null;
  level: string;
}

export interface UsageSummary {
  days: number;
  since: string | null;
  scope: "organization" | "mine";
  totals: UsageTotals;
  bots: UsageBot[];
  other: (UsageTotals & { actor: string })[];
  daily: UsageDay[];
  models: UsageModel[];
}

export interface BotUsage {
  bot_id: string;
  name: string;
  days: number;
  totals: UsageTotals;
  daily: UsageDay[];
  models: UsageModel[];
  activities: (UsageTotals & { call_site: string; work_class: string })[];
}

export const getUsage = (days: number, signal?: AbortSignal) =>
  request<UsageSummary>(`${BASE}?days=${days}`, { signal });

export const getBotUsage = (botId: string, days: number, signal?: AbortSignal) =>
  request<BotUsage>(`${BASE}/bots/${encodeURIComponent(botId)}?days=${days}`, { signal });

/** 1234 → "1.2K", 3_400_000 → "3.4M". */
export function tokens(n: number): string {
  if (n < 1_000) return String(n);
  if (n < 1_000_000) return `${trim(n / 1_000)}K`;
  if (n < 1_000_000_000) return `${trim(n / 1_000_000)}M`;
  return `${trim(n / 1_000_000_000)}B`;
}

function trim(x: number): string {
  return x >= 100 ? x.toFixed(0) : x.toFixed(1).replace(/\.0$/, "");
}

const ACTIVITIES: Record<string, string> = {
  "bot_agent.step": "Working (each step)",
  "bot_agent.review": "Reviewing its own actions",
  "bot_agent.look": "Looking at images",
  "bot_agent.look_file": "Looking at files",
  "bot_agent.glance": "Reading the screen",
  "bot_agent.point": "Pointing on screen",
  "bot_agent.web_search": "Web search",
  "bot_agent.memory_review": "Tidying memory",
  "bot_agent.habits": "Learning habits",
  "summarize.session": "Summarizing chats",
  "memory.extract": "Remembering",
  "memory.promotion.review": "Reviewing memories",
  "memory.mem0.fusion": "Merging memories",
  "api.projects.draft": "Drafting a project",
  "api.drafts.agent": "Drafting an agent",
  embedding: "Embeddings",
};

export function activityLabel(callSite: string): string {
  if (ACTIVITIES[callSite]) return ACTIVITIES[callSite];
  if (callSite.startsWith("memory.")) return "Memory";
  return callSite;
}
