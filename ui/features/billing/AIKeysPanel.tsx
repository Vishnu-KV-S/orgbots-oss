"use client";

import { ArrowTopRightOnSquareIcon, KeyIcon } from "@/components/icons";
import { useState } from "react";
import { ErrorNotice } from "@/components/ui";
import {
  type AIProvider,
  type KeyTest,
  deleteAIKey,
  getAIKeys,
  saveAIKey,
  testAIKey,
} from "@/lib/api/platform";
import { cx } from "@/lib/cx";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { useAccess } from "./access";
import { openSettings } from "./open";
import { sentence } from "./PlanError";

/**
 * The organization's own AI keys, one per provider. A key saved here is what its agents
 * call that provider with, in place of the platform's — and what they spend on it is
 * theirs, outside the plan's AI allowance. Owners and admins only; the runtime never
 * sends a key back, only its last four characters.
 *
 * On a self-hosted runtime these are simply the keys the agents use.
 */
export function AIKeysPanel() {
  const keys = useResource(getAIKeys);
  const access = useAccess();
  const saas = access?.edition === "saas";
  const data = keys.data;
  if (!data) {
    return keys.error ? (
      <ErrorNotice>{sentence(keys.error)}</ErrorNotice>
    ) : (
      <p className="screen-help">Loading providers…</p>
    );
  }
  const byok = data.byok !== false;
  const sorted = [...data.providers].sort(
    (a, b) => Number(b.set) - Number(a.set) || Number(b.included) - Number(a.included),
  );
  return (
    <div className="aikeys">
      <p className="screen-help" style={{ marginTop: 0 }}>
        {saas
          ? "Add your own key for a provider and your agents use it instead of the platform's. What they spend on your key is billed by that provider to you, and isn't counted against your plan's AI allowance."
          : "The keys your agents call each AI provider with. A model in the catalog runs only on a provider with a key (or, for Ollama, an address)."}
      </p>
      {!byok && (
        <div className="bill-banner" role="status">
          <span className="grow">Your plan doesn&apos;t include your own AI keys.</span>
          <button type="button" className="pbtn primary" onClick={() => openSettings("billing")}>
            Upgrade
          </button>
        </div>
      )}
      <div className="aikey-list">
        {sorted.map((p) => (
          <ProviderKey
            key={p.name}
            provider={p}
            saas={saas}
            disabled={!byok}
            onChanged={keys.refresh}
          />
        ))}
      </div>
    </div>
  );
}

function ProviderKey({
  provider: p,
  saas,
  disabled,
  onChanged,
}: {
  provider: AIProvider;
  saas: boolean;
  disabled: boolean;
  onChanged: () => void;
}) {
  const [open, setOpen] = useState(false);
  const [key, setKey] = useState("");
  const [url, setUrl] = useState(p.base_url);
  const [test, setTest] = useState<KeyTest | null>(null);
  const urlChanged = p.custom_url && url.trim() !== p.base_url;
  const close = () => {
    setOpen(false);
    setKey("");
    setTest(null);
  };
  const save = useAction(
    () =>
      saveAIKey(p.name, key.trim() || undefined, p.custom_url ? url.trim() || undefined : undefined),
    {
      onDone: () => {
        close();
        onChanged();
      },
    },
  );
  const remove = useAction(() => deleteAIKey(p.name), {
    onDone: () => {
      close();
      setUrl("");
      onChanged();
    },
  });
  const check = useAction(
    () =>
      testAIKey(p.name, key.trim() || undefined, p.custom_url ? url.trim() || undefined : undefined),
    { onDone: setTest },
  );
  const configured = p.set || (p.custom_url && !!p.base_url);
  const canSave = !disabled && (key.trim().length > 0 || urlChanged);
  const error = save.error || remove.error || check.error;

  return (
    <div className={cx("aikey", open && "open")}>
      <div className="aikey-head">
        <span className="bside-ico" aria-hidden>
          <KeyIcon />
        </span>
        <div className="grow">
          <div className="aikey-name">{p.label}</div>
          <div className="aikey-marks">
            {p.set && <span className="bill-tag">Your key •••• {p.hint}</span>}
            {!p.set && p.custom_url && p.base_url && (
              <span className="bill-tag">{p.base_url}</span>
            )}
            {p.included && saas && <span className="bill-tag soft">Included in your plan</span>}
            {!configured && !(p.included && saas) && (
              <span className="aikey-none">{p.needs_key ? "No key" : "Not connected"}</span>
            )}
          </div>
        </div>
        {p.signup_url && (
          <a className="aikey-get" href={p.signup_url} target="_blank" rel="noreferrer">
            Get a key <ArrowTopRightOnSquareIcon />
          </a>
        )}
        <button
          type="button"
          className="pbtn"
          disabled={disabled && !p.set}
          onClick={() => (open ? close() : setOpen(true))}
          aria-expanded={open}
        >
          {open ? "Close" : configured ? "Change" : p.needs_key ? "Add key" : "Connect"}
        </button>
      </div>
      {open && (
        <div className="form aikey-form">
          {p.needs_key && (
            <label>
              API key
              <input
                type="password"
                autoComplete="off"
                spellCheck={false}
                value={key}
                disabled={disabled}
                placeholder={p.set ? `Saved (•••• ${p.hint}) — paste a new key to replace it` : p.key_hint || "Paste your key"}
                onChange={(e) => {
                  setKey(e.target.value);
                  setTest(null);
                }}
                onKeyDown={(e) => e.key === "Enter" && canSave && void save.run()}
              />
            </label>
          )}
          {p.custom_url && (
            <label>
              Base URL
              <input
                value={url}
                disabled={disabled}
                spellCheck={false}
                placeholder={p.default_url || "https://…"}
                onChange={(e) => {
                  setUrl(e.target.value);
                  setTest(null);
                }}
              />
            </label>
          )}
          {test && (
            <div className={cx("aikey-test", test.ok ? "ok" : "bad")} role="status">
              {test.ok
                ? `Works — ${test.models.length} model${test.models.length === 1 ? "" : "s"} available.`
                : sentence(test.error || "The provider refused the key.")}
            </div>
          )}
          {error && <ErrorNotice>{sentence(error)}</ErrorNotice>}
          <div className="form-actions">
            {configured && (
              <button
                type="button"
                className="pbtn danger"
                disabled={remove.pending}
                style={{ marginRight: "auto" }}
                onClick={() => {
                  if (
                    window.confirm(
                      saas && p.included
                        ? `Remove your ${p.label} key? Agents go back to the platform's key.`
                        : `Remove your ${p.label} key? Models on ${p.label} stop working until a key is added.`,
                    )
                  )
                    void remove.run();
                }}
              >
                Remove
              </button>
            )}
            <button
              type="button"
              className="pbtn"
              disabled={check.pending || disabled || (!configured && !key.trim() && !url.trim())}
              onClick={() => void check.run()}
            >
              {check.pending ? "Testing…" : "Test"}
            </button>
            <button
              type="button"
              className="pbtn primary"
              disabled={!canSave || save.pending}
              onClick={() => void save.run()}
            >
              {save.pending ? "Saving…" : "Save"}
            </button>
          </div>
        </div>
      )}
    </div>
  );
}
