"use client";

import { OrthographicCamera } from "@react-three/drei";
import { Canvas, useFrame, useThree } from "@react-three/fiber";
import {
  createContext,
  type CSSProperties,
  type ReactNode,
  type RefObject,
  useCallback,
  useContext,
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from "react";
import * as THREE from "three";
import { cx } from "@/lib/cx";
import type { Appearance } from "./appearance";
import { BotModel } from "./BotModel";
import type { Expression } from "./head/eyes";
import { type Frame, frameFor, outlineOf } from "./head/outline";
import { HEAD_STATE, MOODS, type Mood } from "./mood";

/**
 * Every robot head on screen is drawn by **one** WebGL canvas per stage.
 *
 * Browsers cap live WebGL contexts at around sixteen, and a sidebar of bots would
 * blow through that with a canvas each. So a stage's canvas lies over the page and
 * each `<BotFace>` is a DOM box the canvas draws that bot's head at, all heads in one
 * pass (`StageClock`). One context, any number of bots, and each still lays out like
 * an ordinary element.
 *
 * The app's stage is fixed behind the whole page. A page that scrolls many heads — the
 * template gallery — gets a stage of its own *inside* its scroller (`scroller`). The
 * browser scrolls a page on its compositor, frames ahead of any script, so heads on a
 * fixed canvas trail the cards they belong to. A canvas inside the scrolled content is
 * moved by the compositor together with the cards, and each frame it is put back over
 * the visible area (with overscan, for what scrolls in before the next frame) in the
 * same commit that redraws it — so heads and cards never come apart.
 *
 * Reflections come from a studio environment generated on the GPU from
 * a product-photography studio built in code — softboxes on a dark cyclorama, no
 * HDR file to download — once per renderer, shared by every bot's scene.
 */

/** Where a stage's canvas is this frame, in viewport px, and how many views it drew.
 * Written by `StageClock` before the views render, read by each view. */
type StageFrame = { x: number; y: number; w: number; h: number; drew: number; drewBefore: number };

/** The views a stage draws: each `<BotFace>` puts its scene here, the canvas renders them. */
class FaceStore {
  private nodes = new Map<string, ReactNode>();
  private list: [string, ReactNode][] = [];
  private listeners = new Set<() => void>();
  set(id: string, node: ReactNode) {
    this.nodes.set(id, node);
    this.emit();
  }
  delete(id: string) {
    if (this.nodes.delete(id)) this.emit();
  }
  subscribe = (l: () => void) => {
    this.listeners.add(l);
    return () => void this.listeners.delete(l);
  };
  snapshot = () => this.list;
  private emit() {
    this.list = [...this.nodes];
    for (const l of this.listeners) l();
  }
}

type Stage = { ready: boolean; faces: FaceStore | null; frame: StageFrame | null };

const StageContext = createContext<Stage>({ ready: false, faces: null, frame: null });

/** How far past the visible area a scrolling stage draws, in CSS px: what the
 * compositor can scroll into view before the next frame puts the canvas back. */
const OVERSCAN = 160;

function webglAvailable(): boolean {
  try {
    const canvas = document.createElement("canvas");
    return Boolean(canvas.getContext("webgl2") ?? canvas.getContext("webgl"));
  } catch {
    return false;
  }
}

/** One environment per renderer: the shared stage and any standalone canvas (a dialog's
 * designer) each keep their own, and one is dropped with its renderer. */
const environments = new WeakMap<THREE.WebGLRenderer, THREE.Texture>();

/**
 * What polished surfaces reflect: a dim studio lit by a few large softboxes.
 *
 * A generic room environment puts furniture-shaped highlights into every glossy
 * surface, and behind a dark visor they read as things glowing *inside* it. A real
 * product shot reflects only clean light shapes — a big overhead box, two tall side
 * strips, a rim behind — and this is exactly that, rendered once into a cube map.
 *
 * The room is darker than the boxes by a wide margin on purpose: a glossy white shell
 * only looks glossy where its reflections differ from its own colour, so the clear
 * coat needs bright windows to mirror and a dim room between them to give the curves
 * their edge. Nothing bright sits low in front, because the lower half of a visor
 * mirrors it, and a bright bar under the eyes reads as a mouth.
 */
function softboxStudio(): THREE.Scene {
  const scene = new THREE.Scene();
  // Mid-grey walls: polished steel reflects its surroundings, and in a black room
  // it reads as black chrome.
  scene.background = new THREE.Color("#3b3d43");
  const box = (w: number, h: number, intensity: number, pos: THREE.Vector3Tuple) => {
    const mesh = new THREE.Mesh(
      new THREE.PlaneGeometry(w, h),
      new THREE.MeshBasicMaterial({
        color: new THREE.Color(1, 1, 1).multiplyScalar(intensity),
        side: THREE.DoubleSide,
      }),
    );
    mesh.position.set(...pos);
    mesh.lookAt(0, 0, 0);
    scene.add(mesh);
  };
  box(7, 3.5, 6, [0, 6, 1.5]); // overhead key
  box(6, 2.5, 5, [0, 4.5, -3.5]); // a strip high behind: a crisp line along every top edge
  box(2, 6, 4.2, [-5.5, 1.5, 2.5]); // left strip
  box(2, 6, 3.2, [5.5, 1.5, 1.5]); // right strip
  box(4, 5, 2.4, [0, 1.5, -6]); // rim behind
  box(3, 1.4, 1.6, [-3, 3, 5]); // a small window front-left: the visor's catchlight
  // A faint floor bounce, so undersides are not pure black.
  const floor = new THREE.Mesh(
    new THREE.PlaneGeometry(30, 30),
    new THREE.MeshBasicMaterial({ color: "#2c2d31" }),
  );
  floor.rotation.x = -Math.PI / 2;
  floor.position.y = -3;
  scene.add(floor);
  return scene;
}

function studioEnvironment(gl: THREE.WebGLRenderer): THREE.Texture {
  const known = environments.get(gl);
  if (known) return known;
  const pmrem = new THREE.PMREMGenerator(gl);
  const texture = pmrem.fromScene(softboxStudio(), 0.02).texture;
  pmrem.dispose();
  environments.set(gl, texture);
  return texture;
}

/** Puts the shared environment on whichever scene this is rendered into. */
function Studio() {
  const gl = useThree((s) => s.gl);
  const scene = useThree((s) => s.scene);
  useEffect(() => {
    scene.environment = studioEnvironment(gl);
    scene.environmentIntensity = 0.75;
  }, [gl, scene]);
  return null;
}

export function BotStage({
  children,
  scroller,
  className,
}: {
  children: ReactNode;
  /** Draw inside this scroller's content rather than fixed behind the page: for a page
   * that scrolls many heads. The stage is then a box around `children`. */
  scroller?: RefObject<HTMLElement | null>;
  className?: string;
}) {
  // A stage inside another knows WebGL works already, and its faces need not start flat.
  const outer = useContext(StageContext).ready;
  const [ready, setReady] = useState(outer);
  useEffect(() => setReady(outer || webglAvailable()), [outer]);
  const [faces] = useState(() => new FaceStore());
  const [frame] = useState<StageFrame>(() => ({ x: 0, y: 0, w: 0, h: 0, drew: 0, drewBefore: 0 }));
  const value = useMemo<Stage>(() => ({ ready, faces, frame }), [ready, faces, frame]);

  const layer = useRef<HTMLDivElement>(null);
  const wrap = useRef<HTMLDivElement>(null);
  // A scrolling stage's canvas is as tall as the scroller's visible area and the overscan.
  const [tall, setTall] = useState(0);
  useEffect(() => {
    const el = scroller?.current;
    if (!el || typeof ResizeObserver === "undefined") return;
    const measure = () => setTall(el.clientHeight + 2 * OVERSCAN);
    measure();
    const watch = new ResizeObserver(measure);
    watch.observe(el);
    return () => watch.disconnect();
  }, [scroller, ready]);

  const canvas = (style: CSSProperties) => (
    <Canvas
      className="bot-stage"
      style={style}
      dpr={[1, 2]}
      gl={{
        antialias: true,
        alpha: true,
        powerPreference: "high-performance",
      }}
      // The views find the canvas themselves each frame (`StageClock`); re-measuring it
      // on every scroll would only re-render the stage for nothing.
      resize={{ scroll: false }}
      onCreated={({ gl }) => toneMap(gl)}
    >
      <StageClock frame={frame} scroller={scroller} layer={layer} wrap={wrap} />
      <StudioLights />
      <Faces store={faces} />
    </Canvas>
  );

  // A scrolling stage makes its renderer only once a face is on it: a dialog or a menu
  // with no agent in it costs no WebGL context.
  const hasFaces = useSyncExternalStore(faces.subscribe, () => faces.snapshot().length > 0, () => false);

  if (scroller) {
    return (
      <StageContext.Provider value={value}>
        <div className={cx("bot-scroll-stage", className)}>
          {children}
          {ready && tall > 0 && hasFaces && (
            <div ref={layer} className="bot-scroll-layer" aria-hidden>
              <div ref={wrap} className="bot-scroll-canvas" style={{ height: tall }}>
                {canvas({ pointerEvents: "none" })}
              </div>
            </div>
          )}
        </div>
      </StageContext.Provider>
    );
  }

  return (
    <StageContext.Provider value={value}>
      {children}
      {ready &&
        // Above ordinary content (whose backgrounds would otherwise cover it), below
        // every menu, dialog and toast. A face inside a dialog uses its own canvas —
        // see `standalone` — because a dialog sits above this one.
        canvas({ position: "fixed", inset: 0, pointerEvents: "none", zIndex: 1 })}
    </StageContext.Provider>
  );
}

/** Every view the stage holds, rendered into its canvas. */
function Faces({ store }: { store: FaceStore }) {
  const list = useSyncExternalStore(store.subscribe, store.snapshot, store.snapshot);
  return <>{list.map(([, node]) => node)}</>;
}

/** How deep a stage's view is, in CSS px either side of the page: room for the largest
 * head's depth (which is scaled with it) and plenty of depth precision for the smallest. */
const DEPTH = 4000;

/**
 * Owns the stage's camera, and runs first and last in each frame.
 *
 * Every head on a stage is drawn in **one** pass, in one scene, by one camera: drawing
 * each head as its own pass (its own viewport, lights and state) costs the GPU far more
 * than the heads themselves. The camera is orthographic, one unit per CSS px, with its
 * origin at the canvas's top left, so each head is just placed at its box and scaled to
 * its size. Orthographic means no perspective: a head's shading is the same wherever it
 * is placed — exactly what a camera of its own, centred on it, would draw.
 *
 * First in a frame it finds the canvas — a scrolling stage moves its canvas back over
 * the visible area — and fits the camera to it. Last, it draws every placed head; or,
 * when none is on the canvas and none was the frame before, nothing at all.
 */
function StageClock({
  frame,
  scroller,
  layer,
  wrap,
}: {
  frame: StageFrame;
  scroller?: RefObject<HTMLElement | null>;
  layer: RefObject<HTMLDivElement | null>;
  wrap: RefObject<HTMLDivElement | null>;
}) {
  const set = useThree((s) => s.set);
  const [camera] = useState(() => {
    // y up as three.js has it, so the page's y is negated: a head `top` px down sits at -top.
    const c = Object.assign(new THREE.OrthographicCamera(0, 1, 0, -1, 1, 2 * DEPTH), { manual: true });
    c.position.set(0, 0, DEPTH);
    return c;
  });
  useLayoutEffect(() => set({ camera }), [camera, set]);
  const moved = useRef({ x: Number.NaN, y: Number.NaN });
  useFrame((state) => {
    frame.drew = 0;
    frame.w = state.size.width;
    frame.h = state.size.height;
    if (camera.right !== frame.w || camera.bottom !== -frame.h) {
      camera.right = frame.w;
      camera.bottom = -frame.h;
      camera.updateProjectionMatrix();
    }
    const sc = scroller?.current;
    const ly = layer.current;
    const wr = wrap.current;
    if (!sc || !ly || !wr) {
      frame.x = state.size.left;
      frame.y = state.size.top;
      return;
    }
    // Both read before anything is written, and neither depends on the canvas.
    const view = sc.getBoundingClientRect();
    const box = ly.getBoundingClientRect();
    // On whole device pixels, so the canvas is never resampled between them.
    const dpr = state.viewport.dpr;
    const snap = (v: number) => Math.round(v * dpr) / dpr;
    const x = snap(box.left);
    const y = snap(view.top + sc.clientTop - OVERSCAN);
    const tx = x - box.left;
    const ty = y - box.top;
    if (tx !== moved.current.x || ty !== moved.current.y) {
      moved.current = { x: tx, y: ty };
      wr.style.transform = `translate3d(${tx}px, ${ty}px, 0)`;
    }
    frame.x = x;
    frame.y = y;
  }, 1);
  useFrame((state) => {
    if (frame.drew > 0 || frame.drewBefore > 0) state.gl.render(state.scene, camera);
    frame.drewBefore = frame.drew;
  }, 3);
  return null;
}

/**
 * One face on a stage: its head, placed each frame where its box is — the resting
 * head's centre `cy` px down the box and halfway across, one head unit `unit` px — and
 * hidden while the box is off the canvas.
 */
function FaceView({
  track,
  frame,
  unit,
  cy,
  children,
}: {
  track: RefObject<HTMLElement | null>;
  frame: StageFrame;
  unit: number;
  cy: number;
  children: ReactNode;
}) {
  const group = useRef<THREE.Group>(null);
  useFrame((state) => {
    const g = group.current;
    if (!g) return;
    const r = track.current?.getBoundingClientRect();
    const left = (r?.left ?? 0) - frame.x;
    const top = (r?.top ?? 0) - frame.y;
    g.visible =
      !!r && r.width >= 1 && r.height >= 1 && left + r.width > 0 && top + r.height > 0 && left < frame.w && top < frame.h;
    if (!g.visible || !r) return;
    // A box drawn scaled (a zoomed map) is as much larger or smaller on screen than it is
    // laid out; its head goes with it. Everywhere else this is exactly 1.
    const laid = track.current?.offsetWidth ?? 0;
    const k = laid > 0 ? r.width / laid : 1;
    g.scale.setScalar(unit * k);
    // The box on device pixels, as a viewport of its own would be, and the head where
    // that viewport's camera would put it.
    const dpr = state.viewport.dpr;
    const snap = (v: number) => Math.round(v * dpr) / dpr;
    g.position.set(snap(left) + Math.round(r.width * dpr) / dpr / 2, -(snap(top) + cy * k), 0);
    frame.drew++;
  }, 2);
  return (
    <group ref={group} scale={unit} visible={false}>
      {children}
    </group>
  );
}

/** Khronos PBR Neutral: keeps a shell's colour as saturated as it was picked, and
 * only rolls off what would clip — the LEDs. Every canvas that draws a bot sets this. */
export function toneMap(gl: THREE.WebGLRenderer) {
  gl.toneMapping = THREE.NeutralToneMapping;
  gl.toneMappingExposure = 1;
}

/** Where the pointer last was on the page, NaN while it is away. Shared by every head. */
const pointer = { x: Number.NaN, y: Number.NaN };
let tracking = false;
function trackPointer() {
  if (tracking || typeof document === "undefined") return;
  tracking = true;
  const away = () => {
    pointer.x = Number.NaN;
    pointer.y = Number.NaN;
  };
  document.addEventListener(
    "pointermove",
    (e) => {
      pointer.x = e.clientX;
      pointer.y = e.clientY;
    },
    { passive: true },
  );
  document.addEventListener("pointerleave", away);
  window.addEventListener("blur", away);
}

const reducedMotion = () =>
  typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches;

type HeadProps = {
  appearance: Appearance;
  mood: Mood;
  frame: Frame;
  /** No antenna stem and no floor shadow: for avatars. */
  compact?: boolean;
  still?: boolean;
  seed?: number;
  pointer?: () => { x: number; y: number } | null;
  poke?: number;
  grounded?: boolean;
  act?: { expr: Expression; n: number } | null;
  /** False while off screen: the head holds still and does no work. */
  active?: boolean;
};

/** The studio every head is lit in: the environment and the lights. Once per scene —
 * a stage's scene holds every head on it. */
function StudioLights() {
  return (
    <>
      <Studio />
      {/* A studio rig after robot-heads': a key from the upper left, a cool fill from
          the right, a back light that rims the silhouette. */}
      <ambientLight intensity={0.35} />
      <directionalLight position={[-2.2, 3.4, 2.8]} intensity={2.6} color="#ffffff" />
      <directionalLight position={[3, 0.5, 1.8]} intensity={0.9} color="#e4ecff" />
      <directionalLight position={[2, 2, -3]} intensity={1.6} color="#a9c4ff" />
    </>
  );
}

/** The head itself, in head units, its resting centre at the origin. */
function BotHead({
  appearance,
  mood,
  frame,
  compact = false,
  still = false,
  seed = 0,
  pointer: where,
  poke,
  grounded,
  act,
  active = true,
}: HeadProps) {
  const dpr = typeof devicePixelRatio === "number" ? Math.min(2, devicePixelRatio) : 1;
  return (
    <BotModel
      appearance={appearance}
      state={HEAD_STATE[mood] ?? "idle"}
      antenna={!compact}
      floorShadow={!compact}
      still={still}
      seed={seed}
      // The LED texture at the screen's own resolution, within reason.
      pxPerUnit={Math.min(640, Math.max(64, Math.round(frame.unit * dpr * 1.25)))}
      pointer={where}
      poke={poke}
      grounded={grounded}
      act={act}
      active={active}
    />
  );
}

/**
 * One bot in its studio: camera, environment, lights and the head. Everything that
 * makes a bot look like itself, so every canvas that draws one — the web app's stages,
 * a standalone face, and the mobile app's embedded renderer (`mobile/bot3d`) — draws
 * exactly the same thing. (A stage draws `StudioLights` and `BotHead` itself, with a
 * camera of its own that frames every head the way this one frames one.)
 *
 * The camera is orthographic and looks straight at the head, framed by `frame`: one
 * head unit is `frame.unit` px, and the resting head's centre sits `frame.cy` px from
 * the top of the drawn area.
 */
export function BotScene({
  turn,
  ...props
}: HeadProps & {
  /** The whole head turned by the caller each frame, given the frame's seconds: its
   * rotation about x, y and z, in radians (the phone turns its head with the phone). */
  turn?: (dt: number) => readonly [number, number, number];
}) {
  const { frame } = props;
  const turned = useRef<THREE.Group>(null);
  useFrame((_, dt) => {
    if (!turn || !turned.current) return;
    const [x, y, z] = turn(dt);
    turned.current.rotation.set(x, y, z, "YXZ");
  });
  const height = frame.box + frame.padTop + frame.padBottom;
  // The drawn area's middle, in head units above the resting head's centre.
  const offset = (frame.cy - height / 2) / frame.unit;
  return (
    <>
      <OrthographicCamera
        makeDefault
        position={[0, offset, 6]}
        zoom={frame.unit}
        near={0.1}
        far={20}
      />
      <StudioLights />
      <group ref={turned}>
        <BotHead {...props} />
      </group>
    </>
  );
}

/** A flat CSS head in the bot's colours: the fallback without WebGL, and the cheap
 * version for places with many small faces (message avatars). */
export function FlatFace({
  appearance,
  size,
  className,
}: {
  appearance: Appearance;
  size: number;
  className?: string;
}) {
  const style = {
    width: size,
    height: size,
    "--body": appearance.body,
    "--trim": appearance.trim,
    "--led": appearance.screen,
  } as CSSProperties;
  return (
    <span className={cx("flatface", `flat-${appearance.shape}`, className)} style={style} aria-hidden>
      <span className="flatface-shell">
        <span className="flatface-screen">
          <span className="flatface-eye" />
          <span className="flatface-eye" />
        </span>
      </span>
    </span>
  );
}

/**
 * A live robot head. `size` is its box in CSS pixels, laid out like any element; the
 * head's hops, glow and shadow draw past the box without taking room, so the WebGL
 * view under it is larger than the box by the frame's padding.
 */
export function BotFace({
  appearance,
  mood,
  size,
  className,
  seed = "",
  compact,
  still = false,
  interactive,
  standalone = false,
  grounded = false,
  act,
}: {
  appearance: Appearance;
  mood: Mood;
  size: number;
  className?: string;
  /** Anything stable per bot — its id — so a list does not blink in lockstep. */
  seed?: string;
  /** No antenna stem and no shadow, so the head fills more of its box: for avatars.
   * Defaults to on below 64 px. */
  compact?: boolean;
  /** Hold the mood's resting pose. */
  still?: boolean;
  /** Follow the pointer and hop on a click. Defaults to on for larger heads. */
  interactive?: boolean;
  /** Draw into a canvas of its own. For faces inside dialogs, which sit above the
   * shared canvas; costs one WebGL context, so only for one or two faces at a time. */
  standalone?: boolean;
  /** An emotion to act out now (the designer's preview); `n` changes to replay it. */
  act?: { expr: Expression; n: number } | null;
  /** Never hops — not when idle, happy or clicked. */
  grounded?: boolean;
}) {
  const { ready, faces, frame: stage } = useContext(StageContext);
  const box = useRef<HTMLSpanElement>(null);
  const reachBox = useRef<HTMLSpanElement>(null);
  const id = useId();
  const [pokes, setPokes] = useState(0);
  const small = compact ?? size < 64;
  const follows = interactive ?? size >= 96;
  const frame = useMemo(() => frameFor(outlineOf(appearance.shape), !small, size), [appearance.shape, small, size]);
  const phase = useMemo(() => {
    let h = 0;
    for (let i = 0; i < seed.length; i++) h = (h * 31 + seed.charCodeAt(i)) % 1000;
    return h / 1000;
  }, [seed]);
  const [calm, setCalm] = useState(false);
  useEffect(() => {
    setCalm(reducedMotion());
    if (follows) trackPointer();
  }, [follows]);
  // A head scrolled out of sight (a long sidebar, a pane behind another) does no work.
  const [onScreen, setOnScreen] = useState(true);
  useEffect(() => {
    const el = box.current;
    if (!el || typeof IntersectionObserver === "undefined") return;
    const seen = new IntersectionObserver(([e]) => setOnScreen(e.isIntersecting), { rootMargin: "64px" });
    seen.observe(el);
    return () => seen.disconnect();
  }, [ready, standalone]);

  const where = useCallback(() => {
    const el = box.current;
    if (!follows || !el || !Number.isFinite(pointer.x)) return null;
    const r = el.getBoundingClientRect();
    const dx = pointer.x - (r.left + r.width / 2);
    const dy = pointer.y - (r.top + frame.cy - frame.padTop);
    return Math.hypot(dx, dy) < 700 ? { x: dx, y: dy } : null;
  }, [follows, frame]);

  const width = size + 2 * frame.padSide;
  const height = size + frame.padTop + frame.padBottom;
  const head: HeadProps = {
    appearance,
    mood,
    frame,
    compact: small,
    still: still || calm,
    seed: phase,
    pointer: where,
    poke: pokes,
    grounded,
    act,
    active: onScreen,
  };
  // On a stage, the head is handed to the stage's canvas, which draws it at `reachBox`.
  const onStage = ready && !standalone && faces && stage ? { faces, stage } : null;
  useLayoutEffect(() => {
    if (!onStage) return;
    onStage.faces.set(
      id,
      <FaceView key={id} track={reachBox} frame={onStage.stage} unit={frame.unit} cy={frame.cy}>
        <BotHead {...head} />
      </FaceView>,
    );
  });
  const store = onStage?.faces;
  useLayoutEffect(() => {
    if (store) return () => store.delete(id);
  }, [store, id]);

  if (!ready && !standalone) {
    return <FlatFace appearance={appearance} size={size} className={className} />;
  }
  const reach: CSSProperties = {
    position: "absolute",
    left: -frame.padSide,
    top: -frame.padTop,
    width,
    height,
    pointerEvents: "none",
  };
  return (
    <span
      ref={box}
      role="img"
      aria-label={`Robot, ${MOODS.find((m) => m.id === mood)?.label.toLowerCase() ?? mood}`}
      className={cx("botface", className)}
      style={{ width: size, height: size, cursor: follows ? "pointer" : undefined }}
      onClick={follows ? () => setPokes((n) => n + 1) : undefined}
    >
      {standalone ? (
        <span style={reach}>
          <Canvas
            orthographic
            dpr={[1, 2]}
            gl={{ antialias: true, alpha: true }}
            onCreated={({ gl }) => toneMap(gl)}
          >
            <BotScene {...head} />
          </Canvas>
        </span>
      ) : (
        <span ref={reachBox} style={reach} />
      )}
    </span>
  );
}
