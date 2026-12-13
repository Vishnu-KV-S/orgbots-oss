"use client";

import { useFrame, useThree } from "@react-three/fiber";
import { useEffect, useMemo, useRef } from "react";
import * as THREE from "three";
import type { Appearance } from "./appearance";
import { EMOTIONS } from "./head/acting";
import type { Expression } from "./head/eyes";
import { type HeadState, LIGHTS } from "./head/faces";
import { headMeshes } from "./head/meshes";
import { HeadMotion, restPose, type HeadPose } from "./head/motion";
import { HEAD } from "./head/outline";
import { LedScreen, mix, type RGB } from "./head/screen";
import { textures } from "./textures";

/**
 * One bot's robot head: a glossy moulded TV-head with knob ears, an antenna with a
 * frosted bulb, and an LED matrix for a face that shows what it is doing.
 *
 * The parts are real geometry (`head/meshes.ts`) under real materials: a clear-coated
 * shell in the bot's colour, brushed-metal trim, a rubber gasket, and glass drawn
 * additively over the LED screen so it adds only its reflections. The LED screen is a
 * canvas texture painted every frame (`head/screen.ts`).
 *
 * The motion is a spring rig (`head/motion.ts`): each state sets targets the springs
 * chase, hops are scripted on top, and the antenna whips when the head moves.
 */

/** The colour anger glows. */
const HOT: RGB = [255, 72, 40];

/** `#rrggbb` as sRGB channels, as the canvas draws them. (`THREE.Color` would hand back
 * linear light, which a canvas would draw darker and more saturated than picked.) */
const toRGB = (hex: string): RGB => {
  const n = Number.parseInt(hex.replace("#", "").slice(0, 6), 16);
  return Number.isFinite(n) ? [(n >> 16) & 255, (n >> 8) & 255, n & 255] : [232, 242, 255];
};

/** Which mood colour the bulb holds: the state's light at the state's pulse. */
function bulb(motion: HeadMotion | null, state: HeadState): { colour: RGB; level: number } {
  if (!motion) return { colour: LIGHTS[state].ball, level: LIGHTS[state].pulse(0.3) };
  const now = LIGHTS[motion.shown];
  let colour = now.ball;
  let level = now.pulse(motion.face.time);
  if (motion.switched < 0.3) {
    const was = LIGHTS[motion.previous];
    const k = motion.switched / 0.3;
    colour = mix(was.ball, colour, k);
    level = was.pulse(motion.face.time + 10) * (1 - k) + level * k;
  }
  if (motion.age < 0.55) level *= Math.min(1, Math.max(0, (motion.age - 0.1) / 0.4));
  return { colour, level };
}

/** The materials that are the same on every head, made once and shared: a page of heads
 * then switches to each of them once per frame rather than once per head. */
let common: ReturnType<typeof makeCommon> | null = null;
function makeCommon() {
  return {
    rubber: new THREE.MeshStandardMaterial({ color: "#0b0c0f", roughness: 0.75 }),
    groove: new THREE.MeshStandardMaterial({ color: "#000000", roughness: 1, polygonOffset: true, polygonOffsetFactor: -2 }),
    screw: new THREE.MeshStandardMaterial({ color: "#b9bfca", roughness: 0.25, metalness: 0.9 }),
    // Black and additive: only the reflections show, the LEDs shine through.
    // A sheen, not a mirror: glossy enough to catch the studio, soft enough that the
    // key light is a gentle highlight sliding over the domed glass, never a glare.
    glass: new THREE.MeshPhysicalMaterial({
      color: "#000000",
      roughness: 0.22,
      metalness: 0,
      specularIntensity: 0.45,
      envMapIntensity: 0.6,
      transparent: true,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    }),
    stem: new THREE.MeshStandardMaterial({ color: "#8a93a2", roughness: 0.22, metalness: 0.95 }),
  };
}
const commonMaterials = () => (common ??= makeCommon());

function useMaterials(a: Appearance) {
  const m = useMemo(
    () => ({
      shell: new THREE.MeshPhysicalMaterial({
        roughness: 0.42,
        metalness: 0.05,
        clearcoat: 0.55,
        clearcoatRoughness: 0.12,
      }),
      trim: new THREE.MeshPhysicalMaterial({
        roughness: 0.28,
        metalness: 0.7,
        clearcoat: 0.6,
        clearcoatRoughness: 0.15,
        side: THREE.DoubleSide,
      }),
      // Frosted glass, lit from inside by the state's light; grey enough unlit that a
      // white bulb still reads on a white page.
      ball: new THREE.MeshPhysicalMaterial({
        color: "#7f8794",
        roughness: 0.38,
        metalness: 0,
        clearcoat: 1,
        clearcoatRoughness: 0.05,
        emissiveIntensity: 1,
      }),
      glow: new THREE.SpriteMaterial({
        map: textures().glow,
        transparent: true,
        blending: THREE.AdditiveBlending,
        depthWrite: false,
        toneMapped: false,
      }),
      shadow: new THREE.MeshBasicMaterial({
        map: textures().shadow,
        transparent: true,
        depthWrite: false,
        toneMapped: false,
      }),
    }),
    [],
  );
  useEffect(() => {
    m.shell.color.set(a.body);
    m.trim.color.set(a.trim);
  }, [m, a.body, a.trim]);
  useEffect(() => () => Object.values(m).forEach((x) => x.dispose()), [m]);
  return useMemo(() => ({ ...commonMaterials(), ...m }), [m]);
}

export function BotModel({
  appearance,
  state,
  antenna = true,
  floorShadow = true,
  still = false,
  seed = 0,
  pxPerUnit = 256,
  pointer,
  poke,
  grounded = false,
  act,
  active = true,
}: {
  appearance: Appearance;
  state: HeadState;
  /** The antenna's stem and bulb; off, the collar alone stays. */
  antenna?: boolean;
  floorShadow?: boolean;
  /** Hold the state's resting pose and still face. */
  still?: boolean;
  /** 0–1: desyncs blinks and glances across a row of heads. */
  seed?: number;
  /** The LED texture's resolution. */
  pxPerUnit?: number;
  /** Where the pointer is relative to the head's centre, in CSS px (y down), or null. */
  pointer?: () => { x: number; y: number } | null;
  /** Bumped by a click: a hop with a spin and a happy face. */
  poke?: number;
  /** Never hops: it looks around and reacts, its feet on the floor. */
  grounded?: boolean;
  /** An emotion to act out now; `n` changes to play it again. */
  act?: { expr: Expression; n: number } | null;
  /** False while the head is off screen: it holds its pose and stops working. */
  active?: boolean;
}) {
  const parts = headMeshes(appearance.shape);
  const o = parts.outline;
  const m = useMaterials(appearance);
  const motion = useRef<HeadMotion | null>(null);
  if (!motion.current) motion.current = new HeadMotion(seed, state);
  motion.current.grounded = grounded;
  motion.current.setState(state);

  // The renderer that puts each painted face on the GPU (`LedScreen.sync`).
  const gl = useThree((s) => s.gl);
  const screen = useMemo(() => new LedScreen(o, pxPerUnit), [o, pxPerUnit]);
  useEffect(() => () => screen.dispose(), [screen]);
  const screenMat = useMemo(() => new THREE.MeshBasicMaterial({ map: screen.texture }), [screen]);
  useEffect(() => () => screenMat.dispose(), [screenMat]);
  const own = useMemo(() => toRGB(appearance.screen), [appearance.screen]);

  useEffect(() => {
    if (poke) motion.current?.poke();
  }, [poke]);

  useEffect(() => {
    const clip = act && EMOTIONS[act.expr];
    if (clip) motion.current?.play(clip, act.n % 2 ? -1 : 1);
  }, [act]);

  const root = useRef<THREE.Group>(null);
  const squash = useRef<THREE.Group>(null);
  const head = useRef<THREE.Group>(null);
  const stem = useRef<THREE.Group>(null);
  const glow = useRef<THREE.Sprite>(null);
  // Reused every frame rather than allocated.
  const light = useRef(new THREE.Color());
  const shadow = useRef<THREE.Mesh>(null);

  const apply = (pose: HeadPose, live: HeadMotion | null) => {
    if (!root.current || !squash.current || !head.current) return;
    root.current.position.set(pose.x, pose.lift, 0);
    squash.current.scale.set(pose.sx, pose.sy, pose.sx);
    // The rig thinks in screen terms (y down); three.js's y is up.
    head.current.rotation.set(-pose.pitch, pose.yaw, -pose.roll, "ZYX");
    if (stem.current) stem.current.rotation.set(pose.antennaZ, 0, -pose.antennaX);
    // Anger runs hot: the LEDs and the bulb glow toward red.
    const heat = live?.heat ?? 0;
    // In steps of 8, so the screen's base is not rebaked on every frame of a glow.
    const led = mix(LedScreen.led(live, state, own), HOT, heat).map((v) => Math.round(v / 8) * 8) as RGB;
    screen.paint(live, state, led);
    screen.sync(gl);
    const cool = bulb(live, state);
    const colour = mix(cool.colour, HOT, heat);
    const level = Math.max(cool.level, heat);
    // The lights are authored in sRGB; three works in linear light.
    const c = light.current.setRGB(colour[0] / 255, colour[1] / 255, colour[2] / 255, THREE.SRGBColorSpace);
    m.ball.emissive.copy(c).multiplyScalar(level * 0.85);
    if (glow.current) {
      glow.current.material.color.copy(c);
      glow.current.material.opacity = 0.6 * level;
      glow.current.visible = level > 0.01;
    }
    if (shadow.current) {
      const up = Math.max(0, pose.lift);
      const w = o.hx * 2.3 * Math.max(0.1, 1 - up * 0.9) * pose.sx;
      shadow.current.scale.set(w, w * 0.16, 1);
      shadow.current.position.x = pose.x;
      (shadow.current.material as THREE.MeshBasicMaterial).opacity = 0.9 * Math.max(0, 1 - up * 1.6);
    }
  };

  useEffect(() => {
    if (still) apply(restPose(state), null);
  });

  useFrame((_, dt) => {
    if (still || !active) return;
    const live = motion.current!;
    live.pointer = pointer?.() ?? null;
    live.update(Math.min(dt, 0.1));
    apply(live.pose, live);
  });

  const top = o.hy + 0.028;
  const reach = HEAD.stem + HEAD.ball * 0.8;

  return (
    <group>
      {floorShadow && (
        <mesh ref={shadow} position={[0, -(o.hy + 0.11), -1]} renderOrder={-1} material={m.shadow}>
          <planeGeometry args={[1, 1]} />
        </mesh>
      )}
      <group ref={root}>
        {/* Squash and stretch about the bottom of the head. */}
        <group position={[0, -o.hy, 0]}>
          <group ref={squash}>
            <group position={[0, o.hy, 0]}>
              <group ref={head} key={appearance.shape}>
                <mesh geometry={parts.shell} material={m.shell} />
                <mesh geometry={parts.gasket} material={m.rubber} />
                <mesh geometry={parts.glass} material={screenMat} />
                <mesh geometry={parts.glass} material={m.glass} position={[0, 0, 0.006]} renderOrder={2} />
                {/* The back panel, vents and screw slots; both ears and the collar. */}
                <mesh geometry={parts.grooves} material={m.groove} />
                <mesh geometry={parts.screwHeads} material={m.screw} />
                <mesh geometry={parts.trim} material={m.trim} />
                {antenna && (
                  <group ref={stem} position={[0, top, 0]}>
                    <mesh position={[0, HEAD.stem / 2, 0]} material={m.stem}>
                      <cylinderGeometry args={[0.0075, 0.0095, HEAD.stem, 12]} />
                    </mesh>
                    <mesh position={[0, reach, 0]} material={m.ball}>
                      <sphereGeometry args={[HEAD.ball, 32, 20]} />
                    </mesh>
                    <sprite ref={glow} position={[0, reach, 0]} scale={HEAD.ball * 8.4} material={m.glow} />
                  </group>
                )}
              </group>
            </group>
          </group>
        </group>
      </group>
    </group>
  );
}
