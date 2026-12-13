import type { Bot, Project } from "@/lib/api/bots";

/**
 * The organization as a tree, the way its authority runs: the main agent at the root,
 * its own helpers under it, then each project — its lead, the project's other agents
 * under the lead, and every agent's helpers under that agent — then the agents that are
 * in no project. Pure: the same bots and projects always give the same tree.
 */
export type TreeNode =
  | { key: string; kind: "root"; title: string; children: TreeNode[] }
  | { key: string; kind: "agent"; bot: Bot; role: string | null; children: TreeNode[] }
  | { key: string; kind: "project"; project: Project; children: TreeNode[] }
  | { key: string; kind: "folder"; title: string; children: TreeNode[] };

const ROLE_ORDER: Record<string, number> = { lead: 0, reviewer: 1, member: 2 };

const byName = (a: Bot, b: Bot) => a.name.localeCompare(b.name);

/** Whether a helper sits with its parent: the parent is shown, and in the same project
 * (or neither in one). Otherwise it is placed on its own: as a head of its project, or
 * in Outside projects — once, never twice and never nowhere. */
function withParent(b: Bot, byId: Map<string, Bot>): boolean {
  const parent = b.parent_bot_id ? byId.get(b.parent_bot_id) : undefined;
  return parent !== undefined && (parent.project_id ?? null) === (b.project_id ?? null);
}

/** An agent, with its helpers (and theirs) under it. */
function agentNode(bot: Bot, all: Bot[], role: string | null = null): TreeNode {
  const byId = new Map(all.map((b) => [b.id, b]));
  const helpers = all
    .filter((b) => b.parent_bot_id === bot.id && withParent(b, byId))
    .sort(byName);
  return {
    key: `a:${bot.id}`,
    kind: "agent",
    bot,
    role,
    children: helpers.map((h) => agentNode(h, all)),
  };
}

/** A project: its lead first with the rest under it, or all of them side by side when
 * it has no lead yet. Helpers stay under the agent they help. */
function projectNode(project: Project, all: Bot[]): TreeNode {
  const team = all.filter((b) => b.project_id === project.id);
  const ids = new Set(team.map((b) => b.id));
  // Its heads: agents in it whose parent is not in it too (a helper rides with its lead).
  const heads = team
    .filter((b) => !b.parent_bot_id || !ids.has(b.parent_bot_id))
    .sort(
      (a, b) =>
        (ROLE_ORDER[a.role ?? "member"] ?? 3) - (ROLE_ORDER[b.role ?? "member"] ?? 3) ||
        byName(a, b),
    );
  const lead = heads.find((b) => b.role === "lead");
  const rest = heads.filter((b) => b !== lead);
  const children = lead
    ? [
        {
          ...agentNode(lead, all, "lead"),
          // The project's other agents report to its lead; its own helpers come first.
          children: [
            ...agentNode(lead, all).children,
            ...rest.map((b) => agentNode(b, all, b.role ?? "member")),
          ],
        } as TreeNode,
      ]
    : rest.map((b) => agentNode(b, all, b.role ?? "member"));
  return { key: `p:${project.id}`, kind: "project", project, children };
}

export function buildTree(bots: Bot[], projects: Project[]): TreeNode {
  const all = bots.filter((b) => !b.hidden);
  const mains = all.filter((b) => b.kind === "main" && !b.parent_bot_id).sort(byName);
  const projectNodes = [...projects]
    .sort((a, b) => a.name.localeCompare(b.name))
    .map((p) => projectNode(p, all));
  const byId = new Map(all.map((b) => [b.id, b]));
  // Agents in no project — or in one not listed (being deleted, say) — so none is lost.
  const known = new Set(projects.map((p) => p.id));
  const outside = all
    .filter(
      (b) =>
        (!b.project_id || !known.has(b.project_id)) &&
        !mains.includes(b) &&
        !(withParent(b, byId) && (!b.project_id || known.has(b.project_id))),
    )
    .sort(byName)
    .map((b) => agentNode(b, all));
  const outsideFolder: TreeNode[] = outside.length
    ? [{ key: "f:outside", kind: "folder", title: "Outside projects", children: outside }]
    : [];

  // One main agent: it is the root, and every project sits under it, as it runs them.
  if (mains.length === 1) {
    const main = agentNode(mains[0], all);
    return { ...main, children: [...main.children, ...projectNodes, ...outsideFolder] };
  }
  return {
    key: "root",
    kind: "root",
    title: "Your agents",
    children: [...mains.map((m) => agentNode(m, all)), ...projectNodes, ...outsideFolder],
  };
}

/** Every agent in a subtree, the node's own included. */
export function agentsIn(node: TreeNode): Bot[] {
  const own = node.kind === "agent" ? [node.bot] : [];
  return [...own, ...node.children.flatMap(agentsIn)];
}
