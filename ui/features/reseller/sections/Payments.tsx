"use client";

import { useCallback, useMemo } from "react";
import { resellerCustomers, resellerPayments } from "@/lib/api/platform";
import { useResource } from "@/lib/hooks/useResource";
import { ArrowPathIcon } from "@/components/icons";
import { Btn, PageHead, Panel, PaymentsTable, shortId } from "@/features/panel";
import type { ResellerCtx } from "../ResellerScreen";

/**
 * What their customers paid and the reseller's share of each. A payment names its
 * organization by id, so names come from the first page of customers.
 */
export function PaymentsSection({ ctx }: { ctx: ResellerCtx }) {
  const payments = useResource(useCallback(() => resellerPayments(ctx.id), [ctx.id]));
  const customers = useResource(useCallback(() => resellerCustomers(ctx.id), [ctx.id]));
  const names = useMemo(
    () => new Map((customers.data?.customers ?? []).map((o) => [o.id, o.name])),
    [customers.data],
  );
  return (
    <>
      <PageHead title="Payments" sub="Your customers' payments. Commission is your share, fixed when each was paid." />
      <Panel
        flush
        title={payments.data ? `${payments.data.payments.length} payments` : "Payments"}
        actions={<Btn variant="ghost" icon={ArrowPathIcon} title="Refresh" onClick={payments.refresh} />}
      >
        <PaymentsTable
          rows={payments.data?.payments}
          error={payments.error}
          orgName={(id) => names.get(id) ?? shortId(id)}
          empty="No payments yet."
        />
      </Panel>
    </>
  );
}
