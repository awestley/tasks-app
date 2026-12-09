import { test } from "node:test";
import assert from "node:assert/strict";
import {
  addCount,
  applyBody,
  effortLabel,
  isEdited,
  latestAsk,
  openFor,
  planSections,
  startingEdits,
  readThinkParam,
  startBody,
  type Conversation,
  type PlanDraft,
  type PlanItem,
} from "../../src/deepThinkApi.ts";

let n = 0;
const item = (fields: Partial<PlanItem> = {}): PlanItem => ({
  id: `i${++n}`,
  title: `Item ${n}`,
  description: "",
  kind: "step",
  milestone: null,
  due_date: null,
  due_time: null,
  cue: null,
  effort_minutes: null,
  priority: 4,
  status: "proposed",
  task_id: null,
  ...fields,
});
const draft = (items: PlanItem[], fields: Partial<PlanDraft> = {}) =>
  ({
    id: "d1",
    kind: "deep_think",
    project_id: null,
    space: "personal",
    outcome: "Taxes filed",
    why: null,
    items,
    status: "open",
    ...fields,
  }) as PlanDraft;

test("the Plan column orders Done when, Next steps and Later", () => {
  const final = item({ kind: "final", title: "Submit the return" });
  const a = item({ title: "List the missing documents" });
  const b = item({ title: "Ask for the 1099" });
  const m = item({ kind: "milestone", title: "Fill in the forms" });
  const sections = planSections(draft([a, m, final, b]), {});
  assert.equal(sections.final, final);
  assert.deepEqual(sections.next, [a, b]);
  assert.deepEqual(sections.later, [m]);
  assert.equal(sections.nextId, a.id);
});

test("steps of a later milestone wait under Later", () => {
  const a = item({ milestone: "Gather" });
  const b = item({ milestone: "File" });
  const sections = planSections(draft([a, b]), {});
  assert.deepEqual(sections.next, [a]);
  assert.deepEqual(sections.later, [b]);
});

test("Add N counts the included final task and next steps, never milestones", () => {
  const final = item({ kind: "final" });
  const a = item();
  const b = item();
  const m = item({ kind: "milestone" });
  const plan = draft([final, a, b, m]);
  assert.equal(addCount(plan, {}), 3);
  assert.equal(addCount(plan, { [a.id]: { include: false } }), 2);
  assert.equal(addCount(plan, { [b.id]: { removed: true } }), 2);
  assert.equal(addCount(plan, { [m.id]: { include: false } }), 3);
});

test("Next steps follow the steps the server writes", () => {
  // Steps without a milestone are written first, whatever the order.
  const a1 = item({ milestone: "M1" });
  const c1 = item();
  let sections = planSections(draft([a1, c1]), {});
  assert.deepEqual(sections.next, [c1]);
  assert.equal(sections.nextId, c1.id);
  // Unchecking a step keeps it in place; unchecking all of a milestone moves on to the next one.
  const b1 = item({ milestone: "M1" });
  const m2 = item({ milestone: "M2" });
  const plan = draft([a1, b1, m2]);
  sections = planSections(plan, { [a1.id]: { include: false } });
  assert.deepEqual(sections.next, [a1, b1]);
  assert.equal(sections.nextId, b1.id);
  const none = { [a1.id]: { include: false }, [b1.id]: { include: false } };
  sections = planSections(plan, none);
  assert.deepEqual(sections.next, [m2]);
  assert.equal(sections.nextId, m2.id);
  assert.equal(applyBody(plan, none).next_item_id, m2.id);
});

test("a goal with an open final task keeps it: the draft's final starts unchecked", () => {
  const final = item({ kind: "final" });
  const a = item();
  const plan = draft([final, a]);
  assert.deepEqual(startingEdits(plan, false), {});
  const edits = startingEdits(plan, true);
  assert.deepEqual(edits, { [final.id]: { include: false } });
  assert.equal(addCount(plan, edits), 1);
  assert.deepEqual(applyBody(plan, edits).decisions[0], {
    item_id: final.id,
    decision: "reject",
  });
});

test("the first included step is Next", () => {
  const a = item();
  const b = item();
  assert.equal(
    planSections(draft([a, b]), { [a.id]: { include: false } }).nextId,
    b.id,
  );
});

test("applying accepts, edits and rejects, and names the next step", () => {
  const final = item({ kind: "final", title: "Submit the return" });
  const a = item({ title: "List the documents" });
  const b = item({ title: "Call the accountant" });
  const c = item({ title: "Email Sam" });
  const m = item({ kind: "milestone" });
  const body = applyBody(draft([final, a, b, c, m]), {
    [a.id]: { title: "  List the   missing documents " },
    [b.id]: { include: false },
    [c.id]: { removed: true },
  });
  assert.deepEqual(body.decisions, [
    { item_id: final.id, decision: "accept" },
    {
      item_id: a.id,
      decision: "edit",
      changes: { title: "List the missing documents" },
    },
    { item_id: b.id, decision: "reject" },
    { item_id: c.id, decision: "reject" },
    { item_id: m.id, decision: "accept" },
  ]);
  assert.equal(body.next_item_id, a.id);
});

test("items already in the list are left out of a second apply", () => {
  const a = item({ task_id: "t1", status: "accepted" });
  const b = item();
  const body = applyBody(draft([a, b]), {});
  assert.deepEqual(body.decisions, [{ item_id: b.id, decision: "accept" }]);
  assert.equal(addCount(draft([a, b]), {}), 1);
});

test("an unchanged title is not an edit", () => {
  const a = item({ title: "Call" });
  assert.equal(isEdited(a, { [a.id]: { title: "Call" } }), false);
  assert.equal(isEdited(a, { [a.id]: { title: "Call Sam" } }), true);
  assert.equal(isEdited({ ...a, status: "edited" }, {}), true);
});

test("effort is labeled as a guess", () => {
  assert.equal(effortLabel(20), "about 20 min (guess)");
  assert.equal(effortLabel(90), "about 1 h 30 min (guess)");
  assert.equal(effortLabel(120), "about 2 h (guess)");
  assert.equal(effortLabel(null), null);
});

test("an entry point resumes the open conversation for the same target", () => {
  const list = [
    { id: "c1", kind: "plan", project_id: "p1", task_id: null },
    { id: "c2", kind: "plan", project_id: "p1", task_id: "t1" },
    { id: "c3", kind: "unstick", project_id: "p1", task_id: "t1" },
    { id: "c4", kind: "checkin", project_id: null, task_id: null },
  ].map((c) => ({ ...c, title: "", space: "work", updated_at: "" })) as never[];
  assert.equal(openFor(list, { kind: "plan", project_id: "p1" })?.id, "c1");
  assert.equal(openFor(list, { kind: "plan", task_id: "t1" })?.id, "c2");
  assert.equal(openFor(list, { kind: "unstick", task_id: "t1" })?.id, "c3");
  assert.equal(openFor(list, { kind: "checkin" })?.id, "c4");
  assert.equal(openFor(list, { kind: "plan", project_id: "p2" }), null);
});

test("the start body names only the target given", () => {
  assert.deepEqual(startBody({ kind: "checkin" }), { kind: "checkin" });
  assert.deepEqual(startBody({ kind: "unstick", task_id: "t1" }), {
    kind: "unstick",
    task_id: "t1",
  });
});

test("a notification link names the conversation", () => {
  assert.deepEqual(readThinkParam("?deepthink=checkin"), { kind: "checkin" });
  assert.deepEqual(readThinkParam("?task=t1&deepthink=unstick"), {
    kind: "unstick",
    task_id: "t1",
  });
  assert.deepEqual(readThinkParam("?deepthink=plan&project=p1"), {
    kind: "plan",
    project_id: "p1",
  });
  assert.deepEqual(readThinkParam("?deepthink=plan&task=t1"), {
    kind: "plan",
    task_id: "t1",
  });
  assert.equal(readThinkParam("?deepthink=unstick"), null);
  assert.equal(readThinkParam("?deepthink=other"), null);
  assert.equal(readThinkParam(""), null);
});

test("quick replies belong to the latest assistant message, on your turn", () => {
  const conv = (status: Conversation["status"], last: "assistant" | "you") =>
    ({
      status,
      messages: [
        { id: "m1", role: "assistant", text: "", created_at: "" },
        { id: "m2", role: last, text: "", created_at: "" },
      ],
    }) as Conversation;
  assert.equal(latestAsk(conv("your_turn", "assistant"))?.id, "m2");
  assert.equal(latestAsk(conv("thinking", "assistant")), null);
  assert.equal(latestAsk(conv("your_turn", "you")), null);
});
