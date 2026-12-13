import type { Bot, BotMessage } from "@/lib/api/bots";
import type { HeadState } from "./head/faces";

/**
 * What the bot is doing. Every action a bot takes maps to one of these, and each is
 * drawn as one of the robot head's states (`HEAD_STATE`).
 */
export type Mood =
  | "idle"
  | "thinking"
  | "browsing"
  | "clicking"
  | "typing"
  | "speaking"
  | "listening"
  | "waiting"
  | "error"
  | "happy"
  | "creating"
  | "delegating"
  | "remembering"
  | "sleeping"
  | "stopped";

export const MOODS: { id: Mood; label: string; hint: string }[] = [
  { id: "idle", label: "Idle", hint: "Looks around and drifts through little moods: curious, shy, a smile, sleepy" },
  { id: "thinking", label: "Thinking", hint: "Heavy, lopsided eyes up, dots pulsing, head tilted" },
  { id: "browsing", label: "Browsing", hint: "Focused eyes sweep with a beam across the screen" },
  { id: "clicking", label: "Clicking", hint: "Head down, busy bobbing, a progress bar" },
  { id: "typing", label: "Typing", hint: "Determined eyes, a progress bar filling" },
  { id: "speaking", label: "Replying", hint: "A mouth that moves with the words" },
  { id: "listening", label: "Listening", hint: "Soft, attentive eyes over a live equaliser" },
  { id: "waiting", label: "Needs you", hint: "Head cocked, listening, green light on" },
  { id: "error", label: "Error", hint: "Red X eyes as it shakes its head, then sad eyes and a frown" },
  { id: "happy", label: "Done", hint: "Smiling eyes, bouncing, all smiles" },
  { id: "creating", label: "New helper", hint: "Works away, a hop with a spin" },
  { id: "delegating", label: "Asking helper", hint: "Talks it through, bobbing" },
  { id: "remembering", label: "Remembering", hint: "Eyes up, mulling it over" },
  { id: "sleeping", label: "Sleeping", hint: "Drooped and dim, dreaming in z’s" },
  { id: "stopped", label: "Stopped", hint: "Powered down, light off" },
];

/** The robot head's own vocabulary is smaller; every mood is drawn as one of its states. */
export const HEAD_STATE: Record<Mood, HeadState> = {
  idle: "idle",
  thinking: "thinking",
  browsing: "searching",
  clicking: "working",
  typing: "working",
  speaking: "speaking",
  listening: "listening",
  waiting: "listening",
  error: "error",
  happy: "happy",
  creating: "working",
  delegating: "speaking",
  remembering: "thinking",
  sleeping: "sleeping",
  stopped: "sleeping",
};

const ACTION_MOOD: Record<string, Mood> = {
  navigate: "browsing",
  scroll: "browsing",
  back: "browsing",
  forward: "browsing",
  reload: "browsing",
  observe: "browsing",
  hover: "browsing",
  wait: "thinking",
  click: "clicking",
  select: "clicking",
  press: "clicking",
  type: "typing",
  remember: "remembering",
  create_bot: "creating",
  ask_bot: "delegating",
  bot_answer: "happy",
};

const HOUR = 3_600_000;
const HAPPY_FOR_MS = 12_000;

/** For a list row: from the summary the bot list carries. */
export function moodOfBot(bot: Bot, now = Date.now()): Mood {
  const last = bot.last_message;
  if (bot.working) return "thinking";
  if (last?.role === "approval" || bot.needs_attention) return "waiting";
  if (last?.role === "error") return "error";
  if (last?.role === "bot" && now - Date.parse(last.created_at) < HAPPY_FOR_MS) return "happy";
  const lastActive = Date.parse(last?.created_at ?? bot.updated_at);
  if (bot.hidden || now - lastActive > 6 * HOUR) return "sleeping";
  return "idle";
}

/** For an open conversation: from the transcript, which says exactly what it is doing. */
export function moodOfConversation(
  messages: BotMessage[],
  {
    working,
    pending,
    drafting = false,
  }: { working: boolean; pending: number; /** A reply is arriving word by word. */ drafting?: boolean },
  now = Date.now(),
): Mood {
  if (pending > 0) return "waiting";
  const last = messages[messages.length - 1];
  if (working) {
    if (drafting) return "speaking";
    if (!last || last.role === "user") return "thinking";
    if (last.role === "activity") {
      if (last.payload.ok === false) return "error";
      return ACTION_MOOD[last.payload.action?.type ?? ""] ?? "thinking";
    }
    return "thinking";
  }
  if (!last) return "idle";
  if (last.role === "error") return "error";
  if (last.role === "system" && /stop/i.test(last.content)) return "stopped";
  if (last.role === "system" && last.payload.controller === "human") return "waiting";
  if (last.role === "bot") {
    if (last.payload.kind === "ask_user") return "waiting";
    if (now - Date.parse(last.created_at) < HAPPY_FOR_MS) return "happy";
  }
  if (now - Date.parse(last.created_at) > 6 * HOUR) return "sleeping";
  return "idle";
}
