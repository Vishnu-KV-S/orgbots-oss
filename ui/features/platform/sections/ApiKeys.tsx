"use client";

import { Fragment, useState, type ReactNode } from "react";
import {
  getIntegrations,
  saveIntegrations,
  testPayments,
  type IntegrationField,
  type Integrations,
} from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { ArrowUturnLeftIcon, BeakerIcon, ClockIcon, PencilIcon, XMarkIcon } from "@/components/icons";
import { cx } from "@/lib/cx";
import { Btn, PageHead, Panel, Tag, copyToClipboard, fmtDateTime, useFlash, type TagTone } from "@/features/panel";
import { AIProviders } from "./AIProviders";

/**
 * Every outside service the platform connects to, on one page: sign-in providers,
 * payment processors, the AI providers customers run on, connected apps, search and
 * push. Secrets are write-only — a saved one shows its last four characters, and is
 * replaced, never revealed. Edits collect locally and one "Save changes" sends only
 * the keys that changed; an empty value clears a saved one (the environment's, if
 * any, then shows through).
 */

const SOURCE: Record<IntegrationField["source"], { label: string; tone: TagTone }> = {
  saved: { label: "Saved", tone: "ok" },
  environment: { label: "From environment", tone: "neutral" },
  unset: { label: "Not set", tone: "faint" },
};

export function ApiKeysSection() {
  const res = useResource(getIntegrations);
  const [latest, setLatest] = useState<Integrations | null>(null);
  const data = latest ?? res.data;
  // key → new value; "" clears. Absent means untouched.
  const [edits, setEdits] = useState<Record<string, string>>({});
  const [flash, setFlash] = useFlash(3500);
  const changed = Object.keys(edits).length;
  const save = useAction(() => saveIntegrations(edits), {
    onDone: (next) => {
      setLatest(next);
      setEdits({});
      setFlash(`Saved ${changed} ${changed === 1 ? "change" : "changes"}.`);
    },
  });
  const edit = (key: string, value: string | undefined) =>
    setEdits((e) => {
      const next = { ...e };
      if (value === undefined) delete next[key];
      else next[key] = value;
      return next;
    });

  return (
    <>
      <PageHead
        title="API keys"
        sub="Everything the platform connects to, in one place. Secrets are never shown again once saved."
      />
      {res.error && !data && <ErrorNotice>{res.error}</ErrorNotice>}
      {!data && !res.error && <div className="pn-skeleton tall" />}
      {data && (
        <div className="pn-keys">
          <nav className="pn-keys-jump" aria-label="Groups">
            {data.groups.map((g) => (
              <a key={g.key} href={`#keys-${g.key}`}>
                {g.label}
              </a>
            ))}
          </nav>
          {data.groups.map((g) => {
            const fields = data.fields.filter((f) => f.group === g.key);
            return (
              <div key={g.key} id={`keys-${g.key}`} className="pn-anchor">
                <Panel
                  title={g.label}
                  sub={GROUP_NOTES[g.key]}
                  actions={g.key === "payments" ? <PaymentTests /> : undefined}
                >
                  {fields.map((f) => (
                    <FieldRow key={f.key} field={f} edit={edits[f.key]} onEdit={(v) => edit(f.key, v)} />
                  ))}
                  {g.key === "ai" && <AIProviders />}
                  {fields.length === 0 && g.key !== "ai" && <p className="pn-hint">Nothing to set here.</p>}
                </Panel>
              </div>
            );
          })}
          <div className={cx("pn-savebar", (changed > 0 || save.error || flash) && "show")}>
            {save.error ? (
              <span className="pn-savebar-error">{save.error}</span>
            ) : flash && !changed ? (
              <span>{flash}</span>
            ) : (
              <span>
                {changed} unsaved {changed === 1 ? "change" : "changes"}
              </span>
            )}
            <span className="pn-grow" />
            {changed > 0 && (
              <>
                <Btn variant="ghost" onClick={() => (setEdits({}), save.reset())} disabled={save.pending}>
                  Discard
                </Btn>
                <Btn variant="primary" pending={save.pending} onClick={() => void save.run()}>
                  Save changes
                </Btn>
              </>
            )}
          </div>
        </div>
      )}
    </>
  );
}

const GROUP_NOTES: Record<string, string> = {
  signin: "Let people sign in with Google or GitHub. Without these, sign-in is by email link only.",
  payments: "Card payments through Stripe or Razorpay, and in-app purchases through RevenueCat.",
  ai: "The keys every customer without their own runs on. Save each provider on its own.",
  apps: "OAuth apps that let agents work in your customers' tools.",
  tools: "Web search, embeddings for memory, and push notifications to the mobile apps.",
};

function FieldRow({
  field: f,
  edit,
  onEdit,
}: {
  field: IntegrationField;
  /** The pending value, if this field has been changed. */
  edit: string | undefined;
  onEdit: (value: string | undefined) => void;
}) {
  // A secret is replaced through an input that is never prefilled; open on demand.
  const [replacing, setReplacing] = useState(false);
  const source = SOURCE[f.source];
  const clearing = edit === "" && f.set;
  const dirty = edit !== undefined;
  const id = `int-${f.key}`;
  return (
    <div className={cx("pn-int", dirty && "dirty")}>
      <div className="pn-int-head">
        <label htmlFor={id} className="pn-int-label">
          {f.label}
        </label>
        <Tag tone={clearing ? "warn" : dirty ? "warn" : source.tone}>
          {clearing ? "Will be cleared" : dirty ? "Changed" : source.label}
        </Tag>
        {f.applies === "restart" && (
          <span className="pn-int-restart" title="The worker reads this when it starts">
            <ClockIcon />
            takes effect after worker restart
          </span>
        )}
      </div>
      {f.help && <p className="pn-int-help">{withCopyableUrls(f.help)}</p>}
      <div className="pn-int-control">
        {f.secret ? (
          replacing || !f.set || (dirty && !clearing) ? (
            <input
              id={id}
              className="pn-input mono"
              type="password"
              autoComplete="off"
              value={clearing ? "" : (edit ?? "")}
              placeholder={f.placeholder || (f.set ? "Paste the new value" : "Paste the value")}
              autoFocus={replacing}
              onChange={(e) => onEdit(e.target.value || undefined)}
            />
          ) : (
            <div className={cx("pn-secret", clearing && "cleared")} id={id}>
              <code className="pn-mono">{clearing ? "—" : `•••• ${f.hint}`}</code>
            </div>
          )
        ) : (
          <input
            id={id}
            className="pn-input mono"
            value={edit ?? f.value}
            placeholder={f.placeholder}
            onChange={(e) => onEdit(e.target.value === f.value ? undefined : e.target.value)}
          />
        )}
        <div className="pn-int-actions">
          {f.secret && f.set && !replacing && !dirty && (
            <Btn small icon={PencilIcon} onClick={() => setReplacing(true)}>
              Replace
            </Btn>
          )}
          {f.set && !clearing && f.source === "saved" && (
            <Btn small variant="ghost" icon={XMarkIcon} onClick={() => (setReplacing(false), onEdit(""))}>
              Clear
            </Btn>
          )}
          {(dirty || replacing) && (
            <Btn small variant="ghost" icon={ArrowUturnLeftIcon} title="Undo" onClick={() => (setReplacing(false), onEdit(undefined))} />
          )}
        </div>
      </div>
      {f.source === "saved" && f.updated_at && (
        <p className="pn-int-meta">
          Saved {fmtDateTime(f.updated_at)}
          {f.updated_by && ` by ${f.updated_by}`}. Clearing falls back to the server&apos;s environment, if it sets one.
        </p>
      )}
    </div>
  );
}

/**
 * Help text with its addresses (redirect URIs, webhook endpoints) as click-to-copy
 * code: they are there to be pasted into another service's console.
 */
function withCopyableUrls(text: string): ReactNode {
  const parts = text.split(/((?:https?:\/\/|\{[a-z_]+\}\/)[^\s,()]+)/g);
  return parts.map((part, i) => {
    if (i % 2 === 0) return <Fragment key={i}>{part}</Fragment>;
    // A sentence's full stop is not part of the address.
    const trail = part.match(/[.;:]+$/)?.[0] ?? "";
    const url = trail ? part.slice(0, -trail.length) : part;
    return (
      <Fragment key={i}>
        <CopyCode text={url} />
        {trail}
      </Fragment>
    );
  });
}

function CopyCode({ text }: { text: string }) {
  const [flash, setFlash] = useFlash(1400);
  return (
    <button
      type="button"
      className={cx("pn-copycode", flash && "done")}
      title="Copy"
      onClick={async () => setFlash((await copyToClipboard(text)) ? "Copied" : "Copy failed")}
    >
      {text}
      {flash && <span className="pn-copycode-flash">{flash}</span>}
    </button>
  );
}

/** Ask Stripe and Razorpay whether the saved keys work — saved ones, not typed ones. */
function PaymentTests() {
  const [result, setResult] = useState<{ service: string; ok: boolean; text: string } | null>(null);
  const run = useAction((service: "stripe" | "razorpay") => testPayments(service), {});
  const go = async (service: "stripe" | "razorpay") => {
    setResult(null);
    const r = await run.run(service);
    if (r) setResult({ service, ok: r.ok, text: r.ok ? `connected${r.account ? ` to ${r.account}` : ""}` : r.error || "failed" });
  };
  const name = (s: string) => (s === "stripe" ? "Stripe" : "Razorpay");
  return (
    <div className="pn-tests">
      {result && (
        <Tag tone={result.ok ? "ok" : "bad"} title={result.text}>
          {name(result.service)} {result.ok ? "OK" : "failed"}
        </Tag>
      )}
      {run.error && <Tag tone="bad" title={run.error}>Test failed</Tag>}
      <Btn small icon={BeakerIcon} pending={run.pending} onClick={() => void go("stripe")}>
        Test Stripe
      </Btn>
      <Btn small icon={BeakerIcon} pending={run.pending} onClick={() => void go("razorpay")}>
        Test Razorpay
      </Btn>
      {result && !result.ok && <p className="pn-tests-detail">{result.text}</p>}
      {result && result.ok && <p className="pn-tests-detail">{name(result.service)} {result.text}.</p>}
    </div>
  );
}
