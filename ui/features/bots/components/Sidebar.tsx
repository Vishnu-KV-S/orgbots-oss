"use client";

import {
  AgentIcon,
  MagnifyingGlassIcon,
  PencilSquareIcon,
  PlusIcon,
  ProjectIcon,
  UserGroupIcon,
  XMarkIcon,
} from "@/components/icons";
import { ChevronRightIcon, StarIcon } from "@/components/icons/solid";
import { useEffect, useRef, useState } from "react";
import type { Bot, ComputerStatus, Group, Me, Project } from "@/lib/api/bots";
import type { AgentRequest, InboxItem } from "@/lib/api/collab";
import { cx } from "@/lib/cx";
import { timeAgo } from "../lib/text";
import { type ChatLine, asksPerson, chatLine, groupLine, orderChats, waitingIn } from "../lib/chats";
import { BotStage, moodOfBot } from "../avatar";
import { AccountMenu } from "./AccountMenu";
import { Avatar } from "./Avatar";
import { Menu, type MenuItem } from "./Menu";

/** What a project's menu offers. */
export type ProjectAction = "agent" | "group" | "bring" | "edit" | "overview";

export interface BotCommands {
  edit: (bot: Bot) => void;
  duplicate: (bot: Bot) => void;
  togglePin: (bot: Bot) => void;
  toggleHidden: (bot: Bot) => void;
  toggleRead: (bot: Bot) => void;
  remove: (bot: Bot) => void;
  /** Carry on a turn that stopped (the Inbox's Continue or Retry). */
  resume: (item: InboxItem) => void;
}

/** One status per bot, in this order: needs you › working for whom › working › queued ›
 * checks back › idle (then the last message). */
export function statusLine(bot: Bot): string | null {
  if (bot.needs_attention) return "Needs you";
  if (bot.working && bot.working_for) return `Working for ${bot.working_for}`;
  if (bot.working) return "Working…";
  if (bot.queued) return `Queued (${bot.queued})`;
  if (bot.next_check_at) {
    const at = new Date(bot.next_check_at);
    return `Checks back ${at.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}`;
  }
  return null;
}

/** One agent's chat: its face, name, time, what waits in it, and its one line. */
function BotRow({
  bot,
  line,
  waiting,
  active,
  onSelect,
  commands,
}: {
  bot: Bot;
  line: ChatLine;
  /** How many things in this chat wait on the person. */
  waiting: number;
  active: boolean;
  onSelect: () => void;
  commands: BotCommands;
}) {
  const items: MenuItem[] = [
    ...(line.stopped ? [{ label: "Resume", onSelect: () => commands.resume(line.stopped!) }] : []),
    { label: "Edit profile", onSelect: () => commands.edit(bot) },
    { label: "Duplicate", onSelect: () => commands.duplicate(bot) },
    { label: bot.pinned ? "Unpin" : "Pin", onSelect: () => commands.togglePin(bot) },
    { label: bot.hidden ? "Unhide" : "Hide", onSelect: () => commands.toggleHidden(bot) },
    {
      label: bot.unread ? "Mark as read" : "Mark as unread",
      onSelect: () => commands.toggleRead(bot),
    },
    { label: "Delete…", onSelect: () => commands.remove(bot), danger: true },
  ];
  const at = bot.last_message?.created_at;
  return (
    // Not `role="button"` on the row: that would make the menu inside it presentational,
    // unreachable by keyboard and by a screen reader. The row is a plain container;
    // selecting is its own button, and the click anywhere else is a pointer convenience.
    <div
      className={cx("brow", "chat-row", active && "active", (bot.unread || waiting > 0) && "unread")}
      onClick={onSelect}
    >
      <button
        type="button"
        className="brow-hit"
        aria-current={active ? "true" : undefined}
        onClick={(e) => {
          e.stopPropagation();
          onSelect();
        }}
      >
        <Avatar bot={bot} mood={moodOfBot(bot)} size={40} live />
        <div className="brow-main">
          <div className="brow-name">
            <span className="chat-name">{bot.name}</span>
            {bot.pinned && (
              <span className="pin" title="Pinned">
                <StarIcon />
              </span>
            )}
            {bot.visibility === "team" && bot.owner_member_id && (
              <span className="team-chip" title="Shared with your team">
                team
              </span>
            )}
            {at && <time className="chat-time">{timeAgo(at)}</time>}
          </div>
          <div className={cx("brow-sub", `chat-line t-${line.tone}`, line.tone === "live" && "shimmer")}>
            {line.text}
          </div>
        </div>
      </button>
      <div className="brow-marks">
        {waiting > 0 ? (
          <span className="mark-attention" title={`${waiting} waiting on you`}>
            {waiting}
          </span>
        ) : bot.unread ? (
          <span className="mark-unread" title="Unread" />
        ) : null}
        <Menu items={items} label={`${bot.name} menu`} />
      </div>
    </div>
  );
}

function GroupRow({
  group,
  bots,
  active,
  onSelect,
}: {
  group: Group;
  bots: Bot[];
  active: boolean;
  onSelect: () => void;
}) {
  const last = group.last_message;
  const working = group.members.some((m) => m.working);
  return (
    <div className={cx("brow", "chat-row", active && "active", group.unread && "unread")}>
      <button
        type="button"
        className="brow-hit"
        aria-current={active ? "true" : undefined}
        onClick={onSelect}
      >
        <span className="group-stack" aria-hidden>
          {group.members.slice(0, 3).map((m) => {
            const bot = bots.find((b) => b.id === m.id);
            return bot ? <Avatar key={m.id} bot={bot} size={22} live /> : null;
          })}
        </span>
        <div className="brow-main">
          <div className="brow-name">
            <span className="chat-name"># {group.name}</span>
            <time className="chat-time">{timeAgo(last?.created_at ?? group.updated_at)}</time>
          </div>
          <div className={cx("brow-sub", "chat-line", working && "shimmer")}>{groupLine(group)}</div>
        </div>
      </button>
      <div className="brow-marks">{group.unread && <span className="mark-unread" title="Unread" />}</div>
    </div>
  );
}

/** Which folded sections of the list are open, kept across visits. */
const OPEN_KEY = "aor.sidebar.open";

type Chat = ReturnType<typeof orderChats>[number];

/** The ordered chats, in the sidebar's sections; each keeps the order it came in. */
function splitChats(chats: Chat[]) {
  const mains: Chat[] = [];
  const groups: Chat[] = [];
  const own: Chat[] = [];
  const helpers: Chat[] = [];
  const byProject = new Map<string, Chat[]>();
  for (const c of chats) {
    if (c.kind === "group") {
      groups.push(c);
      continue;
    }
    const b = c.bot;
    if (b.kind === "main" && !b.parent_bot_id) mains.push(c);
    else if (b.project_id) byProject.set(b.project_id, [...(byProject.get(b.project_id) ?? []), c]);
    else if (b.parent_bot_id) helpers.push(c);
    else own.push(c);
  }
  return { mains, groups, own, helpers, byProject };
}

/** What a folded section shows of the chats in it: how many things wait on the person,
 * or a dot when something is only unread. */
function FolderMarks({ entries, inbox }: { entries: Chat[]; inbox: InboxItem[] }) {
  const bots = entries.flatMap((e) => (e.kind === "bot" ? [e.bot] : []));
  const waiting = bots.reduce((n, b) => n + waitingIn(b, inbox).length, 0);
  if (waiting > 0)
    return (
      <span className="mark-attention" title={`${waiting} waiting on you`}>
        {waiting}
      </span>
    );
  if (bots.some((b) => b.unread)) return <span className="mark-unread" title="Unread" />;
  if (bots.some((b) => b.working)) return <span className="status-dot ok" title="Working" />;
  return null;
}

/**
 * The home page's list, laid out like a messaging app's: what needs the person at the
 * top, then one list of chats — the main agent pinned first, then every other agent and
 * group, the newest message first. Projects keep their own place below.
 */
export function Sidebar({
  bots,
  selectedId,
  onSelect,
  onNew,
  onSearch,
  onSettings,
  commands,
  computer,
  error,
  groups,
  selectedGroupId,
  onSelectGroup,
  onNewGroup,
  me = null,
  onTeam,
  onSignOut,
  projects = null,
  onNewProject,
  onProject,
  edge,
  inbox = [],
  requests = [],
  attention = 0,
  onInbox,
  onAgents,
  view = null,
}: {
  bots: Bot[] | null;
  selectedId: string | null;
  onSelect: (id: string) => void;
  onNew: () => void;
  onSearch: () => void;
  onSettings: () => void;
  commands: BotCommands;
  computer: ComputerStatus | null;
  error: string | null;
  groups: Group[] | null;
  selectedGroupId: string | null;
  onSelectGroup: (id: string) => void;
  onNewGroup: () => void;
  /** Signed in, with members; null without them. */
  me?: Me | null;
  onTeam?: () => void;
  onSignOut?: () => void;
  projects?: Project[] | null;
  onNewProject?: () => void;
  onProject?: (project: Project, action: ProjectAction) => void;
  /** On the sidebar's right edge: the handle that resizes it. */
  edge?: React.ReactNode;
  /** Everything that needs the person (the Inbox), for the strip and each chat's line. */
  inbox?: InboxItem[];
  /** Asks between agents, for how long one has been working for another. */
  requests?: AgentRequest[];
  /** Problems the Agents page lists, for its badge. */
  attention?: number;
  /** Open the Inbox, as a sheet over the chat. */
  onInbox?: () => void;
  /** Open the Agents page. */
  onAgents?: () => void;
  /** The page open in place of a conversation, if one is. */
  view?: "agents" | "project" | null;
}) {
  const [showHidden, setShowHidden] = useState(false);
  const list = useRef<HTMLElement>(null);
  // Typing in the search box narrows the list to what matches, in place; searching
  // messages is still the palette's (⌘K).
  const [query, setQuery] = useState("");
  const q = query.trim().toLowerCase();
  // "Working for X · 2m" moves on by the minute without a poll.
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const t = setInterval(() => setNow(Date.now()), 30_000);
    return () => clearInterval(t);
  }, []);

  const visible = (bots ?? []).filter((b) => showHidden || !b.hidden || b.id === selectedId);
  const hiddenCount = (bots ?? []).filter((b) => b.hidden).length;
  const projectName = (id: string | null | undefined) => projects?.find((p) => p.id === id)?.name;
  const matches = (...texts: (string | null | undefined)[]) =>
    texts.some((t) => t?.toLowerCase().includes(q));
  const chats = orderChats(
    q
      ? (bots ?? []).filter((b) => matches(b.name, b.label, b.description, projectName(b.project_id)))
      : visible,
    q
      ? (groups ?? []).filter((g) => matches(g.name, ...g.members.map((m) => m.name)))
      : (groups ?? []),
  );
  // What waits on the person in their chats; the Agents page's problems have its badge.
  const waitingCount = inbox.filter(asksPerson).length;

  // The home list in sections: the main agent first, then group chats, the person's own
  // agents, each project's agents folded under the project, and helpers folded away.
  const sections = splitChats(chats);
  const [openKeys, setOpenKeys] = useState<string[]>([]);
  useEffect(() => {
    try {
      setOpenKeys(JSON.parse(localStorage.getItem(OPEN_KEY) ?? "[]") as string[]);
    } catch {
      // Nothing kept, or something unreadable: everything folded.
    }
  }, []);
  const isOpen = (key: string) => openKeys.includes(key);
  const toggle = (key: string) =>
    setOpenKeys((keys) => {
      const next = keys.includes(key) ? keys.filter((k) => k !== key) : [...keys, key];
      localStorage.setItem(OPEN_KEY, JSON.stringify(next));
      return next;
    });
  const isActive = (entry: (typeof chats)[number]) =>
    entry.kind === "bot"
      ? entry.bot.id === selectedId && view === null && !selectedGroupId
      : entry.group.id === selectedGroupId && view === null;
  const helpersOpen = isOpen("helpers") || sections.helpers.some(isActive);

  const row = (entry: (typeof chats)[number]) =>
    entry.kind === "bot" ? (
      <BotRow
        key={entry.bot.id}
        bot={entry.bot}
        line={chatLine(entry.bot, inbox, requests, now)}
        waiting={waitingIn(entry.bot, inbox).length}
        active={entry.bot.id === selectedId && view === null && !selectedGroupId}
        onSelect={() => onSelect(entry.bot.id)}
        commands={commands}
      />
    ) : (
      <GroupRow
        key={entry.group.id}
        group={entry.group}
        bots={bots ?? []}
        active={entry.group.id === selectedGroupId && view === null}
        onSelect={() => onSelectGroup(entry.group.id)}
      />
    );

  return (
    <aside className="bside">
      <div className="bside-head">
        <div className="bside-title">
          <span className="bside-mark" aria-hidden>
            <span className="dot" />
          </span>
          <span className="bside-name">Chats</span>
        </div>
        <span style={{ flex: 1 }} />
        <Menu
          items={[
            { label: "New main agent", onSelect: onNew },
            ...((bots?.length ?? 0) >= 2 ? [{ label: "New group chat", onSelect: onNewGroup }] : []),
          ]}
          label="New chat"
          className="bside-new"
          icon={<PencilSquareIcon />}
        />
      </div>
      <label className="bside-search">
        <MagnifyingGlassIcon />
        <input
          className="grow"
          type="search"
          value={query}
          placeholder="Search chats"
          aria-label="Search chats"
          onChange={(e) => setQuery(e.target.value)}
          onKeyDown={(e) => {
            if (e.key !== "Escape") return;
            setQuery("");
            e.currentTarget.blur();
          }}
        />
        {query ? (
          <button
            type="button"
            className="bside-search-clear"
            aria-label="Clear search"
            onClick={() => setQuery("")}
          >
            <XMarkIcon />
          </button>
        ) : (
          <kbd>⌘K</kbd>
        )}
      </label>

      {/* The list's heads draw on a stage inside it, so they scroll with their rows and
          are clipped by it — on the app's fixed stage they drew over the header. */}
      <nav ref={list} className="bside-list" aria-label="Chats">
        <BotStage scroller={list}>
          {q ? (
            <>
              {chats.map(row)}
              {chats.length === 0 && (
                <p className="brow-sub" style={{ padding: "8px 10px", whiteSpace: "normal" }}>
                  No chats match “{query.trim()}”.
                </p>
              )}
              <button type="button" className="bside-link" style={{ marginTop: 6 }} onClick={onSearch}>
                <span className="bside-ico">
                  <MagnifyingGlassIcon />
                </span>{" "}
                Search messages too
              </button>
            </>
          ) : (
            <>
              {waitingCount > 0 && onInbox && (
                <button type="button" className="needs-strip" onClick={onInbox}>
                  <span className="needs-dot" aria-hidden />
                  <span className="grow">Needs you · {waitingCount}</span>
                  <ChevronRightIcon aria-hidden />
                </button>
              )}
              {onAgents && (
                <button
                  type="button"
                  className={cx("bside-link", "bside-nav", view === "agents" && "active")}
                  onClick={onAgents}
                >
                  <span className="bside-ico">
                    <AgentIcon />
                  </span>
                  <span className="grow">Agents</span>
                  {attention > 0 && <span className="bside-count attention">{attention}</span>}
                </button>
              )}
              {error && !bots && (
                <p className="brow-sub" style={{ padding: 8 }}>
                  API unreachable
                </p>
              )}
              {bots && bots.length === 0 && (
                <p className="brow-sub" style={{ padding: 8, whiteSpace: "normal" }}>
                  No agents yet. Create one to get started.
                </p>
              )}
              {sections.mains.length > 0 && (
                <div className="bside-group">Main agent{sections.mains.length === 1 ? "" : "s"}</div>
              )}
              {sections.mains.map(row)}
              {sections.groups.length > 0 && <div className="bside-group">Groups</div>}
              {sections.groups.map(row)}
              {sections.own.length > 0 && <div className="bside-group">Agents</div>}
              {sections.own.map(row)}

              <div className="bside-group bside-group-row">
                Projects
                {onNewProject && (
                  <button
                    type="button"
                    className="ibtn"
                    onClick={onNewProject}
                    title="Gather agent teams around one piece of work"
                    aria-label="New project"
                  >
                    <PlusIcon />
                  </button>
                )}
              </div>
              {projects && projects.length === 0 && (
                <p className="brow-sub" style={{ padding: "2px 10px", whiteSpace: "normal" }}>
                  A project holds its own agents, board and group chats.
                </p>
              )}
              {(projects ?? []).map((p) => {
                const items: MenuItem[] = [
                  { label: "Overview & board", onSelect: () => onProject?.(p, "overview") },
                  { label: "New project agent", onSelect: () => onProject?.(p, "agent") },
                  { label: "New group chat", onSelect: () => onProject?.(p, "group") },
                  { label: "Bring in existing agents", onSelect: () => onProject?.(p, "bring") },
                  { label: "Edit project", onSelect: () => onProject?.(p, "edit") },
                ];
                const members = sections.byProject.get(p.id) ?? [];
                const expanded = isOpen(`p:${p.id}`) || members.some((e) => isActive(e));
                return (
                  <div key={p.id} className="bside-folder">
                    <div className="brow project-row">
                      <button
                        type="button"
                        className="folder-toggle"
                        aria-expanded={expanded}
                        aria-label={expanded ? `Fold ${p.name}'s agents` : `Show ${p.name}'s agents`}
                        onClick={() => toggle(`p:${p.id}`)}
                        disabled={members.length === 0}
                      >
                        <ChevronRightIcon className={cx("folder-caret", expanded && "open")} />
                      </button>
                      <button
                        type="button"
                        className="brow-hit"
                        onClick={() => onProject?.(p, "overview")}
                        title={p.description || p.name}
                      >
                        <span className="bside-ico">
                          <ProjectIcon />
                        </span>
                        <div className="brow-main">
                          <div className="brow-name">{p.name}</div>
                          <div className="brow-sub">
                            {p.bots.length === 0
                              ? "No agents yet"
                              : `${p.bots.length} agent${p.bots.length === 1 ? "" : "s"}`}
                            {p.groups.length > 0
                              ? ` · ${p.groups.length} group${p.groups.length === 1 ? "" : "s"}`
                              : ""}
                          </div>
                        </div>
                      </button>
                      <div className="brow-marks">
                        {!expanded && <FolderMarks entries={members} inbox={inbox} />}
                        <Menu items={items} label={`${p.name} menu`} />
                      </div>
                    </div>
                    {expanded && <div className="folder-rows">{members.map(row)}</div>}
                  </div>
                );
              })}

              {sections.helpers.length > 0 && (
                <div className="bside-folder">
                  <div className="brow project-row">
                    <button
                      type="button"
                      className="folder-toggle"
                      aria-expanded={helpersOpen}
                      aria-label={helpersOpen ? "Fold helpers" : "Show helpers"}
                      onClick={() => toggle("helpers")}
                    >
                      <ChevronRightIcon className={cx("folder-caret", helpersOpen && "open")} />
                    </button>
                    <button type="button" className="brow-hit" onClick={() => toggle("helpers")}>
                      <span className="bside-ico">
                        <UserGroupIcon />
                      </span>
                      <div className="brow-main">
                        <div className="brow-name">Helpers</div>
                        <div className="brow-sub">
                          {sections.helpers.length} helper{sections.helpers.length === 1 ? "" : "s"} of
                          your agents
                        </div>
                      </div>
                    </button>
                    <div className="brow-marks">
                      {!helpersOpen && <FolderMarks entries={sections.helpers} inbox={inbox} />}
                    </div>
                  </div>
                  {helpersOpen && <div className="folder-rows">{sections.helpers.map(row)}</div>}
                </div>
              )}

              {hiddenCount > 0 && (
                <button
                  type="button"
                  className="bside-link"
                  style={{ marginTop: 6 }}
                  onClick={() => setShowHidden((s) => !s)}
                >
                  {showHidden ? "Hide hidden agents" : `Show ${hiddenCount} hidden`}
                </button>
              )}
            </>
          )}
        </BotStage>
      </nav>

      <div className="bside-foot">
        <AccountMenu
          me={me}
          computer={computer}
          onSettings={onSettings}
          onTeam={onTeam}
          onSignOut={onSignOut}
        />
      </div>
      {edge}
    </aside>
  );
}
