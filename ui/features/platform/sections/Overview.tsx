"use client";

import { platformOverview } from "@/lib/api/platform";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { BuildingOffice2Icon, CalendarPlusIcon, NoSymbolIcon, UserGroupIcon } from "@/components/icons";
import {
  AI_CURRENCY,
  CreditCardIcon,
  ModelUsageTable,
  PageHead,
  Panel,
  RevenueTable,
  RobotIcon,
  SignupsChart,
  SparkleIcon,
  StatGrid,
  StatTile,
  StorefrontIcon,
  fmtNumber,
  money,
} from "@/features/panel";

/** The platform at a glance. Refreshed every minute while it is open. */
export function OverviewSection() {
  const res = useResource(platformOverview, { intervalMs: 60_000 });
  const o = res.data;
  return (
    <>
      <PageHead title="Overview" sub="Everyone on this runtime, this month." />
      {res.error && !o && <ErrorNotice>{res.error}</ErrorNotice>}
      {!o && !res.error && <div className="pn-skeleton tall" />}
      {o && (
        <>
          <StatGrid>
            <StatTile icon={BuildingOffice2Icon} label="Organizations" value={fmtNumber(o.organizations)} />
            <StatTile icon={CalendarPlusIcon} label="New this month" value={fmtNumber(o.new_organizations)} />
            <StatTile icon={UserGroupIcon} label="People" value={fmtNumber(o.members)} />
            <StatTile icon={RobotIcon} label="Agents" value={fmtNumber(o.agents)} />
            <StatTile
              icon={CreditCardIcon}
              label="Paying"
              value={fmtNumber(o.paying)}
              note={o.organizations ? `${Math.round((o.paying / o.organizations) * 100)}% of organizations` : undefined}
            />
            <StatTile icon={NoSymbolIcon} label="Suspended" value={fmtNumber(o.suspended)} />
            <StatTile icon={StorefrontIcon} label="Resellers" value={fmtNumber(o.resellers ?? 0)} />
            <StatTile
              icon={SparkleIcon}
              label="AI spend this month"
              value={money(o.month_ai_cents, AI_CURRENCY)}
              note="On the platform's keys"
            />
          </StatGrid>
          <div className="pn-cols">
            <Panel title="Sign-ups" sub="New organizations a day, last 30 days">
              <SignupsChart days={o.signups} />
            </Panel>
            <Panel title="Revenue" sub="Per currency; commission is resellers' share" flush>
              <RevenueTable lines={o.revenue} />
            </Panel>
          </div>
          <Panel title="AI usage this month" sub="By provider and model, every organization" flush>
            <ModelUsageTable rows={o.usage_by_model ?? []} />
          </Panel>
        </>
      )}
    </>
  );
}
