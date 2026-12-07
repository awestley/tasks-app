// Deep think goals: next steps, progress and the completion line, kept free of React so the rules
// can be tested on their own. docs/deep-think-ui.md describes the behavior the Apple apps share too.
import type { Project, Task } from "./api";
// With its extension so the unit tests can load it in Node.
import { byHeading, superseded } from "./headings.ts";

/** Tasks pushed back this many times get the Stuck action. */
export const STUCK_PUSHES = 3;

/** A goal is a project with a state; the server sets active when an outcome or final task is set. */
export const isGoal = (p: Project) => !!p.state;
/** Someday and dropped goals are set aside: they show nowhere new. */
export const isActiveGoal = (p: Project) => p.state === "active";

/** Tasks labeled waiting are on someone else and stay out of Today. */
export const isWaiting = (t: Pick<Task, "labels">) =>
  t.labels.some((l) => l.toLowerCase() === "waiting");

export const isStuck = (t: Pick<Task, "completed" | "push_count">) =>
  !t.completed && (t.push_count ?? 0) >= STUCK_PUSHES;

/** The project's view order: tasks without a heading, then each heading; by due date inside. */
function projectOrder(project: Project, tasks: Task[]) {
  const byDue = (a: Task, b: Task) =>
    (a.due_date || "9999").localeCompare(b.due_date || "9999") ||
    (a.due_time || "99").localeCompare(b.due_time || "99") ||
    a.priority - b.priority ||
    a.created_at.localeCompare(b.created_at);
  return byHeading([...tasks].sort(byDue), project.headings ?? []).flatMap(
    (g) => g.tasks,
  );
}

/** The goal's one startable step: the chosen one if it is still open, else the first open one. */
export function nextStep(project: Project, tasks: Task[]): Task | null {
  const open = tasks.filter(
    (t) => t.project_id === project.id && !t.completed && !isWaiting(t),
  );
  const chosen = open.find((t) => t.id === project.next_task_id);
  if (chosen) return chosen;
  const ordered = projectOrder(project, open);
  return (
    ordered.find((t) => t.id !== project.final_task_id) ?? ordered[0] ?? null
  );
}

export type GoalProgress = {
  done: number;
  total: number;
  /** Open tasks other than the final one. */
  left: number;
  final: Task | null;
  /** Short status for the project header. */
  text: string;
};

export function goalProgress(project: Project, tasks: Task[]): GoalProgress {
  const own = tasks.filter(
    (t) => t.project_id === project.id && !superseded(t),
  );
  const final = own.find((t) => t.id === project.final_task_id) ?? null;
  const done = own.filter((t) => t.completed).length;
  const total = own.length;
  const left = own.filter((t) => !t.completed && t !== final).length;
  let text: string;
  if (total > 0 && done === total) text = "All done";
  else if (done * 2 < total || total === 0) text = `${done} of ${total} done`;
  else if (final && !final.completed)
    text =
      left === 0
        ? `Last step: ${final.title}`
        : `${left} left, then: ${final.title}`;
  else text = `${left} left`;
  return { done, total, left, final, text };
}

/**
 * The line shown after completing a task in a goal, read from the tasks as they are after the
 * completion: "Taxes: 4 of 9 done. Next: Find the 1099s".
 */
export function completionLine(
  project: Project,
  tasks: Task[],
  completed: Task,
): string {
  let after = tasks.map((t) =>
    t.id === completed.id ? { ...t, completed: true } : t,
  );
  let goal = project;
  if (completed.recurrence) {
    // As the server does: the finished occurrence gives way to the next one, which takes over
    // the goal's next step or final task.
    const successor = { ...completed, id: `${completed.id}:next` };
    after = [
      ...after.map((t) =>
        t.id === completed.id ? { ...t, successor_id: successor.id } : t,
      ),
      successor,
    ];
    const moved = (id?: string | null) =>
      id === completed.id ? successor.id : id;
    goal = {
      ...project,
      next_task_id: moved(project.next_task_id),
      final_task_id: moved(project.final_task_id),
    };
  } else if (completed.id === project.final_task_id)
    return `${project.name}: done`;
  const { done, total } = goalProgress(goal, after);
  const next = nextStep(goal, after);
  return next
    ? `${project.name}: ${done} of ${total} done. Next: ${next.title}`
    : `${project.name}: ${done} of ${total} done`;
}

/** Each active goal's next step, in sidebar order, for Today. */
export function nextSteps(projects: Project[], tasks: Task[]) {
  const out: { project: Project; task: Task }[] = [];
  for (const project of projects)
    if (isActiveGoal(project)) {
      const task = nextStep(project, tasks);
      if (task) out.push({ project, task });
    }
  return out;
}
