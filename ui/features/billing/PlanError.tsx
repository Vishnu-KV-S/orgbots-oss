"use client";

import { ErrorNotice } from "@/components/ui";
import { openSettings } from "./open";

/**
 * A failed write's message, with a way out when the reason is the plan: a 402 is the
 * runtime saying the organization's plan has no room for another agent or person, and
 * the message says which. Anything else is shown as the plain error it is.
 */
export function PlanError({ error, status }: { error: string | null; status: number | null }) {
  if (!error) return null;
  if (status !== 402) return <ErrorNotice>{error}</ErrorNotice>;
  return (
    <div className="error plan-limit" role="alert">
      <span className="grow">{sentence(error)}</span>
      <button type="button" className="pbtn primary" onClick={() => openSettings("billing")}>
        Upgrade
      </button>
    </div>
  );
}

/** The runtime's messages are lower-case clauses; a notice reads better as a sentence. */
export function sentence(text: string): string {
  const t = text.trim();
  if (!t) return t;
  const head = t[0].toUpperCase() + t.slice(1);
  return /[.!?]$/.test(head) ? head : `${head}.`;
}
