"use client";

import { CheckIcon } from "@/components/icons";
import { useEffect, useMemo, useState } from "react";
import { ErrorNotice } from "@/components/ui";
import {
  type Billing,
  type Plan,
  type Subscription,
  cancelPlan,
  getBilling,
  money,
  openBillingPortal,
  startCheckout,
} from "@/lib/api/platform";
import { cx } from "@/lib/cx";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { sentence } from "./PlanError";

type Interval = "month" | "year";
type Provider = "stripe" | "razorpay";

/** How long to keep re-reading after a checkout came back paid: the plan goes live
 * when the provider's webhook lands, usually seconds later. */
const CONFIRM_MS = 60_000;
const CONFIRM_POLL_MS = 4000;

const STATUS: Record<Subscription["status"], string> = {
  pending: "Awaiting payment",
  trialing: "Trial",
  active: "Active",
  past_due: "Payment overdue",
  canceled: "Cancelled",
  expired: "Expired",
};

const PROVIDER_LABEL: Record<Provider, string> = {
  stripe: "Card · Stripe",
  razorpay: "UPI · Cards · Razorpay",
};

export const date = (iso: string | null | undefined) =>
  iso
    ? new Date(iso).toLocaleDateString(undefined, {
        day: "numeric",
        month: "short",
        year: "numeric",
      })
    : "";

/**
 * The organization's plan: what it is on and what it has used, the plans it may move to,
 * and what it has paid. Owners and admins change it; everyone else reads it.
 *
 * A paid plan is bought on the payment provider's own page (Stripe or Razorpay), which
 * sends the browser back to `/?settings=billing&billing=done|cancelled`; `returned` is
 * that, and a `done` keeps re-reading for a minute while the provider confirms.
 */
export function BillingPanel({ returned = null }: { returned?: "done" | "cancelled" | null }) {
  const [confirming, setConfirming] = useState(returned === "done");
  useEffect(() => {
    if (!confirming) return;
    const t = setTimeout(() => setConfirming(false), CONFIRM_MS);
    return () => clearTimeout(t);
  }, [confirming]);
  const billing = useResource(getBilling, {
    intervalMs: confirming ? CONFIRM_POLL_MS : 0,
  });
  const [notice, setNotice] = useState<string | null>(
    returned === "done"
      ? "Thanks — your payment went through. Your plan changes as soon as the payment provider confirms it."
      : returned === "cancelled"
        ? "Checkout was cancelled. Nothing was charged."
        : null,
  );

  const b = billing.data;
  if (!b) {
    return billing.error ? (
      <ErrorNotice>{billing.error}</ErrorNotice>
    ) : (
      <p className="screen-help">Loading your plan…</p>
    );
  }
  if (b.edition === "self_hosted") {
    return (
      <p className="screen-help" style={{ marginTop: 0 }}>
        This runtime is self-hosted: every feature is included and there is nothing to pay for.
      </p>
    );
  }

  return (
    <div className="billing">
      {b.status === "suspended" && (
        <div className="bill-banner bad" role="alert">
          <strong>Your workspace is suspended.</strong>{" "}
          {b.suspended_reason ? sentence(b.suspended_reason) : "Agents can't run until it's restored."}{" "}
          {b.sold_by
            ? `Contact ${b.sold_by} to restore it.`
            : "Choose a plan or update your payment details to restore it."}
        </div>
      )}
      {notice && (
        <div className="bill-banner" role="status">
          <span className="grow">{notice}</span>
          <button type="button" className="linklike" onClick={() => setNotice(null)}>
            Dismiss
          </button>
        </div>
      )}
      <CurrentPlan billing={b} onChanged={billing.refresh} onNotice={setNotice} />
      <UsageMeters billing={b} />
      <PlanPicker billing={b} onChanged={billing.refresh} onNotice={setNotice} />
      <PaymentHistory billing={b} />
      {b.sold_by && <p className="bill-foot">Sold by {b.sold_by}</p>}
    </div>
  );
}

// --- the current plan --------------------------------------------------------------------

function CurrentPlan({
  billing: b,
  onChanged,
  onNotice,
}: {
  billing: Billing;
  onChanged: () => void;
  onNotice: (text: string) => void;
}) {
  const plan = b.plan;
  const sub = b.subscription;
  const portal = useAction(openBillingPortal, {
    onDone: ({ url }) => window.location.assign(url),
  });
  const cancel = useAction(cancelPlan, {
    onDone: (next) => {
      onChanged();
      const end = next.subscription?.current_period_end;
      onNotice(
        end
          ? `Your plan is cancelled. It stays active until ${date(end)}.`
          : "Your plan is cancelled.",
      );
    },
  });
  const interval: Interval = sub?.interval ?? "month";
  const price = plan
    ? interval === "year" && plan.yearly_price_cents > 0
      ? plan.yearly_price_cents
      : plan.price_cents
    : 0;
  const paid = price > 0;
  const mayCancel =
    b.can_change &&
    sub !== null &&
    paid &&
    !sub.cancel_at_period_end &&
    (sub.status === "active" || sub.status === "trialing" || sub.status === "past_due");

  let line: string | null = null;
  if (sub?.cancel_at_period_end && sub.current_period_end) {
    line = `Cancelled — active until ${date(sub.current_period_end)}`;
  } else if (sub?.status === "trialing" && sub.current_period_end) {
    line = `Trial ends ${date(sub.current_period_end)}`;
  } else if (sub?.status === "past_due") {
    line = "The last payment failed. Update your card to keep your plan.";
  } else if (sub?.status === "pending") {
    line = "Waiting for the payment to be confirmed.";
  } else if (sub?.current_period_end && paid) {
    line = `Renews ${date(sub.current_period_end)}`;
  }

  return (
    <section className="dsec bill-current">
      <div className="bill-current-head">
        <div className="grow">
          <div className="bill-eyebrow">Current plan</div>
          <div className="bill-plan-name">{plan?.name ?? "No plan"}</div>
          {plan?.description && <p className="bill-desc">{plan.description}</p>}
        </div>
        <div className="bill-price">
          {plan ? (
            paid ? (
              <>
                <strong>{money(price, plan.currency)}</strong>
                <span>/{interval === "year" ? "year" : "month"}</span>
              </>
            ) : (
              <strong>Free</strong>
            )
          ) : null}
        </div>
      </div>
      <div className="bill-status-row">
        {sub && (
          <span
            className={cx(
              "bill-status",
              sub.status === "past_due" && "bad",
              (sub.status === "trialing" || sub.cancel_at_period_end) && "warn",
              sub.status === "active" && !sub.cancel_at_period_end && "ok",
            )}
          >
            {sub.cancel_at_period_end ? "Cancelling" : STATUS[sub.status]}
          </span>
        )}
        {line && <span className="bill-status-line">{line}</span>}
      </div>
      {b.can_change && (b.can_manage || mayCancel) && (
        <div className="control-row bill-actions">
          {b.can_manage && (
            <button
              type="button"
              className="pbtn"
              disabled={portal.pending}
              onClick={() => void portal.run()}
            >
              {portal.pending ? "Opening…" : "Manage card & invoices"}
            </button>
          )}
          {mayCancel && (
            <button
              type="button"
              className="pbtn danger"
              disabled={cancel.pending}
              onClick={() => {
                const until = sub?.current_period_end
                  ? ` It stays active until ${date(sub.current_period_end)}, then your workspace moves to the free plan.`
                  : "";
                if (window.confirm(`Cancel ${plan?.name ?? "your plan"}?${until}`)) void cancel.run();
              }}
            >
              {cancel.pending ? "Cancelling…" : "Cancel plan"}
            </button>
          )}
        </div>
      )}
      {!b.can_change && (
        <p className="screen-help">Only owners and admins can change the plan.</p>
      )}
      {(portal.error || cancel.error) && (
        <ErrorNotice>{sentence(portal.error || cancel.error || "")}</ErrorNotice>
      )}
    </section>
  );
}

// --- usage ---------------------------------------------------------------------------------

function UsageMeters({ billing: b }: { billing: Billing }) {
  const u = b.usage;
  const currency = b.plan?.currency ?? "usd";
  const own = u.ai_cents_all_keys - u.ai_cents;
  return (
    <section className="dsec">
      <h3>Usage</h3>
      <div className="bill-meters">
        <Meter label="Agents" used={u.agents} limit={u.limits.max_agents} />
        <Meter label="People" used={u.members} limit={u.limits.max_members} />
        <Meter
          label="AI this month"
          used={u.ai_cents}
          limit={u.limits.monthly_ai_cents}
          format={(c) => money(c, currency)}
          note={
            own > 0
              ? `+ ${money(own, currency)} on your own keys, not counted`
              : `Since ${date(u.month_start)}, on the platform's keys`
          }
        />
      </div>
    </section>
  );
}

function Meter({
  label,
  used,
  limit,
  format = (n) => n.toLocaleString(),
  note,
}: {
  label: string;
  used: number;
  limit: number | null;
  format?: (n: number) => string;
  note?: string;
}) {
  const share = limit === null ? 0 : limit === 0 ? 1 : Math.min(1, used / limit);
  const level = limit === null ? "" : share >= 1 ? "full" : share >= 0.8 ? "near" : "";
  return (
    <div className={cx("bill-meter", level)}>
      <div className="bill-meter-head">
        <span>{label}</span>
        <span className="bill-meter-num">
          {format(used)}
          <span className="muted"> / {limit === null ? "Unlimited" : format(limit)}</span>
        </span>
      </div>
      <div
        className="bill-bar"
        role="meter"
        aria-label={label}
        aria-valuemin={0}
        aria-valuemax={limit ?? undefined}
        aria-valuenow={used}
      >
        <span style={{ width: limit === null ? "0%" : `${Math.max(share * 100, used > 0 ? 2 : 0)}%` }} />
      </div>
      {note && <div className="bill-meter-note">{note}</div>}
    </div>
  );
}

// --- choosing a plan -------------------------------------------------------------------------

function limitLines(plan: Plan): string[] {
  const l = plan.limits;
  const out: string[] = [];
  const count = (n: number | null | undefined, one: string, many: string) =>
    n === null ? `Unlimited ${many}` : n === undefined ? null : `${n} ${n === 1 ? one : many}`;
  const agents = count(l.max_agents, "agent", "agents");
  const people = count(l.max_members, "person", "people");
  if (agents) out.push(agents);
  if (people) out.push(people);
  if (l.monthly_ai_cents === null) out.push("Unlimited AI usage");
  else if (l.monthly_ai_cents !== undefined && l.monthly_ai_cents > 0)
    out.push(`${money(l.monthly_ai_cents, plan.currency)} of AI a month included`);
  if (l.byok) out.push("Bring your own AI keys");
  return out;
}

function PlanPicker({
  billing: b,
  onChanged,
  onNotice,
}: {
  billing: Billing;
  onChanged: () => void;
  onNotice: (text: string) => void;
}) {
  const plans = useMemo(
    () => [...b.plans].filter((p) => p.active).sort((x, y) => x.position - y.position),
    [b.plans],
  );
  const yearly = plans.some((p) => p.yearly_price_cents > 0);
  const [interval, setPeriod] = useState<Interval>(
    b.subscription?.interval === "year" && yearly ? "year" : "month",
  );
  const [choosing, setChoosing] = useState<string | null>(null);
  const [pendingPlan, setPendingPlan] = useState<string | null>(null);
  const checkout = useAction(
    async (plan: Plan, provider?: Provider) => ({
      plan,
      ...(await startCheckout(plan.id, interval, provider)),
    }),
    {
      onDone: (result) => {
        if (result.url) {
          window.location.assign(result.url);
          return;
        }
        setChoosing(null);
        onChanged();
        onNotice(
          result.at_period_end
            ? `You'll move to ${result.plan.name} when the current period ends.`
            : `You're on ${result.plan.name} now.`,
        );
      },
    },
  );
  const best = Math.max(0, ...plans.map((p) => savings(p)));

  if (plans.length === 0) return null;
  const currentId = b.plan?.id ?? null;
  const currentInterval = b.subscription?.interval ?? "month";

  const choose = (plan: Plan, provider?: Provider) => {
    const free = priceOf(plan, interval) === 0;
    if (free && currentId && b.plan && b.plan.price_cents > 0) {
      const ok = window.confirm(
        `Move to ${plan.name}? Your current plan's limits end when its paid period does.`,
      );
      if (!ok) return;
    }
    setPendingPlan(plan.id);
    void checkout.run(plan, provider);
  };

  return (
    <section className="dsec">
      <div className="bill-picker-head">
        <h3>{b.can_change ? "Change plan" : "Plans"}</h3>
        {yearly && (
          <div className="seg" role="radiogroup" aria-label="Billing period">
            <button
              type="button"
              role="radio"
              aria-checked={interval === "month"}
              className={cx(interval === "month" && "on")}
              onClick={() => setPeriod("month")}
            >
              Monthly
            </button>
            <button
              type="button"
              role="radio"
              aria-checked={interval === "year"}
              className={cx(interval === "year" && "on")}
              onClick={() => setPeriod("year")}
            >
              Yearly
              {best > 0 && <span className="bill-save-tag">−{best}%</span>}
            </button>
          </div>
        )}
      </div>
      <div className="bill-plans">
        {plans.map((plan) => {
          const price = priceOf(plan, interval);
          const monthlyOnly = interval === "year" && plan.yearly_price_cents === 0 && plan.price_cents > 0;
          const current =
            plan.id === currentId && (price === 0 || interval === currentInterval || monthlyOnly);
          const paid = price > 0;
          const save = interval === "year" ? savings(plan) : 0;
          const noPayments = paid && b.providers.length === 0;
          const busy = checkout.pending && pendingPlan === plan.id;
          const lines = [...limitLines(plan), ...plan.features];
          return (
            <div key={plan.id} className={cx("bill-plan", current && "current")}>
              <div className="bill-plan-top">
                <strong className="bill-plan-title">{plan.name}</strong>
                {current && <span className="bill-tag">Current plan</span>}
                {!current && plan.trial_days > 0 && paid && (
                  <span className="bill-tag soft">{plan.trial_days}-day trial</span>
                )}
              </div>
              <div className="bill-plan-price">
                {monthlyOnly ? (
                  <>
                    <strong>{money(plan.price_cents, plan.currency)}</strong>
                    <span>/month</span>
                  </>
                ) : paid ? (
                  <>
                    <strong>{money(price, plan.currency)}</strong>
                    <span>/{interval === "year" ? "year" : "month"}</span>
                  </>
                ) : (
                  <strong>Free</strong>
                )}
              </div>
              <div className="bill-plan-sub">
                {monthlyOnly
                  ? "Monthly only"
                  : save > 0
                    ? `${money(Math.round(price / 12), plan.currency)}/month · save ${save}%`
                    : plan.description || " "}
              </div>
              {lines.length > 0 && (
                <ul className="bill-features">
                  {lines.map((f) => (
                    <li key={f}>
                      <CheckIcon />
                      <span>{f}</span>
                    </li>
                  ))}
                </ul>
              )}
              <div className="bill-plan-cta">
                {current ? (
                  <button type="button" className="pbtn" disabled>
                    Current plan
                  </button>
                ) : !b.can_change ? null : noPayments ? (
                  <p className="bill-plan-note">Payments aren&apos;t set up yet.</p>
                ) : monthlyOnly ? (
                  <button type="button" className="pbtn" onClick={() => setPeriod("month")}>
                    See monthly
                  </button>
                ) : paid && b.providers.length > 1 ? (
                  choosing === plan.id ? (
                    <div className="bill-providers">
                      {b.providers.map((p) => (
                        <button
                          key={p}
                          type="button"
                          className="pbtn primary"
                          disabled={checkout.pending}
                          onClick={() => choose(plan, p)}
                        >
                          {busy && checkout.pending ? "Opening checkout…" : PROVIDER_LABEL[p]}
                        </button>
                      ))}
                      <button
                        type="button"
                        className="linklike"
                        onClick={() => setChoosing(null)}
                      >
                        Back
                      </button>
                    </div>
                  ) : (
                    <button
                      type="button"
                      className="pbtn primary"
                      disabled={checkout.pending}
                      onClick={() => setChoosing(plan.id)}
                    >
                      Choose {plan.name}
                    </button>
                  )
                ) : (
                  <button
                    type="button"
                    className={cx("pbtn", paid && "primary")}
                    disabled={checkout.pending}
                    onClick={() => choose(plan, paid ? b.providers[0] : undefined)}
                  >
                    {busy ? (paid ? "Opening checkout…" : "Switching…") : `Choose ${plan.name}`}
                  </button>
                )}
              </div>
            </div>
          );
        })}
      </div>
      {checkout.error && <ErrorNotice>{sentence(checkout.error)}</ErrorNotice>}
      {b.can_change && b.providers.length > 0 && (
        <p className="screen-help">
          Paid plans are bought on {b.providers.map((p) => (p === "stripe" ? "Stripe" : "Razorpay")).join(" or ")}
          &apos;s secure page. You come back here when it&apos;s done.
        </p>
      )}
    </section>
  );
}

function priceOf(plan: Plan, interval: Interval): number {
  return interval === "year" && plan.yearly_price_cents > 0 ? plan.yearly_price_cents : plan.price_cents;
}

/** Whole percent saved by paying yearly, against twelve months. */
function savings(plan: Plan): number {
  if (plan.yearly_price_cents <= 0 || plan.price_cents <= 0) return 0;
  const full = plan.price_cents * 12;
  return Math.max(0, Math.round(((full - plan.yearly_price_cents) / full) * 100));
}

// --- payments --------------------------------------------------------------------------------

function PaymentHistory({ billing: b }: { billing: Billing }) {
  if (b.payments.length === 0) return null;
  return (
    <section className="dsec">
      <h3>Payment history</h3>
      <div className="bill-table-wrap">
        <table className="bill-table">
          <thead>
            <tr>
              <th>Date</th>
              <th>Description</th>
              <th className="num">Amount</th>
              <th>Status</th>
            </tr>
          </thead>
          <tbody>
            {b.payments.map((p) => (
              <tr key={p.id}>
                <td>{date(p.occurred_at)}</td>
                <td>
                  {p.description || "Payment"}
                  <span className="muted"> · {p.provider}</span>
                </td>
                <td className="num">{money(p.amount_cents, p.currency)}</td>
                <td>
                  <span className={cx("bill-pay", p.status)}>{p.status.replace(/_/g, " ")}</span>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}
