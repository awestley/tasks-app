// Dialogs: the modal frame, the project editor, keyboard shortcuts, and Settings & integrations.
import React, { useEffect, useRef, useState } from "react";
import {
  Bell,
  ChartPie,
  Copy,
  Hash,
  KeyRound,
  Keyboard,
  LogOut,
  MonitorSmartphone,
  Target,
  X,
  CircleAlert,
  SunMoon,
} from "lucide-react";
import {
  api,
  kindOf,
  spaceOf,
  type GoalState,
  type Project,
  type ProjectKind,
  type Profile,
  type Session,
  type Space,
  type Token,
} from "./api";
import { LinksEditor } from "./LinksEditor";
import { SpaceSwitch } from "./SpaceSwitch";
import { PushSettings } from "./PushSettings";
import { autoReminder, setAutoReminder } from "./reminders";
import { appearance, setAppearance, type Appearance } from "./appearance";
import { flush, setPlanning, useStore } from "./store";
import { reminderChoices } from "./ui";

export function Modal({
  children,
  close,
  label,
  className = "",
}: {
  children: React.ReactNode;
  close: () => void;
  label: string;
  className?: string;
}) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const previous = document.activeElement as HTMLElement;
    if (!ref.current?.contains(document.activeElement))
      ref.current?.querySelector<HTMLElement>("input,button,textarea")?.focus();
    const trap = (e: KeyboardEvent) => {
      if (e.key === "Tab") {
        const controls = Array.from(
          ref.current?.querySelectorAll<HTMLElement>(
            "button:not(:disabled),input,textarea,select,a[href]",
          ) || [],
        );
        if (e.shiftKey && document.activeElement === controls[0]) {
          e.preventDefault();
          controls.at(-1)?.focus();
        } else if (!e.shiftKey && document.activeElement === controls.at(-1)) {
          e.preventDefault();
          controls[0]?.focus();
        }
      }
    };
    document.addEventListener("keydown", trap);
    return () => {
      document.removeEventListener("keydown", trap);
      // The hidden field that held the phone keyboard open is not worth returning to.
      if (previous?.id !== "focus-proxy")
        previous?.focus?.({ preventScroll: true });
    };
  }, []);
  return (
    <div
      className={`modal-backdrop ${className}`}
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) close();
      }}
    >
      <div
        className="modal"
        role="dialog"
        aria-modal="true"
        aria-label={label}
        ref={ref}
      >
        {children}
      </div>
    </div>
  );
}

const SWATCHES = [
  "#db4035",
  "#ff9933",
  "#fad000",
  "#7ecc49",
  "#299438",
  "#6accbc",
  "#14aaf5",
  "#2563eb",
  "#884dff",
  "#e05194",
  "#808080",
];
/** Project or List: either can become the other. */
function KindSwitch({
  kind,
  change,
}: {
  kind: ProjectKind;
  change: (kind: ProjectKind) => void;
}) {
  return (
    <div className="space-switch" role="radiogroup" aria-label="Type">
      {(
        [
          ["project", "Project", Hash],
          ["list", "List", ChartPie],
        ] as const
      ).map(([value, label, Icon]) => (
        <button
          key={value}
          type="button"
          role="radio"
          aria-checked={kind === value}
          className={kind === value ? "is-selected" : ""}
          onClick={() => change(value)}
        >
          <Icon size={15} />
          {label}
        </button>
      ))}
    </div>
  );
}

export function ProjectEditor({
  project,
  kind: newKind = "project",
  space: currentSpace,
  planning = false,
  close,
  save,
  remove,
}: {
  project:
    | (Pick<
        Project,
        "name" | "color" | "outcome" | "why" | "state" | "final_task_id"
      > & {
        id?: string;
        space?: Space;
        kind?: ProjectKind;
      })
    | null;
  /** What a new one is: the + that opened the editor decides. */
  kind?: ProjectKind;
  /** The space shown, where a new project goes unless another is chosen. */
  space: Space;
  /** Plans show in the app, so a project can be made a goal here. */
  planning?: boolean;
  close: () => void;
  save: (
    name: string,
    color: string,
    space: Space,
    kind: ProjectKind,
    /** Only the goal fields that changed. */
    goal: Partial<Pick<Project, "outcome" | "why" | "state">>,
  ) => void;
  remove?: () => void;
}) {
  const [name, setName] = useState(project?.name || ""),
    [color, setColor] = useState(project?.color || "#2563eb"),
    [space, setSpace] = useState<Space>(
      project ? spaceOf(project) : currentSpace,
    ),
    [kind, setKind] = useState<ProjectKind>(
      project ? kindOf(project) : newKind,
    ),
    [confirm, setConfirm] = useState(false),
    [state, setState] = useState<GoalState | null>(project?.state ?? null),
    [outcome, setOutcome] = useState(project?.outcome ?? ""),
    [why, setWhy] = useState(project?.why ?? "");
  const noun = kind === "list" ? "list" : "project";
  const goalChanges = () => {
    const changes: Partial<Pick<Project, "outcome" | "why" | "state">> = {};
    if (!planning || !project) return changes;
    // A list is never a goal.
    if (kind === "list") return project.state ? { state: null } : changes;
    if (state !== (project.state ?? null)) changes.state = state;
    // A project that stops being a goal keeps its outcome and why for later.
    if (state) {
      if (outcome.trim() !== (project.outcome ?? ""))
        changes.outcome = outcome.trim() || null;
      if (why.trim() !== (project.why ?? "")) changes.why = why.trim() || null;
    }
    return changes;
  };
  const Noun = kind === "list" ? "List" : "Project";
  return (
    <Modal close={close} label={`${Noun} editor`}>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          if (name.trim()) save(name.trim(), color, space, kind, goalChanges());
        }}
      >
        <div className="modal-heading">
          <h2>{project ? `Edit ${noun}` : `New ${noun}`}</h2>
          <button
            type="button"
            className="icon-button"
            onClick={close}
            aria-label={`Close ${noun} editor`}
          >
            <X />
          </button>
        </div>
        <label className="field-label">
          {Noun} name
          <input
            required
            maxLength={100}
            placeholder={`${Noun} name`}
            value={name}
            onChange={(e) => setName(e.target.value)}
          />
        </label>
        <div className="field-label">
          {Noun} color
          <div className="swatches">
            {SWATCHES.map((c) => (
              <button
                key={c}
                type="button"
                className={`swatch${c.toLowerCase() === color.toLowerCase() ? " is-selected" : ""}`}
                style={{ background: c }}
                aria-label={`Color ${c}`}
                onClick={() => setColor(c)}
              />
            ))}
            <input
              type="color"
              aria-label={`${Noun} color`}
              value={color}
              onChange={(e) => setColor(e.target.value)}
            />
          </div>
        </div>
        <div className="field-label">
          Type
          <KindSwitch kind={kind} change={setKind} />
        </div>
        <div className="field-label">
          Space
          <SpaceSwitch
            space={space}
            change={setSpace}
            label={`${Noun} space`}
          />
        </div>
        {planning && project && kind === "project" && (
          <div className="field-label goal-fields">
            <span>
              <Target size={14} /> Goal
            </span>
            <select
              aria-label="Goal"
              value={state ?? ""}
              onChange={(e) =>
                setState((e.target.value || null) as GoalState | null)
              }
            >
              <option value="">Not a goal</option>
              <option value="active">Active</option>
              <option value="someday">Someday</option>
              <option value="dropped">Dropped</option>
            </select>
            {state && (
              <>
                <input
                  aria-label="Done when"
                  placeholder="Done when"
                  maxLength={500}
                  value={outcome}
                  onChange={(e) => setOutcome(e.target.value)}
                />
                <input
                  aria-label="Why"
                  placeholder="Why it matters, in one line"
                  maxLength={300}
                  value={why}
                  onChange={(e) => setWhy(e.target.value)}
                />
              </>
            )}
          </div>
        )}
        {project && space !== spaceOf(project) && (
          <p className="muted">Its tasks move with it.</p>
        )}
        {confirm && (
          <p className="muted">
            {kind === "list" ? "Items in this list" : "Tasks in this project"}{" "}
            will move to Inbox.
          </p>
        )}
        <div className="modal-actions">
          {remove && (
            <button
              type="button"
              className={`danger-button ${confirm ? "mod-cta" : ""}`}
              onClick={() => (confirm ? remove() : setConfirm(true))}
            >
              {confirm ? "Confirm delete" : `Delete ${noun}`}
            </button>
          )}
          <span />
          <button type="button" className="secondary" onClick={close}>
            Cancel
          </button>
          <button className="primary" disabled={!name.trim()}>
            Save {noun}
          </button>
        </div>
      </form>
      {project?.id && (
        <div className="project-links">
          <LinksEditor owner={`/projects/${project.id}`} />
        </div>
      )}
    </Modal>
  );
}

export const SHORTCUTS: [string, string][] = [
  ["Q", "Add a task"],
  ["A", "Add a task at the end of this list"],
  ["/", "Search"],
  ["J  K  or  ↓  ↑", "Move between tasks"],
  ["Enter", "Open the task"],
  ["C", "Complete"],
  ["E", "Edit"],
  ["T", "Set a date"],
  ["⇧ T", "Remove the date"],
  ["1 – 4", "Priority"],
  ["V", "Move to a project"],
  ["D", "Duplicate"],
  ["⇧ G", "Go to the task's project"],
  ["S", "Select the task"],
  ["⌘ or Ctrl click, ⇧ click", "Select tasks"],
  ["⌘ A", "Select every task in the list"],
  ["G then T, I, U, C", "Go to Today, Inbox, Upcoming, Completed"],
  ["M", "Show or hide the sidebar"],
  ["⌘ Z", "Undo"],
  ["Esc", "Close"],
  ["?", "Keyboard shortcuts"],
];
export function ShortcutsDialog({ close }: { close: () => void }) {
  return (
    <Modal close={close} label="Keyboard shortcuts">
      <div className="modal-heading">
        <h2>Keyboard shortcuts</h2>
        <button
          className="icon-button"
          onClick={close}
          aria-label="Close shortcuts"
        >
          <X />
        </button>
      </div>
      <p className="muted">
        In quick add: dates like <code>tomorrow 5pm</code>,{" "}
        <code>every monday</code>, <code>Nov 12</code>; <code>p1</code>–
        <code>p4</code>; <code>#Project</code>; <code>@label</code>;{" "}
        <code>!30m before</code>. Click a highlighted word to keep it as text.
      </p>
      <dl className="shortcut-list">
        {SHORTCUTS.map(([keys, label]) => (
          <React.Fragment key={label}>
            <dt>
              {keys.split("  ").map((k) => (
                <kbd key={k}>{k}</kbd>
              ))}
            </dt>
            <dd>{label}</dd>
          </React.Fragment>
        ))}
      </dl>
    </Modal>
  );
}

/** How much of deep think planning is on, turned on one phase at a time. */
function PlanningSetting() {
  const phase = useStore((s) => s.planning);
  const [error, setError] = useState("");
  return (
    <section className="settings-block">
      <div className="settings-title">
        <Target size={18} />
        <div>
          <h3>Planning</h3>
          <p>Turn on one step at a time. History is always recorded.</p>
        </div>
      </div>
      <select
        aria-label="Planning"
        value={phase}
        onChange={(e) =>
          setPlanning(Number(e.target.value)).then(
            () => setError(""),
            (err) => setError((err as Error).message),
          )
        }
      >
        <option value={0}>History only</option>
        <option value={1}>Goals in Claude</option>
        <option value={2}>Plans in the app</option>
        <option value={3}>Follow-ups</option>
      </select>
      {error && (
        <p className="error-text" role="alert">
          {error}
        </p>
      )}
    </section>
  );
}

export function SettingsPanel({
  user,
  shell,
  unsent,
  close,
  logout,
  deleteAccount,
  openShortcuts,
}: {
  user: Profile;
  shell: boolean;
  /** Changes not yet on the server, which signing out discards. */
  unsent: number;
  close: () => void;
  logout: () => void;
  deleteAccount: () => void;
  openShortcuts: () => void;
}) {
  const [tokens, setTokens] = useState<Token[]>([]),
    [sessions, setSessions] = useState<Session[]>([]),
    [name, setName] = useState(""),
    [created, setCreated] = useState(""),
    [error, setError] = useState(""),
    [busy, setBusy] = useState(false),
    [confirm, setConfirm] = useState(""),
    [leaving, setLeaving] = useState(false),
    [auto, setAuto] = useState(autoReminder()),
    [look, setLook] = useState<Appearance>(appearance());
  const warnUnsent = leaving && unsent > 0;
  const load = () => api<Token[]>("/tokens").then(setTokens);
  const loadSessions = () => api<Session[]>("/sessions").then(setSessions);
  useEffect(() => {
    load().catch((e) => setError(e.message));
    if (!shell) loadSessions().catch((e) => setError(e.message));
  }, [shell]);
  const perform = async (fn: () => Promise<void>) => {
    setBusy(true);
    try {
      await fn();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  };
  return (
    <Modal close={close} label="Settings and integrations">
      <div className="modal-heading">
        <h2>Your workspace</h2>
        <button
          className="icon-button"
          onClick={close}
          aria-label="Close settings"
        >
          <X />
        </button>
      </div>
      <div className="profile-card">
        <span className="avatar">{user.name.slice(0, 1)}</span>
        <div>
          <strong>{user.name}</strong>
          <p>{user.email}</p>
        </div>
        {!shell && (
          <button
            className={warnUnsent ? "danger-button mod-cta" : "secondary"}
            onClick={() => {
              if (unsent > 0 && !leaving) {
                setLeaving(true);
                flush();
              } else logout();
            }}
          >
            <LogOut size={14} /> {warnUnsent ? "Sign out anyway" : "Sign out"}
          </button>
        )}
      </div>
      {warnUnsent && (
        <p role="alert" className="error-text">
          {unsent} change{unsent === 1 ? "" : "s"} not synced. Signing out
          discards {unsent === 1 ? "it" : "them"}.
        </p>
      )}
      <section className="settings-block">
        <div className="settings-title">
          <Bell size={18} />
          <div>
            <h3>Automatic reminders</h3>
            <p>When a task gets a time, remind me:</p>
          </div>
        </div>
        <select
          aria-label="Automatic reminder"
          value={auto ?? ""}
          onChange={(e) => {
            const v = e.target.value === "" ? null : Number(e.target.value);
            setAuto(v);
            setAutoReminder(v);
          }}
        >
          <option value="">Never</option>
          {reminderChoices.map(([m, label]) => (
            <option key={m} value={m}>
              {label}
            </option>
          ))}
        </select>
      </section>
      {!shell && (
        <section className="settings-block">
          <div className="settings-title">
            <SunMoon size={18} />
            <div>
              <h3>Appearance</h3>
              <p>Saved in this browser.</p>
            </div>
          </div>
          <select
            aria-label="Appearance"
            value={look}
            onChange={(e) => {
              const v = e.target.value as Appearance;
              setLook(v);
              setAppearance(v);
            }}
          >
            <option value="system">System</option>
            <option value="light">Light</option>
            <option value="dark">Dark</option>
          </select>
        </section>
      )}
      <PlanningSetting />
      <PushSettings />
      {!shell && (
        <section className="token-group">
          <div className="settings-title">
            <MonitorSmartphone size={18} />
            <div>
              <h3>Signed-in devices</h3>
              <p>End a session on a device you no longer use.</p>
            </div>
          </div>
          {sessions.map((session) => (
            <div className="token-row" key={session.id}>
              <div>
                <strong>
                  {session.current
                    ? "This device"
                    : session.kind === "web"
                      ? "Browser"
                      : "Apple app"}
                </strong>
                <small>
                  Signed in {new Date(session.created_at).toLocaleDateString()}
                </small>
              </div>
              {!session.current && (
                <button
                  className="danger-button"
                  disabled={busy}
                  onClick={() =>
                    perform(async () => {
                      await api(`/sessions/${session.id}`, "DELETE");
                      await loadSessions();
                    })
                  }
                >
                  End session
                </button>
              )}
            </div>
          ))}
        </section>
      )}
      <section className="token-group">
        <div className="settings-title">
          <KeyRound size={18} />
          <div>
            <h3>API & MCP access</h3>
            <p>Connect your tools with a personal access token.</p>
          </div>
        </div>
        <form
          className="token-form"
          onSubmit={(e) => {
            e.preventDefault();
            perform(async () => {
              const result = await api<{ token: string }>("/tokens", "POST", {
                name,
              });
              setCreated(result.token);
              setName("");
              await load();
            });
          }}
        >
          <input
            aria-label="Token name"
            placeholder="Token name, e.g. Desktop AI"
            required
            maxLength={100}
            value={name}
            onChange={(e) => setName(e.target.value)}
          />
          <button className="primary" disabled={busy}>
            Create token
          </button>
        </form>
        {created && (
          <div className="token-created">
            <strong>Copy this token now. It is shown only once.</strong>
            <code>{created}</code>
            <button
              className="secondary"
              onClick={() =>
                navigator.clipboard
                  .writeText(created)
                  .catch(() => setError("Select and copy the token above."))
              }
            >
              <Copy size={13} /> Copy token
            </button>
          </div>
        )}
        {tokens.map((t) => (
          <div className="token-row" key={t.id}>
            <div>
              <strong>{t.name}</strong>
              <small>
                Expires {new Date(t.expires_at).toLocaleDateString()}
              </small>
            </div>
            <button
              className="danger-button"
              disabled={busy}
              onClick={() =>
                perform(async () => {
                  await api(`/tokens/${t.id}`, "DELETE");
                  await load();
                })
              }
            >
              Revoke
            </button>
          </div>
        ))}
      </section>
      <div className="integration-note">
        <strong>Connection details</strong>
        <p>
          REST API: <code>{new URL("api/v1", location.href).href}</code>
          <br />
          <a href="docs" target="_blank" rel="noopener">
            API reference
          </a>
          <br />
          Use the included MCP adapter with your server URL and a token. Tokens
          expire after 90 days and can be revoked here.
        </p>
      </div>
      <button className="subtle-button shortcuts-link" onClick={openShortcuts}>
        <Keyboard size={15} /> Keyboard shortcuts
      </button>
      {error && (
        <div className="error" role="alert">
          <CircleAlert className="error-icon" size={16} />
          <span>{error}</span>
        </div>
      )}
      <details className="account-delete">
        <summary>Delete account</summary>
        <p>
          Permanently remove your tasks, projects, tokens, and Apple
          authorization. Type DELETE to confirm.
        </p>
        <input
          aria-label="Confirm account deletion"
          value={confirm}
          onChange={(e) => setConfirm(e.target.value)}
        />
        <button
          className="danger-button mod-cta"
          disabled={confirm !== "DELETE"}
          onClick={deleteAccount}
        >
          Permanently delete my account
        </button>
      </details>
    </Modal>
  );
}
