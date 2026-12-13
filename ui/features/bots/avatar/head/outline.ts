/**
 * The head's outlines and proportions. Ported from robot-heads (MIT, see
 * LICENSE.robot-heads), in three.js's axes: x right, y up, z toward the viewer, in head
 * units (the rectangle is about 1.2 wide).
 *
 * Every shape is one outline: a convex polygon of corner centres grown by a corner
 * radius (a circle is a single centre). The front plate, the hole for the screen, the
 * gasket and the glass are that outline inset step by step, so each shape carries the
 * same parts.
 */

import type { Shape as ShapeName } from "../appearance";

/** What every shape shares. */
export const HEAD = {
  /** Radius of the rolled edge round the front and the back. */
  bevel: 0.075,
  /** The shell's rim round the screen, then the rubber gasket. */
  margin: 0.045,
  gasket: 0.022,
  /** How far the glass sits behind the face. */
  recess: 0.03,
  /** The ears' height: a touch below the middle. */
  earY: -0.03,
  /** The antenna: the stem's length and the bulb's radius. */
  stem: 0.2,
  ball: 0.052,
} as const;

/** How far in from the outline each layer of the face starts. */
export const INSET = {
  plate: HEAD.bevel,
  hole: HEAD.bevel + HEAD.margin,
  glass: HEAD.bevel + HEAD.margin + HEAD.gasket,
} as const;

const TAU = Math.PI * 2;

interface Corner {
  x: number;
  y: number;
  /** The arc round this centre, counter-clockwise. */
  a0: number;
  a1: number;
}

export interface Outline {
  name: ShapeName;
  /** Corner radius of the outline. */
  r: number;
  /** The shell's thickness, front to back. */
  depth: number;
  corners: Corner[];
  /** The outline's half extents. */
  hx: number;
  hy: number;
  /** The LED pitch on this screen. */
  pitch: number;
  /** Where the ears meet the shell. */
  earX: number;
  /** Screws on the back: x, y, the slot's angle. The face has none: it is all screen. */
  backScrews: [number, number, number][];
  /** Signed distance to the outline inset by `inset` (negative inside). */
  sd: (x: number, y: number, inset: number) => number;
  /** The outline inset by `inset`, counter-clockwise, `steps` points per quarter turn. */
  ring: (inset: number, steps?: number) => [number, number][];
}

/** The face (14 cells wide, 10 tall) fills the same share of every screen. */
const FACE_SHARE = 0.6;

function makeOutline(
  name: ShapeName,
  centres: [number, number][],
  r: number,
  depth: number,
  /** The directions, from the middle, of the screws on the back. */
  backScrewAt: number[],
): Outline {
  // Centred top to bottom, so every head's middle is its outline's (a pentagon's
  // corner centres are not); then in order of angle round it: counter-clockwise.
  const ys = centres.map(([, y]) => y);
  const dy = (Math.max(...ys) + Math.min(...ys)) / 2;
  const pts = centres
    .map(([x, y]) => ({ x, y: y - dy, t: Math.atan2(y - dy, x) }))
    .sort((a, b) => a.t - b.t);
  const n = pts.length;
  // Each edge's outward normal angle.
  const edge: number[] = [];
  for (let i = 0; i < n; i++) {
    const a = pts[i];
    const b = pts[(i + 1) % n];
    edge.push(Math.atan2(-(b.x - a.x), b.y - a.y));
  }
  const corners: Corner[] = pts.map((p, i) => {
    if (n === 1) return { x: p.x, y: p.y, a0: -Math.PI, a1: Math.PI };
    const a0 = edge[(i - 1 + n) % n];
    let a1 = edge[i];
    while (a1 < a0) a1 += TAU;
    return { x: p.x, y: p.y, a0, a1 };
  });

  const sdPoly = (x: number, y: number) => {
    if (n === 1) return Math.hypot(x - pts[0].x, y - pts[0].y);
    let d = Infinity;
    let inside = true;
    for (let i = 0; i < n; i++) {
      const a = pts[i];
      const b = pts[(i + 1) % n];
      const ex = b.x - a.x;
      const ey = b.y - a.y;
      const px = x - a.x;
      const py = y - a.y;
      const t = Math.max(0, Math.min(1, (px * ex + py * ey) / (ex * ex + ey * ey)));
      d = Math.min(d, Math.hypot(px - ex * t, py - ey * t));
      // Counter-clockwise: the inside is to the left of each edge.
      if (ex * py - ey * px < 0) inside = false;
    }
    return inside ? -d : d;
  };
  const sd = (x: number, y: number, inset: number) => sdPoly(x, y) - (r - inset);

  const ring = (inset: number, steps = 14) => {
    const rr = Math.max(0.0005, r - inset);
    const out: [number, number][] = [];
    for (const c of corners) {
      const sweep = c.a1 - c.a0;
      const k = Math.max(2, Math.ceil((sweep / (Math.PI / 2)) * steps));
      const last = sweep >= TAU - 1e-6 ? k - 1 : k;
      for (let i = 0; i <= last; i++) {
        const a = c.a0 + (i / k) * sweep;
        out.push([c.x + rr * Math.cos(a), c.y + rr * Math.sin(a)]);
      }
    }
    return out;
  };

  let hx = 0;
  let hy = 0;
  for (const p of pts) {
    hx = Math.max(hx, Math.abs(p.x) + r);
    hy = Math.max(hy, Math.abs(p.y) + r);
  }
  // The ears go where the outline crosses their height.
  let lo = 0;
  let hi = hx + 0.1;
  for (let i = 0; i < 40; i++) {
    const mid = (lo + hi) / 2;
    if (sd(mid, HEAD.earY, 0) < 0) lo = mid;
    else hi = mid;
  }
  // A screw sits in the corner whose arc faces its way, `inward` in from the outline.
  // Directions are measured clockwise from the right, as on screen.
  const place = (dirs: number[], inward: number) =>
    dirs.map((deg, i): [number, number, number] => {
      const a = (-deg * Math.PI) / 180;
      const c =
        corners.find((k) => [a, a + TAU, a - TAU].some((x) => x >= k.a0 - 1e-6 && x <= k.a1 + 1e-6)) ??
        corners[0];
      return [c.x + Math.cos(a) * (r - inward), c.y + Math.sin(a) * (r - inward), 0.5 + i * 0.9];
    });
  const gw = 2 * (hx - INSET.glass);
  const gh = 2 * (hy - INSET.glass);
  // A narrow screen (a diamond, a shield) shrinks the LEDs until the face's lit area
  // — 14 cells by 10 — sits inside the glass with half a cell to spare.
  let pitch = Math.min((FACE_SHARE * gw) / 14, (0.65 * gh) / 10);
  const fits = (p: number) =>
    [[7, 5.5], [-7, 5.5], [7, -5.5], [-7, -5.5]].every(([cx, cy]) => sd(cx * p, cy * p, INSET.glass) < -0.5 * p);
  while (!fits(pitch) && pitch > 0.004) pitch *= 0.97;
  return {
    name,
    r,
    depth,
    corners,
    hx,
    hy,
    pitch,
    earX: lo - 0.008,
    // On the back: inside the panel line.
    backScrews: place(backScrewAt, INSET.plate + 0.07),
    sd,
    ring,
  };
}

/** `n` corner centres `a` from the middle, the first at `start` degrees. */
const around = (n: number, a: number, start: number): [number, number][] =>
  Array.from({ length: n }, (_, i) => {
    const d = ((start + (i * 360) / n) * Math.PI) / 180;
    return [a * Math.cos(d), a * Math.sin(d)];
  });

/** Flat top and bottom, a point at either side. */
const hexCentres = (a: number) => around(6, a, 0);

// The back's screws, one in each corner.
const BACK_CORNERS = [-135, -45, 45, 135];

const OUTLINES: Record<ShapeName, () => Outline> = {
  rectangle: () =>
    makeOutline("rectangle", [[-0.29, -0.17], [0.29, -0.17], [0.29, 0.17], [-0.29, 0.17]], 0.21, 0.6, BACK_CORNERS),
  square: () =>
    makeOutline("square", [[-0.22, -0.22], [0.22, -0.22], [0.22, 0.22], [-0.22, 0.22]], 0.2, 0.6, BACK_CORNERS),
  circle: () => makeOutline("circle", [[0, 0]], 0.46, 0.56, BACK_CORNERS),
  hexagon: () => makeOutline("hexagon", hexCentres(0.35), 0.16, 0.58, [-120, -60, 60, 120]),
  // A stadium: two centres, so the sides are half circles.
  pill: () => makeOutline("pill", [[-0.29, 0], [0.29, 0]], 0.33, 0.56, BACK_CORNERS),
  // A TV stood on end.
  tablet: () =>
    makeOutline("tablet", [[-0.17, -0.26], [0.17, -0.26], [0.17, 0.26], [-0.17, 0.26]], 0.2, 0.58, BACK_CORNERS),
  // Flat on every side, flat on top.
  octagon: () => makeOutline("octagon", around(8, 0.37, 22.5), 0.12, 0.58, BACK_CORNERS),
  // A point on top, flat underneath.
  pentagon: () => makeOutline("pentagon", around(5, 0.37, 90), 0.15, 0.58, BACK_CORNERS),
  // A pentagon upside down: flat on top, a point underneath.
  shield: () => makeOutline("shield", around(5, 0.37, 270), 0.15, 0.58, BACK_CORNERS),
  // A square on its corner.
  diamond: () => makeOutline("diamond", around(4, 0.35, 0), 0.15, 0.58, [-160, -20, 20, 160]),
};

const cache = new Map<ShapeName, Outline>();

export function outlineOf(name: ShapeName): Outline {
  let o = cache.get(name);
  if (!o) {
    o = (OUTLINES[name] ?? OUTLINES.rectangle)();
    cache.set(name, o);
  }
  return o;
}

/** The glass's half extents, and the LED matrix's: whichever is bigger, a little over. */
export function glassOf(o: Outline) {
  return { hx: o.hx - INSET.glass, hy: o.hy - INSET.glass };
}

/** The head's reach past its body, in head units, and the room motion needs past that. */
const TRAVEL = {
  /** Up to the top of the bulb, or the collar alone. */
  antenna: 0.028 + HEAD.stem + HEAD.ball * 1.8,
  knob: 0.035,
  ear: 0.105,
  /** The bulb's glow, the highest hop (a click), the body stretching past it. */
  glow: 0.24,
  hop: 0.3,
  overshoot: 0.13,
  shadow: 0.22,
  /** A turn or a lean past the ears. */
  side: 0.12,
};

/** The resting head fills its box but for this inset, as a share of the box. */
const BOX_INSET = 0.05;

/**
 * Where a head sits, in CSS px. The element is a `box` × `box` square holding the head
 * at rest, centred and filling it; what draws it reaches past it by `pad*` on each
 * side — room for hops, the glow and the floor's shadow that takes no part in layout.
 * `cy` is the resting head's centre from the top of the drawn area; `unit` is one
 * head unit in px. `tight` drops the room for motion: for a still picture.
 */
export interface Frame {
  box: number;
  padTop: number;
  padBottom: number;
  padSide: number;
  unit: number;
  cy: number;
}

export function frameFor(o: Outline, antenna: boolean, box: number, tight = false): Frame {
  const top = antenna ? TRAVEL.antenna : TRAVEL.knob;
  const tall = 2 * o.hy + top;
  const wide = 2 * (o.earX + TRAVEL.ear);
  const inner = box * (1 - 2 * BOX_INSET);
  const unit = Math.min(inner / tall, inner / wide);
  const above = (box - tall * unit) / 2;
  const centreY = above + (o.hy + top) * unit;
  if (tight) return { box, padTop: 0, padBottom: 0, padSide: 0, unit, cy: centreY };
  const reachUp = (antenna ? TRAVEL.glow + TRAVEL.hop : TRAVEL.hop + TRAVEL.overshoot) * unit;
  const reachDown = centreY + (o.hy + TRAVEL.shadow) * unit;
  const reachSide = box / 2 + (o.earX + TRAVEL.ear + TRAVEL.side) * unit;
  const padTop = Math.ceil(Math.max(0, reachUp - above) + 1);
  const padBottom = Math.ceil(Math.max(0, reachDown - box) + 1);
  const padSide = Math.ceil(Math.max(0, reachSide - box) + 1);
  return { box, padTop, padBottom, padSide, unit, cy: padTop + centreY };
}
