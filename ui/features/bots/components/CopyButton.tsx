"use client";

import { CheckIcon, Square2StackIcon } from "@/components/icons";
import { useState } from "react";
import { copyText } from "../lib/clipboard";

/** Copies a message, and shows a tick for a moment — only when the copy landed. */
export function CopyButton({ text, className }: { text: string; className?: string }) {
  const [copied, setCopied] = useState(false);
  return (
    <button
      type="button"
      className={className}
      title={copied ? "Copied" : "Copy"}
      aria-label={copied ? "Copied" : "Copy"}
      onClick={() => {
        void copyText(text).then((ok) => {
          if (!ok) return;
          setCopied(true);
          setTimeout(() => setCopied(false), 1500);
        });
      }}
    >
      {copied ? <CheckIcon /> : <Square2StackIcon />}
    </button>
  );
}
