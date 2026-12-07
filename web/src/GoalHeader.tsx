// A goal's progress under its title: the pie, "3 of 9 done" or "2 left, then: <final task>", and why.
import { useMemo } from "react";
import type { Project, Task } from "./api";
import { goalProgress, isGoal } from "./goals";
import { Pie } from "./ProjectIcon";

const stateNames = { someday: "Someday", dropped: "Dropped" } as const;

export function GoalHeader({
  project,
  tasks,
}: {
  project: Project;
  tasks: Task[];
}) {
  const progress = useMemo(
    () => goalProgress(project, tasks),
    [project, tasks],
  );
  if (!isGoal(project)) return null;
  const set =
    project.state === "someday" || project.state === "dropped"
      ? stateNames[project.state]
      : null;
  return (
    <div className="goal-header" aria-label="Goal progress">
      <p className="goal-progress" role="status">
        <Pie
          color={project.color}
          done={progress.done}
          total={progress.total}
          size={16}
        />
        <span>{progress.text}</span>
        {set && <span className="goal-state">{set}</span>}
      </p>
      {project.outcome && (
        <p className="goal-line">
          <span>Done when</span> {project.outcome}
        </p>
      )}
      {project.why && (
        <p className="goal-line">
          <span>Why</span> {project.why}
        </p>
      )}
    </div>
  );
}
