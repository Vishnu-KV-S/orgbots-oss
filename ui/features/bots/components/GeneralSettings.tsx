"use client";

import { useCallback, useState } from "react";
import { ErrorNotice } from "@/components/ui";
import {
  DEFAULT_MAX_FILE_MB,
  disableTwoStep,
  enableTwoStep,
  getPolicy,
  newRecoveryCodes,
  savePolicy,
  startTwoStep,
  twoStepStatus,
} from "@/lib/api/bots";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { isAdmin, useMe } from "../lib/me";

const PRESETS = [50, 200, 500, 1000];

/**
 * The organization's largest file: the biggest attachment, upload or download its bots'
 * team drives keep. An admin sets it; everyone else sees it. It is saved into the
 * organization's policy, alone — the rest of the policy is sent back as it was.
 */
export function FileLimitSetting() {
  const me = useMe();
  const admin = me === null || isAdmin(me);
  const fetcher = useCallback((signal: AbortSignal) => getPolicy(signal), []);
  const policy = useResource(fetcher);
  const [draft, setDraft] = useState<string | null>(null);
  const current = policy.data?.max_file_mb ?? DEFAULT_MAX_FILE_MB;
  const ceiling = policy.data?.max_file_mb_ceiling ?? 1000;
  const value = draft ?? String(current);
  const mb = Number(value);
  const valid = Number.isInteger(mb) && mb >= 1 && mb <= ceiling;

  const save = useAction(
    async (next: number) => {
      if (!policy.data) throw new Error("the policy has not loaded yet");
      return savePolicy({ ...policy.data, max_file_mb: next });
    },
    {
      onDone: () => {
        setDraft(null);
        policy.refresh();
      },
    },
  );

  return (
    <div className="gen-setting">
      <div className="gen-row">
        <div>
          <div className="gen-label">Largest file</div>
          <p className="screen-help" style={{ margin: "2px 0 0" }}>
            The biggest attachment, upload or download — a video, say — the team drive keeps.
          </p>
        </div>
        {admin ? (
          <div className="gen-input">
            <input
              type="number"
              inputMode="numeric"
              min={1}
              max={ceiling}
              value={value}
              aria-label="Largest file, in MB"
              onChange={(e) => setDraft(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter" && valid && mb !== current) void save.run(mb);
              }}
            />
            <span>MB</span>
          </div>
        ) : (
          <span className="gen-value">{current} MB</span>
        )}
      </div>
      {admin && (
        <div className="gen-row gen-actions">
          <div className="seg" role="radiogroup" aria-label="Presets">
            {PRESETS.filter((p) => p <= ceiling).map((p) => (
              <button
                key={p}
                type="button"
                className={mb === p ? "on" : undefined}
                onClick={() => setDraft(String(p))}
              >
                {p >= 1000 ? `${p / 1000} GB` : `${p} MB`}
              </button>
            ))}
          </div>
          <button
            type="button"
            className="pbtn primary"
            disabled={!valid || mb === current || save.pending || !policy.data}
            onClick={() => void save.run(mb)}
          >
            {save.pending ? "Saving…" : "Save"}
          </button>
        </div>
      )}
      {draft !== null && !valid && (
        <p className="screen-help">Choose between 1 and {ceiling} MB.</p>
      )}
      {(save.error || (policy.error && !policy.data)) && (
        <ErrorNotice>{save.error || policy.error}</ErrorNotice>
      )}
    </div>
  );
}

/**
 * Two-step sign-in with an authenticator app, for the signed-in member. Off: set it up
 * by scanning a QR code and entering a code the app shows, then keep the recovery codes
 * (shown once). On: turn it off, or get new recovery codes — each takes a current code,
 * so a session alone cannot take the second step away.
 */
export function TwoStepSetting() {
  const fetcher = useCallback((signal: AbortSignal) => twoStepStatus(signal), []);
  const status = useResource(fetcher);
  const [setup, setSetup] = useState<{ secret: string; qr_svg: string } | null>(null);
  const [asking, setAsking] = useState<"disable" | "renew" | null>(null);
  const [code, setCode] = useState("");
  const [codes, setCodes] = useState<string[] | null>(null);
  const reset = () => {
    setCode("");
    setAsking(null);
    status.refresh();
  };

  const start = useAction(() => startTwoStep(), {
    onDone: (made) => {
      setCodes(null);
      setSetup({ secret: made.secret, qr_svg: made.qr_svg });
    },
  });
  const enable = useAction((c: string) => enableTwoStep(c), {
    onDone: (done) => {
      setSetup(null);
      setCodes(done.recovery_codes);
      reset();
    },
  });
  const disable = useAction((c: string) => disableTwoStep(c), {
    onDone: () => {
      setCodes(null);
      reset();
    },
  });
  const renew = useAction((c: string) => newRecoveryCodes(c), {
    onDone: (done) => {
      setCodes(done.recovery_codes);
      reset();
    },
  });
  const error = start.error || enable.error || disable.error || renew.error || status.error;
  const on = status.data?.enabled ?? false;
  // Only turning it off takes a recovery code: turning it on and new recovery codes need
  // the app's code (the server would refuse a recovery code there, and count it as wrong).
  const appCode = /^\d{6}$/.test(code.replace(/\s/g, ""));
  const codeReady =
    appCode || (asking === "disable" && code.replace(/[\s-]/g, "").length === 12);

  const codeInput = (submit: () => void) => (
    <input
      value={code}
      maxLength={20}
      inputMode="numeric"
      autoComplete="one-time-code"
      placeholder="123456"
      aria-label="Code from your authenticator app"
      onChange={(e) => setCode(e.target.value)}
      onKeyDown={(e) => e.key === "Enter" && codeReady && submit()}
    />
  );

  return (
    <div className="gen-setting">
      <div className="gen-row">
        <div>
          <div className="gen-label">Two-step sign-in</div>
          <p className="screen-help" style={{ margin: "2px 0 0" }}>
            {on
              ? `On: signing in also asks for your authenticator app's code. ${status.data?.recovery_codes_left ?? 0} recovery codes left.`
              : "Ask for a code from an authenticator app (Google Authenticator, 1Password, Authy…) every time you sign in."}
          </p>
        </div>
        {!setup && !asking && status.data && (
          <div className="gen-input">
            {on ? (
              <>
                <button type="button" className="pbtn" onClick={() => setAsking("renew")}>
                  New recovery codes
                </button>
                <button type="button" className="pbtn danger" onClick={() => setAsking("disable")}>
                  Turn off
                </button>
              </>
            ) : (
              <button
                type="button"
                className="pbtn primary"
                disabled={start.pending}
                onClick={() => void start.run()}
              >
                {start.pending ? "Starting…" : "Set up"}
              </button>
            )}
          </div>
        )}
      </div>

      {setup && (
        <div className="gen-row gen-actions" style={{ alignItems: "flex-start", gap: 16 }}>
          {/* An image, not markup: the SVG is the server's, shown without running it. */}
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img
            src={`data:image/svg+xml;charset=utf-8,${encodeURIComponent(setup.qr_svg)}`}
            alt="QR code to scan with your authenticator app"
            width={180}
            height={180}
            style={{ background: "#fff", borderRadius: 8 }}
          />
          <div className="grow">
            <p className="screen-help" style={{ marginTop: 0 }}>
              1. Scan this with your authenticator app — or enter this key by hand:
              <br />
              <code style={{ userSelect: "all", wordBreak: "break-all" }}>{setup.secret}</code>
            </p>
            <p className="screen-help">2. Enter the 6-digit code it shows:</p>
            <div className="gen-input">
              {codeInput(() => void enable.run(code.trim()))}
              <button
                type="button"
                className="pbtn primary"
                disabled={!codeReady || enable.pending}
                onClick={() => void enable.run(code.trim())}
              >
                {enable.pending ? "Checking…" : "Turn on"}
              </button>
              <button
                type="button"
                className="pbtn"
                onClick={() => {
                  setSetup(null);
                  setCode("");
                }}
              >
                Cancel
              </button>
            </div>
          </div>
        </div>
      )}

      {asking && (
        <div className="gen-row gen-actions">
          <p className="screen-help" style={{ margin: 0 }}>
            {asking === "disable"
              ? "Enter a code from your app (or a recovery code) to turn it off."
              : "Enter a code from your app. The old recovery codes stop working."}
          </p>
          <div className="gen-input">
            {codeInput(() => void (asking === "disable" ? disable : renew).run(code.trim()))}
            <button
              type="button"
              className={asking === "disable" ? "pbtn danger" : "pbtn primary"}
              disabled={!codeReady || disable.pending || renew.pending}
              onClick={() => void (asking === "disable" ? disable : renew).run(code.trim())}
            >
              {asking === "disable" ? "Turn off" : "Get new codes"}
            </button>
            <button type="button" className="pbtn" onClick={() => reset()}>
              Cancel
            </button>
          </div>
        </div>
      )}

      {codes && (
        <div className="link-box">
          <div className="routine-meta">
            Your recovery codes — save them somewhere safe now; they are not shown again. Each signs
            you in once if you lose your phone.
          </div>
          <pre style={{ userSelect: "all", margin: "8px 0", columns: 2 }}>{codes.join("\n")}</pre>
          <button type="button" className="pbtn" onClick={() => setCodes(null)}>
            I saved them
          </button>
        </div>
      )}

      {error && <ErrorNotice>{error}</ErrorNotice>}
    </div>
  );
}
