"use client";

import {
  AlignCenterIcon,
  AlignLeftIcon,
  AlignRightIcon,
  ArrowDownTrayIcon,
  ArrowLeftIcon,
  ArrowUpTrayIcon,
  ArrowsPointingInIcon,
  ArrowsPointingOutIcon,
  BarsArrowDownIcon,
  BarsArrowUpIcon,
  BoldIcon,
  CalculatorIcon,
  ItalicIcon,
  PaintBucketIcon,
  PencilIcon,
  PlusIcon,
  SnowflakeIcon,
  TableCellsIcon,
  TextColorIcon,
  TrashIcon,
  XMarkIcon,
} from "@/components/icons";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { ErrorNotice } from "@/components/ui";
import type { Bot, Project } from "@/lib/api/bots";
import {
  type CellFormat,
  type FormatPatch,
  type SheetBrief,
  type SheetFull,
  type SheetOp,
  createSheet,
  deleteSheet,
  editSheet,
  exportSheetUrl,
  getSheet,
  importSheet,
  listSheets,
  renameSheet,
  sheetVersion,
} from "@/lib/api/sheets";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { cx } from "@/lib/cx";
import {
  type Box,
  MAX_COLS,
  MAX_ROWS,
  type Selection,
  boxOf,
  cellName,
  colName,
  copyOf,
  parseCell,
  parseTSV,
  rangeName,
  rawOf,
  toTSV,
} from "../lib/sheet";
import { timeAgo } from "../lib/text";
import { Menu } from "./Menu";
import { type Editing, SheetGrid } from "./SheetGrid";

/**
 * Sheets: the team's own spreadsheets, so nobody needs an Excel licence to keep a
 * budget with their agents. A sheet lives in one space — a project, shared by its
 * people and agents, or the person's main space, where their main agents work — and
 * the pane opens on the selected agent's. The switcher browses any other.
 *
 * The grid edits by sending small operations (a cell set, a range formatted, a row
 * inserted) and draws the sheet the runtime sends back, worked out again: the server
 * is the one that knows what a formula comes to. While a sheet is open the pane asks
 * every few seconds whether anyone — an agent, usually — has changed it since.
 */

const POLL_MS = 3000;

/** The space a sheet list is of: a project's id, or null for the person's main space. */
type Space = string | null;

/** An agent's own space: main for a main agent, its project for a project agent;
 * a personal agent has none (`undefined`). */
function spaceOf(bot: Bot): Space | undefined {
  if (bot.kind === "main" || bot.level === "main") return null;
  return bot.project_id ?? undefined;
}

function ago(iso: string): string {
  const t = timeAgo(iso);
  return t === "now" ? "just now" : `${t} ago`;
}

export function SheetsPane({
  bot,
  projects,
  openSheet,
  onOpened,
  onCalculator,
}: {
  bot: Bot;
  projects: Project[] | null;
  /** A sheet to open, from an activity line in the conversation. */
  openSheet: { id: string; projectId?: string | null } | null;
  onOpened: () => void;
  onCalculator?: () => void;
}) {
  const [space, setSpace] = useState<Space | undefined>(() => spaceOf(bot));
  const [openId, setOpenId] = useState<string | null>(null);

  useEffect(() => {
    if (!openSheet) return;
    if (openSheet.projectId !== undefined) setSpace(openSheet.projectId);
    setOpenId(openSheet.id);
    onOpened();
  }, [openSheet, onOpened]);

  if (openId) {
    return (
      <SheetEditor
        key={openId}
        sheetId={openId}
        onClose={() => setOpenId(null)}
        onCalculator={onCalculator}
      />
    );
  }
  return (
    <SheetList
      bot={bot}
      projects={projects}
      space={space}
      onSpace={setSpace}
      onOpen={setOpenId}
    />
  );
}

// --- the list -------------------------------------------------------------------------

function SheetList({
  bot,
  projects,
  space,
  onSpace,
  onOpen,
}: {
  bot: Bot;
  projects: Project[] | null;
  space: Space | undefined;
  onSpace: (space: Space) => void;
  onOpen: (id: string) => void;
}) {
  const fetcher = useCallback(
    (signal: AbortSignal) => listSheets(space ?? null, signal),
    [space],
  );
  const list = useResource(fetcher, { intervalMs: 5000, enabled: space !== undefined });
  const [adding, setAdding] = useState(false);
  const [name, setName] = useState("");
  const [renaming, setRenaming] = useState<{ id: string; name: string } | null>(null);
  const picker = useRef<HTMLInputElement>(null);

  const create = useAction(() => createSheet(name.trim(), space ?? null), {
    onDone: (sheet) => {
      setAdding(false);
      setName("");
      onOpen(sheet.id);
    },
  });
  const upload = useAction((file: File) => importSheet(file, space ?? null), {
    onDone: (sheet) => onOpen(sheet.id),
  });
  const rename = useAction((id: string, to: string) => renameSheet(id, to), {
    onDone: () => {
      setRenaming(null);
      list.refresh();
    },
  });
  const remove = useAction((id: string) => deleteSheet(id), { onDone: list.refresh });

  const sheets: SheetBrief[] = space === undefined ? [] : (list.data?.sheets ?? []);
  const label =
    space === undefined
      ? null
      : space === null
        ? "your main space"
        : (projects?.find((p) => p.id === space)?.name ?? list.data?.space.label ?? "this project");
  const error = create.error ?? upload.error ?? rename.error ?? remove.error;

  return (
    <div className="sheets-list">
      <section className="dsec">
        <h3>
          Sheets {space !== undefined && <span className="count">{sheets.length}</span>}
        </h3>
        <div className="sheets-space">
          <label htmlFor="sheets-space">Space</label>
          <select
            id="sheets-space"
            className="urlbox"
            value={space === undefined ? "" : (space ?? "main")}
            onChange={(e) => onSpace(e.target.value === "main" ? null : e.target.value)}
          >
            {space === undefined && <option value="">Choose a space…</option>}
            <option value="main">Main — your main agents</option>
            {(projects ?? []).map((p) => (
              <option key={p.id} value={p.id}>
                {p.name}
              </option>
            ))}
          </select>
        </div>

        {space === undefined ? (
          <p className="screen-help">
            {bot.name} is a personal agent, so it has no sheets of its own. Sheets live in a
            project — shared by its people and agents — or in your main space, where your main
            agents work. Choose one above to browse it.
          </p>
        ) : (
          <>
            <p className="screen-help" style={{ marginTop: 6 }}>
              Spreadsheets in {label}. You and the agents there read and edit the same sheets;
              formulas work as in Excel, and any sheet downloads as .xlsx.
            </p>
            <div className="files-bar" style={{ marginTop: 10 }}>
              <button type="button" className="pbtn" onClick={() => setAdding((a) => !a)}>
                {adding ? (
                  "Close"
                ) : (
                  <>
                    <PlusIcon /> New sheet
                  </>
                )}
              </button>
              <input
                ref={picker}
                type="file"
                accept=".xlsx,.xlsm,.csv,.tsv"
                hidden
                onChange={(e) => {
                  const file = e.target.files?.[0];
                  e.target.value = "";
                  if (file) void upload.run(file);
                }}
              />
              <button
                type="button"
                className="pbtn"
                disabled={upload.pending}
                onClick={() => picker.current?.click()}
                title="Bring in an Excel workbook (.xlsx) or a .csv file"
              >
                <ArrowUpTrayIcon /> {upload.pending ? "Importing…" : "Import"}
              </button>
            </div>
            {adding && (
              <form
                className="sheets-new"
                onSubmit={(e) => {
                  e.preventDefault();
                  if (name.trim()) void create.run();
                }}
              >
                <input
                  className="urlbox"
                  value={name}
                  placeholder="Budget 2027"
                  aria-label="New sheet's name"
                  maxLength={80}
                  autoFocus
                  onChange={(e) => setName(e.target.value)}
                />
                <button
                  type="submit"
                  className="pbtn primary"
                  disabled={!name.trim() || create.pending}
                >
                  Create
                </button>
              </form>
            )}
            {error && <ErrorNotice>{error}</ErrorNotice>}
            {list.error && !list.data && <ErrorNotice>{list.error}</ErrorNotice>}

            {sheets.length > 0 ? (
              <ul className="ftree sheets-rows">
                {sheets.map((s) =>
                  renaming?.id === s.id ? (
                    <li key={s.id}>
                      <form
                        className="sheets-new"
                        onSubmit={(e) => {
                          e.preventDefault();
                          if (renaming.name.trim()) void rename.run(s.id, renaming.name.trim());
                        }}
                      >
                        <input
                          className="urlbox"
                          value={renaming.name}
                          aria-label={`New name for ${s.name}`}
                          maxLength={80}
                          autoFocus
                          onChange={(e) => setRenaming({ id: s.id, name: e.target.value })}
                          onKeyDown={(e) => e.key === "Escape" && setRenaming(null)}
                        />
                        <button type="submit" className="pbtn primary" disabled={rename.pending}>
                          Save
                        </button>
                        <button type="button" className="pbtn" onClick={() => setRenaming(null)}>
                          Cancel
                        </button>
                      </form>
                    </li>
                  ) : (
                    <li key={s.id} className="sheets-row">
                      <button
                        type="button"
                        className="frow match"
                        onClick={() => onOpen(s.id)}
                        title={`Open ${s.name}`}
                      >
                        <span className="fname">
                          <TableCellsIcon /> {s.name}
                        </span>
                        <span className="snippet">
                          {s.tabs.join(" · ")} — {s.updated_by || s.created_by} ·{" "}
                          {ago(s.updated_at)}
                        </span>
                      </button>
                      <button
                        type="button"
                        className="ibtn"
                        aria-label={`Rename ${s.name}`}
                        title="Rename"
                        onClick={() => setRenaming({ id: s.id, name: s.name })}
                      >
                        <PencilIcon />
                      </button>
                      <button
                        type="button"
                        className="ibtn"
                        aria-label={`Delete ${s.name}`}
                        title="Delete"
                        disabled={remove.pending}
                        onClick={() => {
                          if (window.confirm(`Delete the sheet “${s.name}”? This cannot be undone.`))
                            void remove.run(s.id);
                        }}
                      >
                        <TrashIcon />
                      </button>
                    </li>
                  ),
                )}
              </ul>
            ) : (
              list.data && (
                <p className="screen-help">
                  No sheets here yet. Start one, import an Excel or CSV file, or ask an agent to
                  “put this in a sheet”.
                </p>
              )
            )}
          </>
        )}
      </section>
    </div>
  );
}

// --- one sheet ------------------------------------------------------------------------

const FILLS = ["#fff2cc", "#fce5cd", "#f4cccc", "#ead1dc", "#d9d2e9", "#cfe2f3", "#d9ead3", "#e6e6e6"];
const INKS = ["#c0392b", "#e37400", "#1e8e3e", "#1a73e8", "#8e24aa", "#5f6368"];

const NUMBER_CHOICES: { value: string; label: string; patch: FormatPatch }[] = [
  { value: "general", label: "General", patch: { num: null, dp: null, cur: null } },
  { value: "number", label: "Number", patch: { num: "number" } },
  { value: "currency:₹", label: "Currency ₹", patch: { num: "currency", cur: "₹" } },
  { value: "currency:$", label: "Currency $", patch: { num: "currency", cur: "$" } },
  { value: "currency:€", label: "Currency €", patch: { num: "currency", cur: "€" } },
  { value: "currency:£", label: "Currency £", patch: { num: "currency", cur: "£" } },
  { value: "percent", label: "Percent", patch: { num: "percent" } },
  { value: "date", label: "Date", patch: { num: "date" } },
];

function numberChoice(fmt: CellFormat | undefined): string {
  const num = fmt?.num ?? "general";
  if (num === "currency") return `currency:${fmt?.cur ?? "₹"}`;
  return NUMBER_CHOICES.some((c) => c.value === num) ? num : "general";
}

function SheetEditor({
  sheetId,
  onClose,
  onCalculator,
}: {
  sheetId: string;
  onClose: () => void;
  onCalculator?: () => void;
}) {
  const [sheet, setSheet] = useState<SheetFull | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [note, setNote] = useState<string | null>(null);
  const [tabIndex, setTabIndex] = useState(0);
  const [sel, setSel] = useState<Selection>({ anchor: [0, 0], focus: [0, 0], whole: null });
  const [editing, setEditing] = useState<Editing | null>(null);
  const [pending, setPending] = useState<Record<string, string>>({});
  const [full, setFull] = useState(false);
  const [renamingTab, setRenamingTab] = useState<{ index: number; name: string } | null>(null);
  const scroller = useRef<HTMLDivElement | null>(null);

  // The sheet as last answered, for the poll and the edit queue (which outlive a render).
  const latest = useRef<SheetFull | null>(null);
  latest.current = sheet;
  // Edits go one at a time, in order, each on the sheet the last one left.
  const queue = useRef<Promise<void>>(Promise.resolve());
  const inFlight = useRef(0);
  // A tab just added: switch to it once the sheet comes back with it.
  const goToTab = useRef<string | null>(null);

  const load = useCallback(
    async (signal?: AbortSignal) => {
      try {
        const next = await getSheet(sheetId, signal);
        setSheet(next);
        setLoadError(null);
        return next;
      } catch (cause) {
        if ((cause as Error).name !== "AbortError") setLoadError((cause as Error).message);
        return null;
      }
    },
    [sheetId],
  );

  useEffect(() => {
    const controller = new AbortController();
    void load(controller.signal);
    return () => controller.abort();
  }, [load]);

  // Someone else's change — an agent writing a total, a teammate fixing a figure —
  // brings the sheet up to date, with a quiet word about who.
  useEffect(() => {
    const controller = new AbortController();
    const timer = setInterval(async () => {
      const now = latest.current;
      if (!now || document.hidden || inFlight.current > 0) return;
      try {
        const v = await sheetVersion(sheetId, controller.signal);
        if (v.version > (latest.current?.version ?? 0) && inFlight.current === 0) {
          const next = await getSheet(sheetId, controller.signal);
          if (inFlight.current === 0) {
            setSheet(next);
            setNote(`Updated by ${v.updated_by || "someone"}`);
          }
        }
      } catch {
        /* a missed poll is caught up by the next */
      }
    }, POLL_MS);
    return () => {
      clearInterval(timer);
      controller.abort();
    };
  }, [sheetId]);

  useEffect(() => {
    if (!note) return;
    const t = setTimeout(() => setNote(null), 8000);
    return () => clearTimeout(t);
  }, [note]);

  const tabs = sheet?.tabs ?? [];
  const index = Math.min(tabIndex, Math.max(tabs.length - 1, 0));
  const tab = tabs[index] ?? null;
  const tabName = tab?.name;

  useEffect(() => {
    if (!sheet || !goToTab.current) return;
    const at = sheet.tabs.findIndex((t) => t.name === goToTab.current);
    if (at >= 0) setTabIndex(at);
    goToTab.current = null;
  }, [sheet]);

  /** Send edits; what comes back is the sheet. `typed` shows those cells' new text
   * until then. */
  const run = useCallback(
    (ops: SheetOp[], typed?: Record<string, string>) => {
      if (typed) setPending((p) => ({ ...p, ...typed }));
      setError(null);
      inFlight.current += 1;
      queue.current = queue.current.then(async () => {
        try {
          const next = await editSheet(sheetId, ops);
          setSheet(next);
        } catch (cause) {
          setError((cause as Error).message);
        } finally {
          inFlight.current -= 1;
          if (typed)
            setPending((p) => {
              const rest = { ...p };
              for (const key of Object.keys(typed)) delete rest[key];
              return rest;
            });
        }
      });
    },
    [sheetId],
  );

  const focusGrid = () => requestAnimationFrame(() => scroller.current?.focus());

  // --- the selection, as the edits need it ----------------------------------------
  const box = boxOf(sel);
  /** The selection as a range to change: a whole row or column is the filled part. */
  const target: Box = useMemo(() => {
    if (!tab) return box;
    if (sel.whole === "col")
      return { ...box, top: 0, bottom: Math.max(tab.rows - 1, 0) };
    if (sel.whole === "row")
      return { ...box, left: 0, right: Math.max(tab.cols - 1, 0) };
    return box;
  }, [box, sel.whole, tab]);
  const activeKey = cellName(sel.anchor[0], sel.anchor[1]);
  const activeFmt = tab?.formats[activeKey];
  const activeRaw = tab ? rawOf(tab.cells[activeKey], activeFmt) : "";

  const commit = (move: [number, number] = [0, 0]) => {
    if (editing && tab) {
      const before = rawOf(tab.cells[activeKey], activeFmt);
      if (editing.text !== before) {
        run([{ op: "set", tab: tab.name, cells: { [activeKey]: editing.text } }], {
          [activeKey]: editing.text,
        });
      }
    }
    setEditing(null);
    if (move[0] || move[1]) {
      const r = Math.max(0, Math.min(MAX_ROWS - 1, sel.anchor[0] + move[0]));
      const c = Math.max(0, Math.min(MAX_COLS - 1, sel.anchor[1] + move[1]));
      setSel({ anchor: [r, c], focus: [r, c], whole: null });
    }
    focusGrid();
  };

  const select = (next: Selection) => {
    if (editing) commit();
    setSel(next);
  };

  const format = (patch: FormatPatch) => {
    if (!tab) return;
    if (editing) commit();
    run([{ op: "format", tab: tab.name, range: rangeName(target), format: patch }]);
    focusGrid();
  };

  const toggle = (key: "b" | "i" | "u") => format({ [key]: activeFmt?.[key] ? null : true });

  const clear = () => {
    if (!tab) return;
    run([{ op: "clear", tab: tab.name, range: rangeName(target) }]);
  };

  // --- the clipboard: tab-separated, as Excel and Google Sheets use it -------------
  const copyText = () => {
    if (!tab) return "";
    const out: string[][] = [];
    for (let r = target.top; r <= target.bottom; r++) {
      const row: string[] = [];
      for (let c = target.left; c <= target.right; c++) {
        const key = cellName(r, c);
        row.push(copyOf(tab.cells[key], tab.formats[key]));
      }
      out.push(row);
    }
    return toTSV(out);
  };

  const paste = (text: string) => {
    if (!tab) return;
    let rows = parseTSV(text);
    if (rows.length === 0) return;
    const [top, left] = [box.top, box.left];
    // One value over a range fills the range.
    if (rows.length === 1 && rows[0].length === 1 && !sel.whole) {
      const h = box.bottom - box.top + 1;
      const w = box.right - box.left + 1;
      if (h * w > 1 && h * w <= 5000) rows = Array.from({ length: h }, () => Array(w).fill(rows[0][0]));
    }
    const width = Math.max(...rows.map((r) => r.length));
    if (top + rows.length > MAX_ROWS || left + width > MAX_COLS) {
      setError("That paste runs off the edge of the sheet.");
      return;
    }
    run([{ op: "rows", tab: tab.name, at: cellName(top, left), rows }]);
    setSel({
      anchor: [top, left],
      focus: [top + rows.length - 1, left + width - 1],
      whole: null,
    });
  };

  // Copy, cut and paste reach the page, not the grid (a grid is not a text field), so
  // they are caught there while the grid has the focus.
  const clip = useRef({ copyText, paste, clear, editing });
  clip.current = { copyText, paste, clear, editing };
  useEffect(() => {
    const ours = () => document.activeElement === scroller.current && !clip.current.editing;
    const onCopy = (e: ClipboardEvent) => {
      if (!ours()) return;
      e.preventDefault();
      e.clipboardData?.setData("text/plain", clip.current.copyText());
    };
    const onCut = (e: ClipboardEvent) => {
      if (!ours()) return;
      onCopy(e);
      clip.current.clear();
    };
    const onPaste = (e: ClipboardEvent) => {
      if (!ours()) return;
      e.preventDefault();
      clip.current.paste(e.clipboardData?.getData("text/plain") ?? "");
    };
    document.addEventListener("copy", onCopy);
    document.addEventListener("cut", onCut);
    document.addEventListener("paste", onPaste);
    return () => {
      document.removeEventListener("copy", onCopy);
      document.removeEventListener("cut", onCut);
      document.removeEventListener("paste", onPaste);
    };
  }, []);

  // Esc leaves full screen (an edit in progress takes its Esc first).
  useEffect(() => {
    if (!full) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape" && !clip.current.editing) setFull(false);
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [full]);

  // --- rows, columns, sorting ------------------------------------------------------
  const rowsPicked = sel.whole === "col" ? 1 : Math.min(box.bottom - box.top + 1, 500);
  const colsPicked = sel.whole === "row" ? 1 : Math.min(box.right - box.left + 1, 50);
  const structure = (op: SheetOp) => {
    if (editing) commit();
    run([op]);
  };
  const sort = (desc: boolean) => {
    if (!tab) return;
    if (tab.rows === 0) return;
    const col = sel.anchor[1];
    if (col >= tab.cols) {
      setError(`Column ${colName(col)} is outside the filled area (A–${colName(tab.cols - 1)}).`);
      return;
    }
    // A frozen first row is a header; so is a text heading over a column of numbers.
    let start = tab.freeze[0];
    if (start === 0) {
      const head = tab.cells[cellName(0, col)]?.v;
      const next = tab.cells[cellName(1, col)]?.v;
      if (typeof head === "string" && next !== undefined && typeof next !== "string") start = 1;
    }
    if (start >= tab.rows) return;
    structure({
      op: "sort",
      tab: tab.name,
      range: `A${start + 1}:${colName(tab.cols - 1)}${tab.rows}`,
      by: colName(col),
      desc,
    });
  };

  const download = (format: "xlsx" | "csv") => {
    const a = document.createElement("a");
    a.href = exportSheetUrl(sheetId, format, tabName);
    a.download = "";
    document.body.appendChild(a);
    a.click();
    a.remove();
  };

  const addTab = () => {
    if (!sheet) return;
    const names = new Set(sheet.tabs.map((t) => t.name.toLowerCase()));
    let n = sheet.tabs.length + 1;
    while (names.has(`sheet${n}`)) n++;
    goToTab.current = `Sheet${n}`;
    structure({ op: "add_tab", name: `Sheet${n}` });
  };

  const dp = activeFmt?.dp ?? defaultPlaces(activeFmt, tab?.cells[activeKey]?.v);

  if (!sheet || !tab) {
    return (
      <div className="sheets-list">
        <div className="files-bar">
          <button type="button" className="pbtn" onClick={onClose}>
            <ArrowLeftIcon /> Sheets
          </button>
        </div>
        {loadError ? <ErrorNotice>{loadError}</ErrorNotice> : <p className="screen-help">Opening…</p>}
      </div>
    );
  }

  const body = (
    <div className={cx("sheet", full && "full")}>
      <div className="sheet-head">
        {!full && (
          <button type="button" className="ibtn" onClick={onClose} aria-label="Back to sheets" title="Back to sheets">
            <ArrowLeftIcon />
          </button>
        )}
        <div className="sheet-title">
          <strong title={sheet.name}>{sheet.name}</strong>
          <span className={cx("sheet-note", note && "fresh")} role="status">
            {note ?? `${sheet.updated_by || sheet.created_by} · ${ago(sheet.updated_at)}`}
          </span>
        </div>
        <span style={{ flex: 1 }} />
        {onCalculator && (
          <button type="button" className="ibtn" onClick={onCalculator} aria-label="Calculator" title="Calculator">
            <CalculatorIcon />
          </button>
        )}
        <Menu
          className="ibtn"
          label="Download"
          icon={<ArrowDownTrayIcon />}
          items={[
            { label: "Excel workbook (.xlsx)", onSelect: () => download("xlsx") },
            { label: `This tab as .csv (${tab.name})`, onSelect: () => download("csv") },
          ]}
        />
        <button
          type="button"
          className="ibtn"
          onClick={() => setFull((f) => !f)}
          aria-label={full ? "Leave full screen" : "Full screen"}
          title={full ? "Leave full screen (Esc)" : "Full screen"}
        >
          {full ? <ArrowsPointingInIcon /> : <ArrowsPointingOutIcon />}
        </button>
        {full && (
          <button type="button" className="ibtn" onClick={() => setFull(false)} aria-label="Close full screen">
            <XMarkIcon />
          </button>
        )}
      </div>

      <div className="sheet-tools" role="toolbar" aria-label="Format">
        <button type="button" className={cx("sg-tool", activeFmt?.b && "on")} aria-pressed={!!activeFmt?.b} aria-label="Bold" title="Bold (⌘B)" onClick={() => toggle("b")}>
          <BoldIcon />
        </button>
        <button type="button" className={cx("sg-tool", activeFmt?.i && "on")} aria-pressed={!!activeFmt?.i} aria-label="Italic" title="Italic (⌘I)" onClick={() => toggle("i")}>
          <ItalicIcon />
        </button>
        <span className="sg-sep" />
        {(["left", "center", "right"] as const).map((a) => {
          const Icon = a === "left" ? AlignLeftIcon : a === "center" ? AlignCenterIcon : AlignRightIcon;
          return (
            <button
              key={a}
              type="button"
              className={cx("sg-tool", activeFmt?.align === a && "on")}
              aria-pressed={activeFmt?.align === a}
              aria-label={`Align ${a}`}
              title={`Align ${a}`}
              onClick={() => format({ align: activeFmt?.align === a ? null : a })}
            >
              <Icon />
            </button>
          );
        })}
        <span className="sg-sep" />
        <select
          className="sg-select"
          aria-label="Number format"
          value={numberChoice(activeFmt)}
          onChange={(e) => {
            const choice = NUMBER_CHOICES.find((c) => c.value === e.target.value);
            if (choice) format(choice.patch);
          }}
        >
          {NUMBER_CHOICES.map((c) => (
            <option key={c.value} value={c.value}>
              {c.label}
            </option>
          ))}
        </select>
        <button type="button" className="sg-tool text" aria-label="Fewer decimals" title="Fewer decimals" disabled={dp <= 0} onClick={() => format({ dp: Math.max(0, dp - 1) })}>
          .0←
        </button>
        <button type="button" className="sg-tool text" aria-label="More decimals" title="More decimals" disabled={dp >= 10} onClick={() => format({ dp: Math.min(10, dp + 1) })}>
          .00→
        </button>
        <span className="sg-sep" />
        <Swatches label="Fill colour" icon={<PaintBucketIcon />} colors={FILLS} current={activeFmt?.fill} onPick={(fill) => format({ fill })} />
        <Swatches label="Text colour" icon={<TextColorIcon />} colors={INKS} current={activeFmt?.color} onPick={(color) => format({ color })} />
        <span className="sg-sep" />
        <Menu
          className="sg-tool text"
          label="Rows and columns"
          icon={<span>Rows / cols</span>}
          items={[
            { label: `Insert ${rowsPicked} row${rowsPicked === 1 ? "" : "s"} above`, onSelect: () => structure({ op: "insert_rows", tab: tab.name, at: box.top + 1, count: rowsPicked }) },
            { label: `Insert ${rowsPicked} row${rowsPicked === 1 ? "" : "s"} below`, onSelect: () => structure({ op: "insert_rows", tab: tab.name, at: box.bottom + 2, count: rowsPicked }) },
            { label: `Delete row${rowsPicked === 1 ? "" : "s"} ${box.top + 1}${rowsPicked > 1 ? `–${box.top + rowsPicked}` : ""}`, danger: true, onSelect: () => structure({ op: "delete_rows", tab: tab.name, at: box.top + 1, count: rowsPicked }) },
            { label: `Insert ${colsPicked} column${colsPicked === 1 ? "" : "s"} left`, onSelect: () => structure({ op: "insert_cols", tab: tab.name, at: colName(box.left), count: colsPicked }) },
            { label: `Insert ${colsPicked} column${colsPicked === 1 ? "" : "s"} right`, onSelect: () => structure({ op: "insert_cols", tab: tab.name, at: colName(box.right + 1), count: colsPicked }) },
            { label: `Delete column${colsPicked === 1 ? "" : "s"} ${colName(box.left)}${colsPicked > 1 ? `–${colName(box.left + colsPicked - 1)}` : ""}`, danger: true, onSelect: () => structure({ op: "delete_cols", tab: tab.name, at: colName(box.left), count: colsPicked }) },
            { label: "Clear formatting", onSelect: () => structure({ op: "format", tab: tab.name, range: rangeName(target), format: { num: null, dp: null, cur: null, b: null, i: null, u: null, align: null, color: null, fill: null } }) },
          ]}
        />
        <button type="button" className="sg-tool" aria-label={`Sort A to Z by column ${colName(sel.anchor[1])}`} title={`Sort A→Z by column ${colName(sel.anchor[1])}`} onClick={() => sort(false)}>
          <BarsArrowUpIcon />
        </button>
        <button type="button" className="sg-tool" aria-label={`Sort Z to A by column ${colName(sel.anchor[1])}`} title={`Sort Z→A by column ${colName(sel.anchor[1])}`} onClick={() => sort(true)}>
          <BarsArrowDownIcon />
        </button>
        <button
          type="button"
          className={cx("sg-tool", tab.freeze[0] > 0 && "on")}
          aria-pressed={tab.freeze[0] > 0}
          aria-label="Freeze the first row"
          title={tab.freeze[0] > 0 ? "Unfreeze the top rows" : "Freeze the first row"}
          onClick={() => structure({ op: "freeze", tab: tab.name, rows: tab.freeze[0] > 0 ? 0 : 1, cols: tab.freeze[1] })}
        >
          <SnowflakeIcon />
        </button>
      </div>

      <div className="sheet-bar">
        <NameBox
          value={rangeName(box)}
          onGo={(name) => {
            const [from, to] = name.split(":");
            const a = parseCell(from ?? "");
            const b = to ? parseCell(to) : a;
            if (!a || !b || a[0] >= MAX_ROWS || a[1] >= MAX_COLS || b[0] >= MAX_ROWS || b[1] >= MAX_COLS) return false;
            select({ anchor: a, focus: b, whole: null });
            focusGrid();
            return true;
          }}
        />
        <span className="sheet-fx" aria-hidden>
          fx
        </span>
        <input
          className="sheet-formula"
          aria-label={`Contents of ${activeKey}`}
          value={editing ? editing.text : activeRaw}
          spellCheck={false}
          onFocus={() => {
            if (!editing) setEditing({ text: activeRaw, typed: false, where: "bar" });
            else if (editing.where !== "bar") setEditing({ ...editing, where: "bar" });
          }}
          onChange={(e) =>
            setEditing((ed) => ({ text: e.target.value, typed: false, where: "bar", ...(ed ? { typed: ed.typed } : {}) }))
          }
          onKeyDown={(e) => {
            if (e.key === "Enter") {
              e.preventDefault();
              commit([e.shiftKey ? -1 : 1, 0]);
            } else if (e.key === "Tab") {
              e.preventDefault();
              commit([0, e.shiftKey ? -1 : 1]);
            } else if (e.key === "Escape") {
              e.preventDefault();
              e.stopPropagation();
              setEditing(null);
              focusGrid();
            }
          }}
        />
      </div>

      {error && (
        <div className="sheet-error">
          <ErrorNotice>
            {error}{" "}
            <button type="button" className="linklike" onClick={() => setError(null)}>
              Dismiss
            </button>
          </ErrorNotice>
        </div>
      )}

      <SheetGrid
        key={tab.name}
        tab={tab}
        pending={pending}
        sel={sel}
        editing={editing}
        scrollerRef={scroller}
        onSelect={select}
        onEditText={(text) => setEditing((ed) => (ed ? { ...ed, text } : ed))}
        onStartEdit={(text) =>
          setEditing(
            text === null
              ? { text: activeRaw, typed: false, where: "cell" }
              : { text, typed: true, where: "cell" },
          )
        }
        onCommit={commit}
        onCancel={() => {
          setEditing(null);
          focusGrid();
        }}
        onClear={clear}
        onToggle={toggle}
        onWidth={(col, px) => run([{ op: "width", tab: tab.name, col, px }])}
      />

      <div className="sheet-tabs" role="tablist" aria-label="Tabs">
        {tabs.map((t, i) =>
          renamingTab?.index === i ? (
            <form
              key={t.name}
              className="sheet-tab editing"
              onSubmit={(e) => {
                e.preventDefault();
                const name = renamingTab.name.trim();
                if (name && name !== t.name)
                  structure({ op: "rename_tab", tab: t.name, name });
                setRenamingTab(null);
              }}
            >
              <input
                value={renamingTab.name}
                aria-label={`New name for tab ${t.name}`}
                maxLength={31}
                autoFocus
                onChange={(e) => setRenamingTab({ index: i, name: e.target.value })}
                onBlur={(e) => e.currentTarget.form?.requestSubmit()}
                onKeyDown={(e) => {
                  if (e.key === "Escape") {
                    e.stopPropagation();
                    setRenamingTab(null);
                  }
                }}
              />
            </form>
          ) : (
            <span key={t.name} className={cx("sheet-tab", i === index && "on")}>
              <button
                type="button"
                role="tab"
                aria-selected={i === index}
                title="Double-click to rename"
                onClick={() => {
                  if (editing) commit();
                  setTabIndex(i);
                  setSel({ anchor: [0, 0], focus: [0, 0], whole: null });
                }}
                onDoubleClick={() => setRenamingTab({ index: i, name: t.name })}
              >
                {t.name}
              </button>
              {i === index && tabs.length > 1 && (
                <button
                  type="button"
                  className="sheet-tab-x"
                  aria-label={`Delete tab ${t.name}`}
                  title="Delete this tab"
                  onClick={() => {
                    if (window.confirm(`Delete the tab “${t.name}” and everything on it?`)) {
                      setTabIndex(Math.max(0, i - 1));
                      structure({ op: "delete_tab", tab: t.name });
                    }
                  }}
                >
                  <XMarkIcon />
                </button>
              )}
            </span>
          ),
        )}
        <button type="button" className="ibtn sheet-tab-add" aria-label="Add a tab" title="Add a tab" onClick={addTab}>
          <PlusIcon />
        </button>
      </div>
    </div>
  );

  return full ? (
    <>
      <div className="sheets-list">
        <p className="screen-help">{sheet.name} is open full screen.</p>
      </div>
      {createPortal(
        <div className="sheet-full" role="dialog" aria-modal="true" aria-label={sheet.name}>
          {body}
        </div>,
        document.body,
      )}
    </>
  ) : (
    body
  );
}

/** How many decimals a cell shows now, for the − and + buttons to step from. */
function defaultPlaces(fmt: CellFormat | undefined, v: unknown): number {
  if (fmt?.num === "number" || fmt?.num === "currency") return 2;
  if (fmt?.num === "percent") return 0;
  if (typeof v === "number") {
    const s = String(v);
    return s.includes(".") ? Math.min(10, s.split(".")[1].length) : 0;
  }
  return 0;
}

/** The box left of the formula bar: where the selection is, and a way to jump. */
function NameBox({ value, onGo }: { value: string; onGo: (name: string) => boolean }) {
  const [draft, setDraft] = useState<string | null>(null);
  return (
    <input
      className="sheet-name"
      aria-label="Go to cell"
      title="Type a cell, like B200, and press Enter"
      value={draft ?? value}
      spellCheck={false}
      onFocus={(e) => {
        setDraft(value);
        e.currentTarget.select();
      }}
      onChange={(e) => setDraft(e.target.value)}
      onBlur={() => setDraft(null)}
      onKeyDown={(e) => {
        if (e.key === "Enter") {
          e.preventDefault();
          if (onGo((draft ?? "").trim().toUpperCase())) setDraft(null);
        } else if (e.key === "Escape") {
          e.stopPropagation();
          setDraft(null);
          e.currentTarget.blur();
        }
      }}
    />
  );
}

/** A colour button with a few colours, none, and any other. */
function Swatches({
  label,
  icon,
  colors,
  current,
  onPick,
}: {
  label: string;
  icon: React.ReactNode;
  colors: string[];
  current: string | undefined;
  onPick: (color: string | null) => void;
}) {
  const [open, setOpen] = useState(false);
  const root = useRef<HTMLSpanElement>(null);
  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) => {
      if (!root.current?.contains(e.target as Node)) setOpen(false);
    };
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.stopPropagation();
        setOpen(false);
      }
    };
    document.addEventListener("mousedown", onDown);
    document.addEventListener("keydown", onKey, true);
    return () => {
      document.removeEventListener("mousedown", onDown);
      document.removeEventListener("keydown", onKey, true);
    };
  }, [open]);
  const pick = (color: string | null) => {
    setOpen(false);
    onPick(color);
  };
  return (
    <span ref={root} className="sg-swatch-root">
      <button
        type="button"
        className="sg-tool"
        aria-label={label}
        aria-expanded={open}
        title={label}
        onClick={() => setOpen((o) => !o)}
      >
        {icon}
        <span className="sg-swatch-bar" style={{ background: current ?? "transparent" }} />
      </button>
      {open && (
        <div className="sg-swatches" role="menu" aria-label={label}>
          {colors.map((c) => (
            <button
              key={c}
              type="button"
              role="menuitem"
              className={cx("sg-swatch", current === c && "on")}
              style={{ background: c }}
              aria-label={c}
              title={c}
              onClick={() => pick(c)}
            />
          ))}
          <button type="button" role="menuitem" className="sg-swatch none" aria-label="None" title="None" onClick={() => pick(null)}>
            <XMarkIcon />
          </button>
          <label className="sg-swatch custom" title="Another colour">
            <input
              type="color"
              aria-label={`${label}: another colour`}
              defaultValue={current ?? "#ffffff"}
              onBlur={(e) => pick(e.currentTarget.value)}
              onKeyDown={(e) => e.key === "Enter" && pick(e.currentTarget.value)}
            />
          </label>
        </div>
      )}
    </span>
  );
}
