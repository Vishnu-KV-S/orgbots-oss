/**
 * The head's LED screen, painted into a canvas that `BotModel` shows as a texture
 * behind the glass. Ported from robot-heads (MIT, see LICENSE.robot-heads).
 *
 * The matrix covers the whole glass with the face area centred in it. Each frame the
 * state's face is composed into it (with a short glitch and cross-fade when the state
 * changes, and a bright line opening to the full screen when the head first appears),
 * the lit LEDs are drawn crisp over the dark lenses, then bloomed from a
 * one-pixel-per-LED image scaled up smooth.
 */

import * as THREE from "three";
import { COLS, FACES, type Grid, type HeadState, LIGHTS, ROWS, makeGrid, stillFace } from "./faces";
import type { HeadMotion } from "./motion";
import { glassOf, type Outline } from "./outline";

export type RGB = [number, number, number];

/** How far the screen image reaches past the glass, so the recess never shows a gap. */
const SCREEN_OVER = 0.035;

/** The screen image's half extents: the glass or the LED grid, whichever is bigger. */
export function screenOf(o: Outline) {
  const g = glassOf(o);
  return {
    hx: Math.max(g.hx, (COLS / 2) * o.pitch) + SCREEN_OVER,
    hy: Math.max(g.hy, (ROWS / 2) * o.pitch) + SCREEN_OVER,
  };
}

const smooth = (a: number, b: number, x: number) => {
  const t = Math.min(1, Math.max(0, (x - a) / (b - a)));
  return t * t * (3 - 2 * t);
};

export const mix = (a: RGB, b: RGB, t: number): RGB => [
  a[0] + (b[0] - a[0]) * t,
  a[1] + (b[1] - a[1]) * t,
  a[2] + (b[2] - a[2]) * t,
];

const canvas = (w: number, h: number) => {
  const c = document.createElement("canvas");
  c.width = Math.max(1, Math.ceil(w));
  c.height = Math.max(1, Math.ceil(h));
  return c;
};

/** The screen's background and the dark LEDs, which never change. */
function bakeBase(w: number, h: number, pitch: number, x0: number, y0: number, led: RGB) {
  const c = canvas(w, h);
  const ctx = c.getContext("2d")!;
  const g = ctx.createRadialGradient(w * 0.5, h * 0.45, 0, w * 0.5, h * 0.5, Math.max(w, h) * 0.65);
  g.addColorStop(0, "#111417");
  g.addColorStop(1, "#050607");
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, w, h);
  // Each LED a dark lens in a black grid, past the cells the faces use.
  const cell = pitch * 0.8;
  const off = (pitch - cell) / 2;
  const c0 = -Math.ceil(x0 / pitch);
  const c1 = Math.ceil((w - x0) / pitch);
  const r0 = -Math.ceil(y0 / pitch);
  const r1 = Math.ceil((h - y0) / pitch);
  ctx.fillStyle = `rgba(${Math.round(60 + led[0] * 0.12)},${Math.round(64 + led[1] * 0.12)},${Math.round(70 + led[2] * 0.12)},0.34)`;
  for (let r = r0; r < r1; r++)
    for (let q = c0; q < c1; q++) ctx.fillRect(x0 + q * pitch + off, y0 + r * pitch + off, cell, cell);
  // A faint highlight on the top edge of each lens.
  ctx.fillStyle = "rgba(255,255,255,0.05)";
  for (let r = r0; r < r1; r++)
    for (let q = c0; q < c1; q++)
      ctx.fillRect(x0 + q * pitch + off, y0 + r * pitch + off, cell, Math.max(1, cell * 0.16));
  return c;
}

/** Under the glass: a vignette toward the bezel. The glass itself is real geometry. */
function bakeVignette(w: number, h: number) {
  const c = canvas(w, h);
  const ctx = c.getContext("2d")!;
  const v = ctx.createRadialGradient(w / 2, h / 2, Math.min(w, h) * 0.3, w / 2, h / 2, Math.hypot(w, h) * 0.55);
  v.addColorStop(0, "rgba(0,0,0,0)");
  v.addColorStop(1, "rgba(0,0,0,0.5)");
  ctx.fillStyle = v;
  ctx.fillRect(0, 0, w, h);
  return c;
}

/** A hash of the matrix at 1/64 steps of brightness: equal for frames that look equal. */
function signature(v: Float32Array): number {
  let h = 2166136261;
  for (let i = 0; i < v.length; i++) h = Math.imul(h ^ Math.round(Math.min(1, v[i]) * 64), 16777619);
  return h >>> 0;
}

/**
 * The screen's texture is sRGB, so it is filtered and mipmapped in linear light, as
 * light is. But the browser cannot copy a canvas into an sRGB texture on the GPU: it
 * reads the canvas back and converts it on the CPU, and on a page of heads — nearly
 * every face changes every frame, a glance, a blink — those uploads cost more than
 * drawing every head.
 *
 * So the canvas goes up as plain bytes (`raw`, the fast GPU copy), and one quad copies
 * it into the sRGB texture the head shows (`texture`): decoded in the shader, encoded
 * again by the GPU as it is written, so the same bytes land where the old upload put
 * them, and the mipmaps are made from them the same way.
 */
const COPY = (() => {
  let made: { scene: THREE.Scene; camera: THREE.Camera; material: THREE.ShaderMaterial } | null = null;
  return () => {
    if (made) return made;
    const material = new THREE.ShaderMaterial({
      uniforms: { src: { value: null } },
      vertexShader: /* glsl */ `
        varying vec2 vUv;
        void main() {
          vUv = uv;
          gl_Position = vec4(position.xy, 0.0, 1.0);
        }`,
      fragmentShader: /* glsl */ `
        uniform sampler2D src;
        varying vec2 vUv;
        void main() {
          vec4 c = texture2D(src, vUv);
          // sRGB to linear; the target's sRGB encoding on write undoes it.
          vec3 lo = c.rgb * 0.0773993808;
          vec3 hi = pow(c.rgb * 0.9478672986 + 0.0521327014, vec3(2.4));
          gl_FragColor = vec4(mix(lo, hi, step(vec3(0.04045), c.rgb)), c.a);
        }`,
      depthTest: false,
      depthWrite: false,
      toneMapped: false,
    });
    const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), material);
    quad.frustumCulled = false;
    const scene = new THREE.Scene();
    scene.add(quad);
    made = { scene, camera: new THREE.Camera(), material };
    return made;
  };
})();

export class LedScreen {
  /** What the head shows: sRGB, mipmapped. */
  readonly texture: THREE.Texture;
  private readonly target: THREE.WebGLRenderTarget;
  /** The canvas as uploaded, plain bytes, copied into `target`. */
  private readonly raw: THREE.CanvasTexture;
  private readonly canvas: HTMLCanvasElement;
  /** Painted since it was last copied to the GPU. */
  private dirty = false;
  private readonly grid: Grid;
  private readonly prev: Grid;
  private readonly tiny: HTMLCanvasElement;
  private readonly tinyHalf: HTMLCanvasElement;
  private readonly tinyImg: ImageData;
  private readonly vignette: HTMLCanvasElement;
  private readonly pitch: number;
  private readonly x0: number;
  private readonly y0: number;
  private base: HTMLCanvasElement | null = null;
  private baseKey = "";
  /* what was last painted, so a face that has not changed is not painted again */
  private painted = "";

  /** `pxPerUnit`: the texture's resolution, in pixels per head unit. */
  constructor(outline: Outline, pxPerUnit: number) {
    const sc = screenOf(outline);
    const gl = glassOf(outline);
    this.canvas = canvas(sc.hx * 2 * pxPerUnit, sc.hy * 2 * pxPerUnit);
    this.grid = makeGrid(Math.ceil((gl.hx * 2) / outline.pitch), Math.ceil((gl.hy * 2) / outline.pitch));
    this.prev = makeGrid(this.grid.cols, this.grid.rows);
    this.tiny = canvas(this.grid.cols, this.grid.rows);
    this.tinyHalf = canvas(Math.ceil(this.grid.cols / 2), Math.ceil(this.grid.rows / 2));
    this.tinyImg = this.tiny.getContext("2d")!.createImageData(this.grid.cols, this.grid.rows);
    this.vignette = bakeVignette(this.canvas.width, this.canvas.height);
    this.pitch = outline.pitch * pxPerUnit;
    this.x0 = (this.canvas.width - this.pitch * this.grid.cols) / 2;
    this.y0 = (this.canvas.height - this.pitch * this.grid.rows) / 2;
    this.raw = new THREE.CanvasTexture(this.canvas);
    this.raw.colorSpace = THREE.NoColorSpace;
    this.raw.generateMipmaps = false;
    // Copied texel for texel.
    this.raw.minFilter = THREE.NearestFilter;
    this.raw.magFilter = THREE.NearestFilter;
    this.target = new THREE.WebGLRenderTarget(this.canvas.width, this.canvas.height, {
      colorSpace: THREE.SRGBColorSpace,
      depthBuffer: false,
      generateMipmaps: true,
      minFilter: THREE.LinearMipmapLinearFilter,
      magFilter: THREE.LinearFilter,
      anisotropy: 4,
    });
    this.texture = this.target.texture;
  }

  /** The LED colour for this frame: the state's own (red for an error) or the bot's. */
  static led(motion: HeadMotion | null, state: HeadState, own: RGB): RGB {
    const shown = motion ? motion.shown : state;
    const now = LIGHTS[shown].screen ?? own;
    if (motion && motion.switched < 0.3) {
      const was = LIGHTS[motion.previous].screen ?? own;
      return mix(was, now, motion.switched / 0.3).map(Math.round) as RGB;
    }
    return now;
  }

  /** Paint a frame. Without `motion`, the state's still face. */
  paint(motion: HeadMotion | null, state: HeadState, led: RGB) {
    const grid = this.compose(motion, state);
    // Drawing the canvas and uploading it is the expensive part, and a resting face
    // (eyes open between blinks, a still screen) is the same frame after frame: skip it
    // when no LED has changed by a visible step.
    const key = `${led.join(",")}|${signature(grid.v)}`;
    if (key === this.painted) return;
    this.painted = key;
    this.draw(grid, led);
    this.dirty = true;
  }

  /** Puts what was last painted on the GPU, if it is not there yet. */
  sync(gl: THREE.WebGLRenderer) {
    if (!this.dirty) return;
    this.dirty = false;
    this.raw.needsUpdate = true;
    const copy = COPY();
    copy.material.uniforms.src.value = this.raw;
    const was = gl.getRenderTarget();
    const autoClear = gl.autoClear;
    // The quad covers every texel.
    gl.autoClear = false;
    gl.setRenderTarget(this.target);
    gl.render(copy.scene, copy.camera);
    gl.setRenderTarget(was);
    gl.autoClear = autoClear;
  }

  private compose(motion: HeadMotion | null, state: HeadState): Grid {
    const grid = this.grid;
    const g = grid.v;
    const { cols, rows } = grid;
    g.fill(0);
    if (!motion) {
      FACES[state](grid, stillFace(state));
      return grid;
    }
    FACES[motion.shown](grid, motion.face);
    // A cross-fade from the last face, with a flicker of glitch.
    if (motion.switched < 0.3) {
      const p = this.prev;
      p.v.fill(0);
      FACES[motion.previous](p, { ...motion.face, time: motion.face.time + 10 });
      const k = motion.switched / 0.3;
      for (let i = 0; i < g.length; i++) g[i] = g[i] * k + p.v[i] * (1 - k);
      if (motion.switched < 0.13) {
        const seed = Math.floor(motion.time * 30);
        for (let r = 0; r < rows; r++) {
          const shift = Math.floor((Math.sin(seed * 12.9 + r * 78.2) * 0.5 + 0.5) * 3) - 1;
          if (!shift) continue;
          const row = g.slice(r * cols, (r + 1) * cols);
          for (let c = 0; c < cols; c++) g[r * cols + c] = row[(c - shift + cols) % cols];
        }
        for (let i = 0; i < g.length; i++) if (Math.sin(i * 91.7 + seed * 3.1) > 0.93) g[i] = Math.max(g[i], 0.3);
      }
    }
    // Switching on: a bright line that opens to the full screen.
    if (motion.age < 0.55) {
      const open = smooth(0.08, 0.5, motion.age) * (rows / 2 + 0.5);
      for (let r = 0; r < rows; r++) {
        const d = Math.abs(r - (rows - 1) / 2);
        for (let c = 0; c < cols; c++) {
          const i = r * cols + c;
          if (d > open) g[i] = 0;
          else if (d > open - 1.2) g[i] = Math.max(g[i], 0.85 * (1 - motion.age / 0.55));
        }
      }
    }
    return grid;
  }

  private draw(grid: Grid, led: RGB) {
    const key = led.join(",");
    if (key !== this.baseKey) {
      this.baseKey = key;
      this.base = bakeBase(this.canvas.width, this.canvas.height, this.pitch, this.x0, this.y0, led);
    }
    const ctx = this.canvas.getContext("2d")!;
    const { cols, rows, v: g } = grid;
    const { pitch, x0, y0 } = this;
    ctx.globalCompositeOperation = "source-over";
    ctx.globalAlpha = 1;
    ctx.drawImage(this.base!, 0, 0);
    const core = mix(led, [255, 255, 255], 0.6);
    const coreCss = `rgb(${core.map(Math.round).join(",")})`;
    const bleedCss = `rgb(${led.map(Math.round).join(",")})`;
    const cell = pitch * 0.8;
    const off = (pitch - cell) / 2;
    for (let r = 0; r < rows; r++) {
      for (let c = 0; c < cols; c++) {
        const v = g[r * cols + c];
        if (v < 0.01) continue;
        ctx.globalAlpha = Math.min(1, v * 0.4);
        ctx.fillStyle = bleedCss;
        ctx.fillRect(x0 + c * pitch + off * 0.4, y0 + r * pitch + off * 0.4, pitch - off * 0.8, pitch - off * 0.8);
        ctx.globalAlpha = Math.min(1, v);
        ctx.fillStyle = coreCss;
        ctx.fillRect(x0 + c * pitch + off, y0 + r * pitch + off, cell, cell);
      }
    }
    // Bloom: the matrix at one pixel per LED, scaled up smooth.
    const d = this.tinyImg.data;
    for (let i = 0; i < cols * rows; i++) {
      d[i * 4] = led[0];
      d[i * 4 + 1] = led[1];
      d[i * 4 + 2] = led[2];
      d[i * 4 + 3] = Math.round(Math.min(1, g[i]) * 255);
    }
    this.tiny.getContext("2d")!.putImageData(this.tinyImg, 0, 0);
    const h = this.tinyHalf.getContext("2d")!;
    h.clearRect(0, 0, this.tinyHalf.width, this.tinyHalf.height);
    h.imageSmoothingEnabled = true;
    h.drawImage(this.tiny, 0, 0, this.tinyHalf.width, this.tinyHalf.height);
    ctx.imageSmoothingEnabled = true;
    ctx.globalCompositeOperation = "lighter";
    ctx.globalAlpha = 0.7;
    ctx.drawImage(this.tiny, x0, y0, cols * pitch, rows * pitch);
    ctx.globalAlpha = 0.65;
    ctx.drawImage(this.tinyHalf, x0 - pitch, y0 - pitch, (cols + 2) * pitch, (rows + 2) * pitch);
    ctx.globalCompositeOperation = "source-over";
    ctx.globalAlpha = 1;
    ctx.drawImage(this.vignette, 0, 0);
  }

  dispose() {
    this.raw.dispose();
    this.target.dispose();
    // A disposed screen painted again (React may clean up an effect and keep the
    // component, in development) is copied again.
    this.painted = "";
  }
}
