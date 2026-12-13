"use client";

import { useEffect, useState } from "react";
import { type Access, getAccess } from "@/lib/api/platform";

/**
 * Who the signed-in person is to the platform — its edition, whether they run it, which
 * resellers they work for. Asked once per page load and shared: the sidebar and the
 * Settings dialog both want it, and it does not change while the page is open.
 * A failure (an older runtime without the endpoint) reads as self-hosted with nothing extra.
 */
let pending: Promise<Access | null> | null = null;

function load(): Promise<Access | null> {
  pending ??= getAccess().catch(() => {
    pending = null;
    return null;
  });
  return pending;
}

export function useAccess(): Access | null {
  const [access, setAccess] = useState<Access | null>(null);
  useEffect(() => {
    let live = true;
    void load().then((a) => live && setAccess(a));
    return () => {
      live = false;
    };
  }, []);
  return access;
}
