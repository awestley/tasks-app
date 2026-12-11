// Snooze times offered in the task menu, matching the Apple notifications' choices (ReminderCategory in
// apple/Tasks/Models.swift).
import { isoDate } from "./parse.ts";

/** A local time as ISO 8601 with this device's offset. */
export function withOffset(at: Date) {
  const offset = -at.getTimezoneOffset();
  const sign = offset >= 0 ? "+" : "-";
  const pad = (n: number) => String(Math.floor(Math.abs(n))).padStart(2, "0");
  return `${isoDate(at)}T${pad(at.getHours())}:${pad(at.getMinutes())}:00${sign}${pad(offset / 60)}:${pad(offset % 60)}`;
}

/** 09:00 tomorrow in this device's time zone. */
export function tomorrowMorning() {
  const at = new Date();
  at.setDate(at.getDate() + 1);
  at.setHours(9, 0, 0, 0);
  return withOffset(at);
}

/** The later-today choice that fits the time, as the Apple notifications offer it: 09:00 after midnight,
 * 19:00 by day, none from 17:00, when tomorrow morning is the next sensible time. */
export function laterToday(now = new Date()) {
  const hour = now.getHours();
  if (hour >= 17) return null;
  const at = new Date(now);
  at.setHours(hour < 5 ? 9 : 19, 0, 0, 0);
  return {
    label: hour < 5 ? "This morning 09:00" : "This evening 19:00",
    until: withOffset(at),
  };
}
