import type { NextConfig } from "next";

const config: NextConfig = {
  // The runtime API is reached through `app/rt/[...path]/route.ts` rather than
  // through a rewrite, because one of the endpoints is an SSE tail and a route
  // handler is where we can hand the upstream body straight back as a stream.
  reactStrictMode: true,
  // `next build` also writes a self-contained server (`.next/standalone/server.js`),
  // which is what the single-container image runs. `next dev` is unaffected.
  output: "standalone",
  // Nothing uses `next/image`, so its optimizer (`/_next/image`) is not served at all:
  // an endpoint that fetches and decodes images is attack surface with no user.
  images: { unoptimized: true },
  // `/desktop/*` and the bots' key directory are rewritten in `proxy.ts`, at request
  // time: rewrites here would be fixed at build time.

  // Every response, the desktop's pages among them. Everything the app loads is its own
  // (the runtime is reached through `/rt`), so the policy names nothing else. Scripts
  // keep 'unsafe-inline' for the theme script in `app/layout.tsx` and Next's own inline
  // hydration data; `next dev` needs 'unsafe-eval' as well, so the policy is only sent
  // by a production build.
  async headers() {
    const csp = [
      "default-src 'self'",
      "script-src 'self' 'unsafe-inline'",
      "style-src 'self' 'unsafe-inline'",
      // `https:` for a reseller's logo, which lives on their own site.
      "img-src 'self' data: blob: https:",
      "media-src 'self' blob:",
      "font-src 'self' data:",
      "connect-src 'self'",
      "frame-src 'self'",
      "frame-ancestors 'self'",
      "object-src 'none'",
      "base-uri 'self'",
      "form-action 'self'",
    ].join("; ");
    const always = [
      { key: "X-Content-Type-Options", value: "nosniff" },
      { key: "X-Frame-Options", value: "SAMEORIGIN" },
      { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
      { key: "Permissions-Policy", value: "camera=(), geolocation=(), microphone=(self)" },
      // Ignored by browsers over plain http, so harmless on localhost.
      { key: "Strict-Transport-Security", value: "max-age=31536000; includeSubDomains" },
    ];
    const production = process.env.NODE_ENV === "production";
    return [
      {
        source: "/:path*",
        headers: production ? [...always, { key: "Content-Security-Policy", value: csp }] : always,
      },
    ];
  },
};

export default config;
