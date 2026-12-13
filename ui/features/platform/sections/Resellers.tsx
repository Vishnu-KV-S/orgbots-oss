"use client";

import Link from "next/link";
import { useState } from "react";
import {
  addReseller,
  addResellerStaff,
  deleteReseller,
  platformResellers,
  removeResellerStaff,
  saveReseller,
  type Brand,
  type Reseller,
} from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { ArrowTopRightOnSquareIcon, PlusIcon, TrashIcon, UserMinusIcon, UserPlusIcon } from "@/components/icons";
import {
  BrandFields,
  Btn,
  Cell,
  ConfirmDialog,
  DataTable,
  DetailBlock,
  Drawer,
  FormActions,
  FormGrid,
  FormRow,
  FormSection,
  LogoPreview,
  PageHead,
  Panel,
  Segmented,
  Select,
  Tag,
  TextArea,
  TextInput,
  fmtDate,
  isAccent,
  statusTone,
  useFlash,
  type Column,
} from "@/features/panel";

/**
 * Resellers: partners who sell the platform under their own brand, from their own
 * sign-up link, for a share of what their customers pay. Each has a panel of its own
 * (`/reseller/<id>`), which the platform admin can open too.
 */

type Draft = {
  name: string;
  code: string;
  contact_email: string;
  domain: string;
  commission: string;
  status: Reseller["status"];
  notes: string;
  brand: Brand;
};

const EMPTY_BRAND: Brand = { app_name: "", logo_url: "", accent: "", support_email: "" };

function toDraft(r: Reseller | null): Draft {
  return {
    name: r?.name ?? "",
    code: r?.code ?? "",
    contact_email: r?.contact_email ?? "",
    domain: r?.domain ?? "",
    commission: String(r?.commission_pct ?? 20),
    status: r?.status ?? "active",
    notes: r?.notes ?? "",
    brand: { ...EMPTY_BRAND, ...(r?.brand ?? {}) },
  };
}

const COLUMNS: Column<Reseller>[] = [
  {
    key: "name",
    label: "Reseller",
    render: (r) => (
      <span className="pn-inline">
        <LogoPreview url={r.brand.logo_url} name={r.brand.app_name || r.name} accent={r.brand.accent} />
        <Cell main={r.name} sub={r.brand.app_name && r.brand.app_name !== r.name ? `sells as ${r.brand.app_name}` : r.contact_email || undefined} />
      </span>
    ),
  },
  { key: "code", label: "Link code", render: (r) => <code className="pn-mono">{r.code}</code> },
  { key: "commission", label: "Commission", align: "right", render: (r) => `${r.commission_pct}%` },
  { key: "status", label: "Status", render: (r) => <Tag tone={statusTone(r.status)}>{r.status}</Tag> },
  { key: "staff", label: "Staff", align: "right", wide: true, render: (r) => r.staff?.length ?? 0 },
  { key: "domain", label: "Domain", wide: true, render: (r) => r.domain || <span className="pn-faint">—</span> },
  { key: "created", label: "Added", wide: true, render: (r) => fmtDate(r.created_at) },
];

export function ResellersSection() {
  const list = useResource(platformResellers);
  const [editing, setEditing] = useState<string | "new" | null>(null);
  const [flash, setFlash] = useFlash(4000);
  const current = editing && editing !== "new" ? list.data?.resellers.find((r) => r.id === editing) ?? null : null;
  return (
    <>
      <PageHead
        title="Resellers"
        sub="Partners who sell under their own brand for a commission."
        actions={
          <Btn variant="primary" icon={PlusIcon} onClick={() => setEditing("new")}>
            New reseller
          </Btn>
        }
      />
      {flash && <p className="pn-notice-bar">{flash}</p>}
      <Panel flush>
        <DataTable
          rows={list.data?.resellers}
          columns={COLUMNS}
          rowKey={(r) => r.id}
          onOpen={(r) => setEditing(r.id)}
          selected={editing}
          error={list.error}
          loading={list.loading}
          empty="No resellers yet. Add one to give a partner a sign-up link and a panel of their own."
        />
      </Panel>
      {editing && (editing === "new" || current) && (
        <ResellerEditor
          key={editing}
          reseller={current}
          onClose={() => setEditing(null)}
          onSaved={(r, created) => {
            list.refresh();
            if (created) setEditing(r.id);
            setFlash(created ? `Added ${r.name}.` : `Saved ${r.name}.`);
          }}
          onDeleted={(name) => {
            setEditing(null);
            list.refresh();
            setFlash(`Deleted ${name}.`);
          }}
          onStaffChanged={list.refresh}
        />
      )}
    </>
  );
}

function ResellerEditor({
  reseller,
  onClose,
  onSaved,
  onDeleted,
  onStaffChanged,
}: {
  reseller: Reseller | null;
  onClose: () => void;
  onSaved: (r: Reseller, created: boolean) => void;
  onDeleted: (name: string) => void;
  onStaffChanged: () => void;
}) {
  const [draft, setDraft] = useState<Draft>(() => toDraft(reseller));
  const set = (patch: Partial<Draft>) => setDraft((d) => ({ ...d, ...patch }));
  const [invalid, setInvalid] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const save = useAction(
    () => {
      const body: Partial<Reseller> = {
        name: draft.name.trim(),
        code: draft.code.trim().toLowerCase(),
        contact_email: draft.contact_email.trim(),
        domain: draft.domain.trim(),
        commission_pct: Number(draft.commission),
        status: draft.status,
        notes: draft.notes,
        brand: draft.brand,
      };
      return reseller ? saveReseller(reseller.id, body) : addReseller(body);
    },
    { onDone: (r) => onSaved(r, !reseller) },
  );
  const remove = useAction(() => deleteReseller(reseller!.id), {
    onDone: () => onDeleted(reseller!.name),
  });

  const submit = () => {
    const pct = Number(draft.commission);
    const problem = !draft.name.trim()
      ? "A reseller needs a name."
      : !/^[a-z0-9-]{1,40}$/i.test(draft.code.trim())
        ? "The link code is letters, digits and dashes, up to 40."
        : !Number.isInteger(pct) || pct < 0 || pct > 100
          ? "Commission is a whole percent from 0 to 100."
          : !isAccent(draft.brand.accent)
            ? "The accent colour is #rrggbb."
            : draft.brand.logo_url && !draft.brand.logo_url.startsWith("https://")
              ? "The logo is an https:// address."
              : null;
    setInvalid(problem);
    if (!problem) void save.run();
  };

  return (
    <Drawer
      open
      onClose={onClose}
      title={reseller ? reseller.name : "New reseller"}
      sub={
        reseller ? (
          <span className="pn-inline">
            <Tag tone={statusTone(reseller.status)}>{reseller.status}</Tag>
            <span>Sign-up link: <code className="pn-mono">/signin?ref={reseller.code}</code></span>
          </span>
        ) : (
          "If you give a contact email, that person becomes the reseller's first owner."
        )
      }
      actions={
        reseller && (
          <Link className="pn-btn" href={`/reseller/${reseller.id}`} target="_blank">
            <ArrowTopRightOnSquareIcon />
            Open their panel
          </Link>
        )
      }
    >
      <form
        onSubmit={(e) => {
          e.preventDefault();
          submit();
        }}
      >
        <FormGrid>
          <FormRow label="Name">
            <TextInput value={draft.name} onChange={(name) => set({ name })} maxLength={80} placeholder="Acme Partners" />
          </FormRow>
          <FormRow label="Link code" hint={`Their sign-up link: /signin?ref=${draft.code.trim().toLowerCase() || "code"}`}>
            <TextInput mono value={draft.code} onChange={(code) => set({ code })} maxLength={40} placeholder="acme" />
          </FormRow>
          <FormRow label="Contact email">
            <TextInput type="email" value={draft.contact_email} onChange={(contact_email) => set({ contact_email })} placeholder="partner@acme.com" />
          </FormRow>
          <FormRow label="Custom domain" hint="Sign-ups on this host become their customers.">
            <TextInput mono value={draft.domain} onChange={(domain) => set({ domain })} placeholder="agents.acme.com" />
          </FormRow>
          <FormRow label="Commission %" hint="Their share of each payment, fixed when it's paid.">
            <TextInput value={draft.commission} onChange={(commission) => set({ commission })} inputMode="numeric" />
          </FormRow>
          <FormRow label="Status">
            <Segmented
              label="Status"
              value={draft.status}
              onChange={(status) => set({ status })}
              options={[
                { value: "active", label: "Active" },
                { value: "suspended", label: "Suspended" },
              ]}
            />
          </FormRow>
          <FormRow label="Notes" hint="Only platform admins see these." wide>
            <TextArea value={draft.notes} onChange={(notes) => set({ notes })} rows={3} />
          </FormRow>
        </FormGrid>
        <FormSection title="Brand" sub="What their customers see." />
        <BrandFields brand={draft.brand} set={(patch) => set({ brand: { ...draft.brand, ...patch } })} />
        {(invalid || save.error) && <ErrorNotice>{invalid || save.error}</ErrorNotice>}
        <FormActions>
          {reseller && (
            <Btn variant="danger" icon={TrashIcon} onClick={() => setConfirmDelete(true)}>
              Delete
            </Btn>
          )}
          <span className="pn-grow" />
          <Btn variant="ghost" onClick={onClose}>
            Close
          </Btn>
          <Btn type="submit" variant="primary" pending={save.pending}>
            {reseller ? "Save" : "Add reseller"}
          </Btn>
        </FormActions>
      </form>
      {reseller && <StaffBlock reseller={reseller} onChanged={onStaffChanged} />}
      <ConfirmDialog
        open={confirmDelete}
        title={`Delete ${reseller?.name}?`}
        confirmLabel="Delete reseller"
        danger
        pending={remove.pending}
        error={remove.error}
        onConfirm={() => void remove.run()}
        onClose={() => (setConfirmDelete(false), remove.reset())}
      >
        Their customers stay and become the platform&apos;s own; anyone on one of their plans moves to
        the platform plan it resold. Their plans, staff and sign-up link are removed, and their past
        payments are no longer credited to them.
      </ConfirmDialog>
    </Drawer>
  );
}

/** Who may open this reseller's panel. Owners can also change its plans and team. */
function StaffBlock({ reseller, onChanged }: { reseller: Reseller; onChanged: () => void }) {
  const [staff, setStaff] = useState(reseller.staff ?? []);
  const [email, setEmail] = useState("");
  const [role, setRole] = useState<"owner" | "staff">("staff");
  const add = useAction(() => addResellerStaff(reseller.id, email.trim(), role), {
    onDone: (r) => {
      setStaff(r.staff as typeof staff);
      setEmail("");
      onChanged();
    },
  });
  const remove = useAction((who: string) => removeResellerStaff(reseller.id, who), {
    onDone: (r) => {
      setStaff(r.staff as typeof staff);
      onChanged();
    },
  });
  return (
    <DetailBlock title={`Staff (${staff.length})`}>
      <DataTable
        rows={staff}
        rowKey={(s) => s.email}
        columns={[
          { key: "email", label: "Email", render: (s) => s.email },
          { key: "role", label: "Role", render: (s) => <Tag tone={s.role === "owner" ? "ok" : "faint"}>{s.role}</Tag> },
          {
            key: "x",
            label: "",
            align: "right",
            render: (s) => (
              <Btn
                small
                variant="ghost"
                icon={UserMinusIcon}
                title={`Remove ${s.email}`}
                disabled={remove.pending}
                onClick={() => void remove.run(s.email)}
              />
            ),
          },
        ]}
        empty="Nobody yet. Add an owner so someone can run their panel."
      />
      <form
        className="pn-inline-form"
        onSubmit={(e) => {
          e.preventDefault();
          if (email.trim()) void add.run();
        }}
      >
        <TextInput type="email" value={email} onChange={setEmail} placeholder="person@acme.com" aria-label="Email to add" />
        <Select
          value={role}
          onChange={setRole}
          options={[
            { value: "staff", label: "Staff" },
            { value: "owner", label: "Owner" },
          ]}
        />
        <Btn type="submit" icon={UserPlusIcon} pending={add.pending} disabled={!email.trim()}>
          Add
        </Btn>
      </form>
      {(add.error || remove.error) && <ErrorNotice>{add.error || remove.error}</ErrorNotice>}
    </DetailBlock>
  );
}
