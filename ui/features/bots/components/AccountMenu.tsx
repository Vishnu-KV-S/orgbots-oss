"use client";

import {
  ChevronUpDownIcon,
  Cog6ToothIcon,
  ComputerDesktopIcon,
  ProjectIcon,
  UserGroupIcon,
} from "@/components/icons";
import Link from "next/link";
import { useEffect, useRef, useState } from "react";
import type { ComputerStatus, Me } from "@/lib/api/bots";
import { cx } from "@/lib/cx";
import { SignOutIcon, openSettings, useAccess } from "@/features/billing";
import { CreditCardIcon, ShieldStarIcon, StorefrontIcon } from "@/features/billing/icons";

/**
 * The sidebar's foot, as ChatGPT's and Claude's are: who you are, in one row, and a
 * menu above it with everywhere else — Settings, the team, the project console, the
 * plan, the platform's and a reseller's panels — and signing out last.
 */
export function AccountMenu({
  me,
  computer,
  onSettings,
  onTeam,
  onSignOut,
}: {
  /** Signed in, with members; null without them (one person runs everything). */
  me: Me | null;
  computer: ComputerStatus | null;
  onSettings: () => void;
  onTeam?: () => void;
  onSignOut?: () => void;
}) {
  const [open, setOpen] = useState(false);
  const root = useRef<HTMLDivElement>(null);
  const access = useAccess();

  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) => {
      if (!root.current?.contains(e.target as Node)) setOpen(false);
    };
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && setOpen(false);
    document.addEventListener("mousedown", onDown);
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("mousedown", onDown);
      document.removeEventListener("keydown", onKey);
    };
  }, [open]);

  const name = me ? me.name || me.email : "You";
  const initial = (me ? me.name || me.email : "Y").trim().charAt(0).toUpperCase();
  const admin = !me || me.role !== "member";
  const resellers = access?.resellers ?? [];
  const computerWords = computer?.reachable
    ? "Cloud computer running"
    : computer?.stopped
      ? "Cloud computer asleep"
      : computer
        ? "Cloud computer not reachable"
        : null;
  const close = () => setOpen(false);

  return (
    <div ref={root} className="acct">
      {open && (
        <div className="popmenu acct-menu" role="menu" aria-label="Account">
          {me && (
            <div className="acct-who">
              <span className="acct-who-name">{me.name || me.email}</span>
              <span className="acct-who-sub">
                {me.name ? `${me.email} · ` : ""}
                {me.role}
              </span>
            </div>
          )}
          <button
            type="button"
            role="menuitem"
            className="popitem"
            onClick={() => {
              close();
              onSettings();
            }}
          >
            <Cog6ToothIcon /> Settings
          </button>
          {me && onTeam && (
            <button
              type="button"
              role="menuitem"
              className="popitem"
              onClick={() => {
                close();
                onTeam();
              }}
            >
              <UserGroupIcon /> Team
            </button>
          )}
          {admin && (
            <Link href="/projects" role="menuitem" className="popitem" onClick={close}>
              <ProjectIcon /> Project console
            </Link>
          )}
          {access?.edition === "saas" && (
            <button
              type="button"
              role="menuitem"
              className="popitem"
              onClick={() => {
                close();
                openSettings("billing");
              }}
            >
              <CreditCardIcon /> Plan &amp; billing
            </button>
          )}
          {access?.platform_admin && (
            <Link href="/platform" role="menuitem" className="popitem" onClick={close}>
              <ShieldStarIcon /> Platform admin
            </Link>
          )}
          {resellers.length > 0 && (
            <Link
              href={resellers.length === 1 ? `/reseller/${resellers[0].id}` : "/reseller"}
              role="menuitem"
              className="popitem"
              onClick={close}
            >
              <StorefrontIcon /> Reseller panel
              {resellers.length === 1 && <small>{resellers[0].name}</small>}
            </Link>
          )}
          {computerWords && (
            <div className="acct-status" title="Where your agents browse">
              <ComputerDesktopIcon />
              <span className="grow">{computerWords}</span>
              <span
                className={cx("status-dot", computer?.reachable || computer?.stopped ? "ok" : "bad")}
              />
            </div>
          )}
          {me && onSignOut && (
            <>
              <div className="acct-sep" role="separator" />
              <button
                type="button"
                role="menuitem"
                className="popitem"
                onClick={() => {
                  close();
                  onSignOut();
                }}
              >
                <SignOutIcon /> Sign out
              </button>
            </>
          )}
        </div>
      )}
      <button
        type="button"
        className={cx("acct-row", open && "open")}
        aria-haspopup="menu"
        aria-expanded={open}
        onClick={() => setOpen((o) => !o)}
      >
        <span className="bside-avatar" aria-hidden>
          {initial}
        </span>
        <span className="acct-row-text">
          <span className="acct-row-name">{name}</span>
          {me && <span className="acct-row-sub">{me.role}</span>}
        </span>
        <ChevronUpDownIcon />
      </button>
    </div>
  );
}
