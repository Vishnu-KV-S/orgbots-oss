"use client";

import { XMarkIcon } from "@/components/icons";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { ErrorNotice } from "@/components/ui";
import {
  type Bot,
  type ComputerStatus,
  type SearchResult,
  resetComputer,
  searchBots,
  pushTest,
  sharedTemplate,
} from "@/lib/api/bots";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { cx } from "@/lib/cx";
import {
  AIKeysPanel,
  BillingPanel,
  ModelsPanel,
  UsagePanel,
  type SettingsTab,
  useAccess,
} from "@/features/billing";
import { isAdmin, useMe } from "../lib/me";
import { type PushState, disablePush, enablePush, pushState } from "../lib/push";
import { BotStage } from "../avatar";
import { Avatar } from "./Avatar";
import { FileLimitSetting, TwoStepSetting } from "./GeneralSettings";
import { TemplateReview } from "./Sharing";
import { XSetting } from "./XSetting";

export function Modal({
  title,
  onClose,
  children,
}: {
  title: string;
  onClose: () => void;
  children: React.ReactNode;
}) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [onClose]);
  // A dialog sits above the page's stage, so the faces in it draw on a stage of its own,
  // scrolling with it.
  const box = useRef<HTMLDivElement>(null);
  return (
    <div className="scrim" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div ref={box} className="dialog" role="dialog" aria-modal aria-label={title}>
        <BotStage scroller={box}>
          <div className="dialog-head">
            <h2>{title}</h2>
            <button type="button" className="ibtn" onClick={onClose} aria-label="Close">
              <XMarkIcon />
            </button>
          </div>
          {children}
        </BotStage>
      </div>
    </div>
  );
}

// --- command palette ----------------------------------------------------------------

interface PaletteEntry {
  key: string;
  label: string;
  hint?: string;
  bot?: Bot;
  run: () => void;
}

export function CommandPalette({
  bots,
  onClose,
  onSelectBot,
  onNew,
  onSettings,
}: {
  bots: Bot[];
  onClose: () => void;
  onSelectBot: (id: string) => void;
  onNew: () => void;
  onSettings: () => void;
}) {
  const [q, setQ] = useState("");
  const [results, setResults] = useState<SearchResult | null>(null);
  const [sel, setSel] = useState(0);
  // The palette floats over the page's stage: its faces draw on one of their own.
  const listRef = useRef<HTMLDivElement>(null);
  const input = useRef<HTMLInputElement>(null);

  useEffect(() => input.current?.focus(), []);

  useEffect(() => {
    if (q.trim().length < 2) {
      setResults(null);
      return;
    }
    const controller = new AbortController();
    const t = setTimeout(() => {
      searchBots(q.trim(), controller.signal).then(setResults, () => undefined);
    }, 180);
    return () => {
      clearTimeout(t);
      controller.abort();
    };
  }, [q]);

  const entries = useMemo<PaletteEntry[]>(() => {
    const needle = q.toLowerCase();
    const commands: PaletteEntry[] = [
      { key: "new", label: "Create new agent", hint: "Command", run: onNew },
      {
        key: "settings",
        label: "Open settings",
        hint: "Command",
        run: onSettings,
      },
      {
        key: "projects",
        label: "Open project console",
        hint: "Command",
        run: () => {
          window.location.href = "/projects";
        },
      },
    ].filter((c) => c.label.toLowerCase().includes(needle));
    const botEntries: PaletteEntry[] = bots
      .filter((b) => `${b.name} ${b.label}`.toLowerCase().includes(needle))
      .map((b) => ({
        key: `bot-${b.id}`,
        label: b.name,
        hint: b.label || "Agent",
        bot: b,
        run: () => onSelectBot(b.id),
      }));
    const messageEntries: PaletteEntry[] = (results?.messages ?? []).map((m) => ({
      key: `msg-${m.id}`,
      label: m.content
        .replace(/\*\*|`/g, "")
        .replace(/\s+/g, " ")
        .slice(0, 90),
      hint: m.bot_name,
      run: () => onSelectBot(m.bot_id),
    }));
    return [...botEntries, ...messageEntries, ...commands];
  }, [q, bots, results, onNew, onSettings, onSelectBot]);

  useEffect(() => setSel(0), [q]);

  const choose = (entry: PaletteEntry | undefined) => {
    if (!entry) return;
    onClose();
    entry.run();
  };

  return (
    <div className="scrim" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div className="palette" role="dialog" aria-modal aria-label="Search">
        <input
          ref={input}
          value={q}
          placeholder="Search agents, messages and commands…"
          onChange={(e) => setQ(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Escape") onClose();
            if (e.key === "ArrowDown") {
              e.preventDefault();
              setSel((s) => Math.min(entries.length - 1, s + 1));
            }
            if (e.key === "ArrowUp") {
              e.preventDefault();
              setSel((s) => Math.max(0, s - 1));
            }
            if (e.key === "Enter") choose(entries[sel]);
          }}
        />
        <div ref={listRef} className="palette-list" role="listbox">
          <BotStage scroller={listRef}>
          {entries.length === 0 && (
            <p className="screen-help" style={{ padding: 10 }}>
              No matches.
            </p>
          )}
          {entries.map((entry, i) => (
            <button
              key={entry.key}
              type="button"
              className={cx("popitem", i === sel && "sel")}
              onMouseEnter={() => setSel(i)}
              onClick={() => choose(entry)}
            >
              {entry.bot && <Avatar bot={entry.bot} size={22} live />}
              <span
                style={{
                  overflow: "hidden",
                  textOverflow: "ellipsis",
                  whiteSpace: "nowrap",
                }}
              >
                {entry.label}
              </span>
              <small>{entry.hint}</small>
            </button>
          ))}
          </BotStage>
        </div>
      </div>
    </div>
  );
}

// --- settings -----------------------------------------------------------------------

export type Theme = "system" | "light" | "dark";

export function applyTheme(theme: Theme) {
  const resolved =
    theme === "system"
      ? window.matchMedia("(prefers-color-scheme: light)").matches
        ? "light"
        : "dark"
      : theme;
  document.documentElement.dataset.theme = resolved;
  try {
    localStorage.setItem("theme", theme);
  } catch {
    /* storage unavailable: the choice lasts for this page only */
  }
}

function readSetting(key: string, fallback: string): string {
  try {
    return localStorage.getItem(key) ?? fallback;
  } catch {
    return fallback;
  }
}

export function notificationsEnabled(): boolean {
  return readSetting("notify", "off") === "on";
}

export function SettingsDialog({
  onClose,
  computer,
  initialTab = "general",
  returned = null,
}: {
  onClose: () => void;
  computer: ComputerStatus | null;
  /** The tab to open on (`/?settings=billing`, an "Upgrade" button). */
  initialTab?: SettingsTab;
  /** A checkout just came back (`&billing=done|cancelled`). */
  returned?: "done" | "cancelled" | null;
}) {
  const [theme, setTheme] = useState<Theme>(() => readSetting("theme", "system") as Theme);
  const [notify, setNotify] = useState(() => readSetting("notify", "off") === "on");
  const reset = useAction(() => resetComputer());
  const me = useMe();
  const access = useAccess();
  const [chosen, setTab] = useState<SettingsTab>(initialTab);
  // Billing is a hosted runtime's; models and keys are an admin's.
  const tabs: [SettingsTab, string][] = [
    ["general", "General"],
    // Everyone sees usage: an admin the organization's, anyone else their own agents'.
    ["usage", "Usage"],
    ...(isAdmin(me) ? ([["models", "Models"], ["ai", "AI providers"]] as [SettingsTab, string][]) : []),
    ...(access?.edition === "saas" ? ([["billing", "Billing"]] as [SettingsTab, string][]) : []),
  ];
  const tab = tabs.some(([k]) => k === chosen) ? chosen : "general";

  return (
    <Modal title="Settings" onClose={onClose}>
      {tabs.length > 1 && (
        <div className="seg subtabs settings-tabs" role="tablist" aria-label="Settings">
          {tabs.map(([key, label]) => (
            <button
              key={key}
              type="button"
              role="tab"
              aria-selected={tab === key}
              className={cx(tab === key && "on")}
              onClick={() => setTab(key)}
            >
              {label}
            </button>
          ))}
        </div>
      )}
      {tab === "usage" && <UsagePanel />}
      {tab === "models" && <ModelsPanel />}
      {tab === "ai" && <AIKeysPanel />}
      {tab === "billing" && <BillingPanel returned={returned} />}
      {tab === "general" && (
        <>
          <section className="dsec">
            <h3>General</h3>
            <FileLimitSetting />
          </section>

          {me !== null && (
            <section className="dsec">
              <h3>Security</h3>
              <TwoStepSetting />
            </section>
          )}

          <section className="dsec">
            <h3>Appearance</h3>
            <div className="seg" role="radiogroup" aria-label="Theme">
              {(["system", "light", "dark"] as Theme[]).map((t) => (
                <button
                  key={t}
                  type="button"
                  className={cx(theme === t && "on")}
                  onClick={() => {
                    setTheme(t);
                    applyTheme(t);
                  }}
                >
                  {t[0].toUpperCase() + t.slice(1)}
                </button>
              ))}
            </div>
          </section>

          <section className="dsec">
            <h3>Notifications</h3>
            <label
              style={{
                display: "flex",
                gap: 8,
                alignItems: "center",
                fontSize: 13,
              }}
            >
              <input
                type="checkbox"
                checked={notify}
                onChange={async (e) => {
                  const on = e.target.checked;
                  if (on && "Notification" in window && Notification.permission === "default") {
                    await Notification.requestPermission();
                  }
                  setNotify(on);
                  try {
                    localStorage.setItem("notify", on ? "on" : "off");
                  } catch {
                    /* ignore */
                  }
                }}
              />
              Notify me when an agent replies or needs attention while this tab is in the background
            </label>
            <PushSetting />
          </section>

          <section className="dsec">
            <h3>Tag on X</h3>
            <XSetting />
          </section>

          <section className="dsec">
            <h3>Cloud computer</h3>
            <dl className="kv">
              <dt>Status</dt>
              <dd>
                {computer?.reachable
                  ? "Running"
                  : computer?.stopped
                    ? "Asleep — starts when an agent needs it"
                    : "Not reachable"}
              </dd>
              <dt>Browser</dt>
              <dd>
                {computer?.engine === "desktop"
                  ? "Google Chrome on a Linux desktop"
                  : computer?.engine === "playwright"
                    ? "Built-in Chromium (no desktop)"
                    : "—"}
              </dd>
              <dt>Machine</dt>
              <dd>{computer?.url ?? "—"}</dd>
              <dt>Screens</dt>
              <dd>{computer?.screens?.length ?? 0} open</dd>
            </dl>
            <p className="screen-help">
              {me
                ? "You have a cloud computer of your own: every agent you keep private works on it, and nobody else can reach it. Each project has its own sign-ins, cookies and files on it, so a project's agents never use another project's accounts. An agent you share with your team works on the team's computer instead, so sharing never shares your sign-ins. Each agent has its own screen. Recover restarts your computer's browsers; sign-ins survive."
                : "You have a cloud computer of your own — nobody else's agents can reach it — and each agent has its own screen. Recover restarts its browser; sign-ins survive."}
            </p>
            {reset.error && <ErrorNotice>{reset.error}</ErrorNotice>}
            <div className="control-row">
              <button
                type="button"
                className="pbtn"
                disabled={reset.pending || !computer?.reachable}
                onClick={() => void reset.run()}
              >
                {reset.pending ? "Restarting…" : "Recover computer"}
              </button>
              {computer?.reachable && computer.desktop_url && (
                <a className="pbtn" href={computer.desktop_url} target="_blank" rel="noreferrer">
                  Open the desktop ↗
                </a>
              )}
              {reset.result !== null && !reset.pending && (
                <span className="screen-help">Restarted.</span>
              )}
            </div>
          </section>

          <section className="dsec">
            <h3>Model</h3>
            <p className="screen-help" style={{ marginTop: 0 }}>
              Agents run on DeepSeek (<code>deepseek-v4-pro</code> for each step). Every run is admitted,
              budgeted and audited by the runtime like any company run.
            </p>
          </section>
        </>
      )}
    </Modal>
  );
}

// --- delete -------------------------------------------------------------------------

/** Every bot under `bot`, at any depth. */
export function helpersOf(bot: Bot, all: Bot[]): Bot[] {
  const out: Bot[] = [];
  const walk = (id: string) => {
    for (const b of all) {
      if (b.parent_bot_id === id && !out.includes(b)) {
        out.push(b);
        walk(b.id);
      }
    }
  };
  walk(bot.id);
  return out;
}

/**
 * Deleting a bot that has helpers is a choice, never a default: take the helpers
 * with it, or keep them — they move up a level and carry on with their memory,
 * conversations and routines intact.
 */
export function DeleteBotDialog({
  bot,
  bots,
  onClose,
  onDelete,
}: {
  bot: Bot;
  bots: Bot[];
  onClose: () => void;
  onDelete: (withHelpers: boolean) => Promise<void>;
}) {
  const helpers = helpersOf(bot, bots);
  const direct = helpers.filter((h) => h.parent_bot_id === bot.id);
  const parent = bots.find((b) => b.id === bot.parent_bot_id);
  // A team's files go with its last bot; helpers that stay keep them.
  const team = bots.filter((b) => b.team_id === bot.team_id);
  const doomed = new Set([bot.id, ...helpers.map((h) => h.id)]);
  const takesFilesAlone = team.every((b) => b.id === bot.id);
  const takesFilesWithHelpers = team.every((b) => doomed.has(b.id));
  const remove = useAction((withHelpers: boolean) => onDelete(withHelpers));
  const names = (list: Bot[]) =>
    list.length <= 3
      ? list.map((h) => h.name).join(", ")
      : `${list
          .slice(0, 3)
          .map((h) => h.name)
          .join(", ")} and ${list.length - 3} more`;

  return (
    <Modal title={`Delete ${bot.name}?`} onClose={onClose}>
      <p className="screen-help" style={{ marginTop: 0 }}>
        {bot.name}&apos;s conversation and memory will be deleted
        {takesFilesAlone && ", and so will the files its team shares"}. This cannot be undone.
        {helpers.length > 0 &&
          ` It has ${helpers.length} helper agent${helpers.length === 1 ? "" : "s"} under it — what should happen to ${helpers.length === 1 ? "it" : "them"}?`}
      </p>
      {helpers.length > 0 ? (
        <div className="choice-list">
          <button
            type="button"
            className="choice"
            disabled={remove.pending}
            onClick={() => void remove.run(false)}
          >
            <strong>Delete only {bot.name}</strong>
            <span>
              Keep {names(direct)} — {direct.length === 1 ? "it moves" : "they move"} up to{" "}
              {parent ? `${parent.name}` : "the top level"} and keep
              {direct.length === 1 ? "s" : ""} {direct.length === 1 ? "its" : "their"} memory and
              conversations, and the team&apos;s files.
            </span>
          </button>
          <button
            type="button"
            className="choice danger"
            disabled={remove.pending}
            onClick={() => void remove.run(true)}
          >
            <strong>
              Delete {bot.name} and{" "}
              {helpers.length === 1 ? "its helper" : `all ${helpers.length} helpers`}
            </strong>
            <span>
              Also deletes {names(helpers)}
              {takesFilesWithHelpers && " and the files the team shares"}.
            </span>
          </button>
          <button
            type="button"
            className="pbtn"
            style={{ alignSelf: "flex-end" }}
            onClick={onClose}
          >
            Cancel
          </button>
        </div>
      ) : (
        <div className="form-actions">
          <button type="button" className="pbtn" onClick={onClose}>
            Cancel
          </button>
          <button
            type="button"
            className="pbtn primary"
            disabled={remove.pending}
            onClick={() => void remove.run(false)}
          >
            Delete agent
          </button>
        </div>
      )}
      {remove.error && <ErrorNotice>{remove.error}</ErrorNotice>}
    </Modal>
  );
}

/** Push to this device — notifications that arrive with the app closed. */
function PushSetting() {
  const [state, setState] = useState<PushState | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [tested, setTested] = useState(false);
  useEffect(() => {
    void pushState().then(setState, () => setState("unsupported"));
  }, []);
  if (state === null) return null;
  const toggle = async () => {
    setBusy(true);
    setError(null);
    try {
      setState(state === "on" ? await disablePush() : await enablePush());
    } catch (cause) {
      setError((cause as Error).message);
    } finally {
      setBusy(false);
    }
  };
  return (
    <div style={{ marginTop: 10 }}>
      <label style={{ display: "flex", gap: 8, alignItems: "center", fontSize: 13 }}>
        <input
          type="checkbox"
          checked={state === "on"}
          disabled={busy || state === "unsupported" || state === "denied"}
          onChange={() => void toggle()}
        />
        Push to this device, even when the app is closed
      </label>
      <p className="screen-help" style={{ margin: "4px 0 0 24px" }}>
        {state === "unsupported"
          ? "This browser cannot receive pushes. Install the app (from the browser's menu) or use Chrome, Edge or Firefox."
          : state === "denied"
            ? "Notifications are blocked for this site in the browser's settings."
            : "Replies, questions, approvals and sign-in requests. Install the app from the browser's menu to get its own window and icon."}
      </p>
      {state === "on" && (
        <button
          type="button"
          className="linklike"
          style={{ marginLeft: 24 }}
          onClick={() => void pushTest().then(() => setTested(true))}
        >
          {tested ? "Sent — it arrives within a few seconds" : "Send a test"}
        </button>
      )}
      {error && <ErrorNotice>{error}</ErrorNotice>}
    </div>
  );
}

/** `/?template=…` — a link someone shared: review it, then make your own bot from it. */
export function SharedTemplateDialog({
  token,
  onClose,
  onCreated,
}: {
  token: string;
  onClose: () => void;
  onCreated: (bot: Bot) => void;
}) {
  const fetcher = useCallback((signal: AbortSignal) => sharedTemplate(token, signal), [token]);
  const shared = useResource(fetcher);
  return (
    <Modal title="Create an agent from a shared template" onClose={onClose}>
      {shared.error && <ErrorNotice>{shared.error}</ErrorNotice>}
      {shared.loading && <p className="screen-help">Loading the template…</p>}
      {shared.data && (
        <>
          <p className="screen-help" style={{ marginTop: 0 }}>
            Someone shared this agent&apos;s setup. Read what it will do, then create your own.
            It&apos;s yours to change, and nothing you do with it goes back to them.
          </p>
          <TemplateReview
            preview={shared.data}
            source={{ token }}
            onCreated={onCreated}
            onCancel={onClose}
          />
        </>
      )}
    </Modal>
  );
}
