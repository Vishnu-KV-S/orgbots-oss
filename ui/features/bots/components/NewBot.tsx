"use client";

import {
  ArrowUpTrayIcon,
  ChevronLeftIcon,
  MagnifyingGlassIcon,
  PlusIcon,
  XMarkIcon,
} from "@/components/icons";
import {
  type CSSProperties,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { ErrorNotice } from "@/components/ui";
import {
  type Bot,
  type BotDraft,
  type CatalogueCard,
  type CatalogueTemplate,
  EMPTY_BRIEF,
  type TemplatePreview,
  catalogueTemplate,
  createBot,
  importTemplate,
  removeTemplate,
  reviewTemplate,
} from "@/lib/api/bots";
import { useAction } from "@/lib/hooks/useAction";
import { PlanError } from "@/features/billing";
import { cx } from "@/lib/cx";
import { type Appearance, BotFace, BotStage, Designer, randomAppearance } from "../avatar";
import { draftOf, kitLine, lookOf, useCatalogue } from "../lib/templates";
import { BriefFields } from "./BriefEditor";
import { type KitChoices, KitReview, NO_CHOICES } from "./KitReview";
import { TemplateReview, readTemplateFile } from "./Sharing";

type Step =
  | { kind: "pick" }
  | { kind: "setup"; from: CatalogueTemplate | null }
  | { kind: "import"; preview: TemplatePreview };

const customDraft = (): BotDraft => ({
  name: "",
  label: "",
  description: "",
  brief: EMPTY_BRIEF,
  avatar: "🤖",
  appearance: randomAppearance(),
});

/**
 * Making a bot: a gallery of starting points, then its setup. A page in the main column
 * rather than a dialog, so every card's head is a live one on one canvas — a dialog
 * would need a WebGL context per face.
 *
 * That canvas is a stage of the page's own, inside its scroller (`BotStage scroller`),
 * so a page of heads scrolls with its cards instead of trailing them as heads on the
 * app's fixed stage would. The bar and the footer are sticky *above* it (`z-index` over
 * its 1), so heads scrolling under them pass beneath the frosted glass instead of
 * drawing over it. Nothing between them and the page may create a stacking context —
 * no transform on `.newbot`, `.newbot-scroll` or the stage — or the bar would sink
 * below the canvas again.
 *
 * The gallery is the runtime's (`useCatalogue`), and a template is made through the same
 * import a template file uses: its kit — skills, routines, approval rules, apps, and a
 * team's helpers — is shown in the setup with a switch for each part, and the agent is
 * made with all of what is left on, or not at all.
 */
export function NewBotView({
  initial,
  onClose,
  onCreated,
  project = null,
}: {
  /** A template's id to go straight to its setup. */
  initial?: string | null;
  onClose: () => void;
  onCreated: (bot: Bot) => void;
  /** Make a project agent in this project, from the project-level shelves. Without one
   * it is a main agent, above every project, from the main-level shelves. */
  project?: { id: string; name: string } | null;
}) {
  const level = project ? "project" : "main";
  const gallery = useCatalogue(level);
  const [step, setStep] = useState<Step>({ kind: "pick" });
  const [form, setForm] = useState<BotDraft>(customDraft);
  const [choices, setChoices] = useState<KitChoices>(NO_CHOICES);
  const [dir, setDir] = useState<"fwd" | "back">("fwd");
  const [scrolled, setScrolled] = useState(false);
  const scroller = useRef<HTMLDivElement>(null);

  const go = useCallback((next: Step, direction: "fwd" | "back") => {
    setDir(direction);
    setStep(next);
    scroller.current?.scrollTo({ top: 0 });
    setScrolled(false);
  }, []);

  const [opening, setOpening] = useState<string | null>(initial ?? null);
  const open = useAction((key: string) => catalogueTemplate(key), {
    onDone: (kit) => {
      setOpening(null);
      setForm(draftOf(kit));
      setChoices(NO_CHOICES);
      go({ kind: "setup", from: kit }, "fwd");
    },
  });
  const pick = (card: CatalogueCard | null) => {
    if (!card) {
      setForm(customDraft());
      setChoices(NO_CHOICES);
      go({ kind: "setup", from: null }, "fwd");
      return;
    }
    setOpening(card.key);
    void open.run(card.key).then((kit) => kit === null && setOpening(null));
  };
  // A template named in the address (the welcome screen's shortcuts) opens its setup.
  useEffect(() => {
    if (initial) void open.run(initial).then((kit) => kit === null && setOpening(null));
  }, [initial]); // eslint-disable-line react-hooks/exhaustive-deps
  const back = () => go({ kind: "pick" }, "back");

  const read = useAction((file: File) => readTemplateFile(file), {
    onDone: (preview) => go({ kind: "import", preview }, "fwd"),
  });
  const picker = useRef<HTMLInputElement>(null);

  const create = useAction(
    (draft: BotDraft, kit: CatalogueTemplate | null) =>
      kit
        ? importTemplate(
            { catalog: kit.key },
            {
              name: draft.name,
              label: draft.label,
              description: draft.description,
              avatar: draft.avatar,
              brief: draft.brief,
              appearance: draft.appearance ?? undefined,
              keep_allows: choices.keepAllows,
              leave_out: choices.leaveOut,
              ...(project ? { project_id: project.id } : {}),
            },
          )
        : createBot(project ? { ...draft, project_id: project.id } : { ...draft, kind: "main" }),
    { onDone: onCreated },
  );

  // Escape leaves the gallery (a dialog over it handles its own Escape first). In the
  // setup it does nothing: that would throw away what was typed.
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "Escape" || document.querySelector(".scrim")) return;
      if (step.kind === "pick") onClose();
      else if (step.kind === "import") back();
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }); // eslint-disable-line react-hooks/exhaustive-deps

  const title =
    step.kind === "pick" ? (project ? "New project agent" : "New main agent") : step.kind === "import" ? "Import a template" : form.name.trim() || "Your agent";

  const submit = () =>
    void create.run(
      {
        ...form,
        name: form.name.trim(),
        brief: {
          ...form.brief,
          duties: form.brief.duties.map((l) => l.trim()).filter(Boolean),
          boundaries: form.brief.boundaries.map((l) => l.trim()).filter(Boolean),
        },
      },
      step.kind === "setup" ? step.from : null,
    );

  return (
    <section className="convo newbot" aria-label="New agent">
      <div
        ref={scroller}
        className="newbot-scroll"
        onScroll={(e) => setScrolled(e.currentTarget.scrollTop > 36)}
      >
        <div className={cx("newbot-bar", scrolled && "scrolled")}>
          <div className="newbot-bar-side">
            {step.kind !== "pick" && (
              <button type="button" className="gbtn" onClick={back}>
                <ChevronLeftIcon /> Templates
              </button>
            )}
          </div>
          <div className="newbot-bar-title" aria-hidden={!scrolled}>
            {title}
          </div>
          <div className="newbot-bar-side end">
            {step.kind === "pick" && (
              <>
                <button
                  type="button"
                  className="gbtn"
                  disabled={read.pending}
                  onClick={() => picker.current?.click()}
                  title="Create an agent from a template file someone shared"
                >
                  <ArrowUpTrayIcon /> {read.pending ? "Reading…" : "Import"}
                </button>
                <input
                  ref={picker}
                  type="file"
                  accept=".json,application/json"
                  hidden
                  onChange={(e) => {
                    const file = e.target.files?.[0];
                    e.target.value = "";
                    if (file) void read.run(file);
                  }}
                />
              </>
            )}
            <button type="button" className="ibtn" onClick={onClose} aria-label="Close">
              <XMarkIcon />
            </button>
          </div>
        </div>

        <BotStage scroller={scroller} className="newbot-stage">
          <div key={step.kind} className={cx("newbot-step", dir === "fwd" ? "step-fwd" : "step-back")}>
            {step.kind === "pick" ? (
              <Gallery
                gallery={gallery}
                onPick={pick}
                opening={opening}
                error={read.error || open.error}
                project={project}
              />
            ) : step.kind === "import" ? (
              <div className="newbot-narrow">
                <LargeTitle title="Import a template" sub="Review what the template brings before the agent is made." />
                <TemplateReview
                  preview={step.preview}
                  source={{ template: step.preview.template }}
                  onCreated={onCreated}
                  onCancel={back}
                  cancelLabel="Back"
                  projectId={project?.id ?? null}
                />
              </div>
            ) : (
              <Setup
                from={step.from}
                form={form}
                onChange={setForm}
                choices={choices}
                onChoices={setChoices}
                canReview={gallery.data?.can_review ?? false}
                onReviewed={() => {
                  gallery.refresh();
                  back();
                }}
              />
            )}
          </div>
        </BotStage>

        {step.kind === "setup" && (
          <footer className="newbot-foot">
            <PlanError error={create.error} status={create.status} />
            <div className="newbot-foot-row">
              <span className="newbot-foot-note">
                {step.from ? createNote(step.from, choices) : "Everything here can be changed later."}
              </span>
              <button type="button" className="pbtn" onClick={back}>
                Back
              </button>
              <button
                type="button"
                className="pbtn primary"
                disabled={
                  !form.name.trim() ||
                  create.pending ||
                  (!!step.from && step.from.status !== "published")
                }
                onClick={submit}
              >
                {create.pending ? (
                  <>
                    <span className="btn-spinner" aria-hidden /> Creating…
                  </>
                ) : step.from?.helpers.length ? (
                  "Create team"
                ) : (
                  "Create agent"
                )}
              </button>
            </div>
          </footer>
        )}
      </div>
    </section>
  );
}

function LargeTitle({ title, sub }: { title: string; sub: string }) {
  return (
    <div className="newbot-title">
      <h1>{title}</h1>
      <p>{sub}</p>
    </div>
  );
}

// --- the gallery ---------------------------------------------------------------------

function Gallery({
  gallery,
  onPick,
  opening,
  error,
  project = null,
}: {
  gallery: ReturnType<typeof useCatalogue>;
  onPick: (card: CatalogueCard | null) => void;
  /** The card whose kit is loading. */
  opening: string | null;
  error: string | null;
  project?: { id: string; name: string } | null;
}) {
  const [category, setCategory] = useState<string>("all");
  const [query, setQuery] = useState("");
  const q = query.trim().toLowerCase();
  const categories = useMemo(
    () => [{ id: "all", label: "All" }, ...(gallery.data?.categories ?? [])],
    [gallery.data],
  );
  const shown = useMemo(
    () =>
      (gallery.data?.templates ?? []).filter(
        (t) =>
          (category === "all" || t.category === category) &&
          (!q ||
            [t.name, t.label, t.blurb, t.description, ...t.team.map((m) => m.name)].some((s) =>
              s.toLowerCase().includes(q),
            )),
      ),
    [gallery.data, category, q],
  );

  return (
    <div className="newbot-wide">
      <LargeTitle
        title={project ? `New agent in ${project.name}` : "New main agent"}
        sub={
          project
            ? "A project agent works inside this project: it sees the project and its teams, and nothing above it. Pick a starting point or design your own; everything can be changed later."
            : "A main agent works above all of your projects: it understands the whole of your work, reads every project agent and hands them work. Project agents cannot reach it. Pick a starting point or design your own."
        }
      />
      <div className="newbot-tools">
        <Segmented value={category} options={categories} onChange={setCategory} />
        <label className="newbot-search">
          <MagnifyingGlassIcon />
          <input
            type="search"
            value={query}
            placeholder="Search templates"
            aria-label="Search templates"
            onChange={(e) => setQuery(e.target.value)}
          />
        </label>
      </div>
      {(error || gallery.error) && (
        <ErrorNotice>
          {error ||
            `The templates could not be loaded (${gallery.error}). If the server is older than this app, update it to get the template gallery; a custom agent still works.`}
        </ErrorNotice>
      )}
      {/* Re-keyed per shelf so the cards arrive again, one after another. */}
      <div key={category} className="tgrid" aria-busy={gallery.loading}>
        {category === "all" && <CustomCard onPick={() => onPick(null)} />}
        {shown.map((t, i) => (
          <TemplateCard key={t.key} t={t} index={i + 1} opening={opening === t.key} onPick={onPick} />
        ))}
      </div>
      {gallery.data && shown.length === 0 && (
        <p className="newbot-empty">
          No template matches “{query.trim()}”. A custom agent can do the job — describe it in its brief.
        </p>
      )}
    </div>
  );
}

/** A segmented control whose selection slides between options. */
function Segmented({
  value,
  options,
  onChange,
}: {
  value: string;
  options: { id: string; label: string }[];
  onChange: (v: string) => void;
}) {
  const track = useRef<HTMLDivElement>(null);
  const [thumb, setThumb] = useState<{ x: number; w: number } | null>(null);
  useLayoutEffect(() => {
    const measure = () => {
      const on = track.current?.querySelector<HTMLButtonElement>('[aria-checked="true"]');
      if (on) setThumb({ x: on.offsetLeft, w: on.offsetWidth });
    };
    measure();
    window.addEventListener("resize", measure);
    return () => window.removeEventListener("resize", measure);
  }, [value, options]);
  return (
    <div ref={track} className="segmented" role="radiogroup" aria-label="Category">
      {thumb && (
        <span
          className="segmented-thumb"
          aria-hidden
          style={{ transform: `translateX(${thumb.x}px)`, width: thumb.w }}
        />
      )}
      {options.map((c) => (
        <button
          key={c.id}
          type="button"
          role="radio"
          aria-checked={value === c.id}
          className={cx(value === c.id && "on")}
          onClick={() => onChange(c.id)}
        >
          {c.label}
        </button>
      ))}
    </div>
  );
}

/** Tilt the card's surface toward the pointer, and move its sheen with it. Only the
 * surface tilts: the head is tracked by its box, and a rotated box would shift it. */
function useTilt() {
  const move = (e: React.PointerEvent<HTMLElement>) => {
    if (e.pointerType !== "mouse") return;
    const el = e.currentTarget;
    const r = el.getBoundingClientRect();
    const x = (e.clientX - r.left) / r.width;
    const y = (e.clientY - r.top) / r.height;
    el.style.setProperty("--rx", `${((0.5 - y) * 8).toFixed(2)}deg`);
    el.style.setProperty("--ry", `${((x - 0.5) * 10).toFixed(2)}deg`);
    el.style.setProperty("--mx", `${(x * 100).toFixed(1)}%`);
    el.style.setProperty("--my", `${(y * 100).toFixed(1)}%`);
  };
  const leave = (e: React.PointerEvent<HTMLElement>) => {
    for (const p of ["--rx", "--ry", "--mx", "--my"]) e.currentTarget.style.removeProperty(p);
  };
  return { move, leave };
}

function TemplateCard({
  t,
  index,
  opening,
  onPick,
}: {
  t: CatalogueCard;
  index: number;
  /** Its kit is loading: the card says so instead of going dead. */
  opening: boolean;
  onPick: (t: CatalogueCard) => void;
}) {
  const [hot, setHot] = useState(false);
  const tilt = useTilt();
  const look = lookOf(t);
  const kit = kitLine(t);
  const style = {
    "--tint": look.body,
    "--led": look.screen,
    "--i": Math.min(index, 14),
  } as CSSProperties;
  return (
    <button
      type="button"
      className={cx("tcard", (hot || opening) && "hot")}
      style={style}
      aria-busy={opening}
      onPointerEnter={() => setHot(true)}
      onPointerMove={tilt.move}
      onPointerLeave={(e) => {
        tilt.leave(e);
        setHot(false);
      }}
      onFocus={() => setHot(true)}
      onBlur={() => setHot(false)}
      onClick={() => onPick(t)}
    >
      <span className="tcard-surface" aria-hidden />
      <span className="tcard-stage">
        <BotFace
          appearance={look}
          mood={opening ? "thinking" : hot ? t.mood : "idle"}
          size={84}
          seed={t.key}
          interactive
        />
      </span>
      <span className="tcard-text">
        <span className="tcard-name">{t.name}</span>
        <span className="tcard-label">{t.label}</span>
        <span className="tcard-blurb">{t.blurb}</span>
        {kit && <span className="tcard-kit">{opening ? "Opening…" : kit}</span>}
        {t.status !== "published" && (
          <span className={cx("tcard-status", t.status)}>
            {t.status === "pending" ? "Waiting for approval" : "Hidden"}
          </span>
        )}
      </span>
    </button>
  );
}

/** Start from nothing. Its head tries on a new look every beat while it is hovered. */
function CustomCard({ onPick }: { onPick: () => void }) {
  const [hot, setHot] = useState(false);
  const [look, setLook] = useState<Appearance>(() => randomAppearance("custom"));
  const tilt = useTilt();
  useEffect(() => {
    if (!hot) return;
    const timer = setInterval(() => setLook(randomAppearance()), 1100);
    return () => clearInterval(timer);
  }, [hot]);
  const style = { "--tint": look.body, "--led": look.screen, "--i": 0 } as CSSProperties;
  return (
    <button
      type="button"
      className={cx("tcard custom", hot && "hot")}
      style={style}
      onPointerEnter={() => setHot(true)}
      onPointerMove={tilt.move}
      onPointerLeave={(e) => {
        tilt.leave(e);
        setHot(false);
      }}
      onFocus={() => setHot(true)}
      onBlur={() => setHot(false)}
      onClick={onPick}
    >
      <span className="tcard-surface" aria-hidden />
      <span className="tcard-stage">
        <BotFace appearance={look} mood={hot ? "creating" : "idle"} size={84} seed="custom" interactive />
        <span className="tcard-plus" aria-hidden>
          <PlusIcon />
        </span>
      </span>
      <span className="tcard-text">
        <span className="tcard-name">Custom</span>
        <span className="tcard-label">Your own design</span>
        <span className="tcard-blurb">A blank brief and a look you build yourself</span>
      </span>
    </button>
  );
}

// --- the setup -----------------------------------------------------------------------

/** The footer's line: what pressing Create will add, as the switches stand. */
function createNote(kit: CatalogueTemplate, choices: KitChoices): string {
  const skills = kit.plan.skills.length - choices.leaveOut.skills.length;
  const routines = kit.plan.routines.length - choices.leaveOut.routines.length;
  const parts = [
    kit.helpers.length && `${kit.helpers.length} helpers`,
    skills && `${skills} skill${skills === 1 ? "" : "s"}`,
    routines && `${routines} paused routine${routines === 1 ? "" : "s"}`,
  ].filter(Boolean);
  return parts.length ? `Adds ${parts.join(", ")}. All of it can be changed later.` : "Everything here can be changed later.";
}

function Setup({
  from,
  form,
  onChange,
  choices,
  onChoices,
  canReview,
  onReviewed,
}: {
  from: CatalogueTemplate | null;
  form: BotDraft;
  onChange: (next: BotDraft) => void;
  choices: KitChoices;
  onChoices: (next: KitChoices) => void;
  canReview: boolean;
  onReviewed: () => void;
}) {
  return (
    <div className="newbot-wide">
      <LargeTitle
        title={form.name.trim() || "Your agent"}
        sub={
          from
            ? `From the ${from.template.name} template — ${from.template.label.toLowerCase()}. Its starter kit is below: keep what you want, and adjust anything before it starts.`
            : "Give it a name, a job and a face. The rest is optional."
        }
      />
      <div className="setup">
        <div className="setup-look">
          <Designer
            value={form.appearance ?? randomAppearance()}
            onChange={(appearance) => onChange({ ...form, appearance })}
            previewSize={168}
          />
        </div>
        <div className="setup-fields form clean">
          <div className="setup-card">
            <label className="field">
              <span className="field-label">Name</span>
              <input
                autoFocus
                value={form.name}
                maxLength={80}
                placeholder="e.g. Atlas"
                onChange={(e) => onChange({ ...form, name: e.target.value })}
              />
            </label>
            <BriefFields
              value={form.brief}
              onChange={(brief) => onChange({ ...form, brief })}
              filled={[
                ["Label", form.label],
                ["Description", form.description],
              ]}
              advanced={
                <div className="field-pair">
                  <label className="field">
                    <span className="field-head">
                      <span className="field-label">Label</span>
                      <span className="field-hint">A short title</span>
                    </span>
                    <input
                      value={form.label}
                      maxLength={80}
                      placeholder="e.g. Research"
                      onChange={(e) => onChange({ ...form, label: e.target.value })}
                    />
                  </label>
                  <label className="field">
                    <span className="field-head">
                      <span className="field-label">Description</span>
                      <span className="field-hint">Shown in the sidebar</span>
                    </span>
                    <input
                      value={form.description}
                      placeholder="What it does, in a line"
                      onChange={(e) => onChange({ ...form, description: e.target.value })}
                    />
                  </label>
                </div>
              }
            />
          </div>
          {from && (from.status !== "published" || canReview) && (
            <GalleryReview entry={from} canReview={canReview} onReviewed={onReviewed} />
          )}
          {from && <KitReview preview={from} helpers={from.helpers} choices={choices} onChange={onChoices} />}
        </div>
      </div>
    </div>
  );
}

/**
 * Where a gallery template stands, and an admin's say over it: approve one that waits,
 * hide one (a built-in one included) or show it again, remove one somebody published.
 * Anyone else sees only that theirs is waiting. What an admin approves is what the kit
 * below shows — they read it here before it reaches everyone.
 */
function GalleryReview({
  entry,
  canReview,
  onReviewed,
}: {
  entry: CatalogueTemplate;
  canReview: boolean;
  onReviewed: () => void;
}) {
  const review = useAction((status: "published" | "hidden") => reviewTemplate(entry.key, status), {
    onDone: onReviewed,
  });
  const remove = useAction(() => removeTemplate(entry.key), { onDone: onReviewed });
  const who = entry.built_in
    ? "Ships with Orgbots"
    : entry.published_by_name
      ? `Published by ${entry.published_by_name}`
      : "Published here";
  const state =
    entry.status === "pending"
      ? canReview
        ? "Waiting for your approval. Read its kit below: once approved, everyone can start an agent from it, and its skills arrive ready."
        : "Waiting for an admin's approval. Nobody else sees it until then, and it can't be used yet."
      : entry.status === "hidden"
        ? "Hidden from the gallery. Only admins see it."
        : "In the gallery for everyone.";
  return (
    <section className="setup-card gallery-review" aria-label="Gallery review">
      <div className="kit-head">
        <h3>
          Gallery
          <span className={cx("kit-chip", entry.status !== "published" && "strong")}>
            {entry.status === "pending" ? "Waiting" : entry.status === "hidden" ? "Hidden" : "Published"}
          </span>
        </h3>
        <p>
          {who}. {state}
        </p>
      </div>
      {canReview && (
        <div className="control-row">
          {entry.status === "pending" && (
            <button
              type="button"
              className="pbtn primary"
              disabled={review.pending}
              onClick={() => void review.run("published")}
            >
              Approve and publish
            </button>
          )}
          {entry.status === "hidden" && (
            <button type="button" className="pbtn" disabled={review.pending} onClick={() => void review.run("published")}>
              Show in the gallery
            </button>
          )}
          {entry.status === "published" && (
            <button type="button" className="pbtn" disabled={review.pending} onClick={() => void review.run("hidden")}>
              Hide from the gallery
            </button>
          )}
          {!entry.built_in && (
            <button
              type="button"
              className="pbtn danger"
              disabled={remove.pending}
              onClick={() => {
                if (window.confirm(`Remove ${entry.template.name} from the gallery?`)) void remove.run();
              }}
            >
              Remove
            </button>
          )}
        </div>
      )}
      {(review.error || remove.error) && <ErrorNotice>{review.error || remove.error}</ErrorNotice>}
    </section>
  );
}
