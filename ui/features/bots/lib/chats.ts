import type { Bot, Group } from "@/lib/api/bots";
import type { AgentRequest, InboxItem } from "@/lib/api/collab";

/**
 * The chat list and the Agents page read the same few facts the same way: which
 * line a chat shows, which chats come first, and how long something has been going.
 * Kept here so the two never disagree.
 */

/** How long since `iso`, short: "now", "2m", "1h 5m". */
export function since(iso: string, now = Date.now()): string {
  const s = Math.max(0, (now - Date.parse(iso)) / 1000);
  if (s < 60) return "now";
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m`;
  const h = Math.floor(m / 60);
  return m % 60 ? `${h}h ${m % 60}m` : `${h}h`;
}

/** How long since `iso`, to the second, for something running now: "12s", "1m 12s". */
export function clock(iso: string, now = Date.now()): string {
  const s = Math.max(0, Math.floor((now - Date.parse(iso)) / 1000));
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m ${s % 60}s`;
  return `${Math.floor(m / 60)}h ${m % 60}m`;
}

function oneLine(text: string): string {
  return text.replace(/\*\*|`/g, "").replace(/\s+/g, " ").trim();
}

/** Inbox kinds that are a chat waiting on its person (the rest are the Agents page's). */
const ASKS_PERSON = new Set<InboxItem["kind"]>(["approval", "sign_in", "question", "stopped"]);

/** An Inbox item that waits on the person: what "Needs you" counts. */
export const asksPerson = (i: InboxItem) => ASKS_PERSON.has(i.kind);

/** What waits on the person in one agent's chat, from the Inbox. */
export function waitingIn(bot: Bot, items: InboxItem[]): InboxItem[] {
  return items.filter((i) => i.bot_id === bot.id && ASKS_PERSON.has(i.kind));
}

export type LineTone = "ask" | "live" | "wait" | "stopped" | "plain";

export interface ChatLine {
  text: string;
  tone: LineTone;
  /** The stopped turn, when the line offers to resume it. */
  stopped?: InboxItem;
}

/**
 * The one line under a chat's name, the first that applies: it needs your OK, it asked
 * you something, it is working for another agent, your message waits behind that, it
 * stopped — or else its last message.
 */
export function chatLine(bot: Bot, items: InboxItem[], requests: AgentRequest[], now = Date.now()): ChatLine {
  const mine = waitingIn(bot, items);
  if (mine.some((i) => i.kind === "approval" || i.kind === "sign_in")) {
    return { text: "Needs your OK…", tone: "ask" };
  }
  const question = mine.find((i) => i.kind === "question");
  if (question) {
    const said = oneLine(question.detail);
    return { text: said ? `Asked you: ${said}` : "Asked you…", tone: "ask" };
  }
  if (bot.working && bot.working_for) {
    const job = requests.find((r) => r.to_bot_id === bot.id && r.state === "working");
    return {
      text: `Working for ${bot.working_for}${job ? ` · ${since(job.updated_at, now)}` : ""}`,
      tone: "live",
    };
  }
  const last = bot.last_message;
  if ((bot.queued ?? 0) > 0 && last && personWrote(last)) {
    return { text: "Your message is queued", tone: "wait" };
  }
  const stopped = mine.find((i) => i.kind === "stopped");
  if (stopped) return { text: "Stopped · Resume", tone: "stopped", stopped };
  return { text: lastLine(bot), tone: "plain" };
}

function personWrote(m: NonNullable<Bot["last_message"]>): boolean {
  return m.role === "user" && !m.payload?.from_bot_id && !m.payload?.from_bot_name;
}

function lastLine(bot: Bot): string {
  const last = bot.last_message;
  if (!last) return bot.label || bot.description || "No messages yet";
  if (last.role === "approval") return "Waiting for approval";
  const text = oneLine(last.content);
  if (last.role !== "user") return text;
  const from = last.payload?.from_bot_name;
  return `${from ? `${from}: ` : "You: "}${text}`;
}

export function groupLine(group: Group): string {
  const last = group.last_message;
  if (!last) return group.members.map((m) => m.name).join(", ");
  return `${last.author_kind === "person" ? "You" : last.author_name}: ${oneLine(last.content)}`;
}

/** A chat in the list: an agent or a group. */
export type ChatEntry = { kind: "bot"; bot: Bot; at: string } | { kind: "group"; group: Group; at: string };

/**
 * The chat list's order: the main agents first (pinned ones before the rest), then every
 * other agent and group, pinned first and then the newest message first.
 */
export function orderChats(bots: Bot[], groups: Group[]): ChatEntry[] {
  const at = (b: Bot) => b.last_message?.created_at ?? b.updated_at;
  const newest = (a: ChatEntry, b: ChatEntry) => Date.parse(b.at) - Date.parse(a.at);
  const pinnedFirst = (a: ChatEntry, b: ChatEntry) => {
    const pa = a.kind === "bot" && a.bot.pinned ? 0 : 1;
    const pb = b.kind === "bot" && b.bot.pinned ? 0 : 1;
    return pa - pb || newest(a, b);
  };
  const mains: ChatEntry[] = bots
    .filter((b) => b.kind === "main" && !b.parent_bot_id)
    .map((bot) => ({ kind: "bot" as const, bot, at: at(bot) }))
    .sort(pinnedFirst);
  const rest: ChatEntry[] = [
    ...bots
      .filter((b) => !(b.kind === "main" && !b.parent_bot_id))
      .map((bot) => ({ kind: "bot" as const, bot, at: at(bot) })),
    ...groups.map((group) => ({
      kind: "group" as const,
      group,
      at: group.last_message?.created_at ?? group.updated_at,
    })),
  ].sort(pinnedFirst);
  return [...mains, ...rest];
}

/** Inbox kinds the Agents page shows as a problem to deal with there. */
export const ATTENTION_KINDS = new Set<InboxItem["kind"]>(["request", "stopped", "budget", "allowance"]);
/** Inbox kinds about a task: the Agents page only links to the task on its board. */
export const TASK_KINDS = new Set<InboxItem["kind"]>(["blocked", "overdue", "review"]);

/** What the Agents tab's badge counts: the problems its "Needs attention" lists. */
export function attentionCount(items: InboxItem[]): number {
  return items.filter((i) => ATTENTION_KINDS.has(i.kind) || TASK_KINDS.has(i.kind)).length;
}

/** What an agent is doing now, in a few words, for the Agents page's team. */
export function doingNow(bot: Bot, now = Date.now()): string {
  if (bot.needs_attention) return "Needs you";
  if (bot.working && bot.working_for) return `Working for ${bot.working_for}`;
  if (bot.working) return "Working";
  if (bot.queued) return `${bot.queued} waiting for it`;
  if (bot.next_check_at) {
    const at = new Date(bot.next_check_at);
    return `Checks back at ${at.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}`;
  }
  const last = bot.last_message?.created_at;
  if (!last) return "Idle";
  const ago = since(last, now);
  return ago === "now" ? "Idle · active just now" : `Idle · last active ${ago} ago`;
}
