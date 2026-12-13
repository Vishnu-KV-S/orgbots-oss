"use client";

import { useCallback, useState } from "react";
import { ErrorNotice } from "@/components/ui";
import {
  type Bot,
  type BotTemplate,
  type TemplateLink,
  type TemplatePreview,
  exportTemplate,
  importTemplate,
  listTemplateLinks,
  makeTemplateLink,
  previewTemplate,
  publishTemplate,
  revokeTemplateLink,
} from "@/lib/api/bots";
import { useAction } from "@/lib/hooks/useAction";
import { useResource } from "@/lib/hooks/useResource";
import { PlanError } from "@/features/billing";
import { copyText } from "../lib/clipboard";
import { MAIN_SHELVES, SHELVES } from "../lib/templates";
import { Avatar } from "./Avatar";
import { type KitChoices, KitReview, NO_CHOICES } from "./KitReview";

/**
 * Bot templates: a bot's setup as a file or a link, and the review before a bot is made
 * from one. What travels is the setup — profile, look, brief, approval rules, routines,
 * its own skills, Auto Review — never what the bot learned or was given. The review
 * shows all of it (`KitReview`); the template's "allow" rules are only kept if the
 * person ticks the box, its routines arrive paused, and its skills arrive as drafts
 * (`domain/templates.py` enforces all three on the server).
 */

const MAX_FILE_BYTES = 512 * 1024;

export function templateLink(token: string): string {
  return `${window.location.origin}/?template=${encodeURIComponent(token)}`;
}

/** A template file the person picked, checked by the server. */
export async function readTemplateFile(file: File): Promise<TemplatePreview> {
  if (file.size > MAX_FILE_BYTES) throw new Error("That file is too big to be an agent template.");
  let parsed: unknown;
  try {
    parsed = JSON.parse(await file.text());
  } catch {
    throw new Error("That file isn't an agent template — it isn't JSON.");
  }
  return previewTemplate(parsed);
}

function download(name: string, template: BotTemplate) {
  const blob = new Blob([JSON.stringify(template, null, 2) + "\n"], { type: "application/json" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1_000);
}

export function ShareSection({ bot }: { bot: Bot }) {
  const fetcher = useCallback((signal: AbortSignal) => listTemplateLinks(bot.id, signal), [bot.id]);
  const links = useResource(fetcher);
  const [copied, setCopied] = useState<string | null>(null);
  const copy = async (link: TemplateLink) => {
    try {
      if (await copyText(templateLink(link.token))) setCopied(link.id);
    } catch {
      /* the link is in the field to copy by hand */
    }
  };
  const save = useAction(() => exportTemplate(bot.id), {
    onDone: ({ template, file_name }) => download(file_name, template),
  });
  const make = useAction(() => makeTemplateLink(bot.id), {
    onDone: (link) => {
      links.refresh();
      void copy(link);
    },
  });
  const revoke = useAction((id: string) => revokeTemplateLink(bot.id, id), {
    onDone: links.refresh,
  });
  const list = links.data?.links ?? [];
  const error = save.error || make.error || revoke.error || links.error;

  return (
    <section className="dsec">
      <h3>Share as a template</h3>
      <p className="screen-help" style={{ marginTop: 0 }}>
        Let someone start their own {bot.name} with its profile, look, brief, approval rules and
        routines. Its memories, conversations, saved sign-ins, files and connected apps are never
        shared. Whoever imports it decides whether to keep its “allow” rules, and its routines
        arrive paused.
      </p>
      <div className="control-row">
        <button
          type="button"
          className="pbtn"
          disabled={save.pending}
          onClick={() => void save.run()}
        >
          Save as a file
        </button>
        <button
          type="button"
          className="pbtn"
          disabled={make.pending}
          onClick={() => void make.run()}
        >
          {make.pending ? "Making…" : "Make a link"}
        </button>
      </div>
      {list.map((link) => (
        <div key={link.id} className="share-link">
          <input
            className="input"
            readOnly
            aria-label="Template link"
            value={templateLink(link.token)}
            onFocus={(e) => e.currentTarget.select()}
          />
          <button type="button" className="pbtn" onClick={() => void copy(link)}>
            {copied === link.id ? "Copied" : "Copy"}
          </button>
          <button
            type="button"
            className="pbtn danger"
            disabled={revoke.pending}
            onClick={() => void revoke.run(link.id)}
          >
            Turn off
          </button>
          <div className="routine-meta">
            Made {new Date(link.created_at).toLocaleString()} · used{" "}
            {link.uses === 1 ? "once" : `${link.uses} times`}
          </div>
        </div>
      ))}
      {list.length > 0 && (
        <p className="screen-help">
          A link shares {bot.name} as it was when you made it, so later changes aren&apos;t in it.
          Anyone with the link can read the brief and rules.
        </p>
      )}
      {error && <ErrorNotice>{error}</ErrorNotice>}
    </section>
  );
}

/** What a template will make, and the button that makes it. */
export function TemplateReview({
  preview,
  source,
  onCreated,
  onCancel,
  cancelLabel = "Cancel",
  projectId,
}: {
  preview: TemplatePreview;
  source: { template: BotTemplate } | { token: string };
  onCreated: (bot: Bot) => void;
  onCancel: () => void;
  cancelLabel?: string;
  /** Make it a project agent in this project; without one it is a main agent. */
  projectId?: string | null;
}) {
  const t = preview.template;
  const { plan } = preview;
  const [name, setName] = useState(t.name);
  const [choices, setChoices] = useState<KitChoices>(NO_CHOICES);
  const create = useAction(
    () =>
      importTemplate(source, {
        name: name.trim(),
        keep_allows: choices.keepAllows,
        leave_out: choices.leaveOut,
        level: projectId ? "project" : "main",
        ...(projectId ? { project_id: projectId } : {}),
      }),
    { onDone: onCreated },
  );
  const brief = t.brief;

  return (
    <div className="form template-review">
      <div className="template-head">
        <Avatar appearance={t.appearance ?? undefined} bot={{ id: t.name }} size={56} live />
        <label className="grow">
          Name
          <input value={name} maxLength={80} onChange={(e) => setName(e.target.value)} />
        </label>
      </div>
      {(t.label || t.description) && (
        <p className="template-desc">
          {t.label && <strong>{t.label}. </strong>}
          {t.description}
        </p>
      )}

      <div className="template-part">
        <h4>Brief</h4>
        {brief.mission ? <p>{brief.mission}</p> : <p className="muted">No mission written.</p>}
        {brief.duties.length > 0 && (
          <ul>
            {brief.duties.map((d) => (
              <li key={d}>{d}</li>
            ))}
          </ul>
        )}
        {brief.boundaries.length > 0 && (
          <>
            <div className="muted">Never:</div>
            <ul>
              {brief.boundaries.map((b) => (
                <li key={b}>{b}</li>
              ))}
            </ul>
          </>
        )}
        {brief.style && <p className="muted">Style: {brief.style}</p>}
        {brief.escalation && <p className="muted">Asks: {brief.escalation}</p>}
        {brief.notes && <p className="muted template-notes">{brief.notes}</p>}
      </div>

      <div className="template-kit">
        <KitReview preview={preview} choices={choices} onChange={setChoices} />
        {plan.rules.length === 0 && plan.allows.length === 0 && !t.auto_review && (
          <p className="muted">No approval rules: it asks before anything consequential.</p>
        )}
      </div>

      <PlanError error={create.error} status={create.status} />
      <div className="form-actions">
        <button type="button" className="pbtn" onClick={onCancel}>
          {cancelLabel}
        </button>
        <button
          type="button"
          className="pbtn primary"
          disabled={!name.trim() || create.pending}
          onClick={() => void create.run()}
        >
          {create.pending ? "Creating…" : "Create agent"}
        </button>
      </div>
    </div>
  );
}

/**
 * Put this agent in the organization's gallery, so anyone can start one like it. A
 * snapshot of its setup, like a template file — never what it learned or was given —
 * and its helpers come too. An admin's publish goes straight in; anyone else's waits for
 * an admin to read it and approve it.
 */
export function PublishSection({ bot }: { bot: Bot }) {
  const shelves = bot.kind === "main" ? MAIN_SHELVES : SHELVES;
  const [shelf, setShelf] = useState(bot.kind === "main" ? "command" : "work");
  const [blurb, setBlurb] = useState("");
  const publish = useAction(() => publishTemplate(bot.id, { category: shelf, blurb: blurb.trim() }));
  if (bot.parent_bot_id) return null;
  const done = publish.result;
  return (
    <section className="dsec">
      <h3>Publish to the gallery</h3>
      <p className="screen-help" style={{ marginTop: 0 }}>
        Let anyone in your organization start an agent like {bot.name} from New agent: its
        brief, look, approval rules, routines, its own skills and its helpers. Never its
        memories, conversations, sign-ins or files. An admin approves it before others see it.
      </p>
      <div className="form publish-form">
        <div className="form-row">
          <label>
            Shelf
            <select value={shelf} onChange={(e) => setShelf(e.target.value)}>
              {shelves.map((s) => (
                <option key={s.id} value={s.id}>
                  {s.label}
                </option>
              ))}
            </select>
          </label>
          <label className="grow">
            <span>
              One line for its card <small>— its description if empty</small>
            </span>
            <input
              value={blurb}
              maxLength={120}
              placeholder={bot.description || "What it does, in a line"}
              onChange={(e) => setBlurb(e.target.value)}
            />
          </label>
        </div>
        <div className="control-row">
          <button
            type="button"
            className="pbtn"
            disabled={publish.pending}
            onClick={() => void publish.run()}
          >
            {publish.pending ? "Publishing…" : done ? "Publish again" : "Publish"}
          </button>
          {done && (
            <span className="muted" style={{ fontSize: 12 }}>
              {done.status === "published"
                ? `In the gallery as ${done.name}${done.category === "teams" ? ", on the Teams shelf with its helpers" : ""}.`
                : "Sent for an admin's approval. It shows in your gallery as waiting until then."}
            </span>
          )}
        </div>
      </div>
      {publish.error && <ErrorNotice>{publish.error}</ErrorNotice>}
    </section>
  );
}
