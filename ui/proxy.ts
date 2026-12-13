import { NextResponse, type NextRequest } from "next/server";

// The computer's whole desktop (noVNC) is a WebSocket as well as pages, which a route
// handler cannot pass on; a rewrite can. The rewrite is made here, not in next.config:
// with `output: "standalone"` those are fixed when the app is built, and the runtime's
// address must be read when the request comes, as `app/rt` reads it, so that the port
// `docker/start.sh` gives the API holds. The runtime checks the session cookie the
// rewrite carries along and lets owners and admins in (`runtime/api/desktop.py`).
export function proxy(request: NextRequest) {
  const api = process.env.RUNTIME_API_URL ?? "http://127.0.0.1:8000";
  const { pathname, search } = request.nextUrl;
  const target = pathname.startsWith("/desktop/")
    ? `${api}/v1${pathname}${search}`
    : // The bots' public keys, for sites that check their signed requests
      // (`runtime/api/webbotauth.py`).
      `${api}/v1/web-bot-auth/directory`;
  return NextResponse.rewrite(new URL(target));
}

export const config = {
  matcher: ["/desktop/:path*", "/.well-known/http-message-signatures-directory"],
};
