import {
  ArrowDownTrayIcon,
  ArrowLeftIcon,
  ArrowPathIcon,
  ArrowRightIcon,
  ArrowsUpDownIcon,
  ArrowTurnDownLeftIcon,
  ArrowUpTrayIcon,
  BookmarkIcon,
  BookmarkSlashIcon,
  BookOpenIcon,
  CalculatorIcon,
  CalendarCheckIcon,
  CalendarIcon,
  CalendarPlusIcon,
  CalendarXIcon,
  ChatBubbleLeftEllipsisIcon,
  ChatBubbleLeftRightIcon,
  ChatReadIcon,
  ChevronUpDownIcon,
  ClipboardDocumentCheckIcon,
  ClipboardDocumentListIcon,
  ClipboardIcon,
  ClockIcon,
  CommandLineIcon,
  CursorArrowRaysIcon,
  CursorArrowRippleIcon,
  DocumentArrowDownIcon,
  DocumentDuplicateIcon,
  DocumentPlusIcon,
  DocumentTextIcon,
  EyeIcon,
  FolderArrowDownIcon,
  FolderIcon,
  FolderMinusIcon,
  FolderOpenIcon,
  FolderPlusIcon,
  FolderUserIcon,
  GlobeAltIcon,
  IdBadgeIcon,
  KeyIcon,
  ListBulletIcon,
  ListChecksIcon,
  ListPlusIcon,
  MagnifyingGlassIcon,
  PaperClipIcon,
  PaperPlaneIcon,
  PauseCircleIcon,
  PencilIcon,
  PencilSquareIcon,
  ShieldCheckIcon,
  SkillsIcon,
  Squares2X2Icon,
  StopCircleIcon,
  TableCellsIcon,
  TableEditIcon,
  TableRowsIcon,
  TargetIcon,
  TrashIcon,
  UserMinusIcon,
  UserPlusIcon,
  ViewfinderCircleIcon,
} from "@/components/icons";
import type { BotAction } from "@/lib/api/bots";

/** One action, the way a person would say it. */
export function describeAction(action: BotAction | undefined): string {
  if (!action) return "";
  const target = action.element_label
    ? `“${action.element_label}”`
    : action.element !== undefined
      ? `[${action.element}]`
      : "";
  switch (action.type) {
    case "navigate":
      return `Open ${action.url ?? ""}`;
    case "click":
      return `Click ${target}`;
    case "type":
      return `Type ${action.secret ? "••••••" : `“${action.text ?? ""}”`} into ${target}${
        action.submit ? " and press Enter" : ""
      }`;
    case "press":
      return `Press ${action.key ?? ""}`;
    case "select":
      return `Choose “${action.option ?? ""}” in ${target}`;
    case "scroll":
      return `Scroll ${action.direction ?? "down"}`;
    case "hover":
      return `Hover over ${target}`;
    case "back":
      return "Go back";
    case "forward":
      return "Go forward";
    case "reload":
      return "Reload the page";
    case "wait":
      return `Wait ${action.seconds ?? 1}s`;
    case "upload":
      return `Upload ${
        (action.paths ?? []).map((p) => p.split("/").pop()).join(", ") || "a file"
      } into ${target}`;
    case "copy":
      return action.text
        ? `Copy “${action.text}”`
        : action.find
          ? `Copy the text around “${action.find}”`
          : action.element !== undefined
            ? `Copy ${target}`
            : "Copy the selection";
    case "paste":
      return `Paste into ${target}${action.submit ? " and press Enter" : ""}`;
    case "download":
      return action.element !== undefined ? `Download ${target}` : `Download ${action.url ?? ""}`;
    case "point":
    case "desktop_click":
      return `Click “${action.aim ?? ""}” on the screen${
        action.text ? `, type “${action.text}”` : ""
      }${action.key ? `, press ${action.key}` : ""}`;
    case "attach":
      return `Attach ${(action.paths ?? []).map((p) => p.split("/").pop()).join(", ")}`;
    case "remember":
      return action.bot ? `Teach ${action.bot}` : "Save to memory";
    case "forget":
      return action.bot ? `Remove a memory from ${action.bot}` : "Forget a memory";
    case "recall":
      return `Recall “${action.text ?? ""}”`;
    case "update_brief":
      return action.bot ? `Update ${action.bot}'s brief` : "Update own brief";
    case "create_bot":
      return `Create helper “${action.bot ?? ""}”${action.label ? ` — ${action.label}` : ""}`;
    case "ask_bot":
      return `Ask ${action.bot ?? "helper"}: ${action.text ?? ""}`;
    case "bot_answer":
      return `${action.bot ?? "Helper"} answered`;
    case "observe":
      return "Look at the page";
    case "plan":
      return "Plan";
    case "request":
      return "Your request, as I read it";
    case "look":
      return `Look at the screen: “${action.text ?? ""}”`;
    case "sign_in":
      return action.via === "saved"
        ? `Sign in to ${action.host ?? ""} with saved login ${action.label ?? ""}`.trim()
        : `Fill in the ${action.host ?? ""} form with your details`;
    case "list_files":
      return action.text
        ? `Search team files for “${action.text}”`
        : `Look in ${action.path && action.path !== "/" ? action.path : "the team files"}`;
    case "read_file":
      return `Read ${action.path ?? "a file"}`;
    case "write_file":
      return `Write ${action.path ?? "a file"}`;
    case "append_file":
      return `Add to ${action.path ?? "a file"}`;
    case "edit_file":
      return `Edit ${action.path ?? "a file"}`;
    case "move_file":
      return `Move ${action.path ?? "a file"} to ${action.to ?? ""}`;
    case "delete_file":
      return `Delete ${action.path ?? "a file"}`;
    case "use_connector":
      return `Use ${action.text ?? "a connected app"}`;
    case "review":
      return `Auto Review: ${
        action.verdict === "allow" ? "allowed" : action.verdict === "deny" ? "refused" : "asked you"
      } — ${action.text ?? ""}`;
    case "run_command":
      return `Run a command ${action.local ? "on your computer" : "in the sandbox"}: ${
        action.text ?? ""
      }`;
    case "copy_file":
      return `Copy ${action.path ?? "a file"} to ${action.to ?? ""}`;
    case "save_skill":
      return `Save skill /${action.name ?? ""}`;
    case "use_skill":
      return `Use skill /${action.name ?? ""}`;
    case "save_routine":
      return `Save routine “${action.name ?? ""}”`;
    case "delete_routine":
      return `Delete routine “${action.name ?? ""}”`;
    case "check_back":
      return `Check back in ${minutes(action.in_minutes ?? 0)}`;
    case "cancel_check":
      return "Stop checking back";
    case "web_search":
      return `Search the web for “${action.text ?? ""}”`;
    case "read_chat":
      return `Read ${action.bot || "an agent"}'s chat`;
    case "message_bot":
      return `Message ${action.bot || "an agent"}${action.text ? `: ${action.text}` : ""}`;
    case "stop_bot":
      return `Stop ${action.bot === "everyone" ? "every agent" : action.bot || "an agent"}`;
    case "delete_bot":
      return `Delete ${action.bot || "an agent"}`;
    case "calculate":
      return action.text ? `Calculate ${action.text}` : "Calculate";
    case "list_sheets":
      return "Look at the sheets";
    case "read_sheet":
      return `Read ${action.sheet ? `sheet “${action.sheet}”` : "a sheet"}`;
    case "write_sheet":
      return `Write to ${action.sheet ? `sheet “${action.sheet}”` : "a sheet"}`;
    case "list_events":
      return "Look at the calendar";
    case "create_event":
      return `Add “${action.title ?? "an event"}” to the calendar`;
    case "update_event":
      return `Change “${action.title ?? "an event"}”`;
    case "cancel_event":
      return `Cancel “${action.title ?? "an event"}”`;
    case "assign_role":
      return `Make ${action.bot || "an agent"} ${action.role ?? "a member"}`;
    case "create_task":
      return `Add task${action.number ? ` #${action.number}` : ""}${action.title ? ` “${action.title}”` : ""}`;
    case "update_task":
      return `Update task${action.number ? ` #${action.number}` : ""}${
        action.status ? ` to ${action.status.replace(/_/g, " ")}` : ""
      }`;
    case "create_project":
      return `Create project “${action.project ?? ""}”`;
    case "update_project":
      return `Update project “${action.project ?? ""}”`;
    case "add_to_project":
      return `Add ${action.bot || "an agent"} to ${action.project ?? "a project"}`;
    case "delete_project":
      return `Delete project “${action.project ?? ""}”`;
    default:
      return action.type;
  }
}

type Icon = typeof GlobeAltIcon;

export const ACTION_ICON: Record<string, Icon> = {
  navigate: GlobeAltIcon,
  click: CursorArrowRaysIcon,
  type: PencilIcon,
  press: ArrowTurnDownLeftIcon,
  select: ChevronUpDownIcon,
  scroll: ArrowsUpDownIcon,
  hover: CursorArrowRippleIcon,
  back: ArrowLeftIcon,
  forward: ArrowRightIcon,
  reload: ArrowPathIcon,
  wait: PauseCircleIcon,
  upload: ArrowUpTrayIcon,
  copy: ClipboardDocumentCheckIcon,
  paste: ClipboardIcon,
  download: ArrowDownTrayIcon,
  point: CursorArrowRaysIcon,
  desktop_click: CursorArrowRaysIcon,
  attach: PaperClipIcon,
  remember: BookmarkIcon,
  forget: BookmarkSlashIcon,
  recall: BookOpenIcon,
  update_brief: ClipboardDocumentListIcon,
  create_bot: UserPlusIcon,
  ask_bot: ChatBubbleLeftRightIcon,
  bot_answer: ChatBubbleLeftEllipsisIcon,
  observe: ViewfinderCircleIcon,
  plan: ListBulletIcon,
  sign_in: KeyIcon,
  look: EyeIcon,
  list_files: FolderOpenIcon,
  read_file: DocumentTextIcon,
  write_file: DocumentPlusIcon,
  append_file: DocumentArrowDownIcon,
  edit_file: PencilSquareIcon,
  move_file: FolderArrowDownIcon,
  delete_file: TrashIcon,
  review: ShieldCheckIcon,
  use_connector: Squares2X2Icon,
  run_command: CommandLineIcon,
  copy_file: DocumentDuplicateIcon,
  save_skill: SkillsIcon,
  use_skill: SkillsIcon,
  save_routine: ClockIcon,
  delete_routine: ClockIcon,
  check_back: ClockIcon,
  cancel_check: ClockIcon,
  request: TargetIcon,
  web_search: MagnifyingGlassIcon,
  read_chat: ChatReadIcon,
  message_bot: PaperPlaneIcon,
  stop_bot: StopCircleIcon,
  delete_bot: UserMinusIcon,
  calculate: CalculatorIcon,
  list_sheets: TableRowsIcon,
  read_sheet: TableCellsIcon,
  write_sheet: TableEditIcon,
  list_events: CalendarIcon,
  create_event: CalendarPlusIcon,
  update_event: CalendarCheckIcon,
  cancel_event: CalendarXIcon,
  assign_role: IdBadgeIcon,
  create_task: ListPlusIcon,
  update_task: ListChecksIcon,
  create_project: FolderPlusIcon,
  update_project: FolderIcon,
  add_to_project: FolderUserIcon,
  delete_project: FolderMinusIcon,
};

function minutes(n: number): string {
  if (n < 90) return `${n} minute${n === 1 ? "" : "s"}`;
  const hours = Math.round(n / 60);
  return `${hours} hour${hours === 1 ? "" : "s"}`;
}

/** File steps a person can follow into the Files pane (a deleted file is in the trash). */
export const OPENS_FILE = new Set([
  "read_file",
  "write_file",
  "append_file",
  "edit_file",
  "move_file",
]);

export function timeAgo(iso: string): string {
  const seconds = Math.max(0, (Date.now() - new Date(iso).getTime()) / 1000);
  if (seconds < 45) return "now";
  if (seconds < 3600) return `${Math.round(seconds / 60)}m`;
  if (seconds < 86_400) return `${Math.round(seconds / 3600)}h`;
  return `${Math.round(seconds / 86_400)}d`;
}

export function initials(name: string): string {
  const parts = name.trim().split(/\s+/).filter(Boolean);
  return ((parts[0]?.[0] ?? "?") + (parts[1]?.[0] ?? "")).toUpperCase();
}
