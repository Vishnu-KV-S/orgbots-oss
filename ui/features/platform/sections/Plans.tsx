"use client";

import { useState } from "react";
import {
  addPlatformPlan,
  deletePlatformPlan,
  platformPlans,
  savePlatformPlan,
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
  FormGrid,
  FormRow,
  FormSection,
  MoneyInput,
  PageHead,
  PlanBasicsFields,
  PlanCard,
  TextInput,
  Toggle,
  draftToInput,
  limitsSummary,
  planToDraft,
  useFlash,
  type PlanDraft,
} from "@/features/panel";

/**
 * The platform's plans: what each costs and what it allows. A reseller's plans resell
 * these, so a limit changed here changes it for every reseller's plan built on it.
 */
export function PlansSection() {
  const plans = useResource(platformPlans);
  const [editing, setEditing] = useState<Plan | "new" | null>(null);
  const [flash, setFlash] = useFlash(4000);
  const list = [...(plans.data?.plans ?? [])].sort(
    (a, b) => Number(b.active) - Number(a.active) || a.position - b.position || a.price_cents - b.price_cents,
  );
  return (
    <>
      <PageHead
        title="Plans"
        sub="What customers can buy. Blank limits are unlimited."
        actions={
          <Btn variant="primary" icon={PlusIcon} onClick={() => setEditing("new")}>
            New plan
          </Btn>
        }
      />
      {flash && <p className="pn-notice-bar">{flash}</p>}
      {plans.error && !plans.data && <ErrorNotice>{plans.error}</ErrorNotice>}
      {!plans.data && !plans.error && <div className="pn-skeleton tall" />}
      {plans.data && list.length === 0 && <p className="pn-hint">No plans yet — the free plan appears on first use.</p>}
      <div className="pn-plan-grid">
        {list.map((p) => (
          <PlanCard key={p.id} plan={p} detail={limitsSummary(p.limits, p.currency)} onOpen={() => setEditing(p)} />
        ))}
      </div>
      {editing && (
        <PlanEditor
          plan={editing === "new" ? null : editing}
          currency={list[0]?.currency ?? "usd"}
          onClose={() => setEditing(null)}
          onDone={(message) => {
            setEditing(null);
            setFlash(message);
            plans.refresh();
          }}
        />
      )}
    </>
  );
}

function PlanEditor({
  plan,
  currency,
  onClose,
  onDone,
}: {
  plan: Plan | null;
  currency: string;
  onClose: () => void;
  onDone: (message: string) => void;
}) {
  const [draft, setDraft] = useState<PlanDraft>(() => planToDraft(plan, { currency }));
  const set = (patch: Partial<PlanDraft>) => setDraft((d) => ({ ...d, ...patch }));
  const [invalid, setInvalid] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const save = useAction(
    () => {
      const out = draftToInput(draft, "platform");
      if ("error" in out) throw new Error(out.error);
      return plan ? savePlatformPlan(plan.id, out.input) : addPlatformPlan(out.input);
    },
    { onDone: (p) => onDone(plan ? `Saved ${p.name}.` : `Added ${p.name}.`) },
  );
  const remove = useAction(() => deletePlatformPlan(plan!.id), {
    onDone: (r) =>
      onDone(
        r.outcome === "deleted"
          ? `Deleted ${plan!.name}.`
          : `${plan!.name} has subscribers, so it was retired instead: hidden and inactive, kept by those already on it.`,
      ),
  });
  const isFree = plan?.code === "free";

  return (
    <Drawer
      open
      onClose={onClose}
      title={plan ? `Edit ${plan.name}` : "New plan"}
      sub={plan ? <code className="pn-mono">{plan.id}</code> : "A plan the platform sells directly, and resellers resell."}
    >
      <form
        onSubmit={(e) => {
          e.preventDefault();
          setInvalid(null);
          const out = draftToInput(draft, "platform");
          if ("error" in out) setInvalid(out.error);
          else void save.run();
        }}
      >
        <PlanBasicsFields draft={draft} set={set} lockCode={isFree} />
        <FormSection title="Limits" sub="Blank is unlimited. The AI allowance is spend on the platform's keys each month." />
        <FormGrid>
          <FormRow label="Max agents">
            <TextInput value={draft.maxAgents} onChange={(maxAgents) => set({ maxAgents })} inputMode="numeric" placeholder="Unlimited" />
          </FormRow>
          <FormRow label="Max members">
            <TextInput value={draft.maxMembers} onChange={(maxMembers) => set({ maxMembers })} inputMode="numeric" placeholder="Unlimited" />
          </FormRow>
          <FormRow label="Monthly AI allowance">
            <MoneyInput
              value={draft.aiAllowance}
              onChange={(aiAllowance) => set({ aiAllowance })}
              currency={draft.currency}
              placeholder="Unlimited"
            />
          </FormRow>
          <div className="pn-field pn-toggles">
            <Toggle
              checked={draft.byok}
              onChange={(byok) => set({ byok })}
              label="Own AI keys"
              hint="Customers may add their own provider keys; that spend doesn't count against the allowance."
            />
          </div>
        </FormGrid>
        <FormSection title="App stores" sub="Product ids for in-app purchase through RevenueCat. Leave blank if the plan isn't sold in the apps." />
        <FormGrid>
          <FormRow label="App Store product id">
            <TextInput mono value={draft.apple} onChange={(apple) => set({ apple })} placeholder="com.example.pro.monthly" />
          </FormRow>
          <FormRow label="Google Play product id">
            <TextInput mono value={draft.google} onChange={(google) => set({ google })} placeholder="pro_monthly" />
          </FormRow>
        </FormGrid>
        {(invalid || save.error) && <ErrorNotice>{invalid || save.error}</ErrorNotice>}
        <FormActions>
          {plan && !isFree && (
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
        A plan nobody has ever been on is deleted. One with subscribers is retired instead — hidden and
        inactive — and they keep it until they change plans.
      </ConfirmDialog>
    </Drawer>
  );
}
