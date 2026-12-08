"""Follow-ups: notifications about a goal's next step, a stuck task, a goal that is almost done, and a daily
check-in. They use the reminder worker's delivery path and stop asking after three go unanswered in a row.

A follow-up is one row in `followups` per occurrence, whatever the number of devices. Its deliveries share its key.
Follow-ups are always on. Start checks, stuck and almost done can each be turned off in the notification settings.
The daily check-in is the morning summary: it is sent at summary_time and is off when that is null.
"""

from datetime import datetime, timedelta

from sqlalchemy import func, inspect, or_, select
from sqlalchemy.exc import IntegrityError

from .db import FollowUp, NotificationSettings, Project, Task, now
from .notify import Message, level_for, open_counts
from .scheduling import due_instant, local_today, recurrence_clock, safe_due

KINDS = ("start", "stuck", "almost", "checkin")
TASK_FOLLOWUPS = ("start", "stuck", "almost")
ANSWERS = ("done", "started", "not_today", "opened")
# The buttons on a start check, in the order browsers should show them: some show only the first two.
START_ANSWERS = ("done", "not_today", "started")
# Answers that change the task, and the follow-ups that offer them.
TASK_ANSWERS = {"done": ("start", "stuck", "almost"), "not_today": ("start", "stuck")}
STUCK_PUSHES = 3
IGNORED_LIMIT = 3
STEPS_LEFT = 2
# A follow-up is about now. Two hours late it is no longer worth sending.
LATENESS = timedelta(hours=2)
# How late the reminder worker still sends a task reminder.
REMINDER_LATENESS = timedelta(days=1)
# Follow-ups sent in place of the task's reminder at the same moment.
STANDS_IN = ("start", "stuck")
DEFAULT_CLOCK = "09:00"
CATEGORIES = {
    "start": "FOLLOWUP_START",
    "stuck": "FOLLOWUP_OPEN",
    "almost": "FOLLOWUP_OPEN",
    "checkin": "FOLLOWUP_OPEN",
}
# As the settings name them.
NAMES = {"start": "Start checks", "stuck": "Stuck", "almost": "Almost done"}
# The kinds a person turns on and off. The check-in follows summary_time and never pauses.
TOGGLED = TASK_FOLLOWUPS
# Next steps named in the check-in notification before "N more".
CHECKIN_STEPS = 2


def kind_state(preferences, kind):
    stored = ((preferences.followups if preferences else None) or {}).get(kind) or {}
    return {
        "on": stored.get("on", True),
        "paused_at": stored.get("paused_at"),
        "resumed_at": stored.get("resumed_at"),
        "asked": stored.get("asked", False),
    }


def set_kind_state(preferences, kind, **values):
    states = dict(preferences.followups or {})
    states[kind] = {**kind_state(preferences, kind), **values}
    # A new dict, so SQLAlchemy sees the JSON column change.
    preferences.followups = states


def enabled(preferences, kind):
    if kind == "checkin":
        return bool(preferences and preferences.summary_time)
    state = kind_state(preferences, kind)
    return state["on"] and not state["paused_at"]


def iso(instant):
    return instant.isoformat(timespec="seconds")


def parse(value):
    return datetime.fromisoformat(value) if value else None


def local_instant(day, clock, zone):
    """A wall time on a local date in UTC, moved forward past a spring-forward gap."""
    try:
        return due_instant(day, recurrence_clock(day, clock, zone), zone)
    except (ValueError, OverflowError, LookupError, TypeError):
        return None


def task_time(task):
    """When a task follow-up is due: the task's due time, or 09:00 on its due date when it has no time."""
    if task.due_time:
        return safe_due(task)
    if task.due_date:
        return local_instant(task.due_date, DEFAULT_CLOCK, task.time_zone)
    return None


def slot_after(preferences, instant):
    """The next check-in time, or 09:00 when the check-in is off, in the settings' time zone."""
    clock = (preferences and preferences.summary_time) or DEFAULT_CLOCK
    zone = preferences.summary_zone if preferences else "UTC"
    today = local_today(instant, zone)
    for day in (today, today + timedelta(days=1), today + timedelta(days=2)):
        at = local_instant(day, clock, zone)
        if at and at >= instant:
            return at
    return instant


def goals(db, user_id):
    return db.scalars(select(Project).where(Project.user_id == user_id, Project.state == "active")).all()


def open_steps(db, project):
    """Open tasks in a goal other than its final task."""
    return db.scalar(
        select(func.count(Task.id)).where(
            Task.project_id == project.id, Task.completed.is_(False), Task.id != project.final_task_id
        )
    )


def finished_steps(db, project):
    return db.scalar(
        select(func.count(Task.id)).where(
            Task.project_id == project.id, Task.completed.is_(True), Task.id != project.final_task_id
        )
    )


def next_step(db, project):
    """The goal's marked next step, or its first open step, for a follow-up to open."""
    task = db.get(Task, project.next_task_id) if project.next_task_id else None
    if task and not task.completed and task.project_id == project.id:
        return task
    return db.scalars(
        select(Task)
        .where(Task.project_id == project.id, Task.completed.is_(False), Task.id != project.final_task_id)
        .order_by(Task.due_date.is_(None), Task.due_date, Task.created_at)
        .limit(1)
    ).first()


def start_applies(db, task, project, scheduled_for):
    return (
        project is not None
        and project.state == "active"
        and project.next_task_id == task.id
        and not task.completed
        and bool(task.due_time)
        and safe_due(task) == scheduled_for
    )


def stuck_key(task):
    # Once at 3 pushes, again at 6, and so on, never on every push.
    return f"stuck:{task.id}:{task.push_count // STUCK_PUSHES}"


def find(db, user_id, key):
    return db.scalar(select(FollowUp).where(FollowUp.user_id == user_id, FollowUp.key == key))


def record(db, user_id, kind, key, scheduled_for, space, task_id=None):
    found = find(db, user_id, key)
    if found:
        return found
    row = FollowUp(
        user_id=user_id, kind=kind, key=key, scheduled_for=scheduled_for, space=space, task_id=task_id, created_at=now()
    )
    try:
        with db.begin_nested():
            db.add(row)
            db.flush()
    except IntegrityError:
        return find(db, user_id, key)
    return row


def answered(db, row):
    if row.answered_at:
        return True
    # Doing the task some other way also answers a follow-up about it.
    if row.task_id and row.sent_at:
        task = db.get(Task, row.task_id)
        return bool(task and task.completed and task.completed_at and task.completed_at >= row.sent_at)
    return False


def ignored_in_a_row(db, user_id, kind, preferences):
    """True when the last three follow-ups of this kind that reached a device all went unanswered."""
    resumed = parse(kind_state(preferences, kind)["resumed_at"])
    query = select(FollowUp).where(FollowUp.user_id == user_id, FollowUp.kind == kind, FollowUp.sent_at.is_not(None))
    if resumed:
        query = query.where(FollowUp.sent_at > resumed)
    recent = db.scalars(query.order_by(FollowUp.scheduled_for.desc()).limit(IGNORED_LIMIT)).all()
    return len(recent) == IGNORED_LIMIT and not any(answered(db, row) for row in recent)


def due_followups(db, user_id, preferences, instant):
    """Record every follow-up that is due now and return the rows still to send.

    Also returns the (task id, instant) pairs a follow-up covers, so the task's plain reminder at the same
    moment is not sent as well.
    """
    stuck_at = set()
    earliest = instant - LATENESS

    def due_now(at):
        return at is not None and earliest <= at <= instant

    if enabled(preferences, "stuck"):
        stuck = db.scalars(
            select(Task).where(
                Task.user_id == user_id,
                Task.completed.is_(False),
                Task.push_count >= STUCK_PUSHES,
                Task.due_date.is_not(None),
            )
        ).all()
        for task in stuck:
            at = task_time(task)
            if due_now(at) and task.updated_at <= at:
                row = record(db, user_id, "stuck", stuck_key(task), at, task.space, task.id)
                # An earlier stuck follow-up for the same count says nothing about this moment.
                if row and row.scheduled_for == at:
                    stuck_at.add((task.id, at))
    for project in goals(db, user_id):
        task = db.get(Task, project.next_task_id) if project.next_task_id else None
        if enabled(preferences, "start") and task and task.project_id == project.id and not task.completed:
            at = safe_due(task) if task.due_time else None
            # A stuck follow-up already covers this moment for this task.
            if due_now(at) and task.updated_at <= at and (task.id, at) not in stuck_at:
                record(db, user_id, "start", f"start:{task.id}:{iso(at)}", at, project.space, task.id)
        final = db.get(Task, project.final_task_id) if project.final_task_id else None
        if (
            enabled(preferences, "almost")
            and final
            and not final.completed
            and open_steps(db, project) == STEPS_LEFT
            and finished_steps(db, project)
        ):
            # It becomes true right after a step is finished, in the app. Tell at the next check-in time.
            key = f"almost:{project.id}"
            if not find(db, user_id, key):
                step = next_step(db, project)
                record(db, user_id, "almost", key, slot_after(preferences, instant), project.space, step and step.id)
    if enabled(preferences, "checkin"):
        today = local_today(instant, preferences.summary_zone)
        for day in (today - timedelta(days=1), today):
            at = local_instant(day, preferences.summary_time, preferences.summary_zone)
            if due_now(at) and preferences.updated_at <= at:
                record(db, user_id, "checkin", f"checkin:{day.isoformat()}", at, "both")
    # Follow-ups sent, or about to be, instead of the task's reminder at the same moment. A reminder can go out
    # up to a day late, so look back as far.
    covered = set(
        db.execute(
            select(FollowUp.task_id, FollowUp.scheduled_for).where(
                FollowUp.user_id == user_id,
                FollowUp.kind.in_(STANDS_IN),
                FollowUp.scheduled_for.between(instant - REMINDER_LATENESS, instant),
                or_(FollowUp.sent_at.is_not(None), FollowUp.answered_at.is_not(None)),
            )
        ).all()
    )
    rows = db.scalars(
        select(FollowUp).where(
            FollowUp.user_id == user_id,
            FollowUp.sent_at.is_(None),
            FollowUp.answered_at.is_(None),
            FollowUp.scheduled_for.between(earliest, instant),
        )
    ).all()
    pending = []
    for row in rows:
        if not enabled(preferences, row.kind):
            continue
        if row.kind in TOGGLED and ignored_in_a_row(db, user_id, row.kind, preferences):
            # Stop asking. The next check-in mentions it once, and the settings can resume it.
            fresh(db, preferences)
            set_kind_state(preferences, row.kind, paused_at=iso(instant), asked=False)
            db.add(preferences)
            continue
        pending.append(row)
        if row.kind in STANDS_IN:
            covered.add((row.task_id, row.scheduled_for))
    return pending, covered


def fresh(db, preferences):
    """Read the settings again just before changing them, so a save from the settings screen is not lost."""
    if preferences is not None and inspect(preferences).persistent:
        db.refresh(preferences)


def paused_kinds(preferences):
    return [kind for kind in TOGGLED if kind_state(preferences, kind)["paused_at"]]


def next_steps(db, user_id):
    """Each active goal's next step, in both spaces, soonest due first."""
    steps = [step for step in (next_step(db, project) for project in goals(db, user_id)) if step]
    return sorted(steps, key=lambda task: (task.due_date is None, task.due_date, task.created_at))


def checkin_body(db, user_id, preferences, instant, key):
    """For example "Next: Email the landlord. 3 due today." Empty when there is nothing to say."""
    sentences = []
    steps = next_steps(db, user_id)
    if steps:
        named = [step.title[:60] for step in steps[:CHECKIN_STEPS]]
        if len(steps) > CHECKIN_STEPS:
            named.append(f"{len(steps) - CHECKIN_STEPS} more")
        sentences.append("Next: " + " · ".join(named) + ".")
    today, overdue = open_counts(db, user_id, instant, preferences.summary_zone)
    counts = ([f"{today} due today"] if today else []) + ([f"{overdue} overdue"] if overdue else [])
    if counts:
        sentences.append(", ".join(counts) + ".")
    # asked holds the check-in that mentioned it, so every device's copy of that check-in says the same.
    unasked = [kind for kind in paused_kinds(preferences) if kind_state(preferences, kind)["asked"] in (False, key)]
    if not sentences:
        # Never a notification about pauses alone. The next one that has something to say mentions them.
        return "", [], False
    if unasked:
        names = ", ".join(NAMES[kind] for kind in unasked)
        sentences.append(f"Paused after {IGNORED_LIMIT} unanswered: {names}. Change in Settings.")
    return " ".join(sentences), unasked, bool(steps)


def build(db, row, preferences, instant):
    """The notification for a follow-up, or None when it no longer applies."""
    if row.answered_at or not enabled(preferences, row.kind):
        return None
    # The check-in's counts are for the day where the settings are, so its badge matches its text.
    zone = preferences.summary_zone if row.kind == "checkin" else None
    today, overdue = open_counts(db, row.user_id, instant, zone)
    base = {
        "kind": row.kind,
        "category": CATEGORIES[row.kind],
        "followup_id": row.id,
        "badge": today + overdue,
    }
    if row.kind == "checkin":
        day = datetime.fromisoformat(row.key.split(":", 1)[1]).date()
        if local_instant(day, preferences.summary_time, preferences.summary_zone) != row.scheduled_for:
            return None
        body, _, has_steps = checkin_body(db, row.user_id, preferences, instant, row.key)
        if not body:
            return None
        # The daily check-in is also the morning summary. With no goal to name it stays as quiet as the summary was.
        return Message(
            title="Today",
            body=body,
            thread="summary",
            level="active" if has_steps else "passive",
            relevance=0.6 if has_steps else 0.5,
            collapse="summary",
            url="/?deepthink=checkin",
            open={"conversation": "checkin"},
            **base,
        )
    task = db.get(Task, row.task_id) if row.task_id else None
    if not task or task.completed:
        return None
    project = db.get(Project, task.project_id) if task.project_id else None
    common = {
        "task_id": task.id,
        "thread": task.project_id or "inbox",
        "level": level_for(task, preferences),
        "collapse": "task-" + task.id,
        **base,
    }
    if row.kind == "start":
        if not start_applies(db, task, project, row.scheduled_for):
            return None
        cue = getattr(task, "cue", None)
        return Message(
            title=task.title[:160],
            subtitle=project.name[:100],
            body=(cue[:160] if cue else "Time to start"),
            relevance=0.8,
            url="/?task=" + task.id,
            open={"task_id": task.id},
            answers=list(START_ANSWERS),
            **common,
        )
    if row.kind == "stuck":
        if task.push_count < STUCK_PUSHES or stuck_key(task) != row.key:
            return None
        return Message(
            title=task.title[:160],
            subtitle=project.name[:100] if project else "",
            body=f"Pushed back {task.push_count} times. Open to find the hard part.",
            relevance=0.7,
            url="/?task=" + task.id + "&deepthink=unstick",
            open={"conversation": "unstick", "task_id": task.id},
            **common,
        )
    # almost: the key names the goal; the row's task is the step to open.
    goal = db.get(Project, row.key.split(":", 1)[1])
    final = db.get(Task, goal.final_task_id) if goal and goal.final_task_id else None
    if not goal or goal.state != "active" or not final or final.completed or open_steps(db, goal) != STEPS_LEFT:
        return None
    return Message(
        title=goal.name[:100],
        body=f"{STEPS_LEFT} left, then: {final.title[:120]}",
        relevance=0.7,
        url="/#/project/" + goal.id,
        open={"project_id": goal.id},
        **common,
    )


def mark_sent(db, user_id, key, instant):
    row = find(db, user_id, key)
    if row and row.sent_at is None:
        row.sent_at = instant
        if row.kind == "checkin":
            preferences = db.get(NotificationSettings, user_id)
            fresh(db, preferences)
            _, unasked, _ = checkin_body(db, user_id, preferences, instant, key) if preferences else ("", [], False)
            for kind in unasked:
                set_kind_state(preferences, kind, asked=key)


def tomorrow(task, instant):
    return local_today(instant, task.time_zone) + timedelta(days=1)
