"use client";

import { useState } from "react";
import type { Brand } from "@/lib/api/platform";
import { PhotoIcon } from "@/components/icons";
import { FormGrid, FormRow, TextInput } from "./form";

/**
 * A reseller's brand — the name, logo and colour its customers see on the sign-in page
 * and in the app — edited the same way from the platform panel and the reseller's own.
 */

const HEX = /^#[0-9a-f]{6}$/i;
export const isAccent = (v: string) => !v || HEX.test(v);

export function BrandFields({ brand, set }: { brand: Brand; set: (patch: Partial<Brand>) => void }) {
  return (
    <FormGrid>
      <FormRow label="App name" hint="Shown instead of this app's name to their customers.">
        <TextInput value={brand.app_name} onChange={(app_name) => set({ app_name })} maxLength={60} placeholder="Acme Agents" />
      </FormRow>
      <FormRow label="Support email">
        <TextInput
          type="email"
          value={brand.support_email}
          onChange={(support_email) => set({ support_email })}
          placeholder="help@acme.com"
        />
      </FormRow>
      <FormRow label="Logo URL" hint="A square PNG or SVG over HTTPS." wide>
        <div className="pn-logo-row">
          <LogoPreview url={brand.logo_url} name={brand.app_name} accent={brand.accent} />
          <TextInput
            mono
            type="url"
            value={brand.logo_url}
            onChange={(logo_url) => set({ logo_url })}
            placeholder="https://acme.com/logo.png"
          />
        </div>
      </FormRow>
      <FormRow label="Accent colour" hint={isAccent(brand.accent) ? "Buttons and highlights." : "A colour is #rrggbb."}>
        <span className="pn-color">
          <input
            type="color"
            aria-label="Pick the accent colour"
            value={HEX.test(brand.accent) ? brand.accent : "#8ec5ff"}
            onChange={(e) => set({ accent: e.target.value })}
          />
          <TextInput mono value={brand.accent} onChange={(accent) => set({ accent })} maxLength={7} placeholder="#8ec5ff" />
        </span>
      </FormRow>
    </FormGrid>
  );
}

/** The logo as it will appear, or the brand's initial on its accent when it won't load. */
export function LogoPreview({ url, name, accent }: { url: string; name: string; accent: string }) {
  const [failed, setFailed] = useState<string | null>(null);
  const broken = !url || failed === url;
  return (
    <span className="pn-logo" style={broken && HEX.test(accent) ? { background: accent, color: "#fff" } : undefined}>
      {!broken ? (
        // A plain <img>: an arbitrary customer URL, previewed as the browser will load it.
        // eslint-disable-next-line @next/next/no-img-element
        <img src={url} alt="" onError={() => setFailed(url)} />
      ) : name ? (
        <span>{name.trim().charAt(0).toUpperCase()}</span>
      ) : (
        <PhotoIcon />
      )}
    </span>
  );
}
