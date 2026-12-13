"use client";

import { useCallback, useState } from "react";
import {
  assignOrganizationPlan,
  linkOrganizationReseller,
  platformOrganization,
  platformOrganizations,
  platformPlans,
  platformResellers,
  restoreOrganization,
  suspendOrganization,
  type OrgDetail,
  type OrgSummary,
} from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { ArrowPathIcon, NoSymbolIcon } from "@/components/icons";
import {
  AssignPlanForm,
  Btn,
  Cell,
  ConfirmDialog,
  DataTable,
  DetailBlock,
  Drawer,
  FormRow,
  OrgDetailBody,
  PageHead,
  Panel,
  SearchBox,
  Select,
  Tag,
  orgColumns,
  statusTone,
  useDebounced,
} from "@/features/panel";

/** The server returns organizations 200 at a time. */
const PAGE = 200;

export function OrganizationsSection({ saas }: { saas: boolean }) {
  const [search, setSearch] = useState("");
  const [offset, setOffset] = useState(0);
  const [openId, setOpenId] = useState<string | null>(null);
  const query = useDebounced(search.trim());
  const list = useResource(
    useCallback(() => platformOrganizations(query, offset), [query, offset]),
  );
  const rows = list.data?.organizations;
  return (
    <>
      <PageHead title="Organizations" sub="Every workspace on this runtime." />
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
          empty={query ? `No organization matches “${query}”.` : "No organizations yet."}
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
        <OrgDrawer id={openId} saas={saas} onClose={() => setOpenId(null)} onChanged={list.refresh} />
      )}
    </>
  );
}

function OrgDrawer({
  id,
  saas,
  onClose,
  onChanged,
}: {
  id: string;
  saas: boolean;
  onClose: () => void;
  onChanged: () => void;
}) {
  const detail = useResource(useCallback(() => platformOrganization(id), [id]));
  const [org, setOrg] = useState<OrgDetail | null>(null);
  // An action that returns the new detail shows it at once; otherwise the fetch's.
  const shown = org && org.id === id ? org : detail.data;
  const changed = () => {
    setOrg(null);
    detail.refresh();
    onChanged();
  };
  const [confirm, setConfirm] = useState<"suspend" | "restore" | null>(null);
  const suspend = useAction((reason: string) => suspendOrganization(id, reason), {
    onDone: () => {
      setConfirm(null);
      changed();
    },
  });
  const restore = useAction(() => restoreOrganization(id), {
    onDone: () => {
      setConfirm(null);
      changed();
    },
  });

  const title = shown?.name ?? "Organization";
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
        saas &&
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
          {saas && <OrgAdminActions org={shown} onAssigned={(o) => (setOrg(o), onChanged())} onLinked={changed} />}
        </OrgDetailBody>
      )}
      <ConfirmDialog
        open={confirm === "suspend"}
        title={`Suspend ${title}?`}
        reason="Reason (shown to its members)"
        confirmLabel="Suspend"
        danger
        pending={suspend.pending}
        error={suspend.error}
        onConfirm={(reason) => void suspend.run(reason)}
        onClose={() => (setConfirm(null), suspend.reset())}
      >
        Its members lose access to the app until you restore it. Billing stays open so they can pay
        what&apos;s owed.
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
        Its members get their access back at once.
      </ConfirmDialog>
    </Drawer>
  );
}

/** Assign a plan by hand and move the organization to (or off) a reseller. */
function OrgAdminActions({
  org,
  onAssigned,
  onLinked,
}: {
  org: OrgDetail;
  onAssigned: (o: OrgDetail) => void;
  onLinked: () => void;
}) {
  const plans = useResource(platformPlans);
  const resellers = useResource(platformResellers);
  const assign = useAction(
    (planId: string, months: number | null) => assignOrganizationPlan(org.id, planId, months),
    { onDone: onAssigned },
  );
  const [reseller, setReseller] = useState<string | null>(null);
  const chosen = reseller ?? org.reseller_id ?? "";
  const link = useAction(() => linkOrganizationReseller(org.id, chosen || null), {
    onDone: () => {
      setReseller(null);
      onLinked();
    },
  });
  const current = org.subscriptions.find((s) => ["active", "trialing", "past_due"].includes(s.status))?.plan ?? undefined;
  return (
    <>
      <DetailBlock title="Assign a plan">
        {plans.error && <ErrorNotice>{plans.error}</ErrorNotice>}
        {plans.data && (
          <AssignPlanForm
            plans={plans.data.plans.filter((p) => p.active).map((plan) => ({ plan }))}
            current={current}
            pending={assign.pending}
            error={assign.error}
            onAssign={(planId, months) => void assign.run(planId, months)}
          />
        )}
        {assign.result && !assign.pending && <p className="pn-hint ok">Plan assigned.</p>}
      </DetailBlock>
      <DetailBlock title="Reseller">
        <div className="pn-assign-row">
          <FormRow label="Sold by" hint="Its payments from now on credit this reseller's commission.">
            <Select
              value={chosen}
              onChange={setReseller}
              options={[
                { value: "", label: "No reseller — sold directly" },
                ...(resellers.data?.resellers ?? []).map((r) => ({ value: r.id, label: r.name })),
              ]}
            />
          </FormRow>
          <Btn pending={link.pending} disabled={chosen === (org.reseller_id ?? "")} onClick={() => void link.run()}>
            {chosen ? "Link" : "Unlink"}
          </Btn>
        </div>
        {(link.error || resellers.error) && <ErrorNotice>{link.error || resellers.error}</ErrorNotice>}
      </DetailBlock>
    </>
  );
}
