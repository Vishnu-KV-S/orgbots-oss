"use client";

import { useState } from "react";
import { ErrorNotice } from "@/components/ui";
import {
  type Bot,
  type Project,
  createProject,
  deleteProject,
  updateProject,
} from "@/lib/api/bots";
import { cx } from "@/lib/cx";
import { useAction } from "@/lib/hooks/useAction";
import { Avatar } from "./Avatar";
import { Modal } from "./Dialogs";

/**
 * A project: a person's agent teams gathered around one piece of work (`api/projects.py`).
 * Its instructions reach every agent in it beside each one's own brief. Its agents are
 * project agents (`domain/levels.py`): they see the project and nothing above it, while
 * the person's main agents read and reach every project.
 */
export function ProjectDialog({
  project = null,
  onClose,
  onSaved,
  onDeleted,
}: {
  project?: Project | null;
  onClose: () => void;
  onSaved: (project: Project) => void;
  onDeleted?: () => void;
}) {
  const [name, setName] = useState(project?.name ?? "");
  const [description, setDescription] = useState(project?.description ?? "");
  const [instructions, setInstructions] = useState(project?.instructions ?? "");
  const fields = {
    name: name.trim(),
    description: description.trim(),
    instructions: instructions.trim(),
  };
  const save = useAction(
    () => (project ? updateProject(project.id, fields) : createProject(fields)),
    { onDone: onSaved },
  );
  const remove = useAction(() => deleteProject(project?.id ?? ""), {
    onDone: () => onDeleted?.(),
  });

  return (
    <Modal title={project ? "Edit project" : "New project"} onClose={onClose}>
      <div className="form">
        <label>
          Name
          <input value={name} autoFocus maxLength={80} onChange={(e) => setName(e.target.value)} />
        </label>
        <label>
          What it is <small>— one or two lines</small>
          <textarea
            rows={2}
            value={description}
            maxLength={2000}
            onChange={(e) => setDescription(e.target.value)}
          />
        </label>
        <label>
          Instructions <small>— every agent in it works under these, beside its own brief</small>
          <textarea
            rows={5}
            value={instructions}
            maxLength={8000}
            onChange={(e) => setInstructions(e.target.value)}
          />
        </label>
        {(save.error || remove.error) && <ErrorNotice>{save.error || remove.error}</ErrorNotice>}
        <div className="form-actions">
          {project && (
            <button
              type="button"
              className="pbtn danger"
              style={{ marginRight: "auto" }}
              onClick={() => {
                if (
                  window.confirm(
                    `Delete the project “${project.name}”? Its agents, chats and files stay; they are just no longer in a project.`,
                  )
                )
                  void remove.run();
              }}
            >
              Delete project
            </button>
          )}
          <button type="button" className="pbtn" onClick={onClose}>
            Cancel
          </button>
          <button
            type="button"
            className="pbtn primary"
            disabled={!fields.name || save.pending}
            onClick={() => void save.run()}
          >
            {project ? "Save" : "Create project"}
          </button>
        </div>
      </div>
    </Modal>
  );
}

/** Bring agents that already exist into a project — each with its whole team, since a
 * team shares one drive. Main agents stay above projects, so they are not offered. */
export function BringInDialog({
  project,
  bots,
  onClose,
  onSaved,
}: {
  project: Project;
  bots: Bot[];
  onClose: () => void;
  onSaved: (project: Project) => void;
}) {
  const inside = new Set(project.bots.map((b) => b.id));
  const choices = bots.filter(
    (b) => b.kind !== "main" && !b.parent_bot_id && !inside.has(b.id) && !b.hidden,
  );
  const [picked, setPicked] = useState<string[]>([]);
  const save = useAction(() => updateProject(project.id, { add_bots: picked }), {
    onDone: onSaved,
  });
  const toggle = (id: string) =>
    setPicked((list) => (list.includes(id) ? list.filter((p) => p !== id) : [...list, id]));

  return (
    <Modal title={`Bring agents into ${project.name}`} onClose={onClose}>
      <div className="form">
        {choices.length === 0 ? (
          <p className="screen-help">Every agent that could join is already in this project.</p>
        ) : (
          <div className="group-pick">
            {choices.map((b) => (
              <label key={b.id} className={cx("pick", picked.includes(b.id) && "on")}>
                <input
                  type="checkbox"
                  checked={picked.includes(b.id)}
                  onChange={() => toggle(b.id)}
                />
                <Avatar bot={b} size={22} live />
                {b.name}
                <small>{b.project_id ? "in another project" : "not in a project"}</small>
              </label>
            ))}
          </div>
        )}
        <p className="screen-help">An agent comes with its whole team, and they share one drive.</p>
        {save.error && <ErrorNotice>{save.error}</ErrorNotice>}
        <div className="form-actions">
          <button type="button" className="pbtn" onClick={onClose}>
            Cancel
          </button>
          <button
            type="button"
            className="pbtn primary"
            disabled={picked.length === 0 || save.pending}
            onClick={() => void save.run()}
          >
            Bring in
          </button>
        </div>
      </div>
    </Modal>
  );
}
