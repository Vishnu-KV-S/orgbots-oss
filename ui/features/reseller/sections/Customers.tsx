"use client";

import { useCallback, useState } from "react";
import {
  assignCustomerPlan,
  resellerCustomer,
  resellerCustomers,
  resellerPlans,
  restoreCustomer,
  suspendCustomer,
  type OrgDetail,
} from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { ArrowPathIcon, NoSymbolIcon } from "@/components/icons";
import {
  AssignPlanForm,
  Btn,
  ConfirmDialog,
  DataTable,
  DetailBlock,
  Drawer,
  OrgDetailBody,
  PageHead,
  Panel,
  SearchBox,
  Tag,
  orgColumns,
  statusTone,
  useDebounced,
} from "@/features/panel";
import type { ResellerCtx } from "../ResellerScreen";

const PAGE = 200;

/** The organizations that signed up through this reseller, or were moved to it. */
export function CustomersSection({ ctx }: { ctx: ResellerCtx }) {
  const [search, setSearch] = useState("");
  const [offset, setOffset] = useState(0);
  const [openId, setOpenId] = useState<string | null>(null);
  const query = useDebounced(search.trim());
  const list = useResource(useCallback(() => resellerCustomers(ctx.id, query, offset), [ctx.id, query, offset]));
  const rows = list.data?.customers;
  return (
    <>
      <PageHead title="Customers" sub="Everyone who signed up through your link or domain." />
      <Panel
        flush
        title={
          <SearchBox
            value={search}
            onChange={(v) => {
              setSearch(v);
              setOffset(0);
            }}
            placeholder="Search by name or owner email"
          />
        }
        actions={<Btn variant="ghost" icon={ArrowPathIcon} title="Refresh" onClick={list.refresh} />}
      >
        <DataTable
          rows={rows}
          columns={orgColumns()}
          rowKey={(o) => o.id}
          onOpen={(o) => setOpenId(o.id)}
          selected={openId}
          error={list.error}
          loading={list.loading}
          empty={query ? `No customer matches “${query}”.` : "No customers yet — share your sign-up link from the Overview."}
        />
        {(offset > 0 || (rows && rows.length === PAGE)) && (
          <div className="pn-pager">
            <Btn small disabled={offset === 0} onClick={() => setOffset(Math.max(0, offset - PAGE))}>
              Previous
            </Btn>
            <span>
              {offset + 1}–{offset + (rows?.length ?? 0)}
            </span>
            <Btn small disabled={!rows || rows.length < PAGE} onClick={() => setOffset(offset + PAGE)}>
              Next
            </Btn>
          </div>
        )}
      </Panel>
      {openId && (
        <CustomerDrawer
          ctx={ctx}
          org={openId}
          onClose={() => setOpenId(null)}
          onChanged={() => {
            list.refresh();
            ctx.refreshHome();
          }}
        />
      )}
    </>
  );
}

function CustomerDrawer({
  ctx,
  org: orgId,
  onClose,
  onChanged,
}: {
  ctx: ResellerCtx;
  org: string;
  onClose: () => void;
  onChanged: () => void;
}) {
  const detail = useResource(useCallback(() => resellerCustomer(ctx.id, orgId), [ctx.id, orgId]));
  const plans = useResource(useCallback(() => resellerPlans(ctx.id), [ctx.id]));
  const [assigned, setAssigned] = useState<OrgDetail | null>(null);
  const shown = assigned ?? detail.data;
  const [confirm, setConfirm] = useState<"suspend" | "restore" | null>(null);
  const changed = () => {
    setConfirm(null);
    setAssigned(null);
    detail.refresh();
    onChanged();
  };
  const suspend = useAction((reason: string) => suspendCustomer(ctx.id, orgId, reason), { onDone: changed });
  const restore = useAction(() => restoreCustomer(ctx.id, orgId), { onDone: changed });
  const assign = useAction(
    (planId: string, months: number | null) => assignCustomerPlan(ctx.id, orgId, planId, months),
    {
      onDone: (o) => {
        setAssigned(o);
        onChanged();
      },
    },
  );
  const title = shown?.name ?? "Customer";
  const current = shown?.subscriptions.find((s) => ["active", "trialing", "past_due"].includes(s.status))?.plan ?? undefined;
  // Theirs first; the platform's plans can be given by hand too.
  const choices = plans.data
    ? [
        ...plans.data.plans.filter((p) => p.active).map((plan) => ({ group: "Yours", plan })),
        ...plans.data.base_plans.map((plan) => ({ group: "Platform", plan })),
      ]
    : [];

  return (
    <Drawer
      open
      onClose={onClose}
      title={title}
      sub={
        shown && (
          <span className="pn-inline">
            <Tag tone={statusTone(shown.status)}>{shown.status}</Tag>
            <span>{shown.members.length} members</span>
            <span>{shown.usage.agents} agents</span>
          </span>
        )
      }
      actions={
        shown &&
        (shown.status === "suspended" ? (
          <Btn icon={ArrowPathIcon} onClick={() => setConfirm("restore")}>
            Restore
          </Btn>
        ) : (
          <Btn variant="danger" icon={NoSymbolIcon} onClick={() => setConfirm("suspend")}>
            Suspend
          </Btn>
        ))
      }
    >
      {detail.error && !shown && <ErrorNotice>{detail.error}</ErrorNotice>}
      {!shown && !detail.error && <div className="pn-skeleton tall" />}
      {shown && (
        <OrgDetailBody org={shown}>
          <DetailBlock title="Assign a plan">
            <p className="pn-hint">
              Puts them on a plan without a charge — for a deal you&apos;ve made outside the app. Blank months
              lasts until it&apos;s changed.
            </p>
            {plans.error && <ErrorNotice>{plans.error}</ErrorNotice>}
            {choices.length > 0 && (
              <AssignPlanForm
                plans={choices}
                current={current}
                pending={assign.pending}
                error={assign.error}
                onAssign={(planId, months) => void assign.run(planId, months)}
              />
            )}
            {assign.result && !assign.pending && <p className="pn-hint ok">Plan assigned.</p>}
          </DetailBlock>
        </OrgDetailBody>
      )}
      <ConfirmDialog
        open={confirm === "suspend"}
        title={`Suspend ${title}?`}
        reason="Reason (shown to their members)"
        confirmLabel="Suspend"
        danger
        pending={suspend.pending}
        error={suspend.error}
        onConfirm={(reason) => void suspend.run(reason)}
        onClose={() => (setConfirm(null), suspend.reset())}
      >
        Their members lose access to the app until you restore it. Billing stays open so they can pay.
      </ConfirmDialog>
      <ConfirmDialog
        open={confirm === "restore"}
        title={`Restore ${title}?`}
        confirmLabel="Restore"
        pending={restore.pending}
        error={restore.error}
        onConfirm={() => void restore.run()}
        onClose={() => (setConfirm(null), restore.reset())}
      >
        Their members get access back at once.
      </ConfirmDialog>
    </Drawer>
  );
}
