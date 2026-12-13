import { request } from "@/lib/api/client";

/**
 * `/v1/models` — the organization's model catalog (`runtime/api/models.py`): the models
 * its admins offer, which each agent picks from. The admin's listing (`/manage`) carries
 * the ones offered to nobody too, with prices and order.
 */
const BASE = "/rt/v1/models";

export type Effort = "low" | "medium" | "high" | "max";

export interface CatalogModel {
  id: string;
  name: string;
  description: string;
  provider: string;
  model: string;
  efforts: Effort[];
  default_effort: Effort | null;
  is_default: boolean;
  enabled: boolean;
  position: number;
  thinking: boolean;
  input_cents_per_mtok: number;
  output_cents_per_mtok: number;
}

export type CatalogModelInput = Omit<CatalogModel, "id" | "position" | "efforts"> & {
  /** Left out: the provider's own efforts, in its order. */
  efforts?: Effort[];
};

const json = (method: string, body: unknown): RequestInit => ({
  method,
  headers: { "content-type": "application/json" },
  body: JSON.stringify(body),
});

export const manageModels = (signal?: AbortSignal) =>
  request<{ models: CatalogModel[] }>(`${BASE}/manage`, { signal });
export const addModel = (model: CatalogModelInput) =>
  request<CatalogModel>(BASE, json("POST", model));
export const saveModel = (id: string, patch: Partial<CatalogModelInput> & { position?: number }) =>
  request<CatalogModel>(`${BASE}/${id}`, json("PATCH", patch));
export const deleteModel = (id: string) =>
  request<void>(`${BASE}/${id}`, { method: "DELETE" });

/** The providers the gateway registers (`domain.platform.LLM_PROVIDERS`), for when the
 * AI-keys listing (which carries their labels, efforts and suggested models) can't be read. */
export const KNOWN_PROVIDERS: { name: string; label: string }[] = [
  { name: "deepseek", label: "DeepSeek" },
  { name: "anthropic", label: "Anthropic" },
  { name: "openai", label: "OpenAI" },
  { name: "gemini", label: "Google Gemini" },
  { name: "xai", label: "xAI" },
  { name: "mistral", label: "Mistral" },
  { name: "groq", label: "Groq" },
  { name: "openrouter", label: "OpenRouter" },
  { name: "together", label: "Together AI" },
  { name: "fireworks", label: "Fireworks" },
  { name: "perplexity", label: "Perplexity" },
  { name: "moonshot", label: "Moonshot" },
  { name: "qwen", label: "Qwen" },
  { name: "ollama", label: "Ollama" },
  { name: "custom", label: "Custom (OpenAI-compatible)" },
];
