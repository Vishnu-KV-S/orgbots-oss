# ui — the Orgbots web app

A Next.js app over the runtime: the workspace where you talk to your agents, and the
Project console where you watch and steer them as an organization.

Every call goes through `app/rt/[...path]/route.ts`, the proxy to the runtime's API. It
is the one file to read to know what this UI can reach. (It still forwards the
runtime's older `/v1/observe` and `/v1/control` surfaces — the YAML-spec layer — which
the web app no longer has screens for.)

## Running it

The API, from the repository root with the devstack up:

```bash
set -a; . ./.env; set +a
uvicorn runtime.api.app:app --port 8000
```

A worker, which is what makes agents actually work — runs, routines, asks between
agents:

```bash
python -m runtime.worker.main
```

Then the UI:

```bash
cd ui
npm install       # first time only
npm run dev       # http://localhost:3000
```

If the API is somewhere else, point the UI at it — this is read by the proxy route on
the server, so it is never exposed to the browser:

```bash
RUNTIME_API_URL=http://127.0.0.1:8010 npm run dev
```

`scripts/dev.sh` from the repository root starts all of it. `npm run build && npm start`
for the production build.

## What you get

**`/`** — the workspace. The sidebar lists your chats in sections: the main agent first,
then group chats, your own agents, each project with its agents folded under it, and
helpers. Each chat opens beside it, with the agent's computer and details in a pane.
⌘K searches agents, messages and commands. The account row at the sidebar's foot opens
Settings, the team, the Project console, the plan and the admin panels.

**`/projects`** — the Project console.

- **The tree**, on the left: the organization as its authority runs — the main agent
  and its helpers, each project with its lead, the project's other agents under the
  lead, every agent's helpers under it, and the agents in no project. Each node says
  what it is doing.
- Beside it, the workspace's own pages, reused as they are: **Everyone's work** (asks
  between agents, what needs attention, the team), **a project** (its board, agents at
  work, timeline and how its agents work) and **an agent** (its details: brief,
  routines, skills, memory, rules; Open chat; Stop).
- **The live map** (`/projects?view=map`): the same tree as a graph of wires that
  redraws every poll. Cards are one size on a grid with lanes between them, and an
  ask between two agents runs only along those lanes, so nothing is drawn over
  anything. An agent at work glows and the wire into it flows; an ask is moving dashes
  with sparks from asker to asked; an ask that ends ripples on the agent it was for;
  every change goes in the activity column. Click a card or an ask to inspect it —
  stop an agent, everyone working in a project, or an ask; reassign an ask; open a
  chat, a project or an agent. Find, fold, hide helpers, dim the idle, follow
  activity, zoom and fit.

The console reads and does exactly what the workspace's pages do — the same calls, the
same components; it is not a second way of changing an agent.

**`/platform`**, **`/reseller`** — the hosted service's admin and reseller panels.

**`/botlab`** — a harness for the robot heads: every preset side by side, no data.

## How the code is arranged

```
app/          routes. Thin — a route resolves params and renders a screen.
features/     one folder per thing the app does. Owns its data, its components, its
              state.
  bots/            the workspace: BotsScreen, the sidebar, conversations, panes,
                   dialogs; avatar/ is the robot heads (one WebGL stage, many faces)
  project-console/ the console: tree.ts (the organization as a tree), the screen,
                   LiveMap.tsx (the map, on @xyflow/react)
  billing/, platform/, reseller/, panel/   the hosted service's pieces
components/   reusable and domain-free: icons/ (Phosphor, light — the iOS app's
              glyphs) and ui/ (the primitive vocabulary).
lib/          the API client, formatting, generic hooks. No JSX except hooks.
```

**Faces.** Every agent's face is its live 3D head. A page draws all its heads on one
WebGL canvas (`BotStage`); a scrolling list, a dialog, a menu or the map gets a stage of
its own that scrolls and clips with it, and that stage makes its renderer only once a
face is on it.

CSS is global but owned: `app/globals.css` is only an import list, the layers live in
`styles/`, and every colour is a token in `styles/tokens.css` — one hue (the signal)
over neutrals, in light and dark.

## Notes

- Reads go through `lib/hooks/useResource.ts`, which polls and keeps the last good data
  on a failed poll; writes go through `lib/hooks/useAction.ts`, which is loud on failure
  and never retries on its own.
- After an action, screens refresh rather than patch state: the next poll is the one
  answer to what the organization is.
- The live map's layout is deterministic (a tidy top-down tree), so the same
  organization draws the same shape every time.
