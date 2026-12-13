/**
 * Copies text, and says whether it worked.
 *
 * `navigator.clipboard` only exists in a secure context — https, or localhost. Opened
 * from another address (a phone on the LAN, `http://<pc-ip>:3000`) it is undefined,
 * and a bare `navigator.clipboard?.writeText` then does nothing while the button shows
 * its tick. The fallback is the older selection-and-`execCommand` copy, which still
 * works there.
 */
export async function copyText(text: string): Promise<boolean> {
  if (typeof window !== "undefined" && window.isSecureContext && navigator.clipboard) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      /* fall through to the legacy path */
    }
  }
  return legacyCopy(text);
}

function legacyCopy(text: string): boolean {
  if (typeof document === "undefined") return false;
  const area = document.createElement("textarea");
  area.value = text;
  area.setAttribute("readonly", "");
  area.style.position = "fixed";
  area.style.top = "0";
  area.style.left = "0";
  area.style.opacity = "0";
  area.style.pointerEvents = "none";
  document.body.appendChild(area);
  // Keep whatever the person had selected, and give it back afterwards.
  const selection = document.getSelection();
  const kept = selection && selection.rangeCount > 0 ? selection.getRangeAt(0) : null;
  const focused = document.activeElement as HTMLElement | null;
  area.select();
  let ok = false;
  try {
    ok = document.execCommand("copy");
  } catch {
    ok = false;
  }
  document.body.removeChild(area);
  if (kept && selection) {
    selection.removeAllRanges();
    selection.addRange(kept);
  }
  focused?.focus?.();
  return ok;
}
