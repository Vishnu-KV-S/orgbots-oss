"use client";

import { ArrowsRightLeftIcon } from "@/components/icons";
import type { CSSProperties } from "react";
import { Disclosure } from "@/components/ui";
import { cx } from "@/lib/cx";
import {
  type Appearance,
  BODY_COLORS,
  SCREEN_COLORS,
  SHAPES,
  type Shape,
  TRIM_COLORS,
  randomAppearance,
} from "./appearance";
import { BotFace } from "./Stage";

/**
 * Build a bot's robot head: a lit stage with the live head (idling, following the
 * pointer, hopping when clicked) and a shuffle button, and below it the look as a
 * grouped list — the outline as solid silhouettes and the shell
 * colour, with trim and screen behind "More colours".
 */
export function Designer({
  value,
  onChange,
  standalone = false,
  previewSize = 200,
}: {
  value: Appearance;
  onChange: (next: Appearance) => void;
  /** True inside a dialog — see `BotFace.standalone`. */
  standalone?: boolean;
  previewSize?: number;
}) {
  const set = <K extends keyof Appearance>(key: K, v: Appearance[K]) =>
    onChange({ ...value, [key]: v });

  return (
    <div className="designer">
      <div className="dstage" style={{ "--tint": value.body } as CSSProperties}>
        <BotFace appearance={value} mood="idle" size={previewSize} interactive standalone={standalone} />
        <button
          type="button"
          className="dstage-shuffle"
          title="Shuffle the look"
          aria-label="Shuffle the look"
          onClick={() => onChange(randomAppearance())}
        >
          <ArrowsRightLeftIcon />
        </button>
      </div>

      <div className="dgroup">
        <div className="drow">
          <span className="drow-label">Shape</span>
          <div className="shapes" role="radiogroup" aria-label="Shape">
            {SHAPES.map((s) => (
              <button
                key={s.id}
                type="button"
                role="radio"
                aria-checked={value.shape === s.id}
                className={cx("shape", value.shape === s.id && "on")}
                onClick={() => set("shape", s.id)}
              >
                <ShapeIcon shape={s.id} />
                <span>{s.label}</span>
              </button>
            ))}
          </div>
        </div>
        <Swatches label="Shell" colors={BODY_COLORS} value={value.body} onPick={(v) => set("body", v)} />
        <Disclosure
          label="More colours"
          className="drow-more"
          summary={
            <span className="dots" aria-label={`Trim ${value.trim}, screen ${value.screen}`}>
              <span style={{ "--c": value.trim } as CSSProperties} />
              <span className="lit" style={{ "--c": value.screen } as CSSProperties} />
            </span>
          }
        >
          <Swatches label="Trim" colors={TRIM_COLORS} value={value.trim} onPick={(v) => set("trim", v)} />
          <Swatches
            label="Screen"
            colors={SCREEN_COLORS}
            value={value.screen}
            onPick={(v) => set("screen", v)}
            glow
          />
        </Disclosure>
      </div>
    </div>
  );
}

/** Each outline as a plain solid silhouette, in a 24-unit box. */
const SILHOUETTES: Record<Shape, React.ReactNode> = {
  rectangle: <rect x="2.5" y="5.5" width="19" height="13" rx="3.5" />,
  square: <rect x="4" y="4" width="16" height="16" rx="3.5" />,
  circle: <circle cx="12" cy="12" r="8.75" />,
  hexagon: <polygon points="12,3 19.8,7.5 19.8,16.5 12,21 4.2,16.5 4.2,7.5" />,
  pill: <rect x="2.5" y="7" width="19" height="10" rx="5" />,
  tablet: <rect x="6" y="2.5" width="12" height="19" rx="3" />,
  octagon: <polygon points="8.3,3 15.7,3 21,8.3 21,15.7 15.7,21 8.3,21 3,15.7 3,8.3" />,
  pentagon: <polygon points="12,3 21,9.6 17.6,20.5 6.4,20.5 3,9.6" />,
  shield: <path d="M12 2.8 20 5.6V11c0 4.9-3.4 8.4-8 10.2C7.4 19.4 4 15.9 4 11V5.6Z" />,
  diamond: <polygon points="12,2.5 21.5,12 12,21.5 2.5,12" />,
};

function ShapeIcon({ shape }: { shape: Shape }) {
  return (
    <svg
      viewBox="0 0 24 24"
      fill="currentColor"
      stroke="currentColor"
      strokeWidth={1.4}
      strokeLinejoin="round"
      aria-hidden
    >
      {SILHOUETTES[shape]}
    </svg>
  );
}

function Swatches({
  label,
  colors,
  value,
  onPick,
  glow,
}: {
  label: string;
  colors: string[];
  value: string;
  onPick: (v: string) => void;
  glow?: boolean;
}) {
  const own = !colors.includes(value.toLowerCase());
  return (
    <div className="drow">
      <span className="drow-label">{label}</span>
      <div className="swatches" role="radiogroup" aria-label={label}>
        {colors.map((c) => (
          <button
            key={c}
            type="button"
            role="radio"
            aria-checked={value.toLowerCase() === c}
            aria-label={c}
            className={cx("swatch", value.toLowerCase() === c && "on", glow && "glow")}
            style={{ "--c": c } as CSSProperties}
            onClick={() => onPick(c)}
          />
        ))}
        <label
          className={cx("swatch custom", own && "on")}
          title="Custom colour"
          style={own ? ({ "--c": value } as CSSProperties) : undefined}
        >
          <input
            type="color"
            value={value}
            onChange={(e) => onPick(e.target.value)}
            aria-label={`Custom ${label.toLowerCase()} colour`}
          />
        </label>
      </div>
    </div>
  );
}
