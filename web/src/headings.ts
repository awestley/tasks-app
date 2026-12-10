// Headings and list progress, kept free of React so the rules can be tested on their own.
import type { Heading, Project, Task } from "./api";

/** A checked recurring item whose next occurrence exists: lists show only the next one. */
export const superseded = (t: Pick<Task, "completed" | "successor_id">) =>
  t.completed && !!t.successor_id;

/** Ids of the lists among these projects. A list's items are not tasks, so All tasks leaves them out. */
export const listIdsOf = (projects: Pick<Project, "id" | "kind">[]) =>
  new Set(projects.filter((p) => p.kind === "list").map((p) => p.id));

/** Whether All tasks shows this task: every task, but no list items. */
export const inAllTasks = (t: Pick<Task, "project_id">, listIds: Set<string>) =>
  !t.project_id || !listIds.has(t.project_id);

/** Done and total items in a project or list, for its pie. */
export function progressOf(
  tasks: Pick<Task, "project_id" | "completed" | "successor_id">[],
  projectId: string,
) {
  let done = 0,
    total = 0;
  for (const t of tasks)
    if (t.project_id === projectId && !superseded(t)) {
      total++;
      if (t.completed) done++;
    }
  return { done, total };
}

/** The filled wedge of a pie centred on (c, c): empty at 0, a full circle at 1. */
export function wedgePath(fraction: number, r: number, c: number) {
  if (!(fraction > 0)) return "";
  if (fraction >= 1)
    return `M${c} ${c - r}A${r} ${r} 0 1 1 ${c} ${c + r}A${r} ${r} 0 1 1 ${c} ${c - r}Z`;
  const angle = fraction * 2 * Math.PI;
  const x = c + r * Math.sin(angle),
    y = c - r * Math.cos(angle);
  const large = fraction > 0.5 ? 1 : 0;
  const n = (v: number) => Math.round(v * 1000) / 1000;
  return `M${c} ${c}L${c} ${c - r}A${r} ${r} 0 ${large} 1 ${n(x)} ${n(y)}Z`;
}

/**
 * Tasks split by heading, keeping their order: those without a heading (or with one this project
 * no longer has) first, then each heading in order, including empty ones.
 */
export function byHeading<T extends Pick<Task, "heading_id">>(
  tasks: T[],
  headings: Heading[],
): { heading: Heading | null; tasks: T[] }[] {
  const known = new Set(headings.map((h) => h.id));
  const loose = tasks.filter((t) => !t.heading_id || !known.has(t.heading_id));
  return [
    { heading: null, tasks: loose },
    ...headings.map((heading) => ({
      heading,
      tasks: tasks.filter((t) => t.heading_id === heading.id),
    })),
  ];
}
