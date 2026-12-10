// Which tasks a view shows, in what order, and under which headings.
import React, { useMemo } from "react";
import {
  headingsOf,
  kindOf,
  localDate,
  type Heading,
  type Project,
  type Task,
} from "./api";
import { isWaiting, nextSteps } from "./goals";
import { byHeading, inAllTasks, listIdsOf, superseded } from "./headings";
import type { QuickDefaults } from "./QuickAdd";
import type { View } from "./routes";
import { daysFromNow, dueLabel, isOverdue, shortDate, weekday } from "./ui";

export type Group = {
  key: string;
  title: React.ReactNode;
  tasks: Task[];
  add?: QuickDefaults;
  overdue?: boolean;
  /** A heading of the project shown; its group shows even when empty. */
  heading?: Heading;
  /** Today's Next steps: one row per goal, each showing its goal. */
  nextSteps?: boolean;
};

/** A day's section title: the date, then Today or Tomorrow and the weekday, quieter. */
export function dayTitle(day: string, today: string) {
  const near =
    day === today ? "Today" : day === daysFromNow(1) ? "Tomorrow" : null;
  return (
    <>
      {shortDate(day)}
      <span className="group-sub">
        {" · "}
        {near && `${near} · `}
        {weekday(day, "long")}
      </span>
    </>
  );
}

export function useTaskGroups({
  tasks,
  view,
  search,
  sort,
  priorityFilter,
  today,
  finishing,
  selectedProject,
  projects = [],
}: {
  tasks: Task[];
  view: View;
  search: string;
  sort: string;
  priorityFilter: boolean;
  today: string;
  finishing: Set<string>;
  selectedProject?: Project | null;
  /** The projects shown, for each goal's next step. */
  projects?: Project[];
}) {
  // A list keeps its checked items in view, under their headings.
  const openList =
    selectedProject &&
    kindOf(selectedProject) === "list" &&
    view === `project:${selectedProject.id}`
      ? selectedProject.id
      : null;
  const visible = (t: Task) =>
    !t.completed ||
    finishing.has(t.id) ||
    (!!openList && t.project_id === openList && !superseded(t));
  const listIds = useMemo(() => listIdsOf(projects), [projects]);
  const shown = useMemo(() => {
    const q = search.trim().toLowerCase();
    const list = tasks.filter((t) => {
      if (q)
        return (t.title + " " + t.description + " " + t.labels.join(" "))
          .toLowerCase()
          .includes(q);
      if (view === "completed") return t.completed;
      if (!visible(t)) return false;
      if (view === "today")
        return !!t.due_date && t.due_date <= today && !isWaiting(t);
      if (view === "inbox") return !t.project_id;
      if (view === "upcoming") return !!t.due_date && t.due_date > today;
      if (view.startsWith("project:")) return t.project_id === view.slice(8);
      if (view.startsWith("label:")) return t.labels.includes(view.slice(6));
      if (view === "all") return inAllTasks(t, listIds);
      return true;
    });
    const byDue = (a: Task, b: Task) =>
      (a.due_date || "9999").localeCompare(b.due_date || "9999") ||
      (a.due_time || "99").localeCompare(b.due_time || "99") ||
      a.priority - b.priority ||
      a.created_at.localeCompare(b.created_at);
    return list
      .filter((t) => !priorityFilter || t.priority <= 2)
      .sort((a, b) =>
        view === "completed" && !q
          ? (b.completed_at || "").localeCompare(a.completed_at || "")
          : sort === "name"
            ? a.title.localeCompare(b.title)
            : sort === "priority"
              ? a.priority - b.priority || byDue(a, b)
              : byDue(a, b),
      );
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    tasks,
    view,
    search,
    sort,
    priorityFilter,
    today,
    finishing,
    openList,
    listIds,
  ]);
  // Each active goal's next step leads Today, dated or not, and is not repeated below it.
  const steps = useMemo(() => {
    if (view !== "today" || search) return [];
    // A step just checked stays in place, shown checked, while it finishes.
    const byId = new Map(tasks.map((t) => [t.id, t]));
    const open = tasks.map((t) =>
      finishing.has(t.id) ? { ...t, completed: false } : t,
    );
    return nextSteps(projects, open)
      .map((s) => ({ ...s, task: byId.get(s.task.id)! }))
      .filter((s) => !priorityFilter || s.task.priority <= 2);
  }, [view, search, projects, tasks, priorityFilter, finishing]);
  const stepIds = new Set(steps.map((s) => s.task.id));
  // Every overdue task shown, for Reschedule; the Overdue group leaves out those under Next steps.
  const overdue = shown.filter((t) => isOverdue(t) && !search);
  const overdueRows = overdue.filter((t) => !stepIds.has(t.id));
  const waiting = useMemo(
    () =>
      view === "today" && !search
        ? tasks.filter(
            (t) =>
              !t.completed &&
              !!t.due_date &&
              t.due_date <= today &&
              isWaiting(t),
          ).length
        : 0,
    [view, search, tasks, today],
  );

  const groups: Group[] = useMemo(() => {
    const defaultsFor = (): QuickDefaults => ({
      project_id: selectedProject?.id ?? null,
      due_date: view === "today" ? today : null,
      labels: view.startsWith("label:") ? [view.slice(6)] : [],
    });
    if (search) return [{ key: "search", title: null, tasks: shown }];
    if (view === "completed") {
      const out = new Map<string, Task[]>();
      for (const t of shown) {
        const day = t.completed_at
          ? localDate(
              new Date(
                t.completed_at + (t.completed_at.endsWith("Z") ? "" : "Z"),
              ),
            )
          : "";
        out.set(day, [...(out.get(day) || []), t]);
      }
      return [...out].map(([day, items]) => ({
        key: day || "earlier",
        title: day ? dueLabel(day) : "Earlier",
        tasks: items,
      }));
    }
    const rest = shown.filter(
      (t) => !overdue.includes(t) && !stepIds.has(t.id),
    );
    const lead: Group[] = [
      ...(steps.length
        ? [
            {
              key: "next",
              title: "Next steps",
              tasks: steps.map((s) => s.task),
              nextSteps: true,
            },
          ]
        : []),
      ...(overdueRows.length
        ? [
            {
              key: "overdue",
              title: "Overdue",
              tasks: overdueRows,
              overdue: true,
            },
          ]
        : []),
    ];
    if (view === "upcoming") {
      // Each day that has tasks, from tomorrow, as the apps show it: "Dec 9 · Tomorrow · Wednesday".
      // One Add task at the end, for tomorrow.
      const days = Array.from(new Set(rest.map((t) => t.due_date!))).sort();
      return [
        ...lead,
        ...days.map((d) => ({
          key: d,
          title: dayTitle(d, today),
          tasks: rest.filter((t) => t.due_date === d),
        })),
        {
          key: "add",
          title: null,
          tasks: [],
          add: { due_date: daysFromNow(1) },
        },
      ];
    }
    if (selectedProject && view === `project:${selectedProject.id}`) {
      const [loose, ...headed] = byHeading(rest, headingsOf(selectedProject));
      return [
        ...lead,
        { key: "main", title: null, tasks: loose.tasks, add: defaultsFor() },
        ...headed.map(({ heading, tasks }) => ({
          key: `heading:${heading!.id}`,
          title: heading!.name,
          heading: heading!,
          tasks,
          add: { ...defaultsFor(), heading_id: heading!.id },
        })),
      ];
    }
    return [
      ...lead,
      {
        key: "main",
        title: view === "today" ? dayTitle(today, today) : null,
        tasks: rest,
        add: defaultsFor(),
      },
    ];
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    shown,
    steps,
    view,
    search,
    today,
    selectedProject?.id,
    selectedProject?.headings,
  ]);
  const flat = useMemo(() => groups.flatMap((g) => g.tasks), [groups]);

  return { shown, overdue, groups, flat, waiting };
}
