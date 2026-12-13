"use client";

import {
  AgentIcon,
  ArrowLeftIcon,
  ChatIcon,
  FolderIcon,
  GaugeIcon,
  MapIcon,
  ProjectIcon,
  StopCircleIcon,
} from "@/components/icons";
import { ChevronRightIcon } from "@/components/icons/solid";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { AgentsPage, ProjectOverview } from "@/features/bots/components/CollabViews";
import { DeleteBotDialog } from "@/features/bots/components/Dialogs";
import { DetailsPane } from "@/features/bots/components/DetailsPane";
import { Avatar } from "@/features/bots/components/Avatar";
import { BotStage, moodOfBot } from "@/features/bots/avatar";
import { statusLine } from "@/features/bots/components/Sidebar";
import {
  type Bot,
  deleteBot,
  duplicateBot,
  listBots,
  listProjects,
  stopBot,
} from "@/lib/api/bots";
import { type AgentRequest, type InboxItem, listInbox, listRequests } from "@/lib/api/collab";
import { cx } from "@/lib/cx";
import { useResource } from "@/lib/hooks/useResource";
import { LiveMap } from "./LiveMap";
import { type TreeNode, agentsIn, buildTree } from "./tree";

const POLL_MS = 4000;

/** What the right-hand side shows: everyone's work, one project, or one agent. */
type Selection =
  | { kind: "overview" }
  | { kind: "map" }
  | { kind: "project"; id: string; task?: number }
  | { kind: "agent"; id: string };

function selectionFrom(params: URLSearchParams): Selection {
  const project = params.get("project");
  if (project) {
    const task = Number(params.get("task"));
    return { kind: "project", id: project, task: task > 0 ? task : undefined };
  }
  const agent = params.get("agent");
  if (agent) return { kind: "agent", id: agent };
  return params.get("view") === "map" ? { kind: "map" } : { kind: "overview" };
}

/**
 * The Project console: the whole organization as a tree — the main agent, its
 * projects, each project's lead and team, every agent's helpers — beside the same pages
 * the workspace has for them: everyone's asks and what needs attention, a project's
 * board, agents, timeline and settings, an agent's brief, routines, skills and memory.
 * It reads and does exactly what those pages do; nothing here is a second way of
 * changing an agent.
 */
export function ProjectConsole() {
  const router = useRouter();
  const params = useSearchParams();
  const [selection, setSelection] = useState<Selection>(() => selectionFrom(params));
  // The tree's heads draw on a stage inside it, so they scroll with their rows.
  const treeRef = useRef<HTMLElement>(null);
  useEffect(() => setSelection(selectionFrom(params)), [params]);

  const bots = useResource(listBots, { intervalMs: POLL_MS });
  const projects = useResource(listProjects, { intervalMs: POLL_MS });
  const inbox = useResource(listInbox, { intervalMs: POLL_MS });
  const requestsFetcher = useCallback((s: AbortSignal) => listRequests({}, s), []);
  const requests = useResource(requestsFetcher, { intervalMs: POLL_MS });

  const all = bots.data?.bots ?? [];
  const projectList = projects.data?.projects ?? [];
  const items = inbox.data?.items ?? [];
  const asks = requests.data?.requests ?? [];
  const tree = useMemo(() => buildTree(all, projectList), [all, projectList]);

  // A copy just made opens once the list has it, not before (it would read as gone).
  const [awaiting, setAwaiting] = useState<string | null>(null);
  useEffect(() => {
    if (awaiting && all.some((b) => b.id === awaiting)) {
      setAwaiting(null);
      select({ kind: "agent", id: awaiting });
    }
    // `select` is stable enough for this: it only writes the URL and the selection.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [awaiting, all]);

  const select = (next: Selection) => {
    setSelection(next);
    const q = new URLSearchParams();
    if (next.kind === "project") {
      q.set("project", next.id);
      if (next.task) q.set("task", String(next.task));
    } else if (next.kind === "agent") q.set("agent", next.id);
    else if (next.kind === "map") q.set("view", "map");
    // `toString`, not `size`: older Safari and Chrome have no `size`, and would always
    // land on the bare page — and the effect above would undo the pick.
    const query = q.toString();
    router.replace(query ? `/projects?${query}` : "/projects", { scroll: false });
  };

  const visible = all.filter((b) => !b.hidden);
  const working = visible.filter((b) => b.working).length;
  const needs = items.length;
  const live = asks.filter((r) => r.open).length;

  const agent = selection.kind === "agent" ? all.find((b) => b.id === selection.id) : undefined;
  const project =
    selection.kind === "project" ? projectList.find((p) => p.id === selection.id) : undefined;

  return (
    <BotStage>
      <div className={cx("pcon", selection.kind === "map" && "rail")}>
        <aside className="pcon-side">
          <div className="pcon-head">
            <Link href="/" className="pcon-back" title="Back to your chats" aria-label="Back to your chats">
              <ArrowLeftIcon />
            </Link>
            <div className="grow">
              <div className="pcon-title">Project console</div>
              <div className="pcon-sub">
                {projectList.length} project{projectList.length === 1 ? "" : "s"} · {visible.length} agent
                {visible.length === 1 ? "" : "s"}
                {working > 0 && ` · ${working} working`}
              </div>
            </div>
          </div>

          <button
            type="button"
            className={cx("pcon-overview", selection.kind === "overview" && "on")}
            onClick={() => select({ kind: "overview" })}
            title="Everyone's work"
          >
            <span className="pcon-ico">
              <GaugeIcon />
            </span>
            <span className="grow">Everyone&apos;s work</span>
            {live > 0 && <span className="pcon-pill">{live} live</span>}
            {needs > 0 && <span className="mark-attention">{needs}</span>}
          </button>
          <button
            type="button"
            className={cx("pcon-overview", selection.kind === "map" && "on")}
            onClick={() => select({ kind: "map" })}
            title="Live map"
          >
            <span className="pcon-ico">
              <MapIcon />
            </span>
            <span className="grow">Live map</span>
            {working > 0 && <span className="pcon-pill">{working} working</span>}
          </button>

          <nav ref={treeRef} className="pcon-tree" aria-label="Agents and projects">
            <BotStage scroller={treeRef}>
            {bots.error && !bots.data && <p className="pcon-empty">Can&apos;t reach the server.</p>}
            {bots.data && (
              <ul className="tree" role="tree">
                <TreeItem
                  node={tree}
                  selection={selection}
                  inbox={items}
                  onSelect={select}
                  depth={0}
                />
              </ul>
            )}
            </BotStage>
          </nav>
        </aside>

        <main className="pcon-main">
          {selection.kind === "overview" && (
            <AgentsPage
              bots={all}
              projects={projectList}
              inbox={items}
              onOpenBot={(id) => select({ kind: "agent", id })}
              onOpenProject={(id) => select({ kind: "project", id })}
              onOpenTask={(id, task) => select({ kind: "project", id, task })}
              onInboxChanged={inbox.refresh}
            />
          )}
          {selection.kind === "map" && bots.data && (
            <LiveMap
              tree={tree}
              bots={all}
              asks={asks}
              inbox={items}
              onOpen={(s) => select(s)}
              onChanged={() => {
                bots.refresh();
                requests.refresh();
                inbox.refresh();
              }}
              ready={Boolean(bots.data && requests.data && inbox.data)}
            />
          )}
          {selection.kind === "project" && project && (
            <ProjectOverview
              key={`${project.id}/${selection.kind === "project" ? (selection.task ?? "") : ""}`}
              project={project}
              bots={all}
              focusTask={selection.kind === "project" ? (selection.task ?? null) : null}
              onOpenBot={(id) => select({ kind: "agent", id })}
              onClose={() => select({ kind: "overview" })}
            />
          )}
          {selection.kind === "agent" && agent && (
            <AgentPanel
              bot={agent}
              bots={all}
              asks={asks}
              inbox={items}
              projectName={projectList.find((p) => p.id === agent.project_id)?.name ?? null}
              onSelect={select}
              onChanged={() => {
                bots.refresh();
                requests.refresh();
              }}
              onDeleted={() => {
                bots.refresh();
                select({ kind: "overview" });
              }}
              onDuplicated={(id) => {
                setAwaiting(id);
                bots.refresh();
              }}
            />
          )}
          {(selection.kind === "agent" || selection.kind === "project") && !agent && !project && bots.data && projects.data && (
            <section className="convo cv">
              <div className="cv-scroll">
                <p className="pcon-empty">That one is not here any more.</p>
              </div>
            </section>
          )}
        </main>
      </div>
    </BotStage>
  );
}

// --- the tree ---------------------------------------------------------------------------

function TreeItem({
  node,
  selection,
  inbox,
  onSelect,
  depth,
}: {
  node: TreeNode;
  selection: Selection;
  inbox: InboxItem[];
  onSelect: (s: Selection) => void;
  depth: number;
}) {
  const [open, setOpen] = useState(true);
  const hasKids = node.children.length > 0;
  const team = agentsIn(node);
  const selected =
    (node.kind === "agent" && selection.kind === "agent" && selection.id === node.bot.id) ||
    (node.kind === "project" && selection.kind === "project" && selection.id === node.project.id);
  const waiting = (ids: Set<string>) => inbox.filter((i) => i.bot_id && ids.has(i.bot_id)).length;

  let face: React.ReactNode;
  let title: string;
  let sub: string | null = null;
  let marks: React.ReactNode = null;
  let onClick: (() => void) | undefined;

  if (node.kind === "agent") {
    const b = node.bot;
    face = <Avatar bot={b} size={depth === 0 ? 38 : 32} mood={moodOfBot(b)} live />;
    title = b.name;
    const status = statusLine(b);
    sub = [node.role, status ?? (b.label || null)].filter(Boolean).join(" · ") || null;
    const n = waiting(new Set([b.id]));
    marks = b.working ? (
      <span className="pcon-spin" title="Working" />
    ) : n > 0 ? (
      <span className="mark-attention" title={`${n} waiting on you`}>
        {n}
      </span>
    ) : null;
    onClick = () => onSelect({ kind: "agent", id: b.id });
  } else if (node.kind === "project") {
    face = (
      <span className="pcon-ico">
        <ProjectIcon />
      </span>
    );
    title = node.project.name;
    const busy = team.filter((b) => b.working).length;
    sub = `${team.length} agent${team.length === 1 ? "" : "s"}${busy ? ` · ${busy} working` : ""}`;
    const n = waiting(new Set(team.map((b) => b.id)));
    marks = n > 0 ? <span className="mark-attention">{n}</span> : null;
    onClick = () => onSelect({ kind: "project", id: node.project.id });
  } else {
    face = (
      <span className="pcon-ico">
        {node.kind === "folder" ? <FolderIcon /> : <AgentIcon />}
      </span>
    );
    title = node.title;
    sub = `${team.length} agent${team.length === 1 ? "" : "s"}`;
  }

  return (
    <li
      className={cx("tree-item", `t-${node.kind}`, !hasKids && "leaf")}
      role="treeitem"
      aria-expanded={hasKids ? open : undefined}
      aria-selected={selected}
    >
      <div className={cx("tree-node", selected && "on", !onClick && "plain")}>
        {hasKids ? (
          <button
            type="button"
            className="tree-caret"
            aria-label={open ? `Fold ${title}` : `Open ${title}`}
            onClick={() => setOpen((o) => !o)}
          >
            <ChevronRightIcon className={cx(open && "open")} />
          </button>
        ) : (
          <span className="tree-caret" aria-hidden />
        )}
        <button
          type="button"
          className="tree-hit"
          onClick={onClick ?? (() => setOpen((o) => !o))}
          aria-current={selected ? "true" : undefined}
        >
          {face}
          <span className="tree-text">
            <span className="tree-title">{title}</span>
            {sub && <span className="tree-sub">{sub}</span>}
          </span>
          {marks}
        </button>
      </div>
      {hasKids && open && (
        <ul className="tree-kids" role="group">
          {node.children.map((c) => (
            <TreeItem
              key={c.key}
              node={c}
              selection={selection}
              inbox={inbox}
              onSelect={onSelect}
              depth={depth + 1}
            />
          ))}
        </ul>
      )}
    </li>
  );
}

// --- one agent ------------------------------------------------------------------------

/** One agent: where it sits and what it is doing, then everything its details pane in
 * the workspace offers — the same component, so nothing differs. */
function AgentPanel({
  bot,
  bots,
  asks,
  inbox,
  projectName,
  onSelect,
  onChanged,
  onDeleted,
  onDuplicated,
}: {
  bot: Bot;
  bots: Bot[];
  asks: AgentRequest[];
  inbox: InboxItem[];
  projectName: string | null;
  onSelect: (s: Selection) => void;
  onChanged: () => void;
  onDeleted: () => void;
  onDuplicated: (id: string) => void;
}) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [deleting, setDeleting] = useState(false);
  const parent = bots.find((b) => b.id === bot.parent_bot_id);
  const mine = asks.filter((r) => r.open && (r.to_bot_id === bot.id || r.from_bot_id === bot.id));
  const waiting = inbox.filter((i) => i.bot_id === bot.id);
  const status = statusLine(bot);

  const act = async (f: () => Promise<unknown>) => {
    setBusy(true);
    setError(null);
    try {
      await f();
      onChanged();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="convo cv">
      <div className="cv-scroll">
    <div className="pcon-agent">
      <header className="pcon-agent-head">
        <Avatar bot={bot} size={64} live />
        <div className="grow">
          <h1>{bot.name}</h1>
          <p className="pcon-agent-line">
            {[
              bot.kind === "main" && !bot.parent_bot_id ? "Main agent" : null,
              bot.role ? `${bot.role[0].toUpperCase()}${bot.role.slice(1)}` : null,
              projectName,
              parent ? `helper of ${parent.name}` : null,
              bot.label || null,
            ]
              .filter(Boolean)
              .join(" · ")}
          </p>
          <p className={cx("pcon-agent-status", bot.working && "shimmer")}>{status ?? "Idle"}</p>
        </div>
        <div className="pcon-agent-actions">
          <Link href={`/?bot=${bot.id}`} className="pbtn">
            <ChatIcon /> Open chat
          </Link>
          {bot.project_id && (
            <button
              type="button"
              className="pbtn ghost"
              onClick={() => onSelect({ kind: "project", id: bot.project_id! })}
            >
              <ProjectIcon /> Project
            </button>
          )}
          {(bot.working || (bot.queued ?? 0) > 0) && (
            <button type="button" className="pbtn ghost" disabled={busy} onClick={() => act(() => stopBot(bot.id))}>
              <StopCircleIcon /> Stop
            </button>
          )}
        </div>
      </header>
      {error && <p className="error">{error}</p>}

      {(mine.length > 0 || waiting.length > 0) && (
        <section className="pcon-now">
          {waiting.map((i) => (
            <div key={i.id} className="pcon-now-row hot">
              <span className="mark-attention">!</span>
              <span className="grow">{i.title}</span>
            </div>
          ))}
          {mine.map((r) => (
            <div key={r.id} className="pcon-now-row">
              <span className="status-dot ok" />
              <span className="grow">
                {r.from_name ?? "You"} → {r.to_name ?? "an agent"}: {r.summary}
              </span>
              <span className="pcon-now-state">{r.state.replace("_", " ")}</span>
            </div>
          ))}
        </section>
      )}

      <DetailsPane
        bot={bot}
        bots={bots}
        onSelect={(id) => onSelect({ kind: "agent", id })}
        onChanged={onChanged}
        onDuplicate={() =>
          act(async () => {
            const copy = await duplicateBot(bot.id);
            onDuplicated(copy.id);
          })
        }
        onDelete={() => setDeleting(true)}
      />
      {deleting && (
        <DeleteBotDialog
          bot={bot}
          bots={bots}
          onClose={() => setDeleting(false)}
          onDelete={async (withHelpers) => {
            await deleteBot(bot.id, withHelpers);
            setDeleting(false);
            onDeleted();
          }}
        />
      )}
    </div>
      </div>
    </section>
  );
}
