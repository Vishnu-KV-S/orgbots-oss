import * as THREE from "three";

/**
 * Textures, generated on a canvas the first time they are asked for — no image
 * download. The finishes are smooth by design (a clear coat, brushed trim, glass), so
 * all that is left to draw is the soft shadow a bot casts on the floor and the glow
 * round its antenna's bulb.
 */

let cache: Record<string, THREE.Texture> | null = null;

function canvas(size: number, draw: (ctx: CanvasRenderingContext2D, size: number) => void) {
  const el = document.createElement("canvas");
  el.width = el.height = size;
  const ctx = el.getContext("2d");
  if (ctx) draw(ctx, size);
  return el;
}

/** The soft contact shadow under a bot. */
function contactShadow(size: number) {
  return canvas(size, (ctx, n) => {
    const g = ctx.createRadialGradient(n / 2, n / 2, 0, n / 2, n / 2, n / 2);
    g.addColorStop(0, "rgba(0,0,0,0.55)");
    g.addColorStop(0.35, "rgba(0,0,0,0.32)");
    g.addColorStop(0.7, "rgba(0,0,0,0.08)");
    g.addColorStop(1, "rgba(0,0,0,0)");
    ctx.fillStyle = g;
    ctx.fillRect(0, 0, n, n);
  });
}

/**
 * A soft white glow, tinted by the sprite that shows it.
 *
 * Drawn pixel by pixel as a bell curve, windowed so it reaches zero with zero slope
 * well inside the square: a gradient that falls linearly to its edge leaves a visible
 * rim where it stops, which a dark page shows plainly.
 */
function glow(size: number) {
  return canvas(size, (ctx, n) => {
    const img = ctx.createImageData(n, n);
    const half = n / 2;
    for (let y = 0; y < n; y++) {
      for (let x = 0; x < n; x++) {
        const r = Math.hypot(x + 0.5 - half, y + 0.5 - half) / half;
        // A bright core and a wide haze, both bells, faded fully out by r = 0.96.
        const w = Math.max(0, 1 - (r / 0.96) ** 2);
        const a = (0.85 * Math.exp(-r * r * 10) + 0.4 * Math.exp(-r * r * 2.4)) * w * w;
        const i = (y * n + x) * 4;
        img.data[i] = img.data[i + 1] = img.data[i + 2] = 255;
        img.data[i + 3] = Math.round(Math.min(1, a) * 255);
      }
    }
    ctx.putImageData(img, 0, 0);
  });
}

export function textures() {
  if (cache) return cache;
  const shadow = new THREE.CanvasTexture(contactShadow(128));
  shadow.colorSpace = THREE.SRGBColorSpace;
  const halo = new THREE.CanvasTexture(glow(256));
  halo.colorSpace = THREE.SRGBColorSpace;
  cache = { shadow, glow: halo };
  return cache;
}
