"use client";

import { PlusIcon, XMarkIcon } from "@/components/icons";
import { type CSSProperties, useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  type Bot,
  type ComputerStatus,
  computerStatus,
  deleteBot,
  duplicateBot,
  listBots,
  listGroups,
  listProjects,
  mainBot,
  markRead,
  type Project,
  updateProject,
  type Me,
  authMe,
  signOut,
  updateBot,
} from "@/lib/api/bots";
import { ApiUnreachable } from "@/components/ui";
import { ApiError } from "@/lib/api/client";
import {
  type SettingsTab,
  isSettingsTab,
  openSettings,
  useSettingsRequests,
} from "@/features/billing";
import { useResource } from "@/lib/hooks/useResource";
import { cx } from "@/lib/cx";
import { BotFace, BotStage, type Mood, PRESETS } from "./avatar";
import { Avatar } from "./components/Avatar";
import { Divider, useColumnWidth } from "./components/Divider";
import { ComputerPane } from "./components/ComputerPane";
import { Conversation, type Pane } from "./components/Conversation";
import { AgentsPage, InboxView, ProjectOverview } from "./components/CollabViews";
import { actOnInbox, listInbox, listRequests } from "@/lib/api/collab";
import { attentionCount } from "./lib/chats";
import { DetailsPane } from "./components/DetailsPane";
import { AppsPane } from "./components/AppsPane";
import { FilesPane } from "./components/FilesPane";
import { GroupConversation, GroupDialog } from "./components/GroupConversation";
import { NewBotView } from "./components/NewBot";
import { SkillsPane } from "./components/SkillsPane";
import {
  CommandPalette,
  DeleteBotDialog,
  Modal,
  SettingsDialog,
  SharedTemplateDialog,
  notificationsEnabled,
} from "./components/Dialogs";
import { BringInDialog, ProjectDialog } from "./components/ProjectDialogs";
import { Sidebar, type BotCommands } from "./components/Sidebar";
import { TeamDialog } from "./components/TeamDialog";
import { TwoStepSetting } from "./components/GeneralSettings";
import { AuthHead, AuthShell } from "./components/SignIn";
import { MeContext } from "./lib/me";
import { registerServiceWorker } from "./lib/push";
import { lookOf, useCatalogue } from "./lib/templates";

const LIST_MS = 2500;

/** How narrow and wide the dragged columns may go, in px. */
const SIDE_MIN = 220;
const SIDE_MAX = 480;
const PANE_MIN = 320;
const CONVO_MIN = 420;

const LINEUP_MOODS: Mood[] = ["idle", "browsing", "happy", "thinking", "speaking"];

/** A page in place of a conversation: the Agents page, or a project's overview — at a
 * task when a link to one opened it (`visit` tells two openings of it apart). */
type PageView = { kind: "agents" } | { kind: "project"; id: string; task?: number; visit?: number };

/** The page a URL names (`?agents`, `?project=…[&task=…]`), if any. */
function viewFrom(params: URLSearchParams): PageView | null {
  if (params.has("agents")) return { kind: "agents" };
  const project = params.get("project");
  if (!project) return null;
  const task = Number(params.get("task"));
  return { kind: "project", id: project, task: task > 0 ? task : undefined };
}

type Dialog =
  | "palette"
  | "settings"
  | "group"
  | "template"
  | "team"
  | "project"
  | { edit: Project }
  | { bring: Project }
  | { group: Project }
  | "inbox"
  | null;

/**
 * The bots workspace: sidebar → conversation → computer / details.
 *
 * Its main interaction is messaging a bot, then inspecting what it did, what it
 * produced and what it is asking for, inside that conversation. Selection lives in
 * the URL (`?bot=`), so a link opens the right conversation and Back works.
 */
export function BotsScreen() {
  const bots = useResource(listBots, { intervalMs: LIST_MS });
  const groups = useResource(listGroups, { intervalMs: LIST_MS });
  const projects = useResource(listProjects, { intervalMs: LIST_MS });
  // Bumped when the open agent's chat changes — a new one, or an earlier one opened —
  // so its conversation starts over.
  const [chatKey, setChatKey] = useState(0);
  // The inner conversation (between agents) being read, instead of the person's chat.
  const [inner, setInner] = useState<{ botId: string; conversationId: string } | null>(null);
  // A group chat is selected instead of a bot, never alongside one (`?group=`).
  const [groupId, setGroupId] = useState<string | null>(null);
  const computer = useResource<ComputerStatus>(computerStatus, {
    intervalMs: 5000,
  });
  const [selectedId, setSelectedId] = useState<string | null>(null);
  // A page in place of a conversation: the Agents page, or a project's overview — at a
  // task, when a link to one opened it (`?agents`, `?project=…[&task=…]`). The Inbox is
  // a sheet over whatever is open (`?inbox`).
  const [view, setView] = useState<PageView | null>(null);
  const inbox = useResource(listInbox, { intervalMs: LIST_MS });
  // Asks between agents, for how long one has been working for another in the list.
  const requestsFetcher = useCallback((signal: AbortSignal) => listRequests({}, signal), []);
  const requests = useResource(requestsFetcher, { intervalMs: LIST_MS });
  const openView = useCallback(
    (next: PageView) => {
      setView(next);
      setGroupId(null);
      setShowList(false);
      const url =
        next.kind === "project"
          ? `/?project=${next.id}${next.task ? `&task=${next.task}` : ""}`
          : "/?agents";
      window.history.pushState(null, "", url);
    },
    [],
  );
  const [pane, setPane] = useState<Pane>(null);
  // A file a conversation's activity line asked to open; the Files pane clears it.
  const [openFile, setOpenFile] = useState<string | null>(null);
  const openInFiles = useCallback((path: string) => {
    setOpenFile(path);
    setPane("files");
  }, []);
  const fileOpened = useCallback(() => setOpenFile(null), []);
  const [dialog, setDialog] = useState<Dialog>(null);
  // A shared template's token from `/?template=…`, until it is used or dismissed.
  const [templateToken, setTemplateToken] = useState<string | null>(null);
  const [toast, setToast] = useState<{
    text: string;
    undo?: () => void;
    /** A button other than Undo — "Upgrade", when the plan is full. */
    action?: { label: string; run: () => void };
  } | null>(null);
  // The Settings dialog's tab, and whether a checkout just came back to it. `n` remounts
  // it when something asks for a tab while it is already open.
  const [settings, setSettings] = useState<{
    tab: SettingsTab;
    returned: "done" | "cancelled" | null;
    n: number;
  }>({ tab: "general", returned: null, n: 0 });
  const showSettings = useCallback(
    (tab: SettingsTab = "general", returned: "done" | "cancelled" | null = null) => {
      setSettings((prev) => ({ tab, returned, n: prev.n + 1 }));
      setDialog("settings");
    },
    [],
  );
  useSettingsRequests(showSettings);
  const [showList, setShowList] = useState(false);
  // A skill Details asked the Skills pane to open.
  const [skillToOpen, setSkillToOpen] = useState<string | null>(null);
  const [deleting, setDeleting] = useState<Bot | null>(null);
  // The new-bot page, in place of the conversation; `template` skips to its setup, and
  // `project` makes a project agent there (without it, a main agent).
  const [creating, setCreating] = useState<{
    template: string | null;
    project?: { id: string; name: string } | null;
  } | null>(null);
  const startNew = useCallback(
    (template: string | null = null, project: { id: string; name: string } | null = null) => {
      setCreating({ template, project });
      setDialog(null);
      setShowList(false);
    },
    [],
  );
  // One from each main-level shelf on the empty workspace, as the gallery marks them.
  const gallery = useCatalogue("main");
  const featured = (gallery.data?.templates ?? []).filter((t) => t.featured).slice(0, 4);

  const list = bots.data?.bots ?? null;
  const selected = useMemo(
    () => (groupId ? null : (list?.find((b) => b.id === selectedId) ?? null)),
    [list, selectedId, groupId],
  );
  const group = useMemo(
    () => groups.data?.groups.find((g) => g.id === groupId) ?? null,
    [groups.data, groupId],
  );

  // The person has a main agent from the start: the first is made the first time it is
  // asked for, as on the phone.
  useEffect(() => {
    void mainBot().then(() => bots.refresh(), () => undefined);
  }, []); // eslint-disable-line react-hooks/exhaustive-deps

  const chatChanged = useCallback(() => {
    setChatKey((k) => k + 1);
    setInner(null);
  }, []);

  // --- selection, in the URL ----------------------------------------------------------
  useEffect(() => {
    const params = new URLSearchParams(window.location.search);
    setGroupId(params.get("group"));
    if (params.has("inbox")) setDialog("inbox");
    setView(viewFrom(params));
    const shared = params.get("template");
    if (shared) {
      setTemplateToken(shared);
      setDialog("template");
    }
    // `/?settings=billing[&billing=done|cancelled]` — where a checkout comes back to.
    const tab = params.get("settings");
    if (isSettingsTab(tab)) {
      const outcome = params.get("billing");
      const returned = outcome === "done" || outcome === "cancelled" ? outcome : null;
      showSettings(tab, returned);
      if (returned === "done") setToast({ text: "Payment received — updating your plan." });
      else if (returned === "cancelled") setToast({ text: "Checkout cancelled. Nothing was charged." });
      params.delete("settings");
      params.delete("billing");
      const rest = params.toString();
      window.history.replaceState(null, "", rest ? `/?${rest}` : "/");
    }
    const fromUrl = params.get("bot");
    let remembered: string | null = null;
    try {
      remembered = localStorage.getItem("last-bot");
    } catch {
      /* ignore */
    }
    setSelectedId(fromUrl ?? remembered);
    const onPop = () => {
      const now = new URLSearchParams(window.location.search);
      setGroupId(now.get("group"));
      setView(viewFrom(now));
      // A page in the URL keeps the chat that was open behind it.
      if (now.has("bot") || !viewFrom(now)) setSelectedId(now.get("bot"));
    };
    window.addEventListener("popstate", onPop);
    return () => window.removeEventListener("popstate", onPop);
  }, []);

  const selectGroup = useCallback((id: string | null) => {
    setView(null);
    setGroupId(id);
    setCreating(null);
    setShowList(false);
    window.history.pushState(null, "", id ? `/?group=${id}` : "/");
  }, []);

  const select = useCallback((id: string | null) => {
    setView(null);
    setSelectedId(id);
    setGroupId(null);
    setCreating(null);
    setInner(null);
    setShowList(false);
    const url = id ? `/?bot=${id}` : "/";
    window.history.pushState(null, "", url);
    try {
      if (id) localStorage.setItem("last-bot", id);
    } catch {
      /* ignore */
    }
  }, []);

  // A remembered bot that no longer exists falls back to the first one — except a
  // bot created a moment ago, which the list in hand simply predates.
  const justCreated = useRef<string | null>(null);
  useEffect(() => {
    if (!list) return;
    if (justCreated.current && list.some((b) => b.id === justCreated.current)) {
      justCreated.current = null;
    }
    if (selectedId && selectedId === justCreated.current) return;
    // The first main agent before anyone else: it is the one that knows everything.
    const first = () =>
      list.find((b) => b.kind === "main" && !b.hidden && !b.parent_bot_id)?.id ??
      list.find((b) => !b.hidden)?.id ??
      null;
    if (selectedId && !list.some((b) => b.id === selectedId)) {
      setSelectedId(first());
    } else if (!selectedId && list.length > 0) {
      setSelectedId(first() ?? list[0].id);
    }
  }, [list, selectedId]);

  // The service worker that shows push notifications (it caches nothing). Registered on
  // load so a device that turned push on keeps receiving after the worker updates.
  useEffect(() => {
    void registerServiceWorker();
  }, []);

  // Who is signed in, when the runtime has members. A browser without a session goes
  // to sign in, and comes back here after.
  const [me, setMe] = useState<Me | null>(null);
  const [twoStepRequired, setTwoStepRequired] = useState(false);
  // Nothing of the workspace is drawn until this answers: a signed-out browser would
  // otherwise see it flash before the redirect. A failed check (the runtime down) still
  // shows the workspace, which reports the outage itself.
  const [signedIn, setSignedIn] = useState(false);
  useEffect(() => {
    authMe().then(
      ({ mode, member, two_step_required }) => {
        if (mode === "members" && !member) {
          const back = window.location.pathname + window.location.search;
          window.location.replace(`/signin?return_to=${encodeURIComponent(back)}`);
          return;
        }
        setMe(member);
        setTwoStepRequired(Boolean(two_step_required));
        setSignedIn(true);
      },
      () => setSignedIn(true),
    );
  }, []);

  // --- ⌘K -----------------------------------------------------------------------------
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
        e.preventDefault();
        setDialog((d) => (d === "palette" ? null : "palette"));
      }
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, []);

  // --- notifications: a bot that just became unread, while you are not looking --------
  const previous = useRef<Map<string, boolean>>(new Map());
  useEffect(() => {
    if (!list) return;
    const before = previous.current;
    const unreadCount = list.filter((b) => b.unread || b.needs_attention).length;
    document.title = unreadCount > 0 ? `(${unreadCount}) Orgbots` : "Orgbots";
    for (const bot of list) {
      const was = before.get(bot.id);
      const now = bot.unread || bot.needs_attention;
      const looking = bot.id === selectedId && document.visibilityState === "visible";
      if (was === false && now && !looking && notificationsEnabled()) {
        if ("Notification" in window && Notification.permission === "granted") {
          const n = new Notification(bot.name, {
            body: bot.needs_attention ? "Needs your attention" : (bot.last_message?.content ?? ""),
            tag: bot.id,
          });
          n.onclick = () => {
            window.focus();
            select(bot.id);
          };
        }
      }
      before.set(bot.id, now);
    }
  }, [list, selectedId, select]);

  // --- commands -----------------------------------------------------------------------
  const refresh = bots.refresh;
  const inboxRefresh = inbox.refresh;
  const openTask = useCallback(
    // Each link is its own visit, so the board brings the task into view again.
    (projectId: string, task: number) =>
      openView({ kind: "project", id: projectId, task, visit: Date.now() }),
    [openView],
  );
  const commands: BotCommands = useMemo(
    () => ({
      edit: (bot) => {
        select(bot.id);
        setPane("details");
      },
      duplicate: async (bot) => {
        let copy: Bot;
        try {
          copy = await duplicateBot(bot.id);
        } catch (cause) {
          const full = cause instanceof ApiError && cause.status === 402;
          setToast({
            text: (cause as Error).message,
            action: full ? { label: "Upgrade", run: () => openSettings("billing") } : undefined,
          });
          return;
        }
        refresh();
        select(copy.id);
        setToast({
          text: `Duplicated ${bot.name}. Memory and history were not copied.`,
        });
      },
      togglePin: async (bot) => {
        await updateBot(bot.id, { pinned: !bot.pinned });
        refresh();
      },
      toggleHidden: async (bot) => {
        await updateBot(bot.id, { hidden: !bot.hidden });
        refresh();
        setToast({
          text: bot.hidden
            ? `${bot.name} is visible again.`
            : `${bot.name} is hidden. Its work continues.`,
          undo: async () => {
            await updateBot(bot.id, { hidden: bot.hidden });
            refresh();
          },
        });
      },
      toggleRead: async (bot) => {
        await markRead(bot.id, !bot.unread);
        refresh();
      },
      remove: (bot) => setDeleting(bot),
      resume: async (item) => {
        const how = item.actions.includes("continue") ? "continue" : "retry";
        try {
          await actOnInbox(item.id, how);
          inboxRefresh();
          refresh();
        } catch (cause) {
          setToast({ text: (cause as Error).message });
        }
      },
    }),
    [refresh, select, selectedId, inboxRefresh],
  );

  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => setToast(null), 5000);
    return () => clearTimeout(t);
  }, [toast]);

  const created = (bot: Bot) => {
    justCreated.current = bot.id;
    setDialog(null);
    refresh();
    select(bot.id);
  };

  // The sidebar's and the pane's widths, as the person dragged them; the transcript
  // between them keeps at least CONVO_MIN.
  const [sideWidth, setSideWidth] = useColumnWidth("bots-side-width");
  const [paneWidth, setPaneWidth] = useColumnWidth("bots-pane-width");
  const paneBody = useRef<HTMLDivElement>(null);
  const widthOf = (selector: string) =>
    document.querySelector(selector)?.getBoundingClientRect().width ?? 0;
  const columns = {
    "--side-w": sideWidth ? `${sideWidth}px` : undefined,
    "--pane-w": paneWidth ? `${paneWidth}px` : undefined,
  } as CSSProperties;

  const screen = (
    <BotStage>
      <div
        className={cx("bots", selected && pane && !creating && "with-pane", showList && "show-list")}
        style={columns}
      >
        <Sidebar
          edge={
            <Divider
              edge="right"
              label="Resize the sidebar"
              width={sideWidth}
              onWidth={setSideWidth}
              bounds={() => ({
                min: SIDE_MIN,
                max: Math.min(SIDE_MAX, window.innerWidth - widthOf(".bpane") - CONVO_MIN),
              })}
            />
          }
          bots={list}
          selectedId={selectedId}
          onSelect={select}
          onNew={() => startNew()}
          onSearch={() => setDialog("palette")}
          onSettings={() => showSettings()}
          commands={commands}
          computer={computer.data}
          error={bots.error}
          groups={groups.data?.groups ?? null}
          selectedGroupId={groupId}
          onSelectGroup={selectGroup}
          onNewGroup={() => setDialog("group")}
          me={me}
          projects={projects.data?.projects ?? null}
          onNewProject={() => setDialog("project")}
          inbox={inbox.data?.items ?? []}
          requests={requests.data?.requests ?? []}
          attention={attentionCount(inbox.data?.items ?? [])}
          onInbox={() => setDialog("inbox")}
          onAgents={() => openView({ kind: "agents" })}
          view={view?.kind ?? null}
          onProject={(project, action) => {
            if (action === "overview") openView({ kind: "project", id: project.id });
            else if (action === "agent") startNew(null, { id: project.id, name: project.name });
            else if (action === "edit") setDialog({ edit: project });
            else if (action === "bring") setDialog({ bring: project });
            else setDialog({ group: project });
          }}
          onTeam={() => setDialog("team")}
          onSignOut={() => {
            void signOut().finally(() => window.location.replace("/signin"));
          }}
        />

        {view?.kind === "agents" ? (
          <AgentsPage
            bots={list ?? []}
            projects={projects.data?.projects ?? []}
            inbox={inbox.data?.items ?? []}
            onOpenBot={select}
            onOpenProject={(id) => openView({ kind: "project", id })}
            onOpenTask={openTask}
            onInboxChanged={inbox.refresh}
          />
        ) : view?.kind === "project" &&
          projects.data?.projects.some((p) => p.id === view.id) ? (
          <ProjectOverview
            key={`${view.id}/${view.task ?? ""}/${view.visit ?? ""}`}
            focusTask={view.task ?? null}
            project={projects.data.projects.find((p) => p.id === view.id)!}
            bots={list ?? []}
            onOpenBot={select}
            onClose={() => select(selectedId)}
          />
        ) : creating ? (
          <NewBotView
            key={`${creating.project?.id ?? "main"}/${creating.template ?? "gallery"}`}
            initial={creating.template}
            project={creating.project ?? null}
            onClose={() => setCreating(null)}
            onCreated={created}
          />
        ) : group ? (
          <GroupConversation
            key={group.id}
            group={group}
            bots={list ?? []}
            onChanged={groups.refresh}
            onDeleted={() => {
              selectGroup(null);
              groups.refresh();
            }}
            onOpenBot={select}
          />
        ) : selected ? (
          <Conversation
            key={
              inner?.botId === selected.id
                ? `${selected.id}/inner`
                : `${selected.id}/${chatKey}`
            }
            conversationId={inner?.botId === selected.id ? inner.conversationId : null}
            onChats={chatChanged}
            onReadInner={(conversationId) => setInner({ botId: selected.id, conversationId })}
            onWithYou={() => setInner(null)}
            onOpenThread={(botId, conversationId) => {
              select(botId);
              setInner({ botId, conversationId });
            }}
            bot={selected}
            bots={list ?? []}
            pane={pane}
            onPane={setPane}
            onBack={() => (inner ? setInner(null) : setShowList(true))}
            onChanged={refresh}
            onOpenFile={openInFiles}
          />
        ) : (
          <section className="convo">
            {bots.error && !list ? (
              <div className="welcome">
                <ApiUnreachable detail={bots.error} />
              </div>
            ) : (
              <div className="welcome">
                <div className="lineup" aria-hidden>
                  {PRESETS.map((p, i) => (
                    <BotFace
                      key={p.name}
                      appearance={p.appearance}
                      mood={LINEUP_MOODS[i % LINEUP_MOODS.length]}
                      size={130}
                      seed={p.name}
                    />
                  ))}
                </div>
                <h1>Your AI agents</h1>
                <p>
                  Create agents for different jobs. Each one has its own browser screen on a shared
                  cloud computer, remembers your preferences, shows every step it takes, and asks
                  before anything consequential.
                </p>
                <div className="templates">
                  {featured.map((t) => (
                    <button
                      key={t.key}
                      type="button"
                      className="template"
                      onClick={() => startNew(t.key)}
                    >
                      <Avatar appearance={lookOf(t)} size={34} live />
                      <strong>{t.name}</strong>
                      <span>{t.blurb}</span>
                    </button>
                  ))}
                </div>
                <button type="button" className="pbtn primary" onClick={() => startNew()}>
                  <PlusIcon /> Create an agent
                </button>
              </div>
            )}
          </section>
        )}

        {selected && pane && !creating && (
          <aside
            className="bpane"
            aria-label={
              pane === "computer"
                ? "Computer"
                : pane === "files"
                  ? "Team files"
                  : pane === "skills"
                    ? "Skills"
                    : pane === "apps"
                      ? "Apps"
                      : "Details"
            }
          >
            <Divider
              edge="left"
              label="Resize the pane"
              width={paneWidth}
              onWidth={setPaneWidth}
              bounds={() => ({
                min: PANE_MIN,
                max: window.innerWidth - widthOf(".bside") - CONVO_MIN,
              })}
            />
            <div className="bpane-tabs">
              <div className="seg">
              <button
                type="button"
                className={cx("tab", pane === "computer" && "on")}
                onClick={() => setPane("computer")}
              >
                Computer
              </button>
              <button
                type="button"
                className={cx("tab", pane === "files" && "on")}
                onClick={() => setPane("files")}
              >
                Files
              </button>
              <button
                type="button"
                className={cx("tab", pane === "skills" && "on")}
                onClick={() => setPane("skills")}
              >
                Skills
              </button>
              <button
                type="button"
                className={cx("tab", pane === "apps" && "on")}
                onClick={() => setPane("apps")}
              >
                Apps
              </button>
              <button
                type="button"
                className={cx("tab", pane === "details" && "on")}
                onClick={() => setPane("details")}
              >
                Details
              </button>
              </div>
              <span style={{ flex: 1 }} />
              <button
                type="button"
                className="ibtn"
                onClick={() => setPane(null)}
                aria-label="Close pane"
              >
                <XMarkIcon />
              </button>
            </div>
            <div className="bpane-body" ref={paneBody}>
              {pane === "computer" ? (
                <ComputerPane key={selected.id} bot={selected} />
              ) : pane === "skills" ? (
                <SkillsPane
                  bots={list ?? []}
                  current={selected}
                  openId={skillToOpen}
                  onOpened={() => setSkillToOpen(null)}
                />
              ) : pane === "apps" ? (
                <AppsPane />
              ) : pane === "files" ? (
                <FilesPane
                  key={selected.team_id}
                  bot={selected}
                  openPath={openFile}
                  onOpened={fileOpened}
                />
              ) : (
                // Its own stage inside the pane's scroller, so the designer's big head
                // scrolls with the pane and is clipped by it, not drawn over the tabs.
                <BotStage scroller={paneBody}>
                  <DetailsPane
                    key={selected.id}
                    bot={selected}
                    bots={list ?? []}
                    onSelect={select}
                    onChanged={refresh}
                    onOpenSkills={(id) => {
                      setSkillToOpen(id ?? null);
                      setPane("skills");
                    }}
                    onDuplicate={() => void commands.duplicate(selected)}
                    onDelete={() => void commands.remove(selected)}
                  />
                </BotStage>
              )}
            </div>
          </aside>
        )}

        {deleting && (
          <DeleteBotDialog
            bot={deleting}
            bots={list ?? []}
            onClose={() => setDeleting(null)}
            onDelete={async (withHelpers) => {
              const result = await deleteBot(deleting.id, withHelpers);
              if (selectedId && result.deleted.includes(selectedId)) select(null);
              setDeleting(null);
              refresh();
              const extra = result.deleted.length - 1;
              setToast({
                text:
                  extra > 0
                    ? `Deleted ${deleting.name} and ${extra} helper${extra === 1 ? "" : "s"}.`
                    : `Deleted ${deleting.name}.`,
              });
            }}
          />
        )}
        {dialog === "template" && templateToken && (
          <SharedTemplateDialog
            token={templateToken}
            onClose={() => {
              setDialog(null);
              setTemplateToken(null);
              window.history.replaceState(null, "", "/");
            }}
            onCreated={(bot) => {
              setTemplateToken(null);
              created(bot);
            }}
          />
        )}
        {dialog === "group" && (
          <GroupDialog
            bots={list ?? []}
            onClose={() => setDialog(null)}
            onSaved={(g) => {
              setDialog(null);
              groups.refresh();
              selectGroup(g.id);
            }}
          />
        )}
        {dialog === "project" && (
          <ProjectDialog
            onClose={() => setDialog(null)}
            onSaved={() => {
              setDialog(null);
              projects.refresh();
            }}
          />
        )}
        {dialog && typeof dialog === "object" && "edit" in dialog && (
          <ProjectDialog
            project={dialog.edit}
            onClose={() => setDialog(null)}
            onSaved={() => {
              setDialog(null);
              projects.refresh();
            }}
            onDeleted={() => {
              setDialog(null);
              projects.refresh();
              refresh();
            }}
          />
        )}
        {dialog && typeof dialog === "object" && "bring" in dialog && (
          <BringInDialog
            project={dialog.bring}
            bots={list ?? []}
            onClose={() => setDialog(null)}
            onSaved={() => {
              setDialog(null);
              projects.refresh();
              refresh();
            }}
          />
        )}
        {dialog && typeof dialog === "object" && "group" in dialog && (
          <GroupDialog
            bots={(list ?? []).filter((b) => b.project_id === dialog.group.id)}
            onClose={() => setDialog(null)}
            onSaved={(g) => {
              const project = dialog.group;
              setDialog(null);
              // The group belongs to the project, and is listed under it.
              void updateProject(project.id, { add_groups: [g.id] }).then(() => {
                projects.refresh();
                groups.refresh();
                selectGroup(g.id);
              });
            }}
          />
        )}
        {dialog === "inbox" && (
          <Modal
            title="Inbox"
            onClose={() => {
              setDialog(null);
              // Only the Inbox leaves the URL: whatever else it names stays.
              const params = new URLSearchParams(window.location.search);
              if (params.has("inbox")) {
                params.delete("inbox");
                const rest = params.toString();
                window.history.replaceState(null, "", rest ? `/?${rest}` : "/");
              }
            }}
          >
            <InboxView
              sheet
              bots={list ?? []}
              projects={projects.data?.projects ?? []}
              onOpenBot={(id) => {
                setDialog(null);
                select(id);
              }}
              onOpenProject={(id) => {
                setDialog(null);
                openView({ kind: "project", id });
              }}
              onOpenTask={(id, task) => {
                setDialog(null);
                openTask(id, task);
              }}
            />
          </Modal>
        )}
        {dialog === "palette" && (
          <CommandPalette
            bots={list ?? []}
            onClose={() => setDialog(null)}
            onSelectBot={select}
            onNew={() => startNew()}
            onSettings={() => showSettings()}
          />
        )}
        {dialog === "settings" && (
          <SettingsDialog
            key={settings.n}
            initialTab={settings.tab}
            returned={settings.returned}
            onClose={() => setDialog(null)}
            computer={computer.data}
          />
        )}
        {dialog === "team" && me && <TeamDialog me={me} onClose={() => setDialog(null)} />}

        {toast && (
          <div className="toast" role="status">
            {toast.text}
            {toast.undo && (
              <button
                type="button"
                onClick={() => {
                  void toast.undo?.();
                  setToast(null);
                }}
              >
                Undo
              </button>
            )}
            {toast.action && (
              <button
                type="button"
                onClick={() => {
                  toast.action?.run();
                  setToast(null);
                }}
              >
                {toast.action.label}
              </button>
            )}
          </div>
        )}
      </div>
    </BotStage>
  );
  if (!signedIn) return null;
  if (twoStepRequired) {
    // The server refuses everything else until it is on (RUNTIME_REQUIRE_TWO_STEP_FOR_ADMINS).
    return (
      <AuthShell
        wide
        foot={
          <>
            Signed in as {me?.email ?? "you"} ·{" "}
            <button
              type="button"
              className="signin-link"
              onClick={() => void signOut().finally(() => window.location.replace("/signin"))}
            >
              Sign out
            </button>
          </>
        }
      >
        {/* A non-breaking hyphen: "two-step" never splits across the headline's lines. */}
        <AuthHead title="Turn on two‑step sign-in">
          Owners and admins here also sign in with an authenticator app. Set it up, save your
          recovery codes, then continue.
        </AuthHead>
        <div className="form signin-form signin-box">
          <TwoStepSetting />
          <button
            type="button"
            className="pbtn primary signin-submit"
            onClick={() => window.location.reload()}
          >
            Continue
          </button>
        </div>
      </AuthShell>
    );
  }
  return <MeContext.Provider value={me}>{screen}</MeContext.Provider>;
}
