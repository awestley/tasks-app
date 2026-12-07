import { test } from "node:test";
import assert from "node:assert/strict";
import { byHeading, progressOf, wedgePath } from "../../src/headings.ts";

const heading = (id: string, position: number) => ({
  id,
  project_id: "p",
  name: id,
  position,
});

test("tasks without a heading come first, then each heading in order", () => {
  const tasks = [
    { id: "1", heading_id: "b" },
    { id: "2", heading_id: null },
    { id: "3", heading_id: "a" },
    { id: "4" },
    { id: "5", heading_id: "b" },
  ];
  const groups = byHeading(tasks, [heading("a", 0), heading("b", 1)]);
  assert.deepEqual(
    groups.map((g) => [g.heading?.id ?? null, g.tasks.map((t) => t.id)]),
    [
      [null, ["2", "4"]],
      ["a", ["3"]],
      ["b", ["1", "5"]],
    ],
  );
});

test("empty headings stay, and a heading the project lost puts its tasks first", () => {
  const groups = byHeading(
    [{ id: "1", heading_id: "gone" }],
    [heading("a", 0)],
  );
  assert.deepEqual(groups[0].tasks, [{ id: "1", heading_id: "gone" }]);
  assert.deepEqual(groups[1].tasks, []);
});

test("progress counts every item in the project", () => {
  const tasks = [
    { project_id: "p", completed: true },
    { project_id: "p", completed: false },
    { project_id: "p", completed: true },
    { project_id: "q", completed: true },
    { project_id: null, completed: false },
  ];
  assert.deepEqual(progressOf(tasks, "p"), { done: 2, total: 3 });
  assert.deepEqual(progressOf(tasks, "none"), { done: 0, total: 0 });
});

test("the wedge is empty at none, a half at half and a circle when all are done", () => {
  assert.equal(wedgePath(0, 4, 8), "");
  assert.equal(wedgePath(Number.NaN, 4, 8), "");
  assert.equal(wedgePath(0.5, 4, 8), "M8 8L8 4A4 4 0 0 1 8 12Z");
  assert.equal(wedgePath(0.75, 4, 8), "M8 8L8 4A4 4 0 1 1 4 8Z");
  assert.match(wedgePath(1, 4, 8), /^M8 4A4 4 0 1 1 8 12A4 4 0 1 1 8 4Z$/);
});

test("a checked recurring item whose next occurrence exists is left out of progress", () => {
  const tasks = [
    { project_id: "p", completed: true, successor_id: "next" },
    { project_id: "p", completed: false, successor_id: null },
    { project_id: "p", completed: true },
  ];
  assert.deepEqual(progressOf(tasks, "p"), { done: 1, total: 2 });
});
