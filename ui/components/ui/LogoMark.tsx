/** The product's name, wherever the app names itself (a reseller's brand replaces it). */
export const PRODUCT_NAME = "Orgbots";

/**
 * The Orgbots mark: the "o" is a bot's face, two eyes in a ring, with an antenna whose
 * tip is lit. Drawn in the theme's colours (the face is the text colour, the tip the
 * signal), so it follows light and dark and a reseller's accent. `app/icon.svg` and the
 * PNG app icons in `public/` are the same drawing with fixed colours.
 */
export function LogoMark({ className, size = 32 }: { className?: string; size?: number }) {
  return (
    <svg
      className={className}
      width={size}
      height={size}
      viewBox="0 0 32 32"
      aria-hidden="true"
      focusable="false"
    >
      <g fill="none" stroke="var(--text)" strokeLinecap="round">
        <circle cx="16" cy="18" r="10" strokeWidth="3.2" />
        <path d="M16 8V5.8" strokeWidth="2.8" />
      </g>
      <circle cx="12.4" cy="18" r="1.9" fill="var(--text)" />
      <circle cx="19.6" cy="18" r="1.9" fill="var(--text)" />
      <circle cx="16" cy="4" r="2.4" fill="var(--signal)" />
    </svg>
  );
}
