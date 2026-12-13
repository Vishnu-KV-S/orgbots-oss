"use client";

import {
  ArrowDownIcon,
  ArrowLeftIcon,
  ClockIcon,
  ComputerDesktopIcon,
  FolderIcon,
  InformationCircleIcon,
  SkillsIcon,
  Squares2X2Icon,
} from "@/components/icons";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { ErrorNotice } from "@/components/ui";
import {
  type Attachment,
  type Bot,
  type BotMessage,
  type ChatSummary,
  type PendingCard,
  decide,
  listConversations,
  markRead,
  newConversation,
  openConversation,
  sendMessage,
  stopBot,
} from "@/lib/api/bots";
import { type CheckIn, cancelCheck, interruptBot, listChecks, listRequests } from "@/lib/api/collab";
import { ChevronRightIcon } from "@/components/icons/solid";
import { useResource } from "@/lib/hooks/useResource";
import { cx } from "@/lib/cx";
import { clock } from "../lib/chats";
import { useConversation } from "../hooks/useConversation";
import { useFootSpace } from "../hooks/useFootSpace";
import { moodOfConversation } from "../avatar";
import { Avatar } from "./Avatar";
import { Composer } from "./Composer";
import { Dock, whatsWaiting } from "./Dock";
import { Menu, type MenuItem } from "./Menu";
import { MessageList } from "./MessageList";
import { VoiceCall } from "./VoiceCall";

const STARTERS = [
  "Find the three best-reviewed robot vacuums under $300 and compare them.",
  "Open news.ycombinator.com and summarize the top 5 stories.",
  "Look up the opening hours of the nearest public library.",
];

export type Pane = "computer" | "files" | "skills" | "apps" | "details" | null;

/** Cards the bot asked for in another conversation — while working for another agent —
 * answerable from here, each with a line saying whose work it is (D2). */
function ElsewhereCards({
  bot,
  cards,
  onOpen,
  onDecided,
}: {
  bot: Bot;
  cards: PendingCard[];
  onOpen: (conversationId: string) => void;
  onDecided: () => void;
}) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const answer = async (card: PendingCard, decision: "once" | "deny") => {
    setBusy(true);
    setError(null);
    try {
      await decide(bot.id, card.id, decision);
      onDecided();
    } catch (cause) {
      setError((cause as Error).message);
    } finally {
      setBusy(false);
    }
  };
  return (
    <div className="elsewhere">
      {cards.map((card) => (
        <div key={card.id} className="elsewhere-card">
          <div>
            <span className="elsewhere-origin">{card.origin ?? "From another conversation"}</span>
            <strong>
              {card.kind === "approval" ? `${bot.name} needs your approval` : `${bot.name} needs you to sign in`}
            </strong>
          </div>
          <div className="elsewhere-act">
            {card.kind === "approval" && (
              <>
                <button type="button" className="pbtn primary" disabled={busy} onClick={() => void answer(card, "once")}>
                  Approve
                </button>
                <button type="button" className="pbtn ghost" disabled={busy} onClick={() => void answer(card, "deny")}>
                  Deny
                </button>
              </>
            )}
            {card.conversation_id && (
              <button type="button" className="pbtn ghost" onClick={() => onOpen(card.conversation_id!)}>
                {card.kind === "approval" ? "See it" : "Sign in there"}
              </button>
            )}
          </div>
          {error && <span className="collab-error">{error}</span>}
        </div>
      ))}
    </div>
  );
}

export function Conversation({
  bot,
  bots,
  pane,
  onPane,
  onBack,
  onChanged,
  onOpenFile,
  conversationId = null,
  onChats,
  onReadInner,
  onWithYou,
  onOpenThread,
}: {
  bot: Bot;
  bots: Bot[];
  pane: Pane;
  onPane: (pane: Pane) => void;
  onBack: () => void;
  onChanged: () => void;
  /** Open a team file, named by path, in the Files pane. */
  onOpenFile: (path: string) => void;
  /** One conversation to read — the bot's inner one, with other agents — rather than
   * the person's current chat. Read only: nobody writes in it but agents. */
  conversationId?: string | null;
  /** The person's chats with the bot changed: a new one, or an earlier one opened. */
  onChats?: () => void;
  /** Read what other agents said to the bot (its inner conversation). */
  onReadInner?: (conversationId: string) => void;
  /** Back to the person's own chat with the bot, from a thread with another agent. */
  onWithYou?: () => void;
  /** Open another agent's thread — the one it was asked in. */
  onOpenThread?: (botId: string, conversationId: string) => void;
}) {
  const readOnly = conversationId !== null;
  const convo = useConversation(bot.id, conversationId);
  // Its threads with other agents, for the switcher: "With you", then one per agent.
  const threadsFetcher = useCallback((signal: AbortSignal) => listConversations(bot.id, signal), [bot.id]);
  const threads = useResource(threadsFetcher, { intervalMs: 5000 });
  const peers = threads.data ? (threads.data.peers ?? (threads.data.inner ? [threads.data.inner] : [])) : [];
  const shownPeer = peers.find((p) => p.id === conversationId);
  // What it has asked other agents and is still waiting on: "Asked Writer · 1m 12s ›".
  const asksFetcher = useCallback((signal: AbortSignal) => listRequests({ bot: bot.id }, signal), [bot.id]);
  const asks = useResource(asksFetcher, { intervalMs: 3000, enabled: !readOnly });
  const asked = readOnly ? [] : (asks.data?.requests ?? []).filter((r) => r.open && r.from_bot_id === bot.id);
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (asked.length === 0) return;
    const t = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(t);
  }, [asked.length]);
  // The thread an ask is in: this agent's with the one it asked, once that one has said
  // something back; before that, the asked agent's thread with this one, where the ask is.
  const openAsk = async (toBotId: string) => {
    const mine = peers.find((p) => p.peer_bot_id === toBotId);
    if (mine) return onReadInner?.(mine.id);
    try {
      const theirs = await listConversations(toBotId);
      const threads = theirs.peers ?? (theirs.inner ? [theirs.inner] : []);
      const there = threads.find((p) => p.peer_bot_id === bot.id);
      if (there) onOpenThread?.(toBotId, there.id);
      else setError("Nothing has been said in that thread yet.");
    } catch (cause) {
      setError((cause as Error).message);
    }
  };
  // The bot's history, fetched as its menu opens.
  const [history, setHistory] = useState<{ chats: ChatSummary[] } | null>(null);
  const loadHistory = () =>
    void listConversations(bot.id).then(
      (h) => setHistory({ chats: h.conversations }),
      (cause: Error) => setError(cause.message),
    );
  const changeChat = async (to: string | null) => {
    try {
      if (to === null) await newConversation(bot.id);
      else await openConversation(bot.id, to);
      setHistory(null);
      onChats?.();
      onChanged();
    } catch (cause) {
      setError((cause as Error).message);
    }
  };
  const historyItems: MenuItem[] = [
    { id: "new", label: "New chat", onSelect: () => void changeChat(null) },
    ...(history?.chats ?? []).map((c) => ({
      id: c.id,
      label: c.title,
      checked: c.current,
      onSelect: () => {
        if (!c.current) void changeChat(c.id);
      },
    })),
    // Its threads with other agents are in the switcher under the header.
  ];
  const [checks, setChecks] = useState<CheckIn[]>([]);
  useEffect(() => {
    let live = true;
    void listChecks(bot.id).then(
      (found) => live && setChecks(found.checks),
      () => undefined,
    );
    return () => {
      live = false;
    };
  }, [bot.id, bot.next_check_at]);
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [replyTo, setReplyTo] = useState<BotMessage | null>(null);
  const [sending, setSending] = useState(false);
  const [calling, setCalling] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const scroller = useRef<HTMLDivElement>(null);
  const foot = useRef<HTMLDivElement>(null);
  useFootSpace(scroller, foot);
  const pinnedToBottom = useRef(true);
  // The first scroll after opening a conversation jumps; later ones glide.
  const jumpNext = useRef(true);
  const [scrolled, setScrolled] = useState(false);
  const [awayFromBottom, setAwayFromBottom] = useState(false);
  const draft = drafts[bot.id] ?? "";
  // What the bot waits on, if anything: the composer turns into it until the person
  // chooses to type instead (Esc), which holds for that one question.
  const waiting = useMemo(
    () => whatsWaiting(convo.messages, convo.pending, convo.asking, convo.working),
    [convo.messages, convo.pending, convo.asking, convo.working],
  );
  const [typingInstead, setTypingInstead] = useState<string | null>(null);
  const docked = waiting !== null && typingInstead !== waiting.id;
  const setDraft = useCallback(
    (value: string) => setDrafts((d) => ({ ...d, [bot.id]: value })),
    [bot.id],
  );

  // Reading the conversation marks it read.
  useEffect(() => {
    if (bot.unread) void markRead(bot.id).then(onChanged, () => undefined);
  }, [bot.id, bot.unread, convo.messages.length, onChanged]);

  useEffect(() => {
    setReplyTo(null);
    setError(null);
    pinnedToBottom.current = true;
    jumpNext.current = true;
    setAwayFromBottom(false);
  }, [bot.id]);

  // Follow new messages, unless the person has scrolled up to read.
  useEffect(() => {
    const el = scroller.current;
    if (!el || !pinnedToBottom.current) return;
    el.scrollTo({ top: el.scrollHeight, behavior: jumpNext.current ? "auto" : "smooth" });
    if (convo.loaded) jumpNext.current = false;
  }, [convo.messages, convo.working, convo.loaded, convo.draft]);

  const toBottom = () => {
    const el = scroller.current;
    if (!el) return;
    pinnedToBottom.current = true;
    el.scrollTo({ top: el.scrollHeight, behavior: "smooth" });
  };

  const send = async (
    text: string,
    attachments: Attachment[] = [],
    voice = false,
  ): Promise<boolean> => {
    setSending(true);
    setError(null);
    try {
      const sent = await sendMessage(
        bot.id,
        text,
        replyTo?.id,
        attachments.map((a) => a.id),
        { voice },
      );
      setDraft("");
      setReplyTo(null);
      pinnedToBottom.current = true;
      if (!sent.admitted && sent.refusal_reason) setError(sent.refusal_reason);
      convo.poke();
      onChanged();
      return true;
    } catch (cause) {
      setError((cause as Error).message);
      return false;
    } finally {
      setSending(false);
    }
  };

  const stop = async () => {
    try {
      await stopBot(bot.id);
      convo.poke();
    } catch (cause) {
      setError((cause as Error).message);
    }
  };

  // Cards from the bot's other conversations; in a thread between agents, which has no
  // dock, its own cards too — so an approval there can be answered where it is.
  const otherCards = readOnly ? convo.elsewhere : convo.elsewhere.filter((c) => !c.here);
  const mood = moodOfConversation(convo.messages, {
    working: convo.working,
    pending: convo.pending.size + convo.asking.size,
    drafting: convo.draft !== null,
  });
  // Working for another agent shows even when that turn is in another conversation.
  const status = convo.workingFor
    ? `Working for ${convo.workingFor}`
    : convo.working
      ? "Working…"
    : convo.asking.size > 0
      ? "Waiting for you to sign in"
      : convo.pending.size > 0
        ? "Waiting for your approval"
        : bot.label || bot.description || "Ready";

  return (
    <section
      className={cx("convo", peers.length > 0 && "with-threads")}
      aria-label={`Conversation with ${bot.name}`}
    >
      <header className={cx("convo-head", scrolled && "scrolled")}>
        <button type="button" className="ibtn mobile-only" onClick={onBack} aria-label="Back">
          <ArrowLeftIcon />
        </button>
        <div className="convo-id">
          <Avatar bot={bot} mood={mood} size={40} live />
          <div className="convo-title">
            <h2>
              {readOnly
                ? `${bot.name} · with ${shownPeer?.peer_name ?? "another agent"}`
                : bot.name}
            </h2>
            <p className={cx(convo.working && "shimmer")}>
              <span
                className={cx(
                  "live-dot",
                  convo.working ? "on" : convo.asking.size + convo.pending.size > 0 && "wait",
                )}
                aria-hidden
              />
              {status}
              {checks[0]?.due_at && (
                <span className="check-line">
                  {" "}
                  · Checks back at{" "}
                  {new Date(checks[0].due_at).toLocaleTimeString([], {
                    hour: "2-digit",
                    minute: "2-digit",
                  })}{" "}
                  <button
                    type="button"
                    className="linkbtn"
                    onClick={() =>
                      void cancelCheck(bot.id, checks[0].id).then(() => setChecks(checks.slice(1)))
                    }
                  >
                    Cancel
                  </button>
                </span>
              )}
            </p>
          </div>
        </div>
        {!readOnly && (
          <Menu
            items={historyItems}
            label="Chats and history"
            heading={`Chats with ${bot.name}`}
            icon={<ClockIcon />}
            className="ibtn"
            onOpen={loadHistory}
          />
        )}
        <nav className="seg" aria-label="Panes">
        <button
          type="button"
          className={cx("tab", pane === "computer" && "on")}
          onClick={() => onPane(pane === "computer" ? null : "computer")}
          title="Watch or take control of this agent's screen"
        >
          <ComputerDesktopIcon /> <span className="tab-label">Computer</span>
        </button>
        <button
          type="button"
          className={cx("tab", pane === "files" && "on")}
          onClick={() => onPane(pane === "files" ? null : "files")}
          title="The files this agent's team shares"
        >
          <FolderIcon /> <span className="tab-label">Files</span>
        </button>
        <button
          type="button"
          className={cx("tab", pane === "skills" && "on")}
          onClick={() => onPane(pane === "skills" ? null : "skills")}
          title="How-tos every agent can follow"
        >
          <SkillsIcon /> <span className="tab-label">Skills</span>
        </button>
        <button
          type="button"
          className={cx("tab", pane === "apps" && "on")}
          onClick={() => onPane(pane === "apps" ? null : "apps")}
          title="Apps every agent can call directly"
        >
          <Squares2X2Icon /> <span className="tab-label">Apps</span>
        </button>
        <button
          type="button"
          className={cx("tab", pane === "details" && "on")}
          onClick={() => onPane(pane === "details" ? null : "details")}
          title="Who this agent is, its routines, memory and rules"
        >
          <InformationCircleIcon /> <span className="tab-label">Details</span>
        </button>
        </nav>
      </header>
      {peers.length > 0 && (
        <nav className="convo-threads" aria-label="Threads">
          <div className="seg">
            <button
              type="button"
              className={cx("tab", !readOnly && "on")}
              aria-current={!readOnly ? "true" : undefined}
              onClick={() => readOnly && onWithYou?.()}
            >
              With you
            </button>
            {peers.map((p) => (
              <button
                key={p.id}
                type="button"
                className={cx("tab", p.id === conversationId && "on")}
                aria-current={p.id === conversationId ? "true" : undefined}
                title={`${bot.name}'s thread with ${p.peer_name ?? "another agent"} · read only`}
                onClick={() => p.id !== conversationId && onReadInner?.(p.id)}
              >
                {p.peer_name ?? p.title}
              </button>
            ))}
          </div>
        </nav>
      )}

      <div
        className="convo-scroll"
        ref={scroller}
        onScroll={(e) => {
          const el = e.currentTarget;
          const gap = el.scrollHeight - el.scrollTop - el.clientHeight;
          pinnedToBottom.current = gap < 80;
          setAwayFromBottom(gap > 240);
          setScrolled(el.scrollTop > 4);
        }}
      >
        <div className="convo-inner">
          {convo.loaded && convo.messages.length === 0 && (
            <div className="welcome convo-welcome">
              <Avatar bot={bot} mood={mood} size={140} live />
              <h1>{bot.name}</h1>
              <p>
                {bot.description ||
                  "Give me a task in plain words. I'll use my browser to do it, show you each step, and ask before anything consequential."}
              </p>
              <div className="starter-chips">
                {STARTERS.map((s) => (
                  <button key={s} type="button" className="chipbtn" onClick={() => setDraft(s)}>
                    {s}
                  </button>
                ))}
              </div>
            </div>
          )}
          <MessageList
            bot={bot}
            messages={convo.messages}
            pending={convo.pending}
            asking={convo.asking}
            working={convo.working}
            draft={convo.draft}
            onReply={setReplyTo}
            onOpenFile={onOpenFile}
            onDecided={() => {
              convo.poke();
              onChanged();
            }}
          />
          {convo.error && !convo.loaded && <ErrorNotice>{convo.error}</ErrorNotice>}
          {error && <ErrorNotice>{error}</ErrorNotice>}
        </div>
      </div>
      {/* Floats over the end of the transcript, outside its scroller, so the
          transcript scrolls (and springs) under the composer's glass alone. */}
      <div className="convo-foot" ref={foot}>
        <div className="jump">
          <button
            type="button"
            className={cx("jump-btn", awayFromBottom && "show")}
            onClick={toBottom}
            tabIndex={awayFromBottom ? 0 : -1}
            aria-hidden={!awayFromBottom}
            aria-label="Scroll to latest"
            title="Scroll to latest"
          >
            <ArrowDownIcon />
          </button>
        </div>
        {calling && (
          <VoiceCall
            bot={bot}
            messages={convo.messages}
            working={convo.working}
            onSend={(text) => send(text, [], true)}
            onEnd={() => {
              setCalling(false);
              convo.poke();
            }}
          />
        )}
        {asked.slice(0, 3).map((r) => {
          const to = bots.find((b) => b.id === r.to_bot_id);
          return (
            <button
              key={r.id}
              type="button"
              className="elsewhere-card asked-card"
              onClick={() => void openAsk(r.to_bot_id)}
              title={r.summary}
            >
              {to && <Avatar bot={to} size={26} live />}
              <span className="asked-text">
                <span className={cx(r.state === "working" && "shimmer")}>
                  Asked {r.to_name ?? "an agent"}
                </span>{" "}
                · {clock(r.created_at, now)}
              </span>
              <ChevronRightIcon aria-hidden />
            </button>
          );
        })}
        {otherCards.length > 0 && (
          <ElsewhereCards
            bot={bot}
            cards={otherCards}
            onOpen={(conversationId) => onReadInner?.(conversationId)}
            onDecided={() => {
              convo.poke();
              onChanged();
            }}
          />
        )}
        {!readOnly && convo.queued.length > 0 && (
          <div className="queued-banner" role="status">
            <span>
              {bot.name} is finishing a task for {convo.workingFor ?? "another agent"}. Your
              message is next.
            </span>
            <button
              type="button"
              className="pbtn ghost"
              onClick={() =>
                void interruptBot(bot.id).then(
                  () => convo.poke(),
                  (cause: Error) => setError(cause.message),
                )
              }
            >
              Stop it and answer me
            </button>
          </div>
        )}
        {readOnly ? (
          <p className="screen-help" style={{ textAlign: "center", padding: "10px 16px 18px" }}>
            {bot.name}&apos;s thread with another agent. Only agents write here; you can still
            answer its cards.
          </p>
        ) : docked ? (
          <Dock
            bot={bot}
            waiting={waiting}
            onSend={(text) => send(text)}
            onDecided={() => {
              convo.poke();
              onChanged();
            }}
            onDismiss={() => setTypingInstead(waiting.id)}
          />
        ) : (
          <Composer
            bot={bot}
            waiting={waiting ? { kind: waiting.kind, onResume: () => setTypingInstead(null) } : null}
            bots={bots}
            working={convo.working}
            replyTo={replyTo}
            onCancelReply={() => setReplyTo(null)}
            onSend={send}
            onVoice={() => setCalling(true)}
            onStop={() => void stop()}
            sending={sending}
            draft={draft}
            onDraft={setDraft}
          />
        )}
      </div>
    </section>
  );
}
