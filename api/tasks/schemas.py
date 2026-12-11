from datetime import date, datetime, timezone
from typing import Literal
from uuid import UUID, uuid4

from pydantic import BaseModel, ConfigDict, Field, computed_field, field_validator, model_validator

from .refs import APP, format_ref, parse_ref, safe_web_url
from .scheduling import due_instant, zone_name

# Far from the limits of datetime, so time zone and reminder arithmetic cannot overflow.
MIN_DUE_YEAR, MAX_DUE_YEAR = 1900, 2999
# Work and personal tasks are kept apart. A task in a project is in the project's space.
Space = Literal["personal", "work"]
# Lists (packing, meeting prep, gifts) are projects shown in their own section.
Kind = Literal["project", "list"]
# A deep think goal is a project with a state. Plain projects have none.
GoalState = Literal["active", "someday", "dropped"]
# The icons a project or list can show in place of its # or progress pie. The apps draw each name with their own
# icon set (Lucide on web, SF Symbols on Apple), so a new name needs all three.
# fmt: off
Icon = Literal[
    "home", "briefcase", "building", "cart", "bag", "gift", "package", "plane", "suitcase", "car", "bike", "map",
    "globe", "tent", "book", "graduation", "lightbulb", "brain", "heart", "health", "dumbbell", "utensils", "coffee",
    "dollar", "card", "chart", "code", "laptop", "phone", "mail", "calendar", "users", "user", "paw", "leaf", "tree",
    "sun", "moon", "wrench", "hammer", "paint", "music", "camera", "film", "game", "star", "flag", "target",
    "trophy", "bell", "file", "folder", "archive", "clipboard", "checklist", "sparkles", "bolt", "shield", "key",
]
# fmt: on


class Model(BaseModel):
    model_config = ConfigDict(from_attributes=True, extra="forbid", str_strip_whitespace=True)


def blank_is_none(value):
    """Empty planning text clears the field, the same as null."""
    return value or None


class ProjectIn(Model):
    name: str = Field(min_length=1, max_length=100)
    color: str = Field(default="#2563eb", pattern=r"^#[0-9a-fA-F]{6}$")
    space: Space = "personal"
    kind: Kind = "project"
    # Shown in place of the # (projects) or progress pie (lists). Null keeps that default mark.
    icon: Icon | None = None
    # Deep think goal fields, all optional. Setting outcome or final_task_id on a plain project makes it an
    # active goal. final_task_id and next_task_id must be tasks of this project.
    outcome: str | None = Field(default=None, max_length=2000)
    why: str | None = Field(default=None, max_length=300)
    state: GoalState | None = None
    final_task_id: str | None = None
    next_task_id: str | None = None
    _blank = field_validator("outcome", "why", "final_task_id", "next_task_id")(blank_is_none)


class ProjectCreate(ProjectIn):
    # Clients may choose the id (a UUID), so an item can be referenced before it reaches the server.
    id: UUID | None = None


class ProjectPatch(Model):
    # Omit a field to keep it. Null is invalid, so these defaults only mark the fields as optional.
    name: str = Field(default=None, min_length=1, max_length=100)
    color: str = Field(default=None, pattern=r"^#[0-9a-fA-F]{6}$")
    # Moving a project moves its tasks with it.
    space: Space = None
    # Turns a project into a list or back. Its tasks and headings stay.
    kind: Kind = None
    # Null clears the icon, so the project shows its # or the list its pie again.
    icon: Icon | None = None
    # Goal fields. Null clears one; a null state turns the goal back into a plain project.
    outcome: str | None = Field(default=None, max_length=2000)
    why: str | None = Field(default=None, max_length=300)
    state: GoalState | None = None
    final_task_id: str | None = None
    next_task_id: str | None = None
    _blank = field_validator("outcome", "why", "final_task_id", "next_task_id")(blank_is_none)


class HeadingIn(Model):
    name: str = Field(min_length=1, max_length=100)
    # Headings are shown in ascending position. Omitted on create: after the last heading.
    position: int | None = Field(default=None, ge=0, le=100000)


class HeadingCreate(HeadingIn):
    id: UUID | None = None


class HeadingPatch(Model):
    name: str = Field(default=None, min_length=1, max_length=100)
    position: int = Field(default=None, ge=0, le=100000)


class HeadingOut(Model):
    id: str
    project_id: str
    name: str
    position: int


class ProjectOut(ProjectIn):
    id: str
    space: str = "personal"
    kind: str = "project"
    icon: str | None = None
    outcome: str | None = None
    why: str | None = None
    state: str | None = None
    # In display order. Tasks name their heading with heading_id.
    headings: list[HeadingOut] = []

    @computed_field
    @property
    def ref(self) -> str:
        return format_ref(APP, "project", self.id)


class LinkIn(Model):
    """Give a pc:// reference, a web address, or both. A pasted Notebook or Tasks address becomes a reference."""

    ref: str | None = Field(default=None, max_length=500)
    url: str | None = Field(default=None, max_length=2000)
    title: str = Field(default="", max_length=200)

    @model_validator(mode="after")
    def target(self):
        if self.ref is not None and not parse_ref(self.ref):
            raise ValueError("ref must look like pc://app/type/id")
        if self.url is not None and not safe_web_url(self.url):
            raise ValueError("url must use HTTPS, except for localhost")
        if not self.ref and not self.url:
            raise ValueError("Give a ref or a url")
        return self


class LinkOut(Model):
    id: str
    ref: str | None
    title: str
    url: str | None
    created_at: datetime


class OpenOut(Model):
    """The web address that opens a reference, for apps that cannot open pc:// themselves."""

    ref: str
    url: str


class ReferenceOut(Model):
    """A task or project that links to a given reference, in the shared resolve shape."""

    ref: str
    type: str
    id: str
    title: str
    completed: bool | None = None
    updated: datetime | None = None
    url: str


class ChecklistItem(Model):
    id: str = Field(default_factory=lambda: str(uuid4()), pattern=r"^[a-zA-Z0-9_-]{1,64}$")
    title: str = Field(min_length=1, max_length=500)
    completed: bool = False


class TaskIn(Model):
    title: str = Field(min_length=1, max_length=500)
    description: str = Field(default="", max_length=10000)
    project_id: str | None = None
    # A heading of the project. Giving only a heading puts the task in the heading's project.
    heading_id: str | None = None
    # Taken from the project when there is one.
    space: Space = "personal"
    due_date: date | None = None
    due_time: str | None = Field(default=None, pattern=r"^([01]\d|2[0-3]):[0-5]\d$")
    time_zone: str = Field(default="UTC", max_length=100)
    reminder_minutes: int | None = Field(default=None, ge=0, le=10080)
    _zone = field_validator("time_zone")(zone_name)
    priority: int = Field(default=4, ge=1, le=4)
    labels: list[str] = Field(default_factory=list, max_length=20)
    checklist: list[ChecklistItem] = Field(default_factory=list, max_length=100)
    recurrence: Literal["daily", "weekly", "monthly"] | None = None
    alert_style: Literal["notification", "alarm"] = "notification"
    # Deep think: an if-then cue ("After lunch, I send the NDA"), an effort guess in minutes, and the plan
    # draft that created the task.
    cue: str | None = Field(default=None, max_length=300)
    effort_minutes: int | None = Field(default=None, ge=1, le=1440)
    origin: str | None = Field(default=None, max_length=36)
    _blank = field_validator("cue", "origin")(blank_is_none)

    @field_validator("due_date")
    @classmethod
    def plausible_due_date(cls, value):
        if value and not MIN_DUE_YEAR <= value.year <= MAX_DUE_YEAR:
            raise ValueError(f"Use a due date between the years {MIN_DUE_YEAR} and {MAX_DUE_YEAR}")
        return value

    @field_validator("checklist")
    @classmethod
    def unique_checklist_ids(cls, items):
        if len({item.id for item in items}) != len(items):
            raise ValueError("Checklist item IDs must be unique within a task")
        return items

    @field_validator("labels")
    @classmethod
    def clean_labels(cls, values):
        values = list(dict.fromkeys(v.strip().lower() for v in values))
        if any(not v or len(v) > 40 for v in values):
            raise ValueError("Labels must contain 1 to 40 characters")
        return values

    @model_validator(mode="after")
    def recurrence_date(self):
        if self.recurrence and not self.due_date:
            raise ValueError("Recurring tasks need a due date")
        if self.due_time and not self.due_date:
            raise ValueError("A due time needs a due date")
        if self.reminder_minutes is not None and not self.due_time:
            raise ValueError("A reminder needs a due date and time")
        due_instant(self.due_date, self.due_time, self.time_zone)
        return self


class TaskCreate(TaskIn):
    id: UUID | None = None
    # Undoing the delete of a completed task restores it as it was.
    completed: bool = False
    completed_at: datetime | None = None

    @field_validator("completed_at")
    @classmethod
    def stored_as_utc(cls, value):
        if value is None or value.tzinfo is None:
            return value
        try:
            return value.astimezone(timezone.utc).replace(tzinfo=None)
        except OverflowError:
            raise ValueError("Invalid completion time") from None


class TaskPatch(Model):
    version: int = Field(ge=1)
    title: str | None = Field(default=None, min_length=1, max_length=500)
    description: str | None = Field(default=None, max_length=10000)
    project_id: str | None = None
    # Null takes the task out of its heading. Moving a task to another project without one clears it.
    heading_id: str | None = None
    # Moving a task to the other space without a new project_id takes it out of its project.
    space: Space | None = None
    due_date: date | None = None
    due_time: str | None = Field(default=None, pattern=r"^([01]\d|2[0-3]):[0-5]\d$")
    time_zone: str | None = Field(default=None, max_length=100)
    reminder_minutes: int | None = Field(default=None, ge=0, le=10080)
    priority: int | None = Field(default=None, ge=1, le=4)
    labels: list[str] | None = Field(default=None, max_length=20)
    recurrence: Literal["daily", "weekly", "monthly"] | None = None
    completed: bool | None = None
    checklist: list[ChecklistItem] | None = Field(default=None, max_length=100)
    alert_style: Literal["notification", "alarm"] | None = None
    cue: str | None = Field(default=None, max_length=300)
    effort_minutes: int | None = Field(default=None, ge=1, le=1440)
    origin: str | None = Field(default=None, max_length=36)
    _blank = field_validator("cue", "origin")(blank_is_none)
    # With completed=false right after completing (the app's Undo): also remove the recurring successor
    # that completion created, if it hasn't been touched since.
    undo: bool | None = None


MAX_BULK = 100


class TaskVersionIn(Model):
    """One task to change, with the version from the last read of it."""

    task_id: str = Field(min_length=1, max_length=64)
    version: int = Field(ge=1)


class BulkChanges(Model):
    """What selecting several tasks in the apps can change. Omit a field to keep it."""

    completed: bool | None = None
    due_date: date | None = None
    due_time: str | None = Field(default=None, pattern=r"^([01]\d|2[0-3]):[0-5]\d$")
    priority: int = Field(default=None, ge=1, le=4)
    # Null moves the tasks to Inbox.
    project_id: str | None = None
    # Moves the tasks under a heading, and into its project. Null takes them out of their headings.
    heading_id: str | None = None
    # A new space without a project_id takes the tasks out of their projects.
    space: Space = None
    labels: list[str] = Field(default=None, max_length=20)


def unique_tasks(tasks):
    if len({item.task_id for item in tasks}) != len(tasks):
        raise ValueError("Give each task once")
    return tasks


class TaskBulkUpdate(Model):
    tasks: list[TaskVersionIn] = Field(min_length=1, max_length=MAX_BULK)
    changes: BulkChanges
    _unique = field_validator("tasks")(unique_tasks)

    @model_validator(mode="after")
    def something_to_change(self):
        if not self.changes.model_fields_set:
            raise ValueError("Give at least one change")
        return self


class TaskBulkDelete(Model):
    tasks: list[TaskVersionIn] = Field(min_length=1, max_length=MAX_BULK)
    _unique = field_validator("tasks")(unique_tasks)


class TaskBulkCreate(Model):
    """Up to 100 new tasks, for example one per checkbox in a note. Give each an id to make a retry safe."""

    tasks: list[TaskCreate] = Field(min_length=1, max_length=MAX_BULK)

    @field_validator("tasks")
    @classmethod
    def unique_ids(cls, tasks):
        chosen = [item.id for item in tasks if item.id]
        if len(set(chosen)) != len(chosen):
            raise ValueError("Give each id once")
        return tasks


class Reopen(Model):
    version: int = Field(ge=1)
    # Right after completing (the app's Undo): also remove the recurring successor that completion created,
    # if it hasn't been touched since.
    undo: bool = False


class BulkResult(Model):
    task_id: str
    ok: bool
    # The task's new version after a change; absent after a delete or a failure.
    version: int | None = None
    # On failure, the status the single-task request would have returned (404, 409 or 422) and its message.
    status: int | None = None
    error: str | None = None


class BulkOut(Model):
    changed: int
    failed: int
    results: list[BulkResult]


class LabelOut(Model):
    name: str
    open_tasks: int
    total_tasks: int


class ChecklistItemOut(Model):
    id: str
    title: str
    completed: bool


class TaskOut(Model):
    """Describes what is stored. Input rules and time zone data can change, and that must not make tasks unreadable."""

    id: str
    title: str
    description: str
    project_id: str | None
    heading_id: str | None = None
    space: str = "personal"
    due_date: date | None
    due_time: str | None
    time_zone: str
    reminder_minutes: int | None
    priority: int
    labels: list[str]
    checklist: list[ChecklistItemOut]
    recurrence: str | None
    # Set on a completed recurring task once its next occurrence exists. Lists hide such items.
    successor_id: str | None = None
    alert_style: str = "notification"
    snoozed_until: datetime | None = None
    # How many times the due date moved to a later day. 3 or more marks the task as stuck.
    push_count: int = 0
    cue: str | None = None
    effort_minutes: int | None = None
    origin: str | None = None
    completed: bool
    completed_at: datetime | None
    created_at: datetime
    updated_at: datetime
    version: int

    @computed_field
    @property
    def ref(self) -> str:
        return format_ref(APP, "task", self.id)


class TaskDetailOut(TaskOut):
    links: list[LinkOut] = []


class SnoozeIn(Model):
    """Remind again after a number of minutes, at a given time, or at a typed time such as "in 2 hours",
    "tonight" or "Friday 3pm" (read in time_zone, else the task's zone). At most 7 days ahead."""

    minutes: int | None = Field(default=None, ge=1, le=10080)
    until: datetime | None = None
    text: str | None = Field(default=None, min_length=1, max_length=100)
    time_zone: str | None = Field(default=None, max_length=100)

    @field_validator("time_zone")
    @classmethod
    def known_zone(cls, value):
        return value if value is None else zone_name(value)

    @model_validator(mode="after")
    def one_choice(self):
        if [self.minutes, self.until, self.text].count(None) != 2:
            raise ValueError("Give one of minutes, until or text")
        if self.until and self.until.tzinfo is None:
            raise ValueError("Include a time zone offset in until")
        return self


class RescheduleIn(Model):
    """Move a task to a typed date, such as "tomorrow", "next week" or "Friday 3pm", read in time_zone
    (else the task's zone). A date alone keeps the task's time."""

    text: str = Field(min_length=1, max_length=100)
    time_zone: str | None = Field(default=None, max_length=100)

    @field_validator("time_zone")
    @classmethod
    def known_zone(cls, value):
        return value if value is None else zone_name(value)


FollowUpKind = Literal["start", "stuck", "almost", "checkin"]


class NotificationSettingsIn(Model):
    summary_time: str | None = Field(default=None, pattern=r"^([01]\d|2[0-3]):[0-5]\d$")
    summary_zone: str = Field(default="UTC", max_length=100)
    _zone = field_validator("summary_zone")(zone_name)
    overdue_minutes: Literal[30, 60, 120, 240] | None = None
    time_sensitive_priority: int = Field(default=1, ge=0, le=2)
    # Left out, these keep their saved values, so a client that does not know them cannot reset them.
    checkin_time: str | None = Field(
        default=None,
        pattern=r"^([01]\d|2[0-3]):[0-5]\d$",
        description="Ignored. The daily check-in is sent at summary_time.",
        deprecated=True,
    )
    followups: dict[FollowUpKind, "FollowUpKindIn"] = Field(
        default_factory=dict, description="Turn follow-up kinds on or off, or resume a paused kind."
    )


class NotificationSettingsOut(Model):
    summary_time: str | None
    summary_zone: str
    overdue_minutes: int | None
    time_sensitive_priority: int
    checkin_time: str | None = Field(
        default=None, description="Always null. The daily check-in is sent at summary_time.", deprecated=True
    )
    followups: dict[str, "FollowUpKindOut"] = Field(
        default_factory=dict, description="start, stuck and almost. The check-in follows summary_time."
    )
    followups_active: bool = Field(default=True, description="Always true: follow-ups are always on.", deprecated=True)


class FollowUpKindIn(Model):
    on: bool = True
    paused: Literal[False] | None = Field(default=None, description="false resumes a kind paused after 3 unanswered.")


class FollowUpKindOut(Model):
    on: bool
    paused: bool
    paused_at: datetime | None = None


class FollowUpOut(Model):
    id: str
    kind: FollowUpKind
    task_id: str | None
    space: str
    scheduled_for: datetime
    sent_at: datetime | None
    answered_at: datetime | None
    answer: str | None


class FollowUpAnswerIn(Model):
    answer: Literal["done", "started", "not_today", "opened"] = Field(
        description="done completes the task, not_today moves it to tomorrow, started and opened only record."
    )


class FollowUpAnswerOut(Model):
    followup: FollowUpOut
    task: "TaskOut | None" = None


class TaskRevision(Model):
    revision: str


class Version(Model):
    version: int = Field(ge=1)


class TokenIn(Model):
    name: str = Field(min_length=1, max_length=100)


class TokenOut(Model):
    id: str
    name: str
    created_at: datetime
    expires_at: datetime


class SessionOut(Model):
    id: str
    kind: str
    created_at: datetime
    expires_at: datetime
    current: bool


class Profile(Model):
    id: str
    name: str
    email: str


class CreateResult(Model):
    # Position in the request, so a failure can be matched to its input even without a chosen id.
    index: int
    ok: bool
    # The task was already there: a retry with the same chosen id.
    existing: bool = False
    task: TaskOut | None = None
    # On failure, the status the single-task request would have returned (404 or 409) and its message.
    status: int | None = None
    error: str | None = None


class BulkCreateOut(Model):
    created: int
    existing: int
    failed: int
    results: list[CreateResult]
