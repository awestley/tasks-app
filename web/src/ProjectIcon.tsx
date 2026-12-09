// A project's mark: its chosen icon, else # in its color, or for a list a pie that fills as its
// items are checked.
import { useMemo } from "react";
import { kindOf, type Project } from "./api";
import type { MenuEntry, MenuItem } from "./ContextMenu";
import { progressOf, wedgePath } from "./headings";
import { projectIconFor } from "./projectIcons";
import { useStore } from "./store";

/** Circle outline in the list's color with a filled wedge for done of total. */
export function Pie({
  color,
  done,
  total,
  size = 14,
}: {
  color: string;
  done: number;
  total: number;
  size?: number;
}) {
  const fraction = total ? done / total : 0;
  return (
    <svg
      className="list-pie"
      width={size}
      height={size}
      viewBox="0 0 16 16"
      role="img"
      aria-label={`${done} of ${total} done`}
    >
      <circle
        cx="8"
        cy="8"
        r="6.75"
        fill="none"
        stroke={color}
        strokeWidth="1.5"
      />
      {fraction > 0 && <path d={wedgePath(fraction, 4.5, 8)} fill={color} />}
    </svg>
  );
}

/** The pie for a list, with its progress from the tasks held on this device. */
export function ListPie({
  project,
  size,
}: {
  project: Project;
  size?: number;
}) {
  const tasks = useStore((s) => s.tasks);
  const { done, total } = useMemo(
    () => progressOf(tasks, project.id),
    [tasks, project.id],
  );
  return <Pie color={project.color} done={done} total={total} size={size} />;
}

/** True when a list shows a chosen icon, so its pie has to appear somewhere else. */
export const listHidesPie = (project: Project) =>
  kindOf(project) === "list" && !!projectIconFor(project.icon);

export function ProjectIcon({
  project,
  size = 14,
}: {
  project: Project;
  size?: number;
}) {
  const choice = projectIconFor(project.icon);
  if (choice)
    return (
      <span className="project-hash is-icon" style={{ color: project.color }}>
        <choice.Icon
          size={size}
          strokeWidth={size <= 16 ? 2 : 1.9}
          aria-hidden
        />
      </span>
    );
  return kindOf(project) === "list" ? (
    <span className="project-hash is-pie">
      <ListPie project={project} size={size} />
    </span>
  ) : (
    <span className="project-hash" style={{ color: project.color }}>
      #
    </span>
  );
}

/** Menu entries for picking a project: projects, then lists after a separator. */
export function projectEntries(
  projects: Project[],
  entry: (project: Project) => MenuItem,
): MenuEntry[] {
  const lists = projects.filter((p) => kindOf(p) === "list");
  return [
    ...projects.filter((p) => kindOf(p) !== "list").map(entry),
    ...(lists.length ? ["separator" as const, ...lists.map(entry)] : []),
  ];
}
