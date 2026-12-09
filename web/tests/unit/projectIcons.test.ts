import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { PROJECT_ICONS, projectIconFor } from "../../src/projectIcons.ts";

// The keys the API accepts, read from its Icon Literal so the two lists cannot drift.
const apiKeys = () => {
  const source = readFileSync(
    new URL("../../../api/tasks/schemas.py", import.meta.url),
    "utf8",
  );
  const literal = source.match(/^Icon = Literal\[([\s\S]*?)\]/m);
  assert.ok(literal, "Icon Literal not found in api/tasks/schemas.py");
  return [...literal[1].matchAll(/"([a-z]+)"/g)].map((m) => m[1]);
};

test("the catalog has every API icon key, in the same order", () => {
  assert.deepEqual(
    PROJECT_ICONS.map((choice) => choice.key),
    apiKeys(),
  );
});

test("every key maps to a lucide component and a label", () => {
  for (const choice of PROJECT_ICONS) {
    assert.ok(choice.Icon, `${choice.key} has no component`);
    assert.ok(
      typeof choice.Icon === "function" || typeof choice.Icon === "object",
      `${choice.key} is not a component`,
    );
    assert.ok(choice.label.trim(), `${choice.key} has no label`);
    assert.equal(projectIconFor(choice.key), choice);
  }
});

test("null, empty and unknown keys fall back to the default mark", () => {
  assert.equal(projectIconFor(null), undefined);
  assert.equal(projectIconFor(undefined), undefined);
  assert.equal(projectIconFor(""), undefined);
  assert.equal(projectIconFor("not-an-icon"), undefined);
  assert.equal(projectIconFor("toString"), undefined);
});
