/**
 * The web app's robot heads, for the phone.
 *
 * This is not a copy: it imports `BotScene` — camera, studio lighting and `BotModel` —
 * straight from `ui/features/bots/avatar`, and `build.mjs` bundles it into one HTML
 * file the Flutter app ships as an asset and shows in a web view. A bot on the phone is
 * the same code, the same heads, faces, moods and materials as in the browser.
 *
 * The page is driven from Dart through `window.orgbots`:
 *
 *   show({ appearance, mood, framing, seed, poke, act }) the live, animated head
 *   snapshot({ id, appearance, mood, framing, size })   render once, reply with a PNG
 *   clip({ id, appearance, mood, seed, size, frames, fps, cols })
 *                                         record the head's real animation on a fixed
 *                                         clock, frame by frame, into one sheet (PNG)
 *
 * (or, inside an iframe, as `{ call, arg }` messages from the parent page), and answers
 * on the `Bot3D` channel (`window.Bot3D.postMessage`, which webview_flutter
 * injects) or, inside an iframe, `parent.postMessage`:
 *
 *   { type: "ready", webgl }   { type: "snapshot", id, data }   { type: "clip", id, data }
 *   { type: "error", message }
 */

import { Canvas, advance, useThree } from "@react-three/fiber";
import { useEffect, useState } from "react";
import { frameFor, outlineOf } from "../../../ui/features/bots/avatar/head/outline";
import { createRoot } from "react-dom/client";
import type * as THREE from "three";
import type { Appearance } from "../../../ui/features/bots/avatar/appearance";
import { appearanceFor } from "../../../ui/features/bots/avatar/appearance";
import type { Expression } from "../../../ui/features/bots/avatar/head/eyes";
import type { Mood } from "../../../ui/features/bots/avatar/mood";
import { BotFace, BotScene, BotStage, toneMap } from "../../../ui/features/bots/avatar/Stage";
import { HeadMotion } from "../../../ui/features/bots/avatar/head/motion";

// On the phone a head stays on the floor: no hop and spin of its own in a header or a
// list, only when a big one is tapped.
HeadMotion.calm = true;

interface Show {
  appearance?: Partial<Appearance>;
  mood?: Mood;
  /** `head`: an avatar — no antenna stem or shadow, the head filling the view. */
  framing?: "full" | "head";
  seed?: string;
  /** Counts up with each tap on the head: it flinches and looks at you. */
  poke?: number;
  /** A feeling to act out over whatever it is doing; `n` counts up to replay it. */
  act?: { expr: Expression; n: number } | null;
}

interface Snapshot extends Show {
  id: string;
  /** Pixels on a side. */
  size?: number;
  /** Set for a clip: this many frames at `fps`, laid `cols` across one sheet. */
  frames?: number;
  /** Where the head looks: a point relative to its centre, in px (y down). */
  gaze?: { x: number; y: number };
  fps?: number;
  cols?: number;
}

/** A live head in a list, at a box the app lays out: its place on the page in CSS px
 * (the web view covers the list one to one), size, look and mood. */
interface Seat {
  id: string;
  x: number;
  y: number;
  size: number;
  appearance?: Partial<Appearance>;
  seed?: string;
  mood?: Mood;
}

type Message =
  | { type: "ready"; webgl: boolean }
  | { type: "snapshot"; id: string; data: string }
  | { type: "clip"; id: string; data: string }
  | { type: "error"; message: string; id?: string }
  | { type: "seated"; n: number }
  | { type: "lost" };

function post(message: Message) {
  const text = JSON.stringify(message);
  const channel = (window as unknown as { Bot3D?: { postMessage: (m: string) => void } }).Bot3D;
  if (channel) channel.postMessage(text);
  else if (window.parent !== window) window.parent.postMessage(text, "*");
}

const look = (show: Show): Appearance =>
  appearanceFor({ id: show.seed ?? "bot", appearance: show.appearance ?? {} });

const phaseOf = (seed = "") => {
  let h = 0;
  for (let i = 0; i < seed.length; i++) h = (h * 31 + seed.charCodeAt(i)) % 1000;
  return h / 1000;
};

/** The head's frame in a `w` × `h` view: a `fill` share of it, centred, with the
 * rest of the view as room for hops and the glow. */
function frameIn(look: Appearance, compact: boolean, w: number, h: number, fill: number) {
  const box = Math.round(Math.min(w, h) * fill);
  const f = frameFor(outlineOf(look.shape), !compact, box, true);
  const padSide = (w - box) / 2;
  const padTop = (h - box) / 2;
  return { ...f, padSide, padTop, padBottom: h - box - padTop, cy: padTop + f.cy };
}

function useViewSize() {
  const [size, setSize] = useState(() => ({ w: window.innerWidth, h: window.innerHeight }));
  useEffect(() => {
    const on = () => setSize({ w: window.innerWidth, h: window.innerHeight });
    window.addEventListener("resize", on);
    return () => window.removeEventListener("resize", on);
  }, []);
  return size;
}

function webglAvailable(): boolean {
  try {
    const canvas = document.createElement("canvas");
    return Boolean(canvas.getContext("webgl2") ?? canvas.getContext("webgl"));
  } catch {
    return false;
  }
}

// --- state the Dart side sets -------------------------------------------------------

let setLive: (show: Show) => void = () => undefined;
let setSeatList: (seats: Seat[]) => void = () => undefined;
const queue: Snapshot[] = [];
/** Set once the snapshot canvas is mounted; until then requests just queue. */
let setShot: ((shot: Snapshot | null) => void) | null = null;
let shooting = false;

function nextShot() {
  if (shooting || !setShot) return;
  const shot = queue.shift();
  if (!shot) return setShot(null);
  shooting = true;
  setShot(shot);
}

// --- the head turning with the phone -------------------------------------------------

/** The head on a loose spring behind the phone, like a head on a neck: where the phone
 * has turned it to (`target`, a fraction of the phone's own turn), the head on its way
 * there, and the phone's spin (`rate`), whose inertia makes the head lag a quick turn,
 * then swing through and settle. All added to the head's own animation, which goes on. */
const turning = {
  target: [0, 0, 0] as [number, number, number],
  angle: [0, 0, 0] as [number, number, number],
  speed: [0, 0, 0] as [number, number, number],
  rate: [0, 0, 0] as [number, number, number],
  rateAt: 0,
};
/** Soft and lightly damped: heavy, with a swing (about 0.4 of critical damping). */
const SPRING = { k: 26, c: 4.2, inertia: 1.6 };

/** A knock from shaking the phone: when, how hard, and the face it pulls. */
const dizzy = { at: -100, strength: 0 };
let actOut: ((expr: Expression) => void) | null = null;

const now = () => performance.now() / 1000;

function turnStep(dt: number): readonly [number, number, number] {
  // The phone's spin counts while it is fresh: a message every frame or so.
  const spinning = now() - turning.rateAt < 0.1;
  // In steps small enough to stay steady after a dropped frame.
  let left = Math.min(dt, 0.1);
  while (left > 0) {
    const h = Math.min(left, 1 / 120);
    for (let i = 0; i < 3; i++) {
      const lag = spinning ? -SPRING.inertia * turning.rate[i] : 0;
      const pull = SPRING.k * (turning.target[i] - turning.angle[i]) - SPRING.c * turning.speed[i] + lag;
      turning.speed[i] += pull * h;
      turning.angle[i] += turning.speed[i] * h;
    }
    left -= h;
  }
  // After a knock: the woozy circling of a head that is seeing stars, dying away.
  const t = now() - dizzy.at;
  if (t > 5) return turning.angle;
  const fade = dizzy.strength * Math.exp(-t / 1.4);
  return [
    turning.angle[0] + 0.2 * fade * Math.sin(t * 4.4),
    turning.angle[1] + 0.12 * fade * Math.sin(t * 2.2 + 1),
    turning.angle[2] + 0.17 * fade * Math.cos(t * 4.4),
  ];
}

const api = {
  /** The phone's turn since the call began (x, y, z) and its spin now (rx, ry, rz), in
   * radians and radians a second about the screen's axes. */
  tilt: (t: { x: number; y: number; z: number; rx?: number; ry?: number; rz?: number }) => {
    // A fraction of the phone's turn, within what a neck would do.
    const clamp = (v: number, m: number) => Math.min(m, Math.max(-m, v));
    turning.target = [clamp(t.x * 0.45, 0.3), clamp(t.y * 0.45, 0.45), clamp(t.z * 0.45, 0.2)];
    turning.rate = [t.rx ?? 0, t.ry ?? 0, t.rz ?? 0];
    turning.rateAt = now();
  },
  /** The phone was shaken: the head is knocked about and left with a headache —
   * surprise, a dazed droop while it sways, then a sore, sorry look. */
  shake: (s: { strength: number }) => {
    if (now() - dizzy.at < 2.5) return;
    const k = Math.min(1, Math.max(0.35, s.strength));
    dizzy.at = now();
    dizzy.strength = k;
    const side = () => (Math.random() < 0.5 ? -1 : 1);
    turning.speed[1] += side() * 7 * k;
    turning.speed[0] += 3.5 * k;
    turning.speed[2] += side() * 5 * k;
    actOut?.("surprised");
    setTimeout(() => actOut?.("sleepy"), 420);
    setTimeout(() => actOut?.("sad"), 1900);
  },
  /** Live heads for a list: every one drawn by one canvas (the web app's `BotStage`),
   * each at its box — one WebGL context however many bots are on screen. */
  seats: (seats: Seat[]) => setSeatList(seats),
  show: (show: Show) => setLive(show),
  snapshot: (shot: Snapshot) => {
    queue.push(shot);
    nextShot();
  },
  clip: (clip: Snapshot) => {
    queue.push({ ...clip, frames: clip.frames ?? 80, fps: clip.fps ?? 24, cols: clip.cols ?? 10 });
    nextShot();
  },
};
(window as unknown as { orgbots: typeof api }).orgbots = api;

// Inside an iframe (the app's web build) the same calls arrive as messages.
window.addEventListener("message", (event) => {
  if (event.source !== window.parent || typeof event.data !== "string") return;
  try {
    const { call, arg } = JSON.parse(event.data) as { call: keyof typeof api; arg: never };
    if (call in api) api[call](arg);
  } catch {
    /* not ours */
  }
});

// --- the live bot ---------------------------------------------------------------------

function Live() {
  const [show, setShow] = useState<Show | null>(() => {
    // `#<json>` lets a page be opened already showing a bot, with no round trip.
    try {
      return location.hash.length > 1 ? (JSON.parse(decodeURIComponent(location.hash.slice(1))) as Show) : null;
    } catch {
      return null;
    }
  });
  const { w, h } = useViewSize();
  useEffect(() => {
    setLive = setShow;
    // A feeling played on the live head from here (the headache after a shake).
    actOut = (expr) => setShow((s) => (s ? { ...s, act: { expr, n: (s.act?.n ?? 0) + 1 } } : s));
    return () => {
      actOut = null;
    };
  }, []);
  if (!show) return null;
  const head = show.framing === "head";
  const a = look(show);
  return (
    <Canvas
      orthographic
      style={{ position: "fixed", inset: 0 }}
      dpr={[1, 2]}
      gl={{ antialias: true, alpha: true, powerPreference: "high-performance" }}
      onCreated={({ gl }) => toneMap(gl)}
    >
      <BotScene
        appearance={a}
        mood={show.mood ?? "idle"}
        frame={frameIn(a, head, w, h, head ? 0.8 : 0.62)}
        compact={head}
        seed={phaseOf(show.seed)}
        poke={show.poke}
        act={show.act}
        turn={turnStep}
      />
    </Canvas>
  );
}

// --- a list's live heads ---------------------------------------------------------------

let seatings = 0;

function Seats() {
  const [seats, setSeats] = useState<Seat[]>([]);
  // Once built, the stage stays: tearing its canvas down for an empty list and building
  // it again (a new context, shaders compiled anew) is what would flash heads blank.
  const [built, setBuilt] = useState(false);
  useEffect(() => {
    setSeatList = (next) => {
      setSeats(next);
      if (next.length > 0) setBuilt(true);
      // Two frames on, the heads are drawn where they now are: the app may show them.
      const n = ++seatings;
      requestAnimationFrame(() => requestAnimationFrame(() => post({ type: "seated", n })));
    };
  }, []);
  if (!built) return null;
  return (
    <BotStage>
      {seats.map((seat) => (
        <div
          key={seat.id}
          style={{ position: "fixed", left: seat.x, top: seat.y, width: seat.size, height: seat.size, pointerEvents: "none" }}
        >
          <BotFace
            appearance={look(seat)}
            mood={seat.mood ?? "idle"}
            size={seat.size}
            seed={seat.seed ?? seat.id}
            compact
            interactive={false}
          />
        </div>
      ))}
    </BotStage>
  );
}

// --- snapshots ------------------------------------------------------------------------

/** Frames to let the environment map and the materials settle. */
const SETTLE_FRAMES = 12;

function Shooter() {
  const [shot, setShotState] = useState<Snapshot | null>(null);
  useEffect(() => {
    setShot = setShotState;
    // Only now can a request be served: say so, then serve any that came early.
    post({ type: "ready", webgl: true });
    nextShot();
  }, []);
  if (!shot) return null;
  if (shot.frames) return <Clipper clip={shot} />;
  const size = shot.size ?? 192;
  const a = look(shot);
  const head = (shot.framing ?? "head") === "head";
  return (
    <div style={{ position: "fixed", left: 0, top: 0, width: size, height: size, opacity: 0, pointerEvents: "none" }}>
      <Canvas
        key={shot.id}
        orthographic
        dpr={1}
        gl={{ antialias: true, alpha: true, preserveDrawingBuffer: true }}
        onCreated={({ gl }) => {
          toneMap(gl);
          capture(gl, shot);
        }}
      >
        {/* The mood's resting pose, cropped to the head's box. */}
        <BotScene
          appearance={a}
          mood={shot.mood ?? "idle"}
          frame={frameFor(outlineOf(a.shape), !head, size, true)}
          compact={head}
          still
        />
      </Canvas>
    </div>
  );
}

// --- clips ----------------------------------------------------------------------------

/** Seconds the head plays before recording starts, so it is in its mood's steady
 * motion rather than arriving in it. */
const CLIP_SETTLE = 1;

/**
 * The head's own animation, recorded: the scene is stepped on a fixed clock
 * (`frameloop="never"` and `advance`), each frame drawn into one sheet. The phone plays
 * the sheet natively, so every head in a list moves exactly as it does on the web —
 * the same rig, faces and timing — with no web view per row.
 */
function Clipper({ clip }: { clip: Snapshot }) {
  const size = clip.size ?? 128;
  const a = look(clip);
  return (
    <div style={{ position: "fixed", left: 0, top: 0, width: size, height: size, opacity: 0, pointerEvents: "none" }}>
      <Canvas
        key={clip.id}
        orthographic
        dpr={1}
        frameloop="never"
        gl={{ antialias: true, alpha: true, preserveDrawingBuffer: true }}
        onCreated={({ gl }) => toneMap(gl)}
      >
        <BotScene
          appearance={a}
          mood={clip.mood ?? "idle"}
          frame={frameFor(outlineOf(a.shape), false, size, true)}
          compact
          seed={phaseOf(clip.seed)}
          pointer={clip.gaze ? () => clip.gaze! : undefined}
        />
        <Recorder clip={clip} size={size} />
      </Canvas>
    </div>
  );
}

function Recorder({ clip, size }: { clip: Snapshot; size: number }) {
  const get = useThree((s) => s.get);
  useEffect(() => {
    let cancelled = false;
    const fps = clip.fps ?? 24;
    const frames = clip.frames ?? 80;
    const cols = clip.cols ?? 10;
    const step = 1 / fps;
    let t = 0;
    const done = () => {
      shooting = false;
      nextShot();
    };
    // Settle across real animation frames, so textures and the environment are up
    // before anything is kept.
    const settle = () => {
      if (cancelled) return;
      for (let i = 0; i < 4 && t < CLIP_SETTLE; i++) {
        t += step;
        advance(t, true, get());
      }
      if (t < CLIP_SETTLE) return void requestAnimationFrame(settle);
      record();
    };
    const record = () => {
      try {
        const sheet = document.createElement("canvas");
        sheet.width = cols * size;
        sheet.height = Math.ceil(frames / cols) * size;
        const ctx = sheet.getContext("2d")!;
        const gl = get().gl.domElement;
        for (let i = 0; i < frames; i++) {
          t += step;
          advance(t, true, get());
          ctx.drawImage(gl, (i % cols) * size, Math.floor(i / cols) * size, size, size);
        }
        post({ type: "clip", id: clip.id, data: sheet.toDataURL("image/png") });
      } catch (cause) {
        post({ type: "error", id: clip.id, message: String(cause) });
      }
      done();
    };
    requestAnimationFrame(settle);
    return () => {
      cancelled = true;
    };
  }, []); // eslint-disable-line react-hooks/exhaustive-deps
  return null;
}

function capture(gl: THREE.WebGLRenderer, shot: Snapshot) {
  let frames = 0;
  const tick = () => {
    if (++frames < SETTLE_FRAMES) return void requestAnimationFrame(tick);
    try {
      post({ type: "snapshot", id: shot.id, data: gl.domElement.toDataURL("image/png") });
    } catch (cause) {
      post({ type: "error", id: shot.id, message: String(cause) });
    }
    shooting = false;
    nextShot();
  };
  requestAnimationFrame(tick);
}

// --- boot -----------------------------------------------------------------------------

// With WebGL, `ready` is sent by <Shooter> once it is mounted; without, right away,
// so the app falls back to flat faces.
if (webglAvailable()) {
  createRoot(document.getElementById("root")!).render(
    <>
      <Live />
      <Seats />
      <Shooter />
    </>,
  );
} else {
  post({ type: "ready", webgl: false });
}
window.addEventListener("error", (e) => post({ type: "error", message: String(e.message) }));
// A canvas's context lost (often after the app was away): the app reloads the page.
window.addEventListener("webglcontextlost", () => post({ type: "lost" }), true);
