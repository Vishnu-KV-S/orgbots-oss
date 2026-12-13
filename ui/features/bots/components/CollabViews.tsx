"use client";

import { Fragment, useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { Bot, BotMessage, Project, Routine } from "@/lib/api/bots";
import { fetchMessages, listConversations, listRoutines } from "@/lib/api/bots";
import {
  type AgentRequest,
  type BoardTask,
  type CheckIn,
  type CollabSettings,
  type InboxAction,
  type InboxItem,
  type NotifyKind,
  type PresetName,
  type SettingsView,
  type TaskStatus,
  actOnInbox,
  cancelRequest,
  createTask,
  listChecks,
  listInbox,
  listRequests,
  listTasks,
  mainSettings,
  projectSettings,
  projectTimeline,
  reassignRequest,
  retryRequest,
  saveMainSettings,
  saveProjectSettings,
  updateTask,
} from "@/lib/api/collab";
import { useResource } from "@/lib/hooks/useResource";
import { cx } from "@/lib/cx";
import { appearanceFor } from "../avatar/appearance";
import { moodOfBot } from "../avatar";
import { ATTENTION_KINDS, TASK_KINDS, doingNow, since } from "../lib/chats";
import { Avatar } from "./Avatar";
import { Menu, type MenuItem } from "./Menu";

/**
 * Agents working together, as the person reads it: what needs them, who is working for
 * whom, a project in a sentence, and how its agents work. Written as pages to read, not a
 * control room — sentences over counters, the agents' own faces and colours over grey
 * boxes, one action in reach where a decision is wanted.
 */

const POLL_MS = 3000;

/** An agent's colour: its body's, darkened just enough to carry white text. */
export function tintOf(bot: Bot | null | undefined): string {
  if (!bot) return "var(--text)";
  const hex = appearanceFor(bot).body.replace("#", "");
  const n = Number.parseInt(hex.length === 6 ? hex : "4a6bf2", 16);
  let [r, g, b] = [(n >> 16) & 255, (n >> 8) & 255, n & 255];
  const light = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
  if (light > 0.72) return "#333";
  if (light > 0.55) {
    const k = 0.55 / light;
    [r, g, b] = [r * k, g * k, b * k].map(Math.round);
  }
  return `rgb(${r} ${g} ${b})`;
}

function ago(iso: string): string {
  const s = Math.max(0, (Date.now() - Date.parse(iso)) / 1000);
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.round(s / 60)} min ago`;
  if (s < 86400) return `${Math.round(s / 3600)} h ago`;
  return `${Math.round(s / 86400)} d ago`;
}

function plural(n: number, one: string, many = `${one}s`) {
  return `${n} ${n === 1 ? one : many}`;
}

function Page({
  title,
  lede,
  aside,
  children,
}: {
  title: string;
  lede?: React.ReactNode;
  aside?: React.ReactNode;
  children: React.ReactNode;
}) {
  return (
    <section className="convo cv">
      <div className="cv-scroll">
        <header className="cv-head">
          <div>
            <h1>{title}</h1>
            {lede && <p className="cv-lede">{lede}</p>}
          </div>
          {aside}
        </header>
        {children}
      </div>
    </section>
  );
}

function Pill({
  children,
  onClick,
  primary,
  tint,
  disabled,
}: {
  children: React.ReactNode;
  onClick: () => void;
  primary?: boolean;
  tint?: string;
  disabled?: boolean;
}) {
  return (
    <button
      type="button"
      className={cx("cv-pill", primary && "primary")}
      style={primary && tint ? ({ "--tint": tint } as React.CSSProperties) : undefined}
      onClick={onClick}
      disabled={disabled}
    >
      {children}
    </button>
  );
}

// --- the Inbox ------------------------------------------------------------------------------

const ACTION_LABEL: Partial<Record<InboxAction, string>> = {
  approve: "Approve",
  always: "Always allow",
  deny: "Deny",
  answer: "Send",
  retry: "Retry",
  continue: "Continue",
  reassign: "Ask someone else",
  dismiss: "Dismiss",
  use_saved: "Use the saved sign-in for all",
  raise_limit: "Raise today’s limit",
};

/** What needs the person, across every agent: one calm list (B5). */
export function InboxView({
  bots,
  projects,
  onOpenBot,
  onOpenProject,
  onOpenTask,
  sheet = false,
}: {
  bots: Bot[];
  projects: Project[];
  onOpenBot: (botId: string) => void;
  onOpenProject: (projectId: string) => void;
  /** A task's item: that task on its project's board. */
  onOpenTask?: (projectId: string, taskNumber: number) => void;
  /** Drawn inside a sheet over the chat, which carries the title. */
  sheet?: boolean;
}) {
  const [filter, setFilter] = useState<string>("all");
  const fetcher = useCallback(
    (signal: AbortSignal) =>
      listInbox(signal, filter === "all" || filter === "main" ? null : filter),
    [filter],
  );
  const inbox = useResource(fetcher, { intervalMs: POLL_MS });
  const [busy, setBusy] = useState<string | null>(null);
  const [answer, setAnswer] = useState<Record<string, string>>({});
  const [reassigning, setReassigning] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const items = useMemo(
    () => (inbox.data?.items ?? []).filter((i) => (filter === "main" ? !i.project_id : true)),
    [inbox.data, filter],
  );
  const grouped = useMemo(() => {
    const out = new Map<string, InboxItem[]>();
    for (const item of items) {
      const key = item.project_name ?? "Your main agent";
      out.set(key, [...(out.get(key) ?? []), item]);
    }
    return out;
  }, [items]);
  const byId = new Map(bots.map((b) => [b.id, b]));

  const act = async (
    item: InboxItem,
    action: InboxAction,
    extra: { text?: string; to_bot_id?: string } = {},
  ) => {
    if (action === "sign_in" || action === "open") {
      if (item.bot_id) onOpenBot(item.bot_id);
      return;
    }
    if (action === "open_task" && item.project_id && item.task_number && onOpenTask) {
      onOpenTask(item.project_id, item.task_number);
      return;
    }
    if (action === "open_task" || action === "open_settings") {
      if (item.project_id) onOpenProject(item.project_id);
      else if (item.bot_id) onOpenBot(item.bot_id);
      return;
    }
    if (action === "reassign" && !extra.to_bot_id) {
      setReassigning(item.id);
      return;
    }
    setBusy(item.id);
    setError(null);
    try {
      await actOnInbox(item.id, action, extra);
      setReassigning(null);
      inbox.refresh();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(null);
    }
  };

  const count = items.length;
  const scopes: [string, string][] = [
    ["all", "Everything"],
    ["main", "Main agent"],
    ...projects.map((p) => [p.id, p.name] as [string, string]),
  ];
  const lede = !inbox.data
    ? " "
    : count === 0
      ? "Nothing needs you. Your agents are getting on with it."
      : `${plural(count, "thing")} ${count === 1 ? "needs" : "need"} you.`;
  const body = (
    <>
      <nav className="cv-scopes" aria-label="Show">
        {scopes.map(([id, name]) => (
          <button
            key={id}
            type="button"
            className={cx("cv-scope", filter === id && "on")}
            onClick={() => setFilter(id)}
          >
            {name}
          </button>
        ))}
      </nav>
      {error && <p className="cv-error">{error}</p>}
      {inbox.data && count === 0 && (
        <div className="cv-quiet">
          <span aria-hidden>✓</span>
          Approvals, questions and anything that stalls will land here.
        </div>
      )}
      {[...grouped.entries()].map(([group, list]) => (
        <div key={group} className="cv-group">
          {(grouped.size > 1 || filter === "all") && <h2>{group}</h2>}
          <ul className="cv-list">
            {list.map((item) => {
              const bot = item.bot_id ? byId.get(item.bot_id) : undefined;
              const tint = tintOf(bot);
              const shown = item.actions.filter((a) => ACTION_LABEL[a]);
              return (
                <li
                  key={item.id}
                  className={cx("inbox-row", `k-${item.kind}`)}
                  style={{ "--tint": tint } as React.CSSProperties}
                >
                  <div className="inbox-face">
                    {bot ? <Avatar bot={bot} size={40} live /> : <span className="cv-dot" />}
                  </div>
                  <div className="inbox-main">
                    <div className="inbox-line">
                      <strong>{item.title}</strong>
                      <time>{ago(item.since)}</time>
                    </div>
                    {item.detail && <p className="inbox-detail">{item.detail}</p>}
                    {item.kind === "question" && (
                      <textarea
                        className="cv-answer"
                        rows={1}
                        placeholder="Write your answer"
                        value={answer[item.id] ?? ""}
                        onChange={(e) => setAnswer({ ...answer, [item.id]: e.target.value })}
                      />
                    )}
                    {reassigning === item.id ? (
                      <div className="cv-actions">
                        <span className="cv-hint">Ask instead</span>
                        {bots
                          .filter((b) => b.id !== item.bot_id && b.kind !== "main")
                          .slice(0, 8)
                          .map((b) => (
                            <Pill
                              key={b.id}
                              onClick={() => void act(item, "reassign", { to_bot_id: b.id })}
                            >
                              {b.name}
                            </Pill>
                          ))}
                        <button
                          type="button"
                          className="cv-link"
                          onClick={() => setReassigning(null)}
                        >
                          Cancel
                        </button>
                      </div>
                    ) : (
                      <div className="cv-actions">
                        {shown.map((a, i) => (
                          <Pill
                            key={a}
                            primary={i === 0}
                            tint={tint}
                            disabled={busy === item.id}
                            onClick={() =>
                              void act(item, a, a === "answer" ? { text: answer[item.id] ?? "" } : {})
                            }
                          >
                            {ACTION_LABEL[a]}
                          </Pill>
                        ))}
                        {item.bot_id && (
                          <button
                            type="button"
                            className="cv-link"
                            onClick={() => onOpenBot(item.bot_id!)}
                          >
                            Open the chat
                          </button>
                        )}
                        {item.project_id &&
                          (item.kind === "blocked" ||
                            item.kind === "overdue" ||
                            item.kind === "review") && (
                            <button
                              type="button"
                              className="cv-link"
                              onClick={() =>
                                item.task_number && onOpenTask
                                  ? onOpenTask(item.project_id!, item.task_number)
                                  : onOpenProject(item.project_id!)
                              }
                            >
                              Open the board
                            </button>
                          )}
                      </div>
                    )}
                  </div>
                </li>
              );
            })}
          </ul>
        </div>
      ))}
    </>
  );
  if (sheet) {
    return (
      <div className="cv inbox-sheet">
        <p className="cv-lede">{lede}</p>
        {body}
      </div>
    );
  }
  return (
    <Page title="Inbox" lede={lede}>
      {body}
    </Page>
  );
}

// --- agents at work -------------------------------------------------------------------------

const STATE_WORDS: Record<AgentRequest["state"], string> = {
  queued: "waiting to start",
  working: "working on it",
  waiting_person: "waiting for you",
  answered: "answered",
  owned: "took it over",
  done: "done",
  dropped: "didn’t take it",
  failed: "stopped",
  cancelled: "cancelled",
};

const STATE_TONE: Record<AgentRequest["state"], "live" | "wait" | "bad" | "good" | "off"> = {
  queued: "live",
  working: "live",
  waiting_person: "wait",
  answered: "good",
  owned: "good",
  done: "good",
  dropped: "bad",
  failed: "bad",
  cancelled: "off",
};

/** Who is working for whom, and what came of it (B1, B2). */
export function AgentsView({
  bots,
  projectId = null,
  embedded = false,
}: {
  bots: Bot[];
  projectId?: string | null;
  embedded?: boolean;
}) {
  const fetcher = useCallback(
    (signal: AbortSignal) => listRequests({ project: projectId }, signal),
    [projectId],
  );
  const requests = useResource(fetcher, { intervalMs: POLL_MS });
  const [open, setOpen] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const rows = requests.data?.requests ?? [];
  const live = rows.filter((r) => r.open);
  const done = rows.filter((r) => !r.open);
  const byId = new Map(bots.map((b) => [b.id, b]));
  const run = async (f: () => Promise<unknown>) => {
    setError(null);
    try {
      await f();
      requests.refresh();
    } catch (e) {
      setError((e as Error).message);
    }
  };

  const row = (r: AgentRequest) => {
    const from = r.from_bot_id ? byId.get(r.from_bot_id) : undefined;
    const to = byId.get(r.to_bot_id);
    const others: MenuItem[] = bots
      .filter((b) => b.id !== r.to_bot_id && b.kind !== "main")
      .map((b) => ({
        label: `Ask ${b.name} instead`,
        onSelect: () => void run(() => reassignRequest(r.id, b.id)),
      }));
    const isOpen = open === r.id;
    return (
      <li key={r.id} className={cx("req", `t-${STATE_TONE[r.state]}`, isOpen && "open")}>
        <div className="req-row">
          <button type="button" className="req-hit" onClick={() => setOpen(isOpen ? null : r.id)}>
            <span className="req-faces" aria-hidden>
              {from ? <Avatar bot={from} size={28} live /> : <span className="req-you">You</span>}
              {to && <Avatar bot={to} size={28} live />}
            </span>
            <span className="req-text">
              <span className="req-who">
                {r.from_name ?? "You"} <span className="req-to">asked</span> {r.to_name ?? "an agent"}
              </span>
              <span className="req-what">{r.summary}</span>
            </span>
            <span className="req-state">
              <span className="req-mark" />
              {r.state === "owned" ? `${r.to_name} took it over` : STATE_WORDS[r.state]}
              <time>{ago(r.open ? r.created_at : r.updated_at)}</time>
            </span>
          </button>
          <span className="req-act">
            {(r.state === "dropped" || r.state === "failed" || r.state === "cancelled") && (
              <Pill primary tint={tintOf(to)} onClick={() => void run(() => retryRequest(r.id))}>
                Retry
              </Pill>
            )}
            {r.open && <Pill onClick={() => void run(() => cancelRequest(r.id))}>Stop</Pill>}
            {!r.open && r.state !== "answered" && r.state !== "done" && others.length > 0 && (
              <Menu items={others} label="Ask someone else" />
            )}
          </span>
        </div>
        {(r.state === "dropped" || r.state === "failed") && r.state_reason && (
          <p className="req-why">{r.state_reason}</p>
        )}
        {isOpen && <PairThread request={r} bots={bots} />}
      </li>
    );
  };

  const body = (
    <>
      {error && <p className="cv-error">{error}</p>}
      <div className="cv-group">
        <h2>Right now</h2>
        {live.length === 0 ? (
          <p className="cv-muted">No agent is working for another at the moment.</p>
        ) : (
          <ul className="cv-list">{live.map(row)}</ul>
        )}
      </div>
      <div className="cv-group">
        <h2>Lately</h2>
        {done.length === 0 ? (
          <p className="cv-muted">Nothing finished in the last two days.</p>
        ) : (
          <ul className="cv-list">{done.map(row)}</ul>
        )}
      </div>
    </>
  );
  if (embedded) return body;
  return (
    <Page
      title="Agents at work"
      lede={
        requests.data
          ? live.length === 0
            ? "Quiet. When one agent asks another for something, it shows here."
            : `${plural(live.length, "request")} between your agents ${live.length === 1 ? "is" : "are"} under way.`
          : " "
      }
    >
      {body}
    </Page>
  );
}

/** The recipient's thread with the asker: the ask, and everything said back. */
function PairThread({ request, bots }: { request: AgentRequest; bots: Bot[] }) {
  const fetcher = useCallback(
    async (signal: AbortSignal): Promise<BotMessage[]> => {
      if (!request.from_bot_id) return [];
      const convs = await listConversations(request.to_bot_id, signal);
      const thread = (convs.peers ?? []).find((c) => c.peer_bot_id === request.from_bot_id);
      if (!thread) return [];
      const page = await fetchMessages(request.to_bot_id, 0, signal, thread.id);
      return page.messages.filter((m) => m.role === "user" || m.role === "bot");
    },
    [request.from_bot_id, request.to_bot_id],
  );
  const thread = useResource(fetcher, { intervalMs: POLL_MS });
  const to = bots.find((b) => b.id === request.to_bot_id);
  const from = bots.find((b) => b.id === request.from_bot_id);
  const said = thread.data ?? [];
  return (
    <div className="pair">
      {thread.data && said.length === 0 && <p className="cv-muted">Nothing said yet.</p>}
      {said.map((m) => {
        const theirs = m.role === "bot";
        const who = theirs ? to : from;
        return (
          <div key={m.id} className={cx("pair-msg", theirs ? "theirs" : "asker")}>
            {who && <Avatar bot={who} size={22} live />}
            <div>
              <span className="pair-who">
                {theirs ? request.to_name : (m.payload.from_bot_name ?? request.from_name ?? "You")}
              </span>
              <p>{m.content}</p>
            </div>
          </div>
        );
      })}
    </div>
  );
}

// --- the Agents page ------------------------------------------------------------------------

const LIVE_WORDS: Partial<Record<AgentRequest["state"], string>> = {
  queued: "waiting to start",
  working: "working",
  waiting_person: "waiting for you",
};

const ATTENTION_LABEL: Partial<Record<InboxAction, string>> = {
  retry: "Retry",
  continue: "Resume",
  dismiss: "Dismiss",
  raise_limit: "Raise today’s limit",
  open_settings: "Open settings",
};

interface TodayLine {
  key: string;
  at: number;
  text: string;
  /** Later today, not done yet. */
  ahead?: boolean;
  kind: "done" | "routine" | "check" | "bad";
}

/**
 * The agents as a team, on one page: what they are asking each other now, what is stuck,
 * who is doing what, and what got done today. No boards: a task problem is a link to
 * that task on its project's board, and projects keep their own page.
 */
export function AgentsPage({
  bots,
  projects,
  inbox,
  onOpenBot,
  onOpenProject,
  onOpenTask,
  onInboxChanged,
}: {
  bots: Bot[];
  projects: Project[];
  /** The Inbox, as the screen already polls it: "Needs attention" is its share of it. */
  inbox: InboxItem[];
  onOpenBot: (botId: string) => void;
  onOpenProject: (projectId: string) => void;
  onOpenTask: (projectId: string, taskNumber: number) => void;
  onInboxChanged: () => void;
}) {
  const fetcher = useCallback((signal: AbortSignal) => listRequests({}, signal), []);
  const requests = useResource(fetcher, { intervalMs: POLL_MS });
  const [open, setOpen] = useState<string | null>(null);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const t = setInterval(() => setNow(Date.now()), 30_000);
    return () => clearInterval(t);
  }, []);
  const byId = new Map(bots.map((b) => [b.id, b]));
  const projectsById = new Map(projects.map((p) => [p.id, p]));
  const askable = bots.filter((b) => b.kind !== "main" && !b.hidden);
  const rows = requests.data?.requests ?? [];
  const live = rows.filter((r) => r.open).sort((a, b) => Date.parse(a.created_at) - Date.parse(b.created_at));
  const problems = inbox.filter((i) => ATTENTION_KINDS.has(i.kind));
  const taskProblems = inbox.filter((i) => TASK_KINDS.has(i.kind) && i.project_id && i.task_number);

  const run = async (key: string, f: () => Promise<unknown>) => {
    setBusy(key);
    setError(null);
    try {
      await f();
      requests.refresh();
      onInboxChanged();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(null);
    }
  };

  // --- now: the asks under way
  const ask = (r: AgentRequest) => {
    const from = r.from_bot_id ? byId.get(r.from_bot_id) : undefined;
    const to = byId.get(r.to_bot_id);
    const others: MenuItem[] = askable
      .filter((b) => b.id !== r.to_bot_id && b.id !== r.from_bot_id)
      .map((b) => ({
        label: `Ask ${b.name} instead`,
        onSelect: () => void run(r.id, () => reassignRequest(r.id, b.id)),
      }));
    const isOpen = open === r.id;
    const tone = r.state === "waiting_person" ? "wait" : "live";
    return (
      <li key={r.id} className={cx("req", `t-${tone}`, isOpen && "open")}>
        <div className="req-row">
          <button type="button" className="req-hit" onClick={() => setOpen(isOpen ? null : r.id)}>
            <span className="req-faces" aria-hidden>
              {from ? <Avatar bot={from} size={28} live /> : <span className="req-you">You</span>}
              {to && <Avatar bot={to} size={28} live />}
            </span>
            <span className="req-text">
              <span className="req-who">
                {r.from_name ?? "You"} <span className="req-to">→</span> {r.to_name ?? "an agent"}
              </span>
              <span className="req-what">{r.summary}</span>
            </span>
            <span className="req-state">
              <span className="req-mark" />
              {LIVE_WORDS[r.state] ?? r.state}
              <time>{since(r.created_at, now)}</time>
            </span>
          </button>
          <span className="req-act">
            <Pill disabled={busy === r.id} onClick={() => void run(r.id, () => cancelRequest(r.id))}>
              Stop
            </Pill>
            {others.length > 0 && <Menu items={others} label="Reassign" className="cv-pill" icon="Reassign" />}
          </span>
        </div>
        {isOpen && <PairThread request={r} bots={bots} />}
      </li>
    );
  };

  // --- needs attention: what came to nothing, outages, budgets
  const problem = (item: InboxItem) => {
    const bot = item.bot_id ? byId.get(item.bot_id) : undefined;
    const tint = tintOf(bot);
    const actions = item.actions.filter((a) => ATTENTION_LABEL[a]);
    const reassign: MenuItem[] = item.actions.includes("reassign")
      ? askable
          .filter((b) => b.id !== item.bot_id)
          .map((b) => ({
            label: `Ask ${b.name} instead`,
            onSelect: () =>
              void run(item.id, () => actOnInbox(item.id, "reassign", { to_bot_id: b.id })),
          }))
      : [];
    const act = (a: InboxAction) => {
      if (a === "open_settings") {
        if (item.project_id) onOpenProject(item.project_id);
        else if (item.bot_id) onOpenBot(item.bot_id);
        return;
      }
      void run(item.id, () => actOnInbox(item.id, a));
    };
    return (
      <li
        key={item.id}
        className={cx("inbox-row", "attention-row", `k-${item.kind}`)}
        style={{ "--tint": tint } as React.CSSProperties}
      >
        <div className="inbox-face">
          {bot ? <Avatar bot={bot} size={32} live /> : <span className="cv-dot" />}
        </div>
        <div className="inbox-main">
          <div className="inbox-line">
            <strong>{item.title}</strong>
            <time>{since(item.since, now)}</time>
          </div>
          {item.detail && <p className="inbox-detail">{item.detail}</p>}
          <div className="cv-actions">
            {actions.map((a, i) => (
              <Pill key={a} primary={i === 0} tint={tint} disabled={busy === item.id} onClick={() => act(a)}>
                {ATTENTION_LABEL[a]}
              </Pill>
            ))}
            {reassign.length > 0 && (
              <Menu items={reassign} label="Reassign" className="cv-pill" icon="Reassign" />
            )}
            {item.bot_id && (
              <button type="button" className="cv-link" onClick={() => onOpenBot(item.bot_id!)}>
                Open the chat
              </button>
            )}
          </div>
        </div>
      </li>
    );
  };

  // --- the team: main agents with their helpers under them, then everyone else
  const team = bots.filter((b) => !b.hidden);
  const ids = new Set(team.map((b) => b.id));
  const kids = new Map<string, Bot[]>();
  for (const b of team) {
    if (b.parent_bot_id && ids.has(b.parent_bot_id)) {
      kids.set(b.parent_bot_id, [...(kids.get(b.parent_bot_id) ?? []), b]);
    }
  }
  const roots = team
    .filter((b) => !b.parent_bot_id || !ids.has(b.parent_bot_id))
    .sort(
      (a, b) =>
        Number(b.kind === "main") - Number(a.kind === "main") ||
        Number(b.working) - Number(a.working) ||
        a.name.localeCompare(b.name),
    );
  const projectName = (id: string) => projectsById.get(id)?.name ?? "Project";
  const member = (b: Bot, depth: number): React.ReactNode => (
    <Fragment key={b.id}>
      <li className={cx("team-row", depth > 0 && "helper")} style={{ paddingLeft: depth * 30 }}>
        <button type="button" className="team-hit" onClick={() => onOpenBot(b.id)}>
          <Avatar bot={b} mood={moodOfBot(b)} size={depth > 0 ? 28 : 34} live />
          <span className="req-text">
            <span className="req-who">
              {b.name}
              {b.kind === "main" && <span className="req-to"> · main agent</span>}
            </span>
            <span className={cx("req-what", b.working && "shimmer")}>{doingNow(b, now)}</span>
          </span>
        </button>
        {b.project_id && (
          <button
            type="button"
            className="cv-scope team-tag"
            title="Open the project"
            onClick={() => onOpenProject(b.project_id!)}
          >
            {projectName(b.project_id)}
          </button>
        )}
      </li>
      {(kids.get(b.id) ?? []).map((k) => member(k, depth + 1))}
    </Fragment>
  );

  // --- today: finished work, routines, check-ins
  const routineIds = team.map((b) => b.id).join(",");
  const routinesFetcher = useCallback(
    async (signal: AbortSignal) => {
      const list = routineIds ? routineIds.split(",") : [];
      const found = await Promise.all(
        list.map((id) =>
          listRoutines(id, signal).then(
            (r) => r.routines,
            () => [] as Routine[],
          ),
        ),
      );
      return found.flat();
    },
    [routineIds],
  );
  const routines = useResource(routinesFetcher, { intervalMs: 60_000 });
  const start = new Date(now);
  start.setHours(0, 0, 0, 0);
  const dayStart = start.getTime();
  const dayEnd = dayStart + 86_400_000;
  const today = (iso: string | null | undefined) => {
    if (!iso) return false;
    const t = Date.parse(iso);
    return t >= dayStart && t < dayEnd;
  };
  const checkIds = team.filter((b) => today(b.next_check_at)).map((b) => b.id).join(",");
  const checksFetcher = useCallback(
    async (signal: AbortSignal) => {
      const list = checkIds ? checkIds.split(",") : [];
      const found = await Promise.all(
        list.map((id) =>
          listChecks(id, signal).then(
            (r) => r.checks.map((c) => ({ ...c, bot_id: id })),
            () => [] as (CheckIn & { bot_id: string })[],
          ),
        ),
      );
      return found.flat();
    },
    [checkIds],
  );
  const checks = useResource(checksFetcher, { intervalMs: 60_000 });
  const hhmm = (t: number) => new Date(t).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  const lines: TodayLine[] = [];
  for (const r of rows) {
    if (r.open || !today(r.finished_at ?? r.updated_at)) continue;
    if (r.state !== "done" && r.state !== "answered" && r.state !== "owned") continue;
    lines.push({
      key: `r:${r.id}`,
      at: Date.parse(r.finished_at ?? r.updated_at),
      text: `${r.to_name ?? "An agent"} finished “${r.summary}”${r.from_name ? ` for ${r.from_name}` : ""}`,
      kind: "done",
    });
  }
  for (const r of routines.data ?? []) {
    const who = byId.get(r.bot_id)?.name;
    if (today(r.last_fired_at)) {
      const went = r.last_run?.status;
      const bad = went === "refused" || went === "missed" || went === "skipped";
      lines.push({
        key: `ran:${r.id}`,
        at: Date.parse(r.last_fired_at!),
        text: `${r.name}${who ? ` (${who})` : ""} ${bad ? went : "ran"}`,
        kind: bad ? "bad" : "routine",
      });
    }
    if (r.active && today(r.next_fire_at) && Date.parse(r.next_fire_at!) > now) {
      lines.push({
        key: `next:${r.id}`,
        at: Date.parse(r.next_fire_at!),
        text: `${r.name}${who ? ` (${who})` : ""}`,
        kind: "routine",
        ahead: true,
      });
    }
  }
  for (const c of checks.data ?? []) {
    if (!today(c.due_at)) continue;
    const who = byId.get(c.bot_id)?.name ?? "An agent";
    const at = Date.parse(c.due_at!);
    lines.push({
      key: `check:${c.id}`,
      at,
      text: `${who} checks back${c.task ? `: ${c.task}` : ""}`,
      kind: "check",
      ahead: at > now,
    });
  }
  const done = lines.filter((l) => !l.ahead).sort((a, b) => b.at - a.at);
  const ahead = lines.filter((l) => l.ahead).sort((a, b) => a.at - b.at);
  const timeline = (list: TodayLine[]) => (
    <ol className="cv-timeline">
      {list.map((l) => (
        <li key={l.key} className={`k-${l.kind}`}>
          <span className="cv-tl-dot" />
          <span className="cv-tl-text">{l.text}</span>
          <time>{hhmm(l.at)}</time>
        </li>
      ))}
    </ol>
  );

  const stuck = problems.length + taskProblems.length;
  const lede = !requests.data
    ? " "
    : live.length === 0 && stuck === 0
      ? "Quiet. When one agent asks another for something, it shows here."
      : [
          live.length ? `${plural(live.length, "ask")} under way` : null,
          stuck ? `${stuck} need${stuck === 1 ? "s" : ""} attention` : null,
        ]
          .filter(Boolean)
          .join(" · ") + ".";

  return (
    <Page title="Agents" lede={lede}>
      {error && <p className="cv-error">{error}</p>}
      <div className="cv-group">
        <h2>Now</h2>
        {live.length === 0 ? (
          <p className="cv-muted">No agent is asking another for anything right now.</p>
        ) : (
          <ul className="cv-list">{live.map(ask)}</ul>
        )}
      </div>
      <div className="cv-group">
        <h2>Needs attention</h2>
        {stuck === 0 ? (
          <p className="cv-muted">Nothing is stuck.</p>
        ) : (
          <>
            {problems.length > 0 && <ul className="cv-list">{problems.map(problem)}</ul>}
            {taskProblems.length > 0 && (
              <ul className="cv-list task-links">
                {taskProblems.map((item) => (
                  <li key={item.id}>
                    <button
                      type="button"
                      className="task-link"
                      onClick={() => onOpenTask(item.project_id!, item.task_number!)}
                    >
                      <span className="grow">{item.title}</span>
                      <span className="task-link-where">{item.project_name ?? "Project"} board ›</span>
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </>
        )}
      </div>
      <div className="cv-group">
        <h2>Team</h2>
        {roots.length === 0 ? (
          <p className="cv-muted">No agents yet.</p>
        ) : (
          <ul className="cv-list team">{roots.map((b) => member(b, 0))}</ul>
        )}
      </div>
      <div className="cv-group">
        <h2>Today</h2>
        {done.length === 0 && ahead.length === 0 ? (
          <p className="cv-muted">Nothing finished yet today, and no routines or check-ins due.</p>
        ) : (
          <>
            {done.length > 0 && timeline(done)}
            {ahead.length > 0 && (
              <>
                <h3 className="cv-later">Later today</h3>
                {timeline(ahead)}
              </>
            )}
          </>
        )}
      </div>
    </Page>
  );
}

// --- a project ---------------------------------------------------------------------------

const COLUMNS: { status: TaskStatus; label: string }[] = [
  { status: "todo", label: "To do" },
  { status: "doing", label: "In progress" },
  { status: "review", label: "In review" },
  { status: "blocked", label: "Blocked" },
  { status: "done", label: "Done" },
];

/** A project in a sentence, then its board, who is working with whom, what happened, and
 * how its agents work (§6.4). */
export function ProjectOverview({
  project,
  bots,
  onOpenBot,
  onClose,
  focusTask = null,
}: {
  project: Project;
  bots: Bot[];
  onOpenBot: (botId: string) => void;
  onClose: () => void;
  /** A task to show on the board, opened from a link to it. */
  focusTask?: number | null;
}) {
  const [tab, setTab] = useState<"board" | "agents" | "timeline" | "settings">("board");
  const tasksFetcher = useCallback((s: AbortSignal) => listTasks(project.id, s), [project.id]);
  const tasks = useResource(tasksFetcher, { intervalMs: POLL_MS });
  const inboxFetcher = useCallback((s: AbortSignal) => listInbox(s, project.id), [project.id]);
  const inbox = useResource(inboxFetcher, { intervalMs: POLL_MS });
  const team = bots.filter((b) => b.project_id === project.id);
  const list = tasks.data?.tasks ?? [];
  const now = Date.now();
  const working = team.filter((b) => b.working);
  const needs = inbox.data?.count ?? 0;
  const blocked = list.filter((t) => t.status === "blocked").length;
  const review = list.filter((t) => t.status === "review").length;
  const overdue = list.filter(
    (t) => t.due_at && Date.parse(t.due_at) < now && !["done", "cancelled"].includes(t.status),
  ).length;
  const doneWeek = list.filter(
    (t) => t.status === "done" && t.done_at && Date.parse(t.done_at) > now - 7 * 86400_000,
  ).length;

  // The state of the project, said as a person would say it.
  const parts: React.ReactNode[] = [];
  if (needs) {
    parts.push(
      <span key="n" className="cv-hot">
        {plural(needs, "thing")} need{needs === 1 ? "s" : ""} you
      </span>,
    );
  }
  if (working.length) {
    parts.push(
      <span key="w">
        {working.map((b) => b.name).join(", ")} {working.length === 1 ? "is" : "are"} working
      </span>,
    );
  }
  if (review) parts.push(<span key="r">{plural(review, "task")} in review</span>);
  if (blocked) parts.push(<span key="b" className="cv-hot">{blocked} blocked</span>);
  if (overdue) parts.push(<span key="o" className="cv-hot">{overdue} overdue</span>);
  if (doneWeek) parts.push(<span key="d">{doneWeek} done this week</span>);

  return (
    <Page
      title={project.name}
      lede={project.description || undefined}
      aside={
        <div className="cv-team">
          <span className="cv-faces">
            {team.slice(0, 6).map((b) => (
              <button
                key={b.id}
                type="button"
                title={`${b.name}${b.working ? " · working" : ""}`}
                onClick={() => onOpenBot(b.id)}
              >
                <Avatar bot={b} size={30} live />
              </button>
            ))}
          </span>
          <button type="button" className="cv-link" onClick={onClose}>
            Close
          </button>
        </div>
      }
    >
      <p className="cv-sentence">
        {parts.length === 0
          ? "All quiet."
          : parts.map((p, i) => (
              <span key={i}>
                {i > 0 && <span className="cv-sep"> · </span>}
                {p}
              </span>
            ))}
      </p>
      <nav className="cv-tabs" aria-label="Project">
        {(
          [
            ["board", "Board"],
            ["agents", "Agents at work"],
            ["timeline", "What happened"],
            ["settings", "How agents work"],
          ] as const
        ).map(([id, label]) => (
          <button
            key={id}
            type="button"
            className={cx("cv-tab", tab === id && "on")}
            onClick={() => setTab(id)}
          >
            {label}
          </button>
        ))}
      </nav>
      {tab === "board" && (
        <Board
          project={project}
          team={team}
          tasks={list}
          refresh={tasks.refresh}
          onOpenBot={onOpenBot}
          focusTask={focusTask}
        />
      )}
      {tab === "agents" && <AgentsView bots={bots} projectId={project.id} embedded />}
      {tab === "timeline" && <Timeline projectId={project.id} />}
      {tab === "settings" && <SettingsPanel scope={{ project: project.id }} />}
    </Page>
  );
}

function Board({
  project,
  team,
  tasks,
  refresh,
  onOpenBot,
  focusTask = null,
}: {
  project: Project;
  team: Bot[];
  tasks: BoardTask[];
  refresh: () => void;
  onOpenBot: (botId: string) => void;
  focusTask?: number | null;
}) {
  // A task opened from a link: brought into view once the board has it.
  const focused = useRef<HTMLElement | null>(null);
  const hasFocus = focusTask !== null && tasks.some((t) => t.number === focusTask);
  useEffect(() => {
    if (hasFocus) focused.current?.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [hasFocus, focusTask]);
  const [title, setTitle] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [over, setOver] = useState<TaskStatus | null>(null);
  const lead = team.find((b) => b.role === "lead") ?? team[0];
  const run = async (f: () => Promise<unknown>) => {
    setError(null);
    try {
      await f();
      refresh();
    } catch (e) {
      setError((e as Error).message);
    }
  };
  const move = (t: BoardTask, status: TaskStatus) =>
    void run(() => updateTask(project.id, t.number, { status }));
  const onDrop = (e: React.DragEvent, status: TaskStatus) => {
    setOver(null);
    const n = Number(e.dataTransfer.getData("text/task"));
    const task = tasks.find((t) => t.number === n);
    if (task && task.status !== status) move(task, status);
  };
  return (
    <>
      {error && <p className="cv-error">{error}</p>}
      <form
        className="cv-add"
        onSubmit={(e) => {
          e.preventDefault();
          const t = title.trim();
          if (t) void run(() => createTask(project.id, { title: t })).then(() => setTitle(""));
        }}
      >
        <span aria-hidden>+</span>
        <input
          placeholder="Add a task and press Enter"
          value={title}
          onChange={(e) => setTitle(e.target.value)}
        />
      </form>
      <div className="board">
        {COLUMNS.map(({ status, label }) => {
          const here = tasks.filter((t) => t.status === status);
          return (
            <div
              key={status}
              className={cx("board-col", `c-${status}`, over === status && "over")}
              onDragOver={(e) => {
                e.preventDefault();
                setOver(status);
              }}
              onDragLeave={() => setOver(null)}
              onDrop={(e) => onDrop(e, status)}
            >
              <h3>
                {label} <span>{here.length || ""}</span>
              </h3>
              {here.map((t) => {
                const owner = team.find((b) => b.id === t.owner_bot_id);
                const late = t.due_at && Date.parse(t.due_at) < Date.now() && status !== "done";
                const stale =
                  status !== "done" && Date.now() - Date.parse(t.updated_at) > 24 * 3600_000;
                const owners: MenuItem[] = [
                  ...team.map((b) => ({
                    label: b.name,
                    checked: b.id === t.owner_bot_id,
                    onSelect: () =>
                      void run(() => updateTask(project.id, t.number, { owner_bot_id: b.id })),
                  })),
                  {
                    label: "Nobody",
                    onSelect: () => void run(() => updateTask(project.id, t.number, { unassign: true })),
                  },
                ];
                const statuses: MenuItem[] = [
                  ...COLUMNS.map((c) => ({
                    label: c.label,
                    checked: c.status === t.status,
                    onSelect: () => move(t, c.status),
                  })),
                  { label: "Cancel the task", danger: true, onSelect: () => move(t, "cancelled") },
                ];
                return (
                  <article
                    key={t.id}
                    ref={t.number === focusTask ? focused : undefined}
                    className={cx("task", t.number === focusTask && "focus")}
                    draggable
                    onDragStart={(e) => e.dataTransfer.setData("text/task", String(t.number))}
                    style={owner ? ({ "--tint": tintOf(owner) } as React.CSSProperties) : undefined}
                  >
                    <div className="task-title">{t.title}</div>
                    <div className="task-meta">
                      <span className="task-num">#{t.number}</span>
                      {t.due_at && (
                        <span className={cx("task-due", late && "late")}>
                          {late
                            ? "overdue"
                            : `due ${new Date(t.due_at).toLocaleDateString([], { month: "short", day: "numeric" })}`}
                        </span>
                      )}
                      {stale && <span className="task-due">quiet a day</span>}
                    </div>
                    <div className="task-foot">
                      <Menu
                        items={owners}
                        label={owner ? `Owner: ${owner.name}` : "Give it to someone"}
                        className="task-owner"
                        icon={
                          owner ? (
                            <>
                              <Avatar bot={owner} size={20} live />
                              <span>{owner.name}</span>
                            </>
                          ) : (
                            <span className="task-nobody">Give it to…</span>
                          )
                        }
                      />
                      <span className="grow" />
                      {lead && (
                        <button
                          type="button"
                          className="task-ask"
                          title={`Ask ${lead.name}, the lead, about it`}
                          onClick={() => onOpenBot(lead.id)}
                        >
                          Ask
                        </button>
                      )}
                      <Menu items={statuses} label="Move" className="task-more" />
                    </div>
                  </article>
                );
              })}
            </div>
          );
        })}
      </div>
    </>
  );
}

function Timeline({ projectId }: { projectId: string }) {
  const fetcher = useCallback((s: AbortSignal) => projectTimeline(projectId, s), [projectId]);
  const events = useResource(fetcher, { intervalMs: POLL_MS });
  const list = events.data?.events ?? [];
  return (
    <ol className="cv-timeline">
      {events.data && list.length === 0 && <p className="cv-muted">Nothing has happened yet.</p>}
      {list.map((e, i) => (
        <li key={i} className={`k-${e.kind}`}>
          <span className="cv-tl-dot" />
          <span className="cv-tl-text">{e.text}</span>
          <time>{ago(e.at)}</time>
        </li>
      ))}
    </ol>
  );
}

// --- how agents work --------------------------------------------------------------------------

const PRESETS: { id: PresetName; title: string; line: string }[] = [
  {
    id: "hands_off",
    title: "Hands-off",
    line: "For big projects you look in on once a day. A morning summary; only what truly needs you reaches your phone.",
  },
  {
    id: "close_watch",
    title: "Close watch",
    line: "For new or risky work. Questions come to you, you review every task, and you hear about everything.",
  },
  {
    id: "fast_team",
    title: "Fast team",
    line: "For many agents passing work back and forth. Longer chains, shorter waits, quicker follow-ups.",
  },
];

const NOTIFY_LABEL: [NotifyKind, string][] = [
  ["needs_you", "When something needs me"],
  ["blocked", "Blocked tasks"],
  ["review", "Work ready for my review"],
  ["overdue", "Overdue work"],
  ["dropped", "Requests nobody took"],
  ["task_done", "Finished tasks"],
  ["routine_failed", "Routines that failed"],
  ["agent_replies", "Agents’ replies to each other"],
];

const NUMBERS: [keyof CollabSettings, string, string][] = [
  ["max_hops", "replies between agents in one chain", ""],
  ["wait_for_busy_minutes", "minutes a request waits for a busy agent", ""],
  ["stale_after_hours", "hours before an untouched task gets a nudge", "0 turns it off"],
  ["escalate_after_minutes", "minutes before a nudge goes up to the lead", ""],
  ["max_review_rounds", "review rounds before a task is blocked", ""],
  ["daily_bot_messages", "messages each agent may send others a day", ""],
  ["helper_timeout_minutes", "minutes to wait for a helper", ""],
  ["max_queue_wait_minutes", "minutes your message waits behind an agent’s task", ""],
];

/** A project's — or the main agent's — way of working (§5): three ways first, then the
 * two choices that matter in words, what to hear about, and the numbers last. */
export function SettingsPanel({ scope }: { scope: { project: string } | { main: true } }) {
  const projectId = "project" in scope ? scope.project : null;
  const fetcher = useCallback(
    (s: AbortSignal) => (projectId ? projectSettings(projectId, s) : mainSettings(s)),
    [projectId],
  );
  const view = useResource<SettingsView>(fetcher);
  const [saved, setSaved] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  if (!view.data) return <p className="cv-muted">{view.error ?? "Loading…"}</p>;
  const s = view.data.settings;
  const save = async (
    patch: Partial<Record<keyof CollabSettings, unknown>>,
    preset?: PresetName,
  ) => {
    setError(null);
    try {
      if (projectId) await saveProjectSettings(projectId, patch, preset);
      else await saveMainSettings(patch, preset);
      setSaved(preset ? `${PRESETS.find((p) => p.id === preset)?.title} is on.` : "Saved.");
      view.refresh();
    } catch (e) {
      setError((e as Error).message);
    }
  };
  const fromOrg = (k: keyof CollabSettings) => view.data?.source[k] === "org";
  const choice = (key: "interrupt_policy" | "inner_needs_person", options: [string, string][]) => (
    <div className="cv-choice" role="radiogroup">
      {options.map(([value, words]) => (
        <button
          key={value}
          type="button"
          role="radio"
          aria-checked={s[key] === value}
          className={cx(s[key] === value && "on")}
          onClick={() => void save({ [key]: value })}
        >
          <span className="cv-radio" />
          {words}
        </button>
      ))}
    </div>
  );
  return (
    <div className="cv-settings">
      {error && <p className="cv-error">{error}</p>}
      {saved && <p className="cv-saved">{saved}</p>}
      <h2>Ways of working</h2>
      <div className="cv-presets">
        {PRESETS.map((p) => (
          <button key={p.id} type="button" className="cv-preset" onClick={() => void save({}, p.id)}>
            <strong>{p.title}</strong>
            <span>{p.line}</span>
          </button>
        ))}
      </div>
      <h2>When you write to an agent that is busy for another</h2>
      {choice("interrupt_policy", [
        ["queue", "It finishes that first, then answers you"],
        ["interrupt", "It puts that aside — kept for later — and answers you now"],
      ])}
      <h2>When it has a question while working for another agent</h2>
      {choice("inner_needs_person", [
        ["ask_asker", "It asks the agent that gave it the work"],
        ["ask_me", "It asks you"],
      ])}
      <h2>Tell me about</h2>
      <div className="cv-toggles">
        {NOTIFY_LABEL.map(([k, words]) => {
          const on = s.notify.includes(k);
          return (
            <label key={k} className={cx("cv-toggle", on && "on")}>
              <input
                type="checkbox"
                checked={on}
                onChange={() =>
                  void save({ notify: on ? s.notify.filter((n) => n !== k) : [...s.notify, k] })
                }
              />
              <span className="cv-switch" />
              {words}
            </label>
          );
        })}
        <label className="cv-digest">
          A summary instead of many notes:
          <select value={s.digest} onChange={(e) => void save({ digest: e.target.value })}>
            <option value="off">no</option>
            <option value="morning">every morning</option>
            <option value="evening">every evening</option>
          </select>
        </label>
      </div>
      <details className="cv-limits">
        <summary>Limits</summary>
        {NUMBERS.map(([k, words, hint]) => (
          <label key={k} className="cv-number">
            <input
              type="number"
              disabled={fromOrg(k)}
              defaultValue={Number(s[k] ?? 0)}
              onBlur={(e) => {
                const n = Number(e.target.value);
                if (n !== Number(s[k])) void save({ [k]: n });
              }}
            />
            <span>
              {words}
              {hint && <em> · {hint}</em>}
              {fromOrg(k) && <em> · set by your organization</em>}
            </span>
          </label>
        ))}
        <label className="cv-number">
          <input
            type="number"
            placeholder="none"
            defaultValue={s.budget_daily_cents ?? ""}
            onBlur={(e) =>
              void save({
                budget_daily_cents: e.target.value === "" ? null : Number(e.target.value),
              })
            }
          />
          <span>
            cents a day these agents may spend <em> · empty for no limit</em>
          </span>
        </label>
      </details>
    </div>
  );
}
