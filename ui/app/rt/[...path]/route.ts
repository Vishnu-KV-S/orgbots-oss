import { type NextRequest } from "next/server";

/**
 * Same-origin proxy to the runtime API.
 *
 * It exists for two reasons. The browser gets a same-origin URL, so the API
 * needs no CORS configuration and stays a private service. And an SSE tail is
 * handed back as the upstream `ReadableStream` untouched — buffering it into a
 * string would turn a live tail into a request that never finishes.
 *
 * **This file is where the surface's shape is enforced, and it is asymmetric on
 * purpose:**
 *
 *     GET                        /v1/observe/*, /v1/control/*, /v1/bots*, /v1/computer*,
 *                                /v1/vault*, /v1/skills*, /v1/marketplace*, /v1/groups*,
 *                                /v1/connectors*, /v1/push*, /v1/templates*, /v1/auth*,
 *                                /v1/members*, /v1/admin*, /v1/x*, /v1/sheets*, /v1/calc*,
 *                                /v1/calendar*, /v1/platform*, /v1/reseller*, /v1/billing*,
 *                                /v1/ai-keys*, /v1/brand*, /v1/usage*, /healthz
 *     POST, PUT, PATCH, DELETE   /v1/control/*, /v1/bots*, /v1/computer*, /v1/vault*,
 *                                /v1/skills*, /v1/marketplace*, /v1/groups*,
 *                                /v1/projects*, /v1/main*, /v1/models*, /v1/connectors*, /v1/push*, /v1/templates*, /v1/auth*,
 *                                /v1/members*, /v1/admin*, /v1/x*, /v1/sheets*, /v1/calc*,
 *                                /v1/calendar*, /v1/platform*, /v1/reseller*, /v1/billing*,
 *                                /v1/ai-keys* only
 *
 * `/v1/observe` stays GET-only because it is read-only *by construction* — every
 * statement in `runtime/api/observe.py` is a SELECT — and a proxy that forwarded a
 * POST there would be claiming a capability the upstream does not have. It would
 * answer 405, so the refusal is not load-bearing; stating it here keeps the two
 * halves legible in one place.
 *
 * Writes go to `/v1/control`, which is not a hole in that guarantee: every verb
 * there goes through `RunService`, the kill switch, the spec compiler and the
 * spec-root confinement check. The viewer is no longer only a viewer, and the
 * honest statement of what it may do is this allowlist.
 *
 * `/v1/bots` and `/v1/computer` are the bot surface, and they are writable for the
 * same reason `/v1/control` is: every message typed to a bot becomes a run through
 * `RunService`, and every click a person makes on a bot's screen is refused by the
 * computer unless that person has taken control of it. Screenshots and a drive file's
 * bytes are the non-JSON responses that pass through here; the body is forwarded
 * untouched, and a `Range` request (a video seeking) is forwarded with it.
 *
 * `/v1/skills` and `/v1/marketplace` are the organization's library of how-tos that
 * every bot reads; writing one changes what bots are told, never what they may do.
 * `/v1/connectors` are the apps (MCP servers) bots may call; no response carries a
 * connector's token, only whether one is set.
 *
 * `/v1/drafts` is the assistant that drafts a new agent from what the person says
 * (`runtime/api/project_draft.py`): a model call that returns a draft, saving nothing.
 *
 * `/v1/sheets` are the spreadsheets of a project or a person's main space, and
 * `/v1/calc` is the calculator over the same formula language; an export is a file
 * download, passed through with its `Content-Disposition`.
 *
 * `/v1/platform`, `/v1/reseller`, `/v1/billing` and `/v1/ai-keys` are a hosted runtime's
 * panels, plans and keys (`runtime/api/platform.py`, `reseller.py`, `billing.py`); no
 * response from them carries a key, only its last four characters. The payment
 * providers' webhooks (`/v1/billing/webhooks/*`) are reached here too, and are
 * authenticated upstream by each provider's signature, not by a session. `/v1/brand` is
 * public and read-only: how the sign-in page looks for a reseller's link or domain.
 *
 * `/v1/vault` lists saved logins by site and hint and can delete one; no response
 * from it carries a value. A credential card's answer is a POST under `/v1/bots`,
 * and like every body it passes through here as text, unparsed and unlogged.
 *
 * **Signing in.** With members (`RUNTIME_AUTH_MODE=members`) the runtime knows who is
 * calling from the session cookie, so the cookie is forwarded — only it, not every
 * cookie the browser holds for this origin — and a response's `Set-Cookie` and
 * redirect come back untouched (single sign-on's callback is a redirect that sets the
 * session). A write whose `Origin` is another site is refused here: the cookie is
 * SameSite=Lax, and this is the second lock on the same door. A sign-in in flight also
 * has `aor_signin`, binding a provider's callback to the browser that started it, and
 * it is forwarded the same way.
 *
 * A method that is not one of the five is unroutable: Next only calls the
 * handlers a route file exports.
 */

const UPSTREAM = process.env.RUNTIME_API_URL ?? "http://127.0.0.1:8000";

const BOTS = [
  "v1/bots",
  "v1/computer",
  "v1/vault",
  "v1/skills",
  "v1/marketplace",
  "v1/groups",
  "v1/projects",
  "v1/drafts",
  "v1/main",
  "v1/models",
  "v1/connectors",
  "v1/push",
  "v1/templates",
  "v1/auth",
  "v1/members",
  "v1/admin",
  "v1/x",
  "v1/sheets",
  "v1/calc",
  "v1/calendar",
  "v1/platform",
  "v1/reseller",
  "v1/billing",
  "v1/ai-keys",
  // Agents working together: what needs the person, and requests between agents.
  "v1/inbox",
  "v1/requests",
];
const SESSION_COOKIE = "aor_session";
const SIGN_IN_COOKIE = "aor_signin";
const REFERRAL_COOKIE = "aor_ref";
/** A sign-in waiting for its authenticator code (two-step sign-in). */
const SECOND_STEP_COOKIE = "aor_second_step";
// `/v1/usage` reads the usage ledger and has no write route, so it is GET-only, like
// `/v1/observe`.
const READABLE = ["v1/observe/", "v1/control/", "healthz", "v1/brand", "v1/usage", ...BOTS];
const WRITABLE = ["v1/control/", ...BOTS];

export const dynamic = "force-dynamic";

/**
 * Whether a write's `Origin` is this site. It is compared with the host the browser
 * addressed (`Host`, or `X-Forwarded-Host` behind a proxy), not `request.nextUrl.origin`:
 * a server bound to 0.0.0.0, as in the single container, reports that as its origin,
 * and every same-site write from `localhost:3000` would be refused.
 */
function sameSite(request: NextRequest, origin: string) {
  const host = request.headers.get("x-forwarded-host") ?? request.headers.get("host");
  try {
    return host !== null && new URL(origin).host === host;
  } catch {
    return false;
  }
}

function pick(from: Headers, names: string[]): Record<string, string> {
  const out: Record<string, string> = {};
  for (const name of names) {
    const value = from.get(name);
    if (value) out[name] = value;
  }
  return out;
}

function refuse(target: string, method: string) {
  return Response.json(
    { detail: `refused: ${method} ${target} is not proxied` },
    { status: 403 },
  );
}

/**
 * The path as the runtime will see it, or null. Next hands the segments over decoded,
 * so `..%2F` arrives as `../` — and `fetch` would resolve it after the allowlist had
 * passed `v1/bots/../../v1/runs`. A segment that is empty, a dot, or carries a slash,
 * backslash, `?`, `#` or control character is refused rather than normalised.
 */
function cleanTarget(segments: string[]): string | null {
  for (const segment of segments) {
    if (segment === "" || segment === "." || segment === "..") return null;
    if (/[\\/?#\u0000-\u001f\u007f]/.test(segment)) return null;
  }
  return segments.join("/");
}

async function forward(request: NextRequest, segments: string[], allowed: string[]) {
  const target = cleanTarget(segments);
  if (target === null) {
    return Response.json({ detail: "refused: not a runtime path" }, { status: 400 });
  }
  const permitted = allowed.some((prefix) =>
    prefix.endsWith("/")
      ? target.startsWith(prefix)
      : target === prefix || target.startsWith(`${prefix}/`),
  );
  if (!permitted) {
    return refuse(target, request.method);
  }
  const origin = request.headers.get("origin");
  if (request.method !== "GET" && origin && !sameSite(request, origin)) {
    return Response.json({ detail: "refused: a write from another site" }, { status: 403 });
  }
  const session = request.cookies.get(SESSION_COOKIE)?.value;
  const signIn = request.cookies.get(SIGN_IN_COOKIE)?.value;
  // A hosted runtime's sign-up keeps the reseller link it came by for the length of
  // the sign-in (`runtime/api/auth.py`), so the callback can make it that reseller's.
  const referral = request.cookies.get(REFERRAL_COOKIE)?.value;
  const secondStep = request.cookies.get(SECOND_STEP_COOKIE)?.value;
  const cookie = [
    ...(session ? [`${SESSION_COOKIE}=${session}`] : []),
    ...(signIn ? [`${SIGN_IN_COOKIE}=${signIn}`] : []),
    ...(referral ? [`${REFERRAL_COOKIE}=${referral}`] : []),
    ...(secondStep ? [`${SECOND_STEP_COOKIE}=${secondStep}`] : []),
  ].join("; ");

  const url = `${UPSTREAM}/${target}${request.nextUrl.search}`;
  // The body is read as text and passed through rather than parsed: this proxy has
  // no opinion about the payload, and one that re-serialised JSON would be a second
  // place a request could be changed on its way to the runtime.
  const hasBody = request.method !== "GET" && request.method !== "DELETE";
  // A file uploaded as its bytes (`application/octet-stream`) is streamed through as it
  // arrives, never read whole: it can be hundreds of megabytes, and it is not text.
  const streamed =
    hasBody && request.headers.get("content-type") === "application/octet-stream";
  const body = streamed ? request.body : hasBody ? await request.text() : undefined;

  let upstream: Response;
  try {
    upstream = await fetch(url, {
      method: request.method,
      headers: {
        accept: request.headers.get("accept") ?? "application/json",
        ...(request.headers.get("x-organization-id")
          ? { "x-organization-id": request.headers.get("x-organization-id") as string }
          : {}),
        ...(cookie ? { cookie } : {}),
        "user-agent": request.headers.get("user-agent") ?? "",
        // A video or audio player asks for byte ranges as it plays and seeks, and checks
        // what it already holds is still current.
        ...pick(request.headers, ["range", "if-range", "if-none-match"]),
        ...(streamed && request.headers.get("content-length")
          ? { "content-length": request.headers.get("content-length") as string }
          : {}),
        ...(hasBody
          ? { "content-type": request.headers.get("content-type") ?? "application/json" }
          : {}),
        // The payment providers sign their webhooks (`/v1/billing/webhooks/*`), and the
        // runtime needs the address a visitor came to for a reseller's domain.
        ...pick(request.headers, [
          "stripe-signature",
          "x-razorpay-signature",
          "x-razorpay-event-id",
          ...(target.startsWith("v1/billing/webhooks/") ? ["authorization"] : []),
        ]),
        "x-forwarded-host":
          request.headers.get("x-forwarded-host") ?? request.headers.get("host") ?? "",
      },
      body,
      // Required by `fetch` to send a stream as the body.
      ...(streamed ? { duplex: "half" } : {}),
      signal: request.signal,
      cache: "no-store",
      redirect: "manual",
    });
  } catch (error) {
    // A dead runtime is the single most likely thing to be wrong. Which URL was tried
    // and why goes to the server's log; the browser is told only that it is down, not
    // where inside our network the runtime lives.
    console.error(`runtime API unreachable at ${UPSTREAM}:`, error);
    return Response.json({ detail: "the runtime is unreachable" }, { status: 502 });
  }

  const headers = new Headers();
  const contentType = upstream.headers.get("content-type");
  if (contentType) headers.set("content-type", contentType);
  // A file's bytes keep what a player needs to seek: the range, and the length — unless
  // the body was compressed, when `fetch` has already unpacked it and the length is wrong.
  // And what the runtime says about how a file may run: a served file's sandbox CSP
  // and nosniff are its second lock against a stored page running as this site.
  const passed = [
    "content-range",
    "accept-ranges",
    "content-disposition",
    "etag",
    "content-security-policy",
    "x-content-type-options",
  ];
  if (!upstream.headers.get("content-encoding")) passed.push("content-length");
  for (const name of passed) {
    const value = upstream.headers.get(name);
    if (value) headers.set(name, value);
  }
  // Nothing is cached — except a file's bytes, which carry an ETag and say themselves
  // how long they keep: a video replayed or sought back over is not fetched again.
  const etag = upstream.headers.get("etag");
  headers.set(
    "cache-control",
    etag ? (upstream.headers.get("cache-control") ?? "private, no-cache") : "no-store, no-transform",
  );
  for (const cookie of upstream.headers.getSetCookie()) headers.append("set-cookie", cookie);
  const location = upstream.headers.get("location");
  if (location) headers.set("location", location);

  return new Response(upstream.body, { status: upstream.status, headers });
}

// `RouteContext<'/rt/[...path]'>` is a global helper Next generates types for during
// `next dev` / `next build`, so the params shape follows the route rather than being
// restated here and drifting from it.
type Context = RouteContext<"/rt/[...path]">;

export async function GET(request: NextRequest, context: Context) {
  const { path } = await context.params;
  return forward(request, path, READABLE);
}

export async function POST(request: NextRequest, context: Context) {
  const { path } = await context.params;
  return forward(request, path, WRITABLE);
}

export async function PUT(request: NextRequest, context: Context) {
  const { path } = await context.params;
  return forward(request, path, WRITABLE);
}

export async function PATCH(request: NextRequest, context: Context) {
  const { path } = await context.params;
  return forward(request, path, WRITABLE);
}

export async function DELETE(request: NextRequest, context: Context) {
  const { path } = await context.params;
  return forward(request, path, WRITABLE);
}
