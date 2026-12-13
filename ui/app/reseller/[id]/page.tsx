import type { Metadata } from "next";
import { ResellerScreen } from "@/features/reseller";

export const metadata: Metadata = { title: "Reseller" };

/** Route only. The section comes from `?tab=` so a reload lands on the same page. */
export default async function ResellerPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ [key: string]: string | string[] | undefined }>;
}) {
  const [{ id }, { tab }] = await Promise.all([params, searchParams]);
  return <ResellerScreen id={id} initialTab={typeof tab === "string" ? tab : undefined} />;
}
