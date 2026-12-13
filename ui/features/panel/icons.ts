import * as P from "@phosphor-icons/react/ssr";
import { make } from "@/components/icons/make";

/**
 * The few glyphs the admin panels need that the app's set (`components/icons`) has no
 * use for elsewhere. Same wrapper, same light weight, so they sit beside the shared
 * ones without a seam.
 */
export const CreditCardIcon = make(P.CreditCardIcon, "light", "CreditCardIcon");
export const RobotIcon = make(P.HeadCircuitIcon, "light", "RobotIcon");
export const CoinsIcon = make(P.CoinsIcon, "light", "CoinsIcon");
export const StorefrontIcon = make(P.StorefrontIcon, "light", "StorefrontIcon");
export const ChartBarIcon = make(P.ChartBarIcon, "light", "ChartBarIcon");
export const UsersThreeIcon = make(P.UsersThreeIcon, "light", "UsersThreeIcon");
export const SparkleIcon = make(P.SparkleIcon, "light", "SparkleIcon");
export const HandshakeIcon = make(P.HandshakeIcon, "light", "HandshakeIcon");
