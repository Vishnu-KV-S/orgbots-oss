"use client";

import { useEffect } from "react";

/**
 * The Settings dialog's tabs, and a way for anything on the page to open one.
 *
 * An "Upgrade" button deep inside the new-agent page or the Team dialog has no handle on
 * the workspace's dialog state, so it asks for it with a window event; `BotsScreen`
 * listens and opens Settings on that tab. The payment providers come back to
 * `/?settings=billing&billing=done|cancelled`, which the workspace reads the same way.
 */
export type SettingsTab = "general" | "usage" | "models" | "ai" | "billing";

const EVENT = "aor:open-settings";

export function openSettings(tab: SettingsTab = "general") {
  window.dispatchEvent(new CustomEvent<SettingsTab>(EVENT, { detail: tab }));
}

export function useSettingsRequests(onOpen: (tab: SettingsTab) => void) {
  useEffect(() => {
    const handler = (e: Event) => onOpen((e as CustomEvent<SettingsTab>).detail ?? "general");
    window.addEventListener(EVENT, handler);
    return () => window.removeEventListener(EVENT, handler);
  }, [onOpen]);
}

export function isSettingsTab(value: string | null): value is SettingsTab {
  return (
    value === "general" ||
    value === "usage" ||
    value === "models" ||
    value === "ai" ||
    value === "billing"
  );
}
