"use client";

import { useState } from "react";
import { broadcastNotification, platformOrganizations } from "@/lib/api/platform";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { ErrorNotice } from "@/components/ui";
import { MegaphoneIcon } from "@/components/icons";
import {
  Btn,
  ConfirmDialog,
  FormGrid,
  FormRow,
  PageHead,
  Panel,
  Select,
  TextArea,
  TextInput,
  Toggle,
} from "@/features/panel";

/**
 * A notification from the platform to its people: everyone with the app or browser
 * notifications on, or one organization's. It goes out through the same outbox a bot's
 * notes do, so it lands as any other notification, and the audit log keeps who sent
 * what and how far it went.
 */
export function BroadcastSection() {
  const orgs = useResource(() => platformOrganizations());
  const [title, setTitle] = useState("");
  const [body, setBody] = useState("");
  const [audience, setAudience] = useState<string>("all");
  const [promotional, setPromotional] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [sent, setSent] = useState<string | null>(null);
  const ready = title.trim().length > 0 && body.trim().length > 0;
  const target = audience === "all" ? undefined : audience;
  const targetName =
    target === undefined ? "everyone" : (orgs.data?.organizations.find((o) => o.id === target)?.name ?? "that organization");
  const send = useAction(() => broadcastNotification(title.trim(), body.trim(), target, promotional), {
    onDone: (r) => {
      setConfirming(false);
      setSent(
        r.devices === 0
          ? promotional
            ? "Nobody has opted in to announcements and offers yet, so it went nowhere."
            : "Nobody has notifications on yet, so it went nowhere."
          : `Sent to ${r.devices} device${r.devices === 1 ? "" : "s"} in ${r.organizations} organization${r.organizations === 1 ? "" : "s"}.`,
      );
      setTitle("");
      setBody("");
    },
  });
  return (
    <>
      <PageHead
        title="Broadcast"
        sub="A notification to everyone on the platform, or to one organization, on their phones and browsers."
      />
      <Panel>
        <FormGrid>
          <FormRow label="Title" hint={`${title.length}/120`}>
            <TextInput value={title} onChange={(v) => setTitle(v.slice(0, 120))} placeholder="Scheduled maintenance" />
          </FormRow>
          <FormRow label="Who gets it">
            <Select
              value={audience}
              onChange={setAudience}
              options={[
                { value: "all", label: "Everyone on the platform" },
                ...(orgs.data?.organizations ?? []).map((o) => ({ value: o.id, label: o.name })),
              ]}
            />
          </FormRow>
          <FormRow
            label="Kind"
            wide
            hint={
              promotional
                ? "Offers, upgrades, marketing: sent only to people who turned on Announcements and offers in the app (Apple requires this opt-in)."
                : "A service notice — maintenance, outages, security, changes to the product. Sent to everyone with notifications on."
            }
          >
            <Toggle checked={promotional} onChange={setPromotional} label="Promotional" />
          </FormRow>
          <FormRow label="Message" wide hint={`${body.length}/300 · shown in full on the notification`}>
            <TextArea
              value={body}
              onChange={(v) => setBody(v.slice(0, 300))}
              rows={4}
              placeholder="Orgbots will be down for about 10 minutes at 2am UTC for an update."
            />
          </FormRow>
        </FormGrid>
        <div className="pn-card-pad">
          <Btn
            variant="primary"
            icon={MegaphoneIcon}
            disabled={!ready}
            onClick={() => {
              setSent(null);
              setConfirming(true);
            }}
          >
            Send notification
          </Btn>
          {sent && <p className="pn-field-hint">{sent}</p>}
          {orgs.error && <ErrorNotice>{orgs.error}</ErrorNotice>}
        </div>
      </Panel>
      <ConfirmDialog
        open={confirming}
        title={`Notify ${targetName}?`}
        confirmLabel="Send now"
        pending={send.pending}
        error={send.error}
        onConfirm={() => void send.run()}
        onClose={() => (setConfirming(false), send.reset())}
      >
        “{title.trim()}” goes to {target === undefined ? "every person on the platform" : `every person in ${targetName}`} who has
        {promotional ? " opted in to announcements and offers" : " notifications on"}. It can’t be taken back once sent.
      </ConfirmDialog>
    </>
  );
}
