import * as P from "@phosphor-icons/react/ssr";
import { make } from "@/components/icons/make";

/** The few icons the billing and account pieces need that `components/icons` lacks,
 * drawn the same way (light, through the same wrapper). */
export const SignOutIcon = make(P.SignOutIcon, "light", "SignOutIcon");
export const CreditCardIcon = make(P.CreditCardIcon, "light", "CreditCardIcon");
export const StorefrontIcon = make(P.StorefrontIcon, "light", "StorefrontIcon");
export const ShieldStarIcon = make(P.ShieldStarIcon, "light", "ShieldStarIcon");
