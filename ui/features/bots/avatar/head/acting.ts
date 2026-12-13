/**
 * The head's acting: short keyframed performances that play over the motion rig, with
 * the eyes in them.
 *
 * Every emotion is a clip — a curious head dips, then tips into a tilt with a little
 * double-take; a sad one breathes in, then sighs down into a droop; a sleepy one nods
 * off and jerks awake — and each key sets the head (turn, nod, tilt, lift, squash) and
 * the eyes (where they look, how strongly they wear the clip's expression) together,
 * with blinks on the beat. That is what keeps the eyes and the head in sync: they are
 * one performance, not two animations that happen to overlap.
 *
 * Keys ease into each other (smootherstep), and a clip starts and ends at rest, so it
 * blends into whatever the springs were doing. Turns, tilts and glances are mirrored by
 * `side`, so a head can act to the left or to the right. On top, `life` is the small
 * motion a living thing never stops making: breathing and an unsettled weight.
 */

import type { Expression } from "./eyes";
import type { HeadState } from "./faces";

/** What a clip moves. Angles in radians (pitch + looks up), lift in head units,
 * squash + squashes and − stretches, look in LED cells, amount 0–1 of the expression,
 * tremble 0–1 of a fast shudder (straight onto the pose, past the springs, which would
 * smooth it away), heat 0–1 of the screen and the bulb glowing red. */
const CHANNELS = ["yaw", "pitch", "roll", "lift", "squash", "lookX", "lookY", "amount", "tremble", "heat"] as const;
type Channel = (typeof CHANNELS)[number];

export type Key = { t: number } & Partial<Record<Channel, number>>;

export interface Clip {
  /** The expression the eyes wear, as strongly as `amount` says. */
  expr: Expression;
  keys: Key[];
  /** Blinks, at these seconds. */
  blinks?: number[];
  /** Partway through, the eyes change expression (a sleepy head jerking awake). */
  swap?: { at: number; expr: Expression };
}

export type Sample = Record<Channel, number>;

const REST: Sample = {
  yaw: 0,
  pitch: 0,
  roll: 0,
  lift: 0,
  squash: 0,
  lookX: 0,
  lookY: 0,
  amount: 0,
  tremble: 0,
  heat: 0,
};

export const duration = (c: Clip) => c.keys[c.keys.length - 1].t;

const ease = (x: number) => x * x * x * (x * (x * 6 - 15) + 10);

/** The clip at `age` seconds: each channel eased between the keys that set it. */
export function sample(c: Clip, age: number): Sample {
  const out = { ...REST };
  for (const ch of CHANNELS) {
    // The channel's own keys, with the clip's start and end at rest.
    let prev: [number, number] = [0, 0];
    let next: [number, number] | null = null;
    for (const k of c.keys) {
      const v = k[ch];
      if (v === undefined && k !== c.keys[c.keys.length - 1]) continue;
      const point: [number, number] = [k.t, v ?? 0];
      if (k.t <= age) prev = point;
      else {
        next = point;
        break;
      }
    }
    if (!next) {
      out[ch] = age >= duration(c) ? 0 : prev[1];
      continue;
    }
    const span = next[0] - prev[0];
    const p = span > 0 ? ease(Math.min(1, Math.max(0, (age - prev[0]) / span))) : 1;
    out[ch] = prev[1] + (next[1] - prev[1]) * p;
  }
  return out;
}

/** The expression a clip's eyes wear at `age`. */
export const exprAt = (c: Clip, age: number): Expression => (c.swap && age >= c.swap.at ? c.swap.expr : c.expr);

/** Blinks that fall between two ages, so a frame never misses one. */
export const blinksBetween = (c: Clip, from: number, to: number) =>
  (c.blinks ?? []).some((b) => b > from && b <= to);

// --- the emotions ---------------------------------------------------------------------

export const EMOTIONS: Partial<Record<Expression, Clip>> = {
  // A dip of anticipation, a tip into a tilt, a little double-take, a hold.
  curious: {
    expr: "curious",
    keys: [
      { t: 0.18, pitch: -0.05, squash: 0.05, amount: 0.3, lookX: 1 },
      { t: 0.45, yaw: 0.1, pitch: 0.1, roll: 0.3, lift: 0.02, squash: -0.03, amount: 1, lookX: 1.6, lookY: -0.5 },
      { t: 0.72, roll: 0.19, pitch: 0.06 },
      { t: 1.0, roll: 0.32, pitch: 0.09, lift: 0, squash: 0 },
      { t: 1.9, yaw: 0.08, roll: 0.28, amount: 1, lookX: 1.2, lookY: -0.4 },
      { t: 2.4 },
    ],
    blinks: [0.66],
  },
  // A recoil up and back that stretches the head, a settle with an overshoot.
  surprised: {
    expr: "surprised",
    keys: [
      { t: 0.08, pitch: 0.2, lift: 0.05, squash: -0.12, amount: 1, lookY: -0.6 },
      { t: 0.3, pitch: 0.1, lift: 0.01, squash: 0.05 },
      { t: 0.55, pitch: 0.15, lift: 0.015, squash: -0.01, amount: 1 },
      { t: 1.3 },
    ],
    blinks: [1.0],
  },
  // A slow lean back and away, a sideways look, a "hmm" nod.
  sceptical: {
    expr: "sceptical",
    keys: [
      { t: 0.4, yaw: -0.18, pitch: 0.05, roll: -0.14, amount: 1, lookX: -1.3 },
      { t: 1.0, yaw: -0.2, pitch: 0.05, roll: -0.15 },
      { t: 1.2, pitch: -0.03 },
      { t: 1.45, pitch: 0.05 },
      { t: 2.2, yaw: -0.17, roll: -0.13, amount: 1, lookX: -1.1 },
      { t: 2.7 },
    ],
  },
  // A little squash and bounce, then a happy sway.
  smile: {
    expr: "smile",
    keys: [
      { t: 0.12, squash: 0.07, amount: 0.6 },
      { t: 0.3, squash: -0.04, lift: 0.03, roll: 0.08, amount: 1 },
      { t: 0.7, roll: -0.06, lift: 0, squash: 0 },
      { t: 1.1, roll: 0.06 },
      { t: 1.6, roll: 0, amount: 1 },
      { t: 2.0 },
    ],
  },
  // Bouncy wiggles, side to side.
  joy: {
    expr: "joy",
    keys: [
      { t: 0.1, squash: 0.1, amount: 1 },
      { t: 0.3, lift: 0.08, squash: -0.08, roll: 0.14 },
      { t: 0.5, lift: 0, squash: 0.08, roll: -0.14 },
      { t: 0.7, lift: 0.07, squash: -0.06, roll: 0.12 },
      { t: 0.9, lift: 0, squash: 0.05, roll: -0.1 },
      { t: 1.3, roll: 0.05, squash: 0, amount: 1 },
      { t: 1.8 },
    ],
  },
  // A breath in, then a sigh down into a droop, eyes on the floor.
  sad: {
    expr: "sad",
    keys: [
      { t: 0.35, lift: 0.015, pitch: 0.04, squash: -0.03, amount: 0.4 },
      { t: 1.25, pitch: -0.3, roll: 0.1, lift: -0.01, squash: 0.04, amount: 1, lookX: -0.6, lookY: 0.8 },
      { t: 2.5, pitch: -0.28, roll: 0.09, squash: 0.03, amount: 1, lookY: 0.7 },
      { t: 3.2 },
    ],
    blinks: [1.7],
  },
  // Turns away and down, peeks back, turns away again.
  shy: {
    expr: "shy",
    keys: [
      { t: 0.28, yaw: -0.38, pitch: -0.15, roll: 0.12, amount: 1, lookX: -2, lookY: 0.6 },
      { t: 0.9, yaw: -0.36, pitch: -0.14 },
      { t: 1.2, yaw: -0.12, pitch: -0.08, lookX: 0.8, lookY: 0.2 },
      { t: 1.55, yaw: -0.36, pitch: -0.15, lookX: -2, lookY: 0.6 },
      { t: 2.3, yaw: -0.33, amount: 1 },
      { t: 2.8 },
    ],
    blinks: [1.12],
  },
  // Nods off by degrees, then jerks awake, eyes wide.
  sleepy: {
    expr: "sleepy",
    keys: [
      { t: 0.6, pitch: -0.12, amount: 0.6 },
      { t: 1.6, pitch: -0.28, roll: 0.1, amount: 1, lookY: 0.6 },
      { t: 1.95, pitch: -0.33, roll: 0.12 },
      { t: 2.1, pitch: 0.07, roll: 0, lift: 0.035, squash: -0.06, lookY: -0.4 },
      { t: 2.45, pitch: 0.01, lift: 0, squash: 0 },
      { t: 3.0 },
    ],
    swap: { at: 2.02, expr: "surprised" },
    blinks: [2.5],
  },
  // A lean in and a firm nod: on it.
  determined: {
    expr: "determined",
    keys: [
      { t: 0.25, pitch: -0.13, squash: 0.04, amount: 1 },
      { t: 0.45, pitch: -0.04 },
      { t: 0.65, pitch: -0.13, squash: 0 },
      { t: 1.5 },
    ],
  },
  // Leans in and holds very still.
  focused: {
    expr: "focused",
    keys: [{ t: 0.4, pitch: -0.07, yaw: 0.05, amount: 1 }, { t: 1.6, pitch: -0.07, amount: 1 }, { t: 2.0 }],
  },
  // Eyes up and aside, a slow tilt, a "hmm" nod.
  pondering: {
    expr: "pondering",
    keys: [
      { t: 0.5, yaw: 0.2, pitch: 0.15, roll: -0.12, amount: 1, lookX: 1.5, lookY: -1 },
      { t: 1.2, roll: -0.18 },
      { t: 1.55, pitch: 0.07 },
      { t: 1.85, pitch: 0.15 },
      { t: 2.6 },
    ],
    blinks: [1.5],
  },
  // A tilt in, a nod: "go on".
  attentive: {
    expr: "attentive",
    keys: [
      { t: 0.3, roll: 0.18, pitch: -0.03, amount: 1 },
      { t: 0.75, pitch: 0.05 },
      { t: 1.05, pitch: -0.04 },
      { t: 1.8 },
    ],
  },
  // The slow boil: a glare, then it swells up trembling harder and hotter, then lets it
  // out in a huff that squashes it down, and glares on while it cools.
  angry: {
    expr: "angry",
    keys: [
      { t: 0.25, pitch: -0.12, squash: 0.08, amount: 1, lookY: 0.3, tremble: 0, heat: 0 },
      { t: 0.55, pitch: -0.1, squash: 0.05, tremble: 0.15, heat: 0.15 },
      { t: 1.0, pitch: 0.02, lift: 0.025, squash: -0.05, tremble: 0.45, heat: 0.5 },
      { t: 1.6, pitch: 0.08, lift: 0.07, squash: -0.12, tremble: 1, heat: 1, lookY: -0.2 },
      { t: 1.78, pitch: -0.14, lift: 0, squash: 0.14, tremble: 0.35, heat: 0.9, lookY: 0.4 },
      { t: 2.0, pitch: -0.08, squash: 0.02, tremble: 0.1 },
      { t: 2.6, pitch: -0.07, squash: 0, tremble: 0, heat: 0.35, amount: 1 },
      { t: 3.2 },
    ],
  },
  // A beat of emphasis: the eyes lift with the head, then the head comes down on it.
  chatty: {
    expr: "chatty",
    keys: [
      { t: 0.12, pitch: 0.1, lift: 0.02, amount: 1, lookY: -0.4 },
      { t: 0.35, pitch: -0.06, lift: 0 },
      { t: 0.6, pitch: 0.02 },
      { t: 1.0 },
    ],
  },
};

// --- the states -----------------------------------------------------------------------

/** What a head does as it takes up a state. */
export const ENTRANCES: Partial<Record<HeadState, Clip>> = {
  thinking: EMOTIONS.pondering,
  // A quick look both ways before it starts searching.
  searching: {
    expr: "focused",
    keys: [
      { t: 0.22, yaw: 0.42, amount: 1, lookX: 3 },
      { t: 0.55, yaw: -0.42, lookX: -3 },
      { t: 0.85 },
    ],
  },
  listening: EMOTIONS.attentive,
  // A breath in before it talks.
  speaking: {
    expr: "chatty",
    keys: [
      { t: 0.2, lift: 0.03, pitch: 0.06, squash: -0.05, amount: 1 },
      { t: 0.45 },
    ],
  },
  working: EMOTIONS.determined,
  happy: EMOTIONS.joy,
  // A start back, then the X eyes and the shake.
  error: {
    expr: "surprised",
    keys: [
      { t: 0.1, pitch: 0.18, lift: 0.04, squash: -0.1, amount: 1 },
      { t: 0.4 },
    ],
  },
  // A yawn: a stretch up with the eyes squeezed, then it settles.
  sleeping: {
    expr: "joy",
    keys: [
      { t: 0.5, pitch: 0.2, lift: 0.03, squash: -0.08, amount: 1 },
      { t: 1.1, pitch: 0.16, lift: 0.025, squash: -0.06 },
      { t: 1.6, pitch: -0.1, lift: 0, squash: 0.03, amount: 0 },
      { t: 2.0 },
    ],
  },
  // Back to idle: a little shake-off and a smile.
  idle: EMOTIONS.smile,
};

/** What a head does again and again while a state lasts: the clip, and the seconds
 * between plays. Idle drifts through moods instead (`eyes.ts`). */
export const BEATS: Partial<Record<HeadState, { clip: Clip; every: [number, number] }>> = {
  thinking: { clip: EMOTIONS.pondering!, every: [3, 5] },
  // Checks in on you now and then, then back to the job.
  working: {
    clip: {
      expr: "attentive",
      keys: [
        { t: 0.3, pitch: 0.15, amount: 0.8, lookY: -2 },
        { t: 1.0, pitch: 0.14, lookY: -1.8 },
        { t: 1.35 },
      ],
      blinks: [1.05],
    },
    every: [5, 8],
  },
  speaking: { clip: EMOTIONS.chatty!, every: [1.4, 2.6] },
  listening: { clip: EMOTIONS.attentive!, every: [2.2, 4] },
  happy: { clip: EMOTIONS.joy!, every: [2.2, 3.2] },
  // Every so often, a sleeper stirs.
  sleeping: {
    clip: {
      expr: "sleepy",
      keys: [
        { t: 0.4, roll: 0.06, lift: 0.01, amount: 1 },
        { t: 0.9, roll: -0.03 },
        { t: 1.4 },
      ],
    },
    every: [7, 12],
  },
};

/** How restless a head is in each state: the size of its unsettled weight. */
const RESTLESS: Record<HeadState, number> = {
  idle: 1,
  thinking: 0.7,
  searching: 0.5,
  listening: 0.8,
  speaking: 1.1,
  working: 0.5,
  happy: 1.4,
  error: 0.6,
  sleeping: 0.35,
};

/** Smooth noise from a few incommensurate sines, around zero. */
const drift = (x: number) => 0.5 * Math.sin(x * 1.13) + 0.3 * Math.sin(x * 2.37 + 1.7) + 0.2 * Math.sin(x * 4.21 + 4.4);

/** The motion a living thing never stops making, for state `s` at time `t`. */
export function life(s: HeadState, t: number, seed: number) {
  const k = RESTLESS[s];
  const asleep = s === "sleeping";
  // Breathing: slower and deeper asleep.
  const breath = Math.sin(t * Math.PI * 2 * (asleep ? 0.18 : 0.27) + seed * 9);
  const o = seed * 40;
  return {
    yaw: drift(t * 0.43 + o) * 0.035 * k,
    pitch: drift(t * 0.37 + o + 11) * 0.022 * k + breath * (asleep ? 0.02 : 0.008),
    roll: drift(t * 0.31 + o + 23) * 0.025 * k,
    squash: -breath * (asleep ? 0.022 : 0.01),
  };
}

/** A piece of work done (the progress bar filled): a satisfied nod, a blink, a smile. */
export const CHUNK_DONE: Clip = {
  expr: "smile",
  keys: [
    { t: 0.12, pitch: 0.08, lift: 0.015, squash: -0.03, amount: 1 },
    { t: 0.3, pitch: -0.1, lift: 0, squash: 0.05 },
    { t: 0.5, pitch: -0.02, squash: 0, amount: 1 },
    { t: 0.9 },
  ],
  blinks: [0.3],
};

// --- the antenna ----------------------------------------------------------------------

/**
 * Where the antenna wants to point, as a lean sideways and toward the viewer
 * (radians), and how stiffly it holds there. It still whips on its spring about that
 * point, so a change of heart arrives with a boing; this is just its mood.
 */
export interface AntennaIntent {
  x: number;
  z: number;
  /** Multiplies the spring's frequency: perked up is stiff, drooping is limp. */
  stiff: number;
}

const ANTENNA: Partial<Record<Expression, AntennaIntent>> = {
  sad: { x: 0.12, z: 0.5, stiff: 0.6 },
  sleepy: { x: 0.1, z: 0.42, stiff: 0.55 },
  shy: { x: -0.18, z: 0.22, stiff: 0.8 },
  curious: { x: 0.28, z: -0.05, stiff: 1.1 },
  surprised: { x: 0, z: -0.08, stiff: 1.8 },
  attentive: { x: 0, z: -0.1, stiff: 1.4 },
  determined: { x: 0, z: 0.12, stiff: 1.2 },
  focused: { x: 0, z: 0.1, stiff: 1.2 },
  angry: { x: 0, z: -0.04, stiff: 1.9 },
  sceptical: { x: -0.16, z: 0, stiff: 1 },
};

/** The antenna's mood: from what the eyes wear and what the head is doing. */
export function antennaIntent(state: HeadState, wearing: Expression, t: number, side: number, seed: number): AntennaIntent {
  const base = ANTENNA[wearing] ?? { x: 0, z: 0, stiff: 1 };
  let { x, z } = base;
  x *= side;
  switch (state) {
    case "searching":
      // A radar, sweeping just behind the head.
      x += Math.sin(t * 1.6 - 0.5) * 0.32;
      break;
    case "thinking":
      // Slow circles while it works something out.
      x += Math.sin(t * 2.2) * 0.18;
      z += Math.cos(t * 2.2) * 0.14;
      break;
    case "happy":
      // A happy wiggle.
      x += Math.sin(t * 9) * 0.22;
      break;
    case "sleeping":
      x += 0.15;
      z += 0.55;
      break;
    case "working":
      // Bobbing with the typing.
      z += Math.max(0, Math.sin(t * 6.5)) * 0.08;
      break;
  }
  // A breeze that never quite stops.
  x += drift(t * 0.7 + seed * 30) * 0.07;
  z += drift(t * 0.53 + seed * 30 + 7) * 0.05;
  return { x, z, stiff: base.stiff * (state === "sleeping" ? 0.55 : 1) };
}
