"use client";

import { useState } from "react";
import { saveResellerBrand, type Brand } from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { ErrorNotice } from "@/components/ui";
import {
  BrandFields,
  Btn,
  FormActions,
  FormGrid,
  FormRow,
  FormSection,
  LogoPreview,
  PageHead,
  Panel,
  TextInput,
  isAccent,
  useFlash,
} from "@/features/panel";
import type { ResellerCtx } from "../ResellerScreen";

/**
 * How the product looks to this reseller's customers: on the sign-in page their link
 * opens, and in the app once they're in. Commission, link code and status are the
 * platform's to set, so they aren't here.
 */
export function BrandingSection({ ctx }: { ctx: ResellerCtx }) {
  const r = ctx.home.reseller;
  const [name, setName] = useState(r.name);
  const [contact, setContact] = useState(r.contact_email);
  const [domain, setDomain] = useState(r.domain);
  const [brand, setBrand] = useState<Brand>(r.brand);
  const [invalid, setInvalid] = useState<string | null>(null);
  const [flash, setFlash] = useFlash(3000);
  const save = useAction(
    () => saveResellerBrand(ctx.id, { name: name.trim(), contact_email: contact.trim(), domain: domain.trim(), brand }),
    {
      onDone: () => {
        setFlash("Saved.");
        ctx.refreshHome();
      },
    },
  );
  const dirty =
    name !== r.name ||
    contact !== r.contact_email ||
    domain !== r.domain ||
    JSON.stringify(brand) !== JSON.stringify(r.brand);
  const locked = !ctx.owner;

  return (
    <>
      <PageHead title="Branding" sub="Your name, logo and colour, as your customers see them." />
      {locked && <p className="pn-hint">Only the reseller&apos;s owners can change the branding.</p>}
      <div className="pn-cols wide-left">
        <Panel>
          <form
            onSubmit={(e) => {
              e.preventDefault();
              const problem = !name.trim()
                ? "A name is needed."
                : !isAccent(brand.accent)
                  ? "The accent colour is #rrggbb."
                  : brand.logo_url && !brand.logo_url.startsWith("https://")
                    ? "The logo is an https:// address."
                    : null;
              setInvalid(problem);
              if (!problem) void save.run();
            }}
          >
            <fieldset className="pn-fieldset" disabled={locked}>
              <FormGrid>
                <FormRow label="Company name" hint="Shown to the platform; your app name below is what customers see.">
                  <TextInput value={name} onChange={setName} maxLength={80} />
                </FormRow>
                <FormRow label="Contact email" hint="Where the platform reaches you.">
                  <TextInput type="email" value={contact} onChange={setContact} />
                </FormRow>
                <FormRow
                  label="Custom domain"
                  hint="Point it at this server (CNAME); sign-ups there become your customers and see your brand."
                  wide
                >
                  <TextInput mono value={domain} onChange={setDomain} placeholder="agents.yourcompany.com" />
                </FormRow>
              </FormGrid>
              <FormSection title="Brand" />
              <BrandFields brand={brand} set={(patch) => setBrand((b) => ({ ...b, ...patch }))} />
            </fieldset>
            {(invalid || save.error) && <ErrorNotice>{invalid || save.error}</ErrorNotice>}
            {!locked && (
              <FormActions>
                {flash && <span className="pn-hint ok">{flash}</span>}
                <span className="pn-grow" />
                <Btn type="submit" variant="primary" pending={save.pending} disabled={!dirty}>
                  Save branding
                </Btn>
              </FormActions>
            )}
          </form>
        </Panel>
        <Panel title="Preview" sub="The top of your sign-in page.">
          <div className="pn-brand-preview" style={isAccent(brand.accent) && brand.accent ? ({ "--brand": brand.accent } as React.CSSProperties) : undefined}>
            <LogoPreview url={brand.logo_url} name={brand.app_name || name} accent={brand.accent} />
            <strong>{brand.app_name || name || "Your app"}</strong>
            <span className="pn-brand-preview-btn">Continue with email</span>
            {brand.support_email && <small>Help: {brand.support_email}</small>}
          </div>
        </Panel>
      </div>
    </>
  );
}
