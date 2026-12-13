"use client";

import { Fragment, type ReactNode, memo, useMemo } from "react";
import { type Block, type Inline, parseInline, parseMarkdown } from "../lib/markdown";
import { CodeBlock } from "./CodeBlock";

/**
 * Bot text — a reply, or a Markdown file — rendered as formatted text without
 * `innerHTML`: `lib/markdown` parses it to data, and this turns the data into React
 * nodes, so nothing in the text can become markup in this app.
 */

function inline(nodes: Inline[], key = "i"): ReactNode[] {
  return nodes.map((n, i) => {
    const k = `${key}-${i}`;
    switch (n.type) {
      case "text":
        return <Fragment key={k}>{n.text}</Fragment>;
      case "break":
        return <br key={k} />;
      case "code":
        return <code key={k}>{n.text}</code>;
      case "strong":
        return <strong key={k}>{inline(n.children, k)}</strong>;
      case "em":
        return <em key={k}>{inline(n.children, k)}</em>;
      case "del":
        return <del key={k}>{inline(n.children, k)}</del>;
      case "link":
        return n.href ? (
          <a key={k} href={n.href} target="_blank" rel="noopener noreferrer nofollow">
            {inline(n.children, k)}
          </a>
        ) : (
          <Fragment key={k}>{inline(n.children, k)}</Fragment>
        );
    }
  });
}

function Text({ text }: { text: string }) {
  return <>{inline(parseInline(text))}</>;
}

function blocks(list: Block[], key = "b"): ReactNode[] {
  return list.map((b, i) => {
    const k = `${key}-${i}`;
    switch (b.type) {
      case "paragraph":
        return (
          <p key={k}>
            <Text text={b.text} />
          </p>
        );
      case "heading": {
        const H = `h${Math.min(b.level + 1, 6)}` as "h2";
        return (
          <H key={k} className={`md-h${b.level}`}>
            <Text text={b.text} />
          </H>
        );
      }
      case "code":
        return <CodeBlock key={k} code={b.code} lang={b.lang} open={b.open} />;
      case "quote":
        return <blockquote key={k}>{blocks(b.blocks, k)}</blockquote>;
      case "rule":
        return <hr key={k} />;
      case "list": {
        const items = b.items.map((item, j) => (
          <li key={j} className={item.checked !== null ? "task" : undefined}>
            {item.checked !== null && (
              <input type="checkbox" checked={item.checked} readOnly tabIndex={-1} />
            )}
            {blocks(item.blocks, `${k}-${j}`)}
          </li>
        ));
        return b.ordered ? (
          <ol key={k} start={b.start === 1 ? undefined : b.start}>
            {items}
          </ol>
        ) : (
          <ul key={k}>{items}</ul>
        );
      }
      case "table":
        return (
          <div key={k} className="md-table">
            <table>
              <thead>
                <tr>
                  {b.head.map((c, j) => (
                    <th key={j} style={b.align[j] ? { textAlign: b.align[j]! } : undefined}>
                      <Text text={c} />
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {b.rows.map((row, r) => (
                  <tr key={r}>
                    {row.map((c, j) => (
                      <td key={j} style={b.align[j] ? { textAlign: b.align[j]! } : undefined}>
                        <Text text={c} />
                      </td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        );
    }
  });
}

export const Markdown = memo(function Markdown({
  text,
  className,
}: {
  text: string;
  className?: string;
}) {
  const parsed = useMemo(() => parseMarkdown(text), [text]);
  return <div className={className ? `md ${className}` : "md"}>{blocks(parsed)}</div>;
});
