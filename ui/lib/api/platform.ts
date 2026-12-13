import { request } from "./client";

/**
 * One function per `/v1/platform`, `/v1/reseller`, `/v1/billing`, `/v1/ai-keys` and
 * `/v1/brand` endpoint (`runtime/api/platform.py`, `reseller.py`, `billing.py`). Same
 * rule as the sibling files: components never build a URL. Money is always integer
 * cents in the plan's currency; no response carries a key, only its last four
 * characters (`hint`).
 */

const RT = "/rt/v1";

function send<T>(method: string, path: string, body?: unknown): Promise<T> {
  return request<T>(`${RT}${path}`, {
    method,
    headers: { "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}
const get = <T,>(path: string) => request<T>(`${RT}${path}`, {});
const post = <T,>(path: string, body: unknown = {}) => send<T>("POST", path, body);
const put = <T,>(path: string, body: unknown = {}) => send<T>("PUT", path, body);
const patch = <T,>(path: string, body: unknown = {}) => send<T>("PATCH", path, body);
const del = <T,>(path: string) => request<T>(`${RT}${path}`, { method: "DELETE" });
const q = (s: string) => encodeURIComponent(s);

// --- shared shapes ----------------------------------------------------------------------

export type Edition = "self_hosted" | "saas";

export interface Limits {
  max_agents: number | null;
  max_members: number | null;
  /** AI spend a month on the platform's keys, in US cents; null is unlimited. */
  monthly_ai_cents: number | null;
  /** Whether the organization may add its own AI keys. */
  byok: boolean;
}

export interface Plan {
  id: string;
  reseller_id: string | null;
  /** A reseller's plan resells this platform plan, and gives what it gives. */
  base_plan_id: string | null;
  code: string;
  name: string;
  description: string;
  price_cents: number;
  yearly_price_cents: number;
  currency: string;
  trial_days: number;
  /** Empty on a reseller's plan: it gives what its base plan gives. */
  limits: Partial<Limits>;
  features: string[];
  public: boolean;
  active: boolean;
  position: number;
  /** App store product ids, for in-app purchases through RevenueCat. */
  provider_ids: { apple?: string; google?: string };
}

export type PlanInput = Partial<
  Omit<Plan, "id" | "reseller_id" | "limits"> & { limits: Partial<Limits> }
>;

export interface Brand {
  app_name: string;
  logo_url: string;
  /** `#rrggbb` */
  accent: string;
  support_email: string;
}

export interface Reseller {
  id: string;
  name: string;
  /** Its sign-up link is `/signin?ref=<code>`. */
  code: string;
  status: "active" | "suspended";
  contact_email: string;
  domain: string;
  brand: Brand;
  commission_pct: number;
  notes: string;
  created_at: string;
  /** On the platform's listing only. */
  staff?: { email: string; role: "owner" | "staff" }[];
}

export interface Usage {
  agents: number;
  members: number;
  /** This month's AI spend on the platform's keys, in cents. */
  ai_cents: number;
  /** This month's AI spend on every key, the organization's own too. */
  ai_cents_all_keys: number;
  /** Providers the organization has its own key for. */
  own_keys: string[];
  limits: Limits;
  month_start: string;
}

export interface Subscription {
  id: string;
  plan_id: string;
  plan: string | null;
  status: "pending" | "trialing" | "active" | "past_due" | "canceled" | "expired";
  interval: "month" | "year";
  provider: "stripe" | "razorpay" | "revenuecat" | "manual";
  current_period_end: string | null;
  cancel_at_period_end: boolean;
  created_at: string;
}

export interface Payment {
  id: string;
  organization_id: string;
  /** The organization's and reseller's names, for listing. */
  organization: string;
  reseller_id: string | null;
  reseller: string;
  provider: string;
  amount_cents: number;
  currency: string;
  status: string;
  /** The reseller's share, fixed when it was paid. */
  commission_cents: number;
  description: string;
  occurred_at: string;
}

export interface RevenueLine {
  currency: string;
  month: number;
  total: number;
  month_commission: number;
  total_commission: number;
}

export interface Overview {
  edition: Edition;
  organizations: number;
  new_organizations: number;
  members: number;
  agents: number;
  paying: number;
  suspended: number;
  month_ai_cents: number;
  revenue: RevenueLine[];
  signups: { day: string; count: number }[];
  /** Platform only. */
  resellers?: number;
  usage_by_model?: ModelUsage[];
}

export interface ModelUsage {
  provider: string;
  model: string;
  calls: number;
  input_tokens: number;
  output_tokens: number;
  cost_cents: number;
}

export interface OrgSummary {
  id: string;
  name: string;
  created_at: string;
  status: "active" | "suspended";
  reseller_id: string | null;
  owner_email: string;
  members: number;
  agents: number;
  plan: string;
  plan_code: string;
  subscription_status: Subscription["status"] | null;
  month_ai_cents: number;
}

export interface OrgDetail {
  id: string;
  name: string;
  status: "active" | "suspended";
  suspended_reason: string;
  reseller_id: string | null;
  signup_source: string;
  members: {
    id: string;
    email: string;
    name: string;
    role: string;
    status: string;
    created_at: string;
  }[];
  subscriptions: Subscription[];
  payments: Payment[];
  usage: Usage;
  usage_by_model: ModelUsage[];
}

export interface Person {
  id: string;
  email: string;
  name: string;
  role: string;
  status: string;
  created_at: string;
  organization_id: string;
  organization: string;
}

export interface IntegrationField {
  key: string;
  label: string;
  group: string;
  secret: boolean;
  help: string;
  placeholder: string;
  /** `restart`: the worker reads it when it next starts. */
  applies: "now" | "restart";
  source: "saved" | "environment" | "unset";
  set: boolean;
  /** A secret's last four characters. */
  hint: string;
  /** A non-secret's value; always "" for a secret. */
  value: string;
  updated_at: string | null;
  updated_by: string;
}

export interface Integrations {
  groups: { key: string; label: string }[];
  fields: IntegrationField[];
}

export interface AIProvider {
  name: string;
  label: string;
  protocol: "messages" | "chat";
  signup_url: string;
  key_hint: string;
  needs_key: boolean;
  /** The address is the person's to set (Ollama, any compatible server). */
  custom_url: boolean;
  default_url: string;
  suggested: string[];
  efforts: string[];
  set: boolean;
  hint: string;
  base_url: string;
  /** A customer's view: the platform has a key for it, so it works without one. */
  included: boolean;
}

export interface AIKeys {
  providers: AIProvider[];
  /** A customer's view: whether their plan lets them add their own. */
  byok?: boolean;
}

export interface KeyTest {
  ok: boolean;
  error: string;
  models: string[];
}

export interface AuditEvent {
  id: number;
  occurred_at: string;
  actor: string;
  action: string;
  target: string;
  detail: Record<string, unknown>;
}

// --- who may open what -------------------------------------------------------------------

export interface Access {
  edition: Edition;
  platform_admin: boolean;
  resellers: { id: string; name: string; code: string; role: "owner" | "staff" }[];
}

export const getAccess = () => get<Access>("/platform/access");

// --- the platform panel --------------------------------------------------------------------

export const platformOverview = () => get<Overview>("/platform/overview");
export const platformOrganizations = (search = "", offset = 0) =>
  get<{ organizations: OrgSummary[] }>(
    `/platform/organizations?search=${q(search)}&offset=${offset}`,
  );
export const platformOrganization = (id: string) =>
  get<OrgDetail>(`/platform/organizations/${id}`);
export const suspendOrganization = (id: string, reason: string) =>
  post<{ status: string }>(`/platform/organizations/${id}/suspend`, { reason });
export const restoreOrganization = (id: string) =>
  post<{ status: string }>(`/platform/organizations/${id}/restore`);
export const linkOrganizationReseller = (id: string, resellerId: string | null) =>
  put<{ reseller_id: string | null }>(`/platform/organizations/${id}/reseller`, {
    reseller_id: resellerId,
  });
export const assignOrganizationPlan = (id: string, planId: string, months: number | null) =>
  post<OrgDetail>(`/platform/organizations/${id}/plan`, { plan_id: planId, months });
export const platformPeople = (search = "") =>
  get<{ people: Person[] }>(`/platform/people?search=${q(search)}`);

export const platformPlans = () => get<{ plans: Plan[] }>("/platform/plans");
export const addPlatformPlan = (plan: PlanInput) => post<Plan>("/platform/plans", plan);
export const savePlatformPlan = (id: string, plan: PlanInput) =>
  patch<Plan>(`/platform/plans/${id}`, plan);
export const deletePlatformPlan = (id: string) =>
  del<{ outcome: "deleted" | "retired" }>(`/platform/plans/${id}`);

export const platformResellers = () => get<{ resellers: Reseller[] }>("/platform/resellers");
export const addReseller = (r: Partial<Reseller>) => post<Reseller>("/platform/resellers", r);
export const saveReseller = (id: string, r: Partial<Reseller>) =>
  patch<Reseller>(`/platform/resellers/${id}`, r);
export const deleteReseller = (id: string) => del<{ deleted: string }>(`/platform/resellers/${id}`);
export const addResellerStaff = (id: string, email: string, role: "owner" | "staff") =>
  post<{ staff: { email: string; role: string }[] }>(`/platform/resellers/${id}/staff`, {
    email,
    role,
  });
export const removeResellerStaff = (id: string, email: string) =>
  del<{ staff: { email: string; role: string }[] }>(
    `/platform/resellers/${id}/staff/${q(email)}`,
  );

export const platformPayments = () => get<{ payments: Payment[] }>("/platform/payments");

export const getIntegrations = () => get<Integrations>("/platform/integrations");
/** An empty string clears a saved value. Only the keys given are touched. */
export const saveIntegrations = (values: Record<string, string>) =>
  put<Integrations>("/platform/integrations", { values });
export const testPayments = (service: "stripe" | "razorpay") =>
  post<{ ok: boolean; account?: string; error?: string }>("/platform/integrations/test", {
    service,
  });

export const platformAIKeys = () => get<AIKeys>("/platform/ai-keys");
export const savePlatformAIKey = (provider: string, apiKey?: string, baseUrl?: string) =>
  put<AIKeys>(`/platform/ai-keys/${provider}`, { api_key: apiKey, base_url: baseUrl });
export const deletePlatformAIKey = (provider: string) =>
  del<AIKeys>(`/platform/ai-keys/${provider}`);
export const testPlatformAIKey = (provider: string, apiKey?: string, baseUrl?: string) =>
  post<KeyTest>(`/platform/ai-keys/${provider}/test`, { api_key: apiKey, base_url: baseUrl });

export interface PlatformAdmin {
  email: string;
  added_by: string;
  created_at: string | null;
  /** Admins named in the server's settings can't be removed from the panel. */
  removable: boolean;
}
export const platformAdmins = () => get<{ admins: PlatformAdmin[] }>("/platform/admins");
export const addPlatformAdmin = (email: string) =>
  post<{ admins: PlatformAdmin[] }>("/platform/admins", { email });
export const removePlatformAdmin = (email: string) =>
  del<{ admins: PlatformAdmin[] }>(`/platform/admins/${q(email)}`);
/** Notify everyone on the platform (or one organization's people) on their phones and
 * browsers. Platform admins only; recorded in the audit log. */
export const broadcastNotification = (
  title: string,
  body: string,
  organizationId?: string,
  promotional = false,
) =>
  post<{ organizations: number; devices: number }>("/platform/broadcast", {
    title,
    body,
    promotional,
    ...(organizationId ? { organization_id: organizationId } : {}),
  });
export const platformAudit = (action = "") =>
  get<{ events: AuditEvent[] }>(`/platform/audit?action=${q(action)}`);

// --- a reseller's panel --------------------------------------------------------------------

export interface ResellerHome {
  reseller: Reseller;
  overview: Overview;
  /** The link the reseller hands out; sign-ups by it become its customers. */
  signup_url: string;
}

export const resellerHome = (id: string) => get<ResellerHome>(`/reseller/${id}`);
export const saveResellerBrand = (
  id: string,
  body: { name?: string; contact_email?: string; domain?: string; brand?: Partial<Brand> },
) => patch<Reseller>(`/reseller/${id}`, body);
export const resellerCustomers = (id: string, search = "", offset = 0) =>
  get<{ customers: OrgSummary[] }>(
    `/reseller/${id}/customers?search=${q(search)}&offset=${offset}`,
  );
export const resellerCustomer = (id: string, org: string) =>
  get<OrgDetail>(`/reseller/${id}/customers/${org}`);
export const assignCustomerPlan = (id: string, org: string, planId: string, months: number | null) =>
  post<OrgDetail>(`/reseller/${id}/customers/${org}/plan`, { plan_id: planId, months });
export const suspendCustomer = (id: string, org: string, reason: string) =>
  post<{ status: string }>(`/reseller/${id}/customers/${org}/suspend`, { reason });
export const restoreCustomer = (id: string, org: string) =>
  post<{ status: string }>(`/reseller/${id}/customers/${org}/restore`);
export const resellerPlans = (id: string) =>
  get<{ plans: Plan[]; base_plans: Plan[] }>(`/reseller/${id}/plans`);
export const addResellerPlan = (id: string, plan: PlanInput) =>
  post<Plan>(`/reseller/${id}/plans`, plan);
export const saveResellerPlan = (id: string, planId: string, plan: PlanInput) =>
  patch<Plan>(`/reseller/${id}/plans/${planId}`, plan);
export const deleteResellerPlan = (id: string, planId: string) =>
  del<{ outcome: "deleted" | "retired" }>(`/reseller/${id}/plans/${planId}`);
export const resellerPayments = (id: string) =>
  get<{ payments: Payment[] }>(`/reseller/${id}/payments`);
export const resellerStaff = (id: string) =>
  get<{ staff: { email: string; role: string; created_at: string }[] }>(`/reseller/${id}/staff`);
export const addStaff = (id: string, email: string, role: "owner" | "staff") =>
  post<{ staff: { email: string; role: string; created_at: string }[] }>(
    `/reseller/${id}/staff`,
    { email, role },
  );
export const removeStaff = (id: string, email: string) =>
  del<{ staff: { email: string; role: string; created_at: string }[] }>(
    `/reseller/${id}/staff/${q(email)}`,
  );

// --- an organization's billing and AI keys ------------------------------------------------------

export interface Billing {
  edition: Edition;
  plan: Plan | null;
  subscription: Subscription | null;
  /** The plans this organization may choose — its reseller's, if it has one. */
  plans: Plan[];
  /** The card processors set up on this server. */
  providers: ("stripe" | "razorpay")[];
  usage: Usage;
  payments: Payment[];
  /** A card is on file with Stripe, so its portal can be opened. */
  can_manage: boolean;
  /** Owners and admins. */
  can_change: boolean;
  status: "active" | "suspended";
  suspended_reason: string;
  /** The reseller's brand name, for a reseller's customer. */
  sold_by: string | null;
  app_store: {
    ios_key: string;
    android_key: string;
    products: Record<string, { apple?: string; google?: string }>;
  };
}

export const getBilling = () => get<Billing>("/billing");
/** A free plan is done at once; a paid one returns the provider's page to go to. */
export const startCheckout = (
  planId: string,
  interval: "month" | "year" = "month",
  provider?: "stripe" | "razorpay",
) =>
  post<{ done: boolean; url: string | null; at_period_end?: boolean }>("/billing/checkout", {
    plan_id: planId,
    interval,
    provider,
    return_url: "/?settings=billing",
  });
export const openBillingPortal = () =>
  post<{ url: string }>("/billing/portal", { return_url: "/?settings=billing" });
export const cancelPlan = () => post<Billing>("/billing/cancel");

export const getAIKeys = () => get<AIKeys>("/ai-keys");
export const saveAIKey = (provider: string, apiKey?: string, baseUrl?: string) =>
  put<AIKeys>(`/ai-keys/${provider}`, { api_key: apiKey, base_url: baseUrl });
export const deleteAIKey = (provider: string) => del<AIKeys>(`/ai-keys/${provider}`);
export const testAIKey = (provider: string, apiKey?: string, baseUrl?: string) =>
  post<KeyTest>(`/ai-keys/${provider}/test`, { api_key: apiKey, base_url: baseUrl });

// --- the sign-in page --------------------------------------------------------------------------

export interface BrandInfo {
  edition: Edition;
  signup_open: boolean;
  reseller: { code: string; name: string } | null;
  brand: Brand;
}

export const getBrand = (ref = "") => get<BrandInfo>(`/brand?ref=${q(ref)}`);

// --- formatting -------------------------------------------------------------------------------

/** `$12.50`, `₹1,999` — cents in a currency, as a person reads it. */
export function money(cents: number, currency = "usd"): string {
  try {
    return new Intl.NumberFormat(undefined, {
      style: "currency",
      currency: currency.toUpperCase(),
      minimumFractionDigits: cents % 100 === 0 ? 0 : 2,
    }).format(cents / 100);
  } catch {
    return `${(cents / 100).toFixed(2)} ${currency.toUpperCase()}`;
  }
}

/** The platform's token-saving switches (`runtime/domain/token_savings.py`): how every
 * agent's prompt is laid out so the AI provider can reuse most of it from its cache. */
export interface TokenSavings {
  /** Clock times ("changed at 14:05") instead of "2 minutes ago". */
  stable_prompt_times: boolean;
  /** Memory and recent files after the conversation, not before it. */
  cache_friendly_prompts: boolean;
}

export const getTokenSavings = () => get<TokenSavings>("/platform/token-savings");
export const saveTokenSavings = (patch: Partial<TokenSavings>) =>
  put<TokenSavings>("/platform/token-savings", patch);
