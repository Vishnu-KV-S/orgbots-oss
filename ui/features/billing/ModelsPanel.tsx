"use client";

import { PlusIcon } from "@/components/icons";
import { useId, useMemo, useState } from "react";
import { ErrorNotice } from "@/components/ui";
import { type AIProvider, getAIKeys } from "@/lib/api/platform";
import { cx } from "@/lib/cx";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import {
  type CatalogModel,
  type CatalogModelInput,
  type Effort,
  KNOWN_PROVIDERS,
  addModel,
  deleteModel,
  manageModels,
  saveModel,
} from "./models";
import { openSettings } from "./open";
import { sentence } from "./PlanError";

const ALL_EFFORTS: Effort[] = ["low", "medium", "high", "max"];

interface ProviderInfo {
  name: string;
  label: string;
  suggested: string[];
  efforts: Effort[];
  /** Has a key (the organization's, or the platform's): a model on it can run. */
  ready: boolean | null;
}

/**
 * The organization's model catalog: the models its agents may be set to run on. Each
 * names a provider the gateway registers, a model id on it, and the efforts it is
 * offered at. The providers, their labels, suggested models and efforts come from the
 * AI-keys listing, which also says whether there is a key to call each with.
 */
export function ModelsPanel() {
  const models = useResource(manageModels);
  const keys = useResource(getAIKeys);
  const providers = useMemo<ProviderInfo[]>(() => {
    const listed = keys.data?.providers;
    if (listed && listed.length > 0) return listed.map(info);
    return KNOWN_PROVIDERS.map((p) => ({ ...p, suggested: [], efforts: [], ready: null }));
  }, [keys.data]);
  const [editing, setEditing] = useState<string | "new" | null>(null);
  const toggle = useAction((m: CatalogModel) => saveModel(m.id, { enabled: !m.enabled }), {
    onDone: models.refresh,
  });
  const remove = useAction((m: CatalogModel) => deleteModel(m.id), { onDone: models.refresh });
  const labelOf = (name: string) => providers.find((p) => p.name === name)?.label ?? name;

  const list = models.data?.models ?? null;
  if (!list) {
    return models.error ? (
      <ErrorNotice>{sentence(models.error)}</ErrorNotice>
    ) : (
      <p className="screen-help">Loading models…</p>
    );
  }
  const done = () => {
    setEditing(null);
    models.refresh();
  };

  return (
    <div className="models-panel">
      <p className="screen-help" style={{ marginTop: 0 }}>
        The models people can pick for each agent. A model runs on its provider&apos;s key —{" "}
        <button type="button" className="linklike" onClick={() => openSettings("ai")}>
          AI providers
        </button>{" "}
        has them.
      </p>
      {list.map((m) =>
        editing === m.id ? (
          <ModelForm
            key={m.id}
            model={m}
            providers={providers}
            onCancel={() => setEditing(null)}
            onSaved={done}
          />
        ) : (
          <div key={m.id} className={cx("member-row model-row", !m.enabled && "off")}>
            <div className="grow">
              <strong>{m.name}</strong>
              {m.is_default && <span className="bill-tag soft">Default</span>}
              {!m.enabled && <span className="bill-tag soft">Off</span>}
              <div className="routine-meta">
                {labelOf(m.provider)} · <code>{m.model}</code> · {m.efforts.join(", ")}
                {providers.find((p) => p.name === m.provider)?.ready === false && (
                  <span className="model-warn"> · no key</span>
                )}
              </div>
            </div>
            <button
              type="button"
              className="pbtn"
              disabled={toggle.pending}
              onClick={() => void toggle.run(m)}
            >
              {m.enabled ? "Turn off" : "Turn on"}
            </button>
            <button type="button" className="pbtn" onClick={() => setEditing(m.id)}>
              Edit
            </button>
            <button
              type="button"
              className="pbtn danger"
              disabled={remove.pending}
              onClick={() => {
                if (
                  window.confirm(
                    `Remove ${m.name}? Agents running on it go back to choosing for themselves.`,
                  )
                )
                  void remove.run(m);
              }}
            >
              Remove
            </button>
          </div>
        ),
      )}
      {(toggle.error || remove.error) && (
        <ErrorNotice>{sentence(toggle.error || remove.error || "")}</ErrorNotice>
      )}
      {editing === "new" ? (
        <ModelForm providers={providers} onCancel={() => setEditing(null)} onSaved={done} />
      ) : (
        <button
          type="button"
          className="pbtn"
          style={{ marginTop: 12 }}
          onClick={() => setEditing("new")}
        >
          <PlusIcon /> Add a model
        </button>
      )}
    </div>
  );
}

function info(p: AIProvider): ProviderInfo {
  return {
    name: p.name,
    label: p.label,
    suggested: p.suggested,
    efforts: p.efforts.filter((e): e is Effort => (ALL_EFFORTS as string[]).includes(e)),
    ready: p.set || p.included || (p.custom_url && !!p.base_url) || !p.needs_key,
  };
}

/** Dollars per million tokens, as typed, to whole cents. */
const toCents = (dollars: string) => Math.max(0, Math.round(Number(dollars || 0) * 100));
const toDollars = (cents: number) => (cents / 100).toString();

function ModelForm({
  model,
  providers,
  onCancel,
  onSaved,
}: {
  model?: CatalogModel;
  providers: ProviderInfo[];
  onCancel: () => void;
  onSaved: () => void;
}) {
  const listId = useId();
  const [name, setName] = useState(model?.name ?? "");
  const [description, setDescription] = useState(model?.description ?? "");
  const [provider, setProvider] = useState(model?.provider ?? providers[0]?.name ?? "deepseek");
  const [id, setId] = useState(model?.model ?? "");
  const p = providers.find((x) => x.name === provider);
  const offered: Effort[] = p && p.efforts.length > 0 ? p.efforts : ALL_EFFORTS;
  const [efforts, setEfforts] = useState<Effort[]>(model?.efforts ?? offered);
  const [defaultEffort, setDefaultEffort] = useState<Effort | null>(model?.default_effort ?? null);
  const [isDefault, setIsDefault] = useState(model?.is_default ?? false);
  const [enabled, setEnabled] = useState(model?.enabled ?? true);
  const [thinking, setThinking] = useState(model?.thinking ?? false);
  const [input, setInput] = useState(toDollars(model?.input_cents_per_mtok ?? 0));
  const [output, setOutput] = useState(toDollars(model?.output_cents_per_mtok ?? 0));

  const chosen = offered.filter((e) => efforts.includes(e));
  const fallbackDefault = chosen.includes("high") ? "high" : (chosen[chosen.length - 1] ?? null);
  const effectiveDefault = defaultEffort && chosen.includes(defaultEffort) ? defaultEffort : fallbackDefault;

  const save = useAction(
    () => {
      const body: CatalogModelInput = {
        name: name.trim(),
        description: description.trim(),
        provider,
        model: id.trim(),
        // The provider's own when its efforts aren't known here; the server fills them.
        ...(p && p.efforts.length > 0 ? { efforts: chosen } : {}),
        default_effort: effectiveDefault,
        is_default: isDefault,
        enabled,
        thinking,
        input_cents_per_mtok: toCents(input),
        output_cents_per_mtok: toCents(output),
      };
      return model ? saveModel(model.id, body) : addModel(body);
    },
    { onDone: onSaved },
  );
  const valid = name.trim() && id.trim() && (chosen.length > 0 || !p || p.efforts.length === 0);

  return (
    <div className="form model-form">
      <div className="form-row">
        <label>
          Name
          <input
            value={name}
            maxLength={80}
            placeholder="e.g. Claude for hard problems"
            onChange={(e) => setName(e.target.value)}
          />
        </label>
        <label>
          Provider
          <select
            value={provider}
            onChange={(e) => {
              const next = e.target.value;
              setProvider(next);
              const np = providers.find((x) => x.name === next);
              setEfforts(np && np.efforts.length > 0 ? np.efforts : ALL_EFFORTS);
              setDefaultEffort(null);
            }}
          >
            {providers.map((x) => (
              <option key={x.name} value={x.name}>
                {x.label}
                {x.ready === false ? " (no key)" : ""}
              </option>
            ))}
          </select>
        </label>
      </div>
      <label>
        <span>
          Model id <small>— as the provider names it</small>
        </span>
        <input
          value={id}
          list={listId}
          maxLength={120}
          spellCheck={false}
          placeholder={p?.suggested[0] ?? "model-id"}
          onChange={(e) => setId(e.target.value)}
        />
        <datalist id={listId}>
          {(p?.suggested ?? []).map((s) => (
            <option key={s} value={s} />
          ))}
        </datalist>
      </label>
      {p && p.suggested.length > 0 && (
        <div className="model-suggest">
          {p.suggested.map((s) => (
            <button
              key={s}
              type="button"
              className={cx("chipbtn", id === s && "on")}
              onClick={() => setId(s)}
            >
              {s}
            </button>
          ))}
        </div>
      )}
      <label>
        Description
        <input
          value={description}
          maxLength={300}
          placeholder="Shown when picking a model"
          onChange={(e) => setDescription(e.target.value)}
        />
      </label>
      <div className="form-row model-efforts">
        <fieldset>
          <legend>Efforts offered</legend>
          <div className="model-checks">
            {offered.map((e) => (
              <label key={e} className="check-row">
                <input
                  type="checkbox"
                  checked={efforts.includes(e)}
                  onChange={(ev) =>
                    setEfforts((prev) =>
                      ev.target.checked ? [...prev, e] : prev.filter((x) => x !== e),
                    )
                  }
                />
                <span>{e}</span>
              </label>
            ))}
          </div>
        </fieldset>
        <label style={{ flex: "0 0 140px" }}>
          Default effort
          <select
            value={effectiveDefault ?? ""}
            disabled={chosen.length === 0}
            onChange={(e) => setDefaultEffort(e.target.value as Effort)}
          >
            {chosen.map((e) => (
              <option key={e} value={e}>
                {e}
              </option>
            ))}
          </select>
        </label>
      </div>
      <div className="form-row">
        <label>
          <span>
            Input <small>— $ per 1M tokens</small>
          </span>
          <input
            type="number"
            min={0}
            step="0.01"
            inputMode="decimal"
            value={input}
            onChange={(e) => setInput(e.target.value)}
          />
        </label>
        <label>
          <span>
            Output <small>— $ per 1M tokens</small>
          </span>
          <input
            type="number"
            min={0}
            step="0.01"
            inputMode="decimal"
            value={output}
            onChange={(e) => setOutput(e.target.value)}
          />
        </label>
      </div>
      <div className="model-checks">
        <label className="check-row">
          <input type="checkbox" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} />
          <span>Offered to people</span>
        </label>
        <label className="check-row">
          <input
            type="checkbox"
            checked={isDefault}
            onChange={(e) => setIsDefault(e.target.checked)}
          />
          <span>Default for new agents</span>
        </label>
        <label className="check-row">
          <input
            type="checkbox"
            checked={thinking}
            onChange={(e) => setThinking(e.target.checked)}
          />
          <span>Reasoning model</span>
        </label>
      </div>
      {p?.ready === false && (
        <p className="screen-help" style={{ marginTop: 0 }}>
          There is no {p.label} key yet; add one under AI providers or this model won&apos;t run.
        </p>
      )}
      {save.error && <ErrorNotice>{sentence(save.error)}</ErrorNotice>}
      <div className="form-actions">
        <button type="button" className="pbtn" onClick={onCancel}>
          Cancel
        </button>
        <button
          type="button"
          className="pbtn primary"
          disabled={!valid || save.pending}
          onClick={() => void save.run()}
        >
          {save.pending ? "Saving…" : model ? "Save" : "Add model"}
        </button>
      </div>
    </div>
  );
}
