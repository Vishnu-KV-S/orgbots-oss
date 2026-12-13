"use client";

import { useState } from "react";
import { savedScreenshotUrl } from "@/lib/api/bots";
import { cx } from "@/lib/cx";
import { ImageViewer } from "./ImageViewer";

/**
 * A picture of the bot's screen, kept by the run at a moment that mattered — an
 * approval, a sign-in, a CAPTCHA, a look, or a reply the bot chose to illustrate.
 *
 * Masked like everything a bot sees: password, code and saved-login fields are grey
 * boxes. A thumbnail in the conversation; click to open it in the viewer. Pictures age out
 * (each bot keeps its most recent ones), so a missing one says so instead of
 * leaving a broken image.
 */
export function Screenshot({
  botId,
  screenshotId,
  caption,
  size = "md",
}: {
  botId: string;
  screenshotId: string;
  caption?: string;
  size?: "sm" | "md";
}) {
  const [open, setOpen] = useState(false);
  const [gone, setGone] = useState(false);
  const src = savedScreenshotUrl(botId, screenshotId);
  const alt = caption ? `Agent's screen: ${caption}` : "Screenshot of the agent's screen";

  if (gone) return <div className="shot-gone">Screenshot no longer kept</div>;

  return (
    <>
      <button
        type="button"
        className={cx("shot", size === "sm" && "sm")}
        onClick={() => setOpen(true)}
        title="Open full size"
      >
        {/* eslint-disable-next-line @next/next/no-img-element -- an API image, not a static asset */}
        <img src={src} alt={alt} loading="lazy" onError={() => setGone(true)} />
      </button>
      {open && (
        <ImageViewer
          images={[
            {
              src,
              name: caption || "Bot's screen",
              meta: "Screenshot",
              fileName: `screenshot-${screenshotId.slice(0, 8)}.png`,
            },
          ]}
          onClose={() => setOpen(false)}
        />
      )}
    </>
  );
}
