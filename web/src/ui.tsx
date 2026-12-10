// Small shared pieces: date wording and colours, the priority flag, and a popover that turns into a
// bottom sheet on narrow screens.
import React, {
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import {
  ArrowRightToLine,
  Calendar,
  Check,
  CircleHelp,
  CircleSlash,
  CircleX,
  Clock,
  CornerDownLeft,
  Flag,
  Repeat2,
  Sofa,
  Sunrise,
  TextCursorInput,
} from "lucide-react";
import { localDate, type Task } from "./api";
import { ContextMenu, type MenuRequest } from "./ContextMenu";
import {
  calendarMonths,
  clock,
  dueLines,
  firstWeekday,
  monthDays,
  monthName,
  noDue,
  quickDates,
  readTypedDate,
  repeatName,
  shortDay,
  weekdayInitials,
  type Due,
  type QuickName,
} from "./scheduler";

export type { Due };
export { repeatName };

export const priorityNames: Record<number, string> = {
  1: "Urgent",
  2: "High",
  3: "Medium",
  4: "Normal",
};
export const reminderChoices: [number, string][] = [
  [0, "At due time"],
  [5, "5 minutes before"],
  [10, "10 minutes before"],
  [15, "15 minutes before"],
  [30, "30 minutes before"],
  [60, "1 hour before"],
  [1440, "1 day before"],
];
export const reminderLabel = (m: number | null) =>
  m === null
    ? "No reminder"
    : reminderChoices.find(([v]) => v === m)?.[1] || `${m} minutes before`;
export const recurrenceLabel: Record<string, string> = {
  daily: "Every day",
  weekly: "Every week",
  monthly: "Every month",
};

export const daysFromNow = (days: number) => {
  const d = new Date();
  d.setDate(d.getDate() + days);
  return localDate(d);
};
const at12 = (value: string) => new Date(value + "T12:00:00");
export const weekday = (value: string, style: "short" | "long" = "short") =>
  at12(value).toLocaleDateString(undefined, { weekday: style });

/** Nov 12, or Nov 12, 2027 outside this year. */
export const shortDate = (value: string) =>
  at12(value).toLocaleDateString(undefined, {
    month: "short",
    day: "numeric",
    ...(at12(value).getFullYear() !== new Date().getFullYear()
      ? { year: "numeric" }
      : {}),
  });

/** How a due date reads in a list: Today, Tomorrow, Friday (this week), Nov 12, Nov 12 2027. */
export function dueLabel(date: string | null, time?: string | null) {
  if (!date) return "";
  const today = localDate();
  const diff = Math.round(
    (at12(date).getTime() - at12(today).getTime()) / 86400000,
  );
  let text: string;
  if (diff === 0) text = "Today";
  else if (diff === 1) text = "Tomorrow";
  else if (diff === -1) text = "Yesterday";
  else if (diff > 1 && diff < 7) text = weekday(date, "long");
  else text = shortDate(date);
  return time ? `${text} ${formatTime(time)}` : text;
}
export const formatTime = (time: string) => clock(time);
/** Colour family for a due date, as Todoist does: overdue red, today green, tomorrow orange, this week purple. */
export function dueTone(date: string | null, completed = false) {
  if (!date || completed) return "";
  const today = localDate();
  if (date < today) return "tone-red";
  if (date === today) return "tone-green";
  if (date === daysFromNow(1)) return "tone-orange";
  if (date <= daysFromNow(6)) return "tone-purple";
  return "tone-muted";
}
export const isOverdue = (t: Pick<Task, "due_date" | "completed">) =>
  !!t.due_date && !t.completed && t.due_date < localDate();

export function PriorityFlag({
  priority,
  size = 16,
}: {
  priority: number;
  size?: number;
}) {
  return (
    <Flag
      size={size}
      className={`flag-${priority}`}
      fill={priority < 4 ? "currentColor" : "none"}
    />
  );
}

/* ---------- popover ---------- */

const NARROW = "(max-width: 520px)";
/**
 * A floating panel next to an anchor rectangle, kept on screen. On narrow screens and touch it is a
 * bottom sheet instead. Closes on Escape and on a press outside it.
 */
export function Popover({
  anchor,
  close,
  label,
  children,
  width = 280,
  sheet: forceSheet,
  className = "",
  escape,
}: {
  anchor: DOMRect | { x: number; y: number };
  close: () => void;
  label: string;
  children: React.ReactNode;
  width?: number;
  sheet?: boolean;
  className?: string;
  /** Escape goes here first. True when it closed something inside the panel, which then stays open. */
  escape?: () => boolean;
}) {
  const ref = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState<{ left: number; top: number } | null>(null);
  const sheet = forceSheet ?? matchMedia(NARROW).matches;
  const closeRef = useRef(close);
  closeRef.current = close;
  const escapeRef = useRef(escape);
  escapeRef.current = escape;
  // Read before a field inside takes focus, so closing returns focus to what opened the panel.
  const [previous] = useState(
    () => document.activeElement as HTMLElement | null,
  );
  useLayoutEffect(() => {
    if (sheet || !ref.current) return;
    const box = ref.current.getBoundingClientRect();
    const a =
      "width" in anchor
        ? anchor
        : { left: anchor.x, right: anchor.x, top: anchor.y, bottom: anchor.y };
    let left = Math.min(a.left, innerWidth - box.width - 8);
    left = Math.max(8, left);
    let top = a.bottom + 6;
    if (top + box.height > innerHeight - 8)
      top = Math.max(8, a.top - box.height - 6);
    setPos({ left, top });
  }, [anchor, sheet]);
  useEffect(() => {
    const outside = (e: PointerEvent) => {
      const target = e.target as Element;
      if (
        !ref.current?.contains(target) &&
        !target.closest?.(".context-menu, .menu-sheet")
      )
        closeRef.current();
    };
    const key = (e: KeyboardEvent) => {
      if (
        e.key === "Escape" &&
        !document.querySelector(".context-menu, .menu-sheet")
      ) {
        e.stopPropagation();
        e.preventDefault();
        if (!escapeRef.current?.()) closeRef.current();
      }
    };
    document.addEventListener("pointerdown", outside, true);
    document.addEventListener("keydown", key, true);
    return () => {
      document.removeEventListener("pointerdown", outside, true);
      document.removeEventListener("keydown", key, true);
      previous?.focus?.({ preventScroll: true });
    };
  }, []);
  const body = (
    <div
      ref={ref}
      className={`popover gl-glass${sheet ? " is-sheet" : ""}${className ? " " + className : ""}`}
      role="dialog"
      aria-label={label}
      style={
        sheet
          ? undefined
          : { width, left: pos?.left ?? -9999, top: pos?.top ?? -9999 }
      }
    >
      {children}
    </div>
  );
  return sheet ? (
    <div
      className={`popover-backdrop${className ? " " + className + "-backdrop" : ""}`}
      onPointerDown={(e) => e.target === e.currentTarget && close()}
    >
      {body}
    </div>
  ) : (
    body
  );
}

/* ---------- date scheduler ---------- */

const quickLook: Record<QuickName, [typeof Calendar, string]> = {
  Today: [Calendar, "tone-green"],
  Tomorrow: [Sunrise, "tone-orange"],
  "This weekend": [Sofa, "tone-blue"],
  "Next week": [ArrowRightToLine, "tone-purple"],
};
const dueOf = (due: Due): Due => ({
  due_date: due.due_date,
  due_time: due.due_time,
  recurrence: due.recurrence,
});

/**
 * The date scheduler, after Todoist's and the native apps' (DateScheduler in apple/Tasks/TaskDetail.swift):
 * type a date or a pattern ("every wed 9am", "next fri"), pick a quick choice, or pick a day in a
 * scrolling list of months, then set the time and repeat at the foot. A day, a quick choice or a typed
 * date applies and closes; the time and repeat keep it open. A popover on wider screens and a
 * full-height sheet on a phone. With a time zone, the time shows it too.
 */
export function DatePicker({
  value: given,
  change,
  close,
  anchor,
  timeZone,
  setTimeZone,
}: {
  value: Due;
  change: (next: Due) => void;
  close: () => void;
  anchor: DOMRect | { x: number; y: number };
  timeZone?: string;
  setTimeZone?: (zone: string) => void;
}) {
  const sheet = matchMedia(NARROW).matches;
  const now = new Date();
  const today = localDate();
  // Kept here as well, so a new time or repeat shows at once whatever copy of the task the caller holds.
  const [value, setValue] = useState<Due>(() => dueOf(given));
  useEffect(
    () => setValue(dueOf(given)),
    [given.due_date, given.due_time, given.recurrence],
  );
  const [typed, setTyped] = useState("");
  const typedDue = readTypedDate(typed, value, now);
  const [timeOpen, setTimeOpen] = useState(false);
  const [menu, setMenu] = useState<MenuRequest | null>(null);
  const firstDay = useMemo(() => firstWeekday(), []);
  const months = useMemo(
    () => calendarMonths(today, value.due_date),
    [today, value.due_date],
  );
  const scroller = useRef<HTMLDivElement>(null);

  const apply = (next: Due) => {
    setValue(next);
    change(next);
  };
  const pick = (date: string | null) => {
    apply(date ? { ...value, due_date: date } : noDue);
    close();
  };
  const submitTyped = () => {
    if (!typedDue) return;
    apply(typedDue);
    close();
  };
  const setTime = (time: string | null) => {
    apply({
      due_date: value.due_date ?? (time ? today : null),
      due_time: time,
      recurrence: value.recurrence,
    });
    setTimeOpen(false);
  };
  const setRepeat = (recurrence: string | null) =>
    apply({
      due_date: value.due_date ?? (recurrence ? today : null),
      due_time: value.due_time,
      recurrence,
    });
  const openRepeat = (e: React.MouseEvent) => {
    const box = e.currentTarget.getBoundingClientRect();
    setTimeOpen(false);
    setMenu({
      x: box.left,
      y: box.bottom + 4,
      title: "Repeat",
      sheet,
      entries: [
        {
          label: "Does not repeat",
          checked: !value.recurrence,
          action: () => setRepeat(null),
        },
        ...["daily", "weekly", "monthly"].map((key) => ({
          label: repeatName(key, value.due_date, now),
          checked: value.recurrence === key,
          action: () => setRepeat(key),
        })),
      ],
    });
  };

  useLayoutEffect(() => {
    // On a phone the keyboard would cover the sheet; it comes back when the sheet closes.
    const active = document.activeElement;
    if (
      sheet &&
      (active instanceof HTMLInputElement ||
        active instanceof HTMLTextAreaElement)
    )
      active.blur();
    // Open on the chosen month, with its name and the space above it in view.
    const box = scroller.current;
    const month = box?.querySelector<HTMLElement>(
      `[data-month="${(value.due_date || today).slice(0, 7)}"]`,
    );
    if (box && month) box.scrollTop = month.offsetTop;
  }, []);

  const [first, second] = typedDue ? dueLines(typedDue, now) : ["", ""];
  const quickRow = (date: string | null, name: string) => {
    const [Icon, tone] =
      date === null
        ? [CircleSlash, "tone-muted"]
        : quickLook[name as QuickName];
    const current = date !== null && date === value.due_date;
    return (
      <button
        key={name}
        type="button"
        className="sched-row"
        aria-pressed={current}
        onClick={() => pick(date)}
      >
        <Icon size={16} className={tone} aria-hidden="true" />
        <span className="sched-row-name">{name}</span>
        {date && <small>{shortDay(date)}</small>}
        <Check
          size={14}
          className={`sched-check${current ? "" : " is-hidden"}`}
          aria-hidden="true"
        />
      </button>
    );
  };
  return (
    <>
      <Popover
        anchor={anchor}
        close={close}
        label="Due date"
        width={344}
        className="date-popover"
        escape={() => {
          if (!timeOpen) return false;
          setTimeOpen(false);
          return true;
        }}
      >
        <div
          className="scheduler"
          onPointerDown={(e) => {
            if (
              timeOpen &&
              !(e.target as Element).closest(".sched-time, .sched-time-button")
            )
              setTimeOpen(false);
          }}
        >
          <div className="sched-head">
            <label className="sched-field">
              <TextCursorInput size={16} aria-hidden="true" />
              <input
                autoFocus={!matchMedia("(pointer: coarse)").matches}
                placeholder="Type a date, e.g. every wed 9am"
                aria-label="Type a date"
                autoComplete="off"
                autoCorrect="off"
                autoCapitalize="off"
                spellCheck={false}
                enterKeyHint="done"
                value={typed}
                onChange={(e) => setTyped(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === "Enter") {
                    e.preventDefault();
                    submitTyped();
                  }
                }}
              />
              {typed && (
                <button
                  type="button"
                  className="sched-clear"
                  aria-label="Clear"
                  onClick={() => setTyped("")}
                >
                  <CircleX size={16} />
                </button>
              )}
            </label>
            {sheet && (
              <button type="button" className="sched-done" onClick={close}>
                Done
              </button>
            )}
          </div>
          {typed.trim() ? (
            <button
              type="button"
              className="sched-typed"
              disabled={!typedDue}
              onClick={submitTyped}
            >
              {typedDue ? (
                <CornerDownLeft
                  size={16}
                  className="sched-typed-icon"
                  aria-hidden="true"
                />
              ) : (
                <CircleHelp size={16} aria-hidden="true" />
              )}
              {typedDue ? (
                <span className="sched-typed-lines">
                  <span>{first}</span>
                  <small className={typedDue.recurrence ? "is-repeat" : ""}>
                    {second}
                  </small>
                </span>
              ) : (
                <span className="sched-typed-lines is-none">
                  Not a date I know
                </span>
              )}
              {typedDue && <strong>Set</strong>}
            </button>
          ) : (
            <div className="sched-quick">
              {quickDates(now).map(({ date, name }) => quickRow(date, name))}
              {value.due_date && quickRow(null, "No date")}
            </div>
          )}
          <div className="sched-dow" aria-hidden="true">
            {weekdayInitials(firstDay).map((initial, i) => (
              <span key={i}>{initial}</span>
            ))}
          </div>
          <div className="sched-months" ref={scroller}>
            {months.map((month) => (
              <section key={month} className="sched-month" data-month={month}>
                <h3>{monthName(month)}</h3>
                <div className="sched-grid">
                  {monthDays(month, firstDay).map((day, i) =>
                    day ? (
                      <button
                        key={day}
                        type="button"
                        className={`sched-day${day === today ? " is-today" : ""}${day === value.due_date ? " is-selected" : ""}${day < today ? " is-past" : ""}`}
                        aria-label={
                          at12(day).toLocaleDateString(undefined, {
                            weekday: "long",
                            month: "long",
                            day: "numeric",
                          }) + (day === today ? ", today" : "")
                        }
                        aria-pressed={day === value.due_date}
                        onClick={() => pick(day)}
                      >
                        <span>{Number(day.slice(8))}</span>
                      </button>
                    ) : (
                      <span key={"e" + i} />
                    ),
                  )}
                </div>
              </section>
            ))}
          </div>
          <div className="sched-foot">
            <button
              type="button"
              className={`sched-foot-button sched-time-button${value.due_time ? " is-set" : ""}`}
              aria-label={`Time, ${value.due_time ? formatTime(value.due_time) : "none"}`}
              aria-expanded={timeOpen}
              onClick={() => setTimeOpen(!timeOpen)}
            >
              <Clock size={15} aria-hidden="true" />
              <span>
                {value.due_time ? formatTime(value.due_time) : "Time"}
              </span>
            </button>
            <button
              type="button"
              className={`sched-foot-button${value.recurrence ? " is-set" : ""}`}
              aria-label={`Repeat, ${value.recurrence ? repeatName(value.recurrence, value.due_date, now) : "none"}`}
              aria-haspopup="menu"
              onClick={openRepeat}
            >
              <Repeat2 size={15} aria-hidden="true" />
              <span>
                {value.recurrence
                  ? repeatName(value.recurrence, value.due_date, now)
                  : "Repeat"}
              </span>
            </button>
            {timeOpen && (
              <SchedulerTime
                time={value.due_time}
                timeZone={timeZone}
                setTimeZone={setTimeZone}
                done={setTime}
              />
            )}
          </div>
        </div>
      </Popover>
      {menu && <ContextMenu request={menu} close={() => setMenu(null)} />}
    </>
  );
}

/** The time, its time zone when there is one, and a way to take the time away. The time changes on
 * Set time or Remove time; the time zone as soon as it is picked. */
function SchedulerTime({
  time,
  timeZone,
  setTimeZone,
  done,
}: {
  time: string | null;
  timeZone?: string;
  setTimeZone?: (zone: string) => void;
  done: (time: string | null) => void;
}) {
  const [draft, setDraft] = useState(time ?? "09:00");
  const zones = useMemo(() => {
    let known: string[] = [];
    try {
      known = Intl.supportedValuesOf("timeZone");
    } catch {
      /* an older browser: only the task's own zone */
    }
    return timeZone && !known.includes(timeZone) ? [timeZone, ...known] : known;
  }, [timeZone]);
  return (
    <div className="sched-time" role="group" aria-label="Time">
      <input
        type="time"
        aria-label="Due time"
        autoFocus={!matchMedia("(pointer: coarse)").matches}
        value={draft}
        onChange={(e) => setDraft(e.target.value)}
        onKeyDown={(e) => {
          if (e.key === "Enter") {
            e.preventDefault();
            done(draft || null);
          }
        }}
      />
      {timeZone && (
        <label className="sched-zone">
          <span>Time zone</span>
          <select
            aria-label="Time zone"
            value={timeZone}
            disabled={!setTimeZone}
            onChange={(e) => setTimeZone?.(e.target.value)}
          >
            {zones.map((zone) => (
              <option key={zone} value={zone}>
                {zone.replaceAll("_", " ")}
              </option>
            ))}
          </select>
        </label>
      )}
      <div className="sched-time-actions">
        {time && (
          <button
            type="button"
            className="sched-remove"
            onClick={() => done(null)}
          >
            Remove time
          </button>
        )}
        <button
          type="button"
          className="sched-set"
          onClick={() => done(draft || null)}
        >
          Set time
        </button>
      </div>
    </div>
  );
}

/** A textarea that grows with its content. */
export function AutoText(
  props: React.TextareaHTMLAttributes<HTMLTextAreaElement> & {
    minRows?: number;
  },
) {
  const { minRows = 1, ...rest } = props;
  const ref = useRef<HTMLTextAreaElement>(null);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = el.scrollHeight + "px";
  }, [props.value]);
  return <textarea ref={ref} rows={minRows} {...rest} />;
}
