"""Task history for deep think: an event for each change to a task, the figures built from it, and the setting
that turns on each phase of the rollout.

Events are written in the same transaction as the change, from the API's own task routes, so every client
(web, Apple, Siri, MCP, the agent) is covered without changes of its own.
"""

from collections import defaultdict
from datetime import date, datetime, timedelta
from statistics import median
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from pydantic import Field
from sqlalchemy import select
from sqlalchemy.orm import Session

from .auth import authenticate
from .db import PlanningSettings, Project, Task, TaskEvent, get_db, now
from .scheduling import zone_name
from .schemas import Model, Space

router = APIRouter(prefix="/api/v1", tags=["Progress"])

# What a client may say it is, in the X-Tasks-Client header.
CLIENTS = {"web", "apple", "siri", "voice", "mcp"}
# Otherwise the credential decides. An agent run is always "agent", whichever client it went through.
CREDENTIAL_SOURCES = {"web": "web", "shell": "web", "native": "apple", "api": "api", "agent": "agent"}
# Changes recorded as "edited", with old and new values. A description is long and changes as you type, so
# only the fact that it changed is kept. Checklist ticks are left out.
EDITED_FIELDS = (
    "title",
    "project_id",
    "heading_id",
    "space",
    "due_time",
    "priority",
    "labels",
    "recurrence",
    "reminder_minutes",
    "alert_style",
    "cue",
    "effort_minutes",
)
STUCK_PUSHES = 3
PHASES = 3


def event_source(request: Request, user=Depends(authenticate)) -> str:
    """Which client made the change. Depends on authenticate so the credential is known; FastAPI runs it once."""
    kind = getattr(getattr(request.state, "credential", None), "kind", None)
    if kind == "agent":
        return "agent"
    claimed = request.headers.get("x-tasks-client", "").strip().lower()
    if claimed in CLIENTS:
        return claimed
    return CREDENTIAL_SOURCES.get(kind, "api")


def plain(value):
    if isinstance(value, (date, datetime)):
        return value.isoformat()
    return value


def record(db, user_id, task, kind, source, data=None, **values):
    """Add an event for a task. values override what is read from the task (its project and space)."""
    db.add(
        TaskEvent(
            user_id=user_id,
            task_id=task.id,
            project_id=values.get("project_id", task.project_id),
            space=values.get("space", task.space),
            kind=kind,
            source=source,
            at=now(),
            data=data or {},
        )
    )


def pushed_later(old: date | None, new: date | None) -> bool:
    """A push is a due date moved to a later day. Adding, removing or bringing a date forward is not."""
    return old is not None and new is not None and new > old


def change_events(task, changes, complete):
    """The events for one PATCH, from the stored task (before) and the validated changes (after)."""
    found = []
    if complete and not task.completed:
        found.append(("completed", {}))
    elif not complete and task.completed:
        found.append(("reopened", {}))
    new_due = changes.get("due_date", task.due_date)
    if new_due != task.due_date:
        later = pushed_later(task.due_date, new_due)
        found.append(("rescheduled", {"from": plain(task.due_date), "to": plain(new_due), "later": later}))
    edited = {
        name: {"from": plain(getattr(task, name)), "to": plain(changes[name])}
        for name in EDITED_FIELDS
        if name in changes and changes[name] != getattr(task, name)
    }
    if "description" in changes and changes["description"] != task.description:
        edited["description"] = {"changed": True}
    if edited:
        found.append(("edited", {"changes": edited}))
    return found


def planning_phase(db, user_id) -> int:
    row = db.get(PlanningSettings, user_id)
    return row.phase if row else 0


class PlanningSettingsIn(Model):
    # 0: event log only. 1: goals and deep think in Claude over MCP. 2: the everyday apps show plans and the
    # Stuck action. 3: follow-ups. Each phase includes the ones before it.
    phase: int = Field(ge=0, le=PHASES)


class PlanningSettingsOut(Model):
    phase: int
    updated_at: datetime | None = None


@router.get("/planning/settings", response_model=PlanningSettingsOut)
def planning_settings(user=Depends(authenticate), db: Session = Depends(get_db)):
    """Which deep think phase is on. Phases turn on in order, so one number covers them all."""
    return db.get(PlanningSettings, user.id) or {"phase": 0, "updated_at": None}


@router.put("/planning/settings", response_model=PlanningSettingsOut)
def save_planning_settings(data: PlanningSettingsIn, user=Depends(authenticate), db: Session = Depends(get_db)):
    """Set the deep think phase. A lower number turns off every phase above it; nothing stored is removed."""
    row = db.get(PlanningSettings, user.id) or PlanningSettings(user_id=user.id)
    row.phase = data.phase
    row.updated_at = now()
    db.add(row)
    db.commit()
    return row


class TaskEventOut(Model):
    id: int
    task_id: str
    project_id: str | None
    space: str
    kind: str
    source: str
    at: datetime
    data: dict


@router.get("/tasks/{task_id}/events", response_model=list[TaskEventOut])
def task_events(
    task_id: str,
    limit: int = Query(100, ge=1, le=500),
    user=Depends(authenticate),
    db: Session = Depends(get_db),
):
    """A task's history, newest first: created, completed, reopened, rescheduled (from, to, later), snoozed,
    edited (old and new values) and deleted. Also works for a deleted task."""
    query = (
        select(TaskEvent)
        .where(TaskEvent.user_id == user.id, TaskEvent.task_id == task_id)
        .order_by(TaskEvent.at.desc(), TaskEvent.id.desc())
        .limit(limit)
    )
    return db.scalars(query).all()


def days_between(start: datetime, end: datetime) -> float:
    return round((end - start).total_seconds() / 86400, 2)


def share(part: int, whole: int) -> float | None:
    return round(part / whole, 3) if whole else None


def space_figures(space, completed, open_tasks, pushes, names, zone, since_day, until_day):
    # A restored task can carry a completion time from before it was created here.
    durations = [max(days_between(t.created_at, t.completed_at), 0.0) for t in completed]
    by_project = defaultdict(list)
    for task, days in zip(completed, durations, strict=True):
        by_project[task.project_id].append(days)
    per_day = defaultdict(int)
    for task in completed:
        per_day[task.completed_at.replace(tzinfo=ZoneInfo("UTC")).astimezone(zone).date()] += 1
    stuck = [t for t in open_tasks if t.push_count >= STUCK_PUSHES]
    most_pushed = sorted((t for t in open_tasks if t.push_count), key=lambda t: (-t.push_count, t.created_at))[:10]
    return {
        "space": space,
        "completed": {
            "count": len(durations),
            "median_days": round(median(durations), 2) if durations else None,
            "done_within_1_day": share(sum(d <= 1 for d in durations), len(durations)),
            "done_within_3_days": share(sum(d <= 3 for d in durations), len(durations)),
            "by_project": sorted(
                (
                    {
                        "project_id": project_id,
                        "name": names.get(project_id, "Inbox"),
                        "count": len(values),
                        "median_days": round(median(values), 2),
                    }
                    for project_id, values in by_project.items()
                ),
                key=lambda item: -item["count"],
            ),
        },
        "open_tasks": len(open_tasks),
        "stuck_tasks": len(stuck),
        "stuck_share": share(len(stuck), len(open_tasks)),
        "pushes": pushes,
        "most_pushed": [
            {
                "id": t.id,
                "title": t.title,
                "project": names.get(t.project_id, "Inbox"),
                "push_count": t.push_count,
                "due_date": plain(t.due_date),
                "created_at": plain(t.created_at),
            }
            for t in most_pushed
        ],
        "completed_per_day": [
            {"date": day.isoformat(), "count": per_day[day]}
            for day in (since_day + timedelta(days=offset) for offset in range((until_day - since_day).days + 1))
        ],
    }


class ProgressOut(Model):
    recording_since: datetime | None
    days: int
    time_zone: str
    spaces: list[dict]


@router.get("/progress", response_model=ProgressOut)
def progress(
    space: Space | None = None,
    days: int = Query(14, ge=1, le=365),
    time_zone: str = Query("UTC", max_length=100),
    user=Depends(authenticate),
    db: Session = Depends(get_db),
):
    """Deep think's baseline figures for the last `days` days, for each space (or one): how long completed
    tasks took from creation (median, and the share done within 1 and 3 days), by project; how many open tasks
    were pushed to a later day 3 or more times; the 10 most-pushed open tasks; and completions per day in
    `time_zone`, over whole days in `time_zone`. Recurring tasks are left out of the completion figures. `recording_since` is when the event log
    started; push counts only cover changes since then."""
    try:
        zone = ZoneInfo(zone_name(time_zone))
    except ValueError as error:
        raise HTTPException(422, str(error)) from None
    until_day = now().replace(tzinfo=ZoneInfo("UTC")).astimezone(zone).date()
    since_day = until_day - timedelta(days=days - 1)
    # Whole local days, so the totals and the per-day list cover the same period.
    start = datetime.combine(since_day, datetime.min.time(), tzinfo=zone)
    cutoff = start.astimezone(ZoneInfo("UTC")).replace(tzinfo=None)
    spaces = [space] if space else ["work", "personal"]
    names = dict(db.execute(select(Project.id, Project.name).where(Project.user_id == user.id)).all())
    recorded = db.scalar(select(TaskEvent.at).where(TaskEvent.user_id == user.id).order_by(TaskEvent.at).limit(1))
    tasks = db.scalars(
        select(Task).where(
            Task.user_id == user.id,
            Task.space.in_(spaces),
            (Task.completed.is_(False)) | (Task.completed_at >= cutoff),
        )
    ).all()
    pushed = defaultdict(int)
    for event_space, data in db.execute(
        select(TaskEvent.space, TaskEvent.data).where(
            TaskEvent.user_id == user.id, TaskEvent.kind == "rescheduled", TaskEvent.at >= cutoff
        )
    ):
        pushed[event_space] += bool((data or {}).get("later"))
    figures = []
    for name in spaces:
        mine = [t for t in tasks if t.space == name]
        completed = [t for t in mine if t.completed and t.completed_at and not t.recurrence]
        open_tasks = [t for t in mine if not t.completed]
        figures.append(space_figures(name, completed, open_tasks, pushed[name], names, zone, since_day, until_day))
    return {"recording_since": recorded, "days": days, "time_zone": zone.key, "spaces": figures}
