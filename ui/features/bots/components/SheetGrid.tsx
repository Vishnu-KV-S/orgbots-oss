"use client";

import { type RefObject, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { CellFormat, SheetCell, SheetTab } from "@/lib/api/sheets";
import { cx } from "@/lib/cx";
import {
  MAX_COLS,
  MAX_ROWS,
  type Selection,
  boxOf,
  cellName,
  colName,
  isError,
} from "../lib/sheet";

/**
 * The grid itself: column letters across the top, row numbers down the side, and the
 * cells — only the ones in view. A 10,000-row sheet is a tall empty box with a few
 * hundred cells drawn where the person is looking, so scrolling stays smooth whatever
 * the size.
 *
 * Frozen rows and columns stay put with `position: sticky`: a band along the top
 * (the column letters and the frozen rows), a band down the side (the row numbers
 * and the frozen columns) and the corner where they meet, which sticks both ways.
 * Every layer places a cell at the same coordinates, so a cell is drawn the same
 * wherever it lands.
 *
 * It owns only what is on screen — the scroll and a column being dragged wider. The
 * sheet, the selection and the cell being typed into belong to the editor around it.
 */

export const ROW_H = 24;
export const HEAD_H = 24;
export const HEAD_W = 46;
export const COL_W = 100;
const OVERSCAN = 4;

export interface Editing {
  text: string;
  /** Started by typing over the cell: the arrow keys then finish it and move, as in
   * Excel. Started with F2 or a double-click, they move the caret instead. */
  typed: boolean;
  /** Where the caret is: in the cell, or in the formula bar above. */
  where: "cell" | "bar";
}

export function SheetGrid({
  tab,
  pending,
  sel,
  editing,
  scrollerRef,
  onSelect,
  onEditText,
  onStartEdit,
  onCommit,
  onCancel,
  onClear,
  onToggle,
  onWidth,
}: {
  tab: SheetTab;
  /** What was just typed, shown until the runtime answers with the worked-out cell. */
  pending: Record<string, string>;
  sel: Selection;
  editing: Editing | null;
  scrollerRef: RefObject<HTMLDivElement | null>;
  onSelect: (sel: Selection) => void;
  onEditText: (text: string) => void;
  /** Start typing into the active cell: over it (`text`), or into what it holds (null). */
  onStartEdit: (text: string | null) => void;
  /** Finish the edit, then move the active cell by `[rows, cols]`. */
  onCommit: (move: [number, number]) => void;
  onCancel: () => void;
  onClear: () => void;
  onToggle: (key: "b" | "i" | "u") => void;
  onWidth: (col: string, px: number) => void;
}) {
  const [fr, fc] = tab.freeze;
  const box = boxOf(sel);
  const [view, setView] = useState({ top: 0, left: 0, w: 600, h: 400 });
  const [drag, setDrag] = useState<{ c: number; px: number } | null>(null);

  // As far as the grid reaches: the filled area, room past it to keep typing, and
  // wherever the selection has gone.
  const rows = Math.min(MAX_ROWS, Math.max(tab.rows + 40, 80, box.bottom + 20, fr + 20));
  const cols = Math.min(MAX_COLS, Math.max(tab.cols + 6, 18, box.right + 6, fc + 6));

  const widthOf = (c: number) =>
    drag?.c === c ? drag.px : (tab.widths[colName(c)] ?? COL_W);
  // Where each column starts; `offs[cols]` is the width of them all.
  const offs = useMemo(() => {
    const out = [0];
    for (let c = 0; c < cols; c++) {
      out.push(out[c] + (drag?.c === c ? drag.px : (tab.widths[colName(c)] ?? COL_W)));
    }
    return out;
  }, [cols, tab.widths, drag]);
  const totalW = HEAD_W + offs[cols];
  const totalH = HEAD_H + rows * ROW_H;
  const frozenW = offs[Math.min(fc, cols)];
  const frozenH = fr * ROW_H;
  const bandH = HEAD_H + frozenH;
  const sideW = HEAD_W + frozenW;

  // --- what is in view ----------------------------------------------------------------
  useLayoutEffect(() => {
    const el = scrollerRef.current;
    if (!el) return;
    let frame = 0;
    const measure = () => {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() =>
        setView({
          top: el.scrollTop,
          left: el.scrollLeft,
          w: el.clientWidth,
          h: el.clientHeight,
        }),
      );
    };
    measure();
    el.addEventListener("scroll", measure, { passive: true });
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => {
      cancelAnimationFrame(frame);
      el.removeEventListener("scroll", measure);
      observer.disconnect();
    };
  }, [scrollerRef]);

  const r0 = Math.max(fr, Math.floor(view.top / ROW_H) - OVERSCAN);
  const r1 = Math.min(rows - 1, Math.ceil((view.top + view.h) / ROW_H) + OVERSCAN);
  let c0 = fc;
  while (c0 < cols - 1 && offs[c0 + 1] < view.left) c0++;
  c0 = Math.max(fc, c0 - 1);
  let c1 = c0;
  while (c1 < cols - 1 && offs[c1] < view.left + view.w) c1++;
  c1 = Math.min(cols - 1, c1 + 1);

  const range = (from: number, to: number) => {
    const out: number[] = [];
    for (let i = from; i <= to; i++) out.push(i);
    return out;
  };
  const bodyRows = range(r0, r1);
  const bodyCols = range(c0, c1);
  const frozenRows = range(0, Math.min(fr, rows) - 1);
  const frozenCols = range(0, Math.min(fc, cols) - 1);

  // Keep the active end of the selection in view as the keyboard moves it.
  const [fr0, fc0] = sel.focus;
  useEffect(() => {
    const el = scrollerRef.current;
    if (!el) return;
    if (fr0 >= fr) {
      const y = fr0 * ROW_H;
      if (y < el.scrollTop + frozenH) el.scrollTop = y - frozenH;
      else if (HEAD_H + y + ROW_H > el.scrollTop + el.clientHeight)
        el.scrollTop = HEAD_H + y + ROW_H - el.clientHeight;
    }
    if (fc0 >= fc && sel.whole !== "row") {
      const x = offs[fc0] ?? 0;
      const w = (offs[fc0 + 1] ?? x + COL_W) - x;
      if (x < el.scrollLeft + frozenW) el.scrollLeft = x - frozenW;
      else if (HEAD_W + x + w > el.scrollLeft + el.clientWidth)
        el.scrollLeft = HEAD_W + x + w - el.clientWidth;
    }
    // Only a move of the selection scrolls, not a column resized or a refetch.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [fr0, fc0]);

  // --- selection --------------------------------------------------------------------
  const inBox = (r: number, c: number) =>
    (sel.whole === "col" || (r >= box.top && r <= box.bottom)) &&
    (sel.whole === "row" || (c >= box.left && c <= box.right));
  const multi = sel.whole || box.top !== box.bottom || box.left !== box.right;

  const pick = (r: number, c: number, extend: boolean) =>
    onSelect(extend ? { ...sel, focus: [r, c] } : { anchor: [r, c], focus: [r, c], whole: null });

  const pickCol = (c: number, extend: boolean) =>
    onSelect({
      anchor: extend ? [0, sel.anchor[1]] : [0, c],
      focus: [Math.max(tab.rows - 1, 0), c],
      whole: "col",
    });
  const pickRow = (r: number, extend: boolean) =>
    onSelect({
      anchor: extend ? [sel.anchor[0], 0] : [r, 0],
      focus: [r, Math.max(tab.cols - 1, 0)],
      whole: "row",
    });

  // --- the keyboard -----------------------------------------------------------------
  const onKeyDown = (e: React.KeyboardEvent<HTMLDivElement>) => {
    if (editing || e.target !== e.currentTarget) return;
    const mod = e.metaKey || e.ctrlKey;
    const [ar, ac] = sel.anchor;
    const fRow = sel.focus[0];
    const page = Math.max(1, Math.floor(view.h / ROW_H) - 2);
    const move = (dr: number, dc: number, extend: boolean) => {
      e.preventDefault();
      const from = extend ? sel.focus : sel.anchor;
      let r = from[0] + dr;
      let c = from[1] + dc;
      if (mod && dr) r = dr > 0 ? (from[0] < tab.rows - 1 ? tab.rows - 1 : MAX_ROWS - 1) : 0;
      if (mod && dc) c = dc > 0 ? (from[1] < tab.cols - 1 ? tab.cols - 1 : MAX_COLS - 1) : 0;
      r = Math.max(0, Math.min(MAX_ROWS - 1, r));
      c = Math.max(0, Math.min(MAX_COLS - 1, c));
      pick(r, c, extend);
    };
    switch (e.key) {
      case "ArrowUp":
        return move(-1, 0, e.shiftKey);
      case "ArrowDown":
        return move(1, 0, e.shiftKey);
      case "ArrowLeft":
        return move(0, -1, e.shiftKey);
      case "ArrowRight":
        return move(0, 1, e.shiftKey);
      case "PageDown":
        return move(page, 0, e.shiftKey);
      case "PageUp":
        return move(-page, 0, e.shiftKey);
      case "Home":
        e.preventDefault();
        return pick(mod ? 0 : fRow, 0, e.shiftKey);
      case "Tab":
        e.preventDefault();
        return pick(ar, Math.max(0, Math.min(MAX_COLS - 1, ac + (e.shiftKey ? -1 : 1))), false);
      case "Enter":
        e.preventDefault();
        return pick(Math.max(0, Math.min(MAX_ROWS - 1, ar + (e.shiftKey ? -1 : 1))), ac, false);
      case "F2":
        e.preventDefault();
        return onStartEdit(null);
      case "Delete":
      case "Backspace":
        e.preventDefault();
        return onClear();
    }
    if (mod) {
      const k = e.key.toLowerCase();
      if (k === "b" || k === "i" || k === "u") {
        e.preventDefault();
        onToggle(k);
      } else if (k === "a") {
        e.preventDefault();
        onSelect({
          anchor: [0, 0],
          focus: [Math.max(tab.rows - 1, 0), Math.max(tab.cols - 1, 0)],
          whole: null,
        });
      }
      return;
    }
    if (e.key.length === 1 && !e.altKey) {
      e.preventDefault();
      onStartEdit(e.key);
    }
  };

  const onEditorKey = (e: React.KeyboardEvent<HTMLInputElement>) => {
    const arrows: Record<string, [number, number]> = {
      ArrowUp: [-1, 0],
      ArrowDown: [1, 0],
      ArrowLeft: [0, -1],
      ArrowRight: [0, 1],
    };
    if (e.key === "Enter") {
      e.preventDefault();
      onCommit([e.shiftKey ? -1 : 1, 0]);
    } else if (e.key === "Tab") {
      e.preventDefault();
      onCommit([0, e.shiftKey ? -1 : 1]);
    } else if (e.key === "Escape") {
      e.preventDefault();
      e.stopPropagation();
      onCancel();
    } else if (editing?.typed && arrows[e.key]) {
      e.preventDefault();
      onCommit(arrows[e.key]);
    }
  };

  // --- drawing ----------------------------------------------------------------------
  const cellAt = (r: number, c: number) => {
    const key = cellName(r, c);
    const style: React.CSSProperties = {
      left: HEAD_W + offs[c],
      top: HEAD_H + r * ROW_H,
      width: offs[c + 1] - offs[c],
      height: ROW_H,
    };
    const active = r === sel.anchor[0] && c === sel.anchor[1];
    const cls = cx("sg-cell", inBox(r, c) && multi && "in-sel", active && "active");
    if (active && editing?.where === "cell") {
      return (
        <div key={key} className={cx(cls, "editing")} style={style}>
          <input
            className="sg-input"
            aria-label={`Edit ${key}`}
            value={editing.text}
            autoFocus
            spellCheck={false}
            onFocus={(e) => {
              const n = e.currentTarget.value.length;
              e.currentTarget.setSelectionRange(n, n);
            }}
            onChange={(e) => onEditText(e.target.value)}
            onKeyDown={onEditorKey}
          />
        </div>
      );
    }
    const typed = pending[key];
    const cell: SheetCell | undefined = tab.cells[key];
    const fmt: CellFormat | undefined = tab.formats[key];
    const text = typed ?? cell?.t ?? "";
    if (!text && !fmt?.fill && !active && !(multi && inBox(r, c))) return null;
    const numeric =
      typed !== undefined ? /^[-+]?[\d,.]+%?$/.test(typed.trim()) : typeof cell?.v === "number";
    const align =
      fmt?.align ?? (numeric ? "right" : typeof cell?.v === "boolean" ? "center" : undefined);
    return (
      <div
        key={key}
        className={cx(
          cls,
          isError(cell) && typed === undefined && "err",
          typed !== undefined && "typed",
          fmt?.fill && "filled",
        )}
        style={{
          ...style,
          fontWeight: fmt?.b ? 650 : undefined,
          fontStyle: fmt?.i ? "italic" : undefined,
          textDecoration: fmt?.u ? "underline" : undefined,
          color: fmt?.color,
          background: fmt?.fill,
          textAlign: align,
        }}
        title={text.length > 14 ? text : undefined}
      >
        {text}
      </div>
    );
  };

  const colHead = (c: number) => {
    const on = sel.whole === "row" || (c >= box.left && c <= box.right);
    return (
      <div
        key={`h${c}`}
        className={cx("sg-head", "col", on && "on", sel.whole === "col" && on && "whole")}
        style={{ left: HEAD_W + offs[c], top: 0, width: offs[c + 1] - offs[c], height: HEAD_H }}
        onMouseDown={(e) => {
          if (e.button !== 0) return;
          e.preventDefault();
          e.stopPropagation();
          scrollerRef.current?.focus();
          pickCol(c, e.shiftKey);
        }}
      >
        {colName(c)}
        <span
          className="sg-resize"
          role="separator"
          aria-orientation="vertical"
          aria-label={`Resize column ${colName(c)}`}
          title="Drag to resize · double-click to reset"
          onMouseDown={(e) => e.stopPropagation()}
          onDoubleClick={() => onWidth(colName(c), 0)}
          onPointerDown={(e) => {
            e.stopPropagation();
            e.preventDefault();
            const start = e.clientX;
            const from = widthOf(c);
            const target = e.currentTarget;
            target.setPointerCapture(e.pointerId);
            let px = from;
            const moveTo = (ev: PointerEvent) => {
              px = Math.max(24, Math.min(800, Math.round(from + ev.clientX - start)));
              setDrag({ c, px });
            };
            const done = () => {
              target.removeEventListener("pointermove", moveTo);
              target.removeEventListener("pointerup", done);
              target.removeEventListener("pointercancel", done);
              if (px !== from) onWidth(colName(c), px);
              // The drawn width holds until the sheet comes back with it.
              setTimeout(() => setDrag(null), px !== from ? 600 : 0);
            };
            target.addEventListener("pointermove", moveTo);
            target.addEventListener("pointerup", done);
            target.addEventListener("pointercancel", done);
          }}
        />
      </div>
    );
  };

  const rowHead = (r: number) => {
    const on = r >= box.top && r <= box.bottom && sel.whole !== "col";
    return (
      <div
        key={`r${r}`}
        className={cx("sg-head", "row", (on || sel.whole === "col") && "on", sel.whole === "row" && on && "whole")}
        style={{ left: 0, top: HEAD_H + r * ROW_H, width: HEAD_W, height: ROW_H }}
        onMouseDown={(e) => {
          if (e.button !== 0) return;
          e.preventDefault();
          e.stopPropagation();
          scrollerRef.current?.focus();
          pickRow(r, e.shiftKey);
        }}
      >
        {r + 1}
      </div>
    );
  };

  // The cell under the pointer, worked out from where it is rather than from what was
  // drawn there — an empty cell is not drawn at all. Inside the frozen bands the
  // scroll does not count.
  const geometry = useRef({ offs, cols, rows, sideW, bandH });
  geometry.current = { offs, cols, rows, sideW, bandH };
  const cellAtPoint = (x: number, y: number): [number, number] | null => {
    const el = scrollerRef.current;
    if (!el) return null;
    const g = geometry.current;
    const rect = el.getBoundingClientRect();
    const xv = x - rect.left;
    const yv = y - rect.top;
    if (xv < HEAD_W || yv < HEAD_H || xv > el.clientWidth || yv > el.clientHeight) return null;
    const cx_ = xv < g.sideW ? xv - HEAD_W : xv - HEAD_W + el.scrollLeft;
    const cy = yv < g.bandH ? yv - HEAD_H : yv - HEAD_H + el.scrollTop;
    const r = Math.floor(cy / ROW_H);
    let c = 0;
    while (c < g.cols - 1 && g.offs[c + 1] <= cx_) c++;
    if (r < 0 || r >= g.rows) return null;
    return [r, c];
  };

  // A drag to select follows the pointer past the cell it started in.
  const selRef = useRef(sel);
  selRef.current = sel;
  const startDrag = () => {
    const move = (ev: MouseEvent) => {
      const at = cellAtPoint(ev.clientX, ev.clientY);
      const now = selRef.current;
      if (at && (at[0] !== now.focus[0] || at[1] !== now.focus[1]))
        onSelect({ ...now, focus: at, whole: null });
    };
    const up = () => {
      window.removeEventListener("mousemove", move);
      window.removeEventListener("mouseup", up);
    };
    window.addEventListener("mousemove", move);
    window.addEventListener("mouseup", up);
  };

  const draw = (r: number, c: number) => cellAt(r, c);

  return (
    <div
      ref={scrollerRef}
      className="sg-scroll"
      tabIndex={0}
      role="grid"
      aria-label={`Sheet ${tab.name}`}
      aria-rowcount={rows}
      aria-colcount={cols}
      onKeyDown={onKeyDown}
      onMouseDown={(e) => {
        if (e.button !== 0) return;
        const at = cellAtPoint(e.clientX, e.clientY);
        if (!at) return;
        if (editing?.where === "cell" && at[0] === sel.anchor[0] && at[1] === sel.anchor[1]) return;
        e.preventDefault();
        e.currentTarget.focus();
        pick(at[0], at[1], e.shiftKey);
        startDrag();
      }}
      onDoubleClick={(e) => {
        if (cellAtPoint(e.clientX, e.clientY)) onStartEdit(null);
      }}
    >
      <div className="sg-sizer" style={{ width: totalW, height: totalH }}>
        {/* Along the top: the column letters and the frozen rows. */}
        <div className="sg-band top" style={{ width: totalW, height: bandH }}>
          {/* The corner sticks both ways: the frozen rows' frozen columns. */}
          <div className="sg-corner" style={{ width: sideW, height: bandH }}>
            <div className="sg-head corner" style={{ left: 0, top: 0, width: HEAD_W, height: HEAD_H }} />
            {frozenCols.map(colHead)}
            {frozenRows.map(rowHead)}
            {frozenRows.flatMap((r) => frozenCols.map((c) => draw(r, c)))}
          </div>
          {bodyCols.map(colHead)}
          {frozenRows.flatMap((r) => bodyCols.map((c) => draw(r, c)))}
        </div>
        {/* Down the side: the row numbers and the frozen columns. */}
        <div className="sg-band side" style={{ width: sideW, height: totalH, marginTop: -bandH }}>
          {bodyRows.map(rowHead)}
          {bodyRows.flatMap((r) => frozenCols.map((c) => draw(r, c)))}
        </div>
        {bodyRows.flatMap((r) => bodyCols.map((c) => draw(r, c)))}
        {(fr > 0 || fc > 0) && (
          <>
            {fr > 0 && <div className="sg-freeze-line h" style={{ top: bandH - 1, width: totalW }} />}
            {fc > 0 && <div className="sg-freeze-line v" style={{ left: sideW - 1, height: totalH }} />}
          </>
        )}
      </div>
    </div>
  );
}
