"use client";

import { useCallback, useState } from "react";
import {
  addResellerPlan,
  deleteResellerPlan,
  resellerPlans,
  saveResellerPlan,
  type Plan,
} from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { PlusIcon, TrashIcon } from "@/components/icons";
import {
  Btn,
  ConfirmDialog,
  Drawer,
  FormActions,
  FormRow,
  FormSection,
  PageHead,
  PlanBasicsFields,
  PlanCard,
  Select,
  draftToInput,
  limitsSummary,
  planToDraft,
  useFlash,
  type PlanDraft,
} from "@/features/panel";
import type { ResellerCtx } from "../ResellerScreen";

/**
 * The plans this reseller sells. Each one resells a platform plan: the reseller sets
 * the name, price and pitch; the platform plan underneath sets what the customer gets
 * (agents, members, AI allowance), so those show here read-only.
 */
export function PlansSection({ ctx }: { ctx: ResellerCtx }) {
  const res = useResource(useCallback(() => resellerPlans(ctx.id), [ctx.id]));
  const [editing, setEditing] = useState<Plan | "new" | null>(null);
  const [flash, setFlash] = useFlash(4000);
  const plans = [...(res.data?.plans ?? [])].sort(
    (a, b) => Number(b.active) - Number(a.active) || a.position - b.position || a.price_cents - b.price_cents,
  );
  const bases = res.data?.base_plans ?? [];
  const baseOf = (p: Plan) => bases.find((b) => b.id === p.base_plan_id);
  return (
    <>
      <PageHead
        title="Plans"
        sub="What your customers can buy. Each resells one of the platform's plans."
        actions={
          ctx.owner && (
            <Btn variant="primary" icon={PlusIcon} onClick={() => setEditing("new")} disabled={!bases.length}>
              New plan
            </Btn>
          )
        }
      />
      {!ctx.owner && <p className="pn-hint">Only the reseller&apos;s owners can add or change plans.</p>}
      {flash && <p className="pn-notice-bar">{flash}</p>}
      {res.error && !res.data && <ErrorNotice>{res.error}</ErrorNotice>}
      {!res.data && !res.error && <div className="pn-skeleton tall" />}
      {res.data && plans.length === 0 && (
        <p className="pn-hint">
          No plans of your own yet. Until you add one, your customers see the platform&apos;s plans.
        </p>
      )}
      <div className="pn-plan-grid">
        {plans.map((p) => {
          const base = baseOf(p);
          return (
            <PlanCard
              key={p.id}
              plan={p}
              detail={base ? `Resells ${base.name} — ${limitsSummary(base.limits, base.currency)}` : "Its platform plan is gone"}
              onOpen={() => ctx.owner && setEditing(p)}
            />
          );
        })}
      </div>
      {editing && (
        <PlanEditor
          ctx={ctx}
          plan={editing === "new" ? null : editing}
          bases={bases}
          onClose={() => setEditing(null)}
          onDone={(message) => {
            setEditing(null);
            setFlash(message);
            res.refresh();
          }}
        />
      )}
    </>
  );
}

function PlanEditor({
  ctx,
  plan,
  bases,
  onClose,
  onDone,
}: {
  ctx: ResellerCtx;
  plan: Plan | null;
  bases: Plan[];
  onClose: () => void;
  onDone: (message: string) => void;
}) {
  const [draft, setDraft] = useState<PlanDraft>(() =>
    planToDraft(plan, { basePlanId: bases[0]?.id ?? "", currency: bases[0]?.currency ?? "usd" }),
  );
  const set = (patch: Partial<PlanDraft>) => setDraft((d) => ({ ...d, ...patch }));
  const [invalid, setInvalid] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const base = bases.find((b) => b.id === draft.basePlanId);
  const save = useAction(
    () => {
      const out = draftToInput(draft, "reseller");
      if ("error" in out) throw new Error(out.error);
      return plan ? saveResellerPlan(ctx.id, plan.id, out.input) : addResellerPlan(ctx.id, out.input);
    },
    { onDone: (p) => onDone(plan ? `Saved ${p.name}.` : `Added ${p.name}.`) },
  );
  const remove = useAction(() => deleteResellerPlan(ctx.id, plan!.id), {
    onDone: (r) =>
      onDone(
        r.outcome === "deleted"
          ? `Deleted ${plan!.name}.`
          : `${plan!.name} has subscribers, so it was retired instead: hidden and inactive, kept by those already on it.`,
      ),
  });

  return (
    <Drawer open onClose={onClose} title={plan ? `Edit ${plan.name}` : "New plan"} sub="Your price and pitch on top of a platform plan.">
      <form
        onSubmit={(e) => {
          e.preventDefault();
          const out = draftToInput(draft, "reseller");
          setInvalid("error" in out ? out.error : null);
          if (!("error" in out)) void save.run();
        }}
      >
        <FormSection title="Resells" sub="What the customer gets comes from this platform plan." />
        <FormRow label="Platform plan" wide>
          <Select
            value={draft.basePlanId}
            onChange={(basePlanId) => set({ basePlanId })}
            options={[
              ...(draft.basePlanId && !base ? [{ value: draft.basePlanId, label: "A retired platform plan" }] : []),
              ...bases.map((b) => ({ value: b.id, label: b.name })),
            ]}
          />
        </FormRow>
        {base && (
          <div className="pn-readonly">
            <span className="pn-label">Gives</span>
            <span>{limitsSummary(base.limits, base.currency)}</span>
          </div>
        )}
        <PlanBasicsFields draft={draft} set={set} />
        {(invalid || save.error) && <ErrorNotice>{invalid || save.error}</ErrorNotice>}
        <FormActions>
          {plan && (
            <Btn variant="danger" icon={TrashIcon} onClick={() => setConfirmDelete(true)}>
              Delete
            </Btn>
          )}
          <span className="pn-grow" />
          <Btn variant="ghost" onClick={onClose}>
            Cancel
          </Btn>
          <Btn type="submit" variant="primary" pending={save.pending}>
            {plan ? "Save plan" : "Add plan"}
          </Btn>
        </FormActions>
      </form>
      <ConfirmDialog
        open={confirmDelete}
        title={`Delete ${plan?.name}?`}
        confirmLabel="Delete"
        danger
        pending={remove.pending}
        error={remove.error}
        onConfirm={() => void remove.run()}
        onClose={() => (setConfirmDelete(false), remove.reset())}
      >
        A plan nobody has been on is deleted. One with subscribers is retired instead — hidden and
        inactive — and they keep it until they change plans.
      </ConfirmDialog>
    </Drawer>
  );
}
