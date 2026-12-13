import type { Parser } from "@lezer/common";
import { classHighlighter, highlightCode } from "@lezer/highlight";

/**
 * Syntax highlighting for code in replies and in team files, as tokens rather than
 * HTML: the code is parsed with the same Lezer grammars the editor uses, and each
 * run of text comes back with its `tok-*` classes for React to render as spans.
 *
 * A grammar is only fetched the first time its language is shown, so a chat that
 * never shows SQL never downloads the SQL parser.
 */

export type Token = { text: string; cls: string };
export type Line = Token[];

/** A fence label or file extension, folded onto the grammar that reads it. */
const ALIAS: Record<string, string> = {
  js: "javascript",
  mjs: "javascript",
  cjs: "javascript",
  javascript: "javascript",
  node: "javascript",
  jsx: "jsx",
  ts: "typescript",
  mts: "typescript",
  cts: "typescript",
  typescript: "typescript",
  tsx: "tsx",
  py: "python",
  python: "python",
  python3: "python",
  json: "json",
  jsonc: "json",
  json5: "json",
  geojson: "json",
  ipynb: "json",
  html: "html",
  htm: "html",
  xml: "html",
  svg: "html",
  vue: "html",
  css: "css",
  scss: "css",
  less: "css",
  md: "markdown",
  markdown: "markdown",
  mdx: "markdown",
  sql: "sql",
  psql: "sql",
  postgres: "sql",
  postgresql: "sql",
  yml: "yaml",
  yaml: "yaml",
};

/** How a language is named in a code block's header. */
const LABEL: Record<string, string> = {
  javascript: "JavaScript",
  jsx: "JSX",
  typescript: "TypeScript",
  tsx: "TSX",
  python: "Python",
  json: "JSON",
  html: "HTML",
  css: "CSS",
  markdown: "Markdown",
  sql: "SQL",
  yaml: "YAML",
  sh: "Shell",
  bash: "Bash",
  zsh: "Shell",
  shell: "Shell",
  console: "Shell",
  csv: "CSV",
  tsv: "TSV",
  txt: "Text",
  text: "Text",
  plaintext: "Text",
  go: "Go",
  rust: "Rust",
  rs: "Rust",
  java: "Java",
  rb: "Ruby",
  ruby: "Ruby",
  c: "C",
  cpp: "C++",
  cs: "C#",
  php: "PHP",
  swift: "Swift",
  kt: "Kotlin",
  toml: "TOML",
  ini: "INI",
  dockerfile: "Dockerfile",
  diff: "Diff",
};

/** File extension for a download of a code block in this language. */
const EXT: Record<string, string> = {
  javascript: "js",
  jsx: "jsx",
  typescript: "ts",
  tsx: "tsx",
  python: "py",
  json: "json",
  html: "html",
  css: "css",
  markdown: "md",
  sql: "sql",
  yaml: "yaml",
  sh: "sh",
  bash: "sh",
  zsh: "sh",
  shell: "sh",
  console: "sh",
  go: "go",
  rust: "rs",
  java: "java",
  ruby: "rb",
  cpp: "cpp",
  swift: "swift",
  diff: "diff",
};

/** The grammar for a fence label such as `ts` or `Python`, if one is bundled. */
export function grammarOf(lang: string | undefined): string | undefined {
  return lang ? ALIAS[lang.trim().toLowerCase()] : undefined;
}

export function extensionOf(name: string): string {
  const base = name.split("/").pop() ?? name;
  if (/^dockerfile$/i.test(base)) return "dockerfile";
  const dot = base.lastIndexOf(".");
  return dot > 0 ? base.slice(dot + 1).toLowerCase() : "";
}

export function labelOf(lang: string | undefined): string {
  const key = (lang ?? "").trim().toLowerCase();
  if (!key) return "Code";
  return LABEL[grammarOf(key) ?? key] ?? LABEL[key] ?? key;
}

export function downloadName(lang: string | undefined): string {
  const key = (lang ?? "").trim().toLowerCase();
  const ext = EXT[grammarOf(key) ?? key] ?? (/^[a-z0-9]{1,6}$/.test(key) ? key : "txt");
  return `snippet.${ext}`;
}

const LOADERS: Record<string, () => Promise<Parser>> = {
  javascript: () => import("@codemirror/lang-javascript").then((m) => m.javascriptLanguage.parser),
  jsx: () => import("@codemirror/lang-javascript").then((m) => m.jsxLanguage.parser),
  typescript: () => import("@codemirror/lang-javascript").then((m) => m.typescriptLanguage.parser),
  tsx: () => import("@codemirror/lang-javascript").then((m) => m.tsxLanguage.parser),
  python: () => import("@codemirror/lang-python").then((m) => m.pythonLanguage.parser),
  json: () => import("@codemirror/lang-json").then((m) => m.jsonLanguage.parser),
  html: () => import("@codemirror/lang-html").then((m) => m.htmlLanguage.parser),
  css: () => import("@codemirror/lang-css").then((m) => m.cssLanguage.parser),
  markdown: () => import("@codemirror/lang-markdown").then((m) => m.markdownLanguage.parser),
  sql: () => import("@codemirror/lang-sql").then((m) => m.PostgreSQL.language.parser),
  yaml: () => import("@codemirror/lang-yaml").then((m) => m.yamlLanguage.parser),
};

const parsers = new Map<string, Promise<Parser | null>>();

export function loadParser(grammar: string): Promise<Parser | null> {
  let p = parsers.get(grammar);
  if (!p) {
    const load = LOADERS[grammar];
    p = load ? load().catch(() => null) : Promise.resolve(null);
    parsers.set(grammar, p);
  }
  return p;
}

/** Past this, highlighting costs more than it helps; the code is shown plain. */
const MAX_HIGHLIGHT = 200_000;

/** Code split into lines of plain tokens — what is shown before (or without) a grammar. */
export function plainLines(code: string): Line[] {
  return code.split("\n").map((text) => (text ? [{ text, cls: "" }] : []));
}

export function highlightLines(code: string, parser: Parser | null): Line[] {
  if (!parser || code.length > MAX_HIGHLIGHT) return plainLines(code);
  const lines: Line[] = [[]];
  try {
    highlightCode(
      code,
      parser.parse(code),
      classHighlighter,
      (text, cls) => lines[lines.length - 1].push({ text, cls }),
      () => lines.push([]),
    );
  } catch {
    return plainLines(code);
  }
  return lines;
}
