import type { Metadata } from "next";
import { PlatformScreen } from "@/features/platform";

export const metadata: Metadata = { title: "Platform admin" };

/** Route only. The section comes from `?tab=` so a reload lands on the same page. */
export default async function PlatformPage({
  searchParams,
}: {
  searchParams: Promise<{ [key: string]: string | string[] | undefined }>;
}) {
  const { tab } = await searchParams;
  return <PlatformScreen initialTab={typeof tab === "string" ? tab : undefined} />;
}
