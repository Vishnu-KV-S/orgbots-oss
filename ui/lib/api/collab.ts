import { request } from "./client";

/**
 * Agents working together (`/v1/inbox`, `/v1/requests`, collaboration settings, the
 * project board and timeline). One function per endpoint: components never build a URL.
 */

const RT = "/rt/v1";

const json = (method: string, body?: unknown): RequestInit => ({
  method,
  headers: { "content-type": "application/json" },
  body: body === undefined ? undefined : JSON.stringify(body),
});

// --- the Inbox -------------------------------------------------------------------------

export type InboxAction =
  | "approve"
  | "always"
  | "deny"
  | "answer"
  | "open"
  | "retry"
  | "continue"
  | "reassign"
  | "dismiss"
  | "sign_in"
  | "use_saved"
  | "open_task"
  | "open_settings"
  | "raise_limit";

export interface InboxItem {
  id: string;
  kind:
    | "approval"
    | "sign_in"
    | "question"
    | "stopped"
    | "blocked"
    | "review"
    | "overdue"
    | "request"
    | "budget"
    | "allowance";
  title: string;
  detail: string;
  bot_id: string | null;
  bot_name: string;
  project_id: string | null;
  project_name: string | null;
  conversation_id: string | null;
  since: string;
  actions: InboxAction[];
  task_number?: number;
  bots?: string[];
}

export const listInbox = (signal?: AbortSignal, project?: string | null) =>
  request<{ items: InboxItem[]; count: number }>(
    `${RT}/inbox${project ? `?project=${project}` : ""}`,
    { signal },
  );

export const actOnInbox = (
  id: string,
  action: InboxAction,
  extra: { text?: string; to_bot_id?: string } = {},
) => request<{ done: boolean }>(`${RT}/inbox/${encodeURIComponent(id)}/act`, json("POST", { action, ...extra }));

// --- requests between agents ------------------------------------------------------------

export interface AgentRequest {
  id: string;
  kind: "message" | "handoff" | "helper" | "task_notice" | "group_mention";
  state:
    | "queued"
    | "working"
    | "waiting_person"
    | "answered"
    | "owned"
    | "done"
    | "dropped"
    | "failed"
    | "cancelled";
  state_reason: string;
  summary: string;
  from_bot_id: string | null;
  from_name: string | null;
  to_bot_id: string;
  to_name: string | null;
  project_id: string | null;
  task_id: string | null;
  hops: number;
  attempts: number;
  open: boolean;
  due_at: string | null;
  created_at: string;
  updated_at: string;
  finished_at: string | null;
}

export const listRequests = (
  filter: { project?: string | null; bot?: string | null } = {},
  signal?: AbortSignal,
) => {
  const params = new URLSearchParams();
  if (filter.project) params.set("project", filter.project);
  if (filter.bot) params.set("bot", filter.bot);
  const q = params.toString();
  return request<{ requests: AgentRequest[] }>(`${RT}/requests${q ? `?${q}` : ""}`, { signal });
};

export const retryRequest = (id: string) =>
  request<AgentRequest>(`${RT}/requests/${id}/retry`, json("POST", {}));
export const cancelRequest = (id: string) =>
  request<AgentRequest>(`${RT}/requests/${id}/cancel`, json("POST", {}));
export const reassignRequest = (id: string, toBotId: string) =>
  request<{ request_id: string }>(
    `${RT}/requests/${id}/reassign`,
    json("POST", { to_bot_id: toBotId }),
  );

// --- a bot: interrupt, resume, check-ins ----------------------------------------------------

export const interruptBot = (botId: string) =>
  request<{ run_id: string | null }>(`${RT}/bots/${botId}/interrupt`, json("POST", {}));

export const resumeTurn = (botId: string, messageId: string) =>
  request<{ run_id: string | null; queued: boolean }>(
    `${RT}/bots/${botId}/resume`,
    json("POST", { message_id: messageId }),
  );

export interface CheckIn {
  id: string;
  due_at: string | null;
  task: string;
  count: number;
}

export const listChecks = (botId: string, signal?: AbortSignal) =>
  request<{ checks: CheckIn[] }>(`${RT}/bots/${botId}/checks`, { signal });
export const cancelCheck = (botId: string, checkId: string) =>
  request<unknown>(`${RT}/bots/${botId}/checks/${checkId}`, { method: "DELETE" });

// --- collaboration settings ---------------------------------------------------------------

export type NotifyKind =
  | "needs_you"
  | "blocked"
  | "task_done"
  | "review"
  | "overdue"
  | "dropped"
  | "routine_failed"
  | "agent_replies";

export interface CollabSettings {
  max_hops: number;
  daily_bot_messages: number;
  project_agents_may_ask_main: boolean;
  wait_for_busy_minutes: number;
  on_drop: "tell_asker" | "tell_asker_and_me";
  interrupt_policy: "queue" | "interrupt";
  inner_needs_person: "ask_asker" | "ask_me";
  helper_timeout_minutes: number;
  max_continues: number;
  stale_after_hours: number;
  escalate_after_minutes: number;
  max_review_rounds: number;
  task_needs_person_review: boolean;
  max_escalations_per_hour: number;
  notify: NotifyKind[];
  quiet_hours: [string, string] | null;
  digest: "off" | "morning" | "evening";
  outage_retry: boolean;
  budget_daily_cents: number | null;
  budget_monthly_cents: number | null;
  max_queue_wait_minutes: number;
}

export type PresetName = "hands_off" | "close_watch" | "fast_team";

export interface SettingsView {
  settings: CollabSettings;
  source: Record<keyof CollabSettings, "default" | "org" | "scope">;
  stored: Partial<CollabSettings>;
  ceilings: Partial<Record<keyof CollabSettings, number>>;
  presets: Record<PresetName, Partial<CollabSettings>>;
}

export const projectSettings = (projectId: string, signal?: AbortSignal) =>
  request<SettingsView>(`${RT}/projects/${projectId}/settings`, { signal });

export const saveProjectSettings = (
  projectId: string,
  settings: Partial<Record<keyof CollabSettings, unknown>>,
  preset?: PresetName,
) =>
  request<SettingsView>(
    `${RT}/projects/${projectId}/settings`,
    json("PATCH", { settings, ...(preset ? { preset } : {}) }),
  );

export const mainSettings = (signal?: AbortSignal) =>
  request<SettingsView>(`${RT}/main/settings`, { signal });

export const saveMainSettings = (
  settings: Partial<Record<keyof CollabSettings, unknown>>,
  preset?: PresetName,
) => request<SettingsView>(`${RT}/main/settings`, json("PATCH", { settings, ...(preset ? { preset } : {}) }));

// --- the project board and timeline -------------------------------------------------------

export type TaskStatus = "todo" | "doing" | "review" | "blocked" | "done" | "cancelled";

export interface BoardTask {
  id: string;
  number: number;
  title: string;
  detail: string;
  status: TaskStatus;
  owner_bot_id: string | null;
  owner_name: string | null;
  notes: string;
  due_at: string | null;
  created_at: string;
  updated_at: string;
  done_at: string | null;
}

export const listTasks = (projectId: string, signal?: AbortSignal) =>
  request<{ tasks: BoardTask[] }>(`${RT}/projects/${projectId}/tasks`, { signal });

export const createTask = (
  projectId: string,
  fields: { title: string; detail?: string; owner_bot_id?: string | null; due_at?: string | null },
) => request<BoardTask>(`${RT}/projects/${projectId}/tasks`, json("POST", fields));

export const updateTask = (
  projectId: string,
  number: number,
  fields: {
    status?: TaskStatus;
    owner_bot_id?: string;
    unassign?: boolean;
    note?: string;
    due_at?: string | null;
    title?: string;
  },
) => request<BoardTask>(`${RT}/projects/${projectId}/tasks/${number}`, json("PATCH", fields));

export interface TimelineEvent {
  at: string;
  kind: "task" | "request" | "approval";
  text: string;
  state?: string;
  status?: string;
}

export const projectTimeline = (projectId: string, signal?: AbortSignal) =>
  request<{ events: TimelineEvent[] }>(`${RT}/projects/${projectId}/timeline`, { signal });
