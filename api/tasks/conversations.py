"""Deep think conversations in the apps: plan a goal, unstick a task, and the daily check-in.

The assistant runs on the server with the agent machinery in agent.py: Claude, as an MCP client of this app's own
/mcp endpoint with a credential that lasts for one turn, offered only the tools a conversation needs. Every turn
ends with a structured reply (text, quick replies, a 0 to 10 scale, a drafted message to copy, the stage), which
the model gives by calling the reply tool.

A plan is kept as a plan draft tied to the conversation and updated as the talk goes; only the user's "Add N
tasks" (POST /plans/{id}/apply) writes it. Other changes apply at once, and each is recorded with the task before
and after, so Undo puts back exactly what changed.
"""

import asyncio
import logging
import re
from datetime import date, datetime, timedelta, timezone
from typing import Literal
from uuid import UUID
from zoneinfo import ZoneInfo

from anthropic.lib.tools import ToolError
from anthropic.lib.tools.mcp import beta_async_tool
from fastapi import APIRouter, Depends, HTTPException, Query, Response
from pydantic import BaseModel, Field, ValidationError
from sqlalchemy import delete, func, or_, select, update
from sqlalchemy.orm import Session

from . import agent, coaching, events
from .auth import authenticate, issue
from .config import settings
from .contract import project_ref, task_ref
from .db import (
    Conversation,
    ConversationChange,
    ConversationMessage,
    Credential,
    NotificationSettings,
    PlanDraft,
    Project,
    SessionLocal,
    Task,
    User,
    get_db,
    now,
)
from .planning import MAX_ITEMS, SOURCE_ITEM, PlanDraftIn, PlanItemIn, fill_draft, save_items
from .progress import event_source
from .schemas import Model, Space, TaskCreate, TaskIn, TaskPatch

log = logging.getLogger(__name__)
router = APIRouter(prefix="/api/v1", tags=["Deep think"])

Kind = Literal["plan", "unstick", "checkin"]
Stage = Literal["done", "why", "obstacle", "steps", "first_step", "review"]
READ_TOOLS = {"get_planning_context", "list_tasks", "get_task", "search", "list_stuck_tasks"}
WRITE_TOOLS = {
    "set_next_step",
    "update_task",
    "update_tasks",
    "snooze_task",
    "complete_task",
    "reopen_task",
    "delete_task",
}
# A one-word confirm, which a delete needs.
CONFIRMS = {"yes", "y", "yep", "yeah", "ok", "okay", "sure", "confirm", "confirmed", "delete", "go"}
UNSTICK_CHOICES = ["It's too big", "Not sure what to say", "It could take forever", "I just don't want to"]
# An open check-in older than this belongs to an earlier day: opening the check-in starts a new one.
CHECKIN_LIFETIME = timedelta(hours=12)
NOT_READY = "Deep think needs the assistant set up on the server."
GOAL_FIELDS = ("next_task_id", "final_task_id", "state")
# The task fields a change compares and Undo restores, besides completion and snoozes.
TASK_FIELDS = tuple(TaskIn.model_fields)


# Schemas


class ConversationIn(Model):
    """plan takes project_id or task_id; unstick takes task_id; checkin takes neither."""

    kind: Kind
    project_id: str | None = None
    task_id: str | None = None


class MessageIn(Model):
    text: str = Field(min_length=1, max_length=4000)


class Scale(BaseModel):
    min: int = 0
    max: int = 10


class ChangeOut(BaseModel):
    id: str
    # Shown as "Changed: <summary>", such as "moved Email the landlord to tomorrow".
    summary: str
    undone: bool


class MessageOut(BaseModel):
    id: str
    role: Literal["assistant", "you"]
    text: str
    created_at: datetime
    # Quick replies. Only on the latest message, when it is the assistant's.
    choices: list[str] = []
    # A confidence question, answered with a 0 to 10 row. Same rule as choices.
    scale: Scale | None = None
    # A drafted message to show as a quoted block with Copy.
    copy_text: str | None = None
    # Direct changes made in this turn.
    changes: list[ChangeOut] = []


class ConversationOut(BaseModel):
    id: str
    kind: Kind
    # thinking: poll about once a second until your_turn, closed or failed.
    status: Literal["thinking", "your_turn", "closed", "failed"]
    error: str | None = None
    title: str
    # Null for the check-in, which covers both spaces.
    space: Space | None
    project_id: str | None
    task_id: str | None
    updated_at: datetime
    stage: Stage | None
    # The plan draft shown in the Plan column (GET /plans/{draft_id}). Refetch it when this or updated_at changes.
    draft_id: str | None
    messages: list[MessageOut]


class ConversationSummary(BaseModel):
    id: str
    kind: Kind
    status: str
    title: str
    project_id: str | None
    task_id: str | None
    space: Space | None
    updated_at: datetime


# Reading and writing


def owned(db, model, resource_id, user_id):
    found = db.scalar(select(model).where(model.id == resource_id, model.user_id == user_id))
    if not found:
        raise HTTPException(404, "Resource not found")
    return found


def load(db, conversation_id, user_id) -> Conversation:
    return owned(db, Conversation, conversation_id, user_id)


def conversation_out(db, conversation) -> dict:
    messages = db.scalars(
        select(ConversationMessage)
        .where(ConversationMessage.conversation_id == conversation.id)
        .order_by(ConversationMessage.position)
    ).all()
    changes = db.scalars(
        select(ConversationChange)
        .where(ConversationChange.conversation_id == conversation.id, ConversationChange.message_id.is_not(None))
        .order_by(ConversationChange.created_at, ConversationChange.id)
    ).all()
    by_message: dict[str, list] = {}
    for change in changes:
        by_message.setdefault(change.message_id, []).append(
            {"id": change.id, "summary": change.summary, "undone": change.undone}
        )
    out = []
    for index, message in enumerate(messages):
        latest = index == len(messages) - 1 and message.role == "assistant" and conversation.status == "your_turn"
        out.append(
            {
                "id": message.id,
                "role": message.role,
                "text": message.text,
                "created_at": message.created_at,
                "choices": list(message.choices or []) if latest else [],
                "scale": {"min": 0, "max": 10} if latest and message.scale else None,
                "copy_text": message.copy_text,
                "changes": by_message.get(message.id, []),
            }
        )
    return {
        "id": conversation.id,
        "kind": conversation.kind,
        "status": conversation.status,
        "error": conversation.error,
        "title": conversation.title,
        "space": conversation.space,
        "project_id": conversation.project_id,
        "task_id": conversation.task_id,
        "updated_at": conversation.updated_at,
        "stage": conversation.stage,
        "draft_id": conversation.draft_id,
        "messages": out,
    }


def add_message(db, conversation, role, text, choices=(), scale=False, copy_text=None) -> ConversationMessage:
    position = db.scalar(
        select(func.coalesce(func.max(ConversationMessage.position), 0)).where(
            ConversationMessage.conversation_id == conversation.id
        )
    )
    message = ConversationMessage(
        conversation_id=conversation.id,
        position=position + 1,
        role=role,
        text=text,
        choices=list(choices),
        scale=scale,
        copy_text=copy_text,
        created_at=now(),
    )
    db.add(message)
    db.flush()
    return message


def touch(db, conversation):
    conversation.updated_at = now()
    db.commit()


def note_applied(db, draft, text, project_id=None):
    """Called when a plan draft is applied: its conversation gets a short closing message, and a conversation
    that made a new goal now belongs to that goal too."""
    conversation = db.scalar(
        select(Conversation)
        .where(Conversation.user_id == draft.user_id, Conversation.draft_id == draft.id)
        .order_by(Conversation.created_at.desc())
    )
    if conversation is None:
        return
    if project_id and not conversation.project_id:
        conversation.project_id = project_id
    add_message(db, conversation, "assistant", text)
    if conversation.kind == "plan":
        conversation.stage = "review"
    touch(db, conversation)


# Time and wording


def user_zone(db, user_id, fallback=None) -> ZoneInfo:
    row = db.get(NotificationSettings, user_id)
    for name in (fallback, row.summary_zone if row else None, "UTC"):
        try:
            if name:
                return ZoneInfo(name)
        except (ValueError, KeyError):
            continue
    return ZoneInfo("UTC")


def clock(value: str) -> str:
    hour, minute = (int(part) for part in value.split(":"))
    suffix = "AM" if hour < 12 else "PM"
    hour = hour % 12 or 12
    return f"{hour}:{minute:02d} {suffix}" if minute else f"{hour} {suffix}"


def day_name(value: date, today: date) -> str:
    delta = (value - today).days
    if delta == 0:
        return "today"
    if delta == 1:
        return "tomorrow"
    if delta == -1:
        return "yesterday"
    if 1 < delta < 7:
        return value.strftime("%A")
    text = value.strftime("%b ") + str(value.day)
    return text if value.year == today.year else f"{text}, {value.year}"


def describe(before: dict | None, after: dict | None, zone: ZoneInfo, names: dict) -> str:
    """One line for a change, such as "moved Email the landlord to tomorrow"."""
    if after is None:
        return f"deleted {before['title']}"
    if before is None:
        return f"added {after['title']}"
    if "title" not in before:
        return describe_goal(before, after, names)
    today = datetime.now(zone).date()
    parts = []

    def who():
        return before["title"] if not parts else "it"

    if before["completed"] != after["completed"]:
        parts.append(("completed " if after["completed"] else "reopened ") + who())
    if before["title"] != after["title"]:
        parts.append(f"renamed {before['title']} to {after['title']}")
    if before["due_date"] != after["due_date"]:
        if after["due_date"] is None:
            parts.append(f"removed the date from {who()}")
        else:
            when = day_name(date.fromisoformat(after["due_date"]), today)
            if after["due_time"]:
                when += " at " + clock(after["due_time"])
            parts.append(f"moved {who()} to {when}")
    elif before["due_time"] != after["due_time"]:
        parts.append(
            f"set {who()} to {clock(after['due_time'])}" if after["due_time"] else f"removed the time from {who()}"
        )
    if before["project_id"] != after["project_id"]:
        parts.append(f"moved {who()} to {names.get(after['project_id'], 'Inbox')}")
    if before["cue"] != after["cue"]:
        parts.append(f"set the cue for {who()}: {after['cue']}" if after["cue"] else f"cleared the cue for {who()}")
    if before["effort_minutes"] != after["effort_minutes"] and after["effort_minutes"]:
        parts.append(f"set {who()} to about {after['effort_minutes']} min")
    if before["priority"] != after["priority"]:
        parts.append(f"set {who()} to priority {after['priority']}")
    added = [label for label in after["labels"] if label not in before["labels"]]
    removed = [label for label in before["labels"] if label not in after["labels"]]
    for label in added:
        parts.append(f"added the label {label} to {who()}")
    for label in removed:
        parts.append(f"removed the label {label} from {who()}")
    if before["snoozed_until"] != after["snoozed_until"] and after["snoozed_until"]:
        until = datetime.fromisoformat(after["snoozed_until"]).replace(tzinfo=timezone.utc).astimezone(zone)
        when = clock(until.strftime("%H:%M"))
        if until.date() != today:
            when = day_name(until.date(), today) + " " + when
        parts.append(f"snoozed {who()} until {when}")
    project = after["project_id"]
    goal_before = before["goals"].get(project, {})
    goal_after = after["goals"].get(project, {})
    if goal_after.get("next_task_id") == after["id"] and goal_before.get("next_task_id") != after["id"]:
        parts.append(f"made {who()} the next step")
    if goal_after.get("final_task_id") == after["id"] and goal_before.get("final_task_id") != after["id"]:
        parts.append(f"made {who()} the final task")
    if before["description"] != after["description"]:
        parts.append(f"edited the description of {who()}")
    if before["checklist"] != after["checklist"]:
        parts.append(f"updated the checklist of {who()}")
    if not parts:
        parts.append(f"updated {before['title']}")
    return ", ".join(parts)


def describe_goal(before, after, names):
    project, values = next(iter(after["goals"].items()))
    name = names.get(project, "the goal")
    state = values.get("state")
    if state == "dropped":
        return f"dropped {name}"
    if state == "someday":
        return f"moved {name} to someday"
    if state == "active":
        return f"made {name} an active goal"
    return f"made {name} a plain project"


# Snapshots and undo


def plain(value):
    if isinstance(value, datetime):
        return value.replace(microsecond=0).isoformat()
    if isinstance(value, date):
        return value.isoformat()
    if isinstance(value, list):
        return [plain(item) for item in value]
    return value


def goal_of(db, user_id, project_id):
    project = db.scalar(select(Project).where(Project.id == project_id, Project.user_id == user_id))
    return {name: getattr(project, name) for name in GOAL_FIELDS} if project else None


def snapshot(db, user_id, task_id) -> dict | None:
    """The task as Undo needs it: every editable field, completion, its snooze, and its goal's fields."""
    task = db.scalar(select(Task).where(Task.id == task_id, Task.user_id == user_id))
    if task is None:
        return None
    values = {name: plain(getattr(task, name)) for name in TASK_FIELDS}
    values.update(
        id=task.id,
        completed=task.completed,
        completed_at=plain(task.completed_at),
        snoozed_until=plain(task.snoozed_until),
        version=task.version,
        goals={},
    )
    if task.project_id and (goal := goal_of(db, user_id, task.project_id)) is not None:
        values["goals"][task.project_id] = goal
    return values


def compared(values: dict | None) -> dict | None:
    if values is None:
        return None
    return {key: value for key, value in values.items() if key not in ("version", "completed_at")}


def changed(before, after) -> bool:
    return compared(before) != compared(after)


def restore_goals(db, user, change, before, after):
    """Put back a goal's next step, final task or state, where nothing else has changed them since."""
    touched = []
    after_goals = (after or {}).get("goals", {})
    for project_id, old in (before or {}).get("goals", {}).items():
        project = db.scalar(select(Project).where(Project.id == project_id, Project.user_id == user.id))
        if project is None:
            continue
        new = after_goals.get(project_id)
        if new is None:
            # The task left this goal, which let go of it.
            new = {name: (None if old[name] == change.task_id else old[name]) for name in GOAL_FIELDS}
        for name in GOAL_FIELDS:
            if old[name] != new[name] and getattr(project, name) == new[name]:
                setattr(project, name, old[name])
                touched.append(project.id)
    db.commit()
    for project_id in dict.fromkeys(touched):
        events.publish(user.id, project_ref(project_id), "updated")


def undo(db, user, change, source):
    """Reverse one change. Refused when the task changed again since, in any field this change touched."""
    from .main import insert_task, mutate

    before, after = change.before, change.after
    if change.task_id is None:
        restore_goals(db, user, change, before, after)
        return
    current = snapshot(db, user.id, change.task_id)
    if after is None:
        if current is not None:
            raise HTTPException(409, "This task exists again.")
        fields = {name: before[name] for name in TASK_FIELDS}
        if fields["project_id"] and not db.scalar(
            select(Project.id).where(Project.id == fields["project_id"], Project.user_id == user.id)
        ):
            fields.update(project_id=None, heading_id=None)
        try:
            data = TaskCreate.model_validate(
                {**fields, "id": UUID(change.task_id), "completed": before["completed"]}
                | ({"completed_at": before["completed_at"]} if before["completed"] else {})
            )
        except ValidationError as error:
            raise HTTPException(409, "This task can no longer be restored.") from error
        insert_task(db, user, data, source)
        restore_goals(db, user, change, before, None)
        return
    if current is None:
        raise HTTPException(409, "This task was deleted.")
    names = [name for name in TASK_FIELDS if before[name] != after[name]]
    if before["completed"] != after["completed"]:
        names.append("completed")
    if before["snoozed_until"] != after["snoozed_until"]:
        names.append("snoozed_until")
    if any(current[name] != after[name] for name in names):
        raise HTTPException(409, "This task changed after that. Edit it directly.")
    snooze = "snoozed_until" in names
    names = [name for name in names if name != "snoozed_until"]
    if names:
        values = {name: before[name] for name in names}
        if values.get("completed") is False:
            values["undo"] = True
        mutate(db, user, change.task_id, TaskPatch(version=current["version"], **values), source)
    if snooze and snapshot(db, user.id, change.task_id)["snoozed_until"] == after["snoozed_until"]:
        restored = datetime.fromisoformat(before["snoozed_until"]) if before["snoozed_until"] else None
        db.execute(
            update(Task)
            .where(Task.id == change.task_id, Task.user_id == user.id)
            .values(snoozed_until=restored, version=Task.version + 1, updated_at=now())
            .execution_options(synchronize_session=False)
        )
        db.commit()
        version = db.scalar(select(Task.version).where(Task.id == change.task_id))
        events.publish(user.id, task_ref(change.task_id), "updated", version)
    restore_goals(db, user, change, before, after)


# A turn


def task_key(value) -> str:
    """A task id as the tools take it: this app's ref (pc://tasks/task/<id>) works wherever an id goes."""
    value = str(value or "").strip()
    prefix = "pc://tasks/task/"
    return (value[len(prefix) :] if value.startswith(prefix) else value).lower()


class ReplyIn(BaseModel):
    text: str = Field(min_length=1, max_length=1500, description="Your message: at most four short sentences.")
    choices: list[str] = Field(
        default_factory=list, max_length=4, description="Up to four quick replies, in the user's voice."
    )
    scale: bool = Field(default=False, description="True only when asking for confidence from 0 to 10.")
    copy_text: str | None = Field(default=None, max_length=5000, description="A drafted message to copy and send.")
    stage: Stage | None = Field(default=None, description="Plan conversations: the stage of your question.")


class PlanIn(BaseModel):
    """The whole plan, replacing the one in the Plan column."""

    outcome: str | None = Field(default=None, max_length=300, description="What will be true when it is done.")
    why: str | None = Field(default=None, max_length=300, description="The user's one-line why.")
    confidence: int | None = Field(default=None, ge=0, le=10)
    obstacle: str | None = Field(default=None, max_length=500, description="What the user said may get in the way.")
    name: str | None = Field(default=None, max_length=100, description="A new goal's name, when it has no project.")
    assumptions: list[str] = Field(default_factory=list, max_length=20, description="What you assumed.")
    items: list[PlanItemIn] = Field(min_length=1, max_length=MAX_ITEMS)


class GoalStateIn(BaseModel):
    state: Literal["active", "someday", "dropped"] = Field(description="someday postpones the goal; dropped ends it.")


class Turn:
    """One assistant turn: the tools it may use, the changes it makes, and its reply."""

    def __init__(self, conversation, messages, zone):
        self.conversation_id = conversation.id
        self.user_id = conversation.user_id
        self.kind = conversation.kind
        self.messages = messages
        self.zone = zone
        self.replies: list[ReplyIn] = []
        self.runner = None

    # Direct changes

    def names(self, db, *snapshots):
        ids = {key for values in snapshots if values for key in [values.get("project_id"), *values.get("goals", {})]}
        ids.discard(None)
        if not ids:
            return {}
        rows = db.execute(select(Project.id, Project.name).where(Project.id.in_(ids), Project.user_id == self.user_id))
        return dict(rows.all())

    def save_change(self, db, task_id, before, after, project_id=None):
        change = ConversationChange(
            conversation_id=self.conversation_id,
            task_id=task_id,
            project_id=project_id,
            summary=describe(before, after, self.zone, self.names(db, before, after))[:500],
            before=before,
            after=after,
            created_at=now(),
        )
        db.add(change)
        db.commit()

    def confirmed_delete(self, title: str) -> bool:
        """A delete needs the user's one-word confirm, answering an assistant message that names the task."""
        if len(self.messages) < 2 or self.messages[-1].role != "you" or self.messages[-2].role != "assistant":
            return False
        word = re.sub(r"[^\w ]", "", self.messages[-1].text).strip().lower()
        return word in CONFIRMS and title.strip().lower() in self.messages[-2].text.lower()

    async def wrap(self, name, arguments, call):
        if name not in WRITE_TOOLS:
            return await call()
        if name == "update_tasks":
            ids = [task_key(item.get("task_id")) for item in arguments.get("tasks") or [] if isinstance(item, dict)]
        else:
            ids = [task_key(arguments.get("task_id"))]
        with SessionLocal() as db:
            before = {task_id: snapshot(db, self.user_id, task_id) for task_id in ids}
        if name == "delete_task":
            found = before.get(ids[0])
            if found is None:
                raise ToolError("No such task. Read it with get_task and use its id.")
            if not self.confirmed_delete(found["title"]):
                raise ToolError(
                    f"Not deleted. Ask the user to confirm deleting '{found['title']}' with one word, then try "
                    "again after they answer."
                )
        try:
            return await call()
        finally:
            with SessionLocal() as db:
                for task_id in ids:
                    after = snapshot(db, self.user_id, task_id)
                    if before[task_id] is not None and changed(before[task_id], after):
                        self.save_change(db, task_id, before[task_id], after)

    # Tools of the conversation itself

    def tools(self, conversation):
        tools = [
            beta_async_tool(
                self.reply,
                name="reply",
                description="Send your message to the user and end your turn. Call exactly once, last.",
                input_schema=ReplyIn.model_json_schema(),
            )
        ]
        if self.kind in ("plan", "unstick"):
            tools.append(
                beta_async_tool(
                    self.propose_plan,
                    name="propose_plan",
                    description=(
                        "Show the plan in the Plan column, replacing the one there. Nothing in the list changes "
                        "until the user presses Add. Send every item each time, keeping item ids stable."
                    ),
                    input_schema=PlanIn.model_json_schema(),
                )
            )
        if self.kind == "plan" and conversation.project_id:
            tools.append(
                beta_async_tool(
                    self.set_goal_state,
                    name="set_goal_state",
                    description="Postpone (someday), drop or reactivate this goal, at the user's request.",
                    input_schema=GoalStateIn.model_json_schema(),
                )
            )
        return tools

    async def reply(self, **arguments):
        try:
            value = ReplyIn.model_validate(arguments)
        except ValidationError as error:
            raise ToolError("Invalid reply: " + "; ".join(e["msg"] for e in error.errors()[:3])) from None
        if self.replies:
            raise ToolError("You already replied this turn.")
        value.choices = [choice.strip()[:80] for choice in value.choices if choice.strip()]
        self.replies.append(value)
        close = getattr(self.runner, "close", None)
        if close is not None:
            # The reply ends the turn: the runner stops instead of asking the model again.
            await close()
        return "Sent."

    async def propose_plan(self, **arguments):
        try:
            value = PlanIn.model_validate(arguments)
        except ValidationError as error:
            raise ToolError("Invalid plan: " + "; ".join(e["msg"] for e in error.errors()[:3])) from None
        with SessionLocal() as db:
            conversation = db.get(Conversation, self.conversation_id)
            user = db.get(User, self.user_id)
            items = list(value.items)
            task = db.get(Task, conversation.task_id) if conversation.task_id else None
            fields = value.model_dump(exclude={"items"})
            if self.kind == "unstick":
                if task is None or task.user_id != user.id:
                    raise ToolError("The task was deleted.")
                if any(item.kind != "step" for item in items):
                    raise ToolError("A split has steps only (kind 'step').")
                fields.update(kind="unstick", project_id=task.project_id, space=task.space)
                fields["name"] = fields["name"] or task.title[:100]
            elif conversation.project_id:
                fields.update(kind="deep_think", project_id=conversation.project_id)
            else:
                if task is None or task.user_id != user.id:
                    raise ToolError("The task was deleted.")
                fields.update(kind="deep_think", project_id=None, space=task.space)
                fields["name"] = fields["name"] or task.title[:100]
                if not any(item.kind == "final" for item in items):
                    if any(item.id == SOURCE_ITEM for item in items):
                        raise ToolError("A new goal needs a final task (kind 'final').")
                    items.insert(0, PlanItemIn(id=SOURCE_ITEM, kind="final", title=task.title))
            # One draft per conversation. Items already added to the list stay as they are; the rest are replaced.
            draft = db.get(PlanDraft, conversation.draft_id) if conversation.draft_id else None
            if draft is not None and (draft.user_id != user.id or draft.status == "discarded"):
                draft = None
            written = [item for item in draft.items if item.get("task_id")] if draft is not None else []
            done = {item["id"] for item in written}
            items = [item for item in items if item.id not in done]
            if not items:
                return "Every item is already in the list. Nothing changed."
            if written and draft.project_id:
                fields["project_id"] = draft.project_id
            try:
                data = PlanDraftIn.model_validate({**fields, "items": [item.model_dump() for item in items]})
            except ValidationError as error:
                raise ToolError("Invalid plan: " + "; ".join(e["msg"] for e in error.errors()[:3])) from None
            if draft is None:
                draft = PlanDraft(user_id=user.id, status="open")
                db.add(draft)
            try:
                fill_draft(db, user, draft, data, task.id if task is not None else None)
            except HTTPException as error:
                db.rollback()
                raise ToolError(str(error.detail)) from None
            if written:
                save_items(draft, written + list(draft.items))
                draft.status = "open"
            db.flush()
            conversation.draft_id = draft.id
            touch(db, conversation)
            shown = [
                f"{item['id']}: {item['kind']} {item['title']}" + (" (already added)" if item.get("task_id") else "")
                for item in draft.items
            ]
            return "The Plan column shows:\n" + "\n".join(shown)

    async def set_goal_state(self, **arguments):
        try:
            value = GoalStateIn.model_validate(arguments)
        except ValidationError:
            raise ToolError("state is active, someday or dropped.") from None
        with SessionLocal() as db:
            conversation = db.get(Conversation, self.conversation_id)
            project = db.scalar(
                select(Project).where(Project.id == conversation.project_id, Project.user_id == self.user_id)
            )
            if project is None:
                raise ToolError("The project was deleted.")
            before = {"goals": {project.id: {name: getattr(project, name) for name in GOAL_FIELDS}}}
            project.state = value.state
            after = {"goals": {project.id: {name: getattr(project, name) for name in GOAL_FIELDS}}}
            db.commit()
            events.publish(self.user_id, project_ref(project.id), "updated")
            if before != after:
                self.save_change(db, None, before, after, project.id)
        return f"{project.name} is now {value.state}."


def context(db, conversation, user_id, zone) -> str:
    """The first message the model sees: what the conversation is about, and today's date."""
    today = datetime.now(zone)
    lines = [f"Today is {today.strftime('%A')}, {today.date().isoformat()}, in {zone.key}."]
    task = db.get(Task, conversation.task_id) if conversation.task_id else None
    project = db.get(Project, conversation.project_id) if conversation.project_id else None
    if conversation.kind == "plan" and project is not None:
        lines.append(
            f"Plan conversation about the project '{project.name}' (project_id {project.id}, {project.space} space)."
            f" Start with get_planning_context(project_id='{project.id}')."
        )
        if task is not None:
            lines.append(f"It started from the task '{task.title}' (task_id {task.id}), now in this goal.")
    elif conversation.kind == "plan":
        title = task.title if task else conversation.title
        lines.append(
            f"Plan conversation that turns the task '{title}' (task_id {conversation.task_id}, "
            f"{conversation.space} space) into a new goal. Start with get_task."
        )
    elif conversation.kind == "unstick":
        title = task.title if task else conversation.title
        pushes = task.push_count if task else 0
        lines.append(
            f"Unstick conversation about the task '{title}' (task_id {conversation.task_id}, {conversation.space} "
            f"space). Its due date has moved later {pushes} times. Read it with get_task."
        )
    else:
        previous = db.scalar(
            select(Conversation.created_at)
            .where(
                Conversation.user_id == user_id,
                Conversation.kind == "checkin",
                Conversation.id != conversation.id,
            )
            .order_by(Conversation.created_at.desc())
        )
        since = previous.replace(tzinfo=timezone.utc).astimezone(zone) if previous else None
        days = max(1, min(90, (today - since).days + 1)) if since else 1
        lines.append(
            "Daily check-in. "
            + (f"The last check-in was {since.strftime('%A %Y-%m-%d %H:%M')}." if since else "First check-in.")
            + f" Use get_planning_context with space='work' and with space='personal', days={days}."
        )
    return "\n".join(lines)


def state_note(db, conversation) -> str:
    """What the app shows now, added to the latest user message."""
    lines = []
    if conversation.stage:
        lines.append(f"Current stage: {conversation.stage}.")
    draft = db.get(PlanDraft, conversation.draft_id) if conversation.draft_id else None
    if draft is not None:
        status = {"open": "not added yet", "applied": "added to the list", "discarded": "set aside"}[draft.status]
        lines.append(f"The Plan column ({status}):")
        lines += [
            f"- {item['id']}: {item['kind']} '{item['title']}'" + (" (added)" if item.get("task_id") else "")
            for item in draft.items
        ]
    return ("\n\n(App: " + "\n".join(lines) + ")") if lines else ""


def history(db, conversation, messages, zone) -> list[dict]:
    """The conversation as the model sees it. Plain text, rebuilt every turn, so a turn never depends on the one
    before having finished cleanly."""
    changes = db.scalars(
        select(ConversationChange)
        .where(ConversationChange.conversation_id == conversation.id)
        .order_by(ConversationChange.created_at)
    ).all()
    by_message: dict[str, list] = {}
    for change in changes:
        by_message.setdefault(change.message_id, []).append(
            change.summary + (" (undone by the user)" if change.undone else "")
        )
    start = context(db, conversation, conversation.user_id, zone)
    if not messages:
        start += "\n\nStart the conversation."
    result = [{"role": "user", "content": start}]
    for message in messages:
        if message.role == "assistant":
            text = message.text
            if message.copy_text:
                text += "\n[Draft to copy]\n" + message.copy_text
            if message.choices:
                text += "\n[Quick replies: " + " | ".join(message.choices) + "]"
            if message.scale:
                text += "\n[0 to 10 scale]"
            for summary in by_message.get(message.id, []):
                text += "\n[Changed: " + summary + "]"
            result.append({"role": "assistant", "content": text})
        else:
            result.append({"role": "user", "content": message.text})
    result[-1]["content"] += state_note(db, conversation)
    return result


def launch(conversation_id: str):
    job = asyncio.get_running_loop().create_task(think(conversation_id))
    agent.background.add(job)
    job.add_done_callback(agent.background.discard)


async def think(conversation_id: str):
    with SessionLocal() as db:
        conversation = db.get(Conversation, conversation_id)
        user = db.get(User, conversation.user_id)
        messages = db.scalars(
            select(ConversationMessage)
            .where(ConversationMessage.conversation_id == conversation.id)
            .order_by(ConversationMessage.position)
        ).all()
        task = db.get(Task, conversation.task_id) if conversation.task_id else None
        zone = user_zone(db, user.id, task.time_zone if task else None)
        turn = Turn(conversation, messages, zone)
        token, credential = issue(db, user, "agent", "Deep think")
        try:
            async with agent.open_sessions(token) as sessions:
                tools = await agent.collect_tools(
                    sessions, lambda *_: None, allowed=READ_TOOLS | WRITE_TOOLS, wrap=turn.wrap
                )
                tools += turn.tools(conversation)
                from_task = conversation.kind == "plan" and not conversation.project_id
                request = history(db, conversation, messages, zone)
                # Nothing stays open on this session while the model works.
                db.commit()
                runner = agent.client().beta.messages.tool_runner(
                    model=settings.agent_model,
                    max_tokens=16000,
                    system=coaching.conversation(conversation.kind, from_task),
                    thinking={"type": "adaptive"},
                    output_config={"effort": "medium"},
                    betas=["server-side-fallback-2026-07-01"],
                    fallbacks="default",
                    max_iterations=settings.agent_max_iterations,
                    tools=tools,
                    messages=request,
                )
                turn.runner = runner
                final = await asyncio.wait_for(runner.until_done(), settings.agent_timeout_seconds)
            text = "\n".join(b.text for b in final.content if getattr(b, "type", "") == "text").strip()
            if turn.replies:
                finish(db, conversation_id, turn.replies[0])
            elif final.stop_reason == "refusal":
                fail(db, conversation_id, "The model declined this request.")
            elif text and final.stop_reason != "tool_use":
                finish(db, conversation_id, ReplyIn(text=text[:1500]))
            elif final.stop_reason == "tool_use":
                fail(db, conversation_id, "Stopped after the maximum number of steps.")
            else:
                fail(db, conversation_id, "The assistant finished without a reply.")
        except Exception as error:
            cause = agent.root_cause(error)
            if not isinstance(cause, TimeoutError):
                log.exception("Deep think turn for %s failed", conversation_id)
            db.rollback()
            fail(db, conversation_id, agent.explain(cause).replace("The agent stopped", "Deep think stopped"))
        finally:
            db.execute(delete(Credential).where(Credential.id == credential.id))
            db.commit()


def claim_changes(db, conversation_id, message_id):
    db.execute(
        update(ConversationChange)
        .where(ConversationChange.conversation_id == conversation_id, ConversationChange.message_id.is_(None))
        .values(message_id=message_id)
        .execution_options(synchronize_session=False)
    )


def finish(db, conversation_id, reply: ReplyIn):
    db.expire_all()
    conversation = db.get(Conversation, conversation_id)
    message = add_message(
        db,
        conversation,
        "assistant",
        reply.text,
        reply.choices[:4] if not reply.scale else [],
        reply.scale,
        reply.copy_text,
    )
    claim_changes(db, conversation_id, message.id)
    if conversation.kind == "plan" and reply.stage:
        conversation.stage = reply.stage
    end_turn(db, conversation, "your_turn", None)


def fail(db, conversation_id, error: str):
    db.expire_all()
    conversation = db.get(Conversation, conversation_id)
    pending = db.scalar(
        select(func.count())
        .select_from(ConversationChange)
        .where(ConversationChange.conversation_id == conversation_id, ConversationChange.message_id.is_(None))
    )
    if pending:
        # Changes already made stay visible, so they can be undone.
        message = add_message(db, conversation, "assistant", error)
        claim_changes(db, conversation_id, message.id)
    end_turn(db, conversation, "failed", error[:500])


def end_turn(db, conversation, status, error):
    """Leave thinking, unless the conversation was closed meanwhile: a close always stands."""
    conversation.updated_at = now()
    db.flush()
    db.execute(
        update(Conversation)
        .where(Conversation.id == conversation.id, Conversation.status == "thinking")
        .values(status=status, error=error, updated_at=now())
        .execution_options(synchronize_session=False)
    )
    db.commit()


def interrupted_turns():
    """A restart ends the turns that were thinking. Changes they already made get a message, so they can be
    undone. Called at startup."""
    with SessionLocal() as db:
        stopped = db.scalars(select(Conversation).where(Conversation.status == "thinking")).all()
        for conversation in stopped:
            fail(db, conversation.id, "Interrupted by a server restart.")


# Routes


def target(db, user, data: ConversationIn):
    """Check the target and return (title, space, project, task)."""
    if data.kind == "checkin":
        if data.project_id or data.task_id:
            raise HTTPException(422, "The check-in takes no project or task")
        return "Daily check-in", None, None, None
    if data.kind == "unstick" and (data.project_id or not data.task_id):
        raise HTTPException(422, "Unstick takes a task_id")
    if data.kind == "plan" and bool(data.project_id) == bool(data.task_id):
        raise HTTPException(422, "A plan takes a project_id or a task_id")
    if data.project_id:
        project = owned(db, Project, data.project_id, user.id)
        if project.kind == "list":
            raise HTTPException(422, "Deep think works on projects, not lists")
        return project.name, project.space, project, None
    task = owned(db, Task, data.task_id, user.id)
    if task.completed:
        raise HTTPException(422, "This task is already done")
    return task.title, task.space, None, task


def open_conversation(db, user, data: ConversationIn):
    query = select(Conversation).where(
        Conversation.user_id == user.id, Conversation.kind == data.kind, Conversation.status != "closed"
    )
    if data.project_id:
        query = query.where(Conversation.project_id == data.project_id)
    elif data.task_id:
        query = query.where(Conversation.task_id == data.task_id)
    return db.scalar(query.order_by(Conversation.updated_at.desc()))


@router.post("/conversations", response_model=ConversationOut, status_code=201)
async def start_conversation(
    data: ConversationIn, response: Response, user=Depends(authenticate), db: Session = Depends(get_db)
):
    """Open a deep think conversation, or resume the open one for the same kind and target (200). plan takes
    project_id or task_id; unstick takes task_id; checkin takes neither. A new plan or check-in starts thinking at
    once; poll it. A new unstick conversation opens with its question and quick replies. 503 when the assistant
    is not set up on the server (GET /agent says available: false)."""
    if not agent.ready():
        raise HTTPException(503, NOT_READY)
    title, space, project, task = target(db, user, data)
    found = open_conversation(db, user, data)
    if found and found.kind == "checkin" and found.created_at < now() - CHECKIN_LIFETIME:
        found.status = "closed"
        touch(db, found)
        found = None
    if found:
        response.status_code = 200
        has_reply = db.scalar(
            select(ConversationMessage.id).where(
                ConversationMessage.conversation_id == found.id, ConversationMessage.role == "assistant"
            )
        )
        if found.status == "failed" and not has_reply:
            # The opening turn failed: opening it again tries again, once even when two devices open it.
            retried = db.execute(
                update(Conversation)
                .where(Conversation.id == found.id, Conversation.status == "failed")
                .values(status="thinking", error=None, updated_at=now())
                .execution_options(synchronize_session=False)
            )
            db.commit()
            if retried.rowcount == 1:
                launch(found.id)
            db.refresh(found)
        return conversation_out(db, found)
    conversation = Conversation(
        user_id=user.id,
        kind=data.kind,
        status="your_turn" if data.kind == "unstick" else "thinking",
        title=title[:500],
        space=space,
        project_id=project.id if project else None,
        task_id=task.id if task else None,
        stage="done" if data.kind == "plan" else None,
        created_at=now(),
        updated_at=now(),
    )
    db.add(conversation)
    db.flush()
    if data.kind == "unstick":
        pushes = task.push_count
        moved = f"This has moved {pushes} times. " if pushes > 1 else ("This has moved once. " if pushes else "")
        add_message(db, conversation, "assistant", moved + "What's the hard part?", UNSTICK_CHOICES)
    touch(db, conversation)
    if conversation.status == "thinking":
        launch(conversation.id)
    return conversation_out(db, conversation)


@router.get("/conversations", response_model=list[ConversationSummary])
def conversations(
    open: bool = False,
    task_id: str | None = None,
    project_id: str | None = None,
    space: Space | None = None,
    limit: int = Query(50, ge=1, le=200),
    user=Depends(authenticate),
    db: Session = Depends(get_db),
):
    """Conversations, most recently active first. open=true leaves out closed ones; that is how the apps label an
    entry point "Resume deep think". A space filter keeps the check-in, which covers both spaces."""
    query = select(Conversation).where(Conversation.user_id == user.id)
    if open:
        query = query.where(Conversation.status != "closed")
    if task_id:
        query = query.where(Conversation.task_id == task_id)
    if project_id:
        query = query.where(Conversation.project_id == project_id)
    if space:
        query = query.where(or_(Conversation.space == space, Conversation.space.is_(None)))
    return db.scalars(query.order_by(Conversation.updated_at.desc()).limit(limit)).all()


@router.get("/conversations/{conversation_id}", response_model=ConversationOut)
def get_conversation(conversation_id: str, user=Depends(authenticate), db: Session = Depends(get_db)):
    return conversation_out(db, load(db, conversation_id, user.id))


@router.post("/conversations/{conversation_id}/messages", response_model=ConversationOut, status_code=202)
async def send_message(
    conversation_id: str, data: MessageIn, user=Depends(authenticate), db: Session = Depends(get_db)
):
    """Send your message. The conversation is "thinking" until the assistant answers; poll it. 409 while it is
    still thinking or after it was closed."""
    conversation = load(db, conversation_id, user.id)
    if conversation.status == "closed":
        raise HTTPException(409, "This conversation is closed.")
    if not agent.ready():
        raise HTTPException(503, NOT_READY)
    result = db.execute(
        update(Conversation)
        .where(Conversation.id == conversation.id, Conversation.status.in_(("your_turn", "failed")))
        .values(status="thinking", error=None, updated_at=now())
        .execution_options(synchronize_session=False)
    )
    if result.rowcount != 1:
        db.rollback()
        raise HTTPException(409, "Wait for the reply before sending another message.")
    db.refresh(conversation)
    add_message(db, conversation, "you", data.text)
    touch(db, conversation)
    launch(conversation.id)
    return conversation_out(db, conversation)


@router.post("/conversations/{conversation_id}/close", response_model=ConversationOut)
def close_conversation(conversation_id: str, user=Depends(authenticate), db: Session = Depends(get_db)):
    """End the conversation. Its plan draft and every change stay; a turn still running finishes, but the
    conversation stays closed. The next entry point for the same target starts a new one."""
    conversation = load(db, conversation_id, user.id)
    conversation.status = "closed"
    touch(db, conversation)
    return conversation_out(db, conversation)


@router.post("/conversations/{conversation_id}/changes/{change_id}/undo", response_model=ConversationOut)
def undo_change(
    conversation_id: str,
    change_id: str,
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    """Reverse a change the conversation made: a task's fields, completion, snooze, next step, a deleted task
    (restored with its fields, without its links) or a goal's state. 409 when the task changed again since in a
    field this change touched. Undoing twice changes nothing."""
    conversation = load(db, conversation_id, user.id)
    change = db.scalar(
        select(ConversationChange).where(
            ConversationChange.id == change_id, ConversationChange.conversation_id == conversation.id
        )
    )
    if change is None:
        raise HTTPException(404, "Resource not found")
    if not change.undone:
        undo(db, user, change, source)
        change.undone = True
        touch(db, conversation)
    return conversation_out(db, conversation)
