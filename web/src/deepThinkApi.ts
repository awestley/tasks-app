// Deep think conversations: the API contract, the open-conversation list behind "Resume deep think",
// and the Plan column's rules. Kept free of React and the browser so the unit tests can run them.
// The shared design is docs/deep-think-ui.md.

export type ThinkKind = "plan" | "unstick" | "checkin";
/** What a conversation is about: a project or task to plan, a stuck task, or the daily check-in. */
export type ThinkTarget = {
  kind: ThinkKind;
  project_id?: string;
  task_id?: string;
};
export type Stage =
  "done" | "why" | "obstacle" | "steps" | "first_step" | "review";
export type Change = { id: string; summary: string; undone: boolean };
export type Message = {
  id: string;
  role: "assistant" | "you";
  text: string;
  created_at: string;
  choices?: string[];
  scale?: { min: number; max: number } | null;
  copy_text?: string | null;
  changes?: Change[];
};
export type Conversation = {
  id: string;
  kind: ThinkKind;
  status: "thinking" | "your_turn" | "closed" | "failed";
  error?: string | null;
  title: string;
  /** None for the check-in, which covers both spaces. */
  space: "personal" | "work" | null;
  project_id: string | null;
  task_id: string | null;
  updated_at: string;
  stage: Stage | null;
  draft_id: string | null;
  messages: Message[];
};
export type OpenConversation = Pick<
  Conversation,
  "id" | "kind" | "title" | "project_id" | "task_id" | "space" | "updated_at"
>;

/** The stage line of a plan conversation. Review has no entry: the Plan column is ready then. */
export const STAGES: { stage: Stage; label: string }[] = [
  { stage: "done", label: "Done" },
  { stage: "why", label: "Why" },
  { stage: "obstacle", label: "Obstacle" },
  { stage: "steps", label: "Steps" },
  { stage: "first_step", label: "First step" },
];

/** The open conversation an entry point resumes: same kind, same project or task. */
export function openFor(list: OpenConversation[], target: ThinkTarget) {
  return (
    list.find(
      (c) =>
        c.kind === target.kind &&
        (target.kind === "checkin" ||
          (target.task_id
            ? c.task_id === target.task_id
            : c.project_id === target.project_id && !c.task_id)),
    ) ?? null
  );
}

/** The body of POST /conversations. */
export function startBody(target: ThinkTarget) {
  return {
    kind: target.kind,
    ...(target.project_id ? { project_id: target.project_id } : {}),
    ...(target.task_id ? { task_id: target.task_id } : {}),
  };
}

/**
 * A notification's link: ?deepthink=checkin, ?deepthink=unstick&task=<id>, or ?deepthink=plan with
 * task=<id> or project=<id>.
 */
export function readThinkParam(query: string): ThinkTarget | null {
  const params = new URLSearchParams(query);
  const kind = params.get("deepthink");
  const task = params.get("task");
  const project = params.get("project");
  if (kind === "checkin") return { kind };
  if (kind === "unstick" && task) return { kind, task_id: task };
  if (kind === "plan" && task) return { kind, task_id: task };
  if (kind === "plan" && project) return { kind, project_id: project };
  return null;
}

/** Waits until a conversation is the person's turn again. */
export const isThinking = (c: Conversation | null) => c?.status === "thinking";
/** Quick replies and the scale belong to the latest assistant message, and only while it waits. */
export function latestAsk(c: Conversation | null): Message | null {
  if (!c || c.status !== "your_turn") return null;
  const last = c.messages[c.messages.length - 1];
  return last?.role === "assistant" ? last : null;
}

/* ---------- the Plan column ---------- */

export type PlanItem = {
  id: string;
  title: string;
  description: string;
  kind: "step" | "final" | "milestone";
  milestone: string | null;
  due_date: string | null;
  due_time: string | null;
  cue: string | null;
  effort_minutes: number | null;
  priority: number;
  status: "proposed" | "accepted" | "edited" | "rejected";
  task_id: string | null;
};
export type PlanDraft = {
  id: string;
  kind: string;
  project_id: string | null;
  name?: string | null;
  space: "personal" | "work";
  outcome: string | null;
  why: string | null;
  items: PlanItem[];
  status: string;
};
/** What the person did to an item in the Plan column. Untouched items are included as proposed. */
export type ItemEdit = { include?: boolean; removed?: boolean; title?: string };
export type ItemEdits = Record<string, ItemEdit>;

/** Matches the server's MAX_APPLY_STEPS: steps of one milestone written in one apply. */
const MAX_APPLY_STEPS = 10;

const titleOf = (item: PlanItem, edits: ItemEdits) =>
  edits[item.id]?.title ?? item.title;
/** Shown and counted: not removed, and not rejected earlier in a past apply. */
const visible = (item: PlanItem, edits: ItemEdits) =>
  !edits[item.id]?.removed && !(item.status === "rejected" && !item.task_id);
export const included = (item: PlanItem, edits: ItemEdits) =>
  visible(item, edits) && !item.task_id && (edits[item.id]?.include ?? true);
export const isEdited = (item: PlanItem, edits: ItemEdits) =>
  item.status === "edited" ||
  (edits[item.id]?.title !== undefined &&
    edits[item.id]!.title!.trim() !== item.title);

/**
 * The items an apply writes now, as the server picks them: the included final task, and the included
 * steps of the earliest milestone that has any, at most ten. Milestones are kept in the draft, never written.
 */
export function batch(draft: PlanDraft, edits: ItemEdits) {
  const steps = draft.items.filter(
    (i) => i.kind === "step" && included(i, edits),
  );
  const first = currentMilestone(steps);
  const now = steps
    .filter((s) => (s.milestone ?? "") === first)
    .slice(0, MAX_APPLY_STEPS);
  const final = draft.items.find(
    (i) => i.kind === "final" && included(i, edits),
  );
  return final ? [...now, final] : now;
}

/** The milestone whose steps an apply writes now, as the server picks it: steps without one come first. */
function currentMilestone(steps: PlanItem[]) {
  const order = ["", ...steps.map((s) => s.milestone ?? "").filter(Boolean)];
  return order.find((name) => steps.some((s) => (s.milestone ?? "") === name));
}

/**
 * The Plan column's sections, in order: Done when, Next steps, Later. Next steps are the steps of the
 * milestone the next apply writes (unchecked ones stay in place), and Next marks the first one it writes.
 */
export function planSections(draft: PlanDraft, edits: ItemEdits) {
  const shown = draft.items.filter((i) => visible(i, edits));
  const final = shown.find((i) => i.kind === "final") ?? null;
  const steps = shown.filter((i) => i.kind === "step");
  const open = steps.filter((s) => !s.task_id);
  const now = currentMilestone(open.filter((s) => included(s, edits)));
  const milestone = now ?? currentMilestone(open) ?? "";
  const next = steps.filter(
    (s) => s.task_id || (s.milestone ?? "") === milestone,
  );
  const later = shown.filter(
    (i) => i.kind === "milestone" || (i.kind === "step" && !next.includes(i)),
  );
  const nextId = batch(draft, edits).find((i) => i.kind === "step")?.id ?? null;
  return { final, next, later, nextId };
}

/**
 * Edits a plan starts with: a goal that already has an open final task keeps it, so the draft's final
 * item starts unchecked (the server refuses a second one).
 */
export function startingEdits(draft: PlanDraft, hasOpenFinal: boolean) {
  const edits: ItemEdits = {};
  if (hasOpenFinal)
    for (const i of draft.items)
      if (i.kind === "final" && !i.task_id) edits[i.id] = { include: false };
  return edits;
}

/** Plan edits survive closing the drawer: kept per draft until the page reloads. */
const kept = new Map<string, ItemEdits>();
export const keptEdits = (draftId: string) => kept.get(draftId);
export const keepEdits = (draftId: string, edits: ItemEdits) =>
  kept.set(draftId, edits);

/** How many tasks "Add N tasks" writes. */
export const addCount = (draft: PlanDraft, edits: ItemEdits) =>
  batch(draft, edits).length;

/** The body of POST /plans/{id}/apply: every undecided item accepted, edited or rejected. */
export function applyBody(draft: PlanDraft, edits: ItemEdits) {
  const decisions = draft.items
    .filter((i) => !i.task_id)
    .map((item) => {
      if (!included(item, edits))
        return { item_id: item.id, decision: "reject" as const };
      const title = titleOf(item, edits).replace(/\s+/g, " ").trim();
      return title && title !== item.title
        ? {
            item_id: item.id,
            decision: "edit" as const,
            changes: { title },
          }
        : { item_id: item.id, decision: "accept" as const };
    });
  return {
    decisions,
    next_item_id: planSections(draft, edits).nextId,
  };
}

/** "about 20 min (guess)", "about 1 h 30 min (guess)" */
export function effortLabel(minutes: number | null | undefined) {
  if (!minutes) return null;
  const h = Math.floor(minutes / 60),
    m = minutes % 60;
  const amount = h ? (m ? `${h} h ${m} min` : `${h} h`) : `${m} min`;
  return `about ${amount} (guess)`;
}

/** A change to the draft that the Plan segment's dot follows. */
export const draftKey = (draft: PlanDraft | null) =>
  draft
    ? JSON.stringify(
        draft.items.map((i) => [i.id, i.title, i.kind, i.status, i.cue]),
      )
    : "";

/* ---------- open conversations, for "Resume deep think" ---------- */

let open: OpenConversation[] = [];
const listeners = new Set<() => void>();
export const openConversations = () => open;
export function setOpenConversations(next: OpenConversation[]) {
  open = next;
  listeners.forEach((fn) => fn());
}
export function subscribeOpen(fn: () => void) {
  listeners.add(fn);
  return () => {
    listeners.delete(fn);
  };
}
/** Keep the list in step with one conversation just read. */
export function trackConversation(c: Conversation) {
  const rest = open.filter((o) => o.id !== c.id);
  setOpenConversations(
    c.status === "closed"
      ? rest
      : [
          {
            id: c.id,
            kind: c.kind,
            title: c.title,
            project_id: c.project_id,
            task_id: c.task_id,
            space: c.space,
            updated_at: c.updated_at,
          },
          ...rest,
        ],
  );
}
