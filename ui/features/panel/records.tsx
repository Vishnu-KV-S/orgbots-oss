"use client";

import { useMemo, useState, type ReactNode } from "react";
import type { ModelUsage, OrgDetail, OrgSummary, Payment, Plan, RevenueLine, Usage } from "@/lib/api/platform";
import { cx } from "@/lib/cx";
import { ErrorNotice } from "@/components/ui";
import { Btn, Tag, statusTone } from "./controls";
import { Cell, DataTable, type Column } from "./DataTable";
import { FormRow, Select, TextInput } from "./form";
import { fmtCompact, fmtDate, fmtNumber, money } from "./format";

/**
 * The records both panels show in the same shape: signups over time, revenue by
 * currency, AI usage by model, one organization's detail, and the hand-assign-a-plan
 * form. The platform sees every organization and a reseller only its own, but an
 * organization looks the same from either side.
 *
 * AI spend comes back as bare cents with no currency. Model prices are set in US
 * dollars, so spend is shown in USD everywhere.
 */
export const AI_CURRENCY = "usd";

/** Thirty days of sign-ups as bars. Plain SVG: one series, no axes worth a library. */
export function SignupsChart({ days }: { days: { day: string; count: number }[] }) {
  const [hover, setHover] = useState<number | null>(null);
  const max = Math.max(1, ...days.map((d) => d.count));
  const total = days.reduce((n, d) => n + d.count, 0);
  const W = 600;
  const H = 140;
  const gap = 3;
  const bar = days.length ? (W - gap * (days.length - 1)) / days.length : 0;
  const shown = hover !== null ? days[hover] : null;
  return (
    <div className="pn-chart">
      <div className="pn-chart-legend">
        <span className="pn-chart-figure">{fmtNumber(shown ? shown.count : total)}</span>
        <span>{shown ? fmtDate(shown.day) : `sign-ups in the last ${days.length} days`}</span>
      </div>
      {days.length === 0 ? (
        <p className="pn-hint">No sign-ups yet.</p>
      ) : (
        <svg
          viewBox={`0 0 ${W} ${H}`}
          preserveAspectRatio="none"
          role="img"
          aria-label={`${total} sign-ups over ${days.length} days; most in one day ${max}`}
          onMouseLeave={() => setHover(null)}
        >
          {days.map((d, i) => {
            const h = d.count ? Math.max(3, (d.count / max) * (H - 4)) : 1.5;
            return (
              <g key={d.day} onMouseEnter={() => setHover(i)}>
                {/* The full-height hit area, so a zero day can still be pointed at. */}
                <rect x={i * (bar + gap)} y={0} width={bar} height={H} fill="transparent" />
                <rect
                  className={cx("pn-bar", hover === i && "on", !d.count && "zero")}
                  x={i * (bar + gap)}
                  y={H - h}
                  width={bar}
                  height={h}
                  rx={Math.min(3, bar / 2)}
                >
                  <title>{`${fmtDate(d.day)}: ${d.count}`}</title>
                </rect>
              </g>
            );
          })}
        </svg>
      )}
      {days.length > 0 && (
        <div className="pn-chart-axis">
          <span>{fmtDate(days[0].day)}</span>
          <span>{fmtDate(days[days.length - 1].day)}</span>
        </div>
      )}
    </div>
  );
}

/**
 * Revenue per currency: money in different currencies is never added together. A row
 * of figures rather than a five-column table, so it fits half a page and a phone.
 */
export function RevenueTable({ lines, commissionLabel = "Commission" }: { lines: RevenueLine[]; commissionLabel?: string }) {
  if (!lines.length) return <div className="pn-revenue-empty">No payments yet.</div>;
  return (
    <div className="pn-revenue">
      {lines.map((r) => (
        <div key={r.currency} className="pn-revenue-row">
          <Tag tone="faint">{r.currency.toUpperCase()}</Tag>
          <Fig label="This month" value={money(r.month, r.currency)} />
          <Fig label="All time" value={money(r.total, r.currency)} />
          <Fig minor label={commissionLabel} value={money(r.month_commission, r.currency)} />
          <Fig minor label={commissionLabel} value={money(r.total_commission, r.currency)} />
        </div>
      ))}
    </div>
  );
}

function Fig({ label, value, minor }: { label: string; value: string; minor?: boolean }) {
  return (
    <div className={cx("pn-fig", minor && "minor")}>
      <span>{label}</span>
      <strong>{value}</strong>
    </div>
  );
}

export function ModelUsageTable({ rows }: { rows: ModelUsage[] }) {
  const sorted = useMemo(() => [...rows].sort((a, b) => b.cost_cents - a.cost_cents), [rows]);
  const columns: Column<ModelUsage>[] = [
    { key: "model", label: "Model", render: (r) => <Cell main={r.model} sub={r.provider} /> },
    { key: "calls", label: "Calls", align: "right", render: (r) => fmtNumber(r.calls) },
    { key: "in", label: "Input", align: "right", wide: true, render: (r) => fmtCompact(r.input_tokens) },
    { key: "out", label: "Output", align: "right", wide: true, render: (r) => fmtCompact(r.output_tokens) },
    { key: "cost", label: "Spend", align: "right", render: (r) => money(r.cost_cents, AI_CURRENCY) },
  ];
  return (
    <DataTable
      rows={sorted}
      columns={columns}
      rowKey={(r) => `${r.provider}/${r.model}`}
      empty="No AI usage this month."
    />
  );
}

/** One figure against its plan limit, as a bar. `null` limit is unlimited. */
function Meter({ label, used, limit, format }: { label: string; used: number; limit: number | null; format: (n: number) => string }) {
  const pct = limit ? Math.min(100, (used / limit) * 100) : limit === 0 ? 100 : 0;
  const over = limit !== null && used >= limit && limit >= 0 && !(limit === 0 && used === 0);
  return (
    <div className={cx("pn-meter", over && "over")}>
      <div className="pn-meter-top">
        <span>{label}</span>
        <span className="pn-meter-fig">
          {format(used)}
          <small> / {limit === null ? "unlimited" : format(limit)}</small>
        </span>
      </div>
      <div className="pn-meter-track">
        <div className="pn-meter-fill" style={{ width: limit === null ? "0%" : `${pct}%` }} />
      </div>
    </div>
  );
}

export function UsageMeters({ usage }: { usage: Usage }) {
  const ai = (n: number) => money(n, AI_CURRENCY);
  return (
    <div className="pn-meters">
      <Meter label="Agents" used={usage.agents} limit={usage.limits.max_agents} format={fmtNumber} />
      <Meter label="Members" used={usage.members} limit={usage.limits.max_members} format={fmtNumber} />
      <Meter label="AI on platform keys" used={usage.ai_cents} limit={usage.limits.monthly_ai_cents} format={ai} />
      <div className="pn-meter-facts">
        <span>
          All keys this month: <strong>{ai(usage.ai_cents_all_keys)}</strong>
        </span>
        <span>
          Own keys: <strong>{usage.limits.byok ? (usage.own_keys.length ? usage.own_keys.join(", ") : "none added") : "not allowed by plan"}</strong>
        </span>
        <span>Since {fmtDate(usage.month_start)}</span>
      </div>
    </div>
  );
}

export function PaymentsTable({
  rows,
  orgName,
  resellerName,
  showReseller,
  error,
  empty = "No payments yet.",
}: {
  rows: Payment[] | null | undefined;
  orgName?: (id: string) => string;
  resellerName?: (id: string | null) => string;
  showReseller?: boolean;
  error?: string | null;
  empty?: string;
}) {
  const columns: Column<Payment>[] = [
    { key: "date", label: "Date", render: (p) => fmtDate(p.occurred_at) },
    ...(orgName
      ? [{ key: "org", label: "Organization", render: (p: Payment) => <Cell main={p.organization || orgName(p.organization_id)} sub={p.description || undefined} /> }]
      : [{ key: "desc", label: "Description", render: (p: Payment) => p.description || "—" }]),
    { key: "provider", label: "Provider", wide: true, render: (p) => <span className="pn-cap">{p.provider}</span> },
    { key: "status", label: "Status", wide: true, render: (p) => <Tag tone={statusTone(p.status)}>{p.status}</Tag> },
    { key: "amount", label: "Amount", align: "right", render: (p) => money(p.amount_cents, p.currency) },
    {
      key: "commission",
      label: "Commission",
      align: "right",
      render: (p) => (p.commission_cents ? money(p.commission_cents, p.currency) : <span className="pn-faint">—</span>),
    },
    ...(showReseller && resellerName
      ? [{ key: "reseller", label: "Reseller", wide: true, render: (p: Payment) => p.reseller || resellerName(p.reseller_id) }]
      : []),
  ];
  return <DataTable rows={rows} columns={columns} rowKey={(p) => p.id} error={error} loading={!rows} empty={empty} />;
}

/** The columns of an organization list — the platform's and a reseller's customers. */
export function orgColumns(): Column<OrgSummary>[] {
  return [
    { key: "name", label: "Organization", render: (o) => <Cell main={o.name} sub={o.owner_email || "no owner"} /> },
    {
      key: "plan",
      label: "Plan",
      render: (o) => (
        <Cell
          main={o.plan || "Free"}
          sub={o.subscription_status && o.subscription_status !== "active" ? o.subscription_status.replace("_", " ") : undefined}
        />
      ),
    },
    { key: "status", label: "Status", render: (o) => <Tag tone={statusTone(o.status)}>{o.status}</Tag> },
    { key: "members", label: "Members", align: "right", wide: true, render: (o) => fmtNumber(o.members) },
    { key: "agents", label: "Agents", align: "right", wide: true, render: (o) => fmtNumber(o.agents) },
    { key: "ai", label: "AI this month", align: "right", render: (o) => money(o.month_ai_cents, AI_CURRENCY) },
    { key: "created", label: "Created", wide: true, render: (o) => fmtDate(o.created_at) },
  ];
}

/** Everything about one organization, minus the actions (each panel has its own). */
export function OrgDetailBody({ org, children }: { org: OrgDetail; children?: ReactNode }) {
  return (
    <div className="pn-detail">
      {org.status === "suspended" && (
        <div className="pn-banner bad">
          Suspended{org.suspended_reason ? ` — ${org.suspended_reason}` : ""}. Its members can&apos;t use the
          app until it&apos;s restored; billing stays open so they can pay.
        </div>
      )}
      {children}
      <DetailBlock title="Usage this month">
        <UsageMeters usage={org.usage} />
      </DetailBlock>
      <DetailBlock title={`Members (${org.members.length})`}>
        <DataTable
          rows={org.members}
          rowKey={(m) => m.id}
          columns={[
            { key: "who", label: "Person", render: (m) => <Cell main={m.name || m.email} sub={m.name ? m.email : undefined} /> },
            { key: "role", label: "Role", render: (m) => <span className="pn-cap">{m.role}</span> },
            { key: "status", label: "Status", wide: true, render: (m) => <Tag tone={statusTone(m.status)}>{m.status}</Tag> },
            { key: "since", label: "Joined", wide: true, render: (m) => fmtDate(m.created_at) },
          ]}
          empty="No members."
        />
      </DetailBlock>
      <DetailBlock title="Subscriptions">
        <DataTable
          rows={org.subscriptions}
          rowKey={(s) => s.id}
          columns={[
            { key: "plan", label: "Plan", render: (s) => <Cell main={s.plan ?? "Removed plan"} sub={s.interval === "year" ? "Yearly" : "Monthly"} /> },
            {
              key: "status",
              label: "Status",
              render: (s) => (
                <span className="pn-inline">
                  <Tag tone={statusTone(s.status)}>{s.status.replace("_", " ")}</Tag>
                  {s.cancel_at_period_end && <Tag tone="warn">ends</Tag>}
                </span>
              ),
            },
            { key: "via", label: "Via", wide: true, render: (s) => <span className="pn-cap">{s.provider}</span> },
            { key: "end", label: "Renews / ends", render: (s) => fmtDate(s.current_period_end) },
          ]}
          empty="Never subscribed — on the free plan."
        />
      </DetailBlock>
      <DetailBlock title="Payments">
        <PaymentsTable rows={org.payments} />
      </DetailBlock>
      <DetailBlock title="AI usage by model">
        <ModelUsageTable rows={org.usage_by_model} />
      </DetailBlock>
      <p className="pn-hint">
        Signed up via {org.signup_source || "the app"} · <span className="pn-mono">{org.id}</span>
      </p>
    </div>
  );
}

export function DetailBlock({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className="pn-detail-block">
      <h3>{title}</h3>
      {children}
    </section>
  );
}

/**
 * Put an organization on a plan by hand, for a number of months or until changed. A
 * hand-assigned plan is billed nowhere — it is a gift, a deal made elsewhere, or a fix.
 */
export function AssignPlanForm({
  plans,
  current,
  onAssign,
  pending,
  error,
}: {
  plans: { group?: string; plan: Plan }[];
  current?: string;
  onAssign: (planId: string, months: number | null) => void;
  pending?: boolean;
  error?: string | null;
}) {
  const [planId, setPlanId] = useState("");
  const [months, setMonths] = useState("");
  const chosen = planId || plans[0]?.plan.id || "";
  const m = months.trim() ? Number(months) : null;
  const bad = m !== null && (!Number.isInteger(m) || m < 1 || m > 120);
  return (
    <div className="pn-assign">
      <div className="pn-assign-row">
        <FormRow label="Plan">
          <Select
            value={chosen}
            onChange={setPlanId}
            options={plans.map(({ group, plan }) => ({
              value: plan.id,
              label: `${group ? `${group}: ` : ""}${plan.name}${plan.price_cents ? ` · ${money(plan.price_cents, plan.currency)}/mo` : " · free"}${plan.name === current ? " (current)" : ""}`,
            }))}
          />
        </FormRow>
        <FormRow label="Months" hint="Blank: until changed">
          <TextInput value={months} onChange={setMonths} inputMode="numeric" placeholder="—" />
        </FormRow>
        <Btn variant="primary" pending={pending} disabled={!chosen || bad} onClick={() => onAssign(chosen, m)}>
          Assign
        </Btn>
      </div>
      {bad && <p className="pn-hint bad">Months is a whole number from 1 to 120.</p>}
      {error && <ErrorNotice>{error}</ErrorNotice>}
    </div>
  );
}
