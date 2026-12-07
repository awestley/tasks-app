import { test } from "node:test";
import assert from "node:assert/strict";
import type { Project, Task } from "../../src/api.ts";
import {
  completionLine,
  goalProgress,
  isStuck,
  isWaiting,
  nextStep,
  nextSteps,
} from "../../src/goals.ts";

let n = 0;
const task = (fields: Partial<Task> = {}): Task => ({
  id: `t${++n}`,
  title: `Task ${n}`,
  description: "",
  project_id: "g",
  heading_id: null,
  successor_id: null,
  space: "personal",
  due_date: null,
  due_time: null,
  time_zone: "UTC",
  reminder_minutes: null,
  priority: 4,
  labels: [],
  checklist: [],
  recurrence: null,
  alert_style: "notification",
  snoozed_until: null,
  completed: false,
  completed_at: null,
  created_at: `2026-12-01T00:00:${String(n).padStart(2, "0")}`,
  updated_at: "2026-12-01T00:00:00",
  version: 1,
  ...fields,
});
const goal = (fields: Partial<Project> = {}): Project => ({
  id: "g",
  name: "Taxes",
  color: "#000",
  space: "personal",
  state: "active",
  headings: [],
  ...fields,
});

test("the chosen next step wins while it is open", () => {
  const a = task(),
    b = task();
  assert.equal(nextStep(goal({ next_task_id: b.id }), [a, b])?.id, b.id);
  const done = { ...b, completed: true };
  assert.equal(nextStep(goal({ next_task_id: b.id }), [a, done])?.id, a.id);
});

test("without a chosen step, the first open task in project order comes next, not the final one", () => {
  const final = task({ title: "Submit the return" });
  const dated = task({ due_date: "2026-12-10" });
  const loose = task();
  const g = goal({ final_task_id: final.id });
  assert.equal(nextStep(g, [final, loose, dated])?.id, dated.id);
  assert.equal(nextStep(g, [final])?.id, final.id);
});

test("tasks under a heading follow tasks without one", () => {
  const headed = task({ heading_id: "h", due_date: "2026-12-02" });
  const loose = task({ due_date: "2026-12-09" });
  const g = goal({
    headings: [{ id: "h", project_id: "g", name: "Later", position: 0 }],
  });
  assert.equal(nextStep(g, [headed, loose])?.id, loose.id);
});

test("waiting tasks are never the next step", () => {
  const waiting = task({ labels: ["Waiting"] });
  const other = task();
  assert.equal(isWaiting(waiting), true);
  assert.equal(nextStep(goal(), [waiting, other])?.id, other.id);
  assert.equal(nextStep(goal({ next_task_id: waiting.id }), [waiting]), null);
});

test("progress reads done of total until half, then what is left before the final task", () => {
  const final = task({ title: "Submit the return" });
  const g = goal({ final_task_id: final.id });
  const open = [task(), task(), task()];
  const done = [task({ completed: true })];
  assert.equal(goalProgress(g, [final, ...open, ...done]).text, "1 of 5 done");
  const more = [task({ completed: true }), task({ completed: true })];
  assert.equal(
    goalProgress(g, [final, ...open.slice(1), ...done, ...more]).text,
    "2 left, then: Submit the return",
  );
  assert.equal(
    goalProgress(g, [final, ...done, ...more]).text,
    "Last step: Submit the return",
  );
  assert.equal(
    goalProgress(g, [{ ...final, completed: true }, ...done]).text,
    "All done",
  );
  assert.equal(goalProgress(goal(), [open[0], ...done]).text, "1 left");
});

test("a checked recurring task whose next occurrence exists does not count twice", () => {
  const old = task({ completed: true, successor_id: "next" });
  const next = task({ id: "next" });
  assert.deepEqual(
    [
      goalProgress(goal(), [old, next]).done,
      goalProgress(goal(), [old, next]).total,
    ],
    [0, 1],
  );
});

test("the completion line counts the task just finished and names the next step", () => {
  const a = task({ title: "Find the 1099s" }),
    b = task({ title: "Fill the forms" });
  const final = task({ title: "Submit the return" });
  const g = goal({ final_task_id: final.id });
  assert.equal(
    completionLine(g, [a, b, final], a),
    "Taxes: 1 of 3 done. Next: Fill the forms",
  );
  assert.equal(
    completionLine(g, [{ ...a, completed: true }, b, final], b),
    "Taxes: 2 of 3 done. Next: Submit the return",
  );
  assert.equal(completionLine(g, [a, b, final], final), "Taxes: done");
  assert.equal(completionLine(goal(), [a], a), "Taxes: 1 of 1 done");
});

test("a recurring step gives way to its next occurrence in the completion line", () => {
  const weekly = task({ title: "Log receipts", recurrence: "weekly" });
  const other = task({ title: "Fill the forms" });
  const g = goal({ next_task_id: weekly.id });
  assert.equal(
    completionLine(g, [weekly, other], weekly),
    "Taxes: 0 of 2 done. Next: Log receipts",
  );
  const final = goal({ final_task_id: weekly.id });
  assert.equal(
    completionLine(final, [weekly, other], weekly),
    "Taxes: 0 of 2 done. Next: Fill the forms",
  );
});

test("only active goals put a next step in Today", () => {
  const a = task({ project_id: "a" }),
    b = task({ project_id: "b" }),
    c = task({ project_id: "c" });
  const steps = nextSteps(
    [
      goal({ id: "a" }),
      goal({ id: "b", state: "someday" }),
      goal({ id: "c", state: null }),
    ],
    [a, b, c],
  );
  assert.deepEqual(
    steps.map((s) => s.task.id),
    [a.id],
  );
});

test("a task is stuck from its third push, until it is done", () => {
  assert.equal(isStuck(task({ push_count: 2 })), false);
  assert.equal(isStuck(task({ push_count: 3 })), true);
  assert.equal(isStuck(task({ push_count: 5, completed: true })), false);
  assert.equal(isStuck(task()), false);
});
