"use client";

import { useState } from "react";
import {
  deletePlatformAIKey,
  platformAIKeys,
  savePlatformAIKey,
  testPlatformAIKey,
  type AIKeys,
  type AIProvider,
  type KeyTest,
} from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { ArrowTopRightOnSquareIcon, BeakerIcon, CheckIcon, TrashIcon } from "@/components/icons";
import { cx } from "@/lib/cx";
import { Btn, FormRow, Tag, TextInput } from "@/features/panel";

/**
 * The platform's own LLM keys — what every customer without a key of their own runs
 * on, and what their plan's AI allowance is spent against. One row per provider the
 * runtime can talk to; a key is never shown again once saved, only its last four.
 */
export function AIProviders() {
  const keys = useResource(platformAIKeys);
  const [latest, setLatest] = useState<AIKeys | null>(null);
  const data = latest ?? keys.data;
  if (keys.error && !data) return <ErrorNotice>{keys.error}</ErrorNotice>;
  if (!data) return <div className="pn-skeleton" />;
  const ready = data.providers.filter((p) => p.set).length;
  return (
    <div className="pn-providers">
      <p className="pn-hint">
        {ready === 0
          ? "No provider has a key yet — customers without their own key can't run agents until one does."
          : `${ready} of ${data.providers.length} providers connected. Customers without their own key run on these.`}
      </p>
      {data.providers.map((p) => (
        <ProviderRow key={p.name} provider={p} onChanged={setLatest} />
      ))}
    </div>
  );
}

function ProviderRow({ provider: p, onChanged }: { provider: AIProvider; onChanged: (k: AIKeys) => void }) {
  const [open, setOpen] = useState(false);
  const [key, setKey] = useState("");
  const [url, setUrl] = useState(p.base_url);
  const [test, setTest] = useState<KeyTest | null>(null);
  const urlChanged = p.custom_url && url.trim() !== p.base_url;
  const save = useAction(
    () => savePlatformAIKey(p.name, key.trim() || undefined, p.custom_url ? url.trim() : undefined),
    {
      onDone: (k) => {
        setKey("");
        setTest(null);
        setOpen(false);
        onChanged(k);
      },
    },
  );
  const remove = useAction(() => deletePlatformAIKey(p.name), {
    onDone: (k) => {
      setTest(null);
      setOpen(false);
      onChanged(k);
    },
  });
  // Tests what is typed if anything, otherwise the saved key.
  const check = useAction(
    () => testPlatformAIKey(p.name, key.trim() || undefined, p.custom_url ? url.trim() || undefined : undefined),
    { onDone: setTest },
  );
  const canSave = Boolean(key.trim()) || urlChanged || (!p.needs_key && !p.set);
  const error = save.error || remove.error || check.error;

  return (
    <div className={cx("pn-provider", p.set && "set", open && "open")}>
      <div className="pn-provider-row">
        <div className="pn-provider-name">
          <span className={cx("pn-dot", p.set && "on")} aria-hidden />
          <div>
            <strong>{p.label}</strong>
            <span className="pn-provider-sub">
              {p.set ? (
                p.needs_key ? (
                  <>
                    Key <code className="pn-mono">•••• {p.hint}</code>
                  </>
                ) : (
                  "Connected"
                )
              ) : (
                "Not set"
              )}
              {p.custom_url && p.base_url && (
                <>
                  {" · "}
                  <code className="pn-mono">{p.base_url}</code>
                </>
              )}
            </span>
          </div>
        </div>
        <div className="pn-provider-actions">
          {test && !open && (
            <Tag tone={test.ok ? "ok" : "bad"} title={test.error || undefined}>
              {test.ok ? `OK · ${test.models.length} models` : "Failed"}
            </Tag>
          )}
          {p.set && !open && (
            <Btn small variant="ghost" icon={BeakerIcon} pending={check.pending} onClick={() => void check.run()}>
              Test
            </Btn>
          )}
          <Btn small onClick={() => setOpen((o) => !o)}>
            {open ? "Cancel" : p.set ? "Change" : p.needs_key ? "Add key" : "Set up"}
          </Btn>
        </div>
      </div>
      {open && (
        <form
          className="pn-provider-edit"
          onSubmit={(e) => {
            e.preventDefault();
            if (canSave) void save.run();
          }}
        >
          <div className="pn-provider-fields">
            {p.needs_key && (
              <FormRow
                label={p.set ? "Replace key" : "API key"}
                hint={
                  p.signup_url && (
                    <a href={p.signup_url} target="_blank" rel="noreferrer" className="pn-link">
                      Get a {p.label} key <ArrowTopRightOnSquareIcon />
                    </a>
                  )
                }
              >
                <TextInput
                  mono
                  type="password"
                  autoComplete="off"
                  value={key}
                  onChange={setKey}
                  placeholder={p.key_hint || "Paste the key"}
                  autoFocus
                />
              </FormRow>
            )}
            {p.custom_url && (
              <FormRow label="Base URL" hint={p.default_url ? `Default: ${p.default_url}` : "An OpenAI-compatible endpoint."}>
                <TextInput mono type="url" value={url} onChange={setUrl} placeholder={p.default_url || "https://…/v1"} />
              </FormRow>
            )}
          </div>
          <div className="pn-provider-edit-actions">
            {p.set && (
              <Btn
                variant="danger"
                small
                icon={TrashIcon}
                pending={remove.pending}
                onClick={() => void remove.run()}
              >
                Remove
              </Btn>
            )}
            <span className="pn-grow" />
            <Btn small icon={BeakerIcon} pending={check.pending} disabled={p.needs_key && !p.set && !key.trim()} onClick={() => void check.run()}>
              Test
            </Btn>
            <Btn small type="submit" variant="primary" icon={CheckIcon} pending={save.pending} disabled={!canSave}>
              Save
            </Btn>
          </div>
          {test && <TestResult test={test} />}
        </form>
      )}
      {error && <ErrorNotice>{error}</ErrorNotice>}
    </div>
  );
}

function TestResult({ test }: { test: KeyTest }) {
  if (!test.ok) return <p className="pn-hint bad">Test failed: {test.error || "the provider refused the key."}</p>;
  const shown = test.models.slice(0, 6);
  return (
    <p className="pn-hint ok">
      Works — {test.models.length} models available
      {shown.length > 0 && (
        <>
          : <span className="pn-mono">{shown.join(", ")}</span>
          {test.models.length > shown.length && "…"}
        </>
      )}
    </p>
  );
}
