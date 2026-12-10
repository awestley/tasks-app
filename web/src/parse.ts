// Quick add parsing, in the browser, so details highlight as you type and capture works offline.
// Mirrors api/tasks/quick_add.py; both run the cases in api/tests/quick_add_cases.json.
// Unrecognized text stays in the title. A token the user dismissed (its "kind:text" key in
// `ignore`) also stays in the title.

export type TokenKind =
  | "date"
  | "time"
  | "recurrence"
  | "priority"
  | "project"
  | "label"
  | "reminder";
export type Token = {
  kind: TokenKind;
  start: number;
  end: number;
  text: string;
};
export type Recurrence = "daily" | "weekly" | "monthly";
export type Parsed = {
  title: string;
  due_date: string | null;
  due_time: string | null;
  recurrence: Recurrence | null;
  priority: number | null;
  project_id: string | null;
  labels: string[];
  /** Only an explicit reminder ("!30m before"). Tasks with a time also get the automatic one. */
  reminder_minutes: number | null;
  tokens: Token[];
};
type ProjectRef = { id: string; name: string };
type Options = { projects?: ProjectRef[]; now?: Date; ignore?: Set<string> };

export const tokenKey = (t: Pick<Token, "kind" | "text">) =>
  `${t.kind}:${t.text.toLowerCase()}`;

const WEEKDAYS = [
  ["monday", "mon"],
  ["tuesday", "tues", "tue"],
  ["wednesday", "wed"],
  ["thursday", "thurs", "thur", "thu"],
  ["friday", "fri"],
  ["saturday"],
  ["sunday"],
];
const WEEKDAY = WEEKDAYS.flat().join("|");
const MONTHS = [
  "jan(?:uary)?",
  "feb(?:ruary)?",
  "mar(?:ch)?",
  "apr(?:il)?",
  "may",
  "june?",
  "july?",
  "aug(?:ust)?",
  "sep(?:t(?:ember)?)?",
  "oct(?:ober)?",
  "nov(?:ember)?",
  "dec(?:ember)?",
];
const MONTH = MONTHS.join("|");
const weekdayIndex = (word: string) =>
  WEEKDAYS.findIndex((names) => names.includes(word.toLowerCase()));
const monthIndex = (word: string) =>
  MONTHS.findIndex((m) => new RegExp(`^(?:${m})$`, "i").test(word));

// Words that come before a date and go with it: "due Friday", "by tomorrow", "over the weekend".
const PREP = String.raw`(?:(?:due(?:\s+(?:on|by))?|by|on|until|till)\s+)?`;
const RELATIVE_PREP = String.raw`(?:(?:due(?:\s+(?:on|by))?|by|for|until|till|over)\s+)?`;
const TIME_PREP = String.raw`(?:(?:at|by|around)\s+)?`;
// Numbers as typed or as dictation writes them ("in two days", "in an hour").
const NUMBER_WORDS: Record<string, number> = {
  a: 1,
  an: 1,
  one: 1,
  two: 2,
  three: 3,
  four: 4,
  five: 5,
  six: 6,
  seven: 7,
  eight: 8,
  nine: 9,
  ten: 10,
  eleven: 11,
  twelve: 12,
  fifteen: 15,
  twenty: 20,
  thirty: 30,
  "forty five": 45,
};
const NUMBER_WORD =
  "a couple(?: of)?|couple(?: of)?|forty[- ]five|" +
  Object.keys(NUMBER_WORDS)
    .filter((w) => !w.includes(" "))
    .sort((a, b) => b.length - a.length)
    .join("|");
const number = (word: string) => {
  const w = word.toLowerCase();
  if (/^\d+$/.test(w)) return Number(w);
  if (w.includes("couple")) return 2;
  return NUMBER_WORDS[w.replace("-", " ")];
};
// Priority 1 is the most urgent, as the chips name them: Urgent, High, Medium, Normal.
const PRIORITY_WORD =
  "(?:priority|priorty|proirity|prioirty|priroity|priortiy|prio|pri)";
const LEVELS: Record<string, number> = {
  urgent: 1,
  highest: 1,
  top: 1,
  critical: 1,
  high: 2,
  medium: 3,
  med: 3,
  mid: 3,
  normal: 4,
  low: 4,
  lowest: 4,
  one: 1,
  two: 2,
  three: 3,
  four: 4,
};
const LEVEL =
  "urgent|highest|top|critical|high|medium|med|mid|normal|lowest|low";
const EDGE_PRIORITY: Record<string, number> = {
  urgent: 1,
  urgently: 1,
  asap: 1,
  important: 2,
};
const EDGE_WORD = String.raw`(?:(?:this is|it['’]?s|it is)\s+)?(?:(?:very|really|super)\s+)?(urgent|urgently|asap|important)`;
const TIMES: Record<string, string> = {
  morning: "09:00",
  afternoon: "15:00",
  evening: "19:00",
  night: "21:00",
  noon: "12:00",
  midnight: "00:00",
};

/** A 1 to 12 hour said without am or pm, as a 24-hour hour. */
function clockHour(
  hour: number,
  period: string | null,
  evening: boolean,
  guess: boolean,
) {
  if (
    period === "afternoon" ||
    period === "evening" ||
    period === "night" ||
    (period === null && evening)
  )
    return period !== "afternoon" && hour === 12 ? 0 : (hour % 12) + 12;
  if (period === "morning") return hour % 12;
  // "at 3" is 3pm; "at 9" is 9am.
  if (guess) return hour <= 6 ? hour + 12 : hour;
  return hour;
}

const pad = (n: number) => String(n).padStart(2, "0");
export const isoDate = (d: Date) =>
  `${String(d.getFullYear()).padStart(4, "0")}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
const addDays = (d: Date, days: number) => {
  const next = new Date(d.getFullYear(), d.getMonth(), d.getDate() + days, 12);
  return next;
};
const addMonths = (d: Date, months: number) => {
  const first = new Date(d.getFullYear(), d.getMonth() + months, 1, 12);
  const last = new Date(first.getFullYear(), first.getMonth() + 1, 0).getDate();
  first.setDate(Math.min(d.getDate(), last));
  return first;
};
/** Monday = 0 ... Sunday = 6, like Python's weekday(). */
const mondayIndex = (d: Date) => (d.getDay() + 6) % 7;
const escape = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
const re = (source: string, flags = "i") => new RegExp(source, flags);

/** The Saturday this weekend (today on a weekend day), or a week later for "next weekend". */
export function weekendDate(now: Date, next = false) {
  const day = mondayIndex(now);
  return addDays(now, (day === 6 ? 0 : 5 - day) + (next ? 7 : 0));
}
/** Monday of next week. */
export const nextWeekDate = (now: Date) => addDays(now, 7 - mondayIndex(now));

export function parseQuick(text: string, options: Options = {}): Parsed {
  const now = options.now || new Date();
  const ignore = options.ignore || new Set<string>();
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 12);
  const empty: Parsed = {
    title: text,
    due_date: null,
    due_time: null,
    recurrence: null,
    priority: null,
    project_id: null,
    labels: [],
    reminder_minutes: null,
    tokens: [],
  };
  const result: Parsed = { ...empty, labels: [], tokens: [] };
  let masked = text;
  let due: Date | null = null;

  // Find a match in the text not yet used, record it as a token and blank it out. Like Python's
  // re.finditer, a match `accept` turns down is skipped and the search goes on after it.
  function take(
    pattern: RegExp,
    kind: TokenKind,
    accept?: (match: RegExpExecArray) => boolean,
  ): RegExpExecArray | null {
    const search = new RegExp(
      pattern.source,
      pattern.flags.replace("g", "") + "g",
    );
    for (;;) {
      const match = search.exec(masked);
      if (!match) return null;
      const matchEnd = match.index + match[0].length;
      if (!match[0]) {
        search.lastIndex++;
        continue;
      }
      if (accept && !accept(match)) {
        search.lastIndex = matchEnd;
        continue;
      }
      let start = match.index,
        end = matchEnd;
      while (start < end && /\s/.test(masked[start])) start++;
      while (end > start && /\s/.test(masked[end - 1])) end--;
      const word = text.slice(start, end);
      const blank = (ch: string) =>
        masked.slice(0, start) + ch.repeat(end - start) + masked.slice(end);
      if (ignore.has(tokenKey({ kind, text: word }))) {
        masked = blank("\u0001"); // stays in the title, and is not matched again
        search.lastIndex = matchEnd;
        continue;
      }
      masked = blank(" ");
      result.tokens.push({ kind, start, end, text: word });
      return match;
    }
  }
  const after = (match: RegExpExecArray) =>
    masked.slice(match.index + match[0].length);
  /** Nothing but punctuation follows, once other recognized words are out. */
  const phraseEnd = (match: RegExpExecArray) =>
    /^\s*(?:[,.;:!?\-–—]|$)/.test(after(match));
  const before = (match: RegExpExecArray) => masked.slice(0, match.index);
  /** "night" right after a day: "Monday night", "tomorrow night". */
  const endsDate = (match: RegExpExecArray) => {
    const end = text.slice(0, match.index).trimEnd().length;
    return result.tokens.some(
      (t) => t.end === end && (t.kind === "date" || t.kind === "recurrence"),
    );
  };
  /** "in a minute" is a figure of speech; "in an hour" is a time. */
  const notAMeasure = (match: RegExpExecArray) =>
    !(
      match[1] &&
      ["a", "an"].includes(match[1].toLowerCase()) &&
      match[2].toLowerCase().startsWith("min")
    );
  /** "Decide on our top priority" is about a priority, not one. */
  const noDeterminer = (match: RegExpExecArray) =>
    phraseEnd(match) &&
    !/\b(?:\w+['’]s|our|my|your|their|his|her|its|the|a|an|on|by|this|that|is|what|whats|what's)\s*$/i.test(
      before(match),
    );
  /** "Mark email as important" and "Decide what is important" keep their words. */
  const edgeEnd = (match: RegExpExecArray) =>
    !/\b(?:as|is|it|are|was|be|what['’]?s|most|more|so|not)\s*$/i.test(
      before(match),
    );
  /** "on the 2nd" or "12/15," is a date; "Read the 2nd chapter" and "1/2 cup" are not. */
  const standsAsDate = (match: RegExpExecArray) =>
    /^\s*(?:due|by|on|until|till)\b/i.test(match[0]) ||
    /^\s*(?:[,.;:!?\-–—]|$)/.test(after(match)) ||
    /^\s*(?:at\b|@|#|p[1-4]\b|\d{1,2}(?::\d{2})?\s*[ap]\.?\s?m\b|morning|afternoon|evening|noon|tonight)/i.test(
      after(match),
    );

  let match: RegExpExecArray | null;
  let recurringDay: number | null = null;
  let period: string | null = null; // morning, afternoon, evening or night, when said
  let evening = false; // "tonight": a bare hour is in the evening
  // "Remind me to call mom at 3" is said to Siri and to dictation; the task is "Call mom".
  take(/^\s*(?:please\s+)?remind me to\s+/i, "reminder");
  // "every friday" wins over a bare "weekly" elsewhere in the text ("Write weekly review every friday").
  match =
    take(
      re(
        String.raw`\b(?:every|each|ev)\s+(day|week|month|morning|afternoon|evening|night|${WEEKDAY})\b`,
      ),
      "recurrence",
    ) || take(/\b(daily|weekly|monthly|nightly)\b/i, "recurrence");
  if (match) {
    const word = match[1].toLowerCase();
    if (
      [
        "day",
        "daily",
        "morning",
        "afternoon",
        "evening",
        "night",
        "nightly",
      ].includes(word)
    ) {
      result.recurrence = "daily";
      if (word in TIMES || word === "nightly")
        period = word === "nightly" ? "night" : word;
    } else if (word === "month" || word === "monthly")
      result.recurrence = "monthly";
    else {
      result.recurrence = "weekly";
      if (word !== "week" && word !== "weekly")
        recurringDay = weekdayIndex(word);
    }
  }
  // Priority as Todoist writes it. Spoken forms ("high priority") are read last, below.
  match = take(/(?<!\S)p([1-4])(?![\w-]|[.,]\w)/i, "priority");
  if (match) result.priority = Number(match[1]);
  const projects = [...(options.projects || [])].sort(
    (a, b) => b.name.length - a.name.length,
  );
  for (const project of projects) {
    const name = escape(project.name);
    if (
      take(
        re(`(?<!\\S)(?:#|hashtag\\s+)${name}(?![\\p{L}\\p{N}_])`, "iu"),
        "project",
      ) ||
      take(
        re(
          String.raw`\b(?:in|to|for|under|into|on)\s+(?:the\s+|my\s+)?${name}\s+(?:project|list)\b`,
        ),
        "project",
      )
    ) {
      result.project_id = project.id;
      break;
    }
  }
  while (
    (match = take(/(?<!\S)@([\p{L}\p{N}_-]{1,40})(?![\p{L}\p{N}_-])/u, "label"))
  ) {
    const label = match[1].toLowerCase();
    if (!result.labels.includes(label)) result.labels.push(label);
  }

  // Dates. Explicit ISO dates count only if valid; invalid text stays in the title.
  const iso = /\b(\d{4})-(\d{2})-(\d{2})\b/.exec(masked);
  if (iso) {
    const d = new Date(2000, +iso[2] - 1, +iso[3], 12);
    d.setFullYear(+iso[1]);
    if (+iso[1] > 0 && d.getMonth() === +iso[2] - 1 && d.getDate() === +iso[3])
      if (take(re(`${PREP}\\b${iso[0]}\\b`), "date")) due = d;
  }
  if (!due) {
    match = take(
      re(
        String.raw`\b${RELATIVE_PREP}(day after tomorrow|tomorrow|tmrw|tmr|today|tod|tonight|yesterday|eod|end of (?:the )?day)\b(?!['’]\w)`,
      ),
      "date",
    );
    if (match) {
      const word = match[1].toLowerCase();
      due = addDays(
        today,
        word === "day after tomorrow"
          ? 2
          : ["tomorrow", "tmrw", "tmr"].includes(word)
            ? 1
            : word === "yesterday"
              ? -1
              : 0,
      );
      evening = word === "tonight";
    }
  }
  if (!due) {
    match = take(
      re(
        String.raw`\bin\s+(\d{1,3}|${NUMBER_WORD})\s+(days?|weeks?|months?)\b`,
      ),
      "date",
    );
    if (match) {
      const n = number(match[1]),
        unit = match[2].toLowerCase();
      due = unit.startsWith("month")
        ? addMonths(today, n)
        : addDays(today, n * (unit.startsWith("week") ? 7 : 1));
    }
  }
  if (!due) {
    match = take(
      re(
        String.raw`\b${RELATIVE_PREP}(next week|next month|next weekend|this weekend|the weekend|weekend|eow|eom|end of (?:the |this )?week|end of (?:the |this )?month)\b(?!['’]\w)`,
      ),
      "date",
    );
    if (match) {
      const word = match[1].toLowerCase().replace(/\s+/g, " ");
      const firstOfNext = new Date(
        today.getFullYear(),
        today.getMonth() + 1,
        1,
        12,
      );
      due =
        word === "next week"
          ? nextWeekDate(today)
          : word === "next month"
            ? firstOfNext
            : word === "eow" || word.endsWith("week")
              ? addDays(today, (4 - mondayIndex(today) + 7) % 7)
              : word === "eom" || word.endsWith("month")
                ? addDays(firstOfNext, -1)
                : weekendDate(today, word === "next weekend");
    }
  }
  if (!due) {
    match = take(
      re(
        String.raw`\b${PREP}(${MONTH})\.?\s+(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?\b`,
      ),
      "date",
    );
    let month = -1,
      day = 0,
      year = 0;
    if (match) {
      month = monthIndex(match[1]);
      day = Number(match[2]);
      year = Number(match[3] || 0);
    } else {
      match = take(
        re(
          String.raw`\b${PREP}(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(${MONTH})\b(?:,?\s+(\d{4})\b)?`,
        ),
        "date",
        (m) => !/\sof\s/i.test(m[0]) || standsAsDate(m),
      );
      if (match) {
        month = monthIndex(match[2]);
        day = Number(match[1]);
        year = Number(match[3] || 0);
      }
    }
    if (match && month >= 0) {
      due = dayOf(year, month, day, today);
      if (!due) result.tokens.pop(); // "Feb 31": not a date. Give the text back.
    }
  }
  if (!due) {
    // 12/15 and 12/15/2027, month first.
    match = take(
      re(
        String.raw`\b${PREP}(1[0-2]|0?[1-9])/(3[01]|[12]\d|0?[1-9])(?:/(\d{4}|\d{2}))?\b(?!/)`,
      ),
      "date",
      standsAsDate,
    );
    if (match) {
      let year = Number(match[3] || 0);
      if (year > 0 && year < 100) year += 2000;
      due = dayOf(year, Number(match[1]) - 1, Number(match[2]), today);
      if (!due) result.tokens.pop();
    }
  }
  if (!due) {
    // "on the 15th": this month, or next month once it has passed.
    match = take(
      re(String.raw`\b${PREP}the\s+(3[01]|[12]\d|0?[1-9])(?:st|nd|rd|th)\b`),
      "date",
      standsAsDate,
    );
    if (match) {
      const day = Number(match[1]);
      for (let ahead = 0; ahead < 3 && !due; ahead++) {
        const d = new Date(
          today.getFullYear(),
          today.getMonth() + ahead,
          day,
          12,
        );
        if (d.getDate() === day && d >= today) due = d;
      }
      if (!due) result.tokens.pop();
    }
  }
  if (!due) {
    match = take(
      re(
        String.raw`\b${PREP}(?:this\s+(?:coming\s+)?|coming\s+)?(next\s+)?(${WEEKDAY})\b(?!['’]\w)`,
      ),
      "date",
    );
    if (match) {
      const target = weekdayIndex(match[2]);
      const current = mondayIndex(today);
      const days = match[1] ? 7 - current + target : (target - current + 7) % 7;
      due = addDays(today, days);
    }
  }

  // Times
  if (!due) {
    match = take(
      re(
        String.raw`\bin\s+(?:(\d{1,3}|${NUMBER_WORD})\s*(hours?|hrs?|minutes?|mins?)|(half an? hour))\b`,
      ),
      "time",
      notAMeasure,
    );
    if (match) {
      const minutes = match[3]
        ? 30
        : number(match[1]) * (match[2].toLowerCase().startsWith("h") ? 60 : 1);
      const at = new Date(now.getTime() + minutes * 60000);
      due = new Date(at.getFullYear(), at.getMonth(), at.getDate(), 12);
      result.due_time = `${pad(at.getHours())}:${pad(at.getMinutes())}`;
    }
  }
  if (!result.due_time && take(/\bnight\b/i, "time", endsDate))
    period = "night";
  if (!result.due_time) {
    // A part of the day, with or without an hour: "7 in the evening", "this afternoon", "at noon".
    match = take(
      re(
        String.raw`\b(?:${TIME_PREP}(1[0-2]|0?[1-9])(?::([0-5]\d))?(?:\s*o['’]?clock)?\s+)?(?:(?:at|in the|this)\s+)?(morning|afternoon|evening|noon|midnight)\b(?!['’]\w)` +
          String.raw`|\b${TIME_PREP}(1[0-2]|0?[1-9])(?::([0-5]\d))?(?:\s*o['’]?clock)?\s+at (night)\b`,
      ),
      "time",
    );
    if (match) {
      const [hour, minute, w] = match[3]
        ? [match[1], match[2], match[3]]
        : [match[4], match[5], match[6]];
      const word = w.toLowerCase();
      if (word === "noon" || word === "midnight") result.due_time = TIMES[word];
      else if (hour)
        result.due_time = `${pad(clockHour(Number(hour), word, false, false))}:${pad(Number(minute || 0))}`;
      else period = word;
    }
  }
  if (!result.due_time) {
    match = take(
      re(
        String.raw`\b${TIME_PREP}(1[0-2]|0?[1-9])(?::([0-5]\d))?\s*([ap])\.?\s?m\b\.?`,
      ),
      "time",
    );
    if (match) {
      const hour =
        (Number(match[1]) % 12) + (match[3].toLowerCase() === "p" ? 12 : 0);
      result.due_time = `${pad(hour)}:${pad(Number(match[2] || 0))}`;
    }
  }
  if (!result.due_time) {
    match = take(
      re(String.raw`\b${TIME_PREP}([01]?\d|2[0-3]):([0-5]\d)\b`),
      "time",
    );
    if (match) {
      let hour = Number(match[1]);
      if (hour > 0 && hour <= 12)
        hour = clockHour(hour, period, evening, false);
      result.due_time = `${pad(hour)}:${match[2]}`;
    }
  }
  if (!result.due_time) {
    // "at 3" or "3 o'clock": the hour alone, only at the end of a phrase so "at 5 Main St" stays.
    match =
      take(
        re(String.raw`\b${TIME_PREP}(1[0-2]|0?[1-9])\s*o['’]?clock\b`),
        "time",
        (m) => /^\s*(?:at|around)\b/i.test(m[0]) || phraseEnd(m),
      ) ||
      take(/\b(?:at|around)\s+(1[0-2]|0?[1-9])(?=\s*(?:[,.;!?]|$))/i, "time");
    if (match)
      result.due_time = `${pad(clockHour(Number(match[1]), period, evening, true))}:00`;
  }
  if (!result.due_time && (period || evening))
    result.due_time = TIMES[period || "evening"];

  // A reminder needs a time to count from; without one the words stay in the title.
  if (result.due_time) {
    match =
      take(
        /(?<!\S)!(\d{1,5})\s*(m|mins?|minutes?|h|hrs?|hours?)\s*(?:b|before)(?![\p{L}\p{N}_])/iu,
        "reminder",
      ) ||
      take(
        re(
          String.raw`[,;]?\s*\b(?:and\s+)?(?:remind(?: me)?|(?:with\s+)?(?:an?\s+)?reminder)\s+(?:(\d{1,5}|${NUMBER_WORD})\s+(minutes?|mins?|hours?|hrs?)|(half an? hour))\s+(?:before|ahead|early|earlier)\b`,
        ),
        "reminder",
      );
    if (match) {
      const minutes = match[3]
        ? 30
        : number(match[1]) * (match[2].toLowerCase().startsWith("h") ? 60 : 1);
      if (minutes <= 10080) result.reminder_minutes = minutes;
      else result.tokens.pop();
    }
  }

  // "high priority", "priority 2", "priority: urgent", read once dates and times are out of the way
  // and only where the phrase ends, so "Review high priority bugs" keeps its words.
  if (result.priority === null) {
    match =
      take(
        re(
          String.raw`(?:\b(?:with|as)\s+(?:an?\s+|the\s+)?|\bset to\s+|\bmake it\s+|\bmark(?: it)? as\s+)?\b(${LEVEL})[\s-]+${PRIORITY_WORD}\b`,
        ),
        "priority",
        noDeterminer,
      ) ||
      take(
        re(
          String.raw`(?:\b(?:with|set)\s+(?:the\s+|a\s+)?)?\b${PRIORITY_WORD}(?:\s+(?:is|of|to)\s+|\s*[:=-]\s*|\s+)(${LEVEL}|[1-4]|one|two|three|four)\b`,
        ),
        "priority",
        phraseEnd,
      );
    if (match)
      result.priority = /^\d$/.test(match[1])
        ? Number(match[1])
        : LEVELS[match[1].toLowerCase()];
  }
  // "Urgent: renew passport", "ASAP call the bank", "Call the bank, it's urgent".
  if (result.priority === null) {
    match =
      take(
        /^\s*(?:(urgent|important|asap)\s*[:!,.\-–—]+|(asap)\b)/i,
        "priority",
      ) ||
      take(
        re(String.raw`[\s,;:-]*\b${EDGE_WORD}[.!]*\s*$`),
        "priority",
        edgeEnd,
      );
    if (match)
      result.priority = EDGE_PRIORITY[(match[1] || match[2]).toLowerCase()];
  }

  if (recurringDay !== null && !due)
    due = addDays(today, (recurringDay - mondayIndex(today) + 7) % 7);
  if (result.due_time && !due) {
    const clock = `${pad(now.getHours())}:${pad(now.getMinutes())}`;
    due = result.due_time > clock ? today : addDays(today, 1);
  }
  if (result.recurrence && !due) due = today;
  if (
    evening &&
    result.due_time?.startsWith("00:") &&
    due &&
    isoDate(due) === isoDate(today)
  )
    due = addDays(today, 1); // "at 12 tonight"
  result.due_date = due ? isoDate(due) : null;

  const spans = [...result.tokens].sort((a, b) => a.start - b.start);
  const title = cleanedTitle(text, spans);
  if (!title || result.labels.length > 20) return empty;
  result.title = title;
  result.tokens = spans;
  return result;
}

/** The date, a year on if it has passed and no year was said, or null if there is no such day. */
function dayOf(year: number, month: number, day: number, today: Date) {
  const d = new Date(year || today.getFullYear(), month, day, 12);
  if (d.getMonth() !== month) return null;
  if (year || d >= today) return d;
  // Feb 29 passed this year: next year has none, so it is not a date.
  const next = new Date(d.getFullYear() + 1, month, day, 12);
  return next.getMonth() === month ? next : null;
}

/** The text without the recognized words, and without the commas and full stop that went with them. */
function cleanedTitle(text: string, spans: Token[]) {
  if (!spans.length)
    return text.replace(/\s+/g, " ").replace(/^[\s,]+|[\s,]+$/g, "");
  let title = "",
    at = 0;
  for (const span of spans) {
    title += text.slice(at, span.start) + " ";
    at = span.end;
  }
  let tail = text.slice(at);
  // Dictation ends with a full stop: "Respond to Nelson tomorrow, high priority."
  if (/^[\s.,;:!?]*$/.test(tail)) tail = "";
  title = (title + tail)
    .replace(/\s+/g, " ")
    .replace(/\s+([,.;:!?])(?=\s|$)/g, "$1")
    .replace(/([,;:])[,;:.]+/g, "$1")
    .replace(/^[\s,.;:!?\-–—]+|[\s,;:\-–—]+$/g, "");
  if (!tail)
    title = title
      .replace(/(?:\s+(?:and|with|due|for|on|by|at))+$/i, "")
      .replace(/[\s,;:\-–—]+$/, "");
  // "Tomorrow at 3 PM, call the dentist." ends with dictation's full stop, not an abbreviation's.
  if (/\b\w{2,}\.$/.test(title) && title.split(".").length === 2)
    title = title.slice(0, -1);
  // "Tomorrow, call mom" starts with a capital as the sentence did.
  const lead = text.length - text.trimStart().length;
  if (title && spans[0].start === lead && /^\p{Lu}/u.test(text.trimStart()))
    title = title[0].toUpperCase() + title.slice(1);
  return title;
}

/** The text with every token of these kinds removed, for when a picker replaces what was typed. */
export function stripTokens(text: string, tokens: Token[], kinds: TokenKind[]) {
  let out = "",
    at = 0;
  for (const t of tokens) {
    if (!kinds.includes(t.kind)) continue;
    out += text.slice(at, t.start);
    at = t.end;
  }
  return (out + text.slice(at)).replace(/\s{2,}/g, " ").replace(/^\s+/, "");
}
