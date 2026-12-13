"use client";

import type { ComponentType, ReactNode } from "react";
import { cx } from "@/lib/cx";
import { CheckIcon, ClipboardIcon } from "@/components/icons";
import { useFlash } from "./hooks";

/**
 * The small pieces every panel page is made of: buttons, status tags, stat tiles,
 * copy buttons. Kept apart from `components/ui` because they are the admin panels'
 * vocabulary (a stat tile, a primary button), not the observer's.
 */

export type BtnVariant = "default" | "primary" | "danger" | "ghost";

export function Btn({
  variant = "default",
  icon: Icon,
  pending,
  disabled,
  onClick,
  type = "button",
  title,
  small,
  children,
}: {
  variant?: BtnVariant;
  icon?: ComponentType<{ className?: string }>;
  /** In flight: disabled, with a spinner in place of the icon. */
  pending?: boolean;
  disabled?: boolean;
  onClick?: () => void;
  type?: "button" | "submit";
  title?: string;
  small?: boolean;
  children?: ReactNode;
}) {
  return (
    <button
      type={type}
      className={cx("pn-btn", variant !== "default" && variant, small && "small", !children && "icon-only")}
      disabled={disabled || pending}
      onClick={onClick}
      title={title}
      aria-label={!children ? title : undefined}
      aria-busy={pending || undefined}
    >
      {pending ? <span className="pn-spin" aria-hidden /> : Icon && <Icon />}
      {children}
    </button>
  );
}

export type TagTone = "neutral" | "ok" | "warn" | "bad" | "faint";

/** A one-word status: active, suspended, saved, from environment. */
export function Tag({ tone = "neutral", title, children }: { tone?: TagTone; title?: string; children: ReactNode }) {
  return (
    <span className={cx("pn-tag", tone)} title={title}>
      {children}
    </span>
  );
}

/** The tone a subscription or organization status reads in. */
export function statusTone(status: string | null | undefined): TagTone {
  switch (status) {
    case "active":
    case "trialing":
    case "succeeded":
    case "paid":
      return "ok";
    case "past_due":
    case "pending":
      return "warn";
    case "suspended":
    case "failed":
    case "expired":
      return "bad";
    default:
      return "faint";
  }
}

export function StatGrid({ children }: { children: ReactNode }) {
  return <div className="pn-stats">{children}</div>;
}

/** One figure, its label, and an optional line of context under it. */
export function StatTile({
  label,
  value,
  note,
  icon: Icon,
}: {
  label: string;
  value: ReactNode;
  note?: ReactNode;
  icon?: ComponentType<{ className?: string }>;
}) {
  return (
    <div className="pn-stat">
      <div className="pn-stat-label">
        {Icon && <Icon />}
        <span>{label}</span>
      </div>
      <div className="pn-stat-value">{value}</div>
      {note && <div className="pn-stat-note">{note}</div>}
    </div>
  );
}

/**
 * Copies `text` to the clipboard. The async API needs a secure context; on plain HTTP
 * (a self-hosted runtime on a LAN address) the old `execCommand` path still works.
 */
export async function copyToClipboard(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    const area = document.createElement("textarea");
    area.value = text;
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    const ok = document.execCommand("copy");
    area.remove();
    return ok;
  }
}

export function CopyButton({ text, label = "Copy" }: { text: string; label?: string }) {
  const [flash, setFlash] = useFlash();
  return (
    <Btn
      small
      icon={flash ? CheckIcon : ClipboardIcon}
      onClick={async () => setFlash((await copyToClipboard(text)) ? "Copied" : "Copy failed")}
    >
      {flash ?? label}
    </Btn>
  );
}

/** A value that reads as code: an id, a link, a key hint. */
export function Mono({ children }: { children: ReactNode }) {
  return <code className="pn-mono">{children}</code>;
}

/** A line of muted text under a control. */
export function Hint({ children, tone }: { children: ReactNode; tone?: "bad" | "ok" }) {
  return <p className={cx("pn-hint", tone)}>{children}</p>;
}

/** Inline success line after an action; it fades on its own via the caller's flash. */
export function Notice({ children }: { children: ReactNode }) {
  return (
    <p className="pn-notice" role="status">
      <CheckIcon />
      {children}
    </p>
  );
}

/** A segmented control: a few options, one chosen. */
export function Segmented<T extends string>({
  options,
  value,
  onChange,
  label,
}: {
  options: { value: T; label: string }[];
  value: T;
  onChange: (v: T) => void;
  label: string;
}) {
  return (
    <div className="pn-seg" role="radiogroup" aria-label={label}>
      {options.map((o) => (
        <button
          key={o.value}
          type="button"
          role="radio"
          aria-checked={o.value === value}
          className={cx(o.value === value && "on")}
          onClick={() => onChange(o.value)}
        >
          {o.label}
        </button>
      ))}
    </div>
  );
}
