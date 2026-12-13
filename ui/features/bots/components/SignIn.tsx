"use client";

import {
  type CSSProperties,
  createContext,
  useContext,
  useEffect,
  useState,
  useSyncExternalStore,
} from "react";
import {
  ChatBubbleLeftRightIcon,
  ClipboardDocumentCheckIcon,
  EyeIcon,
} from "@/components/icons";
import { ErrorNotice, LogoMark, PRODUCT_NAME } from "@/components/ui";
import { type BrandInfo, getBrand } from "@/lib/api/platform";
import {
  type Appearance,
  BotFace,
  BotStage,
  type Mood,
  PRESETS,
} from "../avatar";
import {
  type OAuthProvider,
  type Role,
  acceptLink,
  authMe,
  finishSecondStep,
  linkInfo,
  oauthStartUrl,
  startSSO,
} from "@/lib/api/bots";

/**
 * Signing in, when the runtime has members (`RUNTIME_AUTH_MODE=members`).
 *
 * A link from an admin (or the CLI) opens this page with `?link=`: an invitation to
 * join, or a sign-in for someone who already has. Otherwise the person gives their
 * work email and, if their organization set up single sign-on for its domain, goes to
 * their identity provider and comes back signed in — or, when the server has an app with
 * Google or GitHub, continues with one of those. `?error=` is why the last attempt
 * failed, and `?return_to=` is where to go after (a path on this site only).
 *
 * On a hosted runtime the page wears a reseller's brand — from `?ref=<code>` on their
 * sign-up link, or from the domain it is served on — and a Google or GitHub sign-up
 * carries the code along, so the new workspace is theirs. When sign-ups are open the page
 * says so: anyone may create an account by continuing with Google or GitHub.
 *
 * `?step=code` is a sign-in's second step, for a member who signs in with an
 * authenticator app too: the first step left a cookie, and the code (or a recovery
 * code) turns it into a session.
 */
export function SignIn() {
  const [params, setParams] = useState<URLSearchParams | null>(null);
  const [providers, setProviders] = useState<OAuthProvider[]>([]);
  const [brand, setBrand] = useState<BrandInfo | null>(null);
  useEffect(() => {
    const now = new URLSearchParams(window.location.search);
    setParams(now);
    void getBrand(referral(now)).then(setBrand, () => undefined);
    if (!now.get("link")) {
      void authMe().then(
        (me) => {
          if (me.mode === "none" || me.member)
            window.location.replace(returnTo(now));
          else setProviders(me.providers ?? []);
        },
        () => undefined,
      );
    }
  }, []);
  useEffect(() => {
    const name = brand?.brand.app_name;
    if (name) document.title = `Sign in · ${name}`;
  }, [brand]);
  if (!params) return null;
  const link = params.get("link");
  const look = brand?.brand;
  const accent =
    look?.accent && /^#[0-9a-f]{6}$/i.test(look.accent) ? look.accent : null;
  const style = accent
    ? ({
        "--signal": accent,
        "--signal-wash": `${accent}1f`,
        "--signal-glow": `${accent}47`,
      } as CSSProperties)
    : undefined;
  const step = params.get("step") === "code" ? "code" : link ? "link" : "sso";
  return (
    <AuthShell
      appName={look?.app_name || PRODUCT_NAME}
      logoUrl={look?.logo_url}
      style={style}
      foot={
        look?.support_email && (
          <>
            Need help?{" "}
            <a href={`mailto:${look.support_email}`}>{look.support_email}</a>
          </>
        )
      }
    >
      {step === "code" ? (
        <SecondStep after={returnTo(params)} />
      ) : step === "link" ? (
        <AcceptLink token={link!} after={returnTo(params)} />
      ) : (
        <SSO
          params={params}
          providers={providers}
          signupOpen={brand?.signup_open ?? false}
          referral={brand?.reseller?.code ?? referral(params)}
        />
      )}
    </AuthShell>
  );
}

/**
 * How the form is going, for the bots on the art panel to react to: listening while a field
 * has focus, thinking while it signs in, upset at an error, glad when it is through.
 */
type FormState = "busy" | "error" | "done" | null;
const ReactTo = createContext<(state: FormState) => void>(() => undefined);

/** Reports this form's state to the bots: call it with what the form is doing now. */
function useBotsReactTo(state: FormState) {
  const report = useContext(ReactTo);
  useEffect(() => report(state), [report, state]);
}

const NARROW = "(max-width: 860px)";
const subscribeNarrow = (on: () => void) => {
  const query = window.matchMedia(NARROW);
  query.addEventListener("change", on);
  return () => query.removeEventListener("change", on);
};
/** One column on a phone (and in the mobile app's sign-in web view). */
function useNarrow() {
  return useSyncExternalStore(
    subscribeNarrow,
    () => window.matchMedia(NARROW).matches,
    () => false,
  );
}

const preset = (name: string): Appearance =>
  (PRESETS.find((p) => p.name === name) ?? PRESETS[0]).appearance;

/** The crew on the art panel: Orbit in the middle, the rest of the team around it.
 * Sizes are for a wide screen, then a phone; `wide` bots are left out on a phone. */
const CREW: {
  name: string;
  size: [number, number];
  mood: Mood;
  lift: number;
  wide?: boolean;
}[] = [
  { name: "Sprout", size: [72, 0], mood: "idle", lift: 40, wide: true },
  { name: "Cubey", size: [108, 54], mood: "idle", lift: 12 },
  { name: "Orbit", size: [200, 96], mood: "idle", lift: 0 },
  { name: "Beacon", size: [108, 54], mood: "idle", lift: 12 },
  { name: "Telly", size: [72, 0], mood: "thinking", lift: 40, wide: true },
];

/** What the product does, under the bots. */
const POINTS = [
  {
    Icon: ChatBubbleLeftRightIcon,
    title: "Chat and delegate",
    text: "Hand off work in plain words.",
  },
  {
    Icon: ClipboardDocumentCheckIcon,
    title: "Approve what matters",
    text: "Nothing important happens without you.",
  },
  { Icon: EyeIcon, title: "Watch them work", text: "See every step, live." },
];

/**
 * The frame every signed-out screen shares. A bar with the product's mark; under it, on
 * the left, the step's headline over one card holding the form, and on the right a
 * panel of art: the crew of bots on a warm glow (the mobile app's connect screen wears
 * the same), with a line about the product. On a narrow screen the panel shrinks to a
 * band of bots above the form. The workspace's two-step gate wears it as well, so
 * everything a person sees before they are in looks like one place.
 */
export function AuthShell({
  appName = PRODUCT_NAME,
  logoUrl,
  style,
  wide = false,
  foot,
  children,
}: {
  appName?: string;
  logoUrl?: string | null;
  style?: CSSProperties;
  /** A wider form, for a step that holds more than a field (the QR code to scan). */
  wide?: boolean;
  /** A quiet line under the card. */
  foot?: React.ReactNode;
  children: React.ReactNode;
}) {
  const narrow = useNarrow();
  const [state, setState] = useState<FormState>(null);
  const [focused, setFocused] = useState(false);
  const lead: Mood =
    state === "done"
      ? "happy"
      : state === "busy"
        ? "thinking"
        : state === "error"
          ? "error"
          : focused
            ? "listening"
            : "idle";
  return (
    <BotStage>
      <main className="signin" style={style}>
        <header className="signin-top">
          <div className="signin-brand">
            {logoUrl ? (
              // eslint-disable-next-line @next/next/no-img-element
              <img className="signin-logo" src={logoUrl} alt="" />
            ) : (
              <LogoMark className="signin-mark" />
            )}
            <span className="signin-name">{appName}</span>
          </div>
        </header>
        <div className="signin-body">
          <section
            className="signin-side"
            onFocusCapture={(e) =>
              setFocused(e.target instanceof HTMLInputElement)
            }
            onBlurCapture={() => setFocused(false)}
          >
            <ReactTo.Provider value={setState}>
              <div className={wide ? "signin-col wide" : "signin-col"}>
                {children}
              </div>
            </ReactTo.Provider>
            {foot && <p className="signin-support">{foot}</p>}
          </section>
          <aside className="signin-art" aria-hidden="true">
            <div className="signin-crew">
              {CREW.filter((bot) => !narrow || !bot.wide).map((bot) => (
                <span
                  key={bot.name}
                  className="signin-bot"
                  style={
                    {
                      "--lift": `${narrow ? bot.lift / 2 : bot.lift}px`,
                    } as CSSProperties
                  }
                >
                  <BotFace
                    appearance={preset(bot.name)}
                    mood={
                      bot.name === "Orbit"
                        ? lead
                        : state === "done"
                          ? "happy"
                          : bot.mood
                    }
                    size={bot.size[narrow ? 1 : 0]}
                    seed={bot.name}
                    interactive={!narrow}
                    grounded
                  />
                </span>
              ))}
            </div>
            <div className="signin-story">
              <p className="signin-eyebrow">Persistent AI employees</p>
              <h2>Take it off my plate, then show me.</h2>
              <p className="signin-story-lead">
                Your agents browse, write and run routines for you, and ask
                before anything that matters.
              </p>
              <ul className="signin-points">
                {POINTS.map(({ Icon, title, text }) => (
                  <li key={title}>
                    <span className="signin-point-icon">
                      <Icon />
                    </span>
                    <span>
                      <strong>{title}</strong>
                      {text}
                    </span>
                  </li>
                ))}
              </ul>
            </div>
          </aside>
        </div>
      </main>
    </BotStage>
  );
}

/** A step's title, and a line under it saying what to do. */
export function AuthHead({
  title,
  children,
}: {
  title: React.ReactNode;
  children?: React.ReactNode;
}) {
  return (
    <header className="signin-head">
      <h1>{title}</h1>
      {children && <p>{children}</p>}
    </header>
  );
}

/** A reseller's code from their sign-up link (`?ref=`), if it looks like one. */
function referral(params: URLSearchParams): string {
  const ref = (params.get("ref") ?? "").trim();
  return /^[A-Za-z0-9_-]{1,64}$/.test(ref) ? ref : "";
}

function returnTo(params: URLSearchParams): string {
  // A path on this site and nothing else: `/\evil.com` is `//evil.com` to a browser, and
  // a tab or newline inside the path is dropped before it is read.
  const value = params.get("return_to") ?? "/";
  if (!/^\/(?![/\\])[^\\\u0000-\u001f\u007f]*$/.test(value)) return "/";
  if (typeof window === "undefined") return value;
  try {
    return new URL(value, window.location.origin).origin ===
      window.location.origin
      ? value
      : "/";
  } catch {
    return "/";
  }
}

const ROLE: Record<Role, string> = {
  owner: "an owner",
  admin: "an admin",
  member: "a member",
};

function AcceptLink({ token, after }: { token: string; after: string }) {
  const [info, setInfo] = useState<Awaited<ReturnType<typeof linkInfo>> | null>(
    null,
  );
  const [error, setError] = useState<string | null>(null);
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(false);
  useBotsReactTo(done ? "done" : busy ? "busy" : error ? "error" : null);
  useEffect(() => {
    linkInfo(token).then(setInfo, (cause: Error) => setError(cause.message));
  }, [token]);

  const go = async () => {
    setBusy(true);
    setError(null);
    try {
      const accepted = await acceptLink(token, name.trim());
      setDone(true);
      window.location.replace(
        accepted.second_step
          ? `/signin?step=code&return_to=${encodeURIComponent(after)}`
          : after,
      );
    } catch (cause) {
      setError((cause as Error).message);
      setBusy(false);
    }
  };

  if (error && !info) {
    return (
      <>
        <AuthHead title="This link doesn't work">
          Ask whoever sent it for a new one, or{" "}
          <a href="/signin">sign in another way</a>.
        </AuthHead>
        <div className="signin-box">
          <ErrorNotice>{error}</ErrorNotice>
        </div>
      </>
    );
  }
  if (!info) {
    return (
      <AuthHead title="Checking your link…">
        <span className="signin-pending" aria-hidden="true" />
      </AuthHead>
    );
  }
  const org = info.organization || "the organization";
  return (
    <>
      <AuthHead title={info.joining ? <>Join {org}</> : <>Sign in to {org}</>}>
        {info.joining ? (
          <>You&apos;re invited as {ROLE[info.role]}.</>
        ) : (
          "Welcome back."
        )}
      </AuthHead>
      <div className="form signin-form signin-box">
        <div className="signin-who">
          <span className="signin-avatar" aria-hidden="true">
            {(info.email[0] ?? "?").toUpperCase()}
          </span>
          <span>{info.email}</span>
        </div>
        {info.joining && (
          <label>
            Your name
            <input
              autoFocus
              value={name}
              maxLength={80}
              onChange={(e) => setName(e.target.value)}
              placeholder="How teammates will see you"
              onKeyDown={(e) => e.key === "Enter" && void go()}
            />
            <small className="signin-hint">
              Shown on what you say to shared agents.
            </small>
          </label>
        )}
        {error && <ErrorNotice>{error}</ErrorNotice>}
        <button
          type="button"
          className="pbtn primary signin-submit"
          disabled={busy}
          autoFocus={!info.joining}
          onClick={() => void go()}
        >
          {busy ? "Signing in…" : info.joining ? "Join" : "Sign in"}
        </button>
      </div>
    </>
  );
}

/** The second step: the authenticator app's 6-digit code, or one of the recovery codes. */
function SecondStep({ after }: { after: string }) {
  const [code, setCode] = useState("");
  const [recovery, setRecovery] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [expired, setExpired] = useState(false);
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(false);
  useBotsReactTo(done ? "done" : busy ? "busy" : error ? "error" : null);
  const clean = code.replace(/[\s-]/g, "");
  const ready = recovery ? clean.length === 12 : /^\d{6}$/.test(clean);

  const go = async () => {
    if (!ready || busy) return;
    setBusy(true);
    setError(null);
    try {
      await finishSecondStep(code.trim());
      setDone(true);
      window.location.replace(after);
    } catch (cause) {
      const message = (cause as Error).message;
      setExpired(/expired|no longer/.test(message));
      setError(message);
      setCode("");
      setBusy(false);
    }
  };

  if (expired) {
    return (
      <>
        <AuthHead title="That sign-in timed out">
          Start again from your first step.
        </AuthHead>
        <div className="form signin-form signin-box">
          <ErrorNotice>{error}</ErrorNotice>
          <a className="pbtn primary signin-submit" href="/signin">
            Start signing in again
          </a>
        </div>
      </>
    );
  }
  return (
    <>
      <AuthHead title={recovery ? "Use a recovery code" : "Two‑step sign-in"}>
        {recovery
          ? "Enter one of the recovery codes you saved. Each one works once."
          : "Enter the 6-digit code from your authenticator app."}
      </AuthHead>
      <div className="form signin-form signin-box">
        <label>
          {recovery ? "Recovery code" : "Authentication code"}
          <input
            className="signin-code"
            placeholder={recovery ? "xxxx-xxxx-xxxx" : "000000"}
            autoFocus
            key={recovery ? "recovery" : "code"}
            value={code}
            maxLength={recovery ? 20 : 7}
            inputMode={recovery ? "text" : "numeric"}
            autoComplete="one-time-code"
            autoCapitalize="off"
            spellCheck={false}
            onChange={(e) => setCode(e.target.value)}
            onKeyDown={(e) => e.key === "Enter" && void go()}
          />
        </label>
        {error && <ErrorNotice>{error}</ErrorNotice>}
        <button
          type="button"
          className="pbtn primary signin-submit"
          disabled={!ready || busy}
          onClick={() => void go()}
        >
          {busy ? "Checking…" : "Sign in"}
        </button>
        <p className="signin-alt">
          <button
            type="button"
            className="signin-link"
            onClick={() => {
              setRecovery(!recovery);
              setCode("");
              setError(null);
            }}
          >
            {recovery
              ? "Use the authenticator app instead"
              : "Lost your phone? Use a recovery code"}
          </button>
          <a className="signin-link" href="/signin">
            Cancel
          </a>
        </p>
      </div>
    </>
  );
}

const PROVIDER_NAME: Record<OAuthProvider, string> = {
  google: "Google",
  github: "GitHub",
};

function SSO({
  params,
  providers,
  signupOpen = false,
  referral = "",
}: {
  params: URLSearchParams;
  providers: OAuthProvider[];
  /** Anyone may create an account (a hosted runtime). */
  signupOpen?: boolean;
  /** A reseller's code, carried to the provider so the sign-up is theirs. */
  referral?: string;
}) {
  const [email, setEmail] = useState("");
  const [error, setError] = useState<string | null>(params.get("error"));
  const [busy, setBusy] = useState(false);
  useBotsReactTo(busy ? "busy" : error ? "error" : null);
  const go = async () => {
    setBusy(true);
    setError(null);
    try {
      const { redirect_url } = await startSSO(email.trim(), returnTo(params));
      window.location.assign(redirect_url);
    } catch (cause) {
      setError((cause as Error).message);
      setBusy(false);
    }
  };
  const offerProviders = providers.length > 0;
  return (
    <>
      <AuthHead title="Your AI team, at work">
        {signupOpen && offerProviders
          ? "Sign in, or create your account with Google or GitHub."
          : "Sign in to your workspace with your work account."}
      </AuthHead>
      <div className="form signin-form signin-box">
        {offerProviders && (
          <>
            <div className="signin-providers">
              {providers.map((provider) => (
                <a
                  key={provider}
                  className="pbtn signin-provider"
                  href={
                    oauthStartUrl(provider, returnTo(params)) +
                    (referral ? `&ref=${encodeURIComponent(referral)}` : "")
                  }
                >
                  <ProviderIcon provider={provider} />
                  Continue with {PROVIDER_NAME[provider]}
                </a>
              ))}
            </div>
            <p className="signin-or">or</p>
          </>
        )}
        <label>
          Work email
          <input
            type="email"
            autoFocus
            autoComplete="email"
            placeholder="name@company.com"
            value={email}
            onChange={(e) => setEmail(e.target.value)}
            onKeyDown={(e) =>
              e.key === "Enter" && email.includes("@") && void go()
            }
          />
        </label>
        {error && <ErrorNotice>{error}</ErrorNotice>}
        <button
          type="button"
          className="pbtn primary signin-submit"
          disabled={busy || !email.includes("@")}
          onClick={() => void go()}
        >
          {busy ? "Going to your sign-in page…" : "Continue with email"}
        </button>
        <p className="signin-note">
          No single sign-on? An admin can send you a sign-in link from the Team
          page.
        </p>
      </div>
    </>
  );
}

/** The provider's own mark, as their sign-in guidelines ask for on the button. */
function ProviderIcon({ provider }: { provider: OAuthProvider }) {
  if (provider === "google") {
    return (
      <svg
        className="signin-provider-icon"
        viewBox="0 0 48 48"
        aria-hidden="true"
      >
        <path
          fill="#FFC107"
          d="M43.6 20.5H42V20H24v8h11.3C33.7 32.7 29.2 36 24 36c-6.6 0-12-5.4-12-12s5.4-12 12-12c3.1 0 5.8 1.2 7.9 3.1l5.7-5.7C34 6.1 29.3 4 24 4 12.9 4 4 12.9 4 24s8.9 20 20 20 20-8.9 20-20c0-1.3-.1-2.4-.4-3.5z"
        />
        <path
          fill="#FF3D00"
          d="m6.3 14.7 6.6 4.8C14.7 15.1 19 12 24 12c3.1 0 5.8 1.2 7.9 3.1l5.7-5.7C34 6.1 29.3 4 24 4 16.3 4 9.7 8.3 6.3 14.7z"
        />
        <path
          fill="#4CAF50"
          d="M24 44c5.2 0 9.9-2 13.4-5.2l-6.2-5.2C29.2 35.1 26.7 36 24 36c-5.2 0-9.6-3.3-11.3-8l-6.5 5C9.5 39.6 16.2 44 24 44z"
        />
        <path
          fill="#1976D2"
          d="M43.6 20.5H42V20H24v8h11.3c-.8 2.2-2.2 4.2-4.1 5.6l6.2 5.2C37 39.2 44 34 44 24c0-1.3-.1-2.4-.4-3.5z"
        />
      </svg>
    );
  }
  return (
    <svg
      className="signin-provider-icon"
      viewBox="0 0 16 16"
      aria-hidden="true"
      fill="currentColor"
    >
      <path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8z" />
    </svg>
  );
}
