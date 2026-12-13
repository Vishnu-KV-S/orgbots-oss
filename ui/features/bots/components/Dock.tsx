"use client";

import {
  ArrowLeftIcon,
  ArrowRightIcon,
  CheckIcon,
  KeyIcon,
  ShieldCheckIcon,
  XMarkIcon,
} from "@/components/icons";
import { ArrowUpIcon } from "@/components/icons/solid";
import { type KeyboardEvent, type ReactNode, useEffect, useMemo, useRef, useState } from "react";
import { ErrorNotice } from "@/components/ui";
import { type Bot, type BotMessage, type BotQuestion, decide } from "@/lib/api/bots";
import { useAction } from "@/lib/hooks/useAction";
import { cx } from "@/lib/cx";
import { ACTION_ICON, describeAction } from "../lib/text";
import { ShortUrl } from "./ShortUrl";

/** Something the bot is waiting on the person for — the composer turns into it. */
export type Waiting =
  | { kind: "approval"; id: string; message: BotMessage }
  | { kind: "credentials"; id: string; message: BotMessage }
  | { kind: "question"; id: string; message: BotMessage; questions: BotQuestion[] };

/**
 * What, if anything, the conversation is waiting on. An approval first (the run is
 * parked on it), then a sign-in form, then the bot's latest questions — while nobody
 * has written since they were asked and the bot is not already at work again.
 */
export function whatsWaiting(
  messages: BotMessage[],
  pending: Set<string>,
  asking: Set<string>,
  working: boolean,
): Waiting | null {
  for (const m of messages) {
    if (m.role === "approval" && pending.has(m.payload.pending_id ?? "")) {
      return { kind: "approval", id: m.id, message: m };
    }
  }
  for (const m of messages) {
    if (m.role === "credentials" && asking.has(m.payload.credential_request_id ?? "")) {
      return { kind: "credentials", id: m.id, message: m };
    }
  }
  if (working) return null;
  for (let i = messages.length - 1; i >= 0; i--) {
    const m = messages[i];
    if (m.role === "user") return null;
    if (m.role === "bot") {
      const questions = m.payload.kind === "ask_user" ? m.payload.questions : undefined;
      return questions?.length ? { kind: "question", id: m.id, message: m, questions } : null;
    }
  }
  return null;
}

/** Scroll the transcript to the card a dock stands for. */
function showCard(messageId: string) {
  document
    .getElementById(`card-${messageId}`)
    ?.scrollIntoView({ behavior: "smooth", block: "center" });
}

/**
 * The composer, while the bot waits on the person: the question or the decision in
 * its place, answered with a tap or the keyboard (1–9 to pick, ↑↓ and Enter, Esc to
 * type a message instead). The card in the transcript keeps the detail.
 */
export function Dock({
  bot,
  waiting,
  onSend,
  onDecided,
  onDismiss,
}: {
  bot: Bot;
  waiting: Waiting;
  onSend: (text: string) => Promise<boolean>;
  onDecided: () => void;
  onDismiss: () => void;
}) {
  return (
    <div className="composer-wrap">
      <div
        key={waiting.id}
        className="dock"
        role="region"
        aria-label={`${bot.name} is waiting for you`}
        onKeyDown={(e) => {
          if (e.key === "Escape") {
            e.preventDefault();
            onDismiss();
          }
        }}
      >
        {waiting.kind === "approval" ? (
          <ApprovalDock
            bot={bot}
            message={waiting.message}
            onSend={onSend}
            onDecided={onDecided}
            onDismiss={onDismiss}
          />
        ) : waiting.kind === "credentials" ? (
          <CredentialsDock bot={bot} message={waiting.message} onDismiss={onDismiss} />
        ) : (
          <QuestionDock
            bot={bot}
            message={waiting.message}
            questions={waiting.questions}
            onSend={onSend}
            onDismiss={onDismiss}
          />
        )}
      </div>
    </div>
  );
}

function DockHead({
  icon,
  kicker,
  onDismiss,
  children,
}: {
  icon: ReactNode;
  kicker: ReactNode;
  onDismiss: () => void;
  children?: ReactNode;
}) {
  return (
    <div className="dock-head">
      <span className="dock-icon">{icon}</span>
      <span className="dock-kicker">{kicker}</span>
      {children}
      <button
        type="button"
        className="dock-close"
        onClick={onDismiss}
        title="Type a message instead (Esc)"
        aria-label="Type a message instead"
      >
        <XMarkIcon />
      </button>
    </div>
  );
}

// --- choices: one list for approvals and questions ---------------------------------

interface Choice {
  label: string;
  detail?: string;
  tone?: "danger";
}

/**
 * A list of answers, picked by click, by number, or with ↑↓ and Enter. `picked` is
 * what is chosen; `multi` makes each a toggle. An `other` row takes a typed answer.
 */
function Choices({
  choices,
  picked,
  multi = false,
  other,
  otherText = "",
  onOtherText,
  onPick,
  onEnter,
  disabled = false,
}: {
  choices: Choice[];
  picked: number[];
  multi?: boolean;
  /** The typed answer's placeholder, or undefined for none. */
  other?: string;
  otherText?: string;
  onOtherText?: (text: string) => void;
  onPick: (index: number) => void;
  onEnter?: () => void;
  disabled?: boolean;
}) {
  const [cursor, setCursor] = useState(0);
  const list = useRef<HTMLDivElement>(null);
  const otherInput = useRef<HTMLInputElement>(null);
  const count = choices.length + (other !== undefined ? 1 : 0);

  useEffect(() => {
    list.current?.focus({ preventScroll: true });
  }, []);

  const key = (e: KeyboardEvent<HTMLDivElement>) => {
    if (disabled || e.target === otherInput.current) return;
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      setCursor((c) => (c + (e.key === "ArrowDown" ? 1 : count - 1)) % count);
    } else if (/^[1-9]$/.test(e.key) && Number(e.key) <= count) {
      e.preventDefault();
      const i = Number(e.key) - 1;
      setCursor(i);
      if (i < choices.length) onPick(i);
      else otherInput.current?.focus();
    } else if (e.key === "Enter") {
      e.preventDefault();
      if (cursor >= choices.length) otherInput.current?.focus();
      else if (multi) onEnter?.();
      else onPick(cursor);
    } else if (e.key === " " && multi && cursor < choices.length) {
      e.preventDefault();
      onPick(cursor);
    }
  };

  return (
    <div
      ref={list}
      className="dock-choices"
      role={multi ? "group" : "listbox"}
      tabIndex={-1}
      onKeyDown={key}
    >
      {choices.map((c, i) => {
        const on = picked.includes(i);
        return (
          <button
            key={c.label}
            type="button"
            role={multi ? "checkbox" : "option"}
            aria-checked={multi ? on : undefined}
            aria-selected={multi ? undefined : on}
            className={cx("dock-choice", i === cursor && "cursor", on && "on", c.tone)}
            disabled={disabled}
            style={{ animationDelay: `${i * 30}ms` }}
            onMouseEnter={() => setCursor(i)}
            onClick={() => {
              setCursor(i);
              onPick(i);
            }}
          >
            <span className={cx("dock-num", multi && "box")}>
              {on ? <CheckIcon /> : i + 1}
            </span>
            <span className="dock-choice-text">
              <span>{c.label}</span>
              {c.detail && <small>{c.detail}</small>}
            </span>
          </button>
        );
      })}
      {other !== undefined && (
        <label
          className={cx(
            "dock-choice other",
            cursor === choices.length && "cursor",
            otherText.trim() && "on",
          )}
          style={{ animationDelay: `${choices.length * 30}ms` }}
          onMouseEnter={() => setCursor(choices.length)}
        >
          <span className="dock-num">{choices.length + 1}</span>
          <input
            ref={otherInput}
            value={otherText}
            disabled={disabled}
            placeholder={other}
            onChange={(e) => onOtherText?.(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" && otherText.trim()) {
                e.preventDefault();
                onEnter?.();
              } else if (e.key === "ArrowUp") {
                e.preventDefault();
                setCursor(choices.length - 1);
                list.current?.focus();
              }
            }}
          />
        </label>
      )}
    </div>
  );
}

// --- approval ---------------------------------------------------------------------

function ApprovalDock({
  bot,
  message,
  onSend,
  onDecided,
  onDismiss,
}: {
  bot: Bot;
  message: BotMessage;
  onSend: (text: string) => Promise<boolean>;
  onDecided: () => void;
  onDismiss: () => void;
}) {
  const action = message.payload.action;
  const pendingId = message.payload.pending_id ?? "";
  const host = action?.host || hostOf(action?.page_url ?? "");
  const [instead, setInstead] = useState("");
  const act = useAction(
    async (d: "once" | "always" | "deny", say?: string) => {
      await decide(bot.id, pendingId, d);
      // "No — do this instead": the refusal, then what the person wants done.
      if (say) await onSend(say);
    },
    { onDone: onDecided },
  );
  const Icon = ACTION_ICON[action?.type ?? ""] ?? ShieldCheckIcon;
  const choices: Choice[] = [
    { label: "Allow once" },
    {
      label: host ? `Always allow on ${host}` : "Always allow",
      detail: `Don't ask again for “${action?.type ?? "this"}”${host ? ` here` : ""}`,
    },
    { label: "Deny", tone: "danger" },
  ];
  const decisions = ["once", "always", "deny"] as const;

  return (
    <>
      <DockHead
        icon={<Icon />}
        kicker={<span className="dock-live">Needs your OK</span>}
        onDismiss={onDismiss}
      >
        <button type="button" className="dock-link" onClick={() => showCard(message.id)}>
          Details
        </button>
      </DockHead>
      <div className="dock-question">{describeAction(action)}</div>
      {action?.page_url && (
        <div className="dock-where">
          {action.page_title && <span className="approval-page">{action.page_title}</span>}
          <ShortUrl url={action.page_url} className="approval-url" />
        </div>
      )}
      {message.payload.reason && <div className="dock-why">{capitalize(message.payload.reason)}</div>}
      <Choices
        choices={choices}
        picked={[]}
        disabled={act.pending}
        other={`No — tell ${bot.name} what to do instead`}
        otherText={instead}
        onOtherText={setInstead}
        onPick={(i) => void act.run(decisions[i])}
        onEnter={() => instead.trim() && void act.run("deny", instead.trim())}
      />
      {act.error && <ErrorNotice>{act.error}</ErrorNotice>}
      <DockKeys />
    </>
  );
}

// --- sign-in ----------------------------------------------------------------------

function CredentialsDock({
  bot,
  message,
  onDismiss,
}: {
  bot: Bot;
  message: BotMessage;
  onDismiss: () => void;
}) {
  const host = message.payload.host ?? "";
  const verb =
    message.payload.purpose === "sign_up"
      ? "create an account"
      : message.payload.purpose === "verify"
        ? "enter a code"
        : "sign in";
  return (
    <>
      <DockHead
        icon={<KeyIcon />}
        kicker={<span className="dock-live">Needs your sign-in</span>}
        onDismiss={onDismiss}
      />
      <div className="dock-question">
        {bot.name} needs you to {verb}
        {host ? ` on ${host}` : ""}
      </div>
      <div className="dock-why">
        Your details go into the secure form above, never into the chat.
      </div>
      <div className="dock-foot">
        <span />
        <button
          type="button"
          className="pbtn primary"
          autoFocus
          onClick={() => showCard(message.id)}
        >
          Open the form
        </button>
      </div>
    </>
  );
}

// --- questions --------------------------------------------------------------------

interface Answer {
  picked: number[];
  other: string;
  typed: string;
}

const EMPTY: Answer = { picked: [], other: "", typed: "" };

function QuestionDock({
  bot,
  message,
  questions,
  onSend,
  onDismiss,
}: {
  bot: Bot;
  message: BotMessage;
  questions: BotQuestion[];
  onSend: (text: string) => Promise<boolean>;
  onDismiss: () => void;
}) {
  const [at, setAt] = useState(0);
  const [answers, setAnswers] = useState<Answer[]>(() => questions.map(() => EMPTY));
  const [sending, setSending] = useState(false);
  const [dir, setDir] = useState<"fwd" | "back">("fwd");
  const q = questions[at];
  const a = answers[at];
  const last = at === questions.length - 1;
  const intro = useMemo(() => introOf(message.content, questions), [message.content, questions]);

  const set = (patch: Partial<Answer>, i = at) =>
    setAnswers((list) => list.map((x, j) => (j === i ? { ...x, ...patch } : x)));

  const send = async (list: Answer[]) => {
    setSending(true);
    const ok = await onSend(written(questions, list));
    if (!ok) setSending(false);
  };

  const next = (list = answers) => {
    if (!answered(q, list[at])) return;
    if (last) void send(list);
    else {
      setDir("fwd");
      setAt(at + 1);
    }
  };

  /** A single pick answers the question: on to the next, or sent if it was the last. */
  const pickOne = (i: number) => {
    const list = answers.map((x, j) => (j === at ? { ...x, picked: [i], other: "" } : x));
    setAnswers(list);
    next(list);
  };

  const choices = choicesOf(q);

  return (
    <>
      <DockHead
        icon={<span className="dock-q">?</span>}
        kicker={`${bot.name} asks`}
        onDismiss={onDismiss}
      >
        {questions.length > 1 && (
          <span className="dock-steps" aria-label={`Question ${at + 1} of ${questions.length}`}>
            {questions.map((x, i) => (
              <button
                key={x.question}
                type="button"
                className={cx(
                  "dock-step",
                  i === at && "on",
                  answered(x, answers[i]) && "done",
                )}
                title={x.question}
                disabled={sending || (i > at && !answers.slice(0, i).every((y, j) => answered(questions[j], y)))}
                onClick={() => {
                  setDir(i < at ? "back" : "fwd");
                  setAt(i);
                }}
              />
            ))}
          </span>
        )}
      </DockHead>
      {intro && at === 0 && <div className="dock-why">{intro}</div>}
      <div key={at} className={cx("dock-page", dir)}>
        <div className="dock-question">{q.question}</div>
        {choices ? (
          <Choices
            choices={choices}
            picked={a.picked}
            multi={q.kind === "multi"}
            other={q.kind !== "confirm" && q.other !== false ? "Something else…" : undefined}
            otherText={a.other}
            onOtherText={(other) =>
              set({ other, picked: q.kind === "multi" ? a.picked : [] })
            }
            onPick={(i) =>
              q.kind === "multi"
                ? set({
                    picked: a.picked.includes(i)
                      ? a.picked.filter((x) => x !== i)
                      : [...a.picked, i],
                  })
                : pickOne(i)
            }
            onEnter={() => next()}
            disabled={sending}
          />
        ) : (
          <TypedAnswer
            question={q}
            value={a.typed}
            disabled={sending}
            onChange={(typed) => set({ typed })}
            onEnter={() => next()}
          />
        )}
      </div>
      <div className="dock-foot">
        {at > 0 ? (
          <button
            type="button"
            className="dock-link"
            disabled={sending}
            onClick={() => {
              setDir("back");
              setAt(at - 1);
            }}
          >
            <ArrowLeftIcon /> Back
          </button>
        ) : (
          <DockKeys choosing={choices !== null} />
        )}
        {(q.kind === "multi" || !choices || a.other.trim() || questions.length > 1) && (
          <button
            type="button"
            className="ibtn send"
            disabled={!answered(q, a) || sending}
            onClick={() => next()}
            title={last ? "Send" : "Next"}
            aria-label={last ? "Send" : "Next"}
          >
            {last ? <ArrowUpIcon /> : <ArrowRightIcon />}
          </button>
        )}
      </div>
    </>
  );
}

function TypedAnswer({
  question,
  value,
  disabled,
  onChange,
  onEnter,
}: {
  question: BotQuestion;
  value: string;
  disabled: boolean;
  onChange: (value: string) => void;
  onEnter: () => void;
}) {
  const box = useRef<HTMLTextAreaElement & HTMLInputElement>(null);
  useEffect(() => {
    box.current?.focus({ preventScroll: true });
  }, []);
  const common = {
    value,
    disabled,
    placeholder: question.hint ?? (question.kind === "number" ? "A number" : "Your answer"),
    onChange: (e: { target: { value: string } }) => onChange(e.target.value),
    onKeyDown: (e: KeyboardEvent<HTMLElement>) => {
      if (e.key === "Enter" && !e.shiftKey && !e.nativeEvent.isComposing) {
        e.preventDefault();
        onEnter();
      }
    },
  };
  if (question.kind === "text") {
    return <textarea ref={box} rows={1} className="dock-input" {...common} />;
  }
  return (
    <input
      ref={box}
      type={question.kind === "date" ? "date" : "number"}
      inputMode={question.kind === "number" ? "decimal" : undefined}
      className="dock-input"
      {...common}
    />
  );
}

function DockKeys({ choosing = true }: { choosing?: boolean }) {
  return (
    <span className="dock-keys">
      {choosing ? (
        <>
          <kbd>1</kbd>–<kbd>9</kbd> pick · <kbd>↵</kbd> choose ·{" "}
        </>
      ) : (
        <>
          <kbd>↵</kbd> next ·{" "}
        </>
      )}
      <kbd>esc</kbd> type instead
    </span>
  );
}

// --- answers as words -------------------------------------------------------------

function choicesOf(q: BotQuestion): Choice[] | null {
  if (q.kind === "choice" || q.kind === "multi") {
    return (q.options ?? []).map((label) => ({ label }));
  }
  if (q.kind === "confirm") {
    const [yes, no] = q.options?.length === 2 ? q.options : ["Yes", "No"];
    return [{ label: yes }, { label: no }];
  }
  return null;
}

function answered(q: BotQuestion, a: Answer): boolean {
  return choicesOf(q) ? a.picked.length > 0 || a.other.trim() !== "" : a.typed.trim() !== "";
}

function answerOf(q: BotQuestion, a: Answer): string {
  const choices = choicesOf(q);
  if (!choices) return a.typed.trim();
  const words = a.picked.map((i) => choices[i]?.label ?? "");
  if (a.other.trim()) words.push(a.other.trim());
  return words.join(", ");
}

/** The answers as the person's message: the answer alone for one question, else each
 * question with its answer — what the bot reads, and what the transcript shows. */
function written(questions: BotQuestion[], answers: Answer[]): string {
  if (questions.length === 1) return answerOf(questions[0], answers[0]);
  return questions.map((q, i) => `${q.question} — ${answerOf(q, answers[i])}`).join("\n");
}

/** The message's own words, without the question lines the runtime appended. */
function introOf(content: string, questions: BotQuestion[]): string {
  const asked = new Set(questions.map((q) => `- ${q.question}`));
  return content
    .split("\n")
    .filter((line) => !asked.has(line.trim()))
    .join("\n")
    .trim();
}

function capitalize(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1);
}

function hostOf(url: string): string {
  try {
    return new URL(url).hostname;
  } catch {
    return "";
  }
}
