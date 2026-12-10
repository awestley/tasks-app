// The date scheduler's words and calendar (src/scheduler.ts), as the native DateScheduler has them.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  calendarMonths,
  dueLines,
  firstWeekday,
  monthDays,
  monthName,
  noDue,
  ordinal,
  quickDates,
  readTypedDate,
  repeatName,
  shortDay,
  weekdayInitials,
} from "../../src/scheduler.ts";

// Thursday, December 10, 2026.
const now = new Date("2026-12-10T12:00:00");
// Times come with a narrow no-break space before AM and PM in newer ICU.
const plain = (text: string) => text.replace(/\s/g, " ");

test("ordinals", () => {
  assert.deepEqual([1, 2, 3, 4, 11, 12, 13, 16, 21, 22, 23, 31].map(ordinal), [
    "1st",
    "2nd",
    "3rd",
    "4th",
    "11th",
    "12th",
    "13th",
    "16th",
    "21st",
    "22nd",
    "23rd",
    "31st",
  ]);
});

test("a repeat names the day it keeps", () => {
  assert.equal(repeatName("daily", "2026-12-16", now, "en-US"), "Every day");
  assert.equal(
    repeatName("weekly", "2026-12-16", now, "en-US"),
    "Every Wednesday",
  );
  assert.equal(
    repeatName("monthly", "2026-12-16", now, "en-US"),
    "Every month on the 16th",
  );
  // Without a date, the series would start today.
  assert.equal(repeatName("weekly", null, now, "en-US"), "Every Thursday");
  assert.equal(
    repeatName("monthly", null, now, "en-US"),
    "Every month on the 10th",
  );
});

test("the typed result reads as two lines", () => {
  assert.deepEqual(
    dueLines(
      { due_date: "2026-12-16", due_time: "09:00", recurrence: "weekly" },
      now,
      "en-US",
    ).map(plain),
    ["Wed, Dec 16, 9:00 AM", "Every Wednesday"],
  );
  // Without a repeat the second line is the full date; today and tomorrow are said in words.
  assert.deepEqual(
    dueLines(
      { due_date: "2026-12-11", due_time: "15:00", recurrence: null },
      now,
      "en-US",
    ).map(plain),
    ["Tomorrow, 3:00 PM", "Friday, December 11, 2026"],
  );
  assert.deepEqual(
    dueLines(
      { due_date: "2026-12-10", due_time: null, recurrence: null },
      now,
      "en-US",
    ),
    ["Today", "Thursday, December 10, 2026"],
  );
  assert.deepEqual(dueLines(noDue, now), ["No date", ""]);
  assert.equal(shortDay("2026-12-16", "en-US"), "Wed, Dec 16");
});

test("typed dates are read with quick add's rules", () => {
  const value = { due_date: "2026-12-20", due_time: "08:30", recurrence: null };
  assert.deepEqual(readTypedDate("every wed 9am", value, now), {
    due_date: "2026-12-16",
    due_time: "09:00",
    recurrence: "weekly",
  });
  assert.deepEqual(readTypedDate("tomorrow 3pm", value, now), {
    due_date: "2026-12-11",
    due_time: "15:00",
    recurrence: null,
  });
  // The time and repeat the text does not mention are kept.
  assert.deepEqual(
    readTypedDate("next fri", { ...value, recurrence: "monthly" }, now),
    { due_date: "2026-12-18", due_time: "08:30", recurrence: "monthly" },
  );
  assert.equal(readTypedDate("in 3 days", value, now)?.due_date, "2026-12-13");
  assert.equal(readTypedDate("  ", value, now), null);
});

test("only text that is all date, time and repeat is taken", () => {
  for (const text of [
    "hello",
    "tomorrow hello",
    "p1 tomorrow",
    "tomorrow @home",
    "tomorrow !30m before",
  ])
    assert.equal(readTypedDate(text, noDue, now), null, text);
});

test("quick choices keep one choice per date", () => {
  assert.deepEqual(quickDates(now), [
    { date: "2026-12-10", name: "Today" },
    { date: "2026-12-11", name: "Tomorrow" },
    { date: "2026-12-12", name: "This weekend" },
    { date: "2026-12-14", name: "Next week" },
  ]);
  // On a Friday the weekend is tomorrow; on a Saturday it is today.
  assert.deepEqual(
    quickDates(new Date("2026-12-11T12:00:00")).map((c) => c.name),
    ["Today", "Tomorrow", "Next week"],
  );
  assert.deepEqual(
    quickDates(new Date("2026-12-12T12:00:00")).map((c) => c.name),
    ["Today", "Tomorrow", "Next week"],
  );
});

test("months list this month and the next 12, and reach a chosen date", () => {
  const plainYear = calendarMonths("2026-12-10", null);
  assert.equal(plainYear.length, 13);
  assert.equal(plainYear[0], "2026-12");
  assert.equal(plainYear[12], "2027-12");
  // A date inside the year adds nothing.
  assert.deepEqual(calendarMonths("2026-12-10", "2027-03-05"), plainYear);
  // A date further on brings the months up to it, and two after.
  const later = calendarMonths("2026-12-10", "2028-06-01");
  assert.equal(later[0], "2026-12");
  assert.equal(later.at(-1), "2028-08");
  assert.equal(later.length, 21);
  // A past date comes first, with the month before it.
  const past = calendarMonths("2026-12-10", "2026-09-30");
  assert.deepEqual(past.slice(0, 4), [
    "2026-08",
    "2026-09",
    "2026-10",
    "2026-11",
  ]);
  // Five years or more away: only the chosen date's own months join this year's.
  const far = calendarMonths("2026-12-10", "2035-01-15");
  assert.equal(far.length, 17);
  assert.deepEqual(far.slice(13), ["2034-12", "2035-01", "2035-02", "2035-03"]);
});

test("a month's days sit under their weekdays", () => {
  // December 2026 starts on a Tuesday.
  const sunday = monthDays("2026-12", 0);
  assert.deepEqual(sunday.slice(0, 3), [null, null, "2026-12-01"]);
  assert.equal(sunday.length, 2 + 31);
  assert.equal(sunday.at(-1), "2026-12-31");
  const monday = monthDays("2026-12", 1);
  assert.deepEqual(monday.slice(0, 2), [null, "2026-12-01"]);
  // February 2027 starts on a Monday and has 28 days.
  assert.equal(monthDays("2027-02", 1)[0], "2027-02-01");
  assert.equal(monthDays("2027-02", 0).filter(Boolean).length, 28);
  assert.equal(monthName("2026-12", "en-US"), "December 2026");
});

test("the weekday row starts where the week does", () => {
  assert.deepEqual(weekdayInitials(0, "en-US"), [
    "S",
    "M",
    "T",
    "W",
    "T",
    "F",
    "S",
  ]);
  assert.deepEqual(weekdayInitials(1, "en-US"), [
    "M",
    "T",
    "W",
    "T",
    "F",
    "S",
    "S",
  ]);
  assert.equal(firstWeekday("en-US"), 0);
  assert.equal(firstWeekday("en-GB"), 1);
});
