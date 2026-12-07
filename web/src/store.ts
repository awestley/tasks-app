// The app's data: a local replica of tasks and projects, and an outbox of writes.
//
// Every change shows at once: it is applied to the replica as a pending operation and sent in the
// background, one at a time, in order. Offline, operations wait in the outbox and replay when the
// server is reachable again. Versions are taken from the last server copy when an operation is sent,
// so quick edits never conflict with each other. Only changed fields are sent, so when another
// device changed the task (409), the change is re-applied on top of the newer copy, field by field.
//
// The replica and outbox live in localStorage, so every open view of the app in this browser (a
// Tasks column, the companion, a tab) shows the same thing, and a reload or a cold start offline
// opens straight to your tasks. Only one view sends the outbox at a time (Web Locks).
import { useSyncExternalStore } from "react";
import {
  api,
  allTasks,
  APIError,
  isOffline,
  isTemporary,
  type ChecklistItem,
  type Heading,
  type Profile,
  type ProjectKind,
  spaceOf,
  type Project,
  type Space,
  type Task,
} from "./api";
import { mergeChecklist } from "./checklist";
import type { VoiceConfig } from "./voice";

export type Config = {
  apple_enabled: boolean;
  dev_login: boolean;
  shell?: boolean;
};
type TaskFields = Omit<
  Task,
  | "id"
  | "completed"
  | "completed_at"
  | "created_at"
  | "updated_at"
  | "version"
  | "snoozed_until"
  | "push_count"
  | "origin"
>;
export type TaskChanges = Partial<TaskFields> & {
  completed?: boolean;
  /** Reopening right after completing: the server also removes an untouched recurring successor. */
  undo?: boolean;
  /** The list a checklist edit started from, to merge it with changes made elsewhere meanwhile. */
  checklistBase?: ChecklistItem[];
};
type Op = { op: string; at: number } & (
  | { kind: "create"; task: Task }
  | { kind: "patch"; id: string; changes: TaskChanges; base?: ChecklistItem[] }
  | { kind: "delete"; id: string }
  | { kind: "project-create"; project: Project }
  | {
      kind: "project-patch";
      id: string;
      changes: ProjectChanges;
    }
  | { kind: "project-delete"; id: string }
  | { kind: "heading-create"; heading: Heading }
  | { kind: "heading-patch"; id: string; changes: HeadingChanges }
  | { kind: "heading-delete"; id: string }
);
type Replica = {
  user: Profile;
  tasks: Task[];
  projects: Project[];
  saved: number;
};
export type ProjectChanges = Partial<
  Pick<
    Project,
    | "name"
    | "color"
    | "space"
    | "kind"
    | "outcome"
    | "why"
    | "state"
    | "final_task_id"
    | "next_task_id"
  >
>;
export type HeadingChanges = Partial<Pick<Heading, "name" | "position">>;
const byPosition = (a: Heading, b: Heading) => a.position - b.position;
/** The project that has this heading. */
const headingOwner = (projects: Iterable<Project>, headingId: string) => {
  for (const p of projects)
    if (p.headings?.some((h) => h.id === headingId)) return p;
  return null;
};
/** A project with one heading added, changed or taken out. */
function withHeadings(
  project: Project,
  change: (headings: Heading[]) => Heading[],
): Project {
  return {
    ...project,
    headings: change(project.headings ?? []).sort(byPosition),
  };
}
export type Phase = "loading" | "signed-out" | "ready";
export type State = {
  phase: Phase;
  user: Profile | null;
  config: Config;
  tasks: Task[];
  projects: Project[];
  /** The space this browser shows: work and personal tasks are never listed together. */
  space: Space;
  /** Writes not yet on the server. */
  pending: number;
  online: boolean;
  /** The server had a problem with the last write, which is kept and sent again. */
  retrying: boolean;
  /** The session ended (inside the shell: sign in again there). */
  expired: boolean;
  /** A write the server refused, to show once. */
  problem: string;
  bootError: string;
  /** What the server offers for voice capture, once known. */
  voice: VoiceConfig | null;
  /**
   * How much of deep think planning is on: 0 records history only, 1 adds goals in Claude, 2 shows
   * plans in the app (next steps, progress, Stuck, waiting), 3 adds follow-ups.
   */
  planning: number;
};

const REPLICA = "tasks.replica.v1";
const OUTBOX = "tasks.outbox.v1";
/** Written when someone signs out, so other views of the app in this browser do too. */
const SIGNED_OUT = "tasks.signed-out";
/** The space this browser shows, shared by every view of the app in it. */
const SPACE = "tasks.space";
/** The planning phase last read from the server. */
const PLANNING = "tasks.planning.v1";
const read = <T>(key: string): T | null => {
  try {
    return JSON.parse(localStorage.getItem(key) || "null");
  } catch {
    return null;
  }
};
const storageWorks = (() => {
  try {
    localStorage.setItem("tasks.probe", "1");
    localStorage.removeItem("tasks.probe");
    return true;
  } catch {
    return false;
  }
})();
/** The outbox as every view in this browser sees it. */
const storedQueue = (): Op[] =>
  storageWorks && !unsaved ? read<Op[]>(OUTBOX) || [] : queue;
const write = (key: string, value: unknown) => {
  try {
    if (value === null) localStorage.removeItem(key);
    else localStorage.setItem(key, JSON.stringify(value));
    return true;
  } catch {
    return false; // private mode or full: the app still works for this session
  }
};

let server: { tasks: Task[]; projects: Project[] } = {
  tasks: [],
  projects: [],
};
let queue: Op[] = read<Op[]>(OUTBOX) || [];
/** Storage is full, so the outbox is only in this view's memory until it can be saved again. */
let unsaved = false;
let state: State = {
  phase: "loading",
  user: null,
  config: { apple_enabled: false, dev_login: false },
  tasks: [],
  projects: [],
  space: read<Space>(SPACE) === "work" ? "work" : "personal",
  pending: queue.length,
  online: true,
  retrying: false,
  expired: false,
  problem: "",
  bootError: "",
  voice: null,
  planning: read<number>(PLANNING) ?? 0,
};
const listeners = new Set<() => void>();
function emit(partial: Partial<State> = {}) {
  const view = overlay();
  state = { ...state, ...partial, ...view, pending: queue.length };
  listeners.forEach((fn) => fn());
}
const subscribe = (fn: () => void) => {
  listeners.add(fn);
  return () => listeners.delete(fn);
};
export const getState = () => state;
export function useStore<T>(select: (s: State) => T): T {
  return useSyncExternalStore(subscribe, () => select(state));
}

/* ---------- replica ---------- */

function saveReplica() {
  if (!state.user) return;
  write(REPLICA, {
    user: state.user,
    tasks: server.tasks,
    projects: server.projects,
    saved: Date.now(),
  } satisfies Replica);
}
function saveQueue() {
  const value = queue.length ? queue : null;
  // Unsent changes matter more than the replica, which can be downloaded again.
  const saved =
    write(OUTBOX, value) || (write(REPLICA, null) && write(OUTBOX, value));
  const warn = !saved && !unsaved && storageWorks;
  unsaved = !saved;
  if (warn)
    emit({
      problem:
        "Browser storage is full. Keep this page open until your changes sync.",
    });
}
const nowIso = () => new Date().toISOString().replace("Z", "");

/** Server data with the outbox applied on top: what the user should see. */
function overlay() {
  if (!queue.length) return { tasks: server.tasks, projects: server.projects };
  const tasks = new Map(server.tasks.map((t) => [t.id, t]));
  const projects = new Map(server.projects.map((p) => [p.id, p]));
  for (const op of queue) {
    if (op.kind === "create") {
      if (!tasks.has(op.task.id)) tasks.set(op.task.id, op.task);
    } else if (op.kind === "patch") {
      const t = tasks.get(op.id);
      if (!t) continue;
      const { undo: _undo, ...changes } = op.changes;
      const next: Task = {
        ...t,
        ...changes,
        updated_at: new Date(op.at).toISOString().replace("Z", ""),
      };
      // A project decides the space, and a new space alone leaves the project.
      const project = next.project_id ? projects.get(next.project_id) : null;
      if (project && spaceOf(project) !== spaceOf(next)) {
        if (changes.space && changes.project_id === undefined)
          next.project_id = null;
        else next.space = spaceOf(project);
      }
      // Then, as the server does: a heading alone moves the task into the heading's project and space.
      if (changes.heading_id && changes.project_id === undefined) {
        const owner = headingOwner(projects.values(), changes.heading_id);
        if (owner) {
          next.project_id = owner.id;
          next.space = spaceOf(owner);
        }
      }
      // Leaving the project without a new heading leaves the heading too.
      if (changes.heading_id === undefined && next.project_id !== t.project_id)
        next.heading_id = null;
      if (changes.completed === true && !t.completed) {
        next.completed_at = nowIso();
        next.checklist = next.checklist.map((i) => ({ ...i, completed: true }));
      } else if (changes.completed === false) next.completed_at = null;
      tasks.set(op.id, next);
    } else if (op.kind === "delete") tasks.delete(op.id);
    else if (op.kind === "project-create") {
      if (!projects.has(op.project.id)) projects.set(op.project.id, op.project);
    } else if (op.kind === "project-patch") {
      const p = projects.get(op.id);
      if (p) projects.set(op.id, { ...p, ...op.changes });
      const space = op.changes.space;
      if (p && space)
        for (const [id, t] of tasks)
          if (t.project_id === op.id && spaceOf(t) !== space)
            tasks.set(id, { ...t, space });
    } else if (op.kind === "project-delete") {
      projects.delete(op.id);
      for (const [id, t] of tasks)
        if (t.project_id === op.id)
          tasks.set(id, { ...t, project_id: null, heading_id: null });
    } else if (op.kind === "heading-create") {
      const p = projects.get(op.heading.project_id);
      if (p && !p.headings?.some((h) => h.id === op.heading.id))
        projects.set(
          p.id,
          withHeadings(p, (hs) => [...hs, op.heading]),
        );
    } else if (op.kind === "heading-patch") {
      const p = headingOwner(projects.values(), op.id);
      if (p)
        projects.set(
          p.id,
          withHeadings(p, (hs) =>
            hs.map((h) => (h.id === op.id ? { ...h, ...op.changes } : h)),
          ),
        );
    } else if (op.kind === "heading-delete") {
      const p = headingOwner(projects.values(), op.id);
      if (p)
        projects.set(
          p.id,
          withHeadings(p, (hs) => hs.filter((h) => h.id !== op.id)),
        );
      for (const [id, t] of tasks)
        if (t.heading_id === op.id) tasks.set(id, { ...t, heading_id: null });
    }
  }
  return { tasks: [...tasks.values()], projects: [...projects.values()] };
}

/* ---------- loading ---------- */

let refreshing: Promise<void> | null = null;
let refreshAgain = false;
/** What GET /tasks/revision returns when the server has exactly the tasks held here. */
function localRevision() {
  let latest = "";
  for (const task of server.tasks)
    if (task.updated_at > latest) latest = task.updated_at;
  return `${server.tasks.length}:${latest}`;
}
/** Fetch everything from the server into the replica. */
export function refresh(): Promise<void> {
  if (refreshing) {
    refreshAgain = true;
    return refreshing;
  }
  const who = state.user;
  refreshing = (async () => {
    try {
      // Live updates and focus refresh often. Projects are small, and tasks download only if they changed.
      const [{ revision }, projects] = await Promise.all([
        api<{ revision: string }>("/tasks/revision"),
        api<Project[]>("/projects"),
      ]);
      const sameTasks = revision === localRevision();
      const sameProjects =
        JSON.stringify(projects) === JSON.stringify(server.projects);
      if (!sameTasks || !sameProjects) {
        server = {
          tasks: sameTasks ? server.tasks : await allTasks(),
          projects,
        };
        saveReplica();
      }
      emit({ online: true, expired: false });
    } catch (e) {
      // A refusal from before someone signed in says nothing about the session they have now.
      if (state.user === who) handleFailure(e);
    } finally {
      refreshing = null;
      if (refreshAgain) {
        refreshAgain = false;
        setTimeout(refresh, 50);
      }
    }
  })();
  return refreshing;
}
let refreshTimer: ReturnType<typeof setTimeout> | undefined;
export function refreshSoon(ms = 150) {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(refresh, ms);
}

function handleFailure(e: unknown) {
  if (isOffline(e)) emit({ online: false });
  else if ((e as APIError).status === 401) {
    if (state.config.shell || location.pathname.startsWith("/apps/"))
      emit({ expired: true });
    else sessionEnded();
  } else emit({ problem: (e as Error).message });
}

/** Ask once per sign-in how much of planning is on. Kept, so a reload shows the same views at once. */
function loadPlanning() {
  api<{ phase: number }>("/planning/settings").then(
    ({ phase }) => {
      write(PLANNING, phase);
      emit({ planning: phase });
    },
    // A server without planning: everything stays as it was.
    (e) => {
      if ((e as APIError).status === 404) {
        write(PLANNING, 0);
        emit({ planning: 0 });
      }
    },
  );
}
export async function setPlanning(phase: number) {
  const saved = await api<{ phase: number }>("/planning/settings", "PUT", {
    phase,
  });
  write(PLANNING, saved.phase);
  emit({ planning: saved.phase });
}

/** Ask once per sign-in which voice features the server has. Offline, voice stays hidden. */
function loadVoice() {
  if (state.voice) return;
  api<VoiceConfig>("/voice").then(
    (voice) => emit({ voice }),
    () => {},
  );
}

function signedOut() {
  closeLive();
  server = { tasks: [], projects: [] };
  queue = [];
  saveQueue();
  write(REPLICA, null);
  emit({
    phase: "signed-out",
    user: null,
    expired: false,
    retrying: false,
    voice: null,
    planning: 0,
  });
  write(PLANNING, null);
}

/**
 * The server ended the session, which the person did not ask for. Writes it has not received wait for
 * the next sign-in, with the replica saying whose they are in case someone else signs in instead.
 */
function sessionEnded() {
  if (!queue.length) return signedOut();
  closeLive();
  server = { tasks: [], projects: [] };
  emit({ phase: "signed-out", user: null, expired: false, retrying: false });
}

export async function boot() {
  const replica = read<Replica>(REPLICA);
  if (replica?.user) {
    // Open straight to the last known tasks; the server catches up behind them.
    server = { tasks: replica.tasks, projects: replica.projects };
    emit({ phase: "ready", user: replica.user });
  }
  try {
    const config = await api<Config>("/auth/config").catch((e) => {
      if (isOffline(e)) throw e;
      return state.config;
    });
    emit({ config });
    const user = await api<Profile>("/me");
    if (replica?.user && replica.user.id !== user.id) {
      server = { tasks: [], projects: [] };
      queue = [];
      saveQueue();
    }
    emit({ user, phase: "ready", online: true });
    openLive();
    loadVoice();
    loadPlanning();
    await refresh();
    flush();
  } catch (e) {
    if (isOffline(e)) {
      if (replica?.user) emit({ online: false });
      else
        emit({
          phase: "signed-out",
          online: false,
          bootError:
            "Can’t reach the server. Check your connection and try again.",
        });
    } else if ((e as APIError).status === 401) {
      if (
        replica?.user &&
        (state.config.shell || location.pathname.startsWith("/apps/"))
      )
        emit({ expired: true });
      else sessionEnded();
    } else
      emit({
        phase: state.user ? "ready" : "signed-out",
        bootError: (e as Error).message,
      });
  }
  const authError = new URLSearchParams(location.search).get("auth_error");
  if (authError) {
    // Out of the address, so the message does not come back on reload.
    history.replaceState(null, "", location.pathname + location.hash);
    emit({
      bootError:
        authError === "denied"
          ? "This Apple account is not allowed on this server."
          : "Apple sign-in was interrupted or expired. Please try again.",
    });
  }
}

export async function signedIn() {
  const user = await api<Profile>("/me");
  const owner = read<Replica>(REPLICA)?.user;
  if (owner && owner.id !== user.id) {
    queue = [];
    saveQueue();
  }
  emit({ user, phase: "ready", bootError: "", online: true });
  openLive();
  loadVoice();
  loadPlanning();
  await refresh();
  flush();
}

export async function signOut(action: () => Promise<void>) {
  await action();
  signedOut();
  // Only when someone chose to. An ended session is left for each view to find, because a late refusal
  // in one view could otherwise end a newer session here and clear the outbox the views share.
  write(SIGNED_OUT, Date.now());
}

export const clearProblem = () => emit({ problem: "" });
/** Show the other space in every view of the app in this browser. */
export function setSpace(space: Space) {
  if (space === state.space) return;
  write(SPACE, space);
  emit({ space });
}

/* ---------- live updates ---------- */

let live = false;
let source: EventSource | null = null;
let fallback: ReturnType<typeof setInterval> | undefined;
/** The stream dropped, so changes may have been missed by the time it is back. */
let missed = false;
/** Open the stream when there is someone signed in and the page is showing. */
function openLive() {
  if (
    !live ||
    source ||
    typeof EventSource === "undefined" ||
    !state.user ||
    document.visibilityState === "hidden"
  )
    return;
  const stream = new EventSource("api/v1/events");
  source = stream;
  stream.onmessage = () => refreshSoon();
  stream.onopen = () => {
    clearInterval(fallback);
    fallback = undefined;
    if (missed) refreshSoon(0);
    missed = false;
  };
  stream.onerror = () => {
    missed = true;
    // The browser reconnects by itself, unless the server refused (the session or shell token ended).
    // Refreshing then shows which: it ends the session, or renews the shell token for the next attempt.
    if (stream.readyState === EventSource.CLOSED && source === stream) {
      source = null;
      refresh();
    }
    // Poll meanwhile so nothing is missed.
    fallback ||= setInterval(() => {
      refresh();
      flush();
      openLive();
    }, 30000);
  };
}
function closeLive() {
  source?.close();
  source = null;
  clearInterval(fallback);
  fallback = undefined;
}
/** Follow changes from other views and devices. Pauses while the page is hidden. */
export function startLive() {
  if (live) return;
  live = true;
  const wake = () => {
    if (document.visibilityState === "hidden") return closeLive();
    openLive();
    refreshSoon(0);
    flush();
  };
  document.addEventListener("visibilitychange", wake);
  window.addEventListener("online", wake);
  window.addEventListener("focus", () => refreshSoon(0));
  // Another view of the app in this browser changed the replica or the outbox.
  window.addEventListener("storage", (e) => {
    if (e.key === SIGNED_OUT) {
      if (e.newValue && state.user) signedOut();
    } else if (e.key === REPLICA) {
      const replica = read<Replica>(REPLICA);
      if (replica && state.user && replica.user.id === state.user.id) {
        server = { tasks: replica.tasks, projects: replica.projects };
        emit();
      }
    } else if (e.key === SPACE) {
      emit({ space: read<Space>(SPACE) === "work" ? "work" : "personal" });
    } else if (e.key === OUTBOX && !unsaved) {
      queue = read<Op[]>(OUTBOX) || [];
      emit();
    }
  });
  openLive();
  setInterval(() => {
    if (queue.length && document.visibilityState !== "hidden") flush();
  }, 15000);
}

/* ---------- outbox ---------- */

const opId = () => crypto.randomUUID();
function enqueue(op: Op) {
  queue = [...storedQueue(), op];
  coalesce();
  saveQueue();
  emit();
  flush();
}
/** Merge a new edit into an earlier queued edit of the same task that has not been sent yet. */
function coalesce() {
  const last = queue[queue.length - 1];
  if (last?.kind !== "patch" || "completed" in last.changes) return;
  // A move without a heading leaves the heading, as on the server. Merged into an earlier change that set a
  // heading, it must say so, or the server would refuse the pair or put the task back under the heading.
  const later: TaskChanges =
    ("project_id" in last.changes || "space" in last.changes) &&
    !("heading_id" in last.changes)
      ? { ...last.changes, heading_id: null }
      : last.changes;
  // Never into the first operation: some view may be sending it right now.
  for (let i = queue.length - 2; i >= 1; i--) {
    const op = queue[i];
    if (op.kind === "patch" && op.id === last.id) {
      if ("completed" in op.changes) break;
      queue[i] = {
        ...op,
        changes: { ...op.changes, ...later },
        base: op.base ?? last.base,
      };
      queue.pop();
      return;
    }
    if (op.kind === "create" && op.task.id === last.id) {
      queue[i] = { ...op, task: { ...op.task, ...later } };
      queue.pop();
      return;
    }
    // A later edit can name a project or heading made in between, so it can't move before it.
    if (
      ("id" in op && op.id === last.id) ||
      op.kind.startsWith("project") ||
      op.kind.startsWith("heading")
    )
      break;
  }
}

let flushing = false;
export function flush() {
  if (flushing || !queue.length || !state.user) return;
  flushing = true;
  const run = async () => {
    for (;;) {
      queue = storedQueue();
      const op = queue[0];
      if (!op) {
        if (state.retrying) emit({ retrying: false });
        break;
      }
      try {
        await send(op);
      } catch (e) {
        if (isOffline(e)) {
          emit({ online: false });
          break;
        }
        const status = (e as APIError).status;
        if (status === 401) {
          handleFailure(e);
          break;
        }
        if (isTemporary(e)) {
          // Keep it and try again: nothing says this change is wrong.
          emit({ retrying: true });
          break;
        }
        // Refused (a conflict, a deleted item, bad input): drop it and show the server's copy.
        drop(op);
        emit({
          problem:
            status === 409
              ? "This task changed on another device. Showing the latest."
              : status === 404
                ? ""
                : (e as Error).message,
        });
        refreshSoon(0);
        continue;
      }
      drop(op);
      saveReplica();
      emit({ online: true, retrying: false });
    }
  };
  const done = () => {
    flushing = false;
  };
  if (navigator.locks?.request)
    navigator.locks.request("tasks-outbox", run).then(done, done);
  else run().then(done, done);
}
function drop(op: Op) {
  queue = storedQueue().filter((o) => o.op !== op.op);
  saveQueue();
}
const upsert = <T extends { id: string }>(list: T[], item: T) =>
  list.some((x) => x.id === item.id)
    ? list.map((x) => (x.id === item.id ? item : x))
    : [...list, item];
const serverVersion = (id: string) =>
  server.tasks.find((t) => t.id === id)?.version;

async function mergeOn409<T>(
  id: string,
  write: (version: number) => Promise<T>,
): Promise<T> {
  const base = serverVersion(id);
  if (base === undefined) throw new APIError(404, "");
  try {
    return await write(base);
  } catch (e) {
    if ((e as APIError).status !== 409) throw e;
    await refresh();
    const fresh = serverVersion(id);
    if (fresh === undefined) throw new APIError(404, "");
    return write(fresh);
  }
}

/** The changes to send now: a checklist is merged with what happened to it elsewhere since. */
function changesToSend(op: Extract<Op, { kind: "patch" }>) {
  const current = server.tasks.find((t) => t.id === op.id);
  if (!op.changes.checklist || !op.base || !current) return op.changes;
  const checklist = mergeChecklist(
    op.base,
    op.changes.checklist,
    current.checklist,
  );
  return { ...op.changes, checklist };
}

async function send(op: Op) {
  if (op.kind === "create") {
    const {
      id,
      title,
      description,
      project_id,
      space,
      due_date,
      due_time,
      time_zone,
    } = op.task;
    const { reminder_minutes, priority, labels, checklist, recurrence } =
      op.task;
    const alert_style = op.task.alert_style ?? "notification";
    const { completed, completed_at } = op.task;
    const task = await api<Task>("/tasks", "POST", {
      id,
      title,
      description,
      project_id,
      heading_id: op.task.heading_id ?? null,
      space: space ?? "personal",
      due_date,
      due_time,
      time_zone,
      reminder_minutes,
      priority,
      labels,
      checklist,
      recurrence,
      alert_style,
      ...(completed ? { completed, completed_at } : {}),
      // Planning fields set before the task reached the server; left out when empty.
      ...(op.task.cue ? { cue: op.task.cue } : {}),
      ...(op.task.effort_minutes
        ? { effort_minutes: op.task.effort_minutes }
        : {}),
    });
    server = { ...server, tasks: upsert(server.tasks, task) };
  } else if (op.kind === "patch") {
    if (serverVersion(op.id) === undefined) await refresh();
    // Only the changed fields are sent, so a 409 (changed on another device) merges field by field:
    // fetch the newer copy and apply these fields on top of it. A checklist merges item by item.
    const task = await mergeOn409(op.id, (version) =>
      api<Task>(`/tasks/${op.id}`, "PATCH", { ...changesToSend(op), version }),
    );
    server = { ...server, tasks: upsert(server.tasks, task) };
    if (op.changes.completed !== undefined && task.recurrence) refreshSoon(300);
  } else if (op.kind === "delete") {
    if (serverVersion(op.id) !== undefined)
      await mergeOn409(op.id, (version) =>
        api(`/tasks/${op.id}?version=${version}`, "DELETE"),
      );
    server = { ...server, tasks: server.tasks.filter((t) => t.id !== op.id) };
  } else if (op.kind === "project-create") {
    const { headings: _headings, ...fields } = op.project;
    const project = await api<Project>("/projects", "POST", fields);
    server = { ...server, projects: upsert(server.projects, project) };
  } else if (op.kind === "project-patch") {
    const project = await api<Project>(
      `/projects/${op.id}`,
      "PATCH",
      op.changes,
    );
    server = { ...server, projects: upsert(server.projects, project) };
  } else if (op.kind === "project-delete") {
    await api(`/projects/${op.id}`, "DELETE").catch((e) => {
      if ((e as APIError).status !== 404) throw e;
    });
    server = {
      tasks: server.tasks.map((t) =>
        t.project_id === op.id
          ? { ...t, project_id: null, heading_id: null }
          : t,
      ),
      projects: server.projects.filter((p) => p.id !== op.id),
    };
    refreshSoon(300);
  } else if (op.kind === "heading-create") {
    const { id, project_id, name } = op.heading;
    const heading = await api<Heading>(
      `/projects/${project_id}/headings`,
      "POST",
      { id, name },
    );
    putHeading(heading);
  } else if (op.kind === "heading-patch") {
    const heading = await api<Heading>(
      `/headings/${op.id}`,
      "PATCH",
      op.changes,
    );
    putHeading(heading);
  } else if (op.kind === "heading-delete") {
    await api(`/headings/${op.id}`, "DELETE").catch((e) => {
      if ((e as APIError).status !== 404) throw e;
    });
    server = {
      tasks: server.tasks.map((t) =>
        t.heading_id === op.id ? { ...t, heading_id: null } : t,
      ),
      projects: server.projects.map((p) =>
        p.headings?.some((h) => h.id === op.id)
          ? withHeadings(p, (hs) => hs.filter((h) => h.id !== op.id))
          : p,
      ),
    };
    // Its tasks have new versions on the server.
    refreshSoon(300);
  }
}
function putHeading(heading: Heading) {
  server = {
    ...server,
    projects: server.projects.map((p) =>
      p.id === heading.project_id
        ? withHeadings(p, (hs) => [
            ...hs.filter((h) => h.id !== heading.id),
            heading,
          ])
        : p,
    ),
  };
}

/* ---------- writes ---------- */

export const blankTask = (): TaskFields => ({
  title: "",
  description: "",
  project_id: null,
  heading_id: null,
  space: state.space,
  due_date: null,
  due_time: null,
  time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
  reminder_minutes: null,
  priority: 4,
  labels: [],
  checklist: [],
  recurrence: null,
  alert_style: "notification",
});

export function createTask(
  fields: Partial<TaskFields> &
    Partial<Pick<Task, "id" | "completed" | "completed_at">>,
): Task {
  const stamp = nowIso();
  const task: Task = {
    ...blankTask(),
    ...fields,
    id: fields.id || crypto.randomUUID(),
    completed: fields.completed ?? false,
    completed_at: fields.completed_at ?? null,
    snoozed_until: null,
    created_at: stamp,
    updated_at: stamp,
    version: 1,
  };
  enqueue({ op: opId(), at: Date.now(), kind: "create", task });
  return task;
}
export function patchTask(
  id: string,
  { checklistBase: base, ...changes }: TaskChanges,
) {
  enqueue({
    op: opId(),
    at: Date.now(),
    kind: "patch",
    id,
    changes,
    ...(base ? { base } : {}),
  });
}
export function deleteTask(id: string) {
  enqueue({ op: opId(), at: Date.now(), kind: "delete", id });
}
export function createProject(
  name: string,
  color: string,
  space: Space = state.space,
  kind: ProjectKind = "project",
): Project {
  const project: Project = {
    id: crypto.randomUUID(),
    name,
    color,
    space,
    kind,
    headings: [],
  };
  enqueue({ op: opId(), at: Date.now(), kind: "project-create", project });
  return project;
}
export function patchProject(id: string, changes: ProjectChanges) {
  enqueue({ op: opId(), at: Date.now(), kind: "project-patch", id, changes });
}
export function deleteProject(id: string) {
  enqueue({ op: opId(), at: Date.now(), kind: "project-delete", id });
}
export function createHeading(projectId: string, name: string): Heading {
  const project = state.projects.find((p) => p.id === projectId);
  const last = project?.headings?.at(-1)?.position;
  const heading: Heading = {
    id: crypto.randomUUID(),
    project_id: projectId,
    name,
    position: last === undefined ? 0 : last + 1,
  };
  enqueue({ op: opId(), at: Date.now(), kind: "heading-create", heading });
  return heading;
}
export function patchHeading(id: string, changes: HeadingChanges) {
  enqueue({ op: opId(), at: Date.now(), kind: "heading-patch", id, changes });
}
export function deleteHeading(id: string) {
  enqueue({ op: opId(), at: Date.now(), kind: "heading-delete", id });
}
/** Wait until the outbox is empty (or it can't be sent right now). */
export function settled(): Promise<void> {
  return new Promise((resolve) => {
    const check = () => {
      if (!state.pending || !state.online || state.retrying) {
        off();
        resolve();
      }
    };
    const off = subscribe(check);
    check();
  });
}
