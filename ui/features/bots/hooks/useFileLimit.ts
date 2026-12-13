import { useCallback } from "react";
import { DEFAULT_MAX_FILE_MB, getPolicy } from "@/lib/api/bots";
import { useResource } from "@/lib/hooks/useResource";

/** The largest file the team drive keeps, in bytes and as a person reads it — so a
 * file too big is refused before it is sent rather than after. The runtime checks
 * again; this only saves the wait. */
export function useFileLimit() {
  const fetcher = useCallback((signal: AbortSignal) => getPolicy(signal), []);
  const policy = useResource(fetcher);
  const mb = policy.data?.max_file_mb ?? DEFAULT_MAX_FILE_MB;
  return { bytes: mb * 1024 * 1024, label: `${mb} MB` };
}
