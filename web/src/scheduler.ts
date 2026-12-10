// The date scheduler's words and calendar, as in the native apps' DateScheduler
// (apple/Tasks/TaskDetail.swift). On its own so it can be tested without a page.
import { isoDate, nextWeekDate, parseQuick, weekendDate } from "./parse.ts";

/** A due date, time and repeat, as the scheduler edits them. */
export type Due = {
  due_date: string | null;
  due_time: string | null;
  recurrence: string | null;
};

export const noDue: Due = { due_date: null, due_time: null, recurrence: null };

const at12 = (value: string) => new Date(value + "T12:00:00");
const dayOffset = (date: string, now: Date) =>
  Math.round((at12(date).getTime() - at12(isoDate(now)).getTime()) / 86400000);

/** 1st, 2nd, 3rd, 4th, 11th, 21st. */
export function ordinal(n: number) {
  const rule = new Intl.PluralRules("en-US", { type: "ordinal" }).select(n);
  const suffix: Record<string, string> = { one: "st", two: "nd", few: "rd" };
  return n + (suffix[rule] ?? "th");
}

/** "Every day", "Every Wednesday", "Every month on the 16th": the day a series keeps. */
export function repeatName(
  recurrence: string,
  date: string | null,
  now = new Date(),
  locale?: string,
) {
  const day = at12(date ?? isoDate(now));
  switch (recurrence) {
    case "daily":
      return "Every day";
    case "weekly":
      return "Every " + day.toLocaleDateString(locale, { weekday: "long" });
    case "monthly":
      return "Every month on the " + ordinal(day.getDate());
    default:
      return recurrence;
  }
}

/** 9:00 AM, or as this browser writes times. */
export function clock(time: string, locale?: string) {
  const [h, m] = time.split(":").map(Number);
  return new Date(2000, 0, 1, h, m).toLocaleTimeString(locale, {
    hour: "numeric",
    minute: "2-digit",
  });
}

/** Wed, Dec 16 */
export const shortDay = (date: string, locale?: string) =>
  at12(date).toLocaleDateString(locale, {
    weekday: "short",
    month: "short",
    day: "numeric",
  });

/**
 * What a due date says, in two lines: the day and time ("Wed, Dec 16, 9:00 AM", with Today and
 * Tomorrow in words), then the repeat ("Every Wednesday"), or the full date when it does not repeat.
 */
export function dueLines(
  due: Due,
  now = new Date(),
  locale?: string,
): [string, string] {
  if (!due.due_date) return ["No date", ""];
  const offset = dayOffset(due.due_date, now);
  let first =
    offset === 0
      ? "Today"
      : offset === 1
        ? "Tomorrow"
        : shortDay(due.due_date, locale);
  if (due.due_time) first += ", " + clock(due.due_time, locale);
  const second = due.recurrence
    ? repeatName(due.recurrence, due.due_date, now, locale)
    : at12(due.due_date).toLocaleDateString(locale, {
        weekday: "long",
        month: "long",
        day: "numeric",
        year: "numeric",
      });
  return [first, second];
}

/**
 * The typed text read with quick add's rules (parse.ts, which runs the server's cases), keeping the
 * time and repeat it does not mention. Null unless the text is all date, time and repeat: a stand-in
 * title goes first, and a priority, label, project or reminder in the text means it is not a date.
 */
export function readTypedDate(
  text: string,
  value: Due,
  now = new Date(),
): Due | null {
  const typed = text.trim();
  if (!typed) return null;
  const read = parseQuick("x " + typed, { now });
  if (
    read.title !== "x" ||
    !read.due_date ||
    read.priority !== null ||
    read.labels.length ||
    read.project_id ||
    read.reminder_minutes !== null
  )
    return null;
  return {
    due_date: read.due_date,
    due_time: read.due_time ?? value.due_time,
    recurrence: read.recurrence ?? value.recurrence,
  };
}

export type QuickName = "Today" | "Tomorrow" | "This weekend" | "Next week";
/** Today, Tomorrow, This weekend and Next week, keeping one choice per date. */
export function quickDates(now = new Date()) {
  const tomorrow = new Date(
    now.getFullYear(),
    now.getMonth(),
    now.getDate() + 1,
    12,
  );
  const all: { date: string; name: QuickName }[] = [
    { date: isoDate(now), name: "Today" },
    { date: isoDate(tomorrow), name: "Tomorrow" },
    { date: isoDate(weekendDate(now)), name: "This weekend" },
    { date: isoDate(nextWeekDate(now)), name: "Next week" },
  ];
  return all.filter(
    (choice, i) => all.findIndex((o) => o.date === choice.date) === i,
  );
}

/** The first day of the week where this browser is: 0 Sunday to 6 Saturday. Sunday when unknown. */
export function firstWeekday(locale?: string) {
  try {
    const info = new Intl.Locale(
      locale ?? globalThis.navigator?.language ?? "en-US",
    ) as Intl.Locale & {
      getWeekInfo?: () => { firstDay: number };
      weekInfo?: { firstDay: number };
    };
    const week = info.getWeekInfo?.() ?? info.weekInfo;
    if (week) return week.firstDay % 7;
  } catch {
    /* an unknown locale */
  }
  return 0;
}

/** The weekday initials over the calendar, from the first day of the week. */
export function weekdayInitials(firstDay = 0, locale?: string) {
  // January 4, 2026 is a Sunday.
  return Array.from({ length: 7 }, (_, i) =>
    new Date(2026, 0, 4 + ((firstDay + i) % 7), 12).toLocaleDateString(locale, {
      weekday: "narrow",
    }),
  );
}

/** A month (YYYY-MM) in week rows: a blank for each weekday before the 1st, then each day as YYYY-MM-DD. */
export function monthDays(month: string, firstDay = 0): (string | null)[] {
  const [year, number] = month.split("-").map(Number);
  const lead = (new Date(year, number - 1, 1, 12).getDay() - firstDay + 7) % 7;
  const count = new Date(year, number, 0).getDate();
  return [
    ...Array<null>(lead).fill(null),
    ...Array.from({ length: count }, (_, i) =>
      isoDate(new Date(year, number - 1, i + 1, 12)),
    ),
  ];
}

/** December 2026 */
export const monthName = (month: string, locale?: string) =>
  at12(month + "-01").toLocaleDateString(locale, {
    month: "long",
    year: "numeric",
  });

/**
 * The months the calendar lists, as YYYY-MM: this month and the next 12, the chosen date's month with
 * one before and two after, and the months between the two when they are less than five years apart.
 */
export function calendarMonths(today: string, chosen: string | null) {
  const index = (date: string) =>
    Number(date.slice(0, 4)) * 12 + Number(date.slice(5, 7)) - 1;
  const name = (i: number) =>
    `${String(Math.floor(i / 12)).padStart(4, "0")}-${String((i % 12) + 1).padStart(2, "0")}`;
  const now = index(today);
  const months = new Set<number>();
  for (let i = 0; i < 13; i++) months.add(now + i);
  if (chosen) {
    const at = index(chosen);
    for (let i = -1; i < 3; i++) months.add(at + i);
    if (Math.abs(at - now) < 60)
      for (let i = Math.min(now, at); i <= Math.max(now, at); i++)
        months.add(i);
  }
  return [...months].sort((a, b) => a - b).map(name);
}
