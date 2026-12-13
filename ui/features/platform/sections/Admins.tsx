"use client";

import { useState } from "react";
import { addPlatformAdmin, platformAdmins, removePlatformAdmin, type PlatformAdmin } from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { UserMinusIcon, UserPlusIcon } from "@/components/icons";
import { Btn, Cell, ConfirmDialog, DataTable, PageHead, Panel, Tag, TextInput, fmtDate } from "@/features/panel";

/**
 * Who may open this panel. Admins named in the server's settings
 * (`RUNTIME_PLATFORM_ADMINS`) are always admins and can't be removed here — that is
 * how a platform never locks out the person who runs it.
 */
export function AdminsSection() {
  const res = useResource(platformAdmins);
  const [latest, setLatest] = useState<PlatformAdmin[] | null>(null);
  const admins = latest ?? res.data?.admins;
  const [email, setEmail] = useState("");
  const [removing, setRemoving] = useState<string | null>(null);
  const add = useAction(() => addPlatformAdmin(email.trim()), {
    onDone: (r) => {
      setLatest(r.admins);
      setEmail("");
    },
  });
  const remove = useAction((who: string) => removePlatformAdmin(who), {
    onDone: (r) => {
      setLatest(r.admins);
      setRemoving(null);
    },
  });
  return (
    <>
      <PageHead title="Admins" sub="People who can open this panel. They have full control of the platform." />
      <Panel flush>
        <DataTable
          rows={admins}
          rowKey={(a) => a.email}
          error={res.error}
          loading={res.loading}
          columns={[
            {
              key: "email",
              label: "Admin",
              render: (a) => <Cell main={a.email} sub={a.removable ? `Added by ${a.added_by || "—"}` : undefined} />,
            },
            {
              key: "source",
              label: "Source",
              render: (a) =>
                a.removable ? <Tag tone="faint">Added here</Tag> : <Tag tone="neutral" title="RUNTIME_PLATFORM_ADMINS">From server settings</Tag>,
            },
            { key: "since", label: "Since", wide: true, render: (a) => fmtDate(a.created_at) },
            {
              key: "x",
              label: "",
              align: "right",
              render: (a) =>
                a.removable && (
                  <Btn small variant="ghost" icon={UserMinusIcon} onClick={() => setRemoving(a.email)}>
                    Remove
                  </Btn>
                ),
            },
          ]}
        />
        <form
          className="pn-inline-form padded"
          onSubmit={(e) => {
            e.preventDefault();
            if (email.trim()) void add.run();
          }}
        >
          <TextInput type="email" value={email} onChange={setEmail} placeholder="person@example.com" aria-label="Email of the new admin" />
          <Btn type="submit" variant="primary" icon={UserPlusIcon} pending={add.pending} disabled={!email.trim()}>
            Add admin
          </Btn>
        </form>
        {add.error && (
          <div className="pn-card-pad">
            <ErrorNotice>{add.error}</ErrorNotice>
          </div>
        )}
      </Panel>
      <ConfirmDialog
        open={removing !== null}
        title={`Remove ${removing}?`}
        confirmLabel="Remove admin"
        danger
        pending={remove.pending}
        error={remove.error}
        onConfirm={() => removing && void remove.run(removing)}
        onClose={() => (setRemoving(null), remove.reset())}
      >
        They lose access to this panel at once. Their own organization is untouched.
      </ConfirmDialog>
    </>
  );
}
