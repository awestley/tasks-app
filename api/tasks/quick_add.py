"""Conservative, deterministic English quick entry. Unrecognized text stays in the title."""

import re
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends
from pydantic import Field, field_validator
from sqlalchemy import select
from sqlalchemy.orm import Session

from .auth import authenticate
from .db import Project, get_db
from .scheduling import zone_name
from .schemas import Model

router = APIRouter(prefix="/api/v1", tags=["Quick entry"])


class ParseInput(Model):
    text: str = Field(min_length=1, max_length=500)
    time_zone: str = Field(default="UTC", max_length=100)
    _zone = field_validator("time_zone")(zone_name)


class ParsedToken(Model):
    kind: str
    text: str


class ParsedTask(Model):
    title: str
    due_date: date | None = None
    due_time: str | None = None
    time_zone: str
    reminder_minutes: int | None = None
    recurrence: str | None = None
    priority: int | None = None
    labels: list[str] = Field(default_factory=list)
    project_id: str | None = None
    recognized: list[str] = Field(default_factory=list)
    # The recognized words in the order found, with what each one set: date, time, recurrence,
    # priority, project, label or reminder.
    tokens: list[ParsedToken] = Field(default_factory=list)


WEEKDAYS = [
    ["monday", "mon"],
    ["tuesday", "tues", "tue"],
    ["wednesday", "wed"],
    ["thursday", "thurs", "thur", "thu"],
    ["friday", "fri"],
    ["saturday"],
    ["sunday"],
]
# "Today's report" is about a report, not due today.
NOT_POSSESSIVE = r"(?!['’]\w)"
WEEKDAY = "|".join(name for names in WEEKDAYS for name in names)
MONTHS = [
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
]
MONTH = "|".join(MONTHS)
TIMES = {
    "morning": "09:00",
    "afternoon": "15:00",
    "evening": "19:00",
    "night": "21:00",
    "noon": "12:00",
    "midnight": "00:00",
}

# Words that come before a date and go with it: "due Friday", "by tomorrow", "over the weekend".
PREP = r"(?:(?:due(?:\s+(?:on|by))?|by|on|until|till)\s+)?"
RELATIVE_PREP = r"(?:(?:due(?:\s+(?:on|by))?|by|for|until|till|over)\s+)?"
TIME_PREP = r"(?:(?:at|by|around)\s+)?"
# Numbers as typed or as dictation writes them ("in two days", "in an hour").
NUMBER_WORDS = {
    "a": 1,
    "an": 1,
    "one": 1,
    "two": 2,
    "three": 3,
    "four": 4,
    "five": 5,
    "six": 6,
    "seven": 7,
    "eight": 8,
    "nine": 9,
    "ten": 10,
    "eleven": 11,
    "twelve": 12,
    "fifteen": 15,
    "twenty": 20,
    "thirty": 30,
    "forty-five": 45,
    "forty five": 45,
}
NUMBER_WORD = r"a couple(?: of)?|couple(?: of)?|forty[- ]five|" + "|".join(
    sorted((w for w in NUMBER_WORDS if " " not in w and "-" not in w), key=len, reverse=True)
)
# Priority 1 is the most urgent, as the chips name them: Urgent, High, Medium, Normal.
PRIORITY_WORD = r"(?:priority|priorty|proirity|prioirty|priroity|priortiy|prio|pri)"
LEVELS = {
    "urgent": 1,
    "highest": 1,
    "top": 1,
    "critical": 1,
    "high": 2,
    "medium": 3,
    "med": 3,
    "mid": 3,
    "normal": 4,
    "low": 4,
    "lowest": 4,
    "one": 1,
    "two": 2,
    "three": 3,
    "four": 4,
}
LEVEL = "urgent|highest|top|critical|high|medium|med|mid|normal|lowest|low"
EDGE_PRIORITY = {"urgent": 1, "urgently": 1, "asap": 1, "important": 2}
EDGE_WORD = r"(?:(?:this is|it['’]?s|it is)\s+)?(?:(?:very|really|super)\s+)?(urgent|urgently|asap|important)"


def number(word):
    word = word.lower()
    if word.isdigit():
        return int(word)
    if "couple" in word:
        return 2
    return NUMBER_WORDS[word.replace("-", " ") if word.replace("-", " ") in NUMBER_WORDS else word]


def weekday_index(word):
    return next(i for i, names in enumerate(WEEKDAYS) if word.lower() in names)


def month_index(word):
    return next(i for i, pattern in enumerate(MONTHS) if re.fullmatch(pattern, word, re.IGNORECASE))


def add_months(day, months):
    month = day.month - 1 + months
    year, month = day.year + month // 12, month % 12 + 1
    last = (date(year + month // 12, month % 12 + 1, 1) - timedelta(days=1)).day
    return date(year, month, min(day.day, last))


def clock_hour(hour, period, evening, guess):
    """A 1 to 12 hour said without am or pm, as a 24-hour hour."""
    if period in ("afternoon", "evening", "night") or (period is None and evening):
        return 0 if period != "afternoon" and hour == 12 else hour % 12 + 12
    if period == "morning":
        return hour % 12
    if guess:
        # "at 3" is 3pm; "at 9" is 9am.
        return hour + 12 if hour <= 6 else hour
    return hour


def parse_task(text, zone, projects=(), instant=None):
    """The same rules as web/src/parse.ts; both run tests/quick_add_cases.json."""
    current = instant or datetime.now(ZoneInfo(zone))
    current = current.astimezone(ZoneInfo(zone))
    today = current.date()
    result = ParsedTask(title=text, time_zone=zone)
    masked = text
    spans = []

    # ASCII, as in the browser: "ſ" is not "s", and "３" is not a digit.
    def take(pattern, kind, flags=re.I | re.A, accept=None):
        nonlocal masked
        for match in re.finditer(pattern, masked, flags):
            if accept and not accept(match):
                continue
            start, end = match.start(), match.end()
            while start < end and masked[start].isspace():
                start += 1
            while end > start and masked[end - 1].isspace():
                end -= 1
            masked = masked[:start] + " " * (end - start) + masked[end:]
            spans.append((start, end, kind))
            return match
        return None

    def untake():
        spans.pop()

    def phrase_end(match):
        """Nothing but punctuation follows, once other recognized words are out."""
        return re.match(r"\s*(?:[,.;:!?\-–—]|$)", masked[match.end() :]) is not None

    def ends_date(match):
        """ "night" right after a day: "Monday night", "tomorrow night"."""
        before = len(text[: match.start()].rstrip())
        return any(end == before and kind in ("date", "recurrence") for _, end, kind in spans)

    def not_a_measure(match):
        """ "in a minute" is a figure of speech; "in an hour" is a time."""
        return not (match[1] and match[1].lower() in ("a", "an") and match[2].lower().startswith("min"))

    def no_determiner(match):
        """ "Decide on our top priority" is about a priority, not one."""
        return phrase_end(match) and not re.search(
            r"\b(?:\w+['’]s|our|my|your|their|his|her|its|the|a|an|on|by|this|that|is|what|whats|what's)\s*$",
            masked[: match.start()],
            re.I,
        )

    def edge_end(match):
        """ "Mark email as important" and "Decide what is important" keep their words."""
        return not re.search(
            r"\b(?:as|is|it|are|was|be|what['’]?s|most|more|so|not)\s*$", masked[: match.start()], re.I
        )

    def stands_as_date(match):
        """ "on the 2nd" or "12/15," is a date; "Read the 2nd chapter" and "1/2 cup" are not."""
        return bool(re.match(r"\s*(?:due|by|on|until|till)\b", match[0], re.I)) or bool(
            re.match(r"\s*(?:[,.;:!?\-–—]|$)", masked[match.end() :], re.I)
            or re.match(
                r"\s*(?:at\b|@|#|p[1-4]\b|\d{1,2}(?::\d{2})?\s*[ap]\.?\s?m\b|morning|afternoon|evening|noon|tonight)",
                masked[match.end() :],
                re.I,
            )
        )

    due = None
    recurring_day = None
    period = None  # morning, afternoon, evening or night, when said
    evening = False  # "tonight": a bare hour is in the evening
    # "Remind me to call mom at 3" is said to Siri and to dictation; the task is "Call mom".
    take(r"^\s*(?:please\s+)?remind me to\s+", "reminder")
    # "every friday" wins over a bare "weekly" elsewhere in the text ("Write weekly review every friday").
    match = take(
        rf"\b(?:every|each|ev)\s+(day|week|month|morning|afternoon|evening|night|{WEEKDAY})\b", "recurrence"
    ) or take(r"\b(daily|weekly|monthly|nightly)\b", "recurrence")
    if match:
        word = match[1].lower()
        if word in ("day", "daily", "morning", "afternoon", "evening", "night", "nightly"):
            result.recurrence = "daily"
            if word in TIMES or word == "nightly":
                period = "night" if word == "nightly" else word
        elif word in ("month", "monthly"):
            result.recurrence = "monthly"
        else:
            result.recurrence = "weekly"
            if word not in ("week", "weekly"):
                recurring_day = weekday_index(word)

    # Priority as Todoist writes it. Spoken forms ("high priority") are read last, below.
    match = take(r"(?<!\S)p([1-4])(?![\w-]|[.,]\w)", "priority")
    if match:
        result.priority = int(match[1])
    for project in sorted(projects, key=lambda p: len(p.name), reverse=True):
        name = re.escape(project.name)
        if take(r"(?<!\S)(?:#|hashtag\s+)" + name + r"(?!\w)", "project", re.I) or take(
            r"\b(?:in|to|for|under|into|on)\s+(?:the\s+|my\s+)?" + name + r"\s+(?:project|list)\b", "project", re.I
        ):
            result.project_id = project.id
            break
    while match := take(r"(?<!\S)@([\w-]{1,40})(?![\w-])", "label", 0):
        if match[1].lower() not in result.labels:
            result.labels.append(match[1].lower())

    # Dates. Explicit ISO dates count only if valid; invalid text stays in the title.
    match = re.search(r"\b\d{4}-\d{2}-\d{2}\b", masked, re.A)
    if match:
        try:
            due = date.fromisoformat(match[0])
            take(PREP + r"\b" + match[0] + r"\b", "date")
        except ValueError:
            pass
    if due is None:
        match = take(
            rf"\b{RELATIVE_PREP}(day after tomorrow|tomorrow|tmrw|tmr|today|tod|tonight|yesterday|eod|end of (?:the )?day)\b"
            + NOT_POSSESSIVE,
            "date",
        )
        if match:
            word = match[1].lower()
            due = today + timedelta(
                days=2
                if word == "day after tomorrow"
                else 1
                if word in ("tomorrow", "tmrw", "tmr")
                else -1
                if word == "yesterday"
                else 0
            )
            evening = word == "tonight"
    if due is None:
        match = take(rf"\bin\s+(\d{{1,3}}|{NUMBER_WORD})\s+(days?|weeks?|months?)\b", "date")
        if match:
            n, unit = number(match[1]), match[2].lower()
            due = (
                add_months(today, n)
                if unit.startswith("month")
                else today + timedelta(days=n * (7 if unit.startswith("week") else 1))
            )
    if due is None:
        match = take(
            rf"\b{RELATIVE_PREP}(next week|next month|next weekend|this weekend|the weekend|weekend|eow|eom|"
            r"end of (?:the |this )?week|end of (?:the |this )?month)\b" + NOT_POSSESSIVE,
            "date",
        )
        if match:
            word = re.sub(r"\s+", " ", match[1].lower())
            if word == "next week":
                due = today + timedelta(days=7 - today.weekday())
            elif word == "next month":
                due = add_months(today.replace(day=1), 1)
            elif word == "eow" or word.endswith("week"):
                due = today + timedelta(days=(4 - today.weekday()) % 7)
            elif word == "eom" or word.endswith("month"):
                due = add_months(today.replace(day=1), 1) - timedelta(days=1)
            else:
                due = today + timedelta(
                    days=(0 if today.weekday() == 6 else 5 - today.weekday()) + (7 if word == "next weekend" else 0)
                )
    if due is None:
        match = take(rf"\b{PREP}({MONTH})\.?\s+(?:the\s+)?(\d{{1,2}})(?:st|nd|rd|th)?(?:,?\s+(\d{{4}}))?\b", "date")
        parts = (match[1], match[2], match[3]) if match else None
        if not match:
            match = take(
                rf"\b{PREP}(?:the\s+)?(\d{{1,2}})(?:st|nd|rd|th)?\s+(?:of\s+)?({MONTH})\b(?:,?\s+(\d{{4}})\b)?",
                "date",
                accept=lambda m: not re.search(r"\sof\s", m[0], re.I) or stands_as_date(m),
            )
            parts = (match[2], match[1], match[3]) if match else None
        if parts:
            month, day, year = month_index(parts[0]) + 1, int(parts[1]), int(parts[2] or 0)
            try:
                found = date(year or today.year, month, day)
                if not year and found < today:
                    found = date(found.year + 1, month, day)
                due = found
            except ValueError:
                untake()  # "Feb 31" is not a date; the words stay in the title.
    if due is None:
        # 12/15 and 12/15/2027, month first.
        match = take(
            rf"\b{PREP}(1[0-2]|0?[1-9])/(3[01]|[12]\d|0?[1-9])(?:/(\d{{4}}|\d{{2}}))?\b(?!/)",
            "date",
            accept=stands_as_date,
        )
        if match:
            year = int(match[3]) if match[3] else 0
            year = year + 2000 if 0 < year < 100 else year
            try:
                found = date(year or today.year, int(match[1]), int(match[2]))
                if not year and found < today:
                    found = date(found.year + 1, found.month, found.day)
                due = found
            except ValueError:
                untake()
    if due is None:
        # "on the 15th": this month, or next month once it has passed.
        match = take(rf"\b{PREP}the\s+(3[01]|[12]\d|0?[1-9])(?:st|nd|rd|th)\b", "date", accept=stands_as_date)
        if match:
            day = int(match[1])
            for ahead in range(3):
                first = add_months(today.replace(day=1), ahead)
                try:
                    found = first.replace(day=day)
                except ValueError:
                    continue
                if found >= today:
                    due = found
                    break
            if due is None:
                untake()
    if due is None:
        match = take(
            rf"\b{PREP}(?:this\s+(?:coming\s+)?|coming\s+)?(next\s+)?({WEEKDAY})\b" + NOT_POSSESSIVE,
            "date",
        )
        if match:
            target = weekday_index(match[2])
            days = 7 - today.weekday() + target if match[1] else (target - today.weekday()) % 7
            due = today + timedelta(days=days)

    # Times
    if due is None:
        match = take(
            rf"\bin\s+(?:(\d{{1,3}}|{NUMBER_WORD})\s*(hours?|hrs?|minutes?|mins?)|(half an? hour))\b",
            "time",
            accept=not_a_measure,
        )
        if match:
            minutes = 30 if match[3] else number(match[1]) * (60 if match[2].lower().startswith("h") else 1)
            at = current + timedelta(minutes=minutes)
            due, result.due_time = at.date(), at.strftime("%H:%M")
    if not result.due_time and take(r"\bnight\b", "time", accept=ends_date):
        period = "night"
    if not result.due_time:
        # A part of the day, with or without an hour: "7 in the evening", "this afternoon", "at noon".
        match = take(
            rf"\b(?:{TIME_PREP}(1[0-2]|0?[1-9])(?::([0-5]\d))?(?:\s*o['’]?clock)?\s+)?"
            r"(?:(?:at|in the|this)\s+)?(morning|afternoon|evening|noon|midnight)\b"
            + NOT_POSSESSIVE
            + rf"|\b{TIME_PREP}(1[0-2]|0?[1-9])(?::([0-5]\d))?(?:\s*o['’]?clock)?\s+at (night)\b",
            "time",
        )
        if match:
            hour, minute, word = (match[1], match[2], match[3]) if match[3] else (match[4], match[5], match[6])
            word = word.lower()
            if word in ("noon", "midnight"):
                result.due_time = TIMES[word]
            elif hour:
                result.due_time = f"{clock_hour(int(hour), word, False, False):02}:{int(minute or 0):02}"
            else:
                period = word
    if not result.due_time:
        match = take(rf"\b{TIME_PREP}(1[0-2]|0?[1-9])(?::([0-5]\d))?\s*([ap])\.?\s?m\b\.?", "time")
        if match:
            hour = int(match[1]) % 12 + (12 if match[3].lower() == "p" else 0)
            result.due_time = f"{hour:02}:{int(match[2] or 0):02}"
    if not result.due_time:
        match = take(rf"\b{TIME_PREP}([01]?\d|2[0-3]):([0-5]\d)\b", "time")
        if match:
            hour = int(match[1])
            if hour <= 12:
                hour = clock_hour(hour, period, evening, False) if hour else hour
            result.due_time = f"{hour:02}:{match[2]}"
    if not result.due_time:
        # "at 3" or "3 o'clock": the hour alone, only at the end of a phrase so "at 5 Main St" stays.
        match = take(
            rf"\b{TIME_PREP}(1[0-2]|0?[1-9])\s*o['’]?clock\b",
            "time",
            accept=lambda m: bool(re.match(r"\s*(?:at|around)\b", m[0], re.I)) or phrase_end(m),
        ) or take(r"\b(?:at|around)\s+(1[0-2]|0?[1-9])(?=\s*(?:[,.;!?]|$))", "time")
        if match:
            result.due_time = f"{clock_hour(int(match[1]), period, evening, True):02}:00"
    if not result.due_time and (period or evening):
        result.due_time = TIMES[period or "evening"]

    # A reminder needs a time to count from; without one the words stay in the title.
    reminder = None
    if result.due_time:
        match = take(r"(?<!\S)!(\d{1,5})\s*(m|mins?|minutes?|h|hrs?|hours?)\s*(?:b|before)(?!\w)", "reminder") or take(
            rf"[,;]?\s*\b(?:and\s+)?(?:remind(?: me)?|(?:with\s+)?(?:an?\s+)?reminder)\s+"
            rf"(?:(\d{{1,5}}|{NUMBER_WORD})\s+(minutes?|mins?|hours?|hrs?)|(half an? hour))\s+(?:before|ahead|early|earlier)\b",
            "reminder",
        )
        if match:
            if match.lastindex and match.lastindex >= 3 and match[3]:
                reminder = 30
            else:
                reminder = number(match[1]) * (60 if match[2].lower().startswith("h") else 1)
            if reminder > 10080:
                reminder = None
                untake()

    # "high priority", "priority 2", "priority: urgent", read once dates and times are out of the way
    # and only where the phrase ends, so "Review high priority bugs" keeps its words.
    if result.priority is None:
        match = take(
            rf"(?:\b(?:with|as)\s+(?:an?\s+|the\s+)?|\bset to\s+|\bmake it\s+|\bmark(?: it)? as\s+)?\b({LEVEL})[\s-]+{PRIORITY_WORD}\b",
            "priority",
            accept=no_determiner,
        ) or take(
            rf"(?:\b(?:with|set)\s+(?:the\s+|a\s+)?)?\b{PRIORITY_WORD}(?:\s+(?:is|of|to)\s+|\s*[:=-]\s*|\s+)({LEVEL}|[1-4]|one|two|three|four)\b",
            "priority",
            accept=phrase_end,
        )
        if match:
            result.priority = int(match[1]) if match[1].isdigit() else LEVELS[match[1].lower()]
    # "Urgent: renew passport", "ASAP call the bank", "Call the bank, it's urgent".
    if result.priority is None:
        match = take(r"^\s*(?:(urgent|important|asap)\s*[:!,.\-–—]+|(asap)\b)", "priority") or take(
            rf"[\s,;:-]*\b{EDGE_WORD}[.!]*\s*$", "priority", accept=edge_end
        )
        if match:
            result.priority = EDGE_PRIORITY[next(g for g in match.groups() if g).lower()]

    if recurring_day is not None and due is None:
        due = today + timedelta(days=(recurring_day - today.weekday()) % 7)
    if result.due_time and due is None:
        due = today if result.due_time > current.strftime("%H:%M") else today + timedelta(days=1)
    if result.recurrence and due is None:
        due = today
    if evening and result.due_time.startswith("00:") and due == today:
        due = today + timedelta(days=1)  # "at 12 tonight"
    result.due_date = due
    if result.due_time:
        result.reminder_minutes = reminder if reminder is not None else 0

    spans.sort()
    title = cleaned_title(text, [(start, end) for start, end, _ in spans])
    if not title or len(result.labels) > 20:
        return ParsedTask(title=text, time_zone=zone)
    result.title = title
    result.recognized = [text[start:end] for start, end, _ in spans]
    result.tokens = [ParsedToken(kind=kind, text=text[start:end]) for start, end, kind in spans]
    return result


def cleaned_title(text, spans):
    """The text without the recognized words, and without the commas and full stop that went with them."""
    if not spans:
        return re.sub(r"\s+", " ", text).strip(" ,")
    title, at = "", 0
    for start, end in spans:
        title += text[at:start] + " "
        at = end
    tail = text[at:]
    # Dictation ends with a full stop: "Respond to Nelson tomorrow, high priority."
    if re.fullmatch(r"[\s.,;:!?]*", tail):
        tail = ""
    title = re.sub(r"\s+", " ", title + tail)
    title = re.sub(r"\s+([,.;:!?])(?=\s|$)", r"\1", title)
    title = re.sub(r"([,;:])[,;:.]+", r"\1", title)
    title = title.lstrip(" ,.;:!?-–—").rstrip(" ,;:-–—")
    if not tail:
        title = re.sub(r"(?:\s+(?:and|with|due|for|on|by|at))+$", "", title, flags=re.I).rstrip(" ,;:-–—")
    # "Tomorrow at 3 PM, call the dentist." ends with dictation's full stop, not an abbreviation's.
    if re.search(r"\b\w{2,}\.$", title) and title.count(".") == 1:
        title = title[:-1]
    # "Tomorrow, call mom" starts with a capital as the sentence did.
    if title and spans[0][0] == len(text) - len(text.lstrip()) and text.lstrip()[:1].isupper():
        title = title[0].upper() + title[1:]
    return title


def typed_when(text, zone, current, kind, examples):
    """The date and time (or None) in a typed phrase from a notification's reply field, such as "in 2 hours",
    "20 min", "2h", "tonight" or "Friday 3pm", read with the quick add rules. Raises ValueError with a message
    to show, naming the `kind` it wanted and `examples` to try, when there is none."""
    phrase = " ".join(text.split()).rstrip(".!")
    # A reply field gets "for an hour", "until 5" and "to Friday" as often as "in an hour".
    phrase = re.sub(r"^(?:snooze|remind me|move it|move|for|until|till|til|to)\s+", "", phrase, flags=re.I)
    phrase = re.sub(r"^(\d+)\s*h$", r"\1 hours", phrase, flags=re.I)
    phrase = re.sub(r"^(\d+)\s*m$", r"\1 minutes", phrase, flags=re.I)
    parsed = parse_task("Snooze " + phrase, zone, instant=current)
    if parsed.due_date is None and not phrase.lower().startswith("in "):
        # A bare duration: "20 min", "an hour", "half an hour".
        parsed = parse_task("Snooze in " + phrase, zone, instant=current)
    if parsed.due_date is None:
        raise ValueError(f'Could not read a {kind} in "{text.strip()}". Try {examples}.')
    day, clock = parsed.due_date, parsed.due_time
    # "Friday 3pm" typed on Friday at 4pm means next Friday here, not a time that has passed.
    today = current.strftime("%a").lower()
    if day == current.date() and clock and local_instant(day, clock, zone) <= current:
        if re.search(r"\b" + today, phrase, flags=re.I):
            day += timedelta(days=7)
    return day, clock


def local_instant(day, clock, zone):
    hour, minute = (int(part) for part in clock.split(":"))
    return datetime.combine(day, datetime.min.time()).replace(hour=hour, minute=minute, tzinfo=ZoneInfo(zone))


def snooze_time(text, zone, instant=None):
    """When to notify again for a typed snooze: "in 2 hours", "20 min", "2h", "tonight", "Friday 3pm".
    A date without a time means 09:00 that day. Raises ValueError with a message to show when no time
    can be read or the time has passed."""
    current = (instant or datetime.now(ZoneInfo(zone))).astimezone(ZoneInfo(zone))
    day, clock = typed_when(text, zone, current, "time", '"in 2 hours", "tonight" or "Friday 3pm"')
    until = local_instant(day, clock or "09:00", zone)
    if until <= current:
        raise ValueError(f"{until.strftime('%a %H:%M')} has already passed.")
    return until


def reschedule_to(text, zone, instant=None):
    """The new due date, and time or None, for a typed reschedule: "tomorrow", "next week", "Friday 3pm",
    "in 2 hours". Raises ValueError with a message to show when no date can be read or it has passed."""
    current = (instant or datetime.now(ZoneInfo(zone))).astimezone(ZoneInfo(zone))
    day, clock = typed_when(text, zone, current, "date", '"tomorrow", "next week" or "Friday 3pm"')
    if day < current.date() or (clock and local_instant(day, clock, zone) <= current):
        raise ValueError(f"{day.strftime('%a %b %-d')}{' ' + clock if clock else ''} has already passed.")
    return day, clock


@router.post("/tasks/parse", response_model=ParsedTask)
def preview(data: ParseInput, user=Depends(authenticate), db: Session = Depends(get_db)):
    projects = db.scalars(select(Project).where(Project.user_id == user.id)).all()
    return parse_task(data.text, data.time_zone, projects)
