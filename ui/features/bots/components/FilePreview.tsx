"use client";

import { useMemo, useState } from "react";
import { cx } from "@/lib/cx";
import { extensionOf, grammarOf, labelOf } from "../lib/highlight";
import { parseDelimited } from "../lib/markdown";
import { Code, CopyAction, DownloadAction } from "./CodeBlock";
import { Markdown } from "./Markdown";

/**
 * A text file shown the way it is meant to be read: Markdown formatted, a CSV as a
 * table, a web page drawn (in a locked-down frame), code highlighted with line
 * numbers. Where a formatted view exists, the source is one click away, and Copy and
 * Download sit on the header like a code block's.
 */

type View = "preview" | "table" | "code";

const MARKDOWN = new Set(["md", "markdown", "mdx"]);
const DELIMITED: Record<string, string> = { csv: ",", tsv: "\t" };
const PAGE = new Set(["html", "htm", "svg"]);
const MAX_ROWS = 1000;

/** What the frame may do: draw the page and its inline styles and images — no
 * scripts (the sandbox), and nothing fetched from the web, so a page a bot saved
 * cannot tell anyone it was opened. */
const PAGE_POLICY =
  "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:\">";

function views(ext: string): View[] {
  if (MARKDOWN.has(ext) || PAGE.has(ext)) return ["preview", "code"];
  if (DELIMITED[ext]) return ["table", "code"];
  return ["code"];
}

const VIEW_LABEL: Record<View, string> = { preview: "Preview", table: "Table", code: "Code" };

/** Minified JSON is shown indented; JSON already laid out is left as written. */
function readable(ext: string, content: string): string {
  if (ext !== "json" || content.trimEnd().includes("\n")) return content;
  try {
    return JSON.stringify(JSON.parse(content), null, 2);
  } catch {
    return content;
  }
}

function Table({ content, sep }: { content: string; sep: string }) {
  const rows = useMemo(() => parseDelimited(content, sep), [content, sep]);
  if (rows.length === 0) return <p className="screen-help">(empty)</p>;
  const [head, ...body] = rows;
  const width = Math.max(...rows.slice(0, MAX_ROWS + 1).map((r) => r.length));
  return (
    <div className="fp-table md-table">
      <table>
        <thead>
          <tr>
            <th className="rownum" aria-hidden />
            {Array.from({ length: width }, (_, i) => (
              <th key={i}>{head[i] ?? ""}</th>
            ))}
          </tr>
        </thead>
        <tbody>
          {body.slice(0, MAX_ROWS).map((r, n) => (
            <tr key={n}>
              <td className="rownum">{n + 1}</td>
              {Array.from({ length: width }, (_, i) => (
                <td key={i}>{r[i] ?? ""}</td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
      {body.length > MAX_ROWS && (
        <p className="screen-help">
          Showing the first {MAX_ROWS.toLocaleString()} of {body.length.toLocaleString()} rows.
        </p>
      )}
    </div>
  );
}

export function FilePreview({
  name,
  content,
  compact = false,
}: {
  name: string;
  content: string;
  /** A smaller, scroll-capped preview (an earlier version in the history). */
  compact?: boolean;
}) {
  const ext = extensionOf(name);
  const options = views(ext);
  const [view, setView] = useState<View>(options[0]);
  const lang = grammarOf(ext) ? ext : undefined;
  const shown = useMemo(() => readable(ext, content), [ext, content]);
  const kind = MARKDOWN.has(ext)
    ? "Markdown"
    : DELIMITED[ext]
      ? ext.toUpperCase()
      : lang
        ? labelOf(lang)
        : ext
          ? ext.toUpperCase()
          : "Text";
  const lines = content.length ? content.split("\n").length : 0;

  return (
    <figure className={cx("fpreview", compact && "compact")}>
      <figcaption className="cb-head">
        {options.length > 1 ? (
          <span className="fp-views" role="tablist" aria-label="View">
            {options.map((v) => (
              <button
                key={v}
                type="button"
                role="tab"
                aria-selected={view === v}
                className={cx(view === v && "on")}
                onClick={() => setView(v)}
              >
                {VIEW_LABEL[v]}
              </button>
            ))}
          </span>
        ) : (
          <span className="cb-lang">{kind}</span>
        )}
        <span className="cb-meta">
          {lines.toLocaleString()} line{lines === 1 ? "" : "s"}
        </span>
        <span className="cb-actions">
          <CopyAction text={content} />
          <DownloadAction name={name} text={content} />
        </span>
      </figcaption>
      <div className="fp-body">
        {!content ? (
          <p className="screen-help fp-empty">(empty)</p>
        ) : view === "preview" && MARKDOWN.has(ext) ? (
          <Markdown text={content} className="fp-md" />
        ) : view === "preview" && PAGE.has(ext) ? (
          <iframe
            className="fp-page"
            title={name}
            sandbox=""
            referrerPolicy="no-referrer"
            srcDoc={PAGE_POLICY + content}
          />
        ) : view === "table" ? (
          <Table content={content} sep={DELIMITED[ext]} />
        ) : (
          <Code code={shown} lang={lang} numbers wrap={!lang} />
        )}
      </div>
    </figure>
  );
}
