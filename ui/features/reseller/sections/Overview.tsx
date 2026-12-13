"use client";

import { BuildingOffice2Icon, CalendarPlusIcon, LinkIcon, NoSymbolIcon, UserGroupIcon } from "@/components/icons";
import {
  AI_CURRENCY,
  CopyButton,
  CreditCardIcon,
  PageHead,
  Panel,
  RevenueTable,
  RobotIcon,
  SignupsChart,
  SparkleIcon,
  StatGrid,
  StatTile,
  fmtNumber,
  money,
} from "@/features/panel";
import type { ResellerCtx } from "../ResellerScreen";

/** Their customers at a glance, what they've earned, and the link that brings more. */
export function OverviewSection({ ctx }: { ctx: ResellerCtx }) {
  const { overview: o, reseller: r } = ctx.home;
  // The server builds the link from its public address; on a misconfigured one that is
  // a bare path, which is only useful with this page's origin in front.
  const link = ctx.home.signup_url.startsWith("/") && typeof window !== "undefined" ? `${window.location.origin}${ctx.home.signup_url}` : ctx.home.signup_url;
  const earned = o.revenue.filter((l) => l.total_commission > 0);
  return (
    <>
      <PageHead title="Overview" sub={`Your customers and earnings at ${r.commission_pct}% commission.`} />
      <Panel title="Your sign-up link" sub="Everyone who signs up through it becomes your customer.">
        <div className="pn-linkbox">
          <LinkIcon />
          <code className="pn-mono">{link}</code>
          <CopyButton text={link} />
        </div>
      </Panel>
      <StatGrid>
        <StatTile icon={BuildingOffice2Icon} label="Customers" value={fmtNumber(o.organizations)} />
        <StatTile icon={CalendarPlusIcon} label="New this month" value={fmtNumber(o.new_organizations)} />
        <StatTile icon={CreditCardIcon} label="Paying" value={fmtNumber(o.paying)} />
        <StatTile icon={UserGroupIcon} label="People" value={fmtNumber(o.members)} />
        <StatTile icon={RobotIcon} label="Agents" value={fmtNumber(o.agents)} />
        <StatTile icon={NoSymbolIcon} label="Suspended" value={fmtNumber(o.suspended)} />
        <StatTile icon={SparkleIcon} label="AI spend this month" value={money(o.month_ai_cents, AI_CURRENCY)} />
        <StatTile
          icon={CreditCardIcon}
          label="Commission earned"
          value={earned.length ? earned.map((l) => money(l.total_commission, l.currency)).join(" · ") : money(0, o.revenue[0]?.currency ?? "usd")}
          note="All time"
        />
      </StatGrid>
      <div className="pn-cols">
        <Panel title="Sign-ups" sub="New customers a day, last 30 days">
          <SignupsChart days={o.signups} />
        </Panel>
        <Panel title="Revenue" sub="What your customers paid, and your share" flush>
          <RevenueTable lines={o.revenue} commissionLabel="Your share" />
        </Panel>
      </div>
    </>
  );
}
