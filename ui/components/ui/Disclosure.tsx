"use client";

import { ChevronRightIcon } from "@/components/icons";
import { useId, useState } from "react";
import { cx } from "@/lib/cx";

/**
 * Progressive disclosure: what most people need stays in view, and the rest waits
 * behind one row that says what is inside. Closed, it shows a `summary` — what has
 * been set in there — so nothing configured is hidden without a trace. It opens by
 * growing to its content's height; closed, its content is inert, out of the tab order.
 */
export function Disclosure({
  label,
  summary,
  defaultOpen = false,
  className,
  children,
}: {
  label: string;
  summary?: React.ReactNode;
  defaultOpen?: boolean;
  className?: string;
  children: React.ReactNode;
}) {
  const [open, setOpen] = useState(defaultOpen);
  const id = useId();
  return (
    <div className={cx("disclosure", open && "open", className)}>
      <button
        type="button"
        className="disclosure-head"
        aria-expanded={open}
        aria-controls={id}
        onClick={() => setOpen((o) => !o)}
      >
        <span className="disclosure-label">{label}</span>
        {summary && <span className="disclosure-summary">{summary}</span>}
        <ChevronRightIcon className="disclosure-chev" />
      </button>
      <div id={id} className="disclosure-body" inert={!open}>
        <div className="disclosure-inner">{children}</div>
      </div>
    </div>
  );
}

/** "Working style, When to ask" — the names of what is set, for a closed summary. */
export function filledSummary(fields: [string, unknown][], empty = "Optional"): string {
  const set = fields
    .filter(([, v]) =>
      typeof v === "boolean"
        ? v
        : Array.isArray(v)
          ? v.some((l) => String(l).trim())
          : String(v ?? "").trim(),
    )
    .map(([name]) => name);
  return set.length ? set.join(", ") : empty;
}
