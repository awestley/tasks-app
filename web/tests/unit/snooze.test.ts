import { test } from "node:test";
import assert from "node:assert/strict";
import { laterToday, withOffset } from "../../src/snooze.ts";

// The unit tests run in New York (package.json sets TZ).
test("by day, this evening at 19:00", () => {
  const later = laterToday(new Date("2026-12-11T13:30:00"));
  assert.equal(later?.label, "This evening 19:00");
  assert.equal(later?.until, "2026-12-11T19:00:00-05:00");
});

test("after midnight, this morning at 09:00", () => {
  const later = laterToday(new Date("2026-12-11T01:10:00"));
  assert.equal(later?.label, "This morning 09:00");
  assert.equal(later?.until, "2026-12-11T09:00:00-05:00");
});

test("from 17:00 there is no later today, only tomorrow", () => {
  assert.equal(laterToday(new Date("2026-12-11T17:00:00")), null);
  assert.equal(laterToday(new Date("2026-12-11T23:30:00")), null);
});

test("the offset follows daylight saving time", () => {
  assert.equal(
    withOffset(new Date("2026-07-01T19:00:00")),
    "2026-07-01T19:00:00-04:00",
  );
});
