"use client";

import { ChevronRightIcon } from "@/components/icons";
import type { LeaveOut, PlannedSkill, TemplatePreview } from "@/lib/api/bots";
import { cx } from "@/lib/cx";
import { DECISION_LABEL, ruleAction } from "../lib/rules";

/**
 * What a template adds to the agent it makes, before the agent exists: its skills,
 * routines, approval rules and suggested apps — and, for a team, each helper's. Every
 * skill and routine has a switch; the server leaves out what is off (`leave_out`).
 *
 * The rules are the server's (`domain/templates.py`) and this only shows them: skills
 * from the built-in gallery arrive ready, a file's or a link's as drafts; routines
 * arrive paused; "allow" rules are kept only if the person ticks the box; apps are
 * suggestions to install, never installed here.
 */

export interface KitChoices {
  leaveOut: LeaveOut;
  keepAllows: boolean;
}

export const NO_CHOICES: KitChoices = { leaveOut: { skills: [], routines: [] }, keepAllows: false };

const toggle = (list: string[], name: string, on: boolean) =>
  on ? list.filter((n) => n !== name) : list.includes(name) ? list : [...list, name];

export function KitReview({
  preview,
  helpers = [],
  choices,
  onChange,
}: {
  preview: TemplatePreview;
  helpers?: TemplatePreview[];
  choices: KitChoices;
  onChange: (next: KitChoices) => void;
}) {
  const { plan } = preview;
  const t = preview.template;
  const skipSkill = (name: string, on: boolean) =>
    onChange({ ...choices, leaveOut: { ...choices.leaveOut, skills: toggle(choices.leaveOut.skills, name, on) } });
  const skipRoutine = (name: string, on: boolean) =>
    onChange({
      ...choices,
      leaveOut: { ...choices.leaveOut, routines: toggle(choices.leaveOut.routines, name, on) },
    });

  return (
    <>
      {plan.skills.length > 0 && (
        <section className="setup-card kit-section" aria-labelledby="kit-skills">
          <KitHead id="kit-skills" title="Skills" count={plan.skills.length - choices.leaveOut.skills.length}>
            Procedures {t.name} follows for its main jobs. Read one before you keep it — a skill is
            instructions.
          </KitHead>
          <ul className="kit-list">
            {plan.skills.map((s) => (
              <SkillRow
                key={s.name}
                skill={s}
                on={!choices.leaveOut.skills.includes(s.name)}
                onToggle={(on) => skipSkill(s.name, on)}
              />
            ))}
          </ul>
        </section>
      )}

      {plan.routines.length > 0 && (
        <section className="setup-card kit-section" aria-labelledby="kit-routines">
          <KitHead id="kit-routines" title="Routines" count={plan.routines.length - choices.leaveOut.routines.length}>
            Work it can do on a schedule or when something happens. They arrive paused: turn each
            one on in Details once you&apos;ve read it.
          </KitHead>
          <ul className="kit-list">
            {plan.routines.map((r) => {
              const on = !choices.leaveOut.routines.includes(r.name);
              return (
                <li key={r.name} className={cx("kit-item", !on && "off")}>
                  <div className="kit-item-head">
                    <span className="kit-item-text">
                      <strong>{r.name}</strong>
                      <span className="kit-meta">
                        {r.when} · <span className="kit-chip">Paused</span>
                      </span>
                    </span>
                    <Switch on={on} label={`Add the ${r.name} routine`} onChange={(v) => skipRoutine(r.name, v)} />
                  </div>
                  <p className="kit-detail">{r.instruction}</p>
                </li>
              );
            })}
          </ul>
        </section>
      )}

      {(plan.rules.length > 0 || plan.allows.length > 0 || t.auto_review) && (
        <section className="setup-card kit-section" aria-labelledby="kit-rules">
          <KitHead id="kit-rules" title="Approvals">
            Added to the defaults: it already asks before anything consequential.
          </KitHead>
          <ul className="kit-list">
            {plan.rules.map((r) => (
              <li key={`${r.action_type}:${r.host}`} className="kit-rule">
                <span className={`kit-decision ${r.decision}`}>{DECISION_LABEL[r.decision]}</span>
                <span>
                  {ruleAction(r.action_type)}
                  {r.host && (
                    <>
                      {" "}
                      on <code>{r.host}</code>
                    </>
                  )}
                </span>
              </li>
            ))}
            {t.auto_review && (
              <li className="kit-rule">
                <span className="kit-decision ask">Auto Review</span>
                <span>A second model checks each risky step against what you asked</span>
              </li>
            )}
          </ul>
          {plan.allows.length > 0 && (
            <label className="check-row">
              <input
                type="checkbox"
                checked={choices.keepAllows}
                onChange={(e) => onChange({ ...choices, keepAllows: e.target.checked })}
              />
              <span>
                Also let it go ahead without asking for{" "}
                {plan.allows
                  .map((r) => ruleAction(r.action_type) + (r.host ? ` on ${r.host}` : ""))
                  .join("; ")}
                . Leave this off unless you trust whoever made the template.
              </span>
            </label>
          )}
        </section>
      )}

      {plan.apps.length > 0 && (
        <section className="setup-card kit-section" aria-labelledby="kit-apps">
          <KitHead id="kit-apps" title="Works best with">
            Apps from the marketplace it can use directly. Nothing is installed now — add them in
            Apps when you want them.
          </KitHead>
          <ul className="kit-list">
            {plan.apps.map((a) => (
              <li key={a.key} className="kit-app">
                <strong>{a.title}</strong>
                <span className="kit-meta">
                  {a.blurb}
                  {a.needs_token ? " Needs a token from you." : ""}
                </span>
              </li>
            ))}
          </ul>
        </section>
      )}

      {helpers.length > 0 && (
        <section className="setup-card kit-section" aria-labelledby="kit-team">
          <KitHead id="kit-team" title="Its team" count={helpers.length}>
            Helpers made with it, under it. {t.name} hands them work with ask_bot; they share its
            files, and each brings its own skills.
          </KitHead>
          <ul className="kit-list">
            {helpers.map((h) => (
              <li key={h.template.name} className="kit-item">
                <div className="kit-item-text">
                  <strong>{h.template.name}</strong>
                  <span className="kit-meta">
                    {h.template.label}
                    {h.plan.skills.length > 0 && ` · ${h.plan.skills.map((s) => `/${s.name}`).join(", ")}`}
                  </span>
                </div>
                <p className="kit-detail">{h.template.brief.mission}</p>
              </li>
            ))}
          </ul>
        </section>
      )}
    </>
  );
}

function KitHead({
  id,
  title,
  count,
  children,
}: {
  id: string;
  title: string;
  count?: number;
  children: React.ReactNode;
}) {
  return (
    <div className="kit-head">
      <h3 id={id}>
        {title}
        {count !== undefined && <span className="kit-count">{count}</span>}
      </h3>
      <p>{children}</p>
    </div>
  );
}

function Switch({ on, label, onChange }: { on: boolean; label: string; onChange: (on: boolean) => void }) {
  return (
    <input
      type="checkbox"
      role="switch"
      className="switch"
      aria-label={label}
      checked={on}
      onChange={(e) => onChange(e.target.checked)}
    />
  );
}

function SkillRow({ skill, on, onToggle }: { skill: PlannedSkill; on: boolean; onToggle: (on: boolean) => void }) {
  const existing = skill.existing;
  return (
    <li className={cx("kit-item", !on && "off")}>
      <div className="kit-item-head">
        <span className="kit-item-text">
          <strong className="kit-mono">
            /{skill.name}
            {skill.title && <span className="kit-title"> — {skill.title}</span>}
          </strong>
          <span className="kit-meta">
            {existing ? (
              <>
                <span className="kit-chip">In your library</span> it uses that one
                {existing.status === "draft" ? ", still a draft" : ""}
              </>
            ) : skill.status === "draft" ? (
              <>
                <span className="kit-chip strong">Draft</span> offered once you mark it ready
              </>
            ) : (
              <>
                <span className="kit-chip">Ready</span> for this agent only
              </>
            )}
          </span>
        </span>
        <Switch on={on} label={`Add the /${skill.name} skill`} onChange={onToggle} />
      </div>
      {skill.when && <p className="kit-detail">{skill.when}</p>}
      <details className="kit-more">
        <summary>
          <ChevronRightIcon aria-hidden /> Read the steps
        </summary>
        <ol>
          {skill.steps.map((step, i) => (
            <li key={i}>{step}</li>
          ))}
        </ol>
        {skill.checks && (
          <p>
            <span className="kit-label">Checks</span> {skill.checks}
          </p>
        )}
        {skill.approvals && (
          <p>
            <span className="kit-label">Needs approval</span> {skill.approvals}
          </p>
        )}
      </details>
    </li>
  );
}
