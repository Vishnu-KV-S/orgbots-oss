"use client";

import type { ReactNode } from "react";
import { cx } from "@/lib/cx";
import { ErrorNotice } from "@/components/ui";

/**
 * The one table both panels use. Columns are data, not markup, so every list reads the
 * same way: a row you can open is a button-like row, numbers sit right, and on a phone
 * the table scrolls sideways inside its card rather than pushing the page wider.
 */

export interface Column<T> {
  key: string;
  label: ReactNode;
  render: (row: T) => ReactNode;
  align?: "right";
  /** Dropped below 720px, for the columns a phone can do without. */
  wide?: boolean;
  /** CSS width, e.g. "30%". */
  width?: string;
}

export function DataTable<T>({
  rows,
  columns,
  rowKey,
  onOpen,
  empty = "Nothing here yet.",
  error,
  loading,
  selected,
}: {
  rows: T[] | null | undefined;
  columns: Column<T>[];
  rowKey: (row: T) => string;
  /** Makes each row openable: click, Enter or Space. */
  onOpen?: (row: T) => void;
  empty?: ReactNode;
  error?: string | null;
  loading?: boolean;
  selected?: string | null;
}) {
  if (error && !rows) return <ErrorNotice>{error}</ErrorNotice>;
  return (
    <div className="pn-table-wrap">
      <table className={cx("pn-table", onOpen && "openable")}>
        <thead>
          <tr>
            {columns.map((c) => (
              <th
                key={c.key}
                className={cx(c.align === "right" && "num", c.wide && "wide")}
                style={c.width ? { width: c.width } : undefined}
                scope="col"
              >
                {c.label}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {(rows ?? []).map((row) => {
            const key = rowKey(row);
            return (
              <tr
                key={key}
                className={cx(selected === key && "on")}
                tabIndex={onOpen ? 0 : undefined}
                onClick={onOpen ? () => onOpen(row) : undefined}
                onKeyDown={
                  onOpen
                    ? (e) => {
                        if (e.key === "Enter" || e.key === " ") {
                          e.preventDefault();
                          onOpen(row);
                        }
                      }
                    : undefined
                }
              >
                {columns.map((c) => (
                  <td key={c.key} className={cx(c.align === "right" && "num", c.wide && "wide")}>
                    {c.render(row)}
                  </td>
                ))}
              </tr>
            );
          })}
        </tbody>
      </table>
      {loading && !rows && <div className="pn-table-empty">Loading…</div>}
      {rows && rows.length === 0 && <div className="pn-table-empty">{empty}</div>}
      {error && rows && <div className="pn-table-empty bad">{error}</div>}
    </div>
  );
}

/** Two lines in one cell: a name and, under it, something quieter. */
export function Cell({ main, sub }: { main: ReactNode; sub?: ReactNode }) {
  return (
    <div className="pn-cell">
      <span className="pn-cell-main">{main}</span>
      {sub && <span className="pn-cell-sub">{sub}</span>}
    </div>
  );
}
