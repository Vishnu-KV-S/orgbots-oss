"use client";

import Link from "next/link";
import { useCallback } from "react";
import { getAccess, resellerHome, type ResellerHome } from "@/lib/api/platform";
import { useResource } from "@/lib/hooks/useResource";
import {
  BuildingOffice2Icon,
  ListChecksIcon,
  LockClosedIcon,
  PaintBucketIcon,
  Squares2X2Icon,
  UserGroupIcon,
} from "@/components/icons";
import {
  Banner,
  CreditCardIcon,
  LogoPreview,
  PanelShell,
  PanelState,
  useTab,
  type NavItem,
} from "@/features/panel";
import { OverviewSection } from "./sections/Overview";
import { CustomersSection } from "./sections/Customers";
import { PlansSection } from "./sections/Plans";
import { PaymentsSection } from "./sections/Payments";
import { BrandingSection } from "./sections/Branding";
import { TeamSection } from "./sections/Team";

/**
 * A reseller's own panel: their customers, the plans they sell on top of the
 * platform's, what they've earned, and how their brand looks. Staff can see and act
 * on customers; changing plans, brand or team is for the reseller's owners (the server
 * enforces it with a 403 — this only greys out what would be refused). A platform
 * admin opening it counts as an owner.
 */

type Tab = "overview" | "customers" | "plans" | "payments" | "branding" | "team";

const NAV: NavItem<Tab>[] = [
  { key: "overview", label: "Overview", icon: Squares2X2Icon },
  { key: "customers", label: "Customers", icon: BuildingOffice2Icon },
  { key: "plans", label: "Plans", icon: ListChecksIcon },
  { key: "payments", label: "Payments", icon: CreditCardIcon },
  { key: "branding", label: "Branding", icon: PaintBucketIcon },
  { key: "team", label: "Team", icon: UserGroupIcon },
];
const TABS = NAV.map((n) => n.key);

/** What a section needs to know about where it is. */
export interface ResellerCtx {
  id: string;
  home: ResellerHome;
  /** Owners (and platform admins) may change plans, brand and team. */
  owner: boolean;
  refreshHome: () => void;
}

export function ResellerScreen({ id, initialTab }: { id: string; initialTab?: string }) {
  const access = useResource(getAccess);
  const home = useResource(useCallback(() => resellerHome(id), [id]));
  const [tab, setTab] = useTab(TABS, initialTab);

  if ((home.error && !home.data) || (access.error && !access.data)) {
    return (
      <div className="pn-solo">
        <PanelState icon={LockClosedIcon} title="This reseller panel isn't available">
          <p>{home.error || access.error}</p>
          <div className="pn-state-links">
            <Link className="pn-btn" href="/reseller">
              Your reseller panels
            </Link>
            <Link className="pn-btn" href="/">
              Back to the app
            </Link>
          </div>
        </PanelState>
      </div>
    );
  }
  if (!home.data || !access.data) {
    return (
      <div className="pn-solo">
        <div className="pn-loading" aria-label="Loading" />
      </div>
    );
  }

  const a = access.data;
  const owner = a.platform_admin || a.resellers.find((r) => r.id === id)?.role === "owner";
  const r = home.data.reseller;
  const ctx: ResellerCtx = { id, home: home.data, owner, refreshHome: home.refresh };
  const others = a.resellers.filter((x) => x.id !== id);

  return (
    <PanelShell
      brand={
        <span className="pn-brand-reseller">
          <LogoPreview url={r.brand.logo_url} name={r.brand.app_name || r.name} accent={r.brand.accent} />
          <span>{r.brand.app_name || r.name}</span>
        </span>
      }
      kicker={owner ? "Reseller · owner" : "Reseller · staff"}
      nav={NAV}
      active={tab}
      onSelect={setTab}
      foot={
        <div className="pn-side-links">
          {others.map((x) => (
            <Link key={x.id} href={`/reseller/${x.id}`}>
              {x.name}
            </Link>
          ))}
          {a.platform_admin && <Link href="/platform?tab=resellers">Platform admin</Link>}
        </div>
      }
    >
      {r.status === "suspended" && (
        <Banner>
          This reseller account is suspended by the platform. Contact them to restore it.
        </Banner>
      )}
      {tab === "overview" && <OverviewSection ctx={ctx} />}
      {tab === "customers" && <CustomersSection ctx={ctx} />}
      {tab === "plans" && <PlansSection ctx={ctx} />}
      {tab === "payments" && <PaymentsSection ctx={ctx} />}
      {tab === "branding" && <BrandingSection ctx={ctx} />}
      {tab === "team" && <TeamSection ctx={ctx} />}
    </PanelShell>
  );
}
