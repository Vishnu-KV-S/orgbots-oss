// Progressive blur for a screen edge, as iOS draws under its bars: the blur is
// strongest at the edge and falls smoothly to nothing where the band ends, in one
// pass, so there is no seam and no stack of blurs to pay for every frame.
#version 460 core
#include <flutter/runtime_effect.glsl>

precision mediump float;

uniform vec2 uSize;      // set by the engine: the size of the input texture
uniform vec2 uBand;      // the band's top and bottom, in the texture's pixels
uniform float uRadius;   // the blur radius at the edge, in pixels
uniform float uTop;      // 1 when the edge is the band's top, 0 when its bottom
uniform sampler2D uTexture;

out vec4 fragColor;

// The most samples a pixel takes, at the edge where the blur is widest. Inward the
// blur narrows, and so does the count: about one sample per 0.8 px of radius, never
// under 14. Most of the band is past its middle, so a frame costs a fraction of a
// fixed count, with the edge as smooth as before.
const int MAX_TAPS = 64;
const float GOLDEN = 2.39996323;

void main() {
  vec2 p = FlutterFragCoord().xy;
  float t = clamp((p.y - uBand.x) / max(uBand.y - uBand.x, 1.0), 0.0, 1.0);
  float s = uTop > 0.5 ? 1.0 - t : t;
  // Eased so the blur leaves off with no slope: nothing marks where it ends.
  s = s * s * (3.0 - 2.0 * s);
  float r = uRadius * s;
  vec2 uv = p / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  vec4 sum = texture(uTexture, uv);
  if (r < 0.75) {
    fragColor = sum;
    return;
  }
  float total = 1.0;
  float n = clamp(floor(r / 0.8), 14.0, float(MAX_TAPS));
  // A spiral of samples over a disc, nearer ones weighted more, as a gaussian is.
  for (int i = 1; i <= MAX_TAPS; i++) {
    float f = float(i);
    if (f > n) {
      break;
    }
    float d = sqrt(f / n);
    float a = f * GOLDEN;
    vec2 o = vec2(cos(a), sin(a)) * d * r;
    // Never past the band's outer edge: there is the status bar, or outside a sheet the
    // dimmed page, which would smear in dark.
    vec2 at = p + o;
    at.y = uTop > 0.5 ? max(at.y, uBand.x) : min(at.y, uBand.y);
    vec2 q = at / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
    q.y = 1.0 - q.y;
#endif
    float w = exp(-2.0 * d * d);
    sum += texture(uTexture, q) * w;
    total += w;
  }
  fragColor = sum / total;
}
