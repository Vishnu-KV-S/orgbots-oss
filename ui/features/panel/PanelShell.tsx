"use client";

import Link from "next/link";
import type { ComponentType, ReactNode } from "react";
import { cx } from "@/lib/cx";

/**
 * The frame both admin panels share: a left rail of sections beside a scrolling page.
 * On a phone the rail becomes a sticky strip of tabs across the top — a drawer menu
 * would hide the one thing a person opened the panel to switch between.
 */

export interface NavItem<T extends string = string> {
  key: T;
  label: string;
  icon: ComponentType<{ className?: string }>;
  /** Shown but not selectable, with the reason as its tooltip. */
  disabled?: string;
}

export function PanelShell<T extends string>({
  brand,
  kicker,
  nav,
  active,
  onSelect,
  foot,
  children,
}: {
  brand: ReactNode;
  /** The small line under the brand: "Platform admin", "Reseller". */
  kicker: string;
  nav: NavItem<T>[];
  active: T;
  onSelect: (key: T) => void;
  foot?: ReactNode;
  children: ReactNode;
}) {
  return (
    <div className="pn">
      <aside className="pn-side">
        <div className="pn-brand">
          <Link href="/" className="pn-brand-name" title="Back to the app">
            {brand}
          </Link>
          <span className="pn-kicker">{kicker}</span>
        </div>
        <nav className="pn-nav" aria-label="Sections">
          {nav.map(({ key, label, icon: Icon, disabled }) => (
            <button
              key={key}
              type="button"
              className={cx("pn-nav-item", key === active && "on")}
              aria-current={key === active ? "page" : undefined}
              disabled={Boolean(disabled)}
              title={disabled || undefined}
              onClick={() => onSelect(key)}
            >
              <Icon />
              <span>{label}</span>
            </button>
          ))}
        </nav>
        {foot && <div className="pn-side-foot">{foot}</div>}
      </aside>
      <main className="pn-main">{children}</main>
    </div>
  );
}

/** A page's title row, with its actions on the right. */
export function PageHead({
  title,
  sub,
  actions,
}: {
  title: string;
  sub?: ReactNode;
  actions?: ReactNode;
}) {
  return (
    <header className="pn-head">
      <div>
        <h1>{title}</h1>
        {sub && <p>{sub}</p>}
      </div>
      {actions && <div className="pn-head-actions">{actions}</div>}
    </header>
  );
}

/** A titled block within a page — a card with a hairline header. */
export function Panel({
  title,
  sub,
  actions,
  flush,
  children,
}: {
  title?: ReactNode;
  sub?: ReactNode;
  actions?: ReactNode;
  /** No inner padding: for a table that runs edge to edge. */
  flush?: boolean;
  children: ReactNode;
}) {
  return (
    <section className={cx("pn-card", flush && "flush")}>
      {(title || actions) && (
        <div className="pn-card-head">
          <div>
            {title && <h2>{title}</h2>}
            {sub && <p>{sub}</p>}
          </div>
          {actions && <div className="pn-card-actions">{actions}</div>}
        </div>
      )}
      <div className="pn-card-body">{children}</div>
    </section>
  );
}

/** A full-panel message in place of content: not allowed, nothing here, a failure. */
export function PanelState({
  icon: Icon,
  title,
  children,
}: {
  icon?: ComponentType<{ className?: string }>;
  title: string;
  children?: ReactNode;
}) {
  return (
    <div className="pn-state">
      {Icon && (
        <span className="pn-state-icon">
          <Icon />
        </span>
      )}
      <h2>{title}</h2>
      {children && <div className="pn-state-body">{children}</div>}
    </div>
  );
}

/** A thin notice across the top of a page. */
export function Banner({ children }: { children: ReactNode }) {
  return (
    <div className="pn-banner" role="note">
      {children}
    </div>
  );
}
