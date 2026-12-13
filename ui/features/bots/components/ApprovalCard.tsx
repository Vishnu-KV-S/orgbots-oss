"use client";

import { ArrowRightIcon, GlobeAltIcon, ShieldCheckIcon } from "@/components/icons";
import { useState } from "react";
import type { BotMessage } from "@/lib/api/bots";
import { cx } from "@/lib/cx";
import { ACTION_ICON, describeAction } from "../lib/text";
import { Screenshot } from "./Screenshot";
import { ShortUrl } from "./ShortUrl";

const DECIDED: Record<string, string> = {
  once: "Allowed once",
  always: "Always allowed",
  deny: "Denied",
};

/**
 * The bot wants to do something consequential and is waiting.
 *
 * The card shows the operation and its real inputs — the URL, the element, the
 * text that will be typed (dots for a secret) — built by the runtime from the
 * action itself, not from the bot's description of it. What the title already says
 * is not repeated below it, and addresses are shortened (the full one is copyable).
 * The bot's reasoning is shown underneath as what it is: the bot's account of why.
 *
 * The decision itself is made in the composer, which turns into the choice while
 * the card is live (`Dock`); the card is the detail behind it.
 */
export function ApprovalCard({
  botId,
  message,
  live,
  decision,
}: {
  botId: string;
  message: BotMessage;
  live: boolean;
  decision: string | null;
}) {
  const action = message.payload.action;
  const title = describeAction(action);
  const Icon = ACTION_ICON[action?.type ?? ""] ?? ShieldCheckIcon;
  const typed = action?.text !== undefined && !title.includes(action.text) ? action.text : "";
  const extra =
    action?.element_label && !title.includes(action.element_label) ? action.element_label : "";

  return (
    <div id={`card-${message.id}`} className={cx("approval", !live && "decided")}>
      <div className="approval-head">
        <span className="approval-icon">
          <Icon />
        </span>
        <div className="approval-body">
          <div className="approval-kicker">
            {live ? "Needs your OK" : decision ? DECIDED[decision] : "No longer pending"}
          </div>
          <div className="approval-what">{title}</div>
          {extra && <div className="approval-line">{extra}</div>}
          {typed && <div className="approval-line mono">{typed}</div>}
          {action?.replaces && (
            <div className="approval-line">
              <span className="approval-page">Replaces</span>
              <span className="mono">“{action.replaces}”</span>
            </div>
          )}
          {action?.url && (
            <div className="approval-line">
              <ArrowRightIcon className="approval-line-ico" />
              <ShortUrl url={action.url} />
            </div>
          )}
          {action?.page_url && (
            <div className="approval-line">
              <GlobeAltIcon className="approval-line-ico" />
              {action.page_title && <span className="approval-page">{action.page_title}</span>}
              <ShortUrl url={action.page_url} className="approval-url" />
            </div>
          )}
        </div>
      </div>
      {live && (
        <div className="approval-rest">
          {message.payload.screenshot_id && (
            <Screenshot
              botId={botId}
              screenshotId={message.payload.screenshot_id}
              caption="The page this action would happen on"
            />
          )}
          {message.payload.reason && (
            <div className="approval-why">
              <span>Why</span> {capitalize(message.payload.reason)}
            </div>
          )}
          {message.content && <Thought text={message.content} />}
        </div>
      )}
    </div>
  );
}

/** The bot's own account of why, folded to two lines: it can run long, and the
 * action above is what is being approved. */
function Thought({ text }: { text: string }) {
  const [open, setOpen] = useState(false);
  return (
    <button
      type="button"
      className={cx("approval-thought", open && "open")}
      title={open ? "Show less" : "Show the bot's full reasoning"}
      onClick={() => setOpen((o) => !o)}
    >
      “{text}”
    </button>
  );
}

function capitalize(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1);
}
