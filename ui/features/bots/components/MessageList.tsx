"use client";

import {
  AcademicCapIcon,
  ArrowDownTrayIcon,
  ArrowUturnLeftIcon,
  BeakerIcon,
  BoltIcon,
  ChevronRightIcon,
  ClockIcon,
  DocumentTextIcon,
  HandThumbDownIcon,
  HandThumbUpIcon,
  MicrophoneIcon,
  SpeakerWaveIcon,
  StopCircleIcon,
} from "@/components/icons";
import { useEffect, useMemo, useState } from "react";
import { WaveformIcon } from "@/components/ui";
import {
  type Attachment,
  type Bot,
  type BotMessage,
  rawFileUrl,
  reactToBotMessage,
} from "@/lib/api/bots";
import { resumeTurn } from "@/lib/api/collab";
import { cx } from "@/lib/cx";
import type { Draft } from "../hooks/useConversation";
import { useMe } from "../lib/me";
import { canSpeak, speak, stopSpeaking } from "../lib/speech";
import { ACTION_ICON, OPENS_FILE, describeAction } from "../lib/text";
import { ApprovalCard } from "./ApprovalCard";
import { CopyButton } from "./CopyButton";
import { CredentialCard } from "./CredentialCard";
import { ImageViewer } from "./ImageViewer";
import { Markdown } from "./Markdown";
import { MediaPlayer, mediaOf } from "./Media";
import { Screenshot } from "./Screenshot";
import { ShortUrl } from "./ShortUrl";

type Item =
  | { kind: "message"; message: BotMessage }
  | { kind: "work"; id: string; steps: BotMessage[] };

/** Consecutive activity rows fold into one "worked" block. */
function group(messages: BotMessage[]): Item[] {
  const items: Item[] = [];
  for (const m of messages) {
    if (m.role === "activity") {
      const last = items[items.length - 1];
      if (last?.kind === "work") last.steps.push(m);
      else items.push({ kind: "work", id: m.id, steps: [m] });
    } else {
      items.push({ kind: "message", message: m });
    }
  }
  return items;
}

/** The person's reactions, kept on the server: each message brings its own, and a
 * toggle keeps what the server answered (the transcript only appends new rows). */
function useReactions(botId: string) {
  const [overrides, setOverrides] = useState<Record<string, string[]>>({});
  useEffect(() => setOverrides({}), [botId]);
  const of = (m: BotMessage) => overrides[m.id] ?? m.reactions ?? [];
  const react = async (m: BotMessage, emoji: string) => {
    const on = !of(m).includes(emoji);
    try {
      const result = await reactToBotMessage(botId, m.id, emoji, on);
      setOverrides((o) => ({ ...o, [m.id]: result.reactions }));
    } catch {
      /* a reaction that did not save just does not show */
    }
  };
  return { of, react };
}

function WorkBlock({
  botId,
  steps,
  live,
  onOpenFile,
}: {
  botId: string;
  steps: BotMessage[];
  live: boolean;
  onOpenFile: (path: string) => void;
}) {
  const [open, setOpen] = useState(false);
  const expanded = open || live;
  const latest = steps[steps.length - 1];
  const failures = steps.filter((s) => s.payload.ok === false).length;
  return (
    <div className={cx("work", live && "live")}>
      <button
        type="button"
        className="work-head"
        onClick={() => setOpen((o) => !o)}
        aria-expanded={expanded}
      >
        {live && <span className="spinner" />}
        <span className={cx(live && "shimmer")}>
          {live ? describeAction(latest.payload.action) || "Working" : "Worked"} · {steps.length}{" "}
          step{steps.length === 1 ? "" : "s"}
          {failures > 0 && ` · ${failures} retried`}
        </span>
        <span className={cx("chev", expanded && "open")}>
          <ChevronRightIcon />
        </span>
      </button>
      {expanded && (
        <div className="steps">
          {(live ? steps.slice(-8) : steps).map((s) => {
            const action = s.payload.action;
            const file =
              s.payload.ok && OPENS_FILE.has(action?.type ?? "")
                ? (action?.to ?? action?.path)
                : undefined;
            const Icon = ACTION_ICON[action?.type ?? ""];
            return (
              <div key={s.id} className="stepline">
                <div className="what">
                  {file ? (
                    <button
                      type="button"
                      className="linklike"
                      title="Open in Files"
                      onClick={() => onOpenFile(file)}
                    >
                      {describeAction(action)}
                    </button>
                  ) : (
                    describeAction(action)
                  )}
                  {Icon && (
                    <span className="ico" aria-hidden>
                      <Icon />
                    </span>
                  )}
                </div>
                {s.content && <div className="why">{s.content}</div>}
                {s.payload.ok === false && s.payload.error && (
                  <div className="fail">{s.payload.error}</div>
                )}
                {s.payload.note && <div className="why">“{s.payload.note}”</div>}
                {s.payload.screenshot_id && (
                  <Screenshot
                    botId={botId}
                    screenshotId={s.payload.screenshot_id}
                    caption={describeAction(action)}
                    size="sm"
                  />
                )}
                {s.payload.url && (
                  <div className="where">
                    <ShortUrl url={s.payload.url} />
                  </div>
                )}
                {s.payload.output && (
                  <pre className="cmd-out">
                    {s.payload.timed_out
                      ? "(timed out) "
                      : s.payload.exit_code !== undefined && s.payload.exit_code !== 0
                        ? `(exit ${s.payload.exit_code}) `
                        : ""}
                    {s.payload.output}
                  </pre>
                )}
                {s.payload.schedule && (
                  <div className="where">
                    {s.payload.schedule}
                    {s.payload.active === false ? " · paused" : ""}
                  </div>
                )}
              </div>
            );
          })}
        </div>
      )}
    </div>
  );
}

/** A file's type as a short tag: its extension, or its kind when it has none. */
function fileTag(a: Attachment): string {
  const ext = a.name.includes(".") ? a.name.split(".").pop()!.toUpperCase() : "";
  return ext && ext.length <= 5 ? ext : a.kind === "text" ? "TXT" : a.kind.toUpperCase();
}

function fileSize(a: Attachment): string {
  if (a.kind === "text" && a.chars !== undefined) {
    return a.chars < 1000 ? `${a.chars} chars` : `${(a.chars / 1000).toFixed(1)}k chars`;
  }
  if (a.bytes < 1024) return `${a.bytes} B`;
  if (a.bytes < 1024 * 1024) return `${Math.round(a.bytes / 1024)} KB`;
  return `${(a.bytes / (1024 * 1024)).toFixed(1)} MB`;
}

/** A message's files: images as thumbnails (click for full size), video and audio as
 * players, the rest as cards that open a formatted preview in the Files pane, where the bots read them too. */
function Attachments({
  bot,
  files,
  onOpen,
}: {
  bot: Bot;
  files: Attachment[];
  onOpen: (path: string) => void;
}) {
  const images = files.filter((a) => a.kind === "image" && !mediaOf(a));
  const [viewing, setViewing] = useState<number | null>(null);
  return (
    <div className="msg-attachments">
      {viewing !== null && (
        <ImageViewer
          images={images.map((a) => ({
            src: rawFileUrl(bot.id, a.id),
            name: a.name,
            meta: fileSize(a),
          }))}
          start={viewing}
          onClose={() => setViewing(null)}
        />
      )}
      {files.map((a) =>
        mediaOf(a) ? (
          <MediaPlayer
            key={a.id}
            kind={mediaOf(a)!}
            src={rawFileUrl(bot.id, a.id)}
            name={a.name}
            meta={`${fileTag(a)} · ${fileSize(a)}`}
          />
        ) : a.kind === "image" ? (
          <button
            key={a.id}
            type="button"
            className="msg-thumb"
            title={a.name}
            onClick={() => setViewing(images.indexOf(a))}
          >
            {/* eslint-disable-next-line @next/next/no-img-element -- a file from the drive */}
            <img src={rawFileUrl(bot.id, a.id)} alt={a.name} loading="lazy" />
          </button>
        ) : (
          <div key={a.id} className="file-card">
            <button
              type="button"
              className="file-card-open"
              title={`Preview ${a.path}`}
              onClick={() => onOpen(a.path)}
            >
              <span className="file-card-icon">
                <DocumentTextIcon />
                <span>{fileTag(a)}</span>
              </span>
              <span className="file-card-text">
                <span className="file-card-name">{a.name}</span>
                <span className="file-card-meta">
                  {fileTag(a)} · {fileSize(a)}
                </span>
              </span>
            </button>
            <a
              className="file-card-dl"
              href={rawFileUrl(bot.id, a.id)}
              download={a.name}
              title={`Download ${a.name}`}
              aria-label={`Download ${a.name}`}
            >
              <ArrowDownTrayIcon />
            </a>
          </div>
        ),
      )}
    </div>
  );
}

/** A reply read aloud — a voice memo, with the text beside it as its transcript. */
function VoiceMemo({ text }: { text: string }) {
  const [playing, setPlaying] = useState(false);
  if (!canSpeak()) return null;
  return (
    <button
      type="button"
      title={playing ? "Stop reading" : "Read aloud"}
      aria-label={playing ? "Stop reading" : "Read aloud"}
      onClick={() => {
        if (playing) {
          stopSpeaking();
          setPlaying(false);
          return;
        }
        stopSpeaking();
        setPlaying(true);
        void speak(text).then(() => setPlaying(false));
      }}
    >
      {playing ? <StopCircleIcon /> : <SpeakerWaveIcon />}
    </button>
  );
}

/** A demonstration's message: the goal, with the recorded steps folded away — they
 * are for the bot to write up, and a long recording would bury the conversation. */
function Demonstration({ message }: { message: BotMessage }) {
  const [open, setOpen] = useState(false);
  const recorded =
    message.content.split("<<<RECORDING")[1]?.split("RECORDING>>>")[0]?.trim() ?? "";
  return (
    <>
      <div>Showed how to: {message.payload.demonstration}</div>
      <button type="button" className="linklike demo-toggle" onClick={() => setOpen((o) => !o)}>
        {open ? "Hide" : "Show"} {message.payload.steps ?? 0} recorded steps
      </button>
      {open && <pre className="demo-steps">{recorded}</pre>}
    </>
  );
}

/** Continue or Retry on a message that ended a turn (F1): one press instead of typing
 * "continue". Gone once used, or once the person wrote after it. */
function ResumeButton({
  botId,
  message,
  onDone,
}: {
  botId: string;
  message: BotMessage;
  onDone: () => void;
}) {
  const [state, setState] = useState<"idle" | "busy" | "done">("idle");
  const resume = message.payload.resume;
  if (!resume || message.payload.resolved || state === "done") return null;
  const label = resume.kind === "budget" || resume.kind === "blocked" ? "Continue" : "Retry";
  return (
    <button
      type="button"
      className="pbtn ghost resume-btn"
      disabled={state === "busy"}
      onClick={() => {
        setState("busy");
        void resumeTurn(botId, message.id).then(
          () => {
            setState("done");
            onDone();
          },
          () => setState("idle"),
        );
      }}
    >
      {label}
    </button>
  );
}

export function MessageList({
  bot,
  messages,
  pending,
  asking,
  working,
  draft = null,
  onReply,
  onDecided,
  onOpenFile,
}: {
  bot: Bot;
  messages: BotMessage[];
  pending: Set<string>;
  asking: Set<string>;
  working: boolean;
  /** The reply being written, shown growing until the message replaces it. */
  draft?: Draft | null;
  onReply: (m: BotMessage) => void;
  onDecided: () => void;
  onOpenFile: (path: string) => void;
}) {
  const me = useMe();
  const items = useMemo(() => group(messages), [messages]);
  const byId = useMemo(() => new Map(messages.map((m) => [m.id, m])), [messages]);
  const decisions = useMemo(() => {
    const out = new Map<string, string>();
    for (const m of messages) {
      if (m.role === "system" && m.payload.pending_id && m.payload.decision) {
        out.set(m.payload.pending_id, m.payload.decision);
      }
    }
    return out;
  }, [messages]);
  const answered = useMemo(() => {
    const out = new Map<string, { kind: string; saved: boolean }>();
    for (const m of messages) {
      const rid = m.payload.credential_request_id;
      if (m.role === "system" && rid && m.payload.decision) {
        out.set(rid, { kind: m.payload.decision, saved: m.payload.saved === true });
      }
    }
    return out;
  }, [messages]);
  const { of: reactionsOf, react } = useReactions(bot.id);
  // The newest reply keeps its toolbar showing, the way a chat app does; older
  // ones show theirs on hover.
  const latestReply = useMemo(() => {
    for (let i = messages.length - 1; i >= 0; i--) {
      if (messages[i].role === "bot") return messages[i].id;
    }
    return null;
  }, [messages]);

  return (
    <>
      {items.map((item, index) => {
        if (item.kind === "work") {
          return (
            <WorkBlock
              key={item.id}
              botId={bot.id}
              steps={item.steps}
              live={working && index === items.length - 1}
              onOpenFile={onOpenFile}
            />
          );
        }
        const m = item.message;
        if (m.role === "approval") {
          const pid = m.payload.pending_id ?? "";
          return (
            <ApprovalCard
              key={m.id}
              botId={bot.id}
              message={m}
              live={pending.has(pid)}
              decision={decisions.get(pid) ?? null}
            />
          );
        }
        if (m.role === "credentials") {
          const rid = m.payload.credential_request_id ?? "";
          return (
            <CredentialCard
              key={m.id}
              botId={bot.id}
              botName={bot.name}
              message={m}
              live={asking.has(rid)}
              decision={answered.get(rid) ?? null}
              onDone={onDecided}
              shared={bot.visibility === "team" && bot.owner_member_id !== null}
            />
          );
        }
        if (m.role === "system") {
          // Decision notes are shown on the card they decide.
          if (m.payload.pending_id || m.payload.credential_request_id) return null;
          return (
            <div key={m.id} className={m.payload.voice_call ? "sysline callcard" : "sysline"}>
              {m.payload.voice_call && <WaveformIcon />} {m.content}
              {m.content && <CopyButton text={m.content} className="line-copy" />}
              {m.payload.screenshot_id && (
                <Screenshot botId={bot.id} screenshotId={m.payload.screenshot_id} />
              )}
            </div>
          );
        }
        if (m.role === "error") {
          return (
            <div key={m.id} className="errline" role="alert">
              <span className="errline-text">{m.content}</span>
              <CopyButton text={m.content} className="line-copy" />
              <ResumeButton botId={bot.id} message={m} onDone={onDecided} />
            </div>
          );
        }
        const quoted = m.reply_to ? byId.get(m.reply_to) : undefined;
        const isUser = m.role === "user";
        return (
          <div
            key={m.id}
            className={cx("msg", isUser ? "user" : "bot", m.id === latestReply && "latest")}
          >
            <div className="msg-body">
              {m.payload.from_bot_name && (
                <div className="from-bot">
                  {m.payload.request_notice
                    ? `${m.payload.from_bot_name} didn't do it`
                    : m.payload.late
                      ? `Answer from ${m.payload.from_bot_name}, later`
                      : `From ${m.payload.from_bot_name}`}
                </div>
              )}
              {!isUser && m.payload.resume && (
                <ResumeButton botId={bot.id} message={m} onDone={onDecided} />
              )}
              {isUser && m.payload.from && m.payload.from.member_id !== me?.id && (
                <div className="msg-from">{m.payload.from.name}</div>
              )}
              {m.payload.demonstration && (
                <div className="from-bot">
                  <AcademicCapIcon /> Demonstration
                </div>
              )}
              {isUser && m.payload.voice && (
                <div className="from-bot">
                  <MicrophoneIcon /> Said in a voice chat
                </div>
              )}
              {!isUser && m.payload.group_id && (
                <div className="gm-author">
                  Posted in a group
                  {m.payload.handed_to?.length
                    ? ` · handed to ${m.payload.handed_to.join(", ")}`
                    : ""}
                </div>
              )}
              {m.payload.routine && (
                <div className="from-bot">
                  {m.payload.trigger === "event" ? (
                    <BoltIcon />
                  ) : m.payload.trigger === "test" ? (
                    <BeakerIcon />
                  ) : (
                    <ClockIcon />
                  )}{" "}
                  {m.payload.trigger === "test"
                    ? "Test run"
                    : m.payload.trigger === "event"
                      ? "Event"
                      : "Routine"}{" "}
                  · {m.payload.routine}
                </div>
              )}
              <div className="bubble">
                {quoted && (
                  <div className="quote">
                    <ArrowUturnLeftIcon /> {quoted.content}
                  </div>
                )}
                {isUser ? (
                  m.payload.demonstration ? (
                    <Demonstration message={m} />
                  ) : (
                    m.content
                  )
                ) : (
                  <Markdown text={m.content} />
                )}
                {m.payload.attachments && m.payload.attachments.length > 0 && (
                  <Attachments bot={bot} files={m.payload.attachments} onOpen={onOpenFile} />
                )}
              </div>
              {!isUser && m.payload.screenshot_id && (
                <Screenshot
                  botId={bot.id}
                  screenshotId={m.payload.screenshot_id}
                  caption={`${bot.name}'s screen`}
                />
              )}
              {reactionsOf(m).length > 0 && (
                <div
                  className="reactions"
                  style={{ justifyContent: isUser ? "flex-end" : "start" }}
                >
                  {reactionsOf(m).map((emoji) => (
                    <span key={emoji} className="reaction">
                      {emoji}
                    </span>
                  ))}
                </div>
              )}
              <div className="msg-toolbar">
                <button type="button" onClick={() => onReply(m)} title="Reply" aria-label="Reply">
                  <ArrowUturnLeftIcon />
                </button>
                <CopyButton text={m.content} />
                {!isUser && (
                  <>
                    <button
                      type="button"
                      onClick={() => void react(m, "👍")}
                      title="Good response"
                      aria-label="Good response"
                    >
                      <HandThumbUpIcon />
                    </button>
                    <button
                      type="button"
                      onClick={() => void react(m, "👎")}
                      title="Bad response"
                      aria-label="Bad response"
                    >
                      <HandThumbDownIcon />
                    </button>
                    <VoiceMemo text={m.content} />
                  </>
                )}
              </div>
            </div>
          </div>
        );
      })}
      {draft && (
        <div className="msg bot drafting" aria-live="polite" aria-busy="true">
          <div className="msg-body">
            <div className="bubble">
              <Markdown text={draft.text} />
              <span className="draft-caret" aria-hidden />
            </div>
          </div>
        </div>
      )}
      {working && !draft && items[items.length - 1]?.kind !== "work" && (
        <div className="thinking" role="status" aria-label="Thinking">
          <span className="thinking-dots" aria-hidden>
            <i />
            <i />
            <i />
          </span>
          <span className="shimmer">Thinking</span>
        </div>
      )}
    </>
  );
}
