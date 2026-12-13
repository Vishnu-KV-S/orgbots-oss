/**
 * The head's eyes: two soft, independently shaped eyes on the LED matrix, with lids.
 *
 * An eye is a rounded block — its size, its place, how round it is — with a top lid that
 * comes down (and slants: inner corner down reads cross, outer down reads sad) and a
 * bottom lid that pushes up in an arc (a cheek: the happy squint). Every one of those
 * numbers is on a spring that overshoots a touch, so expressions melt into each other
 * instead of switching, and an eye's edge can sit between LEDs: a half-covered LED glows
 * at half brightness, so a lid slides smoothly down the matrix rather than a row at a
 * time.
 *
 * Expressions are pairs of eyes. A state has its own (focused while working, heavy-lidded
 * while thinking, soft while listening), and an idle head drifts through small ones of
 * its own accord — curious, sceptical, shy, sleepy, a little smile — each acted out by
 * the head as well (`acting.ts`), which is most of what makes it look alive.
 */

import type { HeadState } from "./faces";

export interface Eye {
  /** Offset from the eye's home, in cells (y down). */
  x: number;
  y: number;
  /** Size in cells. */
  w: number;
  h: number;
  /** 0 square … 1 as round as it can be. */
  round: number;
  /** How far the top lid has come down, as a share of the eye. */
  lid: number;
  /** The top lid's slant across the eye, in cells: + inner corner down (cross, intent),
   * − outer corner down (sad, soft). */
  slant: number;
  /** How far the bottom lid has pushed up, as a share: the cheek of a smile. */
  cheek: number;
}

/** Left and right, as the viewer sees them. */
export type EyePair = [Eye, Eye];

const NEUTRAL: Eye = { x: 0, y: 0, w: 4, h: 5, round: 0.3, lid: 0, slant: 0, cheek: 0 };

const eye = (e: Partial<Eye>): Eye => ({ ...NEUTRAL, ...e });
const both = (e: Partial<Eye>): EyePair => [eye(e), eye(e)];

export type Expression =
  | "neutral"
  | "curious"
  | "surprised"
  | "sceptical"
  | "smile"
  | "joy"
  | "sad"
  | "shy"
  | "sleepy"
  | "focused"
  | "determined"
  | "pondering"
  | "attentive"
  | "chatty"
  | "angry";

export const EXPRESSIONS: Record<Expression, EyePair> = {
  neutral: both({}),
  // One eye opens wide and lifts, the other narrows: "hm? what's that?"
  curious: [eye({ w: 4.2, h: 6, y: -0.6, round: 0.45 }), eye({ w: 3.6, h: 4, y: 0.5, lid: 0.1 })],
  surprised: both({ w: 4.4, h: 6.2, y: -0.5, round: 0.55 }),
  sceptical: [eye({ lid: 0.05 }), eye({ lid: 0.45, slant: 1.6, y: 0.3 })],
  smile: both({ cheek: 0.42, round: 0.5, y: -0.2 }),
  joy: both({ cheek: 0.62, round: 0.65, w: 4.2, y: -0.4 }),
  sad: both({ lid: 0.25, slant: -2, h: 4.6, y: 0.5, round: 0.4 }),
  shy: both({ cheek: 0.32, lid: 0.2, slant: -0.9, h: 4.4, y: 0.4, round: 0.45 }),
  sleepy: both({ lid: 0.58, slant: -0.6, round: 0.4 }),
  focused: both({ lid: 0.3, cheek: 0.15, slant: 0.9 }),
  determined: both({ lid: 0.36, slant: 1.7, cheek: 0.1 }),
  pondering: [eye({ lid: 0.42, slant: -0.5 }), eye({ lid: 0.52, slant: 0.5, h: 4.5 })],
  attentive: both({ w: 4.2, h: 5.6, slant: -0.6, round: 0.4, y: -0.3 }),
  chatty: both({ round: 0.4, y: -0.6 }),
  // Narrowed hard, inner corners pressed down, the cheeks tight under them.
  angry: both({ lid: 0.42, slant: 2.5, cheek: 0.2, w: 4.3, h: 4.8, y: 0.15, round: 0.25 }),
};

/** What each state looks like, before the idle moods and reactions on top. */
export const STATE_EXPRESSION: Record<HeadState, Expression> = {
  idle: "neutral",
  thinking: "pondering",
  searching: "focused",
  listening: "attentive",
  speaking: "chatty",
  working: "determined",
  happy: "joy",
  error: "sad",
  sleeping: "sleepy",
};

/** The little moods an idle head drifts through, and how often each comes up. */
const IDLE_MOODS: [Expression, number][] = [
  ["curious", 5],
  ["smile", 4],
  ["sceptical", 2],
  ["shy", 2],
  ["sleepy", 2],
  ["surprised", 1.5],
  ["sad", 0.6],
];

class Spring {
  x: number;
  v = 0;
  constructor(x: number) {
    this.x = x;
  }
  step(target: number, dt: number, freq: number, damping: number) {
    const w = freq * Math.PI * 2;
    this.v += (w * w * (target - this.x) - 2 * damping * w * this.v) * dt;
    this.x += this.v * dt;
  }
}

const KEYS = ["x", "y", "w", "h", "round", "lid", "slant", "cheek"] as const;

/**
 * Springs for both eyes, chasing an expression. `update` is given the expression's
 * target each frame plus what the moment adds — a blink, a squint of effort, a widen of
 * interest — and leaves the eyes to draw in `pair`.
 */
export class EyeRig {
  readonly pair: EyePair = [eye({}), eye({})];
  private springs = [0, 1].map(() => Object.fromEntries(KEYS.map((k) => [k, new Spring(NEUTRAL[k])]))) as Record<
    (typeof KEYS)[number],
    Spring
  >[];

  constructor(start: Expression) {
    const t = EXPRESSIONS[start];
    [0, 1].forEach((i) => KEYS.forEach((k) => (this.springs[i][k].x = t[i][k])));
  }

  update(target: EyePair, dt: number, lively: number) {
    for (const i of [0, 1]) {
      for (const k of KEYS) {
        // Size and place spring with a little overshoot; lids are quicker and settle.
        const lidLike = k === "lid" || k === "cheek" || k === "slant";
        this.springs[i][k].step(target[i][k], dt, lidLike ? 3.6 * lively : 2.8 * lively, lidLike ? 0.62 : 0.42);
        this.pair[i][k] = this.springs[i][k].x;
      }
    }
  }
}

/** Seeded randomness, so a row of heads does not emote in unison. */
export type Random = () => number;

/**
 * Picks the idle head's next little mood: weighted, never the same twice running.
 */
export function nextIdleMood(rand: Random, last: Expression): Expression {
  const options = IDLE_MOODS.filter(([e]) => e !== last);
  const total = options.reduce((s, [, w]) => s + w, 0);
  let r = rand() * total;
  for (const [e, w] of options) {
    r -= w;
    if (r <= 0) return e;
  }
  return options[0][0];
}


/** `a` and `b` mixed: for building a frame's target out of an expression and a reaction. */
export function blend(a: EyePair, b: EyePair, t: number): EyePair {
  return [0, 1].map((i) => {
    const out = { ...a[i] };
    for (const k of KEYS) out[k] = a[i][k] + (b[i][k] - a[i][k]) * t;
    return out;
  }) as EyePair;
}

// --- drawing ----------------------------------------------------------------------------

/** Each eye's home on the 22 × 14 face area: its centre, in cell units (y down). */
const HOME: [number, number][] = [
  [7, 7],
  [15, 7],
];

/** Supersamples per cell, along each axis. */
const SS = 4;

/**
 * Both eyes onto the matrix. `put` takes face-area cells and keeps the brighter value;
 * `look` moves both eyes (where it is looking), `blink` closes the lids toward a line
 * a little below the middle.
 */
export function drawEyes(
  put: (c: number, r: number, v: number) => void,
  pair: EyePair,
  look: { x: number; y: number },
  blink: number,
  bright = 1,
) {
  for (const i of [0, 1]) {
    const e = pair[i];
    const inner = i === 0 ? 1 : -1;
    const cx = HOME[i][0] + e.x + look.x;
    const cy = HOME[i][1] + e.y + look.y;
    const hw = Math.max(0.2, e.w / 2);
    const hh = Math.max(0.2, e.h / 2);
    const rr = Math.max(0, Math.min(1, e.round)) * Math.min(hw, hh);
    const top = cy - hh;
    const bottom = cy + hh;
    const lid = Math.max(e.lid, blink * 0.6);
    const cheek = Math.max(e.cheek, blink * 0.42);
    const c0 = Math.floor(cx - hw - 1);
    const c1 = Math.ceil(cx + hw + 1);
    const r0 = Math.floor(top - 1);
    const r1 = Math.ceil(bottom + 1);
    for (let r = r0; r <= r1; r++) {
      for (let c = c0; c <= c1; c++) {
        let hit = 0;
        for (let sy = 0; sy < SS; sy++) {
          const y = r + (sy + 0.5) / SS;
          for (let sx = 0; sx < SS; sx++) {
            const x = c + (sx + 0.5) / SS;
            const dx = x - cx;
            const dy = y - cy;
            // The rounded block.
            const qx = Math.abs(dx) - (hw - rr);
            const qy = Math.abs(dy) - (hh - rr);
            const out = Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - rr;
            if (out > 0) continue;
            const across = Math.max(-1, Math.min(1, dx / hw)) * inner;
            // The top lid: straight, slanted across the eye.
            if (y < top + lid * e.h + (e.slant * across) / 2) continue;
            // The bottom lid: an arc, highest in the middle, like a cheek.
            if (y > bottom - cheek * e.h * (1 - 0.55 * across * across)) continue;
            hit++;
          }
        }
        if (hit) put(c, r, (bright * hit) / (SS * SS));
      }
    }
  }
}
