/**
 * The head's motion. Ported from robot-heads (MIT, see LICENSE.robot-heads).
 *
 * Each state sets targets for a small rig — yaw, pitch, roll, a sway and a bob — that
 * springs chase, so a state switch always eases across. Jumps are scripted on top
 * (crouch, a parabola with an optional full turn, a landing squash), and the antenna is
 * a wobbly spring of its own, shaken by whatever the head does.
 *
 * The pose is in screen terms, as the rig thinks of it: a positive pitch looks up, a
 * positive yaw turns the face to its right (screen right), a positive roll tips the
 * head clockwise, `lift` is up and the pointer's `y` is down. `BotModel` turns that
 * into three.js rotations.
 *
 * The eyes are a rig of their own (`eyes.ts`): each state has an expression, an idle
 * head drifts through little moods, a nearby pointer catches its interest, a click
 * startles then delights it, and a new task gets a quick widen of the eyes.
 *
 * The acting (`acting.ts`) plays over all of it: every mood and every state's entrance
 * is a keyframed clip that moves the head and the eyes together, each state has beats
 * it plays again and again (a glance up from work, a nod while listening, emphasis
 * while talking), and `life` keeps it breathing and never quite still.
 */

import {
  antennaIntent,
  BEATS,
  blinksBetween,
  CHUNK_DONE,
  type Clip,
  duration,
  EMOTIONS,
  ENTRANCES,
  exprAt,
  life,
  sample,
} from "./acting";
import {
  blend,
  EXPRESSIONS,
  type Expression,
  type EyePair,
  EyeRig,
  nextIdleMood,
  STATE_EXPRESSION,
} from "./eyes";
import type { FaceParams, HeadState } from "./faces";

class Spring {
  x = 0;
  v = 0;
  constructor(x = 0) {
    this.x = x;
  }
  step(target: number, dt: number, freq: number, damping: number) {
    const w = freq * Math.PI * 2;
    this.v += (w * w * (target - this.x) - 2 * damping * w * this.v) * dt;
    this.x += this.v * dt;
  }
}

function rng(seed: number) {
  let a = Math.floor(seed * 4294967295) >>> 0 || 1;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
const easeInOut = (p: number) => (p < 0.5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2);

interface Jump {
  age: number;
  height: number;
  spin: number;
  lean: number;
  air: number;
  landed: boolean;
}

const CROUCH = 0.11;

/** Nothing playing: every channel at rest. */
const EMPTY: Clip = { expr: "neutral", keys: [{ t: 1 }] };

export interface HeadPose {
  yaw: number;
  pitch: number;
  roll: number;
  /* sideways and upward, in head widths */
  x: number;
  lift: number;
  /* scale about the bottom of the head */
  sx: number;
  sy: number;
  /* the antenna's lean, sideways and toward the viewer, radians */
  antennaX: number;
  antennaZ: number;
}

export class HeadMotion {
  state: HeadState;
  /* what the screen shows: the state, or a reaction over it */
  shown: HeadState;
  previous: HeadState;
  /* seconds since `shown` changed, and since the head appeared */
  switched = 10;
  age = 0;
  time = 0;
  since = 0;
  pose: HeadPose = { yaw: 0, pitch: 0, roll: 0, x: 0, lift: 0, sx: 1, sy: 1, antennaX: 0, antennaZ: 0 };
  face: FaceParams;
  /* the pointer, relative to the head's centre in CSS px, or null */
  pointer: { x: number; y: number } | null = null;

  private yaw = new Spring();
  private pitch = new Spring();
  private roll = new Spring();
  private sway = new Spring();
  private squash = new Spring();
  private antX = new Spring();
  private antZ = new Spring();
  private lastV = { roll: 0, pitch: 0, sway: 0 };
  private jump: Jump | null = null;
  private random: () => number;
  private lookAt = { yaw: 0, pitch: 0, x: 0, y: 0 };
  private nextLook = 0.6;
  private nextBlink = 1.5;
  private blinkAge = -1;
  private nextHop = 8;
  private nextSide = 4;
  private reactUntil = -1;
  private nextNod = 2.5;
  private eyes: EyeRig;
  private lookX = new Spring();
  private lookY = new Spring();
  /* the idle head's last little mood */
  private mood: Expression = "neutral";
  private nextMood = 3;
  private startleUntil = -1;
  /* the clip playing, how far in, and which way it is mirrored */
  private clip: { c: Clip; age: number; side: number } | null = null;
  private nextBeat = 2;
  private lifeSeed: number;
  /* what the clip and the breathing add to the lift and the squash this step */
  private acted = { lift: 0, squash: 0, tremble: 0 };
  /* recent clicks: three in quick succession and it has had enough */
  private pokes: number[] = [];
  /** 0–1: how hot it is running (anger), for the screen and the bulb to glow red. */
  heat = 0;
  /* what the eyes wear now, which way the act leans, for the antenna's mood */
  private wearing: Expression = "neutral";
  private actSide = 1;
  private nextFlick = 5;
  /* where the work is: the progress bar's last position, and the typing's tap */
  private lastWork = 0;
  private tap = 0;

  constructor(seed: number, state: HeadState) {
    this.random = rng(seed);
    this.state = this.shown = this.previous = state;
    this.eyes = new EyeRig(STATE_EXPRESSION[state]);
    this.face = { lookX: 0, lookY: 0, eyes: this.eyes.pair, blink: 0, time: 0, side: 1, seed };
    this.nextBlink = 1 + this.random() * 3;
    this.nextMood = 3 + this.random() * 5;
    this.lifeSeed = this.random();
    this.nextHop = 6 + this.random() * 6;
  }

  setState(s: HeadState) {
    if (s === this.state) return;
    this.state = s;
    this.since = 0;
    this.nextLook = 0;
    this.nextHop = this.time + (s === "happy" ? 0.2 : 3 + this.random() * 4);
    if (s === "happy") this.hop(0.22, 1);
    // Something new to do: the eyes widen for a moment, as if it noticed.
    if (s !== "sleeping" && s !== "idle") this.startleUntil = this.time + 0.28;
    const entrance = ENTRANCES[s];
    if (entrance) this.play(entrance, this.random() < 0.5 ? -1 : 1);
    const beat = BEATS[s];
    if (beat) this.nextBeat = this.time + (entrance ? duration(entrance) : 0) + beat.every[0];
  }

  /** Act out `c`, mirrored to the left with `side` −1. */
  play(c: Clip, side = 1) {
    this.clip = { c, age: 0, side };
  }

  /** A click: a hop with a full turn and a happy face. */
  poke() {
    this.pokes = [...this.pokes.filter((at) => this.time - at < 2.5), this.time];
    if (this.pokes.length >= 3 && EMOTIONS.angry) {
      // Enough poking.
      this.pokes = [];
      this.reactUntil = -1;
      this.play(EMOTIONS.angry, this.random() < 0.5 ? -1 : 1);
      return;
    }
    this.hop(0.24, this.random() < 0.5 ? 1 : -1, true);
    this.reactUntil = this.time + 1.6;
    this.startleUntil = this.time + 0.3;
  }

  /** Never leaves the floor: no hops, idle or happy or clicked (the sign-in page). */
  grounded = false;

  /** Hops only when poked: no hop with a spin from a mood on its own (idle, happy). Off on
   * the web; the phone's heads, small in headers and lists, turn it on for every head. */
  static calm = false;

  hop(height: number, spin: number, poked = false) {
    if (this.jump || this.grounded || (HeadMotion.calm && !poked)) return;
    this.jump = { age: 0, height, spin, lean: (this.random() - 0.5) * 0.3, air: 0.42 + height * 0.45, landed: false };
  }

  update(dt: number) {
    if (!(dt > 0)) return;
    /* steps of at most 1/60 s keep the springs stable on a slow frame: the stiffest,
       a perked-up antenna at ~4.4 Hz, has ω·dt ≈ 0.46, well inside what semi-implicit
       Euler holds */
    const steps = Math.max(1, Math.ceil(dt / (1 / 60)));
    for (let i = 0; i < steps; i++) this.step(dt / steps);
  }

  private step(dt: number) {
    this.time += dt;
    this.since += dt;
    this.age += dt;
    this.switched += dt;
    const t = this.time;
    const rand = this.random;

    const shown: HeadState = t < this.reactUntil ? "happy" : this.state;
    if (shown !== this.shown) {
      this.previous = this.shown;
      this.shown = shown;
      this.switched = 0;
    }

    /* the state's targets */
    let yaw = 0, pitch = 0, roll = 0, sway = 0, bob = Math.sin(t * 1.9) * 0.008;
    let lookX = 0, lookY = 0;
    let freq = 1.3, damping = 0.62;
    let shake = 0;
    const p = this.pointer;
    const follows = p && (this.state === "idle" || this.state === "listening" || this.state === "happy" || this.state === "speaking");

    if (t > this.nextLook) {
      this.lookAt = {
        yaw: (rand() - 0.5) * 0.75,
        pitch: (rand() - 0.5) * 0.24,
        x: 0,
        y: 0,
      };
      this.lookAt.x = clamp(Math.round(this.lookAt.yaw * 5), -2, 2);
      this.lookAt.y = rand() < 0.3 ? -1 : rand() < 0.2 ? 1 : 0;
      this.nextLook = t + 1.4 + rand() * 2.6;
    }

    this.tap = 0;
    switch (this.state) {
      case "idle":
        yaw = this.lookAt.yaw;
        pitch = this.lookAt.pitch;
        roll = -this.lookAt.yaw * 0.16;
        lookX = this.lookAt.x;
        lookY = this.lookAt.y;
        if (t > this.nextHop) {
          this.hop(0.15 + rand() * 0.07, rand() < 0.35 ? (rand() < 0.5 ? 1 : -1) : 0);
          this.nextHop = t + 7 + rand() * 7;
        }
        break;
      case "thinking": {
        if (t > this.nextSide) {
          this.face.side = -this.face.side;
          this.nextSide = t + 3 + rand() * 2;
          this.play(EMOTIONS.pondering!, this.face.side);
          this.nextBeat = this.nextSide;
        }
        const s = this.face.side;
        yaw = 0.24 * s + Math.sin(t * 0.9) * 0.05;
        pitch = 0.17 + Math.sin(t * 1.3) * 0.03;
        roll = -0.13 * s;
        freq = 0.9;
        break;
      }
      case "searching": {
        const ph = t * 1.6;
        yaw = Math.sin(ph) * 0.55;
        pitch = -0.04 + Math.sin(ph * 2) * 0.04;
        roll = Math.sin(ph) * -0.06;
        /* the eyes lead the head */
        lookX = clamp(Math.sin(ph + 0.4) * 3, -3, 3);
        freq = 2.2;
        damping = 0.8;
        break;
      }
      case "listening": {
        yaw = -0.14;
        pitch = 0.02;
        roll = 0.17;
        break;
      }
      case "speaking":
        yaw = Math.sin(t * 0.7) * 0.12;
        pitch = 0.03 + Math.sin(t * 6.3) * 0.025 * (0.5 + 0.5 * Math.sin(t * 2.1));
        roll = Math.sin(t * 0.9) * 0.05;
        bob += Math.abs(Math.sin(t * 6.3)) * 0.01;
        freq = 1.8;
        break;
      case "working": {
        /* Reading and typing, in step with the progress bar on the screen (one fill
           every 2.6 s, as `FACES.working` draws it): the eyes read three lines across
           and drop a line each time, the head following them; typing comes in bursts
           of quick nods; each time the bar fills, a satisfied nod. */
        const work = (this.since / 2.6) % 1;
        const line = (work * 3) % 1;
        const across = line < 0.85 ? -1.7 + 3.4 * easeInOut(line / 0.85) : 1.7 - 3.4 * ((line - 0.85) / 0.15);
        lookX = across;
        lookY = -0.3 + Math.floor(work * 3) * 0.45;
        yaw = across * 0.06 + Math.sin(t * 0.8) * 0.03;
        pitch = -0.16 - Math.floor(work * 3) * 0.02;
        roll = Math.sin(t * 0.5) * 0.04 - across * 0.015;
        const burst = Math.sin(t * 0.9 + 1) > -0.25 ? 1 : 0;
        this.tap = burst * Math.max(0, Math.sin(t * 12.5)) ** 3 * 0.03;
        bob += burst * Math.abs(Math.sin(t * 6.25)) * 0.008;
        if (work < this.lastWork && this.since > 1) {
          this.play(CHUNK_DONE, rand() < 0.5 ? -1 : 1);
          this.antX.v += (rand() < 0.5 ? -1 : 1) * 2.4;
        }
        this.lastWork = work;
        break;
      }
      case "happy":
        yaw = Math.sin(t * 2.2) * 0.18;
        roll = Math.sin(t * 4.4) * 0.12;
        pitch = 0.08;
        if (t > this.nextHop) {
          this.hop(0.17, rand() < 0.34 ? (rand() < 0.5 ? 1 : -1) : 0);
          this.nextHop = t + 1.05 + rand() * 0.4;
        }
        break;
      case "error": {
        /* in step with the face: a shake of the head while the eyes are X'd, then a
           droop with a sigh while they are sad */
        const cycle = this.since % 4.2;
        if (cycle < 1.6) {
          const c = Math.min(1, Math.max(0, (cycle - 0.15) / 1.1));
          shake = c > 0 && c < 1 ? Math.sin(c * Math.PI * 6) * 0.24 * (1 - c) : 0;
          pitch = -0.06;
          roll = -0.05;
        } else {
          const sigh = Math.sin(Math.min(1, (cycle - 1.6) / 1.2) * Math.PI);
          pitch = -0.24 + sigh * 0.05;
          roll = 0.08;
          yaw = -0.06;
          bob += sigh * 0.012;
        }
        freq = 1.6;
        break;
      }
      case "sleeping":
        pitch = -0.34;
        roll = 0.13;
        yaw = 0.06;
        bob = Math.sin(t * 1.15) * 0.016;
        freq = 0.55;
        damping = 0.9;
        if (t > this.nextNod) {
          this.pitch.v -= 0.5;
          this.nextNod = t + 5 + rand() * 4;
        }
        break;
    }

    /* a state's beats, and an idle head's moods: each one a clip */
    const beat = BEATS[this.state];
    if (beat && !this.clip && t > this.nextBeat && this.state !== "thinking") {
      this.play(beat.clip, rand() < 0.5 ? -1 : 1);
      this.nextBeat = t + duration(beat.clip) + beat.every[0] + rand() * (beat.every[1] - beat.every[0]);
    }
    if (this.state === "idle" && shown === "idle" && !follows && t > this.nextMood && !this.clip) {
      this.mood = nextIdleMood(rand, this.mood);
      const clip = EMOTIONS[this.mood];
      if (clip) this.play(clip, rand() < 0.5 ? -1 : 1);
      this.nextMood = t + (clip ? duration(clip) : 1) + 3.5 + rand() * 6;
      // A change of mood often comes with a blink.
      if (rand() < 0.5) this.nextBlink = t;
    }

    /* the clip: head and eyes together */
    let act = sample(EMPTY, 0);
    let side = 1;
    const expr: Expression = STATE_EXPRESSION[shown];
    let target: EyePair = EXPRESSIONS[expr];
    const playing = this.clip;
    if (playing) {
      const was = playing.age;
      playing.age += dt;
      side = playing.side;
      act = sample(playing.c, playing.age);
      if (blinksBetween(playing.c, was, playing.age)) this.blinkAge = 0;
      const wears = exprAt(playing.c, playing.age);
      this.actSide = side;
      let worn = EXPRESSIONS[wears];
      // A lopsided expression looks the way the head leans.
      if (side < 0) worn = [worn[1], worn[0]];
      target = blend(target, worn, Math.min(1, act.amount));
      if (playing.age >= duration(playing.c)) this.clip = null;
    } else if (expr === "pondering" && this.face.side < 0) {
      target = [target[1], target[0]];
    }
    // What the eyes wear, for the antenna's mood; a change of heart makes it boing.
    const wearing: Expression = playing && act.amount > 0.5 ? exprAt(playing.c, playing.age) : expr;
    if (wearing !== this.wearing) {
      this.antX.v += (rand() < 0.5 ? -1 : 1) * 1.2;
      this.antZ.v += wearing === "surprised" || wearing === "angry" ? -1.6 : 0.6;
      this.wearing = wearing;
    }
    const alive = life(this.state, t, this.lifeSeed);
    yaw += act.yaw * side + alive.yaw;
    pitch += act.pitch + alive.pitch;
    roll += act.roll * side + alive.roll;
    lookX += act.lookX * side;
    lookY += act.lookY;
    this.acted = { lift: act.lift, squash: act.squash + alive.squash, tremble: act.tremble };
    this.heat = act.heat;

    if (follows && p) {
      // A pointer close by catches its eye; right up close, it goes a little shy.
      const d = Math.hypot(p.x, p.y);
      if (d < 110) target = EXPRESSIONS.smile;
      else target = blend(target, EXPRESSIONS.attentive, clamp(1 - d / 520, 0, 1) * 0.7);
    }
    if (shown === "speaking") {
      // The eyes bob with the words.
      const lift = Math.max(0, Math.sin(t * 6.3)) * 0.35 * (0.5 + 0.5 * Math.sin(t * 2.1));
      target = target.map((e) => ({ ...e, h: e.h + lift, y: e.y - lift / 2 })) as EyePair;
    }
    if (t < this.startleUntil) target = EXPRESSIONS.surprised;
    this.eyes.update(target, dt, this.state === "sleeping" ? 0.5 : 1);

    if (follows && p) {
      yaw = clamp(p.x / 260, -1, 1) * 0.55;
      pitch = -clamp(p.y / 260, -1, 1) * 0.32;
      roll = -yaw * 0.12 + (this.state === "listening" ? 0.12 : 0);
      lookX = clamp(p.x / 120, -2.4, 2.4);
      lookY = clamp(p.y / 160, -1.4, 1.4);
    }

    this.yaw.step(yaw, dt, freq, damping);
    this.pitch.step(pitch, dt, freq, damping);
    this.roll.step(roll, dt, freq, damping);
    this.sway.step(sway, dt, 1.2, 0.7);

    /* the jump */
    let lift = 0, spin = 0, lean = 0;
    let squashTarget = 0;
    const j = this.jump;
    if (j) {
      j.age += dt;
      if (j.age < CROUCH) {
        squashTarget = 0.14;
      } else {
        const ap = (j.age - CROUCH) / j.air;
        if (ap < 1) {
          if (ap < 0.06 && this.squash.x > 0.05) {
            /* leaving the ground: spring up into a stretch, the antenna lagging */
            this.squash.v = -2.6;
            this.antZ.v -= 3;
          }
          lift = 4 * j.height * ap * (1 - ap);
          spin = j.spin * Math.PI * 2 * easeInOut(clamp(ap * 1.08, 0, 1));
          lean = j.lean * Math.sin(ap * Math.PI);
          squashTarget = ap < 0.5 ? -0.05 : 0;
        } else if (!j.landed) {
          j.landed = true;
          this.squash.v += 3.2;
          this.antX.v += (rand() < 0.5 ? -1 : 1) * (2.5 + rand() * 2);
          this.antZ.v += 3.5;
        } else if (j.age - CROUCH - j.air > 0.35) {
          this.jump = null;
        }
      }
    }
    this.squash.step(squashTarget + this.acted.squash, dt, 3.2, 0.32);

    /* blinks */
    if (t > this.nextBlink) {
      this.blinkAge = 0;
      this.nextBlink = t + 2.2 + rand() * 3.5;
      if (rand() < 0.2) this.nextBlink = t + 0.35;
    }
    let blink = 0;
    if (this.blinkAge >= 0) {
      this.blinkAge += dt;
      blink = Math.sin(clamp(this.blinkAge / 0.17, 0, 1) * Math.PI);
      if (this.blinkAge > 0.17) this.blinkAge = -1;
    }

    /* the antenna, pushed about by how the head accelerates */
    const rollAcc = (this.roll.v - this.lastV.roll) / dt;
    const pitchAcc = (this.pitch.v - this.lastV.pitch) / dt;
    const swayAcc = (this.sway.v - this.lastV.sway) / dt;
    this.lastV = { roll: this.roll.v, pitch: this.pitch.v, sway: this.sway.v };
    const aw = 2.3;
    this.antX.v -= (rollAcc * 0.05 + swayAcc * 0.3) * dt * 6;
    this.antZ.v -= pitchAcc * 0.05 * dt * 6;
    const tr = this.acted.tremble;
    if (tr > 0) {
      this.antX.v += Math.sin(t * 43) * tr * dt * 26;
      this.antZ.v += Math.sin(t * 37 + 1) * tr * dt * 16;
    }
    const intent = antennaIntent(this.state, this.wearing, t, this.actSide, this.lifeSeed);
    if (this.state === "idle" && t > this.nextFlick) {
      // Now and then, for no reason at all, a flick.
      this.antX.v += (rand() < 0.5 ? -1 : 1) * (1.4 + rand() * 1.6);
      this.nextFlick = t + 4 + rand() * 6;
    }
    this.antX.step(intent.x, dt, aw * intent.stiff, 0.09);
    this.antZ.step(intent.z, dt, aw * intent.stiff, 0.09);
    this.antX.x = clamp(this.antX.x, -0.7, 0.7);
    this.antZ.x = clamp(this.antZ.x, -0.7, 0.7);

    const sq = this.squash.x;
    this.pose = {
      yaw: this.yaw.x + spin + shake + tr * (Math.sin(t * 47) * 0.022 + Math.sin(t * 71 + 2) * 0.012),
      pitch: this.pitch.x + tr * Math.sin(t * 53 + 1) * 0.014 - this.tap,
      roll: this.roll.x + lean + tr * (Math.sin(t * 41 + 3) * 0.026 + Math.sin(t * 67) * 0.01),
      x: this.sway.x + tr * Math.sin(t * 59 + 4) * 0.01,
      lift: lift + bob + this.acted.lift,
      sx: 1 + sq * 0.55,
      sy: 1 - sq,
      antennaX: this.antX.x,
      antennaZ: this.antZ.x,
    };
    /* the eyes dart ahead of the head: quick, but never a jump */
    this.lookX.step(lookX, dt, 6.5, 0.78);
    this.lookY.step(lookY, dt, 6.5, 0.78);
    // A trembling head's eyes shudder with it.
    this.face.lookX = this.lookX.x + tr * Math.sin(t * 45 + 2) * 0.18;
    this.face.lookY = this.lookY.x;
    this.face.eyes = this.eyes.pair;
    this.face.blink = this.state === "sleeping" ? 0 : blink;
    this.face.time = this.since;
  }
}

/** The still pose of a state, for reduced motion and paused heads. */
export function restPose(state: HeadState): HeadPose {
  const base: HeadPose = { yaw: 0, pitch: 0, roll: 0, x: 0, lift: 0, sx: 1, sy: 1, antennaX: 0, antennaZ: 0 };
  switch (state) {
    case "thinking": return { ...base, yaw: 0.24, pitch: 0.17, roll: -0.13 };
    case "searching": return { ...base, yaw: 0.3, roll: -0.04 };
    case "listening": return { ...base, yaw: -0.14, pitch: 0.02, roll: 0.17 };
    case "working": return { ...base, pitch: -0.16 };
    case "happy": return { ...base, pitch: 0.08, roll: 0.06 };
    case "error": return { ...base, pitch: -0.06, roll: -0.05 };
    case "sleeping": return { ...base, pitch: -0.34, roll: 0.13, yaw: 0.06 };
    default: return { ...base, yaw: -0.18, pitch: 0.04, roll: 0.03 };
  }
}
