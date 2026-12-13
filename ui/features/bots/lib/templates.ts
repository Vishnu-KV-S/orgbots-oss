import { useCallback } from "react";
import { type BotDraft, type CatalogueCard, type CatalogueTemplate, catalogue } from "@/lib/api/bots";
import { useResource } from "@/lib/hooks/useResource";
import { randomAppearance } from "../avatar/appearance";

/**
 * The template gallery is the organization's, kept by the runtime (`org/gallery.py`):
 * its built-in templates and the agents people published to it, which an admin
 * approves. The web and mobile apps show the one list, and each template brings its
 * kit — skills, routines, approval rules and suggested apps — not only a brief and a
 * look. Fetched each time a screen shows it, since publishing and review change it.
 */
export function useCatalogue(level?: "main" | "project") {
  const fetcher = useCallback((signal: AbortSignal) => catalogue(signal, level), [level]);
  return useResource(fetcher);
}

/** The gallery's project-level shelves, for publishing to one. Teams is chosen for a lead. */
export const SHELVES = [
  { id: "research", label: "Research" },
  { id: "work", label: "Work" },
  { id: "growth", label: "Growth" },
  { id: "personal", label: "Personal" },
  { id: "advanced", label: "Advanced" },
];

/** The main-level shelves: a main agent is published to one of these, and a project
 * agent never is — a template's level is its shelf's (`org/catalogue.py`). */
export const MAIN_SHELVES = [
  { id: "command", label: "Command center" },
  { id: "oversight", label: "Oversight" },
  { id: "knowledge", label: "Knowledge" },
];

/** The draft the setup step starts from: the template's profile, brief and look. */
export const draftOf = (t: CatalogueTemplate): BotDraft => ({
  name: t.template.name,
  label: t.template.label,
  description: t.template.description,
  brief: t.template.brief,
  avatar: t.template.avatar,
  appearance: t.template.appearance ?? randomAppearance(t.key),
});

/** A card's look, with a stable stand-in for one without (none ship that way). */
export const lookOf = (card: Pick<CatalogueCard, "key" | "appearance">) =>
  card.appearance ?? randomAppearance(card.key);

/** "2 skills · 1 routine · 3 apps": what a kit brings, on its card. */
export function kitLine(card: CatalogueCard): string {
  const parts: string[] = [];
  const add = (n: number, one: string, many: string) => {
    if (n > 0) parts.push(`${n} ${n === 1 ? one : many}`);
  };
  if (card.team.length) add(card.team.length, "helper", "helpers");
  add(card.kit.skills, "skill", "skills");
  add(card.kit.routines, "routine", "routines");
  add(card.kit.apps, "app", "apps");
  return parts.join(" · ");
}

/** The `/` menu. Built-in prompts until saved skills land. */
export const QUICK_PROMPTS: { cmd: string; text: string; hint: string }[] = [
  {
    cmd: "continue",
    text: "Continue where you left off.",
    hint: "Resume the last task",
  },
  {
    cmd: "summarize",
    text: "Summarize the page you have open: the key points, in a short list.",
    hint: "Summarize the current page",
  },
  {
    cmd: "research",
    text: "Research the following and report the 5 most useful sources, one line each, with links: ",
    hint: "Research a topic",
  },
  {
    cmd: "compare",
    text: "Compare these options and recommend one, with the trade-offs: ",
    hint: "Compare options",
  },
  {
    cmd: "remember",
    text: "Remember this for future work: ",
    hint: "Save a preference to memory",
  },
  {
    cmd: "status",
    text: "Where are you up to? Give me a short progress report.",
    hint: "Ask for a progress report",
  },
];
