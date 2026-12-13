"use client";

import type { InputHTMLAttributes, ReactNode } from "react";
import { cx } from "@/lib/cx";
import { MagnifyingGlassIcon } from "@/components/icons";
import { currencySymbol } from "./format";

/**
 * Form rows for the panels' editors. A label above its control, a hint under it, laid
 * out on a two-column grid that becomes one column on a phone. Inputs are plain
 * controlled elements; the editors keep their drafts as strings and convert on save.
 */

export function FormGrid({ children }: { children: ReactNode }) {
  return <div className="pn-form-grid">{children}</div>;
}

/** A heading that splits a long form into parts: Pricing, Limits, App stores. */
export function FormSection({ title, sub }: { title: string; sub?: ReactNode }) {
  return (
    <div className="pn-form-section">
      <h3>{title}</h3>
      {sub && <p>{sub}</p>}
    </div>
  );
}

export function FormRow({
  label,
  hint,
  wide,
  children,
}: {
  label: ReactNode;
  hint?: ReactNode;
  /** Span both columns of the grid. */
  wide?: boolean;
  children: ReactNode;
}) {
  return (
    <label className={cx("pn-field", wide && "wide")}>
      <span className="pn-label">{label}</span>
      {children}
      {hint && <span className="pn-field-hint">{hint}</span>}
    </label>
  );
}

export function TextInput({
  value,
  onChange,
  mono,
  ...rest
}: Omit<InputHTMLAttributes<HTMLInputElement>, "value" | "onChange"> & {
  value: string;
  onChange: (v: string) => void;
  mono?: boolean;
}) {
  return (
    <input
      {...rest}
      className={cx("pn-input", mono && "mono")}
      value={value}
      onChange={(e) => onChange(e.target.value)}
    />
  );
}

export function TextArea({
  value,
  onChange,
  rows = 4,
  placeholder,
}: {
  value: string;
  onChange: (v: string) => void;
  rows?: number;
  placeholder?: string;
}) {
  return (
    <textarea
      className="pn-input pn-textarea"
      value={value}
      rows={rows}
      placeholder={placeholder}
      onChange={(e) => onChange(e.target.value)}
    />
  );
}

export function Select<T extends string>({
  value,
  onChange,
  options,
  disabled,
}: {
  value: T;
  onChange: (v: T) => void;
  options: { value: T; label: string }[];
  disabled?: boolean;
}) {
  return (
    <select
      className="pn-input pn-select"
      value={value}
      disabled={disabled}
      onChange={(e) => onChange(e.target.value as T)}
    >
      {options.map((o) => (
        <option key={o.value} value={o.value}>
          {o.label}
        </option>
      ))}
    </select>
  );
}

/**
 * An amount in currency units with the currency's symbol in front. It holds the text
 * the person typed (`"12.5"`) — `unitsToCents` turns it into cents on save — so a
 * half-typed `"12."` is not reformatted under their cursor.
 */
export function MoneyInput({
  value,
  onChange,
  currency,
  placeholder = "0",
}: {
  value: string;
  onChange: (v: string) => void;
  currency: string;
  placeholder?: string;
}) {
  return (
    <span className="pn-affix">
      <span className="pn-affix-text">{currencySymbol(currency || "usd")}</span>
      <input
        className="pn-input"
        inputMode="decimal"
        value={value}
        placeholder={placeholder}
        onChange={(e) => onChange(e.target.value)}
      />
    </span>
  );
}

/** An on/off switch with a label and an optional line of explanation. */
export function Toggle({
  checked,
  onChange,
  label,
  hint,
  disabled,
}: {
  checked: boolean;
  onChange: (v: boolean) => void;
  label: ReactNode;
  hint?: ReactNode;
  disabled?: boolean;
}) {
  return (
    <label className={cx("pn-toggle", disabled && "disabled")}>
      <input
        type="checkbox"
        role="switch"
        checked={checked}
        disabled={disabled}
        onChange={(e) => onChange(e.target.checked)}
      />
      <span className="pn-switch" aria-hidden />
      <span className="pn-toggle-text">
        <span>{label}</span>
        {hint && <small>{hint}</small>}
      </span>
    </label>
  );
}

/** The search field above a table. */
export function SearchBox({
  value,
  onChange,
  placeholder = "Search",
}: {
  value: string;
  onChange: (v: string) => void;
  placeholder?: string;
}) {
  return (
    <span className="pn-search">
      <MagnifyingGlassIcon />
      <input
        type="search"
        className="pn-input"
        value={value}
        placeholder={placeholder}
        aria-label={placeholder}
        onChange={(e) => onChange(e.target.value)}
      />
    </span>
  );
}

/** Save / cancel at the foot of an editor. */
export function FormActions({ children }: { children: ReactNode }) {
  return <div className="pn-form-actions">{children}</div>;
}
