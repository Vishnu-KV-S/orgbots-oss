"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { BOTS_BASE, type BotMessage, type PendingCard, fetchMessages } from "@/lib/api/bots";

const FAST_MS = 1000;
const SLOW_MS = 3000;

/** A reply the bot is still writing — a preview, replaced by the message when it lands. */
export interface Draft {
  run_id: string;
  step: number;
  kind: string;
  text: string;
}

export interface Conversation {
  messages: BotMessage[];
  /** The reply being written right now, if any. */
  draft: Draft | null;
  /** Pending-action ids still waiting on a decision. */
  pending: Set<string>;
  /** Credential cards still waiting for the person. */
  asking: Set<string>;
  working: boolean;
  runStatus: string | null;
  /** Every card the bot waits on, in any conversation, each saying whether it is here. */
  elsewhere: PendingCard[];
  /** The person's messages waiting behind a turn for another agent. */
  queued: string[];
  /** The agent whose request the bot is working on now. */
  workingFor: string | null;
  error: string | null;
  loaded: boolean;
  /** Fetch now, outside the timer — after sending, so the message appears at once. */
  poke: () => void;
}

/**
 * The transcript of one bot, kept up to date by polling with a cursor.
 *
 * Append-only on the server (`seq` only grows), so each poll asks for what is after
 * the last row it has and appends. Fast while the bot is working — the person is
 * watching each step land — and slow when it is idle. Switching bots resets it.
 *
 * It follows the person's current chat with the bot, starting over when that changes —
 * a new chat, an earlier one opened, here or on another device — or, with
 * `conversationId`, one conversation for good (the bot's inner one, to read).
 */
export function useConversation(
  botId: string | null,
  conversationId: string | null = null,
): Conversation {
  const [messages, setMessages] = useState<BotMessage[]>([]);
  const [pending, setPending] = useState<Set<string>>(new Set());
  const [asking, setAsking] = useState<Set<string>>(new Set());
  const [working, setWorking] = useState(false);
  const [elsewhere, setElsewhere] = useState<PendingCard[]>([]);
  const [queued, setQueued] = useState<string[]>([]);
  const [workingFor, setWorkingFor] = useState<string | null>(null);
  const [runStatus, setRunStatus] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [draft, setDraft] = useState<Draft | null>(null);
  const cursor = useRef(0);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const inflight = useRef(false);
  const current = useRef(botId);
  const fixed = useRef(conversationId);
  // The conversation on screen, as the server last said.
  const shown = useRef<string | null>(null);

  const tick = useCallback(async () => {
    const id = current.current;
    if (!id || inflight.current) return;
    inflight.current = true;
    let next = SLOW_MS;
    try {
      const page = await fetchMessages(id, cursor.current, undefined, fixed.current);
      if (current.current !== id) return;
      if (shown.current && page.conversation_id && page.conversation_id !== shown.current) {
        // The current chat changed: read the new one from its start, now.
        shown.current = page.conversation_id;
        cursor.current = 0;
        setMessages([]);
        setDraft(null);
        setLoaded(false);
        next = 0;
        return;
      }
      shown.current ??= page.conversation_id ?? null;
      if (page.messages.length > 0) {
        cursor.current = page.messages[page.messages.length - 1].seq;
        // The reply has landed: it takes the draft's place.
        if (page.messages.some((m) => m.role === "bot")) setDraft(null);
        setMessages((prev) => {
          const seen = new Set(prev.map((m) => m.id));
          return [...prev, ...page.messages.filter((m) => !seen.has(m.id))];
        });
      }
      setPending(new Set(page.pending));
      setAsking(new Set(page.credential_requests ?? []));
      setWorking(page.working);
      setRunStatus(page.run_status);
      setElsewhere(page.cards ?? []);
      setQueued(page.queued ?? []);
      setWorkingFor(page.working_for ?? null);
      setError(null);
      setLoaded(true);
      next = page.working ? FAST_MS : SLOW_MS;
    } catch (cause) {
      setError((cause as Error).message);
    } finally {
      inflight.current = false;
      if (current.current === id) {
        if (timer.current) clearTimeout(timer.current);
        timer.current = setTimeout(() => void tick(), next);
      }
    }
  }, []);

  useEffect(() => {
    current.current = botId;
    fixed.current = conversationId;
    shown.current = null;
    cursor.current = 0;
    setMessages([]);
    setPending(new Set());
    setAsking(new Set());
    setWorking(false);
    setRunStatus(null);
    setError(null);
    setLoaded(false);
    setDraft(null);
    if (timer.current) clearTimeout(timer.current);
    if (botId) void tick();
    return () => {
      if (timer.current) clearTimeout(timer.current);
    };
  }, [botId, conversationId, tick]);

  const poke = useCallback(() => {
    if (timer.current) clearTimeout(timer.current);
    void tick();
  }, [tick]);

  // While the bot works, its reply is followed as it is written (server-sent events).
  // When the draft goes away the message has landed, so fetch it now rather than on
  // the next tick.
  useEffect(() => {
    if (!botId || !working || typeof EventSource === "undefined") {
      setDraft(null);
      return;
    }
    const source = new EventSource(`${BOTS_BASE}/${botId}/draft`);
    let showing = false;
    source.onmessage = (event) => {
      let data: Partial<Draft>;
      try {
        data = JSON.parse(event.data) as Partial<Draft>;
      } catch {
        return;
      }
      if (data.text) {
        showing = true;
        setDraft(data as Draft);
      } else if (showing) {
        showing = false;
        poke();
      }
    };
    return () => source.close();
  }, [botId, working, poke]);

  return {
    messages,
    draft,
    pending,
    asking,
    working,
    runStatus,
    elsewhere,
    queued,
    workingFor,
    error,
    loaded,
    poke,
  };
}
