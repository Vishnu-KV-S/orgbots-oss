/**
 * Formatting and parsing shared by both admin panels. Money stays integer cents on the
 * wire (`lib/api/platform.ts`); a person types and reads currency units, so the
 * conversion lives here, once, and never in a component.
 */

export { money } from "@/lib/api/platform";

const DATE = new Intl.DateTimeFormat(undefined, { year: "numeric", month: "short", day: "numeric" });
const DATE_TIME = new Intl.DateTimeFormat(undefined, {
  month: "short",
  day: "numeric",
  hour: "numeric",
  minute: "2-digit",
});
const NUMBER = new Intl.NumberFormat();
const COMPACT = new Intl.NumberFormat(undefined, { notation: "compact", maximumFractionDigits: 1 });

/** `Mar 4, 2026`; a dash for a missing or unparseable value. */
export function fmtDate(iso: string | null | undefined): string {
  if (!iso) return "—";
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? "—" : DATE.format(d);
}

/** `Mar 4, 3:12 PM` — for trails, where the time of day matters. */
export function fmtDateTime(iso: string | null | undefined): string {
  if (!iso) return "—";
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? "—" : DATE_TIME.format(d);
}

export const fmtNumber = (n: number) => NUMBER.format(n);
/** `12.4K` — token counts, where the exact figure is noise. */
export const fmtCompact = (n: number) => COMPACT.format(n);

/** `1250` → `"12.50"`; null (unlimited) → `""`. What a money input starts with. */
export function centsToUnits(cents: number | null | undefined): string {
  if (cents === null || cents === undefined) return "";
  return cents % 100 === 0 ? String(cents / 100) : (cents / 100).toFixed(2);
}

/**
 * `"12.5"` → `1250`. Blank is `null` (the caller decides whether that means zero or
 * unlimited); anything that is not a non-negative amount is `NaN`, so a form can refuse
 * to save it rather than sending a guess.
 */
export function unitsToCents(text: string): number | null {
  const t = text.trim().replace(/,/g, "");
  if (!t) return null;
  if (!/^\d+(\.\d{0,2})?$/.test(t)) return Number.NaN;
  return Math.round(Number(t) * 100);
}

/** A whole number field: blank → null, junk → NaN. */
export function parseCount(text: string): number | null {
  const t = text.trim();
  if (!t) return null;
  return /^\d+$/.test(t) ? Number(t) : Number.NaN;
}

/** The currency's symbol alone (`$`, `₹`), for the prefix of a money input. */
export function currencySymbol(currency: string): string {
  try {
    const part = new Intl.NumberFormat(undefined, {
      style: "currency",
      currency: currency.toUpperCase(),
    })
      .formatToParts(0)
      .find((p) => p.type === "currency");
    return part?.value ?? currency.toUpperCase();
  } catch {
    return currency.toUpperCase();
  }
}

/** The first eight characters of a UUID: enough to tell two apart in a table. */
export const shortId = (id: string) => id.slice(0, 8);
