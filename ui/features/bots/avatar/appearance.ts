/**
 * A bot's robot head, as data. Mirrors `runtime.domain.bots.BotAppearance` — the server
 * validates the same vocabularies, so anything the designer can produce is storable.
 *
 * The head is a glossy TV-headed robot (`head/`, after robot-heads): an outline, a
 * shell colour, a trim colour for its knob ears and antenna collar, and the colour of
 * the LEDs that make up its face.
 *
 * A bot with no saved appearance (`{}`) gets one derived from its id: stable across
 * reloads and devices, and different for every helper a bot creates for itself.
 */

export type Shape =
  | "rectangle"
  | "square"
  | "circle"
  | "hexagon"
  | "pill"
  | "tablet"
  | "octagon"
  | "pentagon"
  | "shield"
  | "diamond";

export interface Appearance {
  shape: Shape;
  /** The shell. */
  body: string;
  /** The ears and the antenna's collar. */
  trim: string;
  /** The LEDs on the screen. */
  screen: string;
}

export const SHAPES: { id: Shape; label: string }[] = [
  { id: "rectangle", label: "TV" },
  { id: "square", label: "Square" },
  { id: "circle", label: "Porthole" },
  { id: "hexagon", label: "Hex nut" },
  { id: "pill", label: "Pill" },
  { id: "tablet", label: "Tablet" },
  { id: "octagon", label: "Octagon" },
  { id: "pentagon", label: "Pentagon" },
  { id: "shield", label: "Shield" },
  { id: "diamond", label: "Diamond" },
];

export const BODY_COLORS = [
  "#2b49a3", // cobalt
  "#c8372d", // tomato
  "#e2762a", // tangerine
  "#e0ad1f", // mustard
  "#2f8f58", // mint
  "#1f8189", // teal
  "#6a45b8", // grape
  "#d9558f", // bubblegum
  "#3a3d44", // graphite
  "#e6e6ea", // porcelain
];

export const TRIM_COLORS = [
  "#93a6c8", // steel
  "#c4c9d2", // silver
  "#c9a45c", // brass
  "#c27a52", // copper
  "#2a2c31", // black
];

export const SCREEN_COLORS = [
  "#e8f2ff", // white
  "#7fe7ff", // ice
  "#7dff9a", // matrix
  "#ffc46b", // amber
  "#ff8fd0", // neon
];

/** Starting points, one per shape and then some. */
export const PRESETS: { name: string; appearance: Appearance }[] = [
  {
    name: "Orbit",
    appearance: { shape: "circle", body: "#e2762a", trim: "#c4c9d2", screen: "#e8f2ff" },
  },
  {
    name: "Cubey",
    appearance: { shape: "square", body: "#d9558f", trim: "#93a6c8", screen: "#e8f2ff" },
  },
  {
    name: "Sprout",
    appearance: { shape: "hexagon", body: "#2f8f58", trim: "#c9a45c", screen: "#7dff9a" },
  },
  {
    name: "Beacon",
    appearance: { shape: "rectangle", body: "#3a3d44", trim: "#2a2c31", screen: "#7fe7ff" },
  },
  {
    name: "Telly",
    appearance: { shape: "rectangle", body: "#2b49a3", trim: "#93a6c8", screen: "#e8f2ff" },
  },
];

export const DEFAULT_APPEARANCE: Appearance = PRESETS[0].appearance;

/** mulberry32: small, fast, good enough to pick colours deterministically. */
function rng(seed: number) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function hash(text: string): number {
  let h = 2166136261;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

const pick = <T>(r: () => number, list: readonly T[]): T => list[Math.floor(r() * list.length)];

export function randomAppearance(seed?: string): Appearance {
  const r = seed ? rng(hash(seed)) : Math.random;
  return {
    shape: pick(r, SHAPES).id,
    body: pick(r, BODY_COLORS),
    trim: pick(r, TRIM_COLORS),
    screen: pick(r, SCREEN_COLORS),
  };
}

/** The 3D bodies bots had before robot heads, and the head each one became. */
const LEGACY_SHAPES: Record<string, Shape> = {
  orb: "circle",
  cube: "square",
  capsule: "rectangle",
  pod: "hexagon",
  tv: "rectangle",
};

const HEX = /^#[0-9a-f]{6}$/i;

/**
 * Only the fields a head understands. A look saved before robot heads (`glow`, `eyes`,
 * `top`, `finish`, an `orb`…) keeps its outline and its glow, which lit the eyes and
 * so becomes the screen; the server translates the same way.
 */
function heads(saved: Record<string, unknown>): Partial<Appearance> {
  const out: Partial<Appearance> = {};
  const shape = saved.shape;
  if (typeof shape === "string") {
    if (SHAPES.some((s) => s.id === shape)) out.shape = shape as Shape;
    else if (Object.prototype.hasOwnProperty.call(LEGACY_SHAPES, shape)) out.shape = LEGACY_SHAPES[shape];
  }
  for (const key of ["body", "trim", "screen"] as const) {
    const v = saved[key];
    if (typeof v === "string" && HEX.test(v)) out[key] = v;
  }
  if (!out.screen && typeof saved.glow === "string" && HEX.test(saved.glow)) out.screen = saved.glow;
  return out;
}

/** What to draw for a bot: what it saved, filled in from its id where it saved nothing. */
export function appearanceFor(bot: {
  id: string;
  appearance?: Partial<Appearance> | Record<string, unknown> | null;
}): Appearance {
  const saved = bot.appearance ?? {};
  if (Object.keys(saved).length === 0) return randomAppearance(bot.id);
  return { ...randomAppearance(bot.id), ...heads(saved as Record<string, unknown>) };
}
