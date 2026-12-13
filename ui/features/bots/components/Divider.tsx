"use client";

import { useEffect, useRef, useState } from "react";

const STEP = 16;

/**
 * A column's width the person dragged it to, kept in this browser; null until they
 * have, so the layout's own default applies.
 */
export function useColumnWidth(key: string) {
  const [width, setWidth] = useState<number | null>(null);
  useEffect(() => {
    try {
      const saved = Number(localStorage.getItem(key));
      if (saved > 0) setWidth(saved);
    } catch {
      /* no storage: the default width */
    }
  }, [key]);
  const set = (next: number | null) => {
    setWidth(next);
    try {
      if (next === null) localStorage.removeItem(key);
      else localStorage.setItem(key, String(Math.round(next)));
    } catch {
      /* the width just is not remembered */
    }
  };
  return [width, set] as const;
}

/**
 * A handle on one edge of a column, dragged to resize it: `edge` is the side of the
 * column it sits on, so dragging away from the column widens it. A double-click puts
 * the default back; arrow keys move it in steps. `bounds` gives the allowed widths at
 * the moment, which depend on the window and the other columns.
 */
export function Divider({
  edge,
  label,
  width,
  onWidth,
  bounds,
}: {
  edge: "left" | "right";
  label: string;
  width: number | null;
  onWidth: (width: number | null) => void;
  bounds: () => { min: number; max: number };
}) {
  const handle = useRef<HTMLDivElement>(null);
  const [dragging, setDragging] = useState(false);
  const current = () => handle.current?.parentElement?.getBoundingClientRect().width ?? width ?? 0;
  const clamp = (w: number) => {
    const { min, max } = bounds();
    return Math.min(Math.max(w, min), Math.max(min, max));
  };

  return (
    <div
      ref={handle}
      role="separator"
      aria-orientation="vertical"
      aria-label={label}
      aria-valuenow={Math.round(width ?? current())}
      tabIndex={0}
      title="Drag to resize · double-click to reset"
      className={`divider divider-${edge}${dragging ? " dragging" : ""}`}
      onPointerDown={(e) => {
        if (e.button !== 0) return;
        e.preventDefault();
        const el = e.currentTarget;
        el.setPointerCapture(e.pointerId);
        const startX = e.clientX;
        const start = current();
        const sign = edge === "right" ? 1 : -1;
        setDragging(true);
        document.documentElement.classList.add("resizing");
        const move = (ev: PointerEvent) => onWidth(clamp(start + sign * (ev.clientX - startX)));
        const up = () => {
          setDragging(false);
          document.documentElement.classList.remove("resizing");
          el.removeEventListener("pointermove", move);
          el.removeEventListener("pointerup", up);
          el.removeEventListener("pointercancel", up);
        };
        el.addEventListener("pointermove", move);
        el.addEventListener("pointerup", up);
        el.addEventListener("pointercancel", up);
      }}
      onDoubleClick={() => onWidth(null)}
      onKeyDown={(e) => {
        const grow = edge === "right" ? "ArrowRight" : "ArrowLeft";
        const shrink = edge === "right" ? "ArrowLeft" : "ArrowRight";
        if (e.key === grow) onWidth(clamp(current() + STEP));
        else if (e.key === shrink) onWidth(clamp(current() - STEP));
        else if (e.key === "Home" || e.key === "Escape") onWidth(null);
        else return;
        e.preventDefault();
      }}
    />
  );
}
