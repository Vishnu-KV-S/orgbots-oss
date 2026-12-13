"use client";

import { useCallback, useState } from "react";
import { platformAudit, type AuditEvent } from "@/lib/api/platform";
import { useResource } from "@/lib/hooks/useResource";
import { ArrowPathIcon } from "@/components/icons";
import { Btn, DataTable, PageHead, Panel, Segmented, fmtDateTime, useDebounced, type Column } from "@/features/panel";

/**
 * The platform's audit trail: who changed a plan, a reseller, a key or an admin, and
 * when. The filter is an action prefix (`plan.` matches `plan.added` and
 * `plan.retired`), which is what the server matches on.
 */

const PREFIXES = [
  { value: "", label: "All" },
  { value: "platform.", label: "Keys & admins" },
  { value: "plan.", label: "Plans" },
  { value: "reseller.", label: "Resellers" },
  { value: "billing.", label: "Billing" },
  { value: "account.", label: "Accounts" },
];

const COLUMNS: Column<AuditEvent>[] = [
  { key: "when", label: "When", width: "150px", render: (e) => <span className="pn-nowrap">{fmtDateTime(e.occurred_at)}</span> },
  { key: "action", label: "Action", render: (e) => <code className="pn-mono">{e.action}</code> },
  { key: "target", label: "Target", render: (e) => e.target || <span className="pn-faint">—</span> },
  { key: "actor", label: "By", wide: true, render: (e) => e.actor || <span className="pn-faint">system</span> },
  {
    key: "detail",
    label: "Detail",
    wide: true,
    render: (e) => {
      const entries = Object.entries(e.detail ?? {}).filter(([, v]) => v !== "" && v !== null);
      if (!entries.length) return <span className="pn-faint">—</span>;
      return (
        <span className="pn-kv">
          {entries.map(([k, v]) => (
            <span key={k}>
              {k}: <code className="pn-mono">{typeof v === "string" ? v : JSON.stringify(v)}</code>
            </span>
          ))}
        </span>
      );
    },
  },
];

export function AuditSection() {
  const [prefix, setPrefix] = useState("");
  const [custom, setCustom] = useState("");
  const action = useDebounced(custom.trim() || prefix);
  const events = useResource(useCallback(() => platformAudit(action), [action]));
  return (
    <>
      <PageHead title="Audit" sub="Every change made from this panel and by the billing system." />
      <Panel
        flush
        title={
          <div className="pn-filter">
            <Segmented
              label="Filter by action"
              options={PREFIXES}
              value={custom.trim() ? "__custom" : prefix}
              onChange={(v) => {
                setCustom("");
                setPrefix(v);
              }}
            />
            <input
              className="pn-input mono pn-filter-input"
              value={custom}
              placeholder="or an action prefix…"
              aria-label="Action prefix"
              onChange={(e) => setCustom(e.target.value)}
            />
          </div>
        }
        actions={<Btn variant="ghost" icon={ArrowPathIcon} title="Refresh" onClick={events.refresh} />}
      >
        <DataTable
          rows={events.data?.events}
          columns={COLUMNS}
          rowKey={(e) => String(e.id)}
          error={events.error}
          loading={events.loading}
          empty={action ? `Nothing matching “${action}”.` : "Nothing recorded yet."}
        />
      </Panel>
    </>
  );
}
