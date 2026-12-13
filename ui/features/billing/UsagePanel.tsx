"use client";

import { useCallback, useState } from "react";
import { ErrorNotice } from "@/components/ui";
import { cx } from "@/lib/cx";
import { cents } from "@/lib/format";
import { useResource } from "@/lib/hooks/useResource";
import { sentence } from "./PlanError";
import {
  type UsageDay,
  type UsageTotals,
  activityLabel,
  getBotUsage,
  getUsage,
  tokens,
} from "./usage";

const RANGES: [number, string][] = [
  [7, "7 days"],
  [30, "30 days"],
  [90, "90 days"],
  [0, "All time"],
];

/**
 * Token usage: how much the organization's bots have used, in total and each, by day,
 * by model and — for one bot — by what it was doing. An admin sees everything; anyone
 * else, the bots they can see.
 */
export function UsagePanel() {
  const [days, setDays] = useState(30);
  const [open, setOpen] = useState<string | null>(null);
  const fetcher = useCallback((signal: AbortSignal) => getUsage(days, signal), [days]);
  const usage = useResource(fetcher, { intervalMs: 60_000 });
  const data = usage.data;

  return (
    <div className="usage-panel">
      <div className="usage-head">
        <p className="screen-help" style={{ margin: 0 }}>
          {data?.scope === "mine"
            ? "Tokens used by the agents you can see."
            : "Tokens used by every agent in your organization."}{" "}
          Cached tokens are prompt tokens the AI provider re-read from its cache, at a fraction
          of the price.
        </p>
        <div className="seg subtabs" role="tablist" aria-label="Period">
          {RANGES.map(([value, label]) => (
            <button
              key={value}
              type="button"
              role="tab"
              aria-selected={days === value}
              className={cx(days === value && "on")}
              onClick={() => setDays(value)}
            >
              {label}
            </button>
          ))}
        </div>
      </div>

      {!data ? (
        usage.error ? (
          <ErrorNotice>{sentence(usage.error)}</ErrorNotice>
        ) : (
          <p className="screen-help">Loading usage…</p>
        )
      ) : (
        <>
          <Tiles totals={data.totals} />
          <DailyChart days={data.daily} label="Tokens per day" />

          <h4 className="usage-h">By agent</h4>
          {data.bots.length === 0 ? (
            <p className="screen-help">No agents yet.</p>
          ) : (
            <div className="usage-table" role="table" aria-label="Tokens by agent">
              <div className="usage-row usage-row-head" role="row">
                <span role="columnheader">Agent</span>
                <span role="columnheader">Total</span>
                <span role="columnheader">Input</span>
                <span role="columnheader">Output</span>
                <span role="columnheader">Cached</span>
                <span role="columnheader">Cost</span>
              </div>
              {data.bots.map((b) => (
                <div key={b.bot_id}>
                  <button
                    type="button"
                    role="row"
                    className={cx("usage-row usage-row-btn", open === b.bot_id && "on")}
                    aria-expanded={open === b.bot_id}
                    onClick={() => setOpen(open === b.bot_id ? null : b.bot_id)}
                  >
                    <span role="cell" className="usage-name">
                      <strong>{b.name}</strong>
                      {b.label && <span className="routine-meta"> · {b.label}</span>}
                      <Share part={b.total_tokens} whole={data.totals.total_tokens} />
                    </span>
                    <span role="cell">{tokens(b.total_tokens)}</span>
                    <span role="cell">{tokens(b.input_tokens)}</span>
                    <span role="cell">{tokens(b.output_tokens)}</span>
                    <span role="cell">{tokens(b.cache_read_tokens)}</span>
                    <span role="cell">{cents(b.cost_cents)}</span>
                  </button>
                  {open === b.bot_id && <BotDetail botId={b.bot_id} days={days} />}
                </div>
              ))}
            </div>
          )}

          {data.other.length > 0 && (
            <>
              <h4 className="usage-h">Other work</h4>
              <p className="screen-help" style={{ marginTop: 0 }}>
                Calls no current agent made: deleted agents, departments and background jobs.
              </p>
              <div className="usage-table">
                {data.other.map((o) => (
                  <div key={o.actor} className="usage-row">
                    <span className="usage-name">{o.actor}</span>
                    <span>{tokens(o.total_tokens)}</span>
                    <span>{tokens(o.input_tokens)}</span>
                    <span>{tokens(o.output_tokens)}</span>
                    <span>{tokens(o.cache_read_tokens)}</span>
                    <span>{cents(o.cost_cents)}</span>
                  </div>
                ))}
              </div>
            </>
          )}

          {data.models.length > 0 && (
            <>
              <h4 className="usage-h">By model</h4>
              <div className="usage-table">
                {data.models.map((m) => (
                  <div key={`${m.provider}/${m.model}`} className="usage-row">
                    <span className="usage-name">
                      <code>{m.model}</code>
                      <span className="routine-meta"> · {m.provider}</span>
                    </span>
                    <span>{tokens(m.total_tokens)}</span>
                    <span>{tokens(m.input_tokens)}</span>
                    <span>{tokens(m.output_tokens)}</span>
                    <span>{tokens(m.cache_read_tokens)}</span>
                    <span>{cents(m.cost_cents)}</span>
                  </div>
                ))}
              </div>
            </>
          )}
        </>
      )}
    </div>
  );
}

function Tiles({ totals }: { totals: UsageTotals }) {
  const tiles: [string, string, string?][] = [
    ["Total tokens", tokens(totals.total_tokens), `${totals.calls.toLocaleString()} AI calls`],
    ["Input", tokens(totals.input_tokens), "read fresh"],
    ["Output", tokens(totals.output_tokens), "written by the AI"],
    [
      "Cached",
      tokens(totals.cache_read_tokens),
      `${Math.round(totals.cache_hit_rate * 100)}% of input from cache`,
    ],
    ["Cost", cents(totals.cost_cents), "estimated from model prices"],
  ];
  return (
    <div className="usage-tiles">
      {tiles.map(([label, value, note]) => (
        <div key={label} className="usage-tile">
          <span className="usage-tile-label">{label}</span>
          <span className="usage-tile-value">{value}</span>
          {note && <span className="usage-tile-note">{note}</span>}
        </div>
      ))}
    </div>
  );
}

function Share({ part, whole }: { part: number; whole: number }) {
  const pct = whole > 0 ? (part / whole) * 100 : 0;
  return (
    <span className="usage-share" aria-hidden="true">
      <span style={{ width: `${Math.max(pct, part > 0 ? 1 : 0)}%` }} />
    </span>
  );
}

/** Total tokens per day: one series, bars from a zero baseline, a tooltip on hover, and
 * the same numbers as a table under "Show as table". */
function DailyChart({ days, label }: { days: UsageDay[]; label: string }) {
  const [hover, setHover] = useState<number | null>(null);
  if (days.length === 0) return <p className="screen-help">No usage in this period.</p>;
  const W = 640;
  const H = 120;
  const max = Math.max(...days.map((d) => d.total_tokens), 1);
  const slot = W / days.length;
  const gap = Math.min(2, slot * 0.25);
  const bar = Math.max(slot - gap, 1);
  const shown = hover !== null ? days[hover] : null;

  return (
    <figure className="usage-chart">
      <figcaption className="usage-chart-cap">
        <span>{label}</span>
        <span className="routine-meta">
          {shown
            ? `${fmtDay(shown.day)} · ${shown.total_tokens.toLocaleString()} tokens · ${cents(shown.cost_cents)}`
            : `peak ${tokens(max)} a day`}
        </span>
      </figcaption>
      <svg
        viewBox={`0 0 ${W} ${H}`}
        preserveAspectRatio="none"
        role="img"
        aria-label={`${label}, ${fmtDay(days[0].day)} to ${fmtDay(days[days.length - 1].day)}`}
        onMouseLeave={() => setHover(null)}
      >
        <line x1={0} x2={W} y1={H - 0.5} y2={H - 0.5} className="usage-axis" />
        {days.map((d, i) => {
          const h = d.total_tokens > 0 ? Math.max((d.total_tokens / max) * (H - 4), 2) : 0;
          return (
            <g key={d.day} onMouseEnter={() => setHover(i)}>
              <rect x={i * slot} y={0} width={slot} height={H} fill="transparent" />
              {h > 0 && (
                <rect
                  x={i * slot + gap / 2}
                  y={H - h}
                  width={bar}
                  height={h}
                  rx={Math.min(2, bar / 2)}
                  className={cx("usage-bar", hover === i && "on")}
                />
              )}
            </g>
          );
        })}
      </svg>
      <div className="usage-chart-axis routine-meta">
        <span>{fmtDay(days[0].day)}</span>
        <span>{fmtDay(days[days.length - 1].day)}</span>
      </div>
      <details className="usage-table-view">
        <summary className="routine-meta">Show as table</summary>
        <table>
          <thead>
            <tr>
              <th>Day</th>
              <th>Total</th>
              <th>Input</th>
              <th>Output</th>
              <th>Cached</th>
              <th>Cost</th>
            </tr>
          </thead>
          <tbody>
            {days
              .filter((d) => d.total_tokens > 0)
              .map((d) => (
                <tr key={d.day}>
                  <td>{fmtDay(d.day)}</td>
                  <td>{d.total_tokens.toLocaleString()}</td>
                  <td>{d.input_tokens.toLocaleString()}</td>
                  <td>{d.output_tokens.toLocaleString()}</td>
                  <td>{d.cache_read_tokens.toLocaleString()}</td>
                  <td>{cents(d.cost_cents)}</td>
                </tr>
              ))}
          </tbody>
        </table>
      </details>
    </figure>
  );
}

function BotDetail({ botId, days }: { botId: string; days: number }) {
  const fetcher = useCallback(
    (signal: AbortSignal) => getBotUsage(botId, days, signal),
    [botId, days],
  );
  const detail = useResource(fetcher);
  const d = detail.data;
  if (!d) {
    return detail.error ? (
      <ErrorNotice>{sentence(detail.error)}</ErrorNotice>
    ) : (
      <p className="screen-help usage-detail">Loading…</p>
    );
  }
  return (
    <div className="usage-detail">
      <DailyChart days={d.daily} label={`${d.name}: tokens per day`} />
      {d.activities.length > 0 && (
        <>
          <h5 className="usage-h">What the tokens went on</h5>
          <div className="usage-table">
            {d.activities.map((a) => (
              <div key={`${a.call_site}|${a.work_class}`} className="usage-row">
                <span className="usage-name" title={a.call_site}>
                  {activityLabel(a.call_site)}
                  <Share part={a.total_tokens} whole={d.totals.total_tokens} />
                </span>
                <span>{tokens(a.total_tokens)}</span>
                <span>{tokens(a.input_tokens)}</span>
                <span>{tokens(a.output_tokens)}</span>
                <span>{tokens(a.cache_read_tokens)}</span>
                <span>{cents(a.cost_cents)}</span>
              </div>
            ))}
          </div>
        </>
      )}
      {d.models.length > 0 && (
        <p className="routine-meta" style={{ marginTop: 8 }}>
          Models: {d.models.map((m) => `${m.model} (${tokens(m.total_tokens)})`).join(", ")}
        </p>
      )}
    </div>
  );
}

function fmtDay(iso: string): string {
  const [y, m, day] = iso.split("-").map(Number);
  return new Date(y, m - 1, day).toLocaleDateString(undefined, {
    month: "short",
    day: "numeric",
  });
}
