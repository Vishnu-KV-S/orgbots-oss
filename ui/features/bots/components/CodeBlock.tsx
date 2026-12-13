"use client";

import { ArrowDownTrayIcon, CheckIcon, Square2StackIcon } from "@/components/icons";
import type { Parser } from "@lezer/common";
import { type ReactNode, memo, useEffect, useMemo, useState } from "react";
import { cx } from "@/lib/cx";
import { downloadName, grammarOf, highlightLines, labelOf, loadParser } from "../lib/highlight";
import { downloadText } from "../lib/save";

/** The grammar's parser once it has loaded, or null (plain text) until then. */
function useParser(grammar: string | undefined): Parser | null {
  const [loaded, setLoaded] = useState<{ grammar: string; parser: Parser | null } | null>(null);
  useEffect(() => {
    if (!grammar) return;
    let live = true;
    void loadParser(grammar).then((parser) => live && setLoaded({ grammar, parser }));
    return () => {
      live = false;
    };
  }, [grammar]);
  return grammar && loaded?.grammar === grammar ? loaded.parser : null;
}

/** Copy, with a tick for a moment so the click visibly landed. */
export function CopyAction({ text, label = "Copy" }: { text: string; label?: string }) {
  const [copied, setCopied] = useState(false);
  useEffect(() => {
    if (!copied) return;
    const t = setTimeout(() => setCopied(false), 1500);
    return () => clearTimeout(t);
  }, [copied]);
  return (
    <button
      type="button"
      className="cb-btn"
      title={copied ? "Copied" : label}
      aria-label={copied ? "Copied" : label}
      onClick={() => {
        void navigator.clipboard?.writeText(text).then(() => setCopied(true));
      }}
    >
      {copied ? <CheckIcon /> : <Square2StackIcon />}
      <span>{copied ? "Copied" : label}</span>
    </button>
  );
}

export function DownloadAction({ name, text }: { name: string; text: string }) {
  return (
    <button
      type="button"
      className="cb-btn"
      title={`Download ${name}`}
      aria-label={`Download ${name}`}
      onClick={() => downloadText(name, text)}
    >
      <ArrowDownTrayIcon />
      <span className="cb-btn-label">Download</span>
    </button>
  );
}

/** Highlighted code, one row per line — numbered when `numbers` is set. */
export const Code = memo(function Code({
  code,
  lang,
  numbers = false,
  wrap = false,
}: {
  code: string;
  /** A fence label or a file extension. */
  lang?: string;
  numbers?: boolean;
  wrap?: boolean;
}) {
  const parser = useParser(grammarOf(lang));
  const lines = useMemo(() => highlightLines(code, parser), [code, parser]);
  // A trailing newline is not an extra, empty line.
  const shown = lines.length > 1 && lines[lines.length - 1].length === 0 ? lines.slice(0, -1) : lines;
  return (
    <pre className={cx("cb-code", numbers && "numbered", wrap && "wrap")}>
      <code>
        {shown.map((line, n) => (
          <span key={n} className="cb-line">
            {line.map((t, k) =>
                  t.cls ? (
                    <span key={k} className={t.cls}>
                      {t.text}
                    </span>
                  ) : (
                    t.text
              ),
            )}
          </span>
        ))}
      </code>
    </pre>
  );
});

/**
 * A fenced code block in a reply: the language on a header bar, Copy and Download at
 * its end, and the code highlighted below. While the reply is still being written
 * (`open`), it grows in place.
 */
export function CodeBlock({
  code,
  lang,
  open = false,
  name,
  extra,
}: {
  code: string;
  lang?: string;
  open?: boolean;
  /** What a download is called; by default `snippet.<ext>` for the language. */
  name?: string;
  extra?: ReactNode;
}) {
  return (
    <figure className={cx("codeblock", open && "streaming")}>
      <figcaption className="cb-head">
        <span className="cb-lang">{labelOf(lang)}</span>
        <span className="cb-actions">
          {extra}
          <CopyAction text={code} />
          <DownloadAction name={name ?? downloadName(lang)} text={code} />
        </span>
      </figcaption>
      <Code code={code} lang={lang} />
    </figure>
  );
}
