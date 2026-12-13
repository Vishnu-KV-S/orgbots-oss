import { request } from "./client";

/**
 * One function per `/v1/sheets` and `/v1/calc` endpoint — the team's own spreadsheets
 * and the calculator. Same rule as `bots.ts`: components never build a URL.
 *
 * A sheet lives in one space: a project (`project_id`), or the signed-in person's main
 * space (no `project_id`), where their main agents work. Every call that names a space
 * takes `projectId`, and `null` means main.
 */

export const SHEETS_BASE = "/rt/v1/sheets";
export const CALC_BASE = "/rt/v1/calc";

/** What a cell works out to: a number, text, a truth value, nothing, or an error. */
export type CellValue = number | string | boolean | null | { error: string };

export interface SheetCell {
  v: CellValue;
  /** What the cell shows, in its format — the thing to draw. */
  t: string;
  /** What was typed, only for a formula or a `'text` entry. */
  r?: string;
}

export type NumberFormat =
  | "general"
  | "number"
  | "percent"
  | "currency"
  | "date"
  | "datetime"
  | "time"
  | "text";

export interface CellFormat {
  num?: NumberFormat;
  /** Decimal places, 0 to 10. */
  dp?: number;
  /** The currency sign (the runtime's default is ₹). */
  cur?: string;
  b?: boolean;
  i?: boolean;
  u?: boolean;
  align?: "left" | "center" | "right";
  color?: string;
  fill?: string;
}

export interface SheetTab {
  name: string;
  cells: Record<string, SheetCell>;
  formats: Record<string, CellFormat>;
  /** Pixels, only for columns a person resized. */
  widths: Record<string, number>;
  /** Frozen rows and columns. */
  freeze: [number, number];
  /** The extent of the filled cells, as counts. */
  rows: number;
  cols: number;
}

export interface SheetBrief {
  id: string;
  name: string;
  project_id: string | null;
  tabs: string[];
  version: number;
  created_by: string;
  updated_by: string;
  created_at: string;
  updated_at: string;
}

export type SheetFull = Omit<SheetBrief, "tabs"> & { tabs: SheetTab[] };

export interface SheetSpace {
  project_id: string | null;
  /** "main", or the project's name. */
  label: string;
}

/** A format change: a key set to `null` is taken off. */
export type FormatPatch = { [K in keyof CellFormat]?: CellFormat[K] | null };

/** One edit; a list of them is applied in order, all or none. `tab` omitted is the first. */
export type SheetOp = { tab?: string } & (
  | { op: "set"; cells: Record<string, string | number | boolean> }
  | { op: "rows"; at: string; rows: (string | number | boolean)[][] }
  | { op: "format"; range: string; format: FormatPatch }
  | { op: "clear"; range: string; formats?: boolean }
  | { op: "insert_rows" | "delete_rows"; at: number; count: number }
  | { op: "insert_cols" | "delete_cols"; at: string; count: number }
  | { op: "add_tab"; name: string }
  | { op: "rename_tab"; tab: string; name: string }
  | { op: "delete_tab"; tab: string }
  | { op: "width"; col: string; px: number }
  | { op: "freeze"; rows: number; cols: number }
  | { op: "sort"; range: string; by: string; desc?: boolean }
);

const json = (method: string, body?: unknown, signal?: AbortSignal): RequestInit => ({
  method,
  headers: { "content-type": "application/json" },
  body: body === undefined ? undefined : JSON.stringify(body),
  signal,
});

/** Where the person is, so TODAY() and NOW() are their today. */
function tz(): string | undefined {
  try {
    return Intl.DateTimeFormat().resolvedOptions().timeZone || undefined;
  } catch {
    return undefined;
  }
}

const withTz = (path: string) => {
  const zone = tz();
  return zone ? `${path}?tz=${encodeURIComponent(zone)}` : path;
};

/** The sheets of a space, most recently changed first. */
export const listSheets = (projectId: string | null, signal?: AbortSignal) =>
  request<{ space: SheetSpace; sheets: SheetBrief[] }>(
    projectId ? `${SHEETS_BASE}?project_id=${encodeURIComponent(projectId)}` : SHEETS_BASE,
    { signal },
  );

export const createSheet = (name: string, projectId: string | null) =>
  request<SheetFull>(SHEETS_BASE, json("POST", { name, project_id: projectId ?? undefined }));

export const getSheet = (id: string, signal?: AbortSignal) =>
  request<SheetFull>(withTz(`${SHEETS_BASE}/${id}`), { signal });

/** What an open grid polls, to notice someone else's change. */
export const sheetVersion = (id: string, signal?: AbortSignal) =>
  request<{ version: number; updated_by: string }>(`${SHEETS_BASE}/${id}/version`, { signal });

/** Apply edits (at most 500) and get the whole sheet back, worked out again. */
export const editSheet = (id: string, ops: SheetOp[]) =>
  request<SheetFull>(withTz(`${SHEETS_BASE}/${id}/edits`), json("POST", { ops }));

export const renameSheet = (id: string, name: string) =>
  request<SheetBrief>(`${SHEETS_BASE}/${id}`, json("PATCH", { name }));

export const deleteSheet = (id: string) =>
  request<{ deleted: string }>(`${SHEETS_BASE}/${id}`, { method: "DELETE" });

/** A file's bytes as base64 — how the runtime takes an import, like every upload here. */
function base64Of(file: File): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => {
      const url = String(reader.result ?? "");
      resolve(url.slice(url.indexOf(",") + 1));
    };
    reader.onerror = () => reject(new Error(`${file.name} could not be read`));
    reader.readAsDataURL(file);
  });
}

/** An `.xlsx` or `.csv` file as a new sheet in the space, or (`sheetId`) in place of
 * that sheet's tabs. */
export const importSheet = async (file: File, projectId: string | null, sheetId?: string) =>
  request<SheetFull>(
    `${SHEETS_BASE}/import`,
    json("POST", {
      name: file.name,
      data: await base64Of(file),
      project_id: projectId ?? undefined,
      sheet_id: sheetId,
    }),
  );

/** The download link: a whole workbook, or one tab as CSV. */
export const exportSheetUrl = (id: string, format: "xlsx" | "csv", tab?: string) => {
  const params = new URLSearchParams({ format });
  if (tab && format === "csv") params.set("tab", tab);
  const zone = tz();
  if (zone) params.set("tz", zone);
  return `${SHEETS_BASE}/${id}/export?${params}`;
};

// --- the calculator -------------------------------------------------------------------

export interface CalcResult {
  expression: string;
  value: CellValue;
  /** The answer as shown. */
  text: string;
}

/** An expression in the sheets' formula language: `12*(3+4)`, `PMT(8%/12,60,-500000)`,
 * `CONVERT(5,"mi","km")`. A 422 names what could not be read. */
export const calculate = (expression: string, signal?: AbortSignal) =>
  request<CalcResult>(CALC_BASE, json("POST", { expression, tz: tz() }, signal));

/** The units CONVERT knows, by kind (length, mass, temperature, …). */
export const calcUnits = (signal?: AbortSignal) =>
  request<{ units: Record<string, string[]> }>(`${CALC_BASE}/units`, { signal });
