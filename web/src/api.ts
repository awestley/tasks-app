/** Work and personal tasks are kept apart; the apps show one space at a time. */
export type Space = "personal" | "work";
export const spaceNames: Record<Space, string> = {
  personal: "Personal",
  work: "Work",
};
/** Copies saved before spaces existed have none: they are personal. */
export const spaceOf = (item: { space?: Space }): Space =>
  item.space ?? "personal";
/** A project holds work to do; a list (packing, meeting prep, gifts) keeps checked items in view. */
export type ProjectKind = "project" | "list";
/** A named group inside a project or list, in display order. */
export type Heading = {
  id: string;
  project_id: string;
  name: string;
  position: number;
};
export type Project = {
  id: string;
  name: string;
  color: string;
  space: Space;
  /** Missing in copies saved before lists existed: those are projects. */
  kind?: ProjectKind;
  /** A key from projectIcons.ts shown in place of the # or pie. Null or unknown: the default mark. */
  icon?: string | null;
  headings?: Heading[];
  /** Deep think: the definition of done. A project with a state is a goal. */
  outcome?: string | null;
  /** Deep think: one line on why the goal matters. */
  why?: string | null;
  /** Deep think: set on goals only; someday and dropped goals stay out of Today. */
  state?: GoalState | null;
  /** Deep think: finishing this task is the goal's done. */
  final_task_id?: string | null;
  /** Deep think: the one startable step Today shows. */
  next_task_id?: string | null;
};
export type GoalState = "active" | "someday" | "dropped";
export const kindOf = (project: { kind?: ProjectKind }): ProjectKind =>
  project.kind ?? "project";
export const headingsOf = (
  project: { headings?: Heading[] } | null | undefined,
) => project?.headings ?? [];
export type ChecklistItem = { id: string; title: string; completed: boolean };
export type Task = {
  id: string;
  title: string;
  description: string;
  project_id: string | null;
  /** One of the project's headings, or none. Missing in copies saved before headings existed. */
  heading_id?: string | null;
  /** Set on a completed recurring task once its next occurrence exists. */
  successor_id?: string | null;
  /** Always the project's space when the task is in a project. */
  space: Space;
  due_date: string | null;
  due_time: string | null;
  time_zone: string;
  reminder_minutes: number | null;
  priority: number;
  labels: string[];
  checklist: ChecklistItem[];
  recurrence: string | null;
  /** "alarm" rings the reminder as an alarm on iPhone; other devices show a notification. */
  alert_style: "notification" | "alarm";
  /** Set by Snooze on a notification; read-only here. */
  snoozed_until: string | null;
  completed: boolean;
  completed_at: string | null;
  created_at: string;
  updated_at: string;
  version: number;
  /** Deep think: an if-then cue, such as "After lunch, I send the NDA". */
  cue?: string | null;
  /** Deep think: an estimate in minutes, labeled as a guess. */
  effort_minutes?: number | null;
  /** Deep think: the plan draft that created the task. */
  origin?: string | null;
  /** How many times the due date moved later. Read-only. */
  push_count?: number;
};
export type Link = {
  id: string;
  ref: string | null;
  title: string;
  url: string | null;
  created_at: string;
};
export type Profile = { id: string; name: string; email: string };
export type Token = {
  id: string;
  name: string;
  created_at: string;
  expires_at: string;
};
export type Session = {
  id: string;
  kind: string;
  created_at: string;
  expires_at: string;
  current: boolean;
};
export class APIError extends Error {
  constructor(
    public status: number,
    message: string,
  ) {
    super(message);
  }
}
/** Network failures and an unreachable app behind the proxy: the request may be retried later. */
export const isOffline = (e: unknown) =>
  e instanceof TypeError ||
  [0, 502, 503, 504].includes((e as APIError)?.status);
/** The server had a problem or asked to wait, which says nothing about the request itself. */
export const isTemporary = (e: unknown) => {
  const status = (e as APIError)?.status;
  return status >= 500 || status === 408 || status === 425 || status === 429;
};
let refreshing: Promise<boolean> | null = null;
/** Inside Personal Command the shell's access token is short-lived; renew it once on a 401. */
function renewShellSession() {
  refreshing ||= fetch("/auth/refresh", {
    method: "POST",
    credentials: "same-origin",
  })
    .then((r) => r.ok)
    .catch(() => false)
    .finally(() => setTimeout(() => (refreshing = null), 5000));
  return refreshing;
}
export async function api<T>(
  path: string,
  method = "GET",
  data?: unknown,
  retry = true,
): Promise<T> {
  // Relative to the page, so the app works at the root and under the shell's /apps/tasks/.
  const response = await fetch(
    (path.startsWith("/auth") ? path : "/api/v1" + path).slice(1),
    {
      method,
      credentials: "same-origin",
      // Recorded in the task history as where a change came from.
      headers:
        data && !(data instanceof FormData)
          ? { "Content-Type": "application/json", "X-Tasks-Client": "web" }
          : { "X-Tasks-Client": "web" },
      body:
        data instanceof FormData
          ? data
          : data
            ? JSON.stringify(data)
            : undefined,
    },
  );
  if (
    response.status === 401 &&
    retry &&
    location.pathname.startsWith("/apps/") &&
    (await renewShellSession())
  )
    return api<T>(path, method, data, false);
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    throw new APIError(
      response.status,
      typeof body.detail === "string"
        ? body.detail
        : response.status >= 500
          ? "The server had a problem. Please try again."
          : "Please check your input and try again.",
    );
  }
  return response.status === 204 ? (undefined as T) : response.json();
}
export async function allTasks(): Promise<Task[]> {
  const results: Task[] = [];
  for (let offset = 0; ; offset += 200) {
    const page = await api<Task[]>(`/tasks?limit=200&offset=${offset}`);
    results.push(...page);
    if (page.length < 200) return results;
  }
}
export function localDate(d = new Date()) {
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
}
export type ParsedTask = {
  title: string;
  due_date: string | null;
  due_time: string | null;
  time_zone: string;
  reminder_minutes: number | null;
  recurrence: string | null;
  priority: number | null;
  labels: string[];
  project_id: string | null;
  recognized: string[];
};
