"use client";

import { CheckIcon, Square2StackIcon } from "@/components/icons";
import { useEffect, useState } from "react";
import { cx } from "@/lib/cx";

/**
 * An address the way a person reads it: the site and the path, without the query
 * string and fragment that make sign-in and tracking links run to a screenful. The
 * whole address is in the tooltip and one click from the clipboard.
 */
export function ShortUrl({ url, className }: { url: string; className?: string }) {
  const [copied, setCopied] = useState(false);
  useEffect(() => {
    if (!copied) return;
    const t = setTimeout(() => setCopied(false), 1500);
    return () => clearTimeout(t);
  }, [copied]);
  return (
    <span className={cx("short-url", className)}>
      <span className="short-url-text" title={url}>
        {shortUrl(url)}
      </span>
      <button
        type="button"
        className="short-url-copy"
        title={copied ? "Copied" : "Copy full address"}
        aria-label={copied ? "Copied" : "Copy full address"}
        onClick={() => {
          void navigator.clipboard?.writeText(url).then(() => setCopied(true));
        }}
      >
        {copied ? <CheckIcon /> : <Square2StackIcon />}
      </button>
    </span>
  );
}

/** `https://www.example.com/a/b?x=1#y` → `example.com/a/b`; a long path keeps its ends. */
export function shortUrl(url: string, max = 60): string {
  let parsed: URL;
  try {
    parsed = new URL(url);
  } catch {
    return url.length > max ? `${url.slice(0, max - 1)}…` : url;
  }
  const host = parsed.hostname.replace(/^www\./, "");
  const path = parsed.pathname === "/" ? "" : parsed.pathname.replace(/\/$/, "");
  const more = parsed.search || parsed.hash ? "…" : "";
  const whole = `${host}${path}`;
  if (whole.length + more.length <= max) return whole + more;
  const segments = path.split("/").filter(Boolean);
  const last = segments.at(-1) ?? "";
  return `${host}/…/${last.length > 30 ? `${last.slice(0, 29)}…` : last}${more}`;
}
