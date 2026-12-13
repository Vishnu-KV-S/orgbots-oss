"use client";

import Link from "next/link";
import { LogoMark, PRODUCT_NAME } from "@/components/ui";
import { getAccess, type Edition } from "@/lib/api/platform";
import { useResource } from "@/lib/hooks/useResource";
import {
  BoltIcon,
  BuildingOffice2Icon,
  ClipboardDocumentListIcon,
  KeyIcon,
  ListChecksIcon,
  LockClosedIcon,
  MegaphoneIcon,
  ShieldCheckIcon,
  Squares2X2Icon,
  UserGroupIcon,
} from "@/components/icons";
import {
  Banner,
  CreditCardIcon,
  PanelShell,
  PanelState,
  StorefrontIcon,
  useTab,
  type NavItem,
} from "@/features/panel";
import { OverviewSection } from "./sections/Overview";
import { OrganizationsSection } from "./sections/Organizations";
import { PeopleSection } from "./sections/People";
import { PlansSection } from "./sections/Plans";
import { ResellersSection } from "./sections/Resellers";
import { PaymentsSection } from "./sections/Payments";
import { ApiKeysSection } from "./sections/ApiKeys";
import { AdminsSection } from "./sections/Admins";
import { AuditSection } from "./sections/Audit";
import { BroadcastSection } from "./sections/Broadcast";
import { TokenSavingsSection } from "./sections/TokenSavings";

/**
 * The platform admin panel: every organization, plan, reseller and payment on a hosted
 * runtime, and the one page of API keys the whole platform runs on. Who may open it is
 * the server's call (`GET /platform/access`); this only asks, and shows a closed door
 * rather than a broken page to anyone else.
 */

type Tab =
  | "overview"
  | "organizations"
  | "people"
  | "plans"
  | "resellers"
  | "payments"
  | "keys"
  | "savings"
  | "admins"
  | "broadcast"
  | "audit";

const NAV: NavItem<Tab>[] = [
  { key: "overview", label: "Overview", icon: Squares2X2Icon },
  { key: "organizations", label: "Organizations", icon: BuildingOffice2Icon },
  { key: "people", label: "People", icon: UserGroupIcon },
  { key: "plans", label: "Plans", icon: ListChecksIcon },
  { key: "resellers", label: "Resellers", icon: StorefrontIcon },
  { key: "payments", label: "Payments", icon: CreditCardIcon },
  { key: "keys", label: "API keys", icon: KeyIcon },
  { key: "savings", label: "Token savings", icon: BoltIcon },
  { key: "admins", label: "Admins", icon: ShieldCheckIcon },
  { key: "broadcast", label: "Broadcast", icon: MegaphoneIcon },
  { key: "audit", label: "Audit", icon: ClipboardDocumentListIcon },
];

/** Plans, resellers and payments are refused by a self-hosted runtime (422). */
const SAAS_ONLY: Tab[] = ["plans", "resellers", "payments"];
const SAAS_NOTE = "Needs a hosted runtime (RUNTIME_EDITION=saas)";

export function PlatformScreen({ initialTab }: { initialTab?: string }) {
  const access = useResource(getAccess);
  if (access.error && !access.data) {
    return (
      <div className="pn-solo">
        <PanelState icon={LockClosedIcon} title="Couldn't open the platform panel">
          <p>{access.error}</p>
        </PanelState>
      </div>
    );
  }
  if (!access.data) {
    return (
      <div className="pn-solo">
        <div className="pn-loading" aria-label="Loading" />
      </div>
    );
  }
  if (!access.data.platform_admin) {
    const resellers = access.data.resellers;
    return (
      <div className="pn-solo">
        <PanelState icon={LockClosedIcon} title="Not available">
          <p>The platform panel is for the people who run this server.</p>
          <div className="pn-state-links">
            {resellers.length > 0 && (
              <Link className="pn-btn primary" href={resellers.length === 1 ? `/reseller/${resellers[0].id}` : "/reseller"}>
                Open your reseller panel
              </Link>
            )}
            <Link className="pn-btn" href="/">
              Back to the app
            </Link>
          </div>
        </PanelState>
      </div>
    );
  }
  return <PlatformPanel edition={access.data.edition} initialTab={initialTab} />;
}

function PlatformPanel({ edition, initialTab }: { edition: Edition; initialTab?: string }) {
  const saas = edition === "saas";
  const nav = NAV.map((n) => (!saas && SAAS_ONLY.includes(n.key) ? { ...n, disabled: SAAS_NOTE } : n));
  const tabs = nav.filter((n) => !n.disabled).map((n) => n.key);
  const [tab, setTab] = useTab(tabs, initialTab);

  return (
    <PanelShell
      brand={
        <span className="pn-brand-reseller">
          <LogoMark size={24} />
          <span>{PRODUCT_NAME}</span>
        </span>
      }
      kicker="Platform admin"
      nav={nav}
      active={tab}
      onSelect={setTab}
      foot={
        <span className="pn-edition">
          <span className={saas ? "dot on" : "dot"} />
          {saas ? "Hosted (SaaS)" : "Self-hosted"}
        </span>
      }
    >
      {!saas && (
        <Banner>
          This runtime is self-hosted, so every organization already has every feature. Plans, billing
          and resellers need <code>RUNTIME_EDITION=saas</code>; API keys, admins and the audit trail work
          either way.
        </Banner>
      )}
      {tab === "overview" && <OverviewSection />}
      {tab === "organizations" && <OrganizationsSection saas={saas} />}
      {tab === "people" && <PeopleSection />}
      {tab === "plans" && <PlansSection />}
      {tab === "resellers" && <ResellersSection />}
      {tab === "payments" && <PaymentsSection />}
      {tab === "keys" && <ApiKeysSection />}
      {tab === "savings" && <TokenSavingsSection />}
      {tab === "admins" && <AdminsSection />}
      {tab === "broadcast" && <BroadcastSection />}
      {tab === "audit" && <AuditSection />}
    </PanelShell>
  );
}
