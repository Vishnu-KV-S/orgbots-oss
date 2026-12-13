"use client";

import { type RefObject, useEffect } from "react";

/**
 * Room at the end of a transcript for the composer floating over it (`.convo-foot`):
 * keeps the scroller's `--foot-h` at the foot's height, so the last message clears the
 * glass. The foot sits outside the scroller, so the transcript's rubber-band at either
 * end moves only the messages. A transcript at its end stays there as the foot grows.
 */
export function useFootSpace(
  scroller: RefObject<HTMLElement | null>,
  foot: RefObject<HTMLElement | null>,
) {
  useEffect(() => {
    const sc = scroller.current;
    const ft = foot.current;
    if (!sc || !ft || typeof ResizeObserver === "undefined") return;
    const fit = () => {
      const atEnd = sc.scrollHeight - sc.scrollTop - sc.clientHeight < 80;
      sc.style.setProperty("--foot-h", `${ft.offsetHeight}px`);
      if (atEnd) sc.scrollTop = sc.scrollHeight;
    };
    fit();
    const watch = new ResizeObserver(fit);
    watch.observe(ft);
    return () => watch.disconnect();
  }, [scroller, foot]);
}
