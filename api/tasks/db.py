import uuid
from datetime import datetime, timezone

from sqlalchemy import (
    JSON,
    Boolean,
    Date,
    DateTime,
    ForeignKey,
    Integer,
    String,
    Text,
    UniqueConstraint,
    create_engine,
    event,
)
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, relationship, sessionmaker

from .config import settings


def now():
    return datetime.now(timezone.utc).replace(tzinfo=None)


def uid():
    return str(uuid.uuid4())


def delivery_key(kind, task_id, instant):
    """Identifies one notification for one device, so repeated checks cannot send it twice."""
    return f"{kind}:{task_id}:{instant.isoformat(timespec='seconds')}"


def default_delivery_key(context):
    values = context.get_current_parameters()
    return delivery_key(values.get("kind") or "reminder", values["task_id"], values["scheduled_for"])


url = settings.database_url
if url.startswith("postgres://"):
    url = url.replace("postgres://", "postgresql+psycopg://", 1)
elif url.startswith("postgresql://"):
    url = url.replace("postgresql://", "postgresql+psycopg://", 1)
engine = create_engine(
    url, pool_pre_ping=True, connect_args={"check_same_thread": False} if url.startswith("sqlite") else {}
)
if url.startswith("sqlite"):

    @event.listens_for(engine, "connect")
    def sqlite_foreign_keys(connection, _):
        connection.execute("PRAGMA foreign_keys=ON")
        connection.execute("PRAGMA busy_timeout=5000")
        if settings.replicated:
            # Litestream reads changes from the write-ahead log.
            connection.execute("PRAGMA journal_mode=WAL")


SessionLocal = sessionmaker(engine, expire_on_commit=False)


class Base(DeclarativeBase):
    pass


class User(Base):
    __tablename__ = "users"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    apple_sub: Mapped[str] = mapped_column(String(255), unique=True)
    # The shell's stable user id (the JWT `sub`) when the app runs inside Personal Command. Users created
    # by the shell get a placeholder apple_sub ("shell:<sub>"), which can never match an Apple id.
    shell_sub: Mapped[str | None] = mapped_column(String(255), unique=True, index=True)
    email: Mapped[str] = mapped_column(String(320), default="")
    name: Mapped[str] = mapped_column(String(200), default="My workspace")
    apple_refresh: Mapped[str | None] = mapped_column(Text)
    apple_client_id: Mapped[str | None] = mapped_column(String(255))
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)


class Credential(Base):
    __tablename__ = "credentials"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    digest: Mapped[str] = mapped_column(String(64), unique=True)
    name: Mapped[str] = mapped_column(String(100))
    kind: Mapped[str] = mapped_column(String(20))
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)
    expires_at: Mapped[datetime] = mapped_column(DateTime)


class Challenge(Base):
    __tablename__ = "challenges"
    id: Mapped[str] = mapped_column(String(100), primary_key=True)
    nonce: Mapped[str] = mapped_column(String(100))
    binding: Mapped[str] = mapped_column(String(64), default="")
    client_id: Mapped[str] = mapped_column(String(255))
    kind: Mapped[str] = mapped_column(String(20))
    expires_at: Mapped[datetime] = mapped_column(DateTime)


class Project(Base):
    __tablename__ = "projects"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    name: Mapped[str] = mapped_column(String(100))
    color: Mapped[str] = mapped_column(String(7), default="#2563eb")
    # "personal" or "work". The apps show one space at a time, and a project's tasks are in its space.
    space: Mapped[str] = mapped_column(String(10), default="personal", server_default="personal", index=True)
    # "project" or "list". Lists (packing, meeting prep, gifts) are shown in their own section, keep checked
    # items in view and show progress.
    kind: Mapped[str] = mapped_column(String(10), default="project", server_default="project", index=True)
    # A name from schemas.Icon, shown in place of the # or the list's pie. Null shows that default mark.
    icon: Mapped[str | None] = mapped_column(String(20))
    # Deep think goals. A project is a goal when state is set: active, someday or dropped. Plain projects leave
    # all five empty and behave as before.
    outcome: Mapped[str | None] = mapped_column(Text)  # The definition of done.
    why: Mapped[str | None] = mapped_column(String(300))
    state: Mapped[str | None] = mapped_column(String(10))
    # Tasks of this project, without foreign keys because tasks already reference projects. The API clears
    # them when the task is deleted or leaves the project.
    final_task_id: Mapped[str | None] = mapped_column(String(36))  # Finishing it is the done.
    next_task_id: Mapped[str | None] = mapped_column(String(36))  # The one startable step Today shows.
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)
    headings: Mapped[list["Heading"]] = relationship(
        order_by="Heading.position, Heading.created_at", lazy="selectin", cascade="all, delete-orphan"
    )


class Heading(Base):
    """A named group of tasks inside a project or list."""

    __tablename__ = "headings"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    project_id: Mapped[str] = mapped_column(ForeignKey("projects.id", ondelete="CASCADE"), index=True)
    name: Mapped[str] = mapped_column(String(100))
    position: Mapped[int] = mapped_column(Integer, default=0)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)


class Task(Base):
    __tablename__ = "tasks"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    project_id: Mapped[str | None] = mapped_column(ForeignKey("projects.id", ondelete="SET NULL"), index=True)
    # Always a heading of the task's project.
    heading_id: Mapped[str | None] = mapped_column(ForeignKey("headings.id", ondelete="SET NULL"), index=True)
    # "personal" or "work". Always the project's space when the task is in a project.
    space: Mapped[str] = mapped_column(String(10), default="personal", server_default="personal", index=True)
    title: Mapped[str] = mapped_column(String(500))
    description: Mapped[str] = mapped_column(Text, default="")
    due_date: Mapped[datetime | None] = mapped_column(Date, index=True)
    due_time: Mapped[str | None] = mapped_column(String(5))
    time_zone: Mapped[str] = mapped_column(String(100), default="UTC", server_default="UTC")
    reminder_minutes: Mapped[int | None] = mapped_column(Integer)
    priority: Mapped[int] = mapped_column(Integer, default=4)
    labels: Mapped[list] = mapped_column(JSON, default=list)
    checklist: Mapped[list] = mapped_column(JSON, default=list, server_default="[]")
    recurrence: Mapped[str | None] = mapped_column(String(20))
    recurrence_day: Mapped[int | None] = mapped_column(Integer)
    recurrence_time: Mapped[str | None] = mapped_column(String(5))
    successor_id: Mapped[str | None] = mapped_column(String(36))
    completed: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    completed_at: Mapped[datetime | None] = mapped_column(DateTime)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)
    updated_at: Mapped[datetime] = mapped_column(DateTime, default=now)
    version: Mapped[int] = mapped_column(Integer, default=1)
    # A one-off repeat of the reminder, chosen with Snooze. Cleared when the schedule changes or the task closes.
    snoozed_until: Mapped[datetime | None] = mapped_column(DateTime)
    # "notification" or "alarm". Alarm-style reminders ring as AlarmKit alarms on iPhone.
    alert_style: Mapped[str] = mapped_column(String(12), default="notification", server_default="notification")
    # How many times the due date moved to a later day. Written with the change, from the same rule as the
    # task_events "rescheduled" rows, so lists can show it without reading the history.
    push_count: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    # Deep think: an if-then cue ("After lunch, I send the NDA"), an effort guess, and the plan draft that
    # created the task.
    cue: Mapped[str | None] = mapped_column(String(300))
    effort_minutes: Mapped[int | None] = mapped_column(Integer)
    origin: Mapped[str | None] = mapped_column(String(36))


class Link(Base):
    """A task or project points at something else: an item in another app (by pc:// reference) or a web page."""

    __tablename__ = "links"
    __table_args__ = (UniqueConstraint("owner_type", "owner_id", "ref", name="uq_link_owner_ref"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    # "task" or "project". Polymorphic, so the delete routes remove an owner's links.
    owner_type: Mapped[str] = mapped_column(String(10))
    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    # Canonical reference such as pc://notes/note/<id>, or null for a plain web link.
    ref: Mapped[str | None] = mapped_column(String(500), index=True)
    title: Mapped[str] = mapped_column(String(200))
    url: Mapped[str | None] = mapped_column(String(2000))
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)


class AgentRun(Base):
    """One request to the in-app agent to work on a task, with what it did."""

    __tablename__ = "agent_runs"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    # Kept when the task is deleted, so the record of what happened survives.
    task_id: Mapped[str] = mapped_column(String(36), index=True)
    instruction: Mapped[str] = mapped_column(Text, default="")
    # queued, running, done or failed.
    status: Mapped[str] = mapped_column(String(10), default="queued")
    summary: Mapped[str] = mapped_column(Text, default="")
    actions: Mapped[list] = mapped_column(JSON, default=list)
    error: Mapped[str | None] = mapped_column(String(500))
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)
    finished_at: Mapped[datetime | None] = mapped_column(DateTime)
    # "flesh_out" works on the task directly; other modes (the Stuck action) return a proposal to accept.
    mode: Mapped[str] = mapped_column(String(12), default="flesh_out", server_default="flesh_out")
    proposal: Mapped[dict | None] = mapped_column(JSON)
    # pending, accepted or rejected.
    proposal_status: Mapped[str | None] = mapped_column(String(10))


class TaskEvent(Base):
    """One change to a task: the history behind progress figures and push counts. Kept when the task is deleted."""

    __tablename__ = "task_events"
    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    task_id: Mapped[str] = mapped_column(String(36), index=True)
    # The task's project and space when the event happened.
    project_id: Mapped[str | None] = mapped_column(String(36))
    space: Mapped[str] = mapped_column(String(10), default="personal")
    # created, completed, reopened, rescheduled, snoozed, edited or deleted.
    kind: Mapped[str] = mapped_column(String(20))
    # web, apple, siri, voice, mcp, agent or api.
    source: Mapped[str] = mapped_column(String(10), default="api")
    at: Mapped[datetime] = mapped_column(DateTime, default=now, index=True)
    data: Mapped[dict] = mapped_column(JSON, default=dict)


class PlanningSettings(Base):
    """No longer read: deep think is always on and GET /planning/settings answers phase 3. Kept so the table and
    its rows survive without a migration."""

    __tablename__ = "planning_settings"
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    phase: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    updated_at: Mapped[datetime] = mapped_column(DateTime, default=now)


class PlanDraft(Base):
    """A plan proposed in a deep think or unstick conversation. It never touches the task list until applied,
    and then writes only the items the owner accepted or edited."""

    __tablename__ = "plan_drafts"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    # Null until applied when the draft starts a new goal; name is then the new project's name.
    project_id: Mapped[str | None] = mapped_column(ForeignKey("projects.id", ondelete="SET NULL"), index=True)
    name: Mapped[str | None] = mapped_column(String(100))
    # deep_think or unstick.
    kind: Mapped[str] = mapped_column(String(20), default="deep_think", server_default="deep_think")
    space: Mapped[str] = mapped_column(String(10), default="personal", server_default="personal")
    outcome: Mapped[str | None] = mapped_column(Text)
    why: Mapped[str | None] = mapped_column(String(300))
    confidence: Mapped[int | None] = mapped_column(Integer)  # 0 to 10.
    obstacle: Mapped[str | None] = mapped_column(Text)
    assumptions: Mapped[list] = mapped_column(JSON, default=list)
    # Each: id, title, description, kind (step, milestone or final), milestone, due_date, due_time, cue,
    # effort_minutes, checklist, status (proposed, accepted, edited or rejected), and task_id once written.
    items: Mapped[list] = mapped_column(JSON, default=list)
    # open, applied or discarded.
    status: Mapped[str] = mapped_column(String(10), default="open", server_default="open")
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)
    applied_at: Mapped[datetime | None] = mapped_column(DateTime)
    # The task a deep think conversation started from. A plan's item "task" is that task, moved into the new goal
    # instead of written again; an unstick split writes its first step onto it.
    task_id: Mapped[str | None] = mapped_column(String(36))


class Conversation(Base):
    """A deep think conversation in the apps: plan a goal, unstick a task, or the daily check-in."""

    __tablename__ = "conversations"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    # plan, unstick or checkin.
    kind: Mapped[str] = mapped_column(String(10))
    # thinking, your_turn, closed or failed.
    status: Mapped[str] = mapped_column(String(10), default="your_turn")
    error: Mapped[str | None] = mapped_column(String(500))
    title: Mapped[str] = mapped_column(String(500))
    # Null for the check-in, which covers both spaces.
    space: Mapped[str | None] = mapped_column(String(10))
    # The target, without foreign keys so the record survives a deleted task or project.
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    task_id: Mapped[str | None] = mapped_column(String(36), index=True)
    # Plan conversations: done, why, obstacle, steps, first_step or review.
    stage: Mapped[str | None] = mapped_column(String(12))
    draft_id: Mapped[str | None] = mapped_column(String(36), index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)
    updated_at: Mapped[datetime] = mapped_column(DateTime, default=now)


class ConversationMessage(Base):
    __tablename__ = "conversation_messages"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    conversation_id: Mapped[str] = mapped_column(ForeignKey("conversations.id", ondelete="CASCADE"), index=True)
    position: Mapped[int] = mapped_column(Integer)
    # assistant or you.
    role: Mapped[str] = mapped_column(String(10))
    text: Mapped[str] = mapped_column(Text)
    # Quick replies; shown under the latest assistant message only.
    choices: Mapped[list] = mapped_column(JSON, default=list, server_default="[]")
    # A 0 to 10 confidence question.
    scale: Mapped[bool] = mapped_column(Boolean, default=False, server_default="0")
    copy_text: Mapped[str | None] = mapped_column(Text)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)


class ConversationChange(Base):
    """A direct change a conversation made to one task, with the task (and its goal fields) before and after, so
    Undo can put back exactly what changed."""

    __tablename__ = "conversation_changes"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    conversation_id: Mapped[str] = mapped_column(ForeignKey("conversations.id", ondelete="CASCADE"), index=True)
    # The assistant message that reports it; null while its turn is still running.
    message_id: Mapped[str | None] = mapped_column(String(36))
    # The task changed, or for a goal's own state, the project.
    task_id: Mapped[str | None] = mapped_column(String(36))
    project_id: Mapped[str | None] = mapped_column(String(36))
    summary: Mapped[str] = mapped_column(String(500))
    # Null before means the task was created; null after means it was deleted.
    before: Mapped[dict | None] = mapped_column(JSON)
    after: Mapped[dict | None] = mapped_column(JSON)
    undone: Mapped[bool] = mapped_column(Boolean, default=False, server_default="0")
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)


class FollowUp(Base):
    """One deep think follow-up about a task (or the daily check-in), and how it was answered."""

    __tablename__ = "followups"
    __table_args__ = (UniqueConstraint("user_id", "key", name="uq_followup_key"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    # start, stuck, almost or checkin.
    kind: Mapped[str] = mapped_column(String(10))
    task_id: Mapped[str | None] = mapped_column(ForeignKey("tasks.id", ondelete="CASCADE"), index=True)
    space: Mapped[str] = mapped_column(String(10))
    key: Mapped[str] = mapped_column(String(120))
    scheduled_for: Mapped[datetime] = mapped_column(DateTime)
    sent_at: Mapped[datetime | None] = mapped_column(DateTime)
    answered_at: Mapped[datetime | None] = mapped_column(DateTime)
    # done, started, not_today or opened.
    answer: Mapped[str | None] = mapped_column(String(12))
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)


def get_db():
    with SessionLocal() as db:
        yield db


class PushSubscription(Base):
    __tablename__ = "push_subscriptions"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    identity: Mapped[str] = mapped_column(String(64), unique=True)
    kind: Mapped[str] = mapped_column(String(10))
    name: Mapped[str] = mapped_column(String(100))
    details: Mapped[dict] = mapped_column(JSON)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=now)


class NotificationSettings(Base):
    __tablename__ = "notification_settings"
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    summary_time: Mapped[str | None] = mapped_column(String(5))
    summary_zone: Mapped[str] = mapped_column(String(100), default="UTC")
    overdue_minutes: Mapped[int | None] = mapped_column(Integer)
    # Tasks with this priority or more urgent are Time Sensitive. 0 turns it off.
    time_sensitive_priority: Mapped[int] = mapped_column(Integer, default=1)
    # Deep think follow-ups: the daily check-in time (null is off), and each follow-up kind's state, such as
    # {"start": {"on": true, "paused_at": null, "asked": false}}.
    checkin_time: Mapped[str | None] = mapped_column(String(5))
    followups: Mapped[dict] = mapped_column(JSON, default=dict, server_default="{}")
    updated_at: Mapped[datetime] = mapped_column(DateTime, default=now)


class ReminderDelivery(Base):
    """One notification for one device: a task reminder, snooze or overdue follow-up, a summary, or a sync."""

    __tablename__ = "reminder_deliveries"
    __table_args__ = (UniqueConstraint("subscription_id", "key", name="uq_reminder_delivery_key"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    # Null for summaries and syncs. A sync names its task in the key, because the task may have been deleted.
    task_id: Mapped[str | None] = mapped_column(ForeignKey("tasks.id", ondelete="CASCADE"), index=True)
    kind: Mapped[str] = mapped_column(String(10), default="reminder", server_default="reminder")
    key: Mapped[str] = mapped_column(String(120), default=default_delivery_key)
    subscription_id: Mapped[str] = mapped_column(ForeignKey("push_subscriptions.id", ondelete="CASCADE"), index=True)
    scheduled_for: Mapped[datetime] = mapped_column(DateTime)
    status: Mapped[str] = mapped_column(String(20), default="pending")
    attempts: Mapped[int] = mapped_column(Integer, default=0)
    next_attempt: Mapped[datetime] = mapped_column(DateTime, default=now)
    lease_until: Mapped[datetime | None] = mapped_column(DateTime)
    error: Mapped[str | None] = mapped_column(String(100))
