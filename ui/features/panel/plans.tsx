"use client";

import type { Limits, Plan, PlanInput } from "@/lib/api/platform";
import { cx } from "@/lib/cx";
import { Tag } from "./controls";
import { FormGrid, FormRow, FormSection, MoneyInput, TextArea, TextInput, Toggle } from "./form";
import { centsToUnits, fmtNumber, money, parseCount, unitsToCents } from "./format";

/**
 * A plan as an editor holds it — every field a string as typed — and the conversions
 * to and from the wire. Both panels edit plans; the platform's carry limits and app
 * store ids, a reseller's carry the platform plan they resell. What they share is here.
 */

export interface PlanDraft {
  code: string;
  name: string;
  description: string;
  price: string;
  yearly: string;
  currency: string;
  trial: string;
  features: string;
  public: boolean;
  active: boolean;
  position: string;
  apple: string;
  google: string;
  maxAgents: string;
  maxMembers: string;
  aiAllowance: string;
  byok: boolean;
  basePlanId: string;
}

export function planToDraft(plan: Plan | null, defaults: Partial<PlanDraft> = {}): PlanDraft {
  if (!plan) {
    return {
      code: "",
      name: "",
      description: "",
      price: "",
      yearly: "",
      currency: "usd",
      trial: "0",
      features: "",
      public: true,
      active: true,
      position: "0",
      apple: "",
      google: "",
      maxAgents: "",
      maxMembers: "",
      aiAllowance: "",
      byok: true,
      basePlanId: "",
      ...defaults,
    };
  }
  const l = plan.limits;
  return {
    code: plan.code,
    name: plan.name,
    description: plan.description,
    price: centsToUnits(plan.price_cents),
    yearly: centsToUnits(plan.yearly_price_cents),
    currency: plan.currency,
    trial: String(plan.trial_days),
    features: plan.features.join("\n"),
    public: plan.public,
    active: plan.active,
    position: String(plan.position),
    apple: plan.provider_ids.apple ?? "",
    google: plan.provider_ids.google ?? "",
    maxAgents: l.max_agents == null ? "" : String(l.max_agents),
    maxMembers: l.max_members == null ? "" : String(l.max_members),
    aiAllowance: centsToUnits(l.monthly_ai_cents),
    byok: l.byok ?? true,
    basePlanId: plan.base_plan_id ?? "",
  };
}

/**
 * The draft as a `PlanInput`, or the first thing wrong with it. `kind` decides which of
 * the extra parts are sent: a reseller's plan must not carry limits (the server refuses
 * them), and the platform's has no base plan.
 */
export function draftToInput(d: PlanDraft, kind: "platform" | "reseller"): { input: PlanInput } | { error: string } {
  if (!d.code.trim()) return { error: "A plan needs a code." };
  if (!d.name.trim()) return { error: "A plan needs a name." };
  const price = unitsToCents(d.price) ?? 0;
  const yearly = unitsToCents(d.yearly) ?? 0;
  if (Number.isNaN(price) || Number.isNaN(yearly)) return { error: "Prices are amounts like 19 or 19.99." };
  const trial = parseCount(d.trial) ?? 0;
  if (Number.isNaN(trial) || trial > 365) return { error: "Trial days is a whole number up to 365." };
  const position = parseCount(d.position) ?? 0;
  if (Number.isNaN(position)) return { error: "Position is a whole number." };
  if (!/^[a-z]{3}$/i.test(d.currency.trim())) return { error: "Currency is a three-letter code, like usd or inr." };
  const features = d.features
    .split("\n")
    .map((f) => f.trim())
    .filter(Boolean);
  if (features.length > 20) return { error: "At most 20 features." };
  const input: PlanInput = {
    code: d.code.trim().toLowerCase(),
    name: d.name.trim(),
    description: d.description.trim(),
    price_cents: price,
    yearly_price_cents: yearly,
    currency: d.currency.trim().toLowerCase(),
    trial_days: trial,
    features,
    public: d.public,
    active: d.active,
    position,
  };
  if (kind === "reseller") {
    if (!d.basePlanId) return { error: "Choose which platform plan this one resells." };
    input.base_plan_id = d.basePlanId;
    return { input };
  }
  const maxAgents = parseCount(d.maxAgents);
  const maxMembers = parseCount(d.maxMembers);
  const ai = unitsToCents(d.aiAllowance);
  if (Number.isNaN(maxAgents) || Number.isNaN(maxMembers)) return { error: "Limits are whole numbers, or blank for unlimited." };
  if (Number.isNaN(ai)) return { error: "The AI allowance is an amount, or blank for unlimited." };
  input.limits = { max_agents: maxAgents, max_members: maxMembers, monthly_ai_cents: ai, byok: d.byok };
  input.provider_ids = {
    ...(d.apple.trim() ? { apple: d.apple.trim() } : {}),
    ...(d.google.trim() ? { google: d.google.trim() } : {}),
  };
  return { input };
}

/** The fields every plan has, as a block of form rows. */
export function PlanBasicsFields({
  draft,
  set,
  lockCode,
}: {
  draft: PlanDraft;
  set: (patch: Partial<PlanDraft>) => void;
  /** The free plan's code stays `free`. */
  lockCode?: boolean;
}) {
  return (
    <>
      <FormGrid>
        <FormRow label="Name">
          <TextInput value={draft.name} onChange={(name) => set({ name })} maxLength={60} placeholder="Pro" />
        </FormRow>
        <FormRow label="Code" hint={lockCode ? "The free plan's code can't change." : "Lowercase, used in links and the API."}>
          <TextInput
            mono
            value={draft.code}
            onChange={(code) => set({ code })}
            disabled={lockCode}
            placeholder="pro"
          />
        </FormRow>
        <FormRow label="Description" wide>
          <TextInput
            value={draft.description}
            onChange={(description) => set({ description })}
            maxLength={300}
            placeholder="For small teams that run agents every day"
          />
        </FormRow>
      </FormGrid>
      <FormSection title="Pricing" sub="Leave a price blank or 0 for free. Amounts are in the currency below." />
      <FormGrid>
        <FormRow label="Monthly price">
          <MoneyInput value={draft.price} onChange={(price) => set({ price })} currency={draft.currency} />
        </FormRow>
        <FormRow label="Yearly price" hint="0 hides the yearly option.">
          <MoneyInput value={draft.yearly} onChange={(yearly) => set({ yearly })} currency={draft.currency} />
        </FormRow>
        <FormRow label="Currency" hint="ISO code: usd, inr, eur…">
          <TextInput
            mono
            value={draft.currency}
            onChange={(currency) => set({ currency })}
            maxLength={3}
            placeholder="usd"
          />
        </FormRow>
        <FormRow label="Trial days">
          <TextInput value={draft.trial} onChange={(trial) => set({ trial })} inputMode="numeric" />
        </FormRow>
      </FormGrid>
      <FormSection title="Shown to customers" />
      <FormGrid>
        <FormRow label="Features" hint="One per line, up to 20 — the plan card's bullet list." wide>
          <TextArea
            value={draft.features}
            onChange={(features) => set({ features })}
            rows={5}
            placeholder={"10 agents\nPriority support"}
          />
        </FormRow>
        <FormRow label="Position" hint="Lower comes first.">
          <TextInput value={draft.position} onChange={(position) => set({ position })} inputMode="numeric" />
        </FormRow>
        <div className="pn-field pn-toggles">
          <Toggle
            checked={draft.public}
            onChange={(v) => set({ public: v })}
            label="Public"
            hint="Listed on the pricing page; otherwise only assignable by hand."
          />
          <Toggle
            checked={draft.active}
            onChange={(v) => set({ active: v })}
            label="Active"
            hint="Inactive plans can't be chosen; existing subscribers keep them."
          />
        </div>
      </FormGrid>
    </>
  );
}

/** `3 agents · 5 members · $10 AI · own keys` — a plan's limits in one line. */
export function limitsSummary(limits: Partial<Limits>, currency: string): string {
  const n = (v: number | null | undefined, word: string) =>
    v == null ? `unlimited ${word}` : `${fmtNumber(v)} ${word}`;
  return [
    n(limits.max_agents, "agents"),
    n(limits.max_members, "members"),
    limits.monthly_ai_cents == null ? "unlimited AI" : `${money(limits.monthly_ai_cents, currency)} AI / mo`,
    limits.byok === false ? "no own keys" : "own keys allowed",
  ].join(" · ");
}

/** A plan as a card in a list: price, status, what it gives. */
export function PlanCard({
  plan,
  detail,
  onOpen,
}: {
  plan: Plan;
  detail?: string;
  onOpen: () => void;
}) {
  return (
    <button type="button" className={cx("pn-plan", !plan.active && "retired")} onClick={onOpen}>
      <div className="pn-plan-top">
        <div>
          <div className="pn-plan-name">{plan.name}</div>
          <code className="pn-mono">{plan.code}</code>
        </div>
        <div className="pn-plan-tags">
          {!plan.active ? <Tag tone="bad">retired</Tag> : plan.public ? <Tag tone="ok">public</Tag> : <Tag tone="faint">hidden</Tag>}
          {plan.trial_days > 0 && <Tag tone="faint">{plan.trial_days}-day trial</Tag>}
        </div>
      </div>
      <div className="pn-plan-price">
        {plan.price_cents ? (
          <>
            {money(plan.price_cents, plan.currency)}
            <small>/mo</small>
          </>
        ) : (
          "Free"
        )}
        {plan.yearly_price_cents > 0 && (
          <span className="pn-plan-yearly">{money(plan.yearly_price_cents, plan.currency)}/yr</span>
        )}
      </div>
      {plan.description && <p className="pn-plan-desc">{plan.description}</p>}
      {detail && <p className="pn-plan-detail">{detail}</p>}
    </button>
  );
}
