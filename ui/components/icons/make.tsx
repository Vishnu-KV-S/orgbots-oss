import type { Icon, IconWeight } from "@phosphor-icons/react";
import { forwardRef, type SVGProps } from "react";

/**
 * The app's icons are Phosphor's, drawn through this one wrapper so every screen asks
 * for an icon by what it means (`PlusIcon`, `TrashIcon`) and never by the pack's own
 * name. Changing the pack, or its weight, is then a change to `components/icons` and
 * nothing else.
 *
 * Each icon carries the `data-slot="icon"` that `styles/base.css` sizes icons by (a
 * touch larger than the text beside it), takes the text colour, and is hidden from
 * screen readers unless given a `title` or label — the button around it says what it
 * does.
 */
export type IconProps = SVGProps<SVGSVGElement> & { title?: string };

export function make(Glyph: Icon, weight: IconWeight, name: string) {
  const C = forwardRef<SVGSVGElement, IconProps>(function AppIcon({ title, ...props }, ref) {
    const labelled = Boolean(title || props["aria-label"]);
    return (
      <Glyph
        ref={ref}
        weight={weight}
        data-slot="icon"
        aria-hidden={labelled ? undefined : true}
        focusable="false"
        alt={title}
        {...(props as object)}
      />
    );
  });
  C.displayName = name;
  return C;
}
