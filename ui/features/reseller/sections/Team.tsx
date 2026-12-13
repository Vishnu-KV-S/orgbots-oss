"use client";

import { useCallback, useState } from "react";
import { addStaff, removeStaff, resellerStaff } from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { UserMinusIcon, UserPlusIcon } from "@/components/icons";
import { Btn, ConfirmDialog, DataTable, PageHead, Panel, Select, Tag, TextInput, fmtDate } from "@/features/panel";
import type { ResellerCtx } from "../ResellerScreen";

type Staff = { email: string; role: string; created_at: string };

/**
 * Who may open this panel. Staff see and act on customers; owners also change plans,
 * branding and this list. People sign in with the email added here.
 */
export function TeamSection({ ctx }: { ctx: ResellerCtx }) {
  const res = useResource(useCallback(() => resellerStaff(ctx.id), [ctx.id]));
  const [latest, setLatest] = useState<Staff[] | null>(null);
  const staff = latest ?? res.data?.staff;
  const [email, setEmail] = useState("");
  const [role, setRole] = useState<"owner" | "staff">("staff");
  const [removing, setRemoving] = useState<string | null>(null);
  const add = useAction(() => addStaff(ctx.id, email.trim(), role), {
    onDone: (r) => {
      setLatest(r.staff);
      setEmail("");
    },
  });
  const remove = useAction((who: string) => removeStaff(ctx.id, who), {
    onDone: (r) => {
      setLatest(r.staff);
      setRemoving(null);
    },
  });
  return (
    <>
      <PageHead title="Team" sub="People who can open this panel." />
      {!ctx.owner && <p className="pn-hint">Only owners can add or remove people.</p>}
      <Panel flush>
        <DataTable
          rows={staff}
          rowKey={(s) => s.email}
          error={res.error}
          loading={res.loading}
          columns={[
            { key: "email", label: "Email", render: (s) => s.email },
            {
              key: "role",
              label: "Role",
              render: (s) => <Tag tone={s.role === "owner" ? "ok" : "faint"}>{s.role}</Tag>,
            },
            { key: "since", label: "Added", wide: true, render: (s) => fmtDate(s.created_at) },
            {
              key: "x",
              label: "",
              align: "right",
              render: (s) =>
                ctx.owner && (
                  <Btn small variant="ghost" icon={UserMinusIcon} onClick={() => setRemoving(s.email)}>
                    Remove
                  </Btn>
                ),
            },
          ]}
          empty="Nobody yet."
        />
        {ctx.owner && (
          <form
            className="pn-inline-form padded"
            onSubmit={(e) => {
              e.preventDefault();
              if (email.trim()) void add.run();
            }}
          >
            <TextInput type="email" value={email} onChange={setEmail} placeholder="person@yourcompany.com" aria-label="Email to add" />
            <Select
              value={role}
              onChange={setRole}
              options={[
                { value: "staff", label: "Staff" },
                { value: "owner", label: "Owner" },
              ]}
            />
            <Btn type="submit" variant="primary" icon={UserPlusIcon} pending={add.pending} disabled={!email.trim()}>
              Add
            </Btn>
          </form>
        )}
        {add.error && (
          <div className="pn-card-pad">
            <ErrorNotice>{add.error}</ErrorNotice>
          </div>
        )}
      </Panel>
      <ConfirmDialog
        open={removing !== null}
        title={`Remove ${removing}?`}
        confirmLabel="Remove"
        danger
        pending={remove.pending}
        error={remove.error}
        onConfirm={() => removing && void remove.run(removing)}
        onClose={() => (setRemoving(null), remove.reset())}
      >
        They lose access to this panel at once.
      </ConfirmDialog>
    </>
  );
}
