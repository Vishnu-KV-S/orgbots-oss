"use client";

import { EllipsisHorizontalIcon } from "@/components/icons";
import { useEffect, useRef, useState } from "react";
import { cx } from "@/lib/cx";

export interface MenuItem {
  label: string;
  onSelect: () => void;
  danger?: boolean;
  /** Ticked: the one in use (a chat's history marks the open chat). */
  checked?: boolean;
  /** Unique among the items, when two may share a label. */
  id?: string;
}

/** A small dropdown — "…" by default, or `icon` with `className` for its button.
 * Closes on outside click and Escape. */
export function Menu({
  items,
  label = "More",
  icon,
  className = "brow-menu",
  heading,
  onOpen,
}: {
  items: MenuItem[];
  label?: string;
  icon?: React.ReactNode;
  className?: string;
  /** A line over the items, saying what they are. */
  heading?: string;
  /** Called as it opens — to fetch what it lists. */
  onOpen?: () => void;
}) {
  const [open, setOpen] = useState(false);
  const root = useRef<HTMLSpanElement>(null);

  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) => {
      if (!root.current?.contains(e.target as Node)) setOpen(false);
    };
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && setOpen(false);
    document.addEventListener("mousedown", onDown);
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("mousedown", onDown);
      document.removeEventListener("keydown", onKey);
    };
  }, [open]);

  return (
    <span ref={root} style={{ position: "relative" }}>
      <button
        type="button"
        className={className}
        aria-label={label}
        aria-expanded={open}
        title={label}
        onClick={(e) => {
          e.stopPropagation();
          if (!open) onOpen?.();
          setOpen((o) => !o);
        }}
      >
        {icon ?? <EllipsisHorizontalIcon />}
      </button>
      {open && (
        <div
          className="popmenu"
          style={{ bottom: "auto", top: "calc(100% + 4px)", left: "auto", right: 0, minWidth: 190 }}
          role="menu"
        >
          {heading && <div className="popmenu-label">{heading}</div>}
          {items.map((item) => (
            <button
              key={item.id ?? item.label}
              type="button"
              role="menuitem"
              className={cx("popitem", item.danger && "danger")}
              onClick={(e) => {
                e.stopPropagation();
                setOpen(false);
                item.onSelect();
              }}
            >
              {item.checked ? "✓ " : ""}
              {item.label}
            </button>
          ))}
        </div>
      )}
    </span>
  );
}
