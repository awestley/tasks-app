"""Deep think: planning context, plan drafts, the next step and stuck tasks.

A goal is a project with an outcome. Its steps are ordinary tasks, so everything here writes through the same
task routes as every client. A plan written by a model is stored as a draft first and reaches the list only
after the user accepts it item by item, and then only one milestone at a time plus the goal's final task.
"""

import copy
import re
import statistics
from datetime import date, datetime, timedelta
from typing import Literal
from uuid import UUID, uuid4, uuid5

from fastapi import APIRouter, Depends, HTTPException, Query, Response
from pydantic import Field, ValidationError, model_validator
from sqlalchemy import select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session
from sqlalchemy.orm.attributes import flag_modified

from . import events
from .auth import authenticate
from .contract import project_ref, task_ref
from .db import PlanDraft, Project, Task, get_db, now
from .progress import STUCK_PUSHES, event_source, planning_phase
from .schemas import ChecklistItem, Model, ProjectOut, Space, TaskCreate, TaskOut, TaskPatch

router = APIRouter(prefix="/api/v1", tags=["Planning"])

# Phase 1 of the deep think plan turns these routes on. Phase 0 only records the baseline.
PLANNING_PHASE = 1
# One apply writes at most this many steps, so a long draft can never flood the list.
MAX_APPLY_STEPS = 10
MAX_ITEMS = 50
WORD = re.compile(r"[a-z0-9]{4,}")


def require_planning(db, user):
    if planning_phase(db, user.id) < PLANNING_PHASE:
        raise HTTPException(409, "Deep think is off. Turn on phase 1 in planning settings first")


def owned(db, model, resource_id, user):
    found = db.scalar(select(model).where(model.id == resource_id, model.user_id == user.id))
    if not found:
        raise HTTPException(404, "Resource not found")
    return found


# Drafts


class PlanItemFields(Model):
    title: str = Field(default=None, min_length=1, max_length=500)
    description: str = Field(default=None, max_length=10000)
    # A step to do, the goal's final task (finishing it is the done), or a later milestone kept coarse.
    kind: Literal["step", "final", "milestone"] = None
    # The milestone a step belongs to. Steps without one belong to the first milestone.
    milestone: str | None = Field(default=None, max_length=200)
    due_date: date | None = None
    due_time: str | None = Field(default=None, pattern=r"^([01]\d|2[0-3]):[0-5]\d$")
    cue: str | None = Field(default=None, max_length=300)
    # A guess, and labeled as one wherever it is shown.
    effort_minutes: int | None = Field(default=None, ge=1, le=1440)
    priority: int = Field(default=None, ge=1, le=4)
    checklist: list[ChecklistItem] = Field(default=None, max_length=100)


class PlanItemIn(PlanItemFields):
    id: str = Field(default_factory=lambda: str(uuid4()), pattern=r"^[a-zA-Z0-9_-]{1,64}$")
    title: str = Field(min_length=1, max_length=500)
    description: str = Field(default="", max_length=10000)
    kind: Literal["step", "final", "milestone"] = "step"
    priority: int = Field(default=4, ge=1, le=4)
    checklist: list[ChecklistItem] = Field(default_factory=list, max_length=100)


class PlanItemOut(PlanItemIn):
    status: Literal["proposed", "accepted", "edited", "rejected"] = "proposed"
    # Set once the item is written to the list.
    task_id: str | None = None


class PlanDraftIn(Model):
    # A UUID the client chooses, so a retried call returns the same draft.
    id: UUID | None = None
    kind: Literal["deep_think", "unstick"] = "deep_think"
    # An existing project, or none to make a new goal when the plan is applied.
    project_id: str | None = None
    # The new goal's name, when there is no project yet. Defaults to the outcome.
    name: str | None = Field(default=None, min_length=1, max_length=100)
    space: Space = "personal"
    outcome: str | None = Field(default=None, max_length=300)
    why: str | None = Field(default=None, max_length=300)
    confidence: int | None = Field(default=None, ge=0, le=10)
    obstacle: str | None = Field(default=None, max_length=500)
    assumptions: list[str] = Field(default_factory=list, max_length=20)
    items: list[PlanItemIn] = Field(min_length=1, max_length=MAX_ITEMS)

    @model_validator(mode="after")
    def one_final(self):
        if sum(item.kind == "final" for item in self.items) > 1:
            raise ValueError("A plan has at most one final task")
        if len({item.id for item in self.items}) != len(self.items):
            raise ValueError("Give each item a different id")
        if not self.project_id and not (self.outcome or self.name):
            raise ValueError("A new goal needs an outcome or a name")
        return self


class PlanDraftOut(Model):
    id: str
    kind: str
    project_id: str | None
    name: str | None = None
    space: str
    outcome: str | None
    why: str | None
    confidence: int | None
    obstacle: str | None
    assumptions: list[str]
    items: list[PlanItemOut]
    # open until every accepted item is written, then applied. A draft nobody applies stays open.
    status: str
    created_at: datetime
    applied_at: datetime | None
    # The task a deep think conversation started from. In a plan, the item with id "task" is that task: applying
    # moves it into the goal instead of writing a copy, unless its title was changed. An unstick split writes its
    # first step onto it.
    task_id: str | None = None


class Decision(Model):
    item_id: str
    decision: Literal["accept", "edit", "reject"]
    # With edit: the fields the user changed.
    changes: PlanItemFields | None = None


class ApplyIn(Model):
    decisions: list[Decision] = Field(default_factory=list, max_length=MAX_ITEMS)
    # The step to mark as the goal's next step. Defaults to the first step written now.
    next_item_id: str | None = None


class ApplyOut(Model):
    draft: PlanDraftOut
    # Null only for an unstick split of a task that is in no project.
    project: ProjectOut | None
    # The tasks written now, in order. An unstick split starts with the original task, which became the first step.
    created: list[TaskOut]
    # Accepted items kept in the draft for a later milestone.
    deferred: list[str]
    next_task_id: str | None


def draft_out(draft) -> PlanDraftOut:
    return PlanDraftOut.model_validate(draft)


@router.post("/plans", response_model=PlanDraftOut, status_code=201)
def propose_plan(data: PlanDraftIn, response: Response, user=Depends(authenticate), db: Session = Depends(get_db)):
    """Store a proposed plan as a draft. Nothing in the list changes until the plan is applied."""
    require_planning(db, user)
    if data.id:
        found = db.get(PlanDraft, str(data.id))
        if found and found.user_id == user.id:
            response.status_code = 200
            return draft_out(found)
        if found:
            raise HTTPException(409, "This id is already in use")
    draft = PlanDraft(id=str(data.id) if data.id else str(uuid4()), user_id=user.id, status="open")
    fill_draft(db, user, draft, data)
    db.add(draft)
    db.commit()
    return draft_out(draft)


def fill_draft(db, user, draft, data: PlanDraftIn, task_id: str | None = None):
    """Check a proposed plan and write it into a draft, new or open. A deep think conversation calls this again
    as the plan changes, which replaces the items and the user's earlier decisions on them."""
    space = data.space
    if data.project_id:
        project = owned(db, Project, data.project_id, user)
        space = project.space
        if any(item.kind == "final" for item in data.items) and project.final_task_id:
            final = db.get(Task, project.final_task_id)
            if final and not final.completed:
                raise HTTPException(422, "This goal already has a final task")
    elif data.kind == "deep_think" and not any(item.kind == "final" for item in data.items):
        raise HTTPException(422, "A new goal needs a final task: the task that is the done")
    for item in data.items:
        task_fields(item.model_dump(mode="json"))
    draft.kind = data.kind
    draft.project_id = data.project_id
    draft.name = data.name
    draft.space = space
    draft.outcome = data.outcome
    draft.why = data.why
    draft.confidence = data.confidence
    draft.obstacle = data.obstacle
    draft.assumptions = list(data.assumptions)
    draft.task_id = task_id
    save_items(draft, [PlanItemOut(**item.model_dump()).model_dump(mode="json") for item in data.items])
    return draft


@router.get("/plans", response_model=list[PlanDraftOut])
def plans(
    project_id: str | None = None,
    status: Literal["open", "applied", "discarded"] | None = None,
    limit: int = Query(20, ge=1, le=100),
    user=Depends(authenticate),
    db: Session = Depends(get_db),
):
    """Plan drafts, newest first."""
    require_planning(db, user)
    query = select(PlanDraft).where(PlanDraft.user_id == user.id)
    if project_id:
        query = query.where(PlanDraft.project_id == project_id)
    if status:
        query = query.where(PlanDraft.status == status)
    return [draft_out(d) for d in db.scalars(query.order_by(PlanDraft.created_at.desc()).limit(limit))]


@router.get("/plans/{plan_id}", response_model=PlanDraftOut)
def get_plan(plan_id: str, user=Depends(authenticate), db: Session = Depends(get_db)):
    require_planning(db, user)
    return draft_out(owned(db, PlanDraft, plan_id, user))


@router.post("/plans/{plan_id}/discard", response_model=PlanDraftOut)
def discard_plan(plan_id: str, user=Depends(authenticate), db: Session = Depends(get_db)):
    """Set a draft aside. Tasks already written from it stay."""
    require_planning(db, user)
    draft = owned(db, PlanDraft, plan_id, user)
    draft.status = "discarded"
    db.commit()
    return draft_out(draft)


def save_items(draft, items):
    # A copy, so later changes to items are never mistaken for the stored value.
    draft.items = copy.deepcopy(items)
    flag_modified(draft, "items")


def task_fields(item: dict, **extra) -> TaskCreate:
    """The task an item becomes, checked by the same rules as any new task."""
    try:
        return TaskCreate(
            title=item["title"],
            description=item["description"],
            due_date=item["due_date"],
            due_time=item["due_time"],
            priority=item["priority"],
            checklist=item["checklist"],
            cue=item["cue"],
            effort_minutes=item["effort_minutes"],
            **extra,
        )
    except ValidationError as error:
        first = error.errors()[0]
        raise HTTPException(422, f"Item {item['title']!r}: {first['msg']}") from None


def decide(items: list[dict], decisions: list[Decision]) -> None:
    by_id = {item["id"]: item for item in items}
    for decision in decisions:
        item = by_id.get(decision.item_id)
        if item is None:
            raise HTTPException(422, f"No item {decision.item_id} in this plan")
        if item["task_id"]:
            raise HTTPException(422, f"Item {decision.item_id} is already in the list")
        if decision.decision == "reject":
            item["status"] = "rejected"
            continue
        changes = decision.changes.model_dump(exclude_unset=True, mode="json") if decision.changes else {}
        if decision.decision == "edit" and not changes:
            raise HTTPException(422, "An edit needs changes")
        if any(value is None for key, value in changes.items() if key in {"title", "kind"}):
            raise HTTPException(422, "title and kind cannot be null")
        item.update(changes)
        task_fields(item)
        item["status"] = "edited" if decision.decision == "edit" else "accepted"
    if sum(item["kind"] == "final" and item["status"] != "rejected" for item in items) > 1:
        raise HTTPException(422, "A plan has at most one final task")


def waiting(items: list[dict]) -> list[dict]:
    """Accepted steps and final tasks not yet in the list. Milestone items only describe later work, so they are
    never written."""
    return [
        item
        for item in items
        if item["status"] in {"accepted", "edited"} and not item["task_id"] and item["kind"] != "milestone"
    ]


def current_batch(items: list[dict]) -> tuple[list[dict], list[dict]]:
    """The accepted items to write now: the final task and the steps of the earliest milestone that still has
    accepted steps waiting, at most MAX_APPLY_STEPS of them. Steps without a milestone belong to the first one.
    Returns (to write, accepted but kept for later)."""
    pending = waiting(items)
    steps = [item for item in pending if item["kind"] == "step"]
    order = [""] + [item["milestone"] for item in steps if item["milestone"]]
    first = next((name for name in order if any((item["milestone"] or "") == name for item in steps)), None)
    batch = [item for item in steps if (item["milestone"] or "") == first][:MAX_APPLY_STEPS]
    batch += [item for item in pending if item["kind"] == "final"]
    chosen = {item["id"] for item in batch}
    return batch, [item for item in pending if item["id"] not in chosen]


def item_task_id(draft_id: str, item_id: str) -> str:
    """The same item of the same draft always becomes the same task, so a retried or repeated apply finds the
    task it wrote instead of writing it twice."""
    return str(uuid5(UUID(draft_id), item_id))


def open_task_in(db, user, project, task_id):
    if not task_id:
        return None
    return db.scalar(
        select(Task).where(
            Task.id == task_id, Task.user_id == user.id, Task.project_id == project.id, Task.completed.is_(False)
        )
    )


@router.post("/plans/{plan_id}/apply", response_model=ApplyOut)
def apply_plan(
    plan_id: str,
    data: ApplyIn,
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    """Record the user's decision on each item, then write the accepted steps of the earliest milestone that has
    any waiting, and the final task, as tasks in the goal's project. Later milestones stay in the draft; apply
    again to write the next one. A draft without a project makes a new goal project first. The goal's next step
    becomes next_item_id, or the first step written now when the goal has no open next step."""
    from .main import insert_task  # main mounts this router, so import it when first needed.

    require_planning(db, user)
    draft = owned(db, PlanDraft, plan_id, user)
    if draft.status == "discarded":
        raise HTTPException(409, "This plan was discarded")
    if draft.kind == "unstick" and draft.task_id:
        return apply_split(db, user, draft, data, source)
    project = None
    if draft.project_id:
        project = db.scalar(select(Project).where(Project.id == draft.project_id, Project.user_id == user.id))
        if project is None:
            draft.status = "discarded"
            db.commit()
            raise HTTPException(409, "This goal was deleted, so its plan was set aside")
    items = copy.deepcopy(draft.items)
    decide(items, data.decisions)
    batch, deferred = current_batch(items)
    final = next((item for item in batch if item["kind"] == "final"), None)
    if final and project and open_task_in(db, user, project, project.final_task_id):
        raise HTTPException(422, "This goal already has an open final task")
    chosen = None
    if data.next_item_id:
        chosen = next((item for item in items if item["id"] == data.next_item_id), None)
        if chosen is None:
            raise HTTPException(422, f"No item {data.next_item_id} in this plan")
        written = chosen["task_id"] and project and open_task_in(db, user, project, chosen["task_id"])
        if chosen["kind"] != "step" or not (written or chosen in batch):
            raise HTTPException(422, "The next step must be an open step in the list or one written now")

    if project is None:
        project = Project(
            id=str(uuid4()),
            user_id=user.id,
            name=(draft.name or draft.outcome or "Goal")[:100],
            space=draft.space,
        )
        db.add(project)
        db.flush()
        draft.project_id = project.id
    for name in ("outcome", "why"):
        if getattr(draft, name):
            setattr(project, name, getattr(draft, name))
    if project.state is None:
        project.state = "active"
    save_items(draft, items)
    db.commit()

    created = []
    for item in batch:
        source_task = from_source(db, user, draft, item)
        if source_task is not None:
            item["task_id"] = move_into(db, user, source_task, project, item, source).id
            save_items(draft, items)
            db.commit()
            continue
        task_id = item_task_id(draft.id, item["id"])
        task = db.get(Task, task_id)
        if task is None:
            try:
                fields = task_fields(item, id=UUID(task_id), project_id=project.id, origin=draft.id)
                task = insert_task(db, user, fields, source)
            except IntegrityError:
                # Another apply of the same draft wrote it first.
                db.rollback()
                task = db.get(Task, task_id)
            created.append(task)
        if task is None or task.user_id != user.id:
            raise HTTPException(409, "This plan could not be applied. Try again.")
        item["task_id"] = task.id
        save_items(draft, items)
        db.commit()

    if final:
        project.final_task_id = final["task_id"]
    first_step = next((item for item in batch if item["kind"] == "step"), None)
    if chosen:
        project.next_task_id = chosen["task_id"]
    elif first_step and not open_task_in(db, user, project, project.next_task_id):
        project.next_task_id = first_step["task_id"]
    if not waiting(items) and all(item["status"] != "proposed" for item in items):
        draft.status = "applied"
    if created or any(item["id"] == SOURCE_ITEM and item["task_id"] for item in batch):
        draft.applied_at = now()
    db.commit()
    events.publish(user.id, project_ref(project.id), "updated")
    written = [item for item in batch if item["task_id"]]
    if written:
        from .conversations import note_applied

        following = db.get(Task, project.next_task_id) if project.next_task_id else None
        text = f"Added {len(written)} {'task' if len(written) == 1 else 'tasks'} to {project.name}."
        note_applied(db, draft, text + (f" Next: {following.title}." if following else ""), project.id)
    return {
        "draft": draft_out(draft),
        "project": project,
        "created": created,
        "deferred": [item["id"] for item in deferred],
        "next_task_id": project.next_task_id,
    }


# The item of a conversation's plan that stands for the task the conversation started from.
SOURCE_ITEM = "task"


def from_source(db, user, draft, item):
    """The task a plan started from, when this item is that task under its own title. Renaming the item in the
    plan makes it a new task, and the original stays where it is."""
    if not draft.task_id or item["id"] != SOURCE_ITEM:
        return None
    task = db.scalar(select(Task).where(Task.id == draft.task_id, Task.user_id == user.id))
    if task is None or task.completed or item["title"].strip() != task.title.strip():
        return None
    return task


def move_into(db, user, task, project, item, source):
    """Put the original task into the goal, with the item's cue and effort when the plan gives them."""
    from .main import mutate

    changes = {}
    if task.project_id != project.id:
        changes["project_id"] = project.id
    for name in ("cue", "effort_minutes"):
        if item.get(name) is not None and item[name] != getattr(task, name):
            changes[name] = item[name]
    if not changes:
        return task
    return mutate(db, user, task.id, TaskPatch(version=task.version, **changes), source)


def apply_split(db, user, draft, data, source):
    """An unstick split replaces the stuck task with its steps: the first included step is written onto the task
    itself, so its history, links and place in the goal stay, and its push count starts again; the other steps
    become new tasks beside it, in its project, heading and space. Nothing becomes a goal."""
    from .main import insert_task, mutate

    task = db.scalar(select(Task).where(Task.id == draft.task_id, Task.user_id == user.id))
    if task is None:
        draft.status = "discarded"
        db.commit()
        raise HTTPException(409, "The task was deleted, so its split was set aside")
    items = copy.deepcopy(draft.items)
    decide(items, data.decisions)
    steps = [item for item in waiting(items) if item["kind"] == "step"][:MAX_APPLY_STEPS]
    project = db.scalar(select(Project).where(Project.id == task.project_id)) if task.project_id else None
    if not steps:
        done = [db.get(Task, item["task_id"]) for item in items if item["task_id"]]
        if not done:
            raise HTTPException(422, "Include at least one step")
        # Applied already, as a retry after a lost response: report what is there.
        return {
            "draft": draft_out(draft),
            "project": project,
            "created": [step for step in done if step is not None],
            "deferred": [],
            "next_task_id": project.next_task_id if project else None,
        }
    if task.completed and not any(item["task_id"] == task.id for item in items):
        raise HTTPException(409, "The task is already done")
    # A goal's final task is its done, so it keeps its title: every step becomes a new task instead.
    keep = project is not None and project.final_task_id == task.id
    chosen = None
    if data.next_item_id:
        chosen = next((item for item in steps if item["id"] == data.next_item_id), None)
        if chosen is None:
            raise HTTPException(422, "The next step must be one of the steps written now")
    save_items(draft, items)
    db.commit()
    written = []
    for index, item in enumerate(steps):
        if index == 0 and not keep and not any(other["task_id"] == task.id for other in items):
            changes = {"title": item["title"]}
            for name in ("cue", "effort_minutes"):
                if item.get(name) is not None:
                    changes[name] = item[name]
            if item.get("description"):
                changes["description"] = item["description"]
            task_fields({**item, "due_date": task.due_date, "due_time": task.due_time})
            task = mutate(db, user, task.id, TaskPatch(version=task.version, **changes), source)
            if task.push_count:
                # A new step, so it has not been pushed back yet.
                db.execute(
                    update(Task)
                    .where(Task.id == task.id, Task.version == task.version)
                    .values(push_count=0, version=Task.version + 1, updated_at=now())
                    .execution_options(synchronize_session=False)
                )
                db.commit()
                db.refresh(task)
                events.publish(user.id, task_ref(task.id), "updated", task.version)
            item["task_id"] = task.id
            written.append(task)
        else:
            task_id = item_task_id(draft.id, item["id"])
            step = db.get(Task, task_id)
            if step is None:
                try:
                    fields = task_fields(
                        item,
                        id=UUID(task_id),
                        project_id=task.project_id,
                        heading_id=task.heading_id,
                        space=task.space,
                        time_zone=task.time_zone,
                        labels=list(task.labels),
                        origin=draft.id,
                    )
                    step = insert_task(db, user, fields, source)
                except IntegrityError:
                    db.rollback()
                    step = db.get(Task, task_id)
            if step is None or step.user_id != user.id:
                raise HTTPException(409, "This split could not be applied. Try again.")
            item["task_id"] = step.id
            written.append(step)
        save_items(draft, items)
        db.commit()
    if project is not None and chosen is not None:
        project.next_task_id = chosen["task_id"]
    elif keep and project.next_task_id in (None, task.id):
        project.next_task_id = written[0].id
    if not waiting(items) and all(item["status"] != "proposed" for item in items):
        draft.status = "applied"
    draft.applied_at = now()
    db.commit()
    if project is not None:
        events.publish(user.id, project_ref(project.id), "updated")
    from .conversations import note_applied

    note_applied(db, draft, f"Split into {len(written)} steps. Next: {written[0].title}.", None)
    return {
        "draft": draft_out(draft),
        "project": project,
        "created": written,
        "deferred": [],
        "next_task_id": project.next_task_id if project else None,
    }


# Next step


class NextStepIn(Model):
    # The if-then cue, such as "After lunch, I send the NDA". Omit to keep the task's cue; null clears it.
    cue: str | None = Field(default=None, max_length=300)


class NextStepOut(Model):
    project: ProjectOut
    task: TaskOut


@router.post("/tasks/{task_id}/next-step", response_model=NextStepOut)
def set_next_step(
    task_id: str,
    data: NextStepIn,
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    """Mark an open task as its goal's single next step, with its cue. Marking a next step in a plain project makes
    it a goal."""
    from .main import mutate

    require_planning(db, user)
    task = owned(db, Task, task_id, user)
    if task.project_id is None:
        raise HTTPException(422, "A next step belongs to a goal: move the task into a project first")
    if task.completed:
        raise HTTPException(422, "This task is already done")
    if "cue" in data.model_fields_set and data.cue != task.cue:
        task = mutate(db, user, task.id, TaskPatch(version=task.version, cue=data.cue), source)
    project = owned(db, Project, task.project_id, user)
    project.next_task_id = task.id
    if project.state is None:
        project.state = "active"
    db.commit()
    events.publish(user.id, project_ref(project.id), "updated")
    return {"project": project, "task": task}


# Stuck tasks


@router.get("/tasks/stuck", response_model=list[TaskOut])
def stuck_tasks(
    space: Space | None = None,
    project_id: str | None = None,
    min_pushes: int = Query(STUCK_PUSHES, ge=1, le=100),
    limit: int = Query(50, ge=1, le=200),
    user=Depends(authenticate),
    db: Session = Depends(get_db),
):
    """Open tasks whose due date has moved later at least min_pushes times, most pushed first."""
    require_planning(db, user)
    return db.scalars(stuck_query(user, space, project_id, min_pushes).limit(limit)).all()


def stuck_query(user, space=None, project_id=None, min_pushes=STUCK_PUSHES):
    query = select(Task).where(Task.user_id == user.id, Task.completed.is_(False), Task.push_count >= min_pushes)
    if space:
        query = query.where(Task.space == space)
    if project_id:
        query = query.where(Task.project_id == project_id)
    return query.order_by(Task.push_count.desc(), Task.due_date, Task.created_at)


# Planning context


class Durations(Model):
    """Days from creation to completion of tasks finished in the last 180 days: what the user's own history says,
    so an estimate can be checked against it."""

    median_days: float | None
    count: int


class SimilarTask(Model):
    id: str
    title: str
    days: float
    completed_at: datetime


class Completion(Model):
    id: str
    title: str
    project_id: str | None
    space: str
    completed_at: datetime


class GoalSummary(Model):
    project: ProjectOut
    next_task: TaskOut | None
    final_task: TaskOut | None
    open_tasks: int
    done_tasks: int


class PlanningContext(Model):
    space: str | None
    goal: GoalSummary | None = None
    # The goal's open tasks, oldest first (only with project_id).
    tasks: list[TaskOut] = []
    # Every active goal in the space (only without project_id).
    goals: list[GoalSummary] = []
    someday_goals: int = 0
    recent_completions: list[Completion]
    stuck: list[TaskOut]
    durations: Durations
    similar: list[SimilarTask]
    open_drafts: list[PlanDraftOut]


def days_between(task) -> float:
    return round((task.completed_at - task.created_at).total_seconds() / 86400, 1)


def summary(db, project) -> GoalSummary:
    rows = db.scalars(select(Task.completed).where(Task.project_id == project.id)).all()
    pick = {}
    for name in ("next_task_id", "final_task_id"):
        value = getattr(project, name)
        pick[name] = db.get(Task, value) if value else None
    return GoalSummary(
        project=ProjectOut.model_validate(project),
        next_task=pick["next_task_id"],
        final_task=pick["final_task_id"],
        open_tasks=sum(not done for done in rows),
        done_tasks=sum(rows),
    )


@router.get("/planning/context", response_model=PlanningContext)
def planning_context(
    project_id: str | None = None,
    space: Space | None = None,
    days: int = Query(14, ge=1, le=90),
    similar_to: str = Query("", max_length=500),
    user=Depends(authenticate),
    db: Session = Depends(get_db),
):
    """What a planning conversation needs. With project_id: the goal, its open tasks, recent completions, stuck
    tasks and open drafts. Without: every active goal in the space (or both spaces) with its next step. Both give
    the user's typical days to finish a task, and similar_to lists finished tasks whose titles share words with
    it, so an estimate comes from the user's own history."""
    require_planning(db, user)
    project = owned(db, Project, project_id, user) if project_id else None
    scope = project.space if project else space
    since = now() - timedelta(days=days)

    done = select(Task).where(Task.user_id == user.id, Task.completed.is_(True), Task.completed_at.is_not(None))
    if project:
        done = done.where(Task.project_id == project.id)
    elif scope:
        done = done.where(Task.space == scope)
    recent = db.scalars(done.where(Task.completed_at >= since).order_by(Task.completed_at.desc()).limit(50)).all()

    history = select(Task).where(
        Task.user_id == user.id,
        Task.completed.is_(True),
        Task.completed_at >= now() - timedelta(days=180),
        Task.recurrence.is_(None),
    )
    if scope:
        history = history.where(Task.space == scope)
    finished = db.scalars(history).all()
    spans = [days_between(t) for t in finished if t.completed_at and t.created_at]
    words = set(WORD.findall(similar_to.lower()))
    similar = []
    if words:
        for task in finished:
            if task.completed_at and words & set(WORD.findall(task.title.lower())):
                similar.append(
                    SimilarTask(id=task.id, title=task.title, days=days_between(task), completed_at=task.completed_at)
                )
        similar = sorted(similar, key=lambda t: t.completed_at, reverse=True)[:10]

    drafts = select(PlanDraft).where(PlanDraft.user_id == user.id, PlanDraft.status == "open")
    if project:
        drafts = drafts.where(PlanDraft.project_id == project.id)
    elif scope:
        drafts = drafts.where(PlanDraft.space == scope)

    context = {
        "space": scope,
        "recent_completions": recent,
        "stuck": db.scalars(stuck_query(user, scope, project.id if project else None).limit(10)).all(),
        "durations": Durations(median_days=statistics.median(spans) if spans else None, count=len(spans)),
        "similar": similar,
        "open_drafts": [draft_out(d) for d in db.scalars(drafts.order_by(PlanDraft.created_at.desc()).limit(5))],
    }
    if project:
        context["goal"] = summary(db, project)
        context["tasks"] = db.scalars(
            select(Task)
            .where(Task.project_id == project.id, Task.completed.is_(False))
            .order_by(Task.created_at, Task.id)
            .limit(200)
        ).all()
    else:
        goals = select(Project).where(Project.user_id == user.id, Project.state.is_not(None))
        if scope:
            goals = goals.where(Project.space == scope)
        found = db.scalars(goals.order_by(Project.created_at)).all()
        context["goals"] = [summary(db, g) for g in found if g.state == "active"]
        context["someday_goals"] = sum(g.state == "someday" for g in found)
    return context
