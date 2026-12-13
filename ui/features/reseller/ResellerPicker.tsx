"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect } from "react";
import { getAccess } from "@/lib/api/platform";
import { useResource } from "@/lib/hooks/useResource";
import { ChevronRightIcon, LockClosedIcon } from "@/components/icons";
import { PanelState, StorefrontIcon, Tag } from "@/features/panel";

/**
 * `/reseller` with no id: someone who works for one reseller goes straight to its
 * panel; someone who works for several picks one; anyone else is told plainly.
 */
export function ResellerPicker() {
  const router = useRouter();
  const access = useResource(getAccess);
  const resellers = access.data?.resellers ?? [];
  const only = resellers.length === 1 ? resellers[0].id : null;
  useEffect(() => {
    if (only) router.replace(`/reseller/${only}`);
  }, [only, router]);

  if (access.error && !access.data) {
    return (
      <div className="pn-solo">
        <PanelState icon={LockClosedIcon} title="Couldn't check your access">
          <p>{access.error}</p>
        </PanelState>
      </div>
    );
  }
  if (!access.data || only) {
    return (
      <div className="pn-solo">
        <div className="pn-loading" aria-label="Loading" />
      </div>
    );
  }
  if (resellers.length === 0) {
    return (
      <div className="pn-solo">
        <PanelState icon={StorefrontIcon} title="No reseller panel">
          <p>Your email isn&apos;t on any reseller&apos;s team. Ask the reseller&apos;s owner to add you.</p>
          <div className="pn-state-links">
            {access.data.platform_admin && (
              <Link className="pn-btn primary" href="/platform?tab=resellers">
                Manage resellers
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
  return (
    <div className="pn-solo">
      <div className="pn-picker">
        <h1>Your reseller panels</h1>
        <div className="pn-picker-list">
          {resellers.map((r) => (
            <Link key={r.id} href={`/reseller/${r.id}`} className="pn-picker-item">
              <StorefrontIcon />
              <span className="pn-picker-name">
                <strong>{r.name}</strong>
                <code className="pn-mono">{r.code}</code>
              </span>
              <Tag tone={r.role === "owner" ? "ok" : "faint"}>{r.role}</Tag>
              <ChevronRightIcon />
            </Link>
          ))}
        </div>
      </div>
    </div>
  );
}
