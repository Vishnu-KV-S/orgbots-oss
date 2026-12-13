"use client";

import {
  Background,
  BackgroundVariant,
  BaseEdge,
  EdgeLabelRenderer,
  Handle,
  Position,
  ReactFlow,
  ReactFlowProvider,
  useEdgesState,
  useNodesInitialized,
  useNodesState,
  useReactFlow,
  type Edge,
  type EdgeProps,
  type Node,
  type NodeProps,
} from "@xyflow/react";
import Link from "next/link";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  AgentIcon,
  ArrowsPointingInIcon,
  ArrowsPointingOutIcon,
  ChatIcon,
  FolderIcon,
  MagnifyingGlassIcon,
  MagnifyingGlassMinusIcon,
  MagnifyingGlassPlusIcon,
  ProjectIcon,
  StopCircleIcon,
  ViewfinderCircleIcon,
  XMarkIcon,
} from "@/components/icons";
import { ChevronRightIcon } from "@/components/icons/solid";
import { BotStage, moodOfBot } from "@/features/bots/avatar";
import { Avatar } from "@/features/bots/components/Avatar";
import { statusLine } from "@/features/bots/components/Sidebar";
import { timeAgo } from "@/features/bots/lib/text";
import { type Bot, type Project, stopBot } from "@/lib/api/bots";
import {
  type AgentRequest,
  type InboxItem,
  cancelRequest,
  reassignRequest,
} from "@/lib/api/collab";
import { cx } from "@/lib/cx";
import { type TreeNode, agentsIn } from "./tree";

/**
 * The organization as a live map of wires — the same tree as the console's sidebar, drawn
 * top-down, moving as the agents do.
 *
 * **Nothing overlaps.** Every card is the same size and sits on a grid with lanes between
 * its columns and rows. The tree's wires run from a card's foot to its children's heads; an
 * ask between two agents runs only along the lanes — out of the asker's right side, down
 * its column's lane, across the gap above the asked agent's row, and into the asked
 * agent's right side — so it never crosses a card, and its label sits in that gap. The
 * map's tools, numbers and legend are bars around it, not things floating over it.
 *
 * **What moves.** An agent at work wears a turning ring of light and the wire into it
 * flows; an ask is a lane of moving dashes with sparks running from asker to asked, drawn
 * in as it starts; when one ends, the agent it was for gives off a ripple. Every change
 * between two polls also goes in the activity column.
 *
 * **What it controls** is what the workspace's pages already do, no more: stop an agent,
 * stop everyone working in a project, stop or reassign an ask, open a chat, a project or
 * an agent's details.
 */

const NODE_W = 216;
const NODE_H = 64;
const COLUMN = NODE_W + 64;
const ROW = NODE_H + 84;
/** How far above a row its asks' lane runs: clear of the tree's wires at the gap's middle. */
const LANE_ABOVE = 22;

type Selected =
  | { kind: "agent"; id: string }
  | { kind: "project"; id: string }
  | { kind: "ask"; id: string }
  | null;

type MapNodeData = {
  kind: "agent" | "project" | "folder" | "root";
  key: string;
  title: string;
  sub: string | null;
  bot?: Bot;
  project?: Project;
  working: boolean;
  waiting: number;
  hiddenKids: number;
  canFold: boolean;
  folded: boolean;
  selected: boolean;
  matched: boolean;
  dim: boolean;
  flash: "done" | "change" | null;
  root: boolean;
  onFold: (key: string) => void;
};

type AskEdgeData = {
  request: AgentRequest;
  lane: number;
  fresh: boolean;
  selected: boolean;
};

type Event = {
  id: string;
  at: number;
  text: string;
  tone: "live" | "done" | "hot" | "plain";
  botId?: string;
};

// --- layout -------------------------------------------------------------------------------

/** The tree as the map shows it: folded branches cut, helpers left out if asked. */
function visibleTree(
  node: TreeNode,
  folded: Set<string>,
  hideHelpers: boolean,
): TreeNode {
  const kids = node.children.filter(
    (c) =>
      !(
        hideHelpers &&
        c.kind === "agent" &&
        c.bot.parent_bot_id &&
        c.role === null
      ),
  );
  return {
    ...node,
    children: folded.has(node.key)
      ? []
      : kids.map((c) => visibleTree(c, folded, hideHelpers)),
  } as TreeNode;
}

/** A tidy top-down layout: leaves take the next column, parents centre over their
 * children. The same organization always draws the same shape. */
function layout(root: TreeNode) {
  const at = new Map<string, { x: number; y: number; depth: number }>();
  let next = 0;
  const place = (node: TreeNode, depth: number): number => {
    let x: number;
    if (node.children.length === 0) x = next++ * COLUMN;
    else {
      const xs = node.children.map((c) => place(c, depth + 1));
      x = (xs[0] + xs[xs.length - 1]) / 2;
    }
    at.set(node.key, { x, y: depth * ROW, depth });
    return x;
  };
  place(root, 0);
  return at;
}

function flatten(
  node: TreeNode,
  parent: string | null,
  out: { node: TreeNode; parent: string | null }[] = [],
) {
  out.push({ node, parent });
  for (const c of node.children) flatten(c, node.key, out);
  return out;
}

/** An orthogonal path through `points` with its corners rounded. */
function rounded(points: [number, number][], r = 12): string {
  let d = `M ${points[0][0]},${points[0][1]}`;
  for (let i = 1; i < points.length - 1; i++) {
    const [px, py] = points[i - 1];
    const [x, y] = points[i];
    const [nx, ny] = points[i + 1];
    const inLen = Math.hypot(x - px, y - py);
    const outLen = Math.hypot(nx - x, ny - y);
    const k = Math.min(r, inLen / 2, outLen / 2);
    const ax = x - ((x - px) / (inLen || 1)) * k;
    const ay = y - ((y - py) / (inLen || 1)) * k;
    const bx = x + ((nx - x) / (outLen || 1)) * k;
    const by = y + ((ny - y) / (outLen || 1)) * k;
    d += ` L ${ax},${ay} Q ${x},${y} ${bx},${by}`;
  }
  const last = points[points.length - 1];
  return `${d} L ${last[0]},${last[1]}`;
}

// --- the map ------------------------------------------------------------------------------

export interface LiveMapProps {
  tree: TreeNode;
  bots: Bot[];
  asks: AgentRequest[];
  inbox: InboxItem[];
  onOpen: (s: { kind: "agent" | "project"; id: string }) => void;
  onChanged: () => void;
  /** The agents, asks and inbox have all loaded at least once: only then is there a
   * "before" to tell what is new against. */
  ready: boolean;
}

export function LiveMap(props: LiveMapProps) {
  return (
    <ReactFlowProvider>
      <MapScreen {...props} />
    </ReactFlowProvider>
  );
}

function MapScreen({
  tree,
  bots,
  asks,
  inbox,
  onOpen,
  onChanged,
  ready: loaded,
}: LiveMapProps) {
  const flow = useReactFlow();
  const mapRef = useRef<HTMLDivElement>(null);
  const [selected, setSelected] = useState<Selected>(null);
  const [folded, setFolded] = useState<Set<string>>(() => new Set());
  const [hideHelpers, setHideHelpers] = useState(false);
  const [dimIdle, setDimIdle] = useState(false);
  const [follow, setFollow] = useState(false);
  const [query, setQuery] = useState("");
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  // --- what changed since the last poll: the activity column, and the flashes ----------
  const [events, setEvents] = useState<Event[]>([]);
  const [flashes, setFlashes] = useState<Map<string, "done" | "change">>(
    () => new Map(),
  );
  const [freshAsks, setFreshAsks] = useState<Set<string>>(() => new Set());
  const before = useRef<{
    working: Map<string, boolean>;
    asks: Map<string, AgentRequest>;
    waiting: Map<string, number>;
  } | null>(null);
  const flash = useCallback((botId: string, kind: "done" | "change") => {
    setFlashes((m) => new Map(m).set(botId, kind));
    setTimeout(
      () =>
        setFlashes((m) => {
          const n = new Map(m);
          n.delete(botId);
          return n;
        }),
      2400,
    );
  }, []);

  useEffect(() => {
    // Until everything has loaded once, an empty list is "not known yet", not "none":
    // taking it as the first picture would make every ask and waiting item look new.
    if (!loaded) return;
    const working = new Map(bots.map((b) => [b.id, Boolean(b.working)]));
    const open = new Map(asks.filter((r) => r.open).map((r) => [r.id, r]));
    const waiting = new Map<string, number>();
    for (const i of inbox)
      if (i.bot_id) waiting.set(i.bot_id, (waiting.get(i.bot_id) ?? 0) + 1);
    const prev = before.current;
    before.current = { working, asks: open, waiting };
    if (!prev) return;
    const name = (id: string | null | undefined) =>
      bots.find((b) => b.id === id)?.name ?? "An agent";
    const now = Date.now();
    const found: Event[] = [];
    const started: string[] = [];
    for (const [id, on] of working) {
      if (on && !prev.working.get(id)) {
        found.push({
          id: `w${id}${now}`,
          at: now,
          text: `${name(id)} started working`,
          tone: "live",
          botId: id,
        });
        flash(id, "change");
        started.push(id);
      } else if (!on && prev.working.get(id)) {
        found.push({
          id: `s${id}${now}`,
          at: now,
          text: `${name(id)} finished`,
          tone: "plain",
          botId: id,
        });
        flash(id, "change");
      }
    }
    const fresh = new Set<string>();
    for (const [id, r] of open) {
      if (!prev.asks.has(id)) {
        found.push({
          // A retried ask reopens with the same id: the time keeps each event's key its own.
          id: `a${id}${now}`,
          at: now,
          text: `${r.from_name ?? "You"} asked ${r.to_name ?? "an agent"}: ${r.summary}`,
          tone: "live",
          botId: r.to_bot_id,
        });
        fresh.add(id);
      }
    }
    for (const [id, r] of prev.asks) {
      if (!open.has(id)) {
        // How it ended, as the server now has it: only work that got done ripples.
        const ended = asks.find((x) => x.id === id)?.state ?? "done";
        const done = ["done", "answered", "owned"].includes(ended);
        const who = r.to_name ?? "An agent";
        found.push({
          id: `d${id}${now}`,
          at: now,
          text: done
            ? `${who} finished “${r.summary}”`
            : ended === "cancelled"
              ? `The ask to ${who} was stopped: “${r.summary}”`
              : `${who} could not do “${r.summary}” (${ended})`,
          tone: done ? "done" : ended === "cancelled" ? "plain" : "hot",
          botId: r.to_bot_id,
        });
        if (done) flash(r.to_bot_id, "done");
      }
    }
    for (const [id, n] of waiting) {
      if (n > (prev.waiting.get(id) ?? 0)) {
        found.push({
          id: `n${id}${now}`,
          at: now,
          text: `${name(id)} needs you`,
          tone: "hot",
          botId: id,
        });
      }
    }
    if (fresh.size) {
      setFreshAsks(fresh);
      setTimeout(() => setFreshAsks(new Set()), 1600);
    }
    if (found.length) setEvents((e) => [...found, ...e].slice(0, 40));
    if (follow && started.length) {
      const n = flow.getNode(`a:${started[0]}`);
      if (n)
        void flow.setCenter(
          n.position.x + NODE_W / 2,
          n.position.y + NODE_H / 2,
          { zoom: 1, duration: 600 },
        );
    }
  }, [bots, asks, inbox, flow, follow, flash, loaded]);

  // --- the picture ----------------------------------------------------------------------
  const fold = useCallback((key: string) => {
    setFolded((f) => {
      const n = new Set(f);
      if (n.has(key)) n.delete(key);
      else n.add(key);
      return n;
    });
  }, []);

  const q = query.trim().toLowerCase();
  const built = useMemo(() => {
    const shown = visibleTree(tree, folded, hideHelpers);
    const at = layout(shown);
    const flat = flatten(shown, null);
    const full = new Map(
      flatten(tree, null).map(({ node }) => [node.key, node]),
    );
    const waitingFor = (ids: Set<string>) =>
      inbox.filter((i) => i.bot_id && ids.has(i.bot_id)).length;
    const botNode = new Map<string, string>();

    const nodes: Node<MapNodeData>[] = flat.map(({ node }) => {
      const pos = at.get(node.key)!;
      const whole = full.get(node.key) ?? node;
      const hiddenKids = folded.has(node.key)
        ? agentsIn(whole).length - (whole.kind === "agent" ? 1 : 0)
        : 0;
      const base = {
        key: node.key,
        hiddenKids,
        canFold: whole.children.length > 0,
        folded: folded.has(node.key),
        root: pos.depth === 0,
        onFold: fold,
        flash: null as MapNodeData["flash"],
      };
      let data: MapNodeData;
      if (node.kind === "agent") {
        const b = node.bot;
        botNode.set(b.id, node.key);
        data = {
          ...base,
          kind: "agent",
          title: b.name,
          sub:
            [node.role, statusLine(b) ?? (b.label || null)]
              .filter(Boolean)
              .join(" · ") || null,
          bot: b,
          working: Boolean(b.working),
          waiting: waitingFor(new Set([b.id])),
          selected: selected?.kind === "agent" && selected.id === b.id,
          matched: Boolean(q) && b.name.toLowerCase().includes(q),
          dim: dimIdle && !b.working && !(b.queued ?? 0),
          flash: flashes.get(b.id) ?? null,
        };
      } else if (node.kind === "project") {
        const team = agentsIn(whole);
        const busyN = team.filter((b) => b.working).length;
        data = {
          ...base,
          kind: "project",
          title: node.project.name,
          sub: `${team.length} agent${team.length === 1 ? "" : "s"}${busyN ? ` · ${busyN} working` : ""}`,
          project: node.project,
          working: busyN > 0,
          waiting: waitingFor(new Set(team.map((b) => b.id))),
          selected:
            selected?.kind === "project" && selected.id === node.project.id,
          matched: Boolean(q) && node.project.name.toLowerCase().includes(q),
          dim: dimIdle && busyN === 0,
        };
      } else {
        const team = agentsIn(whole);
        data = {
          ...base,
          kind: node.kind,
          title: node.title,
          sub: `${team.length} agent${team.length === 1 ? "" : "s"}`,
          working: false,
          waiting: 0,
          selected: false,
          matched: false,
          dim: dimIdle,
        };
      }
      return {
        id: node.key,
        type: "map",
        position: { x: pos.x, y: pos.y },
        data,
        draggable: false,
        width: NODE_W,
        height: NODE_H,
      };
    });

    const edges: Edge[] = flat
      .filter((f) => f.parent)
      .map(({ node, parent }) => {
        const busyWire =
          node.kind === "agent"
            ? Boolean(node.bot.working)
            : agentsIn(node).some((b) => b.working);
        return {
          id: `t:${parent}->${node.key}`,
          source: parent!,
          target: node.key,
          type: "smoothstep",
          pathOptions: { borderRadius: 14 },
          animated: busyWire,
          className: cx("map-wire", busyWire && "live"),
          selectable: false,
        } as Edge;
      });

    const live = asks.filter(
      (r) =>
        r.open &&
        r.from_bot_id &&
        botNode.has(r.from_bot_id) &&
        botNode.has(r.to_bot_id),
    );
    // Asks that share a lane are set a little apart, so two never draw as one.
    const laneUse = new Map<string, number>();
    for (const r of live) {
      const lane = laneUse.get(r.to_bot_id) ?? 0;
      laneUse.set(r.to_bot_id, lane + 1);
      edges.push({
        id: `ask:${r.id}`,
        source: botNode.get(r.from_bot_id!)!,
        target: botNode.get(r.to_bot_id)!,
        sourceHandle: "ask-out",
        targetHandle: "ask-in",
        type: "ask",
        zIndex: 5,
        data: {
          request: r,
          lane,
          fresh: freshAsks.has(r.id),
          selected: selected?.kind === "ask" && selected.id === r.id,
        } satisfies AskEdgeData,
      });
    }
    // The bar's numbers are the whole organization's, folded branches and hidden helpers too.
    const workingN = agentsIn(tree).filter((b) => b.working).length;
    const asksN = asks.filter((r) => r.open && r.from_bot_id).length;
    return { nodes, edges, liveAsks: asksN, working: workingN };
  }, [
    tree,
    asks,
    inbox,
    selected,
    folded,
    hideHelpers,
    dimIdle,
    q,
    flashes,
    freshAsks,
    fold,
  ]);

  const [nodes, setNodes, onNodesChange] = useNodesState<Node<MapNodeData>>([]);
  const [edges, setEdges, onEdgesChange] = useEdgesState<Edge>([]);
  useEffect(() => {
    setNodes(built.nodes);
    setEdges(built.edges);
  }, [built, setNodes, setEdges]);

  // Fit the whole map once React Flow has its nodes, and again when the map's shape changes
  // (a branch folded, an agent hired): never before, or it fits nothing.
  const ready = useNodesInitialized();
  const shape = nodes.map((n) => n.id).join("|");
  const fitted = useRef("");
  useEffect(() => {
    if (!ready || !shape || fitted.current === shape) return;
    fitted.current = shape;
    requestAnimationFrame(
      () => void flow.fitView({ padding: 0.06, duration: 400, maxZoom: 1.1 }),
    );
  }, [ready, shape, flow]);

  const findFirst = () => {
    const hit = built.nodes.find((n) => n.data.matched);
    if (!hit) return;
    void flow.setCenter(
      hit.position.x + NODE_W / 2,
      hit.position.y + NODE_H / 2,
      { zoom: 1.1, duration: 500 },
    );
    const d = hit.data;
    if (d.bot) setSelected({ kind: "agent", id: d.bot.id });
    else if (d.project) setSelected({ kind: "project", id: d.project.id });
  };

  const act = async (key: string, f: () => Promise<unknown>) => {
    setBusy(key);
    setError(null);
    try {
      await f();
      onChanged();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(null);
    }
  };

  const anyFolded = folded.size > 0;
  const foldAll = () => {
    if (anyFolded) return setFolded(new Set());
    const keys = flatten(tree, null)
      .filter(({ node }) => node.kind === "project" && node.children.length)
      .map(({ node }) => node.key);
    setFolded(new Set(keys));
  };

  return (
    <div className="map">
      <div className="map-bar">
        <span
          className={cx(
            "map-live",
            (built.working > 0 || built.liveAsks > 0) && "on",
          )}
        >
          <span className="map-live-dot" /> Live
        </span>
        <span className="map-stat">
          <b>{built.working}</b> working
        </span>
        <span className="map-stat">
          <b>{built.liveAsks}</b> ask{built.liveAsks === 1 ? "" : "s"}
        </span>
        <span className="map-stat">
          <b>{inbox.length}</b> need{inbox.length === 1 ? "s" : ""} you
        </span>
        <span className="grow" />
        <label className="map-search">
          <MagnifyingGlassIcon />
          <input
            value={query}
            placeholder="Find an agent"
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => e.key === "Enter" && findFirst()}
          />
        </label>
        <button
          type="button"
          className={cx("map-chip", hideHelpers && "on")}
          onClick={() => setHideHelpers((v) => !v)}
        >
          Hide helpers
        </button>
        <button
          type="button"
          className={cx("map-chip", dimIdle && "on")}
          onClick={() => setDimIdle((v) => !v)}
        >
          Dim idle
        </button>
        <button
          type="button"
          className={cx("map-chip", follow && "on")}
          onClick={() => setFollow((v) => !v)}
          title="Fly to an agent as it starts working"
        >
          Follow
        </button>
        <span className="map-tools">
          <button
            type="button"
            title={anyFolded ? "Unfold every project" : "Fold every project"}
            onClick={foldAll}
          >
            {anyFolded ? <ArrowsPointingOutIcon /> : <ArrowsPointingInIcon />}
          </button>
          <button
            type="button"
            title="Zoom out"
            onClick={() => void flow.zoomOut({ duration: 200 })}
          >
            <MagnifyingGlassMinusIcon />
          </button>
          <button
            type="button"
            title="Zoom in"
            onClick={() => void flow.zoomIn({ duration: 200 })}
          >
            <MagnifyingGlassPlusIcon />
          </button>
          <button
            type="button"
            title="Fit the map"
            onClick={() =>
              void flow.fitView({ padding: 0.06, duration: 400, maxZoom: 1.1 })
            }
          >
            <ViewfinderCircleIcon />
          </button>
        </span>
      </div>

      <div className="map-body">
        <div className="map-canvas" ref={mapRef}>
          <BotStage scroller={mapRef} className="map-stage">
            <ReactFlow
              nodes={nodes}
              edges={edges}
              onNodesChange={onNodesChange}
              onEdgesChange={onEdgesChange}
              nodeTypes={NODE_TYPES}
              edgeTypes={EDGE_TYPES}
              nodesConnectable={false}
              minZoom={0.2}
              maxZoom={1.8}
              proOptions={{ hideAttribution: true }}
              onPaneClick={() => setSelected(null)}
              onNodeClick={(_, n) => {
                const d = n.data as MapNodeData;
                if (d.bot) setSelected({ kind: "agent", id: d.bot.id });
                else if (d.project)
                  setSelected({ kind: "project", id: d.project.id });
              }}
              onNodeDoubleClick={(_, n) => {
                const d = n.data as MapNodeData;
                if (d.bot) onOpen({ kind: "agent", id: d.bot.id });
                else if (d.project)
                  onOpen({ kind: "project", id: d.project.id });
              }}
              onEdgeClick={(_, e) => {
                const d = e.data as AskEdgeData | undefined;
                if (d?.request) setSelected({ kind: "ask", id: d.request.id });
              }}
            >
              <Background
                variant={BackgroundVariant.Dots}
                gap={22}
                size={1.2}
              />
            </ReactFlow>
          </BotStage>
        </div>

        <aside className="map-side">
          {error && <p className="error">{error}</p>}
          <Inspector
            selected={selected}
            bots={bots}
            tree={tree}
            asks={asks}
            inbox={inbox}
            busy={busy}
            onClose={() => setSelected(null)}
            onOpen={onOpen}
            onAct={act}
          />
          {!selected && (
            <Activity
              events={events}
              bots={bots}
              onPick={(id) => setSelected({ kind: "agent", id })}
            />
          )}
        </aside>
      </div>

      <div className="map-foot" aria-hidden>
        <span>
          <i className="lg-wire" /> answers to
        </span>
        <span>
          <i className="lg-wire live" /> at work
        </span>
        <span>
          <i className="lg-ask" /> ask under way
        </span>
        <span>
          <i className="lg-done" /> just finished
        </span>
        <span className="grow" />
        <span>
          Click to inspect · double-click to open · drag to move around
        </span>
      </div>
    </div>
  );
}

// --- the side column -----------------------------------------------------------------------

function Inspector({
  selected,
  bots,
  tree,
  asks,
  inbox,
  busy,
  onClose,
  onOpen,
  onAct,
}: {
  selected: Selected;
  bots: Bot[];
  tree: TreeNode;
  asks: AgentRequest[];
  inbox: InboxItem[];
  busy: string | null;
  onClose: () => void;
  onOpen: (s: { kind: "agent" | "project"; id: string }) => void;
  onAct: (key: string, f: () => Promise<unknown>) => void;
}) {
  if (!selected) return null;
  const head = (title: string, sub: string | null, face: React.ReactNode) => (
    <div className="mi-head">
      {face}
      <div className="grow">
        <div className="mi-title">{title}</div>
        {sub && <div className="mi-sub">{sub}</div>}
      </div>
      <button
        type="button"
        className="mi-close"
        title="Close"
        onClick={onClose}
      >
        <XMarkIcon />
      </button>
    </div>
  );

  if (selected.kind === "agent") {
    const b = bots.find((x) => x.id === selected.id);
    if (!b) return null;
    const mine = asks.filter(
      (r) => r.open && (r.to_bot_id === b.id || r.from_bot_id === b.id),
    );
    const waiting = inbox.filter((i) => i.bot_id === b.id);
    const helpers = bots.filter((x) => x.parent_bot_id === b.id);
    return (
      <div className="mi">
        {head(
          b.name,
          [b.role, b.label].filter(Boolean).join(" · ") || null,
          <Avatar bot={b} size={44} mood={moodOfBot(b)} live />,
        )}
        <div className={cx("mi-status", b.working && "live")}>
          <span className={cx("status-dot", b.working && "ok")} />
          {statusLine(b) ?? "Idle"}
        </div>
        <dl className="mi-facts">
          <div>
            <dt>Last active</dt>
            <dd>{b.last_message ? timeAgo(b.last_message.created_at) : "—"}</dd>
          </div>
          <div>
            <dt>Waiting for it</dt>
            <dd>{b.queued ?? 0}</dd>
          </div>
          <div>
            <dt>Needs you</dt>
            <dd>{waiting.length}</dd>
          </div>
          <div>
            <dt>Helpers</dt>
            <dd>{helpers.length}</dd>
          </div>
        </dl>
        {waiting.map((i) => (
          <div key={i.id} className="mi-row hot">
            <span className="mark-attention">!</span> {i.title}
          </div>
        ))}
        {mine.map((r) => (
          <div key={r.id} className="mi-row">
            <span className="status-dot ok" />
            <span className="grow">
              {r.from_bot_id === b.id
                ? `Asked ${r.to_name}`
                : `For ${r.from_name ?? "you"}`}
              : {r.summary}
            </span>
          </div>
        ))}
        <div className="mi-actions">
          <Link href={`/?bot=${b.id}`} className="pbtn">
            <ChatIcon /> Open chat
          </Link>
          <button
            type="button"
            className="pbtn ghost"
            onClick={() => onOpen({ kind: "agent", id: b.id })}
          >
            <AgentIcon /> Details
          </button>
          {(b.working || (b.queued ?? 0) > 0) && (
            <button
              type="button"
              className="pbtn ghost"
              disabled={busy === `stop:${b.id}`}
              onClick={() => onAct(`stop:${b.id}`, () => stopBot(b.id))}
            >
              <StopCircleIcon /> Stop
            </button>
          )}
        </div>
      </div>
    );
  }

  if (selected.kind === "project") {
    const node = flatten(tree, null).find(
      ({ node }) => node.kind === "project" && node.project.id === selected.id,
    )?.node;
    if (!node || node.kind !== "project") return null;
    const team = agentsIn(node);
    const working = team.filter((b) => b.working);
    const ids = new Set(team.map((b) => b.id));
    const live = asks.filter((r) => r.open && ids.has(r.to_bot_id));
    const waiting = inbox.filter((i) => i.bot_id && ids.has(i.bot_id));
    const lead = team.find((b) => b.role === "lead");
    return (
      <div className="mi">
        {head(
          node.project.name,
          node.project.description || null,
          <span className="mapn-ico">
            <ProjectIcon />
          </span>,
        )}
        <dl className="mi-facts">
          <div>
            <dt>Agents</dt>
            <dd>{team.length}</dd>
          </div>
          <div>
            <dt>Working</dt>
            <dd>{working.length}</dd>
          </div>
          <div>
            <dt>Asks live</dt>
            <dd>{live.length}</dd>
          </div>
          <div>
            <dt>Needs you</dt>
            <dd>{waiting.length}</dd>
          </div>
        </dl>
        <div className="mi-row">
          <span className="grow">Lead</span>
          <b>{lead?.name ?? "none yet"}</b>
        </div>
        {working.map((b) => (
          <div key={b.id} className="mi-row">
            <span className="status-dot ok" />
            <span className="grow">{b.name}</span>
            <span className="mi-faint">{statusLine(b)}</span>
          </div>
        ))}
        <div className="mi-actions">
          <button
            type="button"
            className="pbtn"
            onClick={() => onOpen({ kind: "project", id: node.project.id })}
          >
            <ProjectIcon /> Open project
          </button>
          {working.length > 0 && (
            <button
              type="button"
              className="pbtn ghost"
              disabled={busy === `stopall:${node.project.id}`}
              onClick={() =>
                onAct(`stopall:${node.project.id}`, () =>
                  Promise.all(working.map((b) => stopBot(b.id))),
                )
              }
            >
              <StopCircleIcon /> Stop everyone working
            </button>
          )}
        </div>
      </div>
    );
  }

  const r = asks.find((x) => x.id === selected.id);
  if (!r) return null;
  const others = bots.filter(
    (b) =>
      b.kind !== "main" &&
      !b.hidden &&
      b.id !== r.to_bot_id &&
      b.id !== r.from_bot_id,
  );
  return (
    <div className="mi">
      {head(
        `${r.from_name ?? "You"} → ${r.to_name ?? "an agent"}`,
        r.summary,
        <span className="mapn-ico">
          <ChatIcon />
        </span>,
      )}
      <dl className="mi-facts">
        <div>
          <dt>State</dt>
          <dd>{r.state.replace("_", " ")}</dd>
        </div>
        <div>
          <dt>Asked</dt>
          <dd>{timeAgo(r.created_at)}</dd>
        </div>
        <div>
          <dt>Hops</dt>
          <dd>{r.hops}</dd>
        </div>
        <div>
          <dt>Tries</dt>
          <dd>{r.attempts}</dd>
        </div>
      </dl>
      {r.open && (
        <div className="mi-actions">
          <button
            type="button"
            className="pbtn ghost"
            disabled={busy === `cancel:${r.id}`}
            onClick={() => onAct(`cancel:${r.id}`, () => cancelRequest(r.id))}
          >
            <StopCircleIcon /> Stop this ask
          </button>
          {others.length > 0 && (
            <select
              className="mi-select"
              value=""
              onChange={(e) => {
                const to = e.target.value;
                if (to)
                  onAct(`reassign:${r.id}`, () => reassignRequest(r.id, to));
              }}
            >
              <option value="">Reassign to…</option>
              {others.map((b) => (
                <option key={b.id} value={b.id}>
                  {b.name}
                </option>
              ))}
            </select>
          )}
        </div>
      )}
    </div>
  );
}

function Activity({
  events,
  bots,
  onPick,
}: {
  events: Event[];
  bots: Bot[];
  onPick: (botId: string) => void;
}) {
  const [, tick] = useState(0);
  useEffect(() => {
    const t = setInterval(() => tick((n) => n + 1), 15_000);
    return () => clearInterval(t);
  }, []);
  return (
    <div className="mact">
      <div className="mact-head">Live activity</div>
      {events.length === 0 && (
        <p className="mact-empty">
          Watching. Every agent that starts or finishes, every new ask and
          everything that comes to need you shows here as it happens.
        </p>
      )}
      <ul>
        {events.map((e) => {
          const b = bots.find((x) => x.id === e.botId);
          return (
            <li key={e.id} className={cx("mact-item", `t-${e.tone}`)}>
              <button type="button" onClick={() => e.botId && onPick(e.botId)}>
                {b ? (
                  <Avatar bot={b} size={24} live />
                ) : (
                  <span className="mact-dot" />
                )}
                <span className="grow">{e.text}</span>
                <time>{timeAgo(new Date(e.at).toISOString())}</time>
              </button>
            </li>
          );
        })}
      </ul>
    </div>
  );
}

// --- a node -------------------------------------------------------------------------------

function MapNode({ data }: NodeProps<Node<MapNodeData>>) {
  const face =
    data.kind === "agent" && data.bot ? (
      <Avatar bot={data.bot} size={40} mood={moodOfBot(data.bot)} live />
    ) : (
      <span className="mapn-ico">
        {data.kind === "project" ? (
          <ProjectIcon />
        ) : data.kind === "folder" ? (
          <FolderIcon />
        ) : (
          <AgentIcon />
        )}
      </span>
    );
  return (
    <div
      className={cx(
        "mapn",
        `mapn-${data.kind}`,
        data.working && "working",
        data.selected && "on",
        data.matched && "matched",
        data.dim && "dim",
        data.root && "root",
        data.flash && `flash-${data.flash}`,
      )}
      style={{ width: NODE_W, height: NODE_H }}
    >
      {data.working && <span className="mapn-ring" aria-hidden />}
      <Handle type="target" position={Position.Top} />
      {face}
      <div className="mapn-text">
        <div className="mapn-title">{data.title}</div>
        {data.sub && <div className="mapn-sub">{data.sub}</div>}
      </div>
      {/* Everything on a card stays inside it: the count of what waits, and the fold. */}
      {data.waiting > 0 && (
        <span className="mark-attention mapn-badge">{data.waiting}</span>
      )}
      {data.canFold && (
        <button
          type="button"
          className={cx("mapn-fold nodrag", data.folded && "folded")}
          title={data.folded ? "Unfold" : "Fold"}
          onClick={(e) => {
            e.stopPropagation();
            data.onFold(data.key);
          }}
        >
          {data.folded ? `+${data.hiddenKids}` : <ChevronRightIcon />}
        </button>
      )}
      <Handle type="source" position={Position.Bottom} />
      {/* Asks between agents leave and arrive on the right, into the lane beside the card. */}
      <Handle type="source" id="ask-out" position={Position.Right} />
      <Handle type="target" id="ask-in" position={Position.Right} />
    </div>
  );
}

// --- the ask wire ---------------------------------------------------------------------------

function AskEdge({ id, sourceX, sourceY, targetX, targetY, data }: EdgeProps) {
  const d = data as AskEdgeData;
  const gap = COLUMN - NODE_W;
  const off = (d.lane % 4) * 7;
  // Out to the lane beside the asker, along the gap above the asked agent's row, and down
  // the lane beside the asked agent into its side: only through the grid's empty lanes.
  const x1 = sourceX + gap / 2 - 10 + off;
  const x2 = targetX + gap / 2 - 10 + off;
  const laneY = targetY - NODE_H / 2 - LANE_ABOVE - off;
  const points: [number, number][] =
    Math.abs(x1 - x2) < 1
      ? [
          [sourceX, sourceY],
          [x1, sourceY],
          [x1, targetY],
          [targetX, targetY],
        ]
      : [
          [sourceX, sourceY],
          [x1, sourceY],
          [x1, laneY],
          [x2, laneY],
          [x2, targetY],
          [targetX, targetY],
        ];
  const path = rounded(points);
  // The label sits on the lane's run across the gap above the asked agent — on whichever
  // side of the wire dropping into that agent's card is longer, so it covers no wire but
  // its own. With no room on either side it shows only when the ask is picked.
  const across = Math.abs(x1 - x2) >= 1;
  const into = targetX - NODE_W / 2;
  const lo = Math.min(x1, x2);
  const hi = Math.max(x1, x2);
  const left: [number, number] = [lo + 10, Math.min(hi, into) - 14];
  const right: [number, number] = [Math.max(lo, into) + 14, hi - 10];
  const side = left[1] - left[0] >= right[1] - right[0] ? left : right;
  const room = across ? side[1] - side[0] : gap - 20;
  const labelX = across ? side[0] : x1 + 8;
  const labelY = across ? laneY : (sourceY + targetY) / 2;
  const showLabel = room >= 64 || d.selected;
  return (
    <>
      <path d={path} className="map-ask-glow" />
      <BaseEdge
        id={id}
        path={path}
        className={cx("map-ask", d.fresh && "fresh", d.selected && "on")}
      />
      {[0, 0.45, 0.9].map((delay, i) => (
        <circle
          key={delay}
          r={i === 0 ? 4.5 : 3}
          className="map-ask-dot"
          style={{ opacity: 1 - i * 0.3 }}
        >
          <animateMotion
            dur="2.6s"
            begin={`-${delay}s`}
            repeatCount="indefinite"
            path={path}
          />
        </circle>
      ))}
      <EdgeLabelRenderer>
        {showLabel && (
          <div
            className={cx("map-ask-label nodrag nopan", d.selected && "on")}
            style={{
              transform: `translate(0, -50%) translate(${labelX}px, ${labelY}px)`,
              maxWidth: Math.max(room, 64),
              // Above its own wire and the sparks running along it.
              zIndex: 1001,
            }}
            title={d.request.summary}
          >
            {d.request.summary}
            <small>{d.request.state.replace("_", " ")}</small>
          </div>
        )}
      </EdgeLabelRenderer>
    </>
  );
}

const NODE_TYPES = { map: MapNode };
const EDGE_TYPES = { ask: AskEdge };
