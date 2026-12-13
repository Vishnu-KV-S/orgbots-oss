import type { CellFormat, SheetCell } from "@/lib/api/sheets";

/**
 * The arithmetic of a grid: column letters, cell names, ranges, and the clipboard's
 * tab-separated text. Rows and columns are 0-based here and named the way a person
 * reads them (`B5`) only at the edges — in a cell's key and in an edit sent.
 */

export const MAX_ROWS = 10_000;
export const MAX_COLS = 200;

/** 0 → A, 25 → Z, 26 → AA. */
export function colName(c: number): string {
  let n = c + 1;
  let out = "";
  while (n > 0) {
    const rem = (n - 1) % 26;
    out = String.fromCharCode(65 + rem) + out;
    n = Math.floor((n - 1) / 26);
  }
  return out;
}

export function colIndex(letters: string): number {
  let n = 0;
  for (const ch of letters.toUpperCase()) n = n * 26 + (ch.charCodeAt(0) - 64);
  return n - 1;
}

export const cellName = (r: number, c: number) => `${colName(c)}${r + 1}`;

export function parseCell(name: string): [number, number] | null {
  const m = /^\$?([A-Za-z]{1,3})\$?(\d+)$/.exec(name.trim());
  if (!m) return null;
  return [Number(m[2]) - 1, colIndex(m[1])];
}

/** A selection: where it started (the active cell) and where it reaches to. */
export interface Selection {
  anchor: [number, number];
  focus: [number, number];
  /** Picked by its header: a whole row or column. */
  whole?: "row" | "col" | null;
}

export interface Box {
  top: number;
  left: number;
  bottom: number;
  right: number;
}

export function boxOf(sel: Selection): Box {
  const [ar, ac] = sel.anchor;
  const [fr, fc] = sel.focus;
  return {
    top: Math.min(ar, fr),
    left: Math.min(ac, fc),
    bottom: Math.max(ar, fr),
    right: Math.max(ac, fc),
  };
}

export const rangeName = (b: Box) =>
  b.top === b.bottom && b.left === b.right
    ? cellName(b.top, b.left)
    : `${cellName(b.top, b.left)}:${cellName(b.bottom, b.right)}`;

const DATE_LIKE = new Set(["date", "datetime", "time"]);

/** What was typed into a cell, for the formula bar and the edit box: the formula (or
 * `'text`) when there is one, a number as its plain digits, anything else as shown. A
 * date is shown as its date, not the day number underneath. */
export function rawOf(cell: SheetCell | undefined, fmt: CellFormat | undefined): string {
  if (!cell) return "";
  if (cell.r !== undefined) return cell.r;
  if (typeof cell.v === "number" && !DATE_LIKE.has(fmt?.num ?? "")) return String(cell.v);
  return cell.t;
}

/** What a copied cell becomes on the clipboard: a number as its digits (so it pastes
 * back as a number, here or in Excel), the rest as shown. */
export function copyOf(cell: SheetCell | undefined, fmt: CellFormat | undefined): string {
  if (!cell) return "";
  if (typeof cell.v === "number" && !DATE_LIKE.has(fmt?.num ?? "")) return String(cell.v);
  return cell.t;
}

export const isError = (cell: SheetCell | undefined) =>
  !!cell && typeof cell.v === "object" && cell.v !== null && "error" in cell.v;

/** Cells as Excel and Google Sheets put them on the clipboard: tabs between cells,
 * newlines between rows, a cell with a tab, newline or quote in double quotes. */
export function toTSV(rows: string[][]): string {
  const quote = (s: string) => (/[\t\n\r"]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s);
  return rows.map((row) => row.map(quote).join("\t")).join("\n");
}

export function parseTSV(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = "";
  let i = 0;
  let quoted = false;
  while (i < text.length) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') {
        cell += '"';
        i += 2;
        continue;
      }
      if (ch === '"') {
        quoted = false;
        i++;
        continue;
      }
      cell += ch;
      i++;
      continue;
    }
    if (ch === '"' && cell === "") {
      quoted = true;
      i++;
    } else if (ch === "\t") {
      row.push(cell);
      cell = "";
      i++;
    } else if (ch === "\r" || ch === "\n") {
      row.push(cell);
      rows.push(row);
      row = [];
      cell = "";
      i += ch === "\r" && text[i + 1] === "\n" ? 2 : 1;
    } else {
      cell += ch;
      i++;
    }
  }
  if (cell !== "" || row.length > 0) {
    row.push(cell);
    rows.push(row);
  }
  return rows;
}
