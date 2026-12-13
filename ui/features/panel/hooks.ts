"use client";

import { useCallback, useEffect, useState } from "react";

/**
 * The section a panel shows, kept in `?tab=` so a reload or a shared link lands on the
 * same page. The page reads the first value on the server (`searchParams`) and hands it
 * in, which keeps `useSearchParams` — and the Suspense boundary a static build would
 * demand for it — out of the panels altogether. Later changes write the URL with
 * `history.replaceState`, which the app router observes, so nothing re-renders twice.
 */
export function useTab<T extends string>(
  tabs: readonly T[],
  initial: string | undefined,
): [T, (next: T) => void] {
  const pick = (t: string | undefined): T => (tabs.includes(t as T) ? (t as T) : tabs[0]);
  const [tab, setTab] = useState<T>(() => pick(initial));
  // The list can shrink after load (a self-hosted runtime has no plans tab): fall back.
  const current = tabs.includes(tab) ? tab : tabs[0];
  const select = useCallback((next: T) => {
    setTab(next);
    const url = new URL(window.location.href);
    url.searchParams.set("tab", next);
    window.history.replaceState(window.history.state, "", url);
    window.scrollTo({ top: 0 });
  }, []);
  return [current, select];
}

/** `value`, once it has stopped changing for `ms` — a search box's query. */
export function useDebounced<T>(value: T, ms = 250): T {
  const [settled, setSettled] = useState(value);
  useEffect(() => {
    const timer = setTimeout(() => setSettled(value), ms);
    return () => clearTimeout(timer);
  }, [value, ms]);
  return settled;
}

/** A short-lived "Copied" / "Saved" flag that clears itself. */
export function useFlash(ms = 1800): [string | null, (text: string) => void] {
  const [text, setText] = useState<string | null>(null);
  useEffect(() => {
    if (!text) return;
    const timer = setTimeout(() => setText(null), ms);
    return () => clearTimeout(timer);
  }, [text, ms]);
  return [text, setText];
}
