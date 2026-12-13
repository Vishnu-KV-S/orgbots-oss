"use client";

import { NoSymbolIcon, XMarkIcon } from "@/components/icons";
import { useCallback, useEffect, useRef, useState } from "react";
import { Disclosure, ErrorNotice, filledSummary } from "@/components/ui";
import {
  type Bot,
  type BotBrief,
  type BriefRevision,
  briefOf,
  listRevisions,
  restoreRevision,
  updateBot,
} from "@/lib/api/bots";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { cx } from "@/lib/cx";
import { timeAgo } from "../lib/text";

/**
 * A list edited one line per row, like a native list: Enter adds a row after this one,
 * Backspace on an empty row removes it, and the last row is always an empty one to type
 * into. Blank rows are kept while typing; the server drops them (and duplicates) on save.
 */
function LineList({
  value,
  onChange,
  placeholder,
  marker,
  label,
}: {
  value: string[];
  onChange: (lines: string[]) => void;
  placeholder: string;
  marker: "dot" | "no";
  label: string;
}) {
  const rows = value.length > 0 && value[value.length - 1] === "" ? value : [...value, ""];
  const refs = useRef<(HTMLInputElement | null)[]>([]);
  const [focus, setFocus] = useState<number | null>(null);
  useEffect(() => {
    if (focus === null) return;
    refs.current[focus]?.focus();
    setFocus(null);
  }, [focus]);

  const edit = (i: number, text: string) => {
    const next = [...rows];
    next[i] = text;
    onChange(next);
  };
  return (
    <ul className="lines" aria-label={label}>
      {rows.map((line, i) => (
        <li key={i} className={cx("line", line === "" && i === rows.length - 1 && "new")}>
          <span className={cx("line-mark", marker)} aria-hidden>
            {marker === "no" ? <NoSymbolIcon /> : null}
          </span>
          <input
            ref={(el) => {
              refs.current[i] = el;
            }}
            value={line}
            placeholder={i === rows.length - 1 ? placeholder : ""}
            aria-label={`${label} ${i + 1}`}
            onChange={(e) => edit(i, e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" && !e.nativeEvent.isComposing) {
                e.preventDefault();
                if (line.trim() === "") return;
                if (rows[i + 1] === "") {
                  setFocus(i + 1);
                  return;
                }
                const next = [...rows];
                next.splice(i + 1, 0, "");
                onChange(next);
                setFocus(i + 1);
              } else if (e.key === "Backspace" && line === "" && rows.length > 1) {
                e.preventDefault();
                onChange(rows.filter((_, j) => j !== i));
                setFocus(Math.max(0, i - 1));
              } else if (e.key === "ArrowDown" && i < rows.length - 1) {
                e.preventDefault();
                setFocus(i + 1);
              } else if (e.key === "ArrowUp" && i > 0) {
                e.preventDefault();
                setFocus(i - 1);
              }
            }}
          />
          {line !== "" && (
            <button
              type="button"
              className="line-x"
              aria-label={`Remove “${line}”`}
              tabIndex={-1}
              onClick={() => onChange(rows.filter((_, j) => j !== i))}
            >
              <XMarkIcon />
            </button>
          )}
        </li>
      ))}
    </ul>
  );
}

function Field({ label, hint, children }: { label: string; hint?: string; children: React.ReactNode }) {
  return (
    <div className="field">
      <div className="field-head">
        <span className="field-label">{label}</span>
        {hint && <span className="field-hint">{hint}</span>}
      </div>
      {children}
    </div>
  );
}

/**
 * The fields of a brief, simple first: its job, what it does and what it must never do
 * are in view; working style, when to ask and standing notes wait under Advanced, whose
 * closed row names whatever is set in there. A caller adds its own fields to Advanced
 * (`advanced`, shown before the brief's) and names the ones that are set (`filled`).
 */
export function BriefFields({
  value,
  onChange,
  advanced,
  advancedAfter,
  filled = [],
}: {
  value: BotBrief;
  onChange: (brief: BotBrief) => void;
  advanced?: React.ReactNode;
  advancedAfter?: React.ReactNode;
  filled?: [string, unknown][];
}) {
  const set = <K extends keyof BotBrief>(key: K, v: BotBrief[K]) =>
    onChange({ ...value, [key]: v });
  return (
    <div className="brief-fields">
      <Field label="Job" hint="What it is for, in a sentence or two">
        <textarea
          className="grow"
          rows={2}
          value={value.mission}
          aria-label="Job"
          placeholder="e.g. Keep my travel organised: find, compare and hold bookings."
          onChange={(e) => set("mission", e.target.value)}
        />
      </Field>
      <Field label="Responsibilities">
        <LineList
          label="Responsibility"
          marker="dot"
          value={value.duties}
          onChange={(v) => set("duties", v)}
          placeholder="Add a responsibility"
        />
      </Field>
      <Field label="Boundaries" hint="Lines it must never cross">
        <LineList
          label="Boundary"
          marker="no"
          value={value.boundaries}
          onChange={(v) => set("boundaries", v)}
          placeholder="e.g. Never pay for anything without asking me"
        />
      </Field>
      <Disclosure
        label="Advanced"
        summary={filledSummary([
          ...filled,
          ["Working style", value.style],
          ["When to ask", value.escalation],
          ["Notes", value.notes],
        ])}
      >
        <div className="brief-fields">
          {advanced}
          <div className="field-pair">
            <Field label="Working style">
              <textarea
                className="grow"
                rows={2}
                value={value.style}
                aria-label="Working style"
                placeholder="e.g. Short answers, lead with the result"
                onChange={(e) => set("style", e.target.value)}
              />
            </Field>
            <Field label="When to ask">
              <textarea
                className="grow"
                rows={2}
                value={value.escalation}
                aria-label="When to ask"
                placeholder="e.g. Before spending over $100"
                onChange={(e) => set("escalation", e.target.value)}
              />
            </Field>
          </div>
          <Field label="Standing notes" hint="Anything else it should always know">
            <textarea
              className="grow"
              rows={2}
              value={value.notes}
              aria-label="Standing notes"
              onChange={(e) => set("notes", e.target.value)}
            />
          </Field>
          {advancedAfter}
        </div>
      </Disclosure>
    </div>
  );
}

/**
 * Reset and Save, shown only while there is something to save; otherwise just the note
 * (when there is one). They slide in rather than sitting there disabled.
 */
export function SaveBar({
  dirty,
  pending,
  onReset,
  onSave,
  note,
  saveLabel = "Save",
  canSave = true,
}: {
  dirty: boolean;
  pending: boolean;
  onReset: () => void;
  onSave: () => void;
  note?: string;
  saveLabel?: string;
  canSave?: boolean;
}) {
  if (!dirty && !note) return null;
  return (
    <div className="savebar">
      {note && <span className="savebar-note">{note}</span>}
      {dirty && (
        <span className="savebar-actions">
          <button type="button" className="pbtn" disabled={pending} onClick={onReset}>
            Reset
          </button>
          <button
            type="button"
            className="pbtn primary"
            disabled={pending || !canSave}
            onClick={onSave}
          >
            {pending ? "Saving…" : saveLabel}
          </button>
        </span>
      )}
    </div>
  );
}

const clean = (b: BotBrief): BotBrief => ({
  ...b,
  duties: b.duties.map((l) => l.trim()).filter(Boolean),
  boundaries: b.boundaries.map((l) => l.trim()).filter(Boolean),
});

const same = (a: BotBrief, b: BotBrief) => JSON.stringify(clean(a)) === JSON.stringify(clean(b));

export function editorLabel(r: BriefRevision, bots: Bot[]): string {
  if (r.editor_kind === "person") return "You";
  if (r.editor_kind === "self") return `${r.editor_name || "The agent"} (itself)`;
  const parent = bots.find((b) => b.id === r.editor_bot_id);
  return `${parent?.name ?? r.editor_name ?? "Its parent agent"} (parent)`;
}

/**
 * The primary instruction, in the details pane. The bot reads it at the top of every
 * step; the bot itself and the bot that created it may revise it, and every revision —
 * theirs or yours — is listed here with who made it and why, and can be restored.
 */
export function BriefSection({
  bot,
  bots,
  onChanged,
}: {
  bot: Bot;
  bots: Bot[];
  onChanged: () => void;
}) {
  const saved = briefOf(bot);
  const [form, setForm] = useState<BotBrief>(saved);
  const [showHistory, setShowHistory] = useState(false);
  const dirty = !same(form, saved);
  // Follow the server while not editing, so a revision the bot makes appears live; a
  // different bot always replaces the form.
  const shownFor = useRef(bot.id);
  useEffect(() => {
    if (shownFor.current !== bot.id || !dirty) setForm(briefOf(bot));
    shownFor.current = bot.id;
  }, [bot.id, bot.brief_rev]); // eslint-disable-line react-hooks/exhaustive-deps

  const fetcher = useCallback(
    (signal: AbortSignal) => listRevisions(bot.id, signal),
    [bot.id, bot.brief_rev], // eslint-disable-line react-hooks/exhaustive-deps
  );
  const revisions = useResource(fetcher, { intervalMs: 15000 });
  const latest = revisions.data?.revisions[0];

  const save = useAction(() => updateBot(bot.id, { brief: clean(form) }), { onDone: onChanged });
  // Shown at once on click; the server's value takes over again when it arrives.
  const [locked, setLocked] = useState(bot.brief_locked);
  useEffect(() => setLocked(bot.brief_locked), [bot.id, bot.brief_locked]);
  const lock = useAction((value: boolean) => updateBot(bot.id, { brief_locked: value }), {
    onDone: onChanged,
  });
  const restore = useAction((rev: number) => restoreRevision(bot.id, rev), {
    onDone: () => {
      onChanged();
      revisions.refresh();
    },
  });

  return (
    <section className="dsec">
      <h3>Primary instruction</h3>
      <p className="dsec-sub">
        Read before every step, and it outranks everything else. {bot.name}
        {bot.parent_bot_id ? " and the agent that created it" : ""} can revise it; every change is kept.
      </p>
      <div className="form clean">
        <BriefFields
          value={form}
          onChange={setForm}
          filled={[["Locked", locked]]}
          advancedAfter={
            <label className="switch-row">
              <span>
                Only I can change this brief
                <small>While on, no agent can revise it — not even {bot.name}</small>
              </span>
              <input
                type="checkbox"
                role="switch"
                className="switch"
                checked={locked}
                disabled={lock.pending}
                onChange={(e) => {
                  const value = e.target.checked;
                  setLocked(value);
                  void lock.run(value).then((r) => r === null && setLocked(!value));
                }}
              />
            </label>
          }
        />
        {(save.error || lock.error || restore.error) && (
          <ErrorNotice>{save.error || lock.error || restore.error}</ErrorNotice>
        )}
        <SaveBar
          dirty={dirty}
          pending={save.pending}
          onReset={() => setForm(saved)}
          onSave={() => void save.run()}
          note={
            latest
              ? `Rev ${latest.rev} · ${editorLabel(latest, bots)} · ${timeAgo(latest.created_at)}`
              : undefined
          }
        />
      </div>

      {(revisions.data?.revisions.length ?? 0) > 0 && (
        <div className="history">
          <button
            type="button"
            className="linklike"
            aria-expanded={showHistory}
            onClick={() => setShowHistory((s) => !s)}
          >
            {showHistory ? "Hide" : "Show"} history ({revisions.data?.revisions.length})
          </button>
          {showHistory && (
            <ol className="revisions">
              {revisions.data?.revisions.map((r) => (
                <li key={r.rev}>
                  <div className="rev-head">
                    <strong>Rev {r.rev}</strong>
                    <span>{editorLabel(r, bots)}</span>
                    <span className="muted">{timeAgo(r.created_at)}</span>
                    {r.rev !== bot.brief_rev && (
                      <button
                        type="button"
                        className="linklike"
                        disabled={restore.pending}
                        onClick={() => void restore.run(r.rev)}
                      >
                        Restore
                      </button>
                    )}
                  </div>
                  {r.changed.length > 0 && (
                    <div className="muted">Changed: {r.changed.join(", ")}</div>
                  )}
                  {r.reason && <div className="why">“{r.reason}”</div>}
                </li>
              ))}
            </ol>
          )}
        </div>
      )}
    </section>
  );
}
