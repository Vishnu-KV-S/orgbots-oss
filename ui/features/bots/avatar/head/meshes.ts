/**
 * The head as three.js geometry, built once per shape and shared by every head of it.
 *
 * - **The shell** is the outline swept along a profile through its depth: a flat back,
 *   a rolled edge, the straight side, a rolled edge, the flat front.
 * - **The face** is the outline inset step by step: the front plate, a lip rolling down
 *   into the screen hole, a rubber gasket bead, and the glass set back behind it.
 * - **The back** carries a panel line, five vent slots and its screws.
 * - **The knob ears and the antenna's collar** are turned profiles.
 *
 * Proportions are robot-heads' (MIT, see LICENSE.robot-heads); the meshes are ours.
 */

import * as THREE from "three";
import type { Shape as ShapeName } from "../appearance";
import { HEAD, INSET, outlineOf, type Outline } from "./outline";
import { screenOf } from "./screen";

/** One step of a profile swept round the outline: how far in from it, the depth, and
 * the surface normal there as (outward along the outline's normal, toward the viewer). */
type Step = [inset: number, z: number, nOut: number, nZ: number];

/**
 * The outline swept along `profile`: one ring of vertices per step, joined into a band.
 * Normals are smooth, from the profile; the winding is set so faces point along them.
 */
function sweep(o: Outline, profile: Step[], steps = 14): THREE.BufferGeometry {
  // Outline samples: each one's corner centre and outward normal.
  const samples: [number, number, number, number][] = [];
  for (const c of o.corners) {
    const span = c.a1 - c.a0;
    const k = Math.max(2, Math.ceil((span / (Math.PI / 2)) * steps));
    const last = span >= Math.PI * 2 - 1e-6 ? k - 1 : k;
    for (let i = 0; i <= last; i++) {
      const a = c.a0 + (i / k) * span;
      samples.push([c.x, c.y, Math.cos(a), Math.sin(a)]);
    }
  }
  const pos: number[] = [];
  const nrm: number[] = [];
  for (const [inset, z, nOut, nZ] of profile) {
    // A profile can reach in past a tight corner's radius (the octagon's gasket): stop
    // at its centre rather than tracing the arc backwards.
    const rr = Math.max(0.0005, o.r - inset);
    for (const [cx, cy, nx, ny] of samples) {
      pos.push(cx + rr * nx, cy + rr * ny, z);
      nrm.push(nx * nOut, ny * nOut, nZ);
    }
  }
  const n = samples.length;
  const index: number[] = [];
  for (let k = 0; k < profile.length - 1; k++) {
    for (let j = 0; j < n; j++) {
      const j2 = (j + 1) % n;
      const a = k * n + j;
      const b = k * n + j2;
      const c = (k + 1) * n + j2;
      const d = (k + 1) * n + j;
      index.push(a, b, c, a, c, d);
    }
  }
  // Face the triangles along the profile's normals (a profile can run either way).
  const v = (i: number) => new THREE.Vector3(pos[i * 3], pos[i * 3 + 1], pos[i * 3 + 2]);
  const [a, b, c] = [index[0], index[1], index[2]];
  const faceN = v(b).sub(v(a)).cross(v(c).sub(v(a)));
  if (faceN.dot(new THREE.Vector3(nrm[a * 3], nrm[a * 3 + 1], nrm[a * 3 + 2])) < 0) {
    for (let i = 0; i < index.length; i += 3) [index[i + 1], index[i + 2]] = [index[i + 2], index[i + 1]];
  }
  const g = new THREE.BufferGeometry();
  g.setAttribute("position", new THREE.Float32BufferAttribute(pos, 3));
  g.setAttribute("normal", new THREE.Float32BufferAttribute(nrm, 3));
  g.setIndex(index);
  return g;
}

const quarter = (n: number) => Array.from({ length: n + 1 }, (_, i) => (i / n) * (Math.PI / 2));

/** The shell's back, sides and rolled edges; the flat front is the plate. */
function shell(o: Outline): THREE.BufferGeometry {
  const b = HEAD.bevel;
  const zf = o.depth / 2;
  const profile: Step[] = [];
  // From the back's flat into its rolled edge, along the side, into the front's.
  for (const t of quarter(10).reverse()) profile.push([b * (1 - Math.cos(t)), -zf + b - b * Math.sin(t), Math.cos(t), -Math.sin(t)]);
  for (const t of quarter(10)) profile.push([b * (1 - Math.cos(t)), zf - b + b * Math.sin(t), Math.cos(t), Math.sin(t)]);
  return sweep(o, profile);
}

/** A flat piece of the face between two insets of the outline, at depth `z`. */
function plate(o: Outline, outer: number, inner: number | null, z: number, facing: 1 | -1 = 1) {
  const shape = new THREE.Shape(o.ring(outer).map(([x, y]) => new THREE.Vector2(x, y)));
  if (inner !== null) shape.holes.push(new THREE.Path(o.ring(inner).reverse().map(([x, y]) => new THREE.Vector2(x, y))));
  const g = new THREE.ShapeGeometry(shape, 12);
  if (facing < 0) g.rotateY(Math.PI);
  g.translate(0, 0, z * facing);
  return g;
}

const LIP = 0.018;

/** The front's details, all in front of the glass. */
function face(o: Outline) {
  const zf = o.depth / 2;
  const glassZ = zf - HEAD.recess;
  // The plate stops where the lip starts rolling into the hole.
  const front = plate(o, INSET.plate - 0.002, INSET.hole - LIP, zf);
  // The lip: a quarter round from the plate down into the hole, then a short wall.
  const lip: Step[] = quarter(8).map((t) => [INSET.hole - LIP + LIP * Math.sin(t), zf - LIP * (1 - Math.cos(t)), -Math.sin(t), Math.cos(t)]);
  lip.push([INSET.hole, glassZ + 0.004, -1, 0]);
  // The gasket: a soft bead of rubber round the glass.
  const bead: Step[] = Array.from({ length: 9 }, (_, i) => {
    const t = (i / 8) * Math.PI;
    return [INSET.hole + (HEAD.gasket * i) / 8, glassZ + 0.004 + Math.sin(t) * 0.007, Math.cos(t), Math.sin(t) * 0.9 + 0.1];
  });
  return { front, lip: sweep(o, lip), gasket: sweep(o, bead), glassZ };
}

/** How far the middle of the glass stands proud of its edge. */
const DOME = 0.022;

/**
 * The glass: the outline shrunk ring by ring to its middle, domed a little, with UVs
 * onto the LED screen's image (which reaches a little past it).
 *
 * The dome matters. A flat pane under a directional key light, seen by an
 * orthographic camera, reflects the light at the same angle everywhere: tilt the head
 * into that angle (looking up toward a pointer) and the whole screen flashes grey at
 * once. Curved, the reflection is a highlight that slides across the glass instead.
 */
function glass(o: Outline, z: number) {
  const edge = o.ring(INSET.glass - 0.004);
  const n = edge.length;
  const RINGS = 12;
  // One smooth oval dome over the glass's extents, whatever its outline: a dome that
  // followed the outline would crease along the lines to a pentagon's corners.
  const gx = o.hx - INSET.glass;
  const gy = o.hy - INSET.glass;
  const lift = (x: number, y: number) => DOME * Math.max(0, 1 - (x / gx) ** 2 - (y / gy) ** 2);
  const pos: number[] = [];
  for (let k = 0; k < RINGS; k++) {
    const s = 1 - k / RINGS;
    for (const [x, y] of edge) pos.push(x * s, y * s, z + lift(x * s, y * s));
  }
  pos.push(0, 0, z + DOME);
  const centre = RINGS * n;
  const index: number[] = [];
  for (let k = 0; k < RINGS - 1; k++) {
    for (let j = 0; j < n; j++) {
      const j2 = (j + 1) % n;
      index.push(k * n + j, k * n + j2, (k + 1) * n + j2, k * n + j, (k + 1) * n + j2, (k + 1) * n + j);
    }
  }
  for (let j = 0; j < n; j++) index.push((RINGS - 1) * n + j, (RINGS - 1) * n + ((j + 1) % n), centre);
  const g = new THREE.BufferGeometry();
  g.setAttribute("position", new THREE.Float32BufferAttribute(pos, 3));
  g.setIndex(index);
  // Normals from the dome itself, not the triangles, so the shading is smooth however
  // the outline was cut up.
  const nrm: number[] = [];
  for (let i = 0; i < pos.length; i += 3) {
    const [x, y] = [pos[i], pos[i + 1]];
    const inside = 1 - (x / gx) ** 2 - (y / gy) ** 2 > 0;
    const v = new THREE.Vector3(inside ? (2 * DOME * x) / gx ** 2 : 0, inside ? (2 * DOME * y) / gy ** 2 : 0, 1);
    v.normalize();
    nrm.push(v.x, v.y, v.z);
  }
  g.setAttribute("normal", new THREE.Float32BufferAttribute(nrm, 3));
  const sc = screenOf(o);
  const p = g.getAttribute("position");
  const uv = new Float32Array(p.count * 2);
  for (let i = 0; i < p.count; i++) {
    uv[i * 2] = (p.getX(i) + sc.hx) / (2 * sc.hx);
    uv[i * 2 + 1] = (p.getY(i) + sc.hy) / (2 * sc.hy);
  }
  g.setAttribute("uv", new THREE.BufferAttribute(uv, 2));
  return g;
}

/** A stadium: a slot or a vent. */
function slot(halfLength: number, radius: number) {
  const s = new THREE.Shape();
  s.absarc(halfLength, 0, radius, -Math.PI / 2, Math.PI / 2, false);
  s.absarc(-halfLength, 0, radius, Math.PI / 2, (Math.PI * 3) / 2, false);
  return s;
}

/** The back: a panel line and five vents, drawn just proud of the back plate. */
function back(o: Outline) {
  const zb = o.depth / 2 + 0.0015;
  const panel = plate(o, INSET.plate + 0.037, INSET.plate + 0.043, -zb, -1);
  const vents = [-0.12, -0.065, -0.01, 0.045, 0.1].map((vy) => {
    const g = new THREE.ShapeGeometry(slot(0.196, 0.014), 6);
    g.rotateY(Math.PI);
    g.translate(0, -vy, -zb);
    return g;
  });
  return { plate: plate(o, INSET.plate - 0.002, null, -o.depth / 2, -1), panel, vents: merge(vents) };
}

/** A screw head: a shallow dome with a slot, facing +z at the origin. */
function screwHead() {
  const g = new THREE.SphereGeometry(0.013, 16, 6, 0, Math.PI * 2, 0, Math.PI * 0.35);
  g.rotateX(Math.PI / 2);
  g.translate(0, 0, -0.0108);
  return g;
}

/** Screws on a plate: their heads and their slots, merged into one mesh each. */
function screws(at: [number, number, number][], z: number, facing: 1 | -1) {
  const heads: THREE.BufferGeometry[] = [];
  const slots: THREE.BufferGeometry[] = [];
  for (const [x, y, angle] of at) {
    const h = screwHead();
    if (facing < 0) h.rotateY(Math.PI);
    h.translate(x, y, z * facing);
    heads.push(h);
    const s = new THREE.ShapeGeometry(slot(0.009, 0.0022), 4);
    s.rotateZ(angle);
    if (facing < 0) s.rotateY(Math.PI);
    s.translate(x, y, (z + 0.0024) * facing);
    slots.push(s);
  }
  return { heads: merge(heads), slots: merge(slots) };
}

/** A knob ear: a short collar sunk into the shell, a drum, a domed cap. [radius, along]. */
const EAR: [number, number][] = [
  [0.06, -0.012], [0.068, 0], [0.074, 0.006], [0.08, 0.018], [0.084, 0.032], [0.084, 0.048],
  [0.079, 0.06], [0.068, 0.07], [0.052, 0.077], [0.032, 0.081], [0.014, 0.083], [0, 0.0835],
];

/** The antenna's collar on the top of the head. */
const COLLAR: [number, number][] = [
  [0.05, -0.012], [0.052, 0.006], [0.05, 0.016], [0.042, 0.024], [0.026, 0.029], [0.014, 0.031], [0, 0.032],
];

function lathe(profile: [number, number][], segments: number) {
  return new THREE.LatheGeometry(
    profile.map(([r, t]) => new THREE.Vector2(r, t)),
    segments,
  );
}

/** Several geometries as one (all indexed or all not), so each part is one draw. */
function merge(parts: THREE.BufferGeometry[]): THREE.BufferGeometry {
  const pos: number[] = [];
  const nrm: number[] = [];
  const index: number[] = [];
  let base = 0;
  for (const p of parts) {
    const P = p.getAttribute("position");
    const N = p.getAttribute("normal");
    for (let i = 0; i < P.count; i++) {
      pos.push(P.getX(i), P.getY(i), P.getZ(i));
      nrm.push(N.getX(i), N.getY(i), N.getZ(i));
    }
    const I = p.getIndex();
    if (I) for (let i = 0; i < I.count; i++) index.push(I.getX(i) + base);
    else for (let i = 0; i < P.count; i++) index.push(i + base);
    base += P.count;
    p.dispose();
  }
  const g = new THREE.BufferGeometry();
  g.setAttribute("position", new THREE.Float32BufferAttribute(pos, 3));
  g.setAttribute("normal", new THREE.Float32BufferAttribute(nrm, 3));
  g.setIndex(index);
  return g;
}

/** A copy of `g` moved by `m`; a mirroring `m` also reverses its winding, so its faces
 * still point out — what three.js does for a mirrored object, baked in. */
function placed(g: THREE.BufferGeometry, m: THREE.Matrix4): THREE.BufferGeometry {
  const c = g.clone().applyMatrix4(m);
  if (m.determinant() < 0) {
    if (!c.index) c.setIndex([...Array(c.getAttribute("position").count).keys()]);
    const I = c.index!;
    for (let i = 0; i + 2 < I.count; i += 3) {
      const b = I.getX(i + 1);
      I.setX(i + 1, I.getX(i + 2));
      I.setX(i + 2, b);
    }
  }
  return c;
}

export interface HeadMeshes {
  outline: Outline;
  /** The moulded shell: sides, rolled edges, both plates, the lip into the hole. */
  shell: THREE.BufferGeometry;
  gasket: THREE.BufferGeometry;
  glass: THREE.BufferGeometry;
  glassZ: number;
  backPanel: THREE.BufferGeometry;
  vents: THREE.BufferGeometry;
  screwHeads: THREE.BufferGeometry;
  screwSlots: THREE.BufferGeometry;
  /** One ear, its axis along +x from the origin; `BotModel` places and mirrors it. */
  ear: THREE.BufferGeometry;
  /** The collar, its axis along +y from the origin. */
  collar: THREE.BufferGeometry;
  /** Everything in the groove's black, as one mesh: the back panel, vents, screw slots. */
  grooves: THREE.BufferGeometry;
  /** Everything in the trim, placed, as one mesh: both ears (the left one mirrored) and
   * the collar. One draw for each instead of three, with the same vertices. */
  trim: THREE.BufferGeometry;
}

const cache = new Map<ShapeName, HeadMeshes>();

export function headMeshes(name: ShapeName): HeadMeshes {
  const hit = cache.get(name);
  if (hit) return hit;
  const o = outlineOf(name);
  const f = face(o);
  const b = back(o);
  const rear = screws(o.backScrews, o.depth / 2, -1);
  const ear = lathe(EAR, 40);
  ear.rotateZ(-Math.PI / 2);
  const collar = lathe(COLLAR, 24);
  const at = (x: number, y: number, mirror = false) =>
    new THREE.Matrix4().makeTranslation(x, y, 0).multiply(new THREE.Matrix4().makeScale(mirror ? -1 : 1, 1, 1));
  const made: HeadMeshes = {
    outline: o,
    shell: merge([shell(o), f.front, f.lip, b.plate]),
    gasket: f.gasket,
    glass: glass(o, f.glassZ),
    glassZ: f.glassZ,
    backPanel: b.panel,
    vents: b.vents,
    screwHeads: rear.heads,
    screwSlots: rear.slots,
    ear,
    collar,
    // `merge` disposes what it is given, so it is given copies.
    grooves: merge([b.panel.clone(), b.vents.clone(), rear.slots.clone()]),
    trim: merge([
      placed(ear, at(o.earX, HEAD.earY)),
      placed(ear, at(-o.earX, HEAD.earY, true)),
      placed(collar, at(0, o.hy)),
    ]),
  };
  cache.set(name, made);
  return made;
}
