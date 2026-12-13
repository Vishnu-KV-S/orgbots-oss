/**
 * Markdown, parsed to plain data.
 *
 * A bot's reply (and a file it wrote) carries text it read off web pages, so it is
 * untrusted: it is never handed to `innerHTML`. Instead the Markdown a reply uses —
 * headings, lists, tables, quotes, fenced code, inline emphasis and links — is parsed
 * here into blocks and inline tokens, and `Markdown.tsx` turns those into React nodes.
 * Raw HTML in the text stays text.
 *
 * The parser is forgiving rather than exhaustive: it reads the CommonMark a model
 * writes, and a reply still being streamed (an unclosed code fence, a half-written
 * table) parses to something sensible at every step.
 */

export type Align = "left" | "center" | "right" | null;

export type Block =
  | { type: "paragraph"; text: string }
  | { type: "heading"; level: number; text: string }
  | { type: "code"; lang: string; code: string; open: boolean }
  | { type: "quote"; blocks: Block[] }
  | { type: "list"; ordered: boolean; start: number; items: ListItem[] }
  | { type: "table"; align: Align[]; head: string[]; rows: string[][] }
  | { type: "rule" };

export type ListItem = { checked: boolean | null; blocks: Block[] };

const FENCE = /^ {0,3}(`{3,}|~{3,})\s*([^\s`]*)[^`]*$/;
const HEADING = /^ {0,3}(#{1,6})(?:\s+(.*?))?(?:\s+#+)?\s*$/;
const RULE = /^ {0,3}([-*_])(?:\s*\1){2,}\s*$/;
const QUOTE = /^ {0,3}>\s?(.*)$/;
const ITEM = /^(\s*)([-*+•]|\d{1,9}[.)])\s+(.*)$/;
const TABLE_SEP = /^\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?\s*$/;

const indentOf = (line: string) => line.length - line.trimStart().length;
const blank = (line: string) => line.trim() === "";

/** Splits a table row on its unescaped pipes, dropping the outer ones. */
function cells(row: string): string[] {
  let s = row.trim();
  if (s.startsWith("|")) s = s.slice(1);
  if (s.endsWith("|") && !s.endsWith("\\|")) s = s.slice(0, -1);
  const out: string[] = [];
  let cur = "";
  let tick = false;
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (c === "\\" && s[i + 1] === "|") {
      cur += "|";
      i++;
    } else if (c === "`") {
      tick = !tick;
      cur += c;
    } else if (c === "|" && !tick) {
      out.push(cur.trim());
      cur = "";
    } else {
      cur += c;
    }
  }
  out.push(cur.trim());
  return out;
}

function alignOf(cell: string): Align {
  const c = cell.trim();
  const left = c.startsWith(":");
  const right = c.endsWith(":");
  return left && right ? "center" : right ? "right" : left ? "left" : null;
}

/** Whether a line opens a block other than a paragraph (so it ends a paragraph). */
function opensBlock(line: string, next: string | undefined): boolean {
  return (
    FENCE.test(line) ||
    HEADING.test(line) ||
    RULE.test(line) ||
    QUOTE.test(line) ||
    ITEM.test(line) ||
    (line.includes("|") && next !== undefined && TABLE_SEP.test(next) && next.includes("-"))
  );
}

export function parseMarkdown(text: string): Block[] {
  return parseBlocks(text.replace(/\r\n?/g, "\n").split("\n"));
}

function parseBlocks(lines: string[]): Block[] {
  const blocks: Block[] = [];
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (blank(line)) {
      i++;
      continue;
    }

    const fence = FENCE.exec(line);
    if (fence) {
      const [, marks, lang] = fence;
      const indent = indentOf(line);
      const body: string[] = [];
      let open = true;
      i++;
      while (i < lines.length) {
        const l = lines[i];
        const t = l.trim();
        if (t.startsWith(marks[0].repeat(marks.length)) && /^(`+|~+)$/.test(t)) {
          open = false;
          i++;
          break;
        }
        // Code indented with its fence (say, in a list item) loses that indent.
        body.push(indent && indentOf(l) >= indent ? l.slice(indent) : l);
        i++;
      }
      blocks.push({ type: "code", lang, code: body.join("\n"), open });
      continue;
    }

    const heading = HEADING.exec(line);
    if (heading) {
      blocks.push({ type: "heading", level: heading[1].length, text: heading[2] ?? "" });
      i++;
      continue;
    }

    if (RULE.test(line)) {
      blocks.push({ type: "rule" });
      i++;
      continue;
    }

    if (QUOTE.test(line)) {
      const body: string[] = [];
      while (i < lines.length && !blank(lines[i])) {
        const q = QUOTE.exec(lines[i]);
        body.push(q ? q[1] : lines[i]);
        i++;
      }
      blocks.push({ type: "quote", blocks: parseBlocks(body) });
      continue;
    }

    const next = lines[i + 1];
    if (line.includes("|") && next !== undefined && TABLE_SEP.test(next) && next.includes("-")) {
      const head = cells(line);
      const align = cells(next).map(alignOf);
      const rows: string[][] = [];
      i += 2;
      while (i < lines.length && !blank(lines[i]) && lines[i].includes("|")) {
        const row = cells(lines[i]);
        rows.push(head.map((_, c) => row[c] ?? ""));
        i++;
      }
      blocks.push({ type: "table", align: head.map((_, c) => align[c] ?? null), head, rows });
      continue;
    }

    if (ITEM.test(line)) {
      i = parseList(lines, i, blocks);
      continue;
    }

    const para: string[] = [line.trim()];
    i++;
    while (i < lines.length && !blank(lines[i]) && !opensBlock(lines[i], lines[i + 1])) {
      para.push(lines[i].trim());
      i++;
    }
    blocks.push({ type: "paragraph", text: para.join("\n") });
  }
  return blocks;
}

/** Reads one list starting at `start`, pushes it, and returns the line after it. An
 * item owns the lines indented under it, which are parsed as blocks of their own —
 * so lists nest, and a code block or a quote can sit inside an item. */
function parseList(lines: string[], start: number, out: Block[]): number {
  const first = ITEM.exec(lines[start])!;
  const base = first[1].length;
  const ordered = /\d/.test(first[2]);
  const items: { first: string; body: string[]; width: number }[] = [];
  let i = start;
  while (i < lines.length) {
    const line = lines[i];
    const m = ITEM.exec(line);
    if (m && m[1].length <= base + 1 && /\d/.test(m[2]) === ordered) {
      items.push({ first: m[3], body: [], width: m[1].length + m[2].length + 1 });
      i++;
      continue;
    }
    if (m && m[1].length <= base + 1) break; // a list of the other kind
    const item = items[items.length - 1];
    if (blank(line)) {
      // A blank line keeps the list going only if more of it follows.
      let j = i + 1;
      while (j < lines.length && blank(lines[j])) j++;
      const after = lines[j];
      if (after === undefined) break;
      const am = ITEM.exec(after);
      const continues =
        indentOf(after) > base || (am && am[1].length <= base + 1 && /\d/.test(am[2]) === ordered);
      if (!continues) break;
      item.body.push("");
      i++;
      continue;
    }
    if (indentOf(line) > base) {
      const cut = Math.min(indentOf(line), Math.max(item.width, base + 2));
      item.body.push(line.slice(cut));
      i++;
      continue;
    }
    // An unindented line straight after an item's text continues it (a lazy line),
    // unless it starts something else.
    const prev = lines[i - 1];
    if (!blank(prev) && !opensBlock(line, lines[i + 1])) {
      item.body.push(line.trim());
      i++;
      continue;
    }
    break;
  }
  out.push({
    type: "list",
    ordered,
    start: ordered ? parseInt(first[2], 10) : 1,
    items: items.map(({ first: text, body }) => {
      const task = /^\[([ xX])\]\s+(.*)$/.exec(text);
      return {
        checked: task ? task[1] !== " " : null,
        blocks: parseBlocks([task ? task[2] : text, ...body]),
      };
    }),
  });
  return i;
}

// --- inline ---------------------------------------------------------------------------

export type Inline =
  | { type: "text"; text: string }
  | { type: "break" }
  | { type: "code"; text: string }
  | { type: "strong" | "em" | "del"; children: Inline[] }
  | { type: "link"; href: string | null; children: Inline[] };

const INLINE = new RegExp(
  [
    String.raw`(?<esc>\\[\\\x60*_{}\[\]()#+\-.!~|>])`,
    String.raw`(?<tick>\x60+)(?<code>[^\x60]|[^\x60][\s\S]*?[^\x60])\k<tick>(?!\x60)`,
    String.raw`(?<img>!?)\[(?<ltext>[^\]\n]*)\]\(\s*<?(?<lurl>[^)\s>]+)>?(?:\s+"[^"]*")?\s*\)`,
    String.raw`<(?<auto>(?:https?:\/\/|mailto:)[^>\s]+)>`,
    String.raw`(?<bare>https?:\/\/[^\s<>()]+[^\s<>().,;:!?'"*_~\]\x60])`,
    String.raw`\*\*(?<b1>\S(?:[\s\S]*?\S)??)\*\*`,
    String.raw`(?<![\w])__(?<b2>\S(?:[\s\S]*?\S)??)__(?![\w])`,
    String.raw`~~(?<del>\S(?:[\s\S]*?\S)??)~~`,
    String.raw`\*(?<i1>[^\s*](?:[\s\S]*?[^\s*])??)\*`,
    String.raw`(?<![\w])_(?<i2>[^\s_](?:[\s\S]*?[^\s_])??)_(?![\w])`,
    String.raw`(?<br>\n)`,
  ].join("|"),
  "g",
);

/** Only links a person can follow safely: web and mail. Anything else is dropped. */
export function safeHref(url: string): string | null {
  const u = url.trim();
  return /^(https?:\/\/|mailto:)/i.test(u) ? u : null;
}

export function parseInline(text: string): Inline[] {
  const out: Inline[] = [];
  let last = 0;
  const push = (t: string) => {
    if (!t) return;
    const prev = out[out.length - 1];
    if (prev?.type === "text") prev.text += t;
    else out.push({ type: "text", text: t });
  };
  for (const m of text.matchAll(INLINE)) {
    const g = m.groups!;
    const at = m.index ?? 0;
    push(text.slice(last, at));
    last = at + m[0].length;
    if (g.esc) push(g.esc.slice(1));
    else if (g.code !== undefined) out.push({ type: "code", text: g.code.replace(/\n/g, " ") });
    else if (g.lurl !== undefined) {
      // An image from a web page is not loaded — it would tell that page who is
      // reading — so it is shown as a link to it.
      const children = g.ltext ? parseInline(g.ltext) : [{ type: "text" as const, text: g.lurl }];
      out.push({ type: "link", href: safeHref(g.lurl), children });
    } else if (g.auto ?? g.bare) {
      const url = (g.auto ?? g.bare)!;
      out.push({ type: "link", href: safeHref(url), children: [{ type: "text", text: url }] });
    } else if (g.b1 ?? g.b2) out.push({ type: "strong", children: parseInline((g.b1 ?? g.b2)!) });
    else if (g.del) out.push({ type: "del", children: parseInline(g.del) });
    else if (g.i1 ?? g.i2) out.push({ type: "em", children: parseInline((g.i1 ?? g.i2)!) });
    else if (g.br) out.push({ type: "break" });
  }
  push(text.slice(last));
  return out;
}

// --- delimited tables ----------------------------------------------------------------

/** Parses CSV (or TSV), honouring quoted fields with embedded separators and newlines. */
export function parseDelimited(text: string, sep: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = "";
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') {
        cell += '"';
        i++;
      } else if (c === '"') quoted = false;
      else cell += c;
    } else if (c === '"' && cell === "") quoted = true;
    else if (c === sep) {
      row.push(cell);
      cell = "";
    } else if (c === "\n" || c === "\r") {
      if (c === "\r" && text[i + 1] === "\n") i++;
      row.push(cell);
      rows.push(row);
      row = [];
      cell = "";
    } else cell += c;
  }
  if (cell !== "" || row.length) {
    row.push(cell);
    rows.push(row);
  }
  return rows;
}
