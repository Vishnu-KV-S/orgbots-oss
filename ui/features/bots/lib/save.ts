const TYPES: Record<string, string> = {
  md: "text/markdown",
  csv: "text/csv",
  tsv: "text/tab-separated-values",
  json: "application/json",
  html: "text/html",
  css: "text/css",
  js: "text/javascript",
  svg: "image/svg+xml",
  xml: "application/xml",
  yaml: "application/yaml",
  yml: "application/yaml",
};

/** Saves text the page already holds as a file on the person's computer. */
export function downloadText(name: string, content: string) {
  const ext = name.split(".").pop()?.toLowerCase() ?? "";
  const type = `${TYPES[ext] ?? "text/plain"};charset=utf-8`;
  const url = URL.createObjectURL(new Blob([content], { type }));
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 0);
}
