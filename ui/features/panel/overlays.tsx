"use client";

import { useEffect, useRef, useState, type ReactNode } from "react";
import { ErrorNotice } from "@/components/ui";
import { XMarkIcon } from "@/components/icons";
import { Btn } from "./controls";

/**
 * The two things that float over a panel page: a drawer for a record's detail, and a
 * dialog that asks before something that can't be undone. Both close on Escape and on
 * a click outside, and both lock the page behind them from scrolling.
 */

function useOverlay(open: boolean, onClose: () => void) {
  // The latest `onClose`, without re-binding the key listener on every render.
  const close = useRef(onClose);
  useEffect(() => {
    close.current = onClose;
  });
  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") close.current();
    };
    document.addEventListener("keydown", onKey);
    const overflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    return () => {
      document.removeEventListener("keydown", onKey);
      document.body.style.overflow = overflow;
    };
  }, [open]);
}

export function Drawer({
  open,
  onClose,
  title,
  sub,
  actions,
  children,
}: {
  open: boolean;
  onClose: () => void;
  title: ReactNode;
  sub?: ReactNode;
  actions?: ReactNode;
  children: ReactNode;
}) {
  useOverlay(open, onClose);
  if (!open) return null;
  return (
    <div className="pn-overlay" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <aside className="pn-drawer" role="dialog" aria-modal="true" aria-label={typeof title === "string" ? title : undefined}>
        <header className="pn-drawer-head">
          <div className="pn-drawer-title">
            <h2>{title}</h2>
            {sub && <div className="pn-drawer-sub">{sub}</div>}
          </div>
          <Btn variant="ghost" icon={XMarkIcon} title="Close" onClick={onClose} />
        </header>
        {actions && <div className="pn-drawer-actions">{actions}</div>}
        <div className="pn-drawer-body">{children}</div>
      </aside>
    </div>
  );
}

/**
 * Asks before acting. With `reason`, it also collects a line of text (why an
 * organization is suspended) and hands it to `onConfirm`. The caller keeps the pending
 * and error state, so a failed delete stays on screen inside the dialog that caused it.
 */
export function ConfirmDialog({
  open,
  title,
  children,
  confirmLabel = "Confirm",
  danger,
  reason,
  pending,
  error,
  onConfirm,
  onClose,
}: {
  open: boolean;
  title: string;
  children?: ReactNode;
  confirmLabel?: string;
  danger?: boolean;
  /** A label for an optional free-text reason. */
  reason?: string;
  pending?: boolean;
  error?: string | null;
  onConfirm: (reason: string) => void;
  onClose: () => void;
}) {
  const [text, setText] = useState("");
  useOverlay(open, onClose);
  // A fresh dialog starts blank, not with the last suspension's reason.
  useEffect(() => {
    if (open) setText("");
  }, [open]);
  if (!open) return null;
  return (
    <div className="pn-overlay center" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <form
        className="pn-dialog"
        role="alertdialog"
        aria-modal="true"
        aria-label={title}
        onSubmit={(e) => {
          e.preventDefault();
          onConfirm(text.trim());
        }}
      >
        <h2>{title}</h2>
        {children && <div className="pn-dialog-body">{children}</div>}
        {reason && (
          <label className="pn-field">
            <span className="pn-label">{reason}</span>
            <input
              className="pn-input"
              value={text}
              autoFocus
              maxLength={300}
              onChange={(e) => setText(e.target.value)}
            />
          </label>
        )}
        {error && <ErrorNotice>{error}</ErrorNotice>}
        <div className="pn-dialog-actions">
          <Btn variant="ghost" onClick={onClose} disabled={pending}>
            Cancel
          </Btn>
          <Btn type="submit" variant={danger ? "danger" : "primary"} pending={pending}>
            {confirmLabel}
          </Btn>
        </div>
      </form>
    </div>
  );
}
