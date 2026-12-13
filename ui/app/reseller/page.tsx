import type { Metadata } from "next";
import { ResellerPicker } from "@/features/reseller";

export const metadata: Metadata = { title: "Reseller" };

/** Route only. One reseller: straight to its panel; several: a list. */
export default function ResellerIndexPage() {
  return <ResellerPicker />;
}
