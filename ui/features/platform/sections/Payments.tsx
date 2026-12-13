"use client";

import { useMemo } from "react";
import { platformOrganizations, platformPayments, platformResellers } from "@/lib/api/platform";
import { useResource } from "@/lib/hooks/useResource";
import { ArrowPathIcon } from "@/components/icons";
import { Btn, PageHead, Panel, PaymentsTable, shortId } from "@/features/panel";

/** Wrapped: `useResource` passes an AbortSignal, which would land in `search`. */
const firstOrganizations = () => platformOrganizations();

/**
 * Every payment on the platform, newest first. A payment names its organization and
 * reseller by id only, so the names come from the organization and reseller lists —
 * the first page of organizations, which covers all but the largest platforms; any
 * other shows its short id.
 */
export function PaymentsSection() {
  const payments = useResource(platformPayments);
  const orgs = useResource(firstOrganizations);
  const resellers = useResource(platformResellers);
  const orgNames = useMemo(
    () => new Map((orgs.data?.organizations ?? []).map((o) => [o.id, o.name])),
    [orgs.data],
  );
  const resellerNames = useMemo(
    () => new Map((resellers.data?.resellers ?? []).map((r) => [r.id, r.name])),
    [resellers.data],
  );
  return (
    <>
      <PageHead title="Payments" sub="Every charge, refund and renewal across the platform." />
      <Panel
        flush
        title={payments.data ? `${payments.data.payments.length} payments` : "Payments"}
        actions={<Btn variant="ghost" icon={ArrowPathIcon} title="Refresh" onClick={payments.refresh} />}
      >
        <PaymentsTable
          rows={payments.data?.payments}
          error={payments.error}
          orgName={(id) => orgNames.get(id) ?? shortId(id)}
          resellerName={(id) => (id ? resellerNames.get(id) ?? shortId(id) : "Direct")}
          showReseller
        />
      </Panel>
    </>
  );
}
