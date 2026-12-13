"use client";

import { ArrowLeftIcon, PlusIcon } from "@/components/icons";
import { useEffect, useMemo, useState } from "react";
import { ErrorNotice } from "@/components/ui";
import {
  type Bot,
  EMPTY_SKILL,
  type MarketSkill,
  type Skill,
  type SkillFields,
  createSkill,
  deleteSkill,
  installSkill,
  listMarketplace,
  listSkills,
  skillIsFor,
  updateSkill,
} from "@/lib/api/bots";
import { cx } from "@/lib/cx";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { timeAgo } from "../lib/text";

const SOURCE: Record<Skill["source"], string> = {
  person: "written by you",
  bot: "saved by an agent",
  demonstration: "from a demonstration",
  marketplace: "from the marketplace",
  template: "came with a template",
};

/** Who a skill is for, in a few words: "Every agent", "Scout", "Scout and 2 more". */
export function scopeLabel(skill: Pick<Skill, "bot_ids">, bots: Bot[]): string {
  if (skill.bot_ids.length === 0) return "Every agent";
  const names = skill.bot_ids.map((id) => bots.find((b) => b.id === id)?.name).filter(Boolean);
  if (names.length === 0) return "An agent that was deleted";
  return names.length <= 2 ? names.join(" and ") : `${names[0]} and ${names.length - 1} more`;
}

type View = { kind: "library" } | { kind: "market" } | { kind: "edit"; skill: Skill | null };

/**
 * The organization's skills — how-tos its bots can follow. Each is for every agent or
 * for the agents it names (`bot_ids`); an agent's prompt lists its own first, then the
 * shared ones that fit what it was asked, so a big library does not crowd them out.
 *
 * A bot loads one when a task matches it, or when you name it as `/name` in a message.
 * A skill written up from a demonstration is a draft: read it, fix what was an accident
 * of how you clicked, and mark it ready — until then no bot is offered it.
 */
export function SkillsPane({
  bots = [],
  current = null,
  openId,
  onOpened,
}: {
  /** Every agent, to name a skill's and to pick them in the editor. */
  bots?: Bot[];
  /** The open agent: the library can show only what it can use. */
  current?: Bot | null;
  openId?: string | null;
  onOpened?: () => void;
}) {
  const skills = useResource(listSkills, { intervalMs: 6000 });
  const [view, setView] = useState<View>({ kind: "library" });
  const [query, setQuery] = useState("");
  const [only, setOnly] = useState(false);
  const all = skills.data?.skills ?? [];
  const list = only && current ? all.filter((s) => skillIsFor(s, current.id)) : all;

  useEffect(() => {
    if (!openId) return;
    const found = list.find((s) => s.id === openId);
    if (found) {
      setView({ kind: "edit", skill: found });
      onOpened?.();
    }
  }, [openId, list, onOpened]);

  const shown = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return list;
    return list.filter((s) =>
      `${s.name} ${s.title} ${s.when} ${s.steps.join(" ")}`.toLowerCase().includes(q),
    );
  }, [list, query]);
  const drafts = list.filter((s) => s.status === "draft").length;

  if (view.kind === "edit") {
    return (
      <SkillEditor
        skill={view.skill}
        bots={bots}
        current={current}
        onClose={() => setView({ kind: "library" })}
        onSaved={() => {
          skills.refresh();
          setView({ kind: "library" });
        }}
      />
    );
  }

  return (
    <div className="skills">
      <div className="bpane-tabs" style={{ padding: 0, border: "none", marginBottom: 10 }}>
        <button
          type="button"
          className={cx("tab", view.kind === "library" && "on")}
          onClick={() => setView({ kind: "library" })}
        >
          Library{all.length ? ` · ${all.length}` : ""}
        </button>
        <button
          type="button"
          className={cx("tab", view.kind === "market" && "on")}
          onClick={() => setView({ kind: "market" })}
        >
          Marketplace
        </button>
        <span style={{ flex: 1 }} />
        <button
          type="button"
          className="pbtn"
          onClick={() => setView({ kind: "edit", skill: null })}
        >
          <PlusIcon /> New skill
        </button>
      </div>

      {view.kind === "market" ? (
        <Marketplace onInstalled={skills.refresh} />
      ) : (
        <>
          <p className="screen-help" style={{ marginTop: 0 }}>
            How-tos your agents follow — each for every agent, or just the ones you choose. Type{" "}
            <code>/name</code> in a message to hand one to an agent, or let it pick the right one.
            Teach a new one by doing the task yourself in the Computer pane, or ask an agent to save
            how it just did something.
          </p>
          {current && (
            <div className="skill-filter" role="radiogroup" aria-label="Show">
              <button
                type="button"
                role="radio"
                aria-checked={!only}
                className={cx("chip", !only && "on")}
                onClick={() => setOnly(false)}
              >
                All
              </button>
              <button
                type="button"
                role="radio"
                aria-checked={only}
                className={cx("chip", only && "on")}
                onClick={() => setOnly(true)}
              >
                {current.name} can use
              </button>
            </div>
          )}
          {drafts > 0 && (
            <p className="skill-note">
              {drafts} draft{drafts === 1 ? "" : "s"} to review — agents don&apos;t use a draft until
              you mark it ready.
            </p>
          )}
          <input
            className="input"
            style={{ width: "100%", marginBottom: 8 }}
            value={query}
            placeholder="Search skills"
            onChange={(e) => setQuery(e.target.value)}
          />
          {shown.map((s) => (
            <button
              key={s.id}
              type="button"
              className="skill-row"
              onClick={() => setView({ kind: "edit", skill: s })}
            >
              <span className="skill-name">/{s.name}</span>
              {s.status === "draft" && <span className="skill-badge">Draft</span>}
              <span className="skill-title">{s.title || s.when || `${s.steps.length} steps`}</span>
              <span className="muted">
                <span className={cx("skill-scope", s.bot_ids.length > 0 && "some")}>
                  {scopeLabel(s, bots)}
                </span>{" "}
                · {SOURCE[s.source]}
                {s.use_count > 0 ? ` · used ${s.use_count}×` : ""} · {timeAgo(s.updated_at)}
              </span>
            </button>
          ))}
          {skills.data && all.length === 0 && (
            <p className="screen-help">
              No skills yet. Install a few from the Marketplace, or write your own.
            </p>
          )}
          {skills.data && all.length > 0 && list.length === 0 && current && (
            <p className="screen-help">No skills are for {current.name} yet.</p>
          )}
          {skills.error && <ErrorNotice>{skills.error}</ErrorNotice>}
        </>
      )}
    </div>
  );
}

function Marketplace({ onInstalled }: { onInstalled: () => void }) {
  const market = useResource(listMarketplace, { intervalMs: 0 });
  const [open, setOpen] = useState<string | null>(null);
  const install = useAction((key: string) => installSkill(key), {
    onDone: () => {
      market.refresh();
      onInstalled();
    },
  });
  return (
    <div>
      <p className="screen-help" style={{ marginTop: 0 }}>
        Packaged skills that ship with the runtime. Installing copies one into your library, where
        you can read and change it like your own.
      </p>
      {market.data?.skills.map((m: MarketSkill) => (
        <div key={m.key} className="market-item">
          <div className="market-head">
            <button
              type="button"
              className="linklike"
              onClick={() => setOpen(open === m.key ? null : m.key)}
            >
              /{m.name}
            </button>
            <span className="muted">{m.category}</span>
            <span style={{ flex: 1 }} />
            {m.installed ? (
              <span className="skill-badge ok">Installed</span>
            ) : (
              <button
                type="button"
                className="pbtn"
                disabled={install.pending}
                onClick={() => void install.run(m.key)}
              >
                Install
              </button>
            )}
          </div>
          <div className="market-blurb">{m.blurb}</div>
          {open === m.key && (
            <ol className="market-steps">
              {m.steps.map((step) => (
                <li key={step}>{step}</li>
              ))}
            </ol>
          )}
        </div>
      ))}
      {install.error && <ErrorNotice>{install.error}</ErrorNotice>}
      {market.error && <ErrorNotice>{market.error}</ErrorNotice>}
    </div>
  );
}

function fieldsOf(skill: Skill | null): SkillFields & { name: string } {
  if (!skill) return { ...EMPTY_SKILL, name: "" };
  return {
    name: skill.name,
    title: skill.title,
    when: skill.when,
    inputs: skill.inputs,
    steps: skill.steps,
    checks: skill.checks,
    output: skill.output,
    approvals: skill.approvals,
  };
}

function SkillEditor({
  skill,
  bots,
  current,
  onClose,
  onSaved,
}: {
  skill: Skill | null;
  bots: Bot[];
  current: Bot | null;
  onClose: () => void;
  onSaved: () => void;
}) {
  const [form, setForm] = useState(() => fieldsOf(skill));
  const [scope, setScope] = useState<string[]>(() => skill?.bot_ids ?? []);
  const [stepsText, setStepsText] = useState(() => (skill?.steps ?? []).join("\n"));
  const [ready, setReady] = useState(skill ? skill.status === "ready" : true);
  const set = (fields: Partial<typeof form>) => setForm((f) => ({ ...f, ...fields }));
  const steps = stepsText
    .split("\n")
    .map((s) => s.replace(/^\s*(\d+[.)]|[-*•])\s*/, "").trim())
    .filter(Boolean);

  const save = useAction(
    () => {
      const body = {
        ...form,
        steps,
        status: ready ? ("ready" as const) : ("draft" as const),
        bot_ids: scope,
      };
      return skill ? updateSkill(skill.id, body) : createSkill(body);
    },
    { onDone: onSaved },
  );
  const remove = useAction(() => deleteSkill(skill?.id ?? ""), { onDone: onSaved });

  return (
    <div className="form skill-editor">
      <div className="skill-editor-head">
        <button type="button" className="ibtn" onClick={onClose} aria-label="Back to skills">
          <ArrowLeftIcon />
        </button>
        <strong>{skill ? `/${skill.name}` : "New skill"}</strong>
        {skill && (
          <span className="muted">
            v{skill.version} · {SOURCE[skill.source]}
          </span>
        )}
      </div>
      {skill?.status === "draft" && skill.source === "demonstration" && (
        <p className="skill-note">
          Written up by {skill.updated_by_name || "an agent"} from your demonstration. Read the steps,
          make them general (what to look for, not where you happened to click), then mark it ready.
        </p>
      )}
      <div className="form-row">
        <label>
          <span>
            Name <small>— called as /name</small>
          </span>
          <input
            value={form.name}
            placeholder="weekly-vendor-check"
            onChange={(e) => set({ name: e.target.value })}
          />
        </label>
        <label>
          Title
          <input
            value={form.title}
            placeholder="Weekly vendor check"
            onChange={(e) => set({ title: e.target.value })}
          />
        </label>
      </div>
      <label>
        When to use it
        <textarea rows={2} value={form.when} onChange={(e) => set({ when: e.target.value })} />
      </label>
      <label>
        <span>
          What it needs <small>— information, files, sites, sign-ins</small>
        </span>
        <textarea rows={2} value={form.inputs} onChange={(e) => set({ inputs: e.target.value })} />
      </label>
      <label>
        <span>
          Steps <small>— one per line</small>
        </span>
        <textarea rows={7} value={stepsText} onChange={(e) => setStepsText(e.target.value)} />
      </label>
      <label>
        How to check the result
        <textarea rows={2} value={form.checks} onChange={(e) => set({ checks: e.target.value })} />
      </label>
      <label>
        What to hand back
        <textarea rows={2} value={form.output} onChange={(e) => set({ output: e.target.value })} />
      </label>
      <label>
        Needs your approval
        <textarea
          rows={2}
          value={form.approvals}
          placeholder="Sending, paying, posting, deleting"
          onChange={(e) => set({ approvals: e.target.value })}
        />
      </label>
      <ScopePicker value={scope} onChange={setScope} bots={bots} current={current} />
      <label className="check-row">
        <input type="checkbox" checked={ready} onChange={(e) => setReady(e.target.checked)} />
        Ready — agents may use it
      </label>
      {(save.error || remove.error) && <ErrorNotice>{save.error || remove.error}</ErrorNotice>}
      <div className="form-actions">
        {skill && (
          <button
            type="button"
            className="pbtn danger"
            style={{ marginRight: "auto" }}
            disabled={remove.pending}
            onClick={() => {
              if (window.confirm(`Delete the skill /${skill.name}?`)) void remove.run();
            }}
          >
            Delete
          </button>
        )}
        <button type="button" className="pbtn" onClick={onClose}>
          Cancel
        </button>
        <button
          type="button"
          className="pbtn primary"
          disabled={save.pending || steps.length === 0 || !(form.name || form.title).trim()}
          onClick={() => void save.run()}
        >
          {skill ? "Save skill" : "Create skill"}
        </button>
      </div>
    </div>
  );
}

/**
 * Every agent, or the ones ticked. Narrowing keeps a skill out of the other agents'
 * prompts entirely; widening it back is one click.
 */
function ScopePicker({
  value,
  onChange,
  bots,
  current,
}: {
  value: string[];
  onChange: (ids: string[]) => void;
  bots: Bot[];
  current: Bot | null;
}) {
  const some = value.length > 0;
  const choosable = bots.filter((b) => !b.hidden || value.includes(b.id));
  return (
    <fieldset className="skill-scope-picker">
      <legend>Who can use it</legend>
      <label className="check-row">
        <input type="radio" name="skill-scope" checked={!some} onChange={() => onChange([])} />
        <span>Every agent</span>
      </label>
      <label className="check-row">
        <input
          type="radio"
          name="skill-scope"
          checked={some}
          disabled={choosable.length === 0}
          onChange={() => onChange(current ? [current.id] : choosable.slice(0, 1).map((b) => b.id))}
        />
        <span>Only the agents I choose — the others never see it</span>
      </label>
      {some && (
        <div className="skill-scope-bots">
          {choosable.map((b) => (
            <label key={b.id} className="check-row">
              <input
                type="checkbox"
                checked={value.includes(b.id)}
                onChange={(e) =>
                  onChange(e.target.checked ? [...value, b.id] : value.filter((id) => id !== b.id))
                }
              />
              <span>
                {b.name}
                {b.parent_bot_id ? <small className="muted"> · helper</small> : null}
              </span>
            </label>
          ))}
        </div>
      )}
    </fieldset>
  );
}
