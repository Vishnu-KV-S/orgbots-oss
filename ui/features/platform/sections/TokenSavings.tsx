"use client";

import { useState } from "react";
import { getTokenSavings, saveTokenSavings, type TokenSavings } from "@/lib/api/platform";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { PageHead, Panel, Toggle } from "@/features/panel";

/**
 * How every agent's prompt is laid out for the AI providers' caches, for the whole
 * platform (`runtime/domain/token_savings.py`). Agents read the same information either
 * way; with these on, the part of it that repeats from step to step comes first, so the
 * provider serves it from its cache at a fraction of the price. Each switch saves as it is
 * flipped, is in the audit trail, and reaches running agents within seconds.
 */
export function TokenSavingsSection() {
  const res = useResource(getTokenSavings);
  const [latest, setLatest] = useState<TokenSavings | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const value = latest ?? res.data;

  const flip = async (key: keyof TokenSavings, on: boolean) => {
    setBusy(true);
    setError(null);
    try {
      setLatest(await saveTokenSavings({ [key]: on }));
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      <PageHead
        title="Token savings"
        sub="How every agent's prompt is arranged so the AI provider can reuse most of it from its cache, at about a tenth of the price. Agents see the same information either way."
      />
      <Panel title="For every organization" sub="Changes reach running agents within seconds.">
        {res.error && !value && <ErrorNotice>{res.error}</ErrorNotice>}
        {value && (
          <>
            <Toggle
              checked={value.stable_prompt_times}
              disabled={busy}
              onChange={(on) => void flip("stable_prompt_times", on)}
              label="Steady times"
              hint="Agents see clock times (“changed at 14:05”, “next at 18:00”) instead of “2 minutes ago”, so the start of what they read stays the same from step to step."
            />
            <Toggle
              checked={value.cache_friendly_prompts}
              disabled={busy}
              onChange={(on) => void flip("cache_friendly_prompts", on)}
              label="Cache-friendly order"
              hint="An agent's memory and recent files come after the conversation, labelled as background, so the conversation is reused from the cache on every step of a task. Turn off if agents seem to weigh their memory differently."
            />
          </>
        )}
        {error && <ErrorNotice>{error}</ErrorNotice>}
      </Panel>
    </>
  );
}
