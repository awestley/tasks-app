import asyncio
import calendar
import time
from collections import defaultdict, deque
from contextlib import asynccontextmanager
from datetime import date, timedelta, timezone
from pathlib import Path
from types import SimpleNamespace

from fastapi import APIRouter, Depends, FastAPI, HTTPException, Query, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse
from pydantic import ValidationError
from sqlalchemy import delete, func, select, text, update
from sqlalchemy.exc import DataError, IntegrityError
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool

from . import events, followups, replica
from .agent import interrupted_runs
from .agent import router as agent_router
from .auth import (
    DELEGATED_KINDS,
    authenticate,
    clear_session_cookie,
    client_address,
    issue,
    revoke_apple,
    session_only,
    trusted_origin,
)
from .auth import router as auth_router
from .config import settings
from .contract import api as contract_api
from .contract import project_ref, task_ref
from .contract import router as contract_router
from .conversations import interrupted_turns
from .conversations import router as conversations_router
from .db import (
    Credential,
    FollowUp,
    Heading,
    NotificationSettings,
    PlanDraft,
    Project,
    SessionLocal,
    Task,
    engine,
    get_db,
    now,
    uid,
)
from .links import copy_links, links_of, remove_links
from .links import router as links_router
from .mcp_server import http_app, mcp
from .migrations import upgrade_local_database
from .planning import router as planning_router
from .progress import change_events, event_source, record
from .progress import router as progress_router
from .push import router as push_router
from .quick_add import reschedule_to, snooze_time
from .quick_add import router as quick_router
from .reminders import queue_sync
from .reminders import run as background_work
from .scheduling import recurrence_clock
from .schemas import (
    BulkCreateOut,
    BulkOut,
    FollowUpAnswerIn,
    FollowUpAnswerOut,
    FollowUpOut,
    HeadingCreate,
    HeadingOut,
    HeadingPatch,
    Kind,
    LabelOut,
    NotificationSettingsIn,
    NotificationSettingsOut,
    Profile,
    ProjectCreate,
    ProjectOut,
    ProjectPatch,
    Reopen,
    RescheduleIn,
    SessionOut,
    SnoozeIn,
    Space,
    TaskBulkCreate,
    TaskBulkDelete,
    TaskBulkUpdate,
    TaskCreate,
    TaskDetailOut,
    TaskIn,
    TaskOut,
    TaskPatch,
    TaskRevision,
    TaskVersionIn,
    TokenIn,
    TokenOut,
    Version,
)
from .voice import router as voice_router


@asynccontextmanager
async def lifespan(app):
    if not settings.production:
        upgrade_local_database()
    if settings.replicated:
        replica.start_guard(engine)
    interrupted_runs()
    interrupted_turns()
    stop = asyncio.Event()
    worker = asyncio.create_task(background_work(stop))
    try:
        async with mcp.session_manager.run():
            yield
    finally:
        stop.set()
        await worker
        replica.stop_guard()


app = FastAPI(
    title="Tasks API",
    version="0.7.0",
    lifespan=lifespan,
    description="Private task management. Authenticate with a revocable personal access token or a session.",
    # The web build serves the reference page at /docs with a bundled Swagger UI, so FastAPI's
    # pages, which load their scripts from a CDN, stay off. docs/openapi.json holds the same schema.
    docs_url=None,
    redoc_url=None,
    openapi_url="/api/v1/openapi.json",
)
app.add_middleware(
    CORSMiddleware,
    allow_origins=[settings.public_url],
    allow_credentials=True,
    allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE"],
    allow_headers=["Content-Type", "Authorization", "X-Tasks-Client"],
)
app.include_router(auth_router)
api = APIRouter(prefix="/api/v1", tags=["Workspace"])
rate_windows = defaultdict(deque)
# Fits the largest task the schema allows, written entirely in 4-byte characters.
MAX_BODY_BYTES = 300_000


class BodyLimit:
    """Enforce the size limit on received bytes, because chunked requests declare no Content-Length."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        too_large = JSONResponse({"detail": "Request too large"}, 413)
        declared = dict(scope["headers"]).get(b"content-length", b"0")
        if len(declared) > 8 or (declared.isdigit() and int(declared) > MAX_BODY_BYTES):
            await too_large(scope, receive, send)
            return
        body = bytearray()
        while True:
            message = await receive()
            if message["type"] != "http.request":
                return  # The client disconnected.
            body += message.get("body", b"")
            if len(body) > MAX_BODY_BYTES:
                await too_large(scope, receive, send)
                return
            if not message.get("more_body"):
                break
        delivered = False

        async def replay():
            nonlocal delivered
            if delivered:
                return await receive()
            delivered = True
            return {"type": "http.request", "body": bytes(body), "more_body": False}

        await self.app(scope, replay, send)


def route_path(request):
    """The path inside the app, without the base path the shell serves it under."""
    path, prefix = request.url.path, settings.base_path
    return path[len(prefix) :] if prefix and path.startswith(prefix + "/") else path


@app.middleware("http")
async def protect(request: Request, call_next):
    if settings.base_path and request.url.path == settings.base_path:
        return RedirectResponse(settings.base_path + "/", 308)
    path = route_path(request)
    # Only what could be a sign-in attempt counts. /auth/dev does not exist in production.
    if path.startswith("/auth/") and path not in {"/auth/config", "/auth/dev", "/auth/dev/native", "/auth/logout"}:
        instant = time.monotonic()
        key = client_address(request)
        if len(rate_windows) > 10000:
            rate_windows.clear()
        window = rate_windows[key]
        while window and window[0] < instant - 60:
            window.popleft()
        if len(window) >= 30:
            return JSONResponse(
                {"detail": "Too many sign-in attempts. Retry in a minute."}, 429, headers={"Retry-After": "60"}
            )
        window.append(instant)
    if path.startswith("/mcp"):
        if not request.headers.get("authorization", "").startswith("Bearer "):
            return JSONResponse({"detail": "Bearer token required"}, 401)
        if request.headers.get("origin") and not trusted_origin(request):
            return JSONResponse({"detail": "Invalid request origin"}, 403)

        def check_credential():
            with SessionLocal() as db:
                authenticate(request, db)

        # Off the event loop: this reads the database, and may fetch the shell's keys over the network.
        try:
            await run_in_threadpool(check_credential)
        except HTTPException as error:
            return JSONResponse({"detail": error.detail}, error.status_code)
    response = await call_next(request)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "same-origin"
    # Inside the shell, panes are same-origin frames; on its own the app can't be framed at all.
    frames = "'self'" if settings.shell_mode else "'none'"
    response.headers["X-Frame-Options"] = "SAMEORIGIN" if settings.shell_mode else "DENY"
    response.headers["Content-Security-Policy"] = (
        "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; "
        f"frame-ancestors {frames}; form-action 'self' https://appleid.apple.com"
    )
    if settings.production:
        response.headers["Strict-Transport-Security"] = "max-age=31536000; includeSubDomains"
    if path.startswith(("/api/", "/auth/")) and "cache-control" not in response.headers:
        response.headers["Cache-Control"] = "no-store"
    return response


class BasePath:
    """Serve the app under settings.base_path (e.g. /apps/tasks) as well as at the root. The platform keeps
    the prefix on the request; setting root_path lets routing ignore it and keeps generated URLs right."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        prefix = settings.base_path
        if prefix and scope["type"] in {"http", "websocket"} and scope["path"].startswith(prefix + "/"):
            scope = {**scope, "root_path": scope.get("root_path", "") + prefix}
        await self.app(scope, receive, send)


app.add_middleware(BasePath)


# Added last so it runs first, before any other middleware or handler reads the body.
app.add_middleware(BodyLimit)


@app.exception_handler(replica.HandingOver)
def handing_over(request: Request, error: replica.HandingOver):
    # A new version of the server is taking over the database. It is ready within a minute.
    return JSONResponse({"detail": "The server is restarting. Try again in a moment."}, 503, {"Retry-After": "5"})


@app.exception_handler(DataError)
def data_the_database_rejects(request: Request, error: DataError):
    # For example, PostgreSQL text cannot contain NUL characters, wherever they appear in a request.
    return JSONResponse({"detail": "The request contains text that cannot be stored."}, 422)


@app.get("/health", tags=["Operations"])
def health(db: Session = Depends(get_db)):
    db.execute(text("SELECT 1"))
    return {"status": "ok"}


def owned(db, model, resource_id, user):
    result = db.scalar(select(model).where(model.id == resource_id, model.user_id == user.id))
    if not result:
        raise HTTPException(404, "Resource not found")
    return result


def record_moved(db, user_id, task_id, project_id, space, source, changes):
    """An "edited" event for a task changed by a project or heading change rather than by its own PATCH."""
    task = SimpleNamespace(id=task_id, project_id=project_id, space=space)
    record(db, user_id, task, "edited", source, {"changes": changes})


@api.get("/me", response_model=Profile)
def me(user=Depends(authenticate)):
    return user


@api.delete("/me", status_code=204)
def delete_me(request: Request, user=Depends(authenticate), db: Session = Depends(get_db)):
    session_only(request)
    revoke_apple(user)
    db.delete(user)
    db.commit()
    response = Response(status_code=204)
    clear_session_cookie(response)
    return response


@api.get("/projects", response_model=list[ProjectOut])
def projects(
    space: Space | None = None, kind: Kind | None = None, user=Depends(authenticate), db: Session = Depends(get_db)
):
    """Projects and lists, each with its headings. Filter with kind=project or kind=list."""
    query = select(Project).where(Project.user_id == user.id)
    if space:
        query = query.where(Project.space == space)
    if kind:
        query = query.where(Project.kind == kind)
    return db.scalars(query.order_by(Project.created_at)).all()


@api.get("/projects/{project_id}", response_model=ProjectOut)
def get_project(project_id: str, user=Depends(authenticate), db: Session = Depends(get_db)):
    return owned(db, Project, project_id, user)


def existing(db, model, resource_id, user, response):
    """Replaying a create with a client-chosen id returns the item instead of failing (offline replay)."""
    found = db.get(model, resource_id)
    if found and found.user_id == user.id:
        response.status_code = 200
        return found
    if found:
        raise HTTPException(409, "This id is already in use")
    return None


GOAL_TASKS = {"final_task_id": "final task", "next_task_id": "next step"}


def shape_goal(db, user, project, changes):
    """Check a goal's final task and next step, and make a plain project an active goal when it gets an outcome
    or a final task. An explicit state, null included, always wins."""
    for name, label in GOAL_TASKS.items():
        task_id = changes.get(name)
        if task_id is not None and not db.scalar(
            select(Task.id).where(Task.id == task_id, Task.user_id == user.id, Task.project_id == project.id)
        ):
            raise HTTPException(422, f"The {label} must be a task in this project")
    becomes_goal = changes.get("outcome") or changes.get("final_task_id")
    if becomes_goal and "state" not in changes and project.state is None:
        project.state = "active"


def release_goal_task(db, user_id, project_id, task_id):
    """A task that is deleted or leaves its project stops being that goal's final task or next step. Returns
    whether the project changed, so the caller can announce it after committing."""
    if project_id is None:
        return False
    project = db.scalar(select(Project).where(Project.id == project_id, Project.user_id == user_id))
    changed = False
    for name in GOAL_TASKS:
        if project is not None and getattr(project, name) == task_id:
            setattr(project, name, None)
            changed = True
    return changed


def follow_successor(db, user_id, project_id, task_id, successor_id):
    """A recurring final task or next step points at its next occurrence once this one is done."""
    if project_id is None:
        return False
    project = db.scalar(select(Project).where(Project.id == project_id, Project.user_id == user_id))
    changed = False
    for name in GOAL_TASKS:
        if project is not None and getattr(project, name) == task_id:
            setattr(project, name, successor_id)
            changed = True
    return changed


@api.post("/projects", response_model=ProjectOut, status_code=201)
def create_project(data: ProjectCreate, response: Response, user=Depends(authenticate), db: Session = Depends(get_db)):
    fields = data.model_dump(exclude={"id"})
    if data.id and (found := existing(db, Project, str(data.id), user, response)):
        return found
    # The id is set now, not at flush, so shape_goal never compares tasks with a null project id (Inbox).
    project = Project(id=str(data.id) if data.id else uid(), user_id=user.id, **fields)
    shape_goal(db, user, project, data.model_dump(exclude_unset=True))
    db.add(project)
    db.commit()
    events.publish(user.id, project_ref(project.id), "updated")
    return project


@api.patch("/projects/{project_id}", response_model=ProjectOut)
def edit_project(
    project_id: str,
    data: ProjectPatch,
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    project = owned(db, Project, project_id, user)
    changes = data.model_dump(exclude_unset=True)
    for name, value in changes.items():
        setattr(project, name, value)
    shape_goal(db, user, project, changes)
    # A project's tasks are always in its space, so they move with it. RETURNING gives new values, so the old
    # ones for the history are read first.
    before = dict(
        db.execute(
            select(Task.id, Task.space).where(
                Task.project_id == project.id, Task.user_id == user.id, Task.space != project.space
            )
        ).all()
    )
    moved = db.execute(
        update(Task)
        .where(Task.project_id == project.id, Task.user_id == user.id, Task.space != project.space)
        .values(space=project.space, version=Task.version + 1, updated_at=now())
        .returning(Task.id, Task.version)
        .execution_options(synchronize_session=False)
    ).all()
    for task_id, _ in moved:
        changes = {"space": {"from": before.get(task_id), "to": project.space}}
        record_moved(db, user.id, task_id, project.id, project.space, source, changes)
    db.commit()
    events.publish(user.id, project_ref(project.id), "updated")
    for task_id, version in moved:
        events.publish(user.id, task_ref(task_id), "updated", version)
    return project


@api.delete("/projects/{project_id}", status_code=204)
def delete_project(
    project_id: str, user=Depends(authenticate), source=Depends(event_source), db: Session = Depends(get_db)
):
    project = owned(db, Project, project_id, user)
    headings = dict(
        db.execute(select(Task.id, Task.heading_id).where(Task.project_id == project.id, Task.user_id == user.id)).all()
    )
    moved = db.execute(
        update(Task)
        .where(Task.project_id == project.id, Task.user_id == user.id)
        .values(project_id=None, heading_id=None, version=Task.version + 1, updated_at=now())
        .returning(Task.id, Task.version)
    ).all()
    for task_id, _ in moved:
        changes = {"project_id": {"from": project.id, "to": None}}
        if headings.get(task_id):
            changes["heading_id"] = {"from": headings[task_id], "to": None}
        record_moved(db, user.id, task_id, None, project.space, source, changes)
    remove_links(db, "project", project.id)
    # The goal is gone, so its open plans are set aside rather than left to make a new goal when applied.
    db.execute(
        update(PlanDraft)
        .where(PlanDraft.project_id == project.id, PlanDraft.user_id == user.id, PlanDraft.status == "open")
        .values(status="discarded")
    )
    db.delete(project)
    db.commit()
    events.publish(user.id, project_ref(project_id), "deleted")
    for task_id, version in moved:
        events.publish(user.id, task_ref(task_id), "updated", version)


@api.post("/projects/{project_id}/uncheck", response_model=BulkOut)
def uncheck_project(
    project_id: str, user=Depends(authenticate), source=Depends(event_source), db: Session = Depends(get_db)
):
    """Uncheck every checked item in a list (or project), for example to reuse a packing list. No versions are
    needed: each item is reopened at its current version, and the response lists each outcome like PATCH /tasks.
    A checked recurring item whose next occurrence already exists is left as it is."""
    project = owned(db, Project, project_id, user)
    checked = db.execute(
        select(Task.id, Task.version)
        .where(Task.project_id == project.id, Task.user_id == user.id, Task.completed, Task.successor_id.is_(None))
        .order_by(Task.created_at, Task.id)
    ).all()
    return each_task(
        db,
        [TaskVersionIn(task_id=task_id, version=version) for task_id, version in checked],
        lambda item: mutate(db, user, item.task_id, TaskPatch(version=item.version, completed=False), source),
    )


@api.post("/projects/{project_id}/headings", response_model=HeadingOut, status_code=201)
def create_heading(
    project_id: str, data: HeadingCreate, response: Response, user=Depends(authenticate), db: Session = Depends(get_db)
):
    """Add a heading to a project or list. Without a position it goes after the last one."""
    project = owned(db, Project, project_id, user)
    if data.id and (found := existing(db, Heading, str(data.id), user, response)):
        if found.project_id != project.id:
            raise HTTPException(409, "This id is already in use")
        return found
    position = data.position
    if position is None:
        last = db.scalar(select(func.max(Heading.position)).where(Heading.project_id == project.id))
        position = 0 if last is None else last + 1
    heading = Heading(
        user_id=user.id,
        project_id=project.id,
        name=data.name,
        position=position,
        **({"id": str(data.id)} if data.id else {}),
    )
    db.add(heading)
    db.commit()
    events.publish(user.id, project_ref(project.id), "updated")
    return heading


@api.patch("/headings/{heading_id}", response_model=HeadingOut)
def edit_heading(heading_id: str, data: HeadingPatch, user=Depends(authenticate), db: Session = Depends(get_db)):
    """Rename or reorder a heading."""
    heading = owned(db, Heading, heading_id, user)
    for name, value in data.model_dump(exclude_unset=True).items():
        setattr(heading, name, value)
    db.commit()
    events.publish(user.id, project_ref(heading.project_id), "updated")
    return heading


@api.delete("/headings/{heading_id}", status_code=204)
def delete_heading(
    heading_id: str, user=Depends(authenticate), source=Depends(event_source), db: Session = Depends(get_db)
):
    """Remove a heading. Its tasks stay in the project, without a heading."""
    heading = owned(db, Heading, heading_id, user)
    project_id = heading.project_id
    moved = db.execute(
        update(Task)
        .where(Task.heading_id == heading.id, Task.user_id == user.id)
        .values(heading_id=None, version=Task.version + 1, updated_at=now())
        .returning(Task.id, Task.version, Task.space)
        .execution_options(synchronize_session=False)
    ).all()
    for task_id, _, space in moved:
        changes = {"heading_id": {"from": heading.id, "to": None}}
        record_moved(db, user.id, task_id, project_id, space, source, changes)
    moved = [(task_id, version) for task_id, version, _ in moved]
    db.delete(heading)
    db.commit()
    events.publish(user.id, project_ref(project_id), "updated")
    for task_id, version in moved:
        events.publish(user.id, task_ref(task_id), "updated", version)


@api.get("/tasks/revision", response_model=TaskRevision)
def task_revision(user=Depends(authenticate), db: Session = Depends(get_db)):
    """Changes whenever a task is added, edited or deleted, so a client can skip downloading an unchanged list."""
    count, latest = db.execute(
        select(func.count(Task.id), func.max(Task.updated_at)).where(Task.user_id == user.id)
    ).one()
    return {"revision": f"{count}:{latest.isoformat() if latest else ''}"}


@api.get("/tasks", response_model=list[TaskOut])
def tasks(
    q: str = Query("", max_length=500),
    project_id: str | None = None,
    heading_id: str | None = None,
    space: Space | None = None,
    completed: bool | None = None,
    label: str | None = None,
    due_before: date | None = None,
    due_after: date | None = None,
    offset: int = Query(0, ge=0),
    limit: int = Query(100, ge=1, le=200),
    user=Depends(authenticate),
    db: Session = Depends(get_db),
):
    query = select(Task).where(Task.user_id == user.id)
    if q:
        query = query.where(Task.title.icontains(q, autoescape=True) | Task.description.icontains(q, autoescape=True))
    if project_id:
        query = query.where(Task.project_id.is_(None) if project_id == "inbox" else Task.project_id == project_id)
    if heading_id:
        query = query.where(Task.heading_id == heading_id)
    if space:
        query = query.where(Task.space == space)
    if completed is not None:
        query = query.where(Task.completed == completed)
    if due_before:
        query = query.where(Task.due_date <= due_before)
    if due_after:
        query = query.where(Task.due_date >= due_after)
    query = query.order_by(Task.created_at, Task.id)
    if label:
        # Portable across SQLite development and PostgreSQL production. Labels are stored in lowercase.
        wanted = label.strip().lower()
        matches = [t for t in db.scalars(query) if wanted in t.labels]
        return matches[offset : offset + limit]
    return db.scalars(query.offset(offset).limit(limit)).all()


@api.get("/tasks/{task_id}", response_model=TaskDetailOut)
def get_task(task_id: str, user=Depends(authenticate), db: Session = Depends(get_db)):
    """One task with its links."""
    task = owned(db, Task, task_id, user)
    return TaskDetailOut.model_validate(task).model_copy(update={"links": links_of(db, "task", task.id)})


@api.get("/labels", response_model=list[LabelOut])
def labels(space: Space | None = None, user=Depends(authenticate), db: Session = Depends(get_db)):
    """Every label in use, by name, with how many open and how many tasks in all carry it."""
    query = select(Task.labels, Task.completed).where(Task.user_id == user.id)
    if space:
        query = query.where(Task.space == space)
    counts = defaultdict(lambda: [0, 0])
    for names, completed in db.execute(query):
        for name in names or []:
            counts[name][1] += 1
            counts[name][0] += not completed
    return [
        {"name": name, "open_tasks": open_, "total_tasks": total} for name, (open_, total) in sorted(counts.items())
    ]


@api.post("/tasks", response_model=TaskOut, status_code=201)
def create_task(
    data: TaskCreate,
    response: Response,
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    if data.id and (found := existing(db, Task, str(data.id), user, response)):
        return found
    return insert_task(db, user, data, source)


def insert_task(db, user, data, source="api"):
    fields = data.model_dump(exclude={"id"})
    # A heading deleted on another device before this task synced: keep the task, without the heading.
    heading = found_heading(db, user, data.heading_id)
    fields["heading_id"] = heading.id if heading else None
    if heading:
        if data.project_id is not None and data.project_id != heading.project_id:
            raise HTTPException(422, "The heading is in another project")
        fields["project_id"] = heading.project_id
    if fields["project_id"] is not None:
        fields["space"] = owned(db, Project, fields["project_id"], user).space
    fields["completed_at"] = (fields["completed_at"] or now()) if fields["completed"] else None
    task = Task(id=str(data.id) if data.id else uid(), user_id=user.id, **fields)
    db.add(task)
    record(db, user.id, task, "created", source, {"due_date": task.due_date and task.due_date.isoformat()})
    if task.completed:
        record(db, user.id, task, "completed", source, {"at": task.completed_at.isoformat()})
    if task.alert_style == "alarm":
        queue_sync(db, user.id, task.id, alarm=True)
    db.commit()
    events.publish(user.id, task_ref(task.id), "updated", task.version)
    return task


def next_date(value, recurrence, anchor_day=None):
    if recurrence == "daily":
        return value + timedelta(days=1)
    if recurrence == "weekly":
        return value + timedelta(days=7)
    month = value.month % 12 + 1
    year = value.year + (value.month == 12)
    return date(year, month, min(anchor_day or value.day, calendar.monthrange(year, month)[1]))


def found_heading(db, user, heading_id):
    if heading_id is None:
        return None
    return db.scalar(select(Heading).where(Heading.id == heading_id, Heading.user_id == user.id))


def place_under_heading(db, user, task, changes, validated):
    """A task's heading is always one of its project's. Giving only a heading moves the task to that project;
    moving it to another project, Inbox or the other space without a heading takes it out of its heading."""
    if "heading_id" not in changes:
        if validated.project_id != task.project_id:
            validated.heading_id = None
        return
    heading = found_heading(db, user, validated.heading_id)
    if heading is None:
        # Null, or a heading deleted on another device: the task keeps its project, without a heading.
        validated.heading_id = None
        return
    if "project_id" in changes and validated.project_id != heading.project_id:
        raise HTTPException(422, "The heading is in another project")
    project = owned(db, Project, heading.project_id, user)
    if "space" in changes and changes["space"] != project.space:
        raise HTTPException(422, "The heading is in the other space")
    validated.project_id = heading.project_id
    validated.space = project.space


def mutate(db, user, task_id, data, source="api"):
    task = owned(db, Task, task_id, user)
    changes = data.model_dump(exclude_unset=True)
    version = changes.pop("version")
    undo = changes.pop("undo", None)
    if task.version != version:
        # Checked here as well as in the update, because the history and push count are built from this copy.
        raise HTTPException(409, "This task changed on another device. Refresh and try again.")
    # Read the stored values without validating them, so a task that no longer passes can still be corrected.
    snapshot = {name: getattr(task, name) for name in TaskIn.model_fields}
    snapshot.update({k: v for k, v in changes.items() if k != "completed"})
    try:
        validated = TaskIn.model_validate(snapshot)
    except ValidationError as error:
        raise HTTPException(422, "Invalid task: " + str(error.errors()[0]["msg"])) from error
    if validated.project_id is not None:
        project = owned(db, Project, validated.project_id, user)
        if project.space != validated.space:
            # Sending only a new space moves the task out of its project; otherwise the project decides.
            if "space" in changes and "project_id" not in changes:
                validated.project_id = None
            else:
                validated.space = project.space
    place_under_heading(db, user, task, changes, validated)
    changes.update(validated.model_dump())
    complete = changes.get("completed", task.completed)
    if complete is None:
        raise HTTPException(422, "completed cannot be null")
    if complete and task.completed and any(not item.completed for item in validated.checklist):
        raise HTTPException(422, "Reopen the task before unchecking checklist items")
    if complete:
        changes["checklist"] = [{**item.model_dump(), "completed": True} for item in validated.checklist]
    changes["completed_at"] = (task.completed_at or now()) if complete else None
    schedule = ("due_date", "due_time", "time_zone", "reminder_minutes")
    rescheduled = any(getattr(validated, name) != getattr(task, name) for name in schedule)
    # A snooze belongs to the schedule it was chosen for.
    if complete or rescheduled:
        changes["snoozed_until"] = None
    alarm = "alarm" in (task.alert_style, validated.alert_style)
    needs_sync = complete != task.completed or rescheduled or alarm
    discard = None
    if undo and not complete and task.completed and task.successor_id:
        found = db.get(Task, task.successor_id)
        if found and found.user_id == user.id and found.version == 1 and not found.completed:
            discard = found
            changes["successor_id"] = None
    # Occurrences can be clamped to a short month or shifted by a DST gap. Keep the original day and
    # time for the series until the user chooses a new schedule, so the shift does not become permanent.
    same_series = validated.recurrence == task.recurrence
    anchor_day = task.recurrence_day if same_series and validated.due_date == task.due_date else None
    anchor_time = task.recurrence_time if same_series and validated.due_time == task.due_time else None
    changes.update(recurrence_day=anchor_day, recurrence_time=anchor_time)
    successor = None
    if complete and not task.completed and validated.recurrence and not task.successor_id:
        series_day = anchor_day or validated.due_date.day
        series_time = anchor_time or validated.due_time
        upcoming = next_date(validated.due_date, validated.recurrence, series_day)
        successor = Task(
            id=uid(),
            user_id=user.id,
            recurrence_day=series_day,
            recurrence_time=series_time,
            **{
                **validated.model_dump(),
                "due_date": upcoming,
                "due_time": recurrence_clock(upcoming, series_time, validated.time_zone),
                "checklist": [{**item.model_dump(), "completed": False} for item in validated.checklist],
                # The next occurrence comes from the series, not from a plan draft.
                "origin": None,
            },
        )
        changes["successor_id"] = successor.id
    history = change_events(task, changes, complete)
    if any(kind == "rescheduled" and data["later"] for kind, data in history):
        changes["push_count"] = task.push_count + 1
    changes.update(version=version + 1, updated_at=now())
    result = db.execute(
        update(Task)
        .where(Task.id == task.id, Task.user_id == user.id, Task.version == version)
        .values(**changes)
        .execution_options(synchronize_session=False)
    )
    if result.rowcount != 1:
        db.rollback()
        raise HTTPException(409, "This task changed on another device. Refresh and try again.")
    # Before the commit, from the values the task had: the stored object is refreshed only afterwards.
    after = {"project_id": validated.project_id, "space": validated.space}
    for kind, details in history:
        record(db, user.id, task, kind, source, details, **after)
    follows = False
    if successor:
        db.add(successor)
        copy_links(db, user.id, task.id, successor.id)
        follows = follow_successor(db, user.id, successor.project_id, task.id, successor.id)
        record(db, user.id, successor, "created", source, {"recurring_from": task.id, "due_date": upcoming.isoformat()})
    if needs_sync:
        queue_sync(db, user.id, task.id, alarm=alarm)
    left = validated.project_id != task.project_id and release_goal_task(db, user.id, task.project_id, task.id)
    if discard:
        queue_sync(db, user.id, discard.id, alarm=discard.alert_style == "alarm")
        remove_links(db, "task", discard.id)
        record(db, user.id, discard, "deleted", source, {"title": discard.title, "undo": True})
        db.delete(discard)
    old_project = task.project_id
    db.commit()
    db.refresh(task)
    events.publish(user.id, task_ref(task.id), "updated", task.version)
    if left:
        events.publish(user.id, project_ref(old_project), "updated")
    if follows:
        events.publish(user.id, project_ref(successor.project_id), "updated")
    if discard:
        events.publish(user.id, task_ref(discard.id), "deleted")
    if successor:
        events.publish(user.id, task_ref(successor.id), "updated", 1)
    return task


@api.post("/tasks/create", response_model=BulkCreateOut)
def create_tasks(
    data: TaskBulkCreate, user=Depends(authenticate), source=Depends(event_source), db: Session = Depends(get_db)
):
    """Create up to 100 tasks, for example one per checkbox in a note. Each is created on its own, exactly like
    POST /tasks: a task whose id already exists in your account is returned as it is, so a retried request
    creates nothing twice, and a missing project fails only that task. Results follow the order of the request;
    `existing` marks a task that was already there. `created` counts only new tasks."""
    results = []
    for index, item in enumerate(data.tasks):
        try:
            found = existing(db, Task, str(item.id), user, Response()) if item.id else None
            if not found:
                try:
                    task = insert_task(db, user, item, source)
                except IntegrityError:
                    # Another request inserted the same chosen id first.
                    db.rollback()
                    found = existing(db, Task, str(item.id), user, Response()) if item.id else None
                    if not found:
                        raise HTTPException(409, "This task could not be saved. Try again.") from None
            task = found or task
            results.append({"index": index, "ok": True, "existing": bool(found), "task": TaskOut.model_validate(task)})
        except HTTPException as error:
            db.rollback()
            results.append({"index": index, "ok": False, "status": error.status_code, "error": error.detail})
    done = sum(1 for result in results if result["ok"] and not result["existing"])
    failed = sum(1 for result in results if not result["ok"])
    return {"created": done, "existing": len(results) - done - failed, "failed": failed, "results": results}


@api.patch("/tasks/{task_id}", response_model=TaskOut)
def edit_task(
    task_id: str,
    data: TaskPatch,
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    return mutate(db, user, task_id, data, source)


@api.post("/tasks/{task_id}/complete", response_model=TaskOut)
def complete_task(
    task_id: str, data: Version, user=Depends(authenticate), source=Depends(event_source), db: Session = Depends(get_db)
):
    return mutate(db, user, task_id, TaskPatch(version=data.version, completed=True), source)


@api.post("/tasks/{task_id}/reopen", response_model=TaskOut)
def reopen_task(
    task_id: str, data: Reopen, user=Depends(authenticate), source=Depends(event_source), db: Session = Depends(get_db)
):
    """Mark a completed task as not done. With undo, right after completing, also remove the next occurrence
    that completing a recurring task created, if it hasn't been changed."""
    return mutate(db, user, task_id, TaskPatch(version=data.version, completed=False, undo=data.undo or None), source)


@api.post("/tasks/{task_id}/snooze", response_model=TaskOut)
def snooze_task(
    task_id: str,
    data: SnoozeIn,
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    """Notify every enabled device again at a later time. Works from a notification without the task's version."""
    task = owned(db, Task, task_id, user)
    if task.completed:
        raise HTTPException(422, "Reopen the task before snoozing it")
    instant = now().replace(microsecond=0)
    if data.text:
        try:
            typed = snooze_time(data.text, data.time_zone or task.time_zone or "UTC")
        except ValueError as error:
            raise HTTPException(422, str(error)) from error
        until = typed.astimezone(timezone.utc).replace(tzinfo=None, microsecond=0)
    elif data.until:
        until = data.until.astimezone(timezone.utc).replace(tzinfo=None, microsecond=0)
    else:
        until = instant + timedelta(minutes=data.minutes)
    if not instant < until <= instant + timedelta(days=7):
        raise HTTPException(422, "Snooze to a time within the next 7 days")
    queue_sync(db, user.id, task.id, alarm=task.alert_style == "alarm")
    record(db, user.id, task, "snoozed", source, {"until": until.isoformat()})
    db.execute(
        update(Task)
        .where(Task.id == task.id)
        .values(snoozed_until=until, version=Task.version + 1, updated_at=instant)
        .execution_options(synchronize_session=False)
    )
    db.commit()
    db.refresh(task)
    events.publish(user.id, task_ref(task.id), "updated", task.version)
    return task


@api.post("/tasks/{task_id}/reschedule", response_model=TaskOut)
def reschedule_task(
    task_id: str,
    data: RescheduleIn,
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    """Move a task to a typed date, such as "tomorrow" or "Friday 3pm". Works from a notification without the
    task's version. A date alone keeps the task's time; a time also sets the time zone it was read in, and a
    reminder at that time when the task had none. Like any date change, it clears a snooze and counts as a push
    when it moves the task later."""
    task = owned(db, Task, task_id, user)
    if task.completed:
        raise HTTPException(422, "Reopen the task before rescheduling it")
    zone = data.time_zone or task.time_zone or "UTC"
    try:
        day, clock = reschedule_to(data.text, zone)
    except ValueError as error:
        raise HTTPException(422, str(error)) from error
    changes = {"version": task.version, "due_date": day}
    if clock:
        changes.update(due_time=clock, time_zone=zone)
        if task.reminder_minutes is None:
            changes["reminder_minutes"] = 0
    return mutate(db, user, task_id, TaskPatch(**changes), source)


def remove_task(db, user, task_id, version, source="api"):
    task = owned(db, Task, task_id, user)
    # Queued first: deleting the task removes the deliveries that show it was notified.
    queue_sync(db, user.id, task.id, alarm=task.alert_style == "alarm")
    result = db.execute(delete(Task).where(Task.id == task_id, Task.user_id == user.id, Task.version == version))
    if result.rowcount != 1:
        raise HTTPException(409, "This task changed on another device. Refresh and try again.")
    remove_links(db, "task", task_id)
    record(db, user.id, task, "deleted", source, {"title": task.title, "completed": task.completed})
    released = release_goal_task(db, user.id, task.project_id, task_id)
    db.commit()
    events.publish(user.id, task_ref(task_id), "deleted")
    if released:
        events.publish(user.id, project_ref(task.project_id), "updated")


@api.delete("/tasks/{task_id}", status_code=204)
def delete_task(
    task_id: str,
    version: int = Query(ge=1),
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    remove_task(db, user, task_id, version, source)


def each_task(db, items, action):
    """Run an action per task. Each commits on its own, so one stale version or missing task doesn't stop the rest."""
    results = []
    for item in items:
        try:
            changed = action(item)
            results.append({"task_id": item.task_id, "ok": True, "version": getattr(changed, "version", None)})
        except HTTPException as error:
            db.rollback()
            results.append({"task_id": item.task_id, "ok": False, "status": error.status_code, "error": error.detail})
    done = sum(1 for result in results if result["ok"])
    return {"changed": done, "failed": len(results) - done, "results": results}


@api.patch("/tasks", response_model=BulkOut)
def edit_tasks(
    data: TaskBulkUpdate, user=Depends(authenticate), source=Depends(event_source), db: Session = Depends(get_db)
):
    """Apply one change to up to 100 tasks, as selecting several tasks in the apps does: complete or reopen,
    date, priority, project, space or labels. Each task needs the version from your last read and is changed on
    its own, exactly like PATCH /tasks/{id}. The response lists each outcome; a 409 for one task leaves the
    others changed."""
    changes = data.changes.model_dump(exclude_unset=True)
    return each_task(
        db, data.tasks, lambda item: mutate(db, user, item.task_id, TaskPatch(version=item.version, **changes), source)
    )


@api.post("/tasks/delete", response_model=BulkOut)
def delete_tasks(
    data: TaskBulkDelete, user=Depends(authenticate), source=Depends(event_source), db: Session = Depends(get_db)
):
    """Permanently delete up to 100 tasks, each with the version from your last read. Each is deleted on its own,
    exactly like DELETE /tasks/{id}, and the response lists each outcome."""
    return each_task(db, data.tasks, lambda item: remove_task(db, user, item.task_id, item.version, source))


def notification_preferences(db, user):
    return db.get(NotificationSettings, user.id) or NotificationSettings(
        user_id=user.id, summary_zone="UTC", time_sensitive_priority=1, followups={}
    )


def settings_out(row):
    states = {kind: followups.kind_state(row, kind) for kind in followups.TOGGLED}
    return NotificationSettingsOut(
        summary_time=row.summary_time,
        summary_zone=row.summary_zone,
        overdue_minutes=row.overdue_minutes,
        time_sensitive_priority=row.time_sensitive_priority,
        followups={
            kind: {"on": state["on"], "paused": bool(state["paused_at"]), "paused_at": state["paused_at"]}
            for kind, state in states.items()
        },
    )


@api.get("/notifications/settings", response_model=NotificationSettingsOut, tags=["Push"])
def notification_settings(user=Depends(authenticate), db: Session = Depends(get_db)):
    return settings_out(notification_preferences(db, user))


@api.put("/notifications/settings", response_model=NotificationSettingsOut, tags=["Push"])
def save_notification_settings(data: NotificationSettingsIn, user=Depends(authenticate), db: Session = Depends(get_db)):
    """summary_time is the daily check-in, which also gives the day's counts; null turns it off. Start checks,
    stuck and almost done are on by default. One pauses after 3 in a row go unanswered; send {"paused": false}
    for it to resume. checkin_time and followups.checkin are accepted and ignored."""
    row = notification_preferences(db, user)
    for name in ("summary_time", "summary_zone", "overdue_minutes", "time_sensitive_priority"):
        setattr(row, name, getattr(data, name))
    instant = now()
    for kind, change in data.followups.items():
        if kind not in followups.TOGGLED:
            continue
        if "on" in change.model_fields_set:
            followups.set_kind_state(row, kind, on=change.on)
        if change.paused is False and followups.kind_state(row, kind)["paused_at"]:
            followups.set_kind_state(row, kind, paused_at=None, resumed_at=followups.iso(instant), asked=False)
    row.updated_at = instant
    db.add(row)
    db.commit()
    return settings_out(row)


@api.get("/followups", response_model=list[FollowUpOut], tags=["Push"])
def list_followups(
    limit: int = Query(default=20, ge=1, le=100),
    space: Space | None = None,
    user=Depends(authenticate),
    db: Session = Depends(get_db),
):
    """Recent follow-ups, newest first, with whether and how each was answered. Check-ins have space "both"."""
    query = select(FollowUp).where(FollowUp.user_id == user.id, FollowUp.sent_at.is_not(None))
    if space:
        query = query.where(FollowUp.space.in_((space, "both")))
    return db.scalars(query.order_by(FollowUp.scheduled_for.desc()).limit(limit)).all()


@api.post("/followups/{followup_id}/answer", response_model=FollowUpAnswerOut, tags=["Push"])
def answer_followup(
    followup_id: str,
    data: FollowUpAnswerIn,
    user=Depends(authenticate),
    source=Depends(event_source),
    db: Session = Depends(get_db),
):
    """Answer a follow-up from its notification, without the task's version. done completes the task; not_today
    moves its due date to tomorrow, keeping the time, which counts as a push; started and opened only record the
    answer. Answering again does nothing more to a task that is already done."""
    row = owned(db, FollowUp, followup_id, user)
    allowed = followups.TASK_ANSWERS.get(data.answer)
    if allowed and (row.kind not in allowed or not row.task_id):
        raise HTTPException(422, f"A {row.kind} follow-up cannot be answered with {data.answer}")
    task = db.get(Task, row.task_id) if row.task_id else None
    # The first real answer stands: another device's copy of the notification cannot change it.
    if row.answer and row.answer != "opened":
        return {"followup": row, "task": task}
    if task and not task.completed and data.answer in ("done", "not_today"):
        changes = {"completed": True} if data.answer == "done" else {"due_date": followups.tomorrow(task, now())}
        for attempt in range(2):
            try:
                task = mutate(db, user, task.id, TaskPatch(version=task.version, **changes), source)
                break
            except HTTPException as error:
                # Changed on another device a moment ago: apply the answer to the newer copy once.
                if error.status_code != 409 or attempt:
                    raise
                task = db.get(Task, row.task_id)
                db.refresh(task)
                if task.completed:
                    break
    row = db.get(FollowUp, followup_id)
    row.answered_at = row.answered_at or now()
    if data.answer != "opened" or not row.answer:
        row.answer = data.answer
    db.commit()
    return {"followup": row, "task": task}


@api.get("/tokens", response_model=list[TokenOut])
def tokens(request: Request, user=Depends(authenticate), db: Session = Depends(get_db)):
    session_only(request)
    return db.scalars(select(Credential).where(Credential.user_id == user.id, Credential.kind == "api")).all()


@api.post("/tokens", status_code=201)
def create_token(data: TokenIn, request: Request, user=Depends(authenticate), db: Session = Depends(get_db)):
    session_only(request)
    token, credential = issue(db, user, "api", data.name)
    return {**TokenOut.model_validate(credential).model_dump(), "token": token}


@api.delete("/tokens/{token_id}", status_code=204)
def delete_token(token_id: str, request: Request, user=Depends(authenticate), db: Session = Depends(get_db)):
    session_only(request)
    token = owned(db, Credential, token_id, user)
    if token.kind != "api":
        raise HTTPException(404)
    db.delete(token)
    db.commit()


@api.get("/sessions", response_model=list[SessionOut])
def sessions(request: Request, user=Depends(authenticate), db: Session = Depends(get_db)):
    session_only(request)
    rows = db.scalars(
        select(Credential)
        .where(Credential.user_id == user.id, Credential.kind.notin_(DELEGATED_KINDS), Credential.expires_at > now())
        .order_by(Credential.created_at.desc())
    )
    return [
        SessionOut(
            id=row.id,
            kind=row.kind,
            created_at=row.created_at,
            expires_at=row.expires_at,
            current=row.id == request.state.credential.id,
        )
        for row in rows
    ]


@api.delete("/sessions/{session_id}", status_code=204)
def delete_session(session_id: str, request: Request, user=Depends(authenticate), db: Session = Depends(get_db)):
    session_only(request)
    session = owned(db, Credential, session_id, user)
    if session.kind in DELEGATED_KINDS:
        raise HTTPException(404)
    if session.id == request.state.credential.id:
        raise HTTPException(422, "Use Sign out to end the session on this device.")
    db.delete(session)
    db.commit()


app.include_router(push_router)
app.include_router(quick_router)
app.include_router(links_router)
app.include_router(agent_router)
app.include_router(voice_router)
app.include_router(progress_router)
# Before the workspace routes, so /tasks/stuck is not read as a task id.
app.include_router(planning_router)
app.include_router(conversations_router)
app.include_router(api)
app.include_router(contract_api)
app.include_router(contract_router)
app.mount("/mcp", http_app(settings.public_url))
static = Path(settings.static_directory).resolve()


@app.get("/{path:path}", include_in_schema=False)
def frontend(path: str, request: Request):
    if path.startswith(("api/", "auth/")) or "\x00" in path:
        raise HTTPException(404)
    requested = (static / path).resolve()
    # Vite fingerprints everything in assets/, so those can be cached for good. Everything else keeps its name
    # (index.html, embed.js, sw.js) and must revalidate.
    immutable = {"Cache-Control": "public, max-age=31536000, immutable"}
    fresh = {"Cache-Control": "no-cache"}
    if requested.is_relative_to(static) and requested.is_file():
        return FileResponse(requested, headers=immutable if path.startswith("assets/") else fresh)
    if path.startswith("assets/"):
        # An HTML fallback here would be blocked as a script, leaving stale pages blank after a deploy.
        raise HTTPException(404)
    if path and requested.is_relative_to(static) and (requested / "index.html").is_file():
        # A page of its own, such as the API reference at /docs/. Its asset URLs are relative, so it needs the slash.
        if not path.endswith("/"):
            return RedirectResponse(request.url.path + "/", 308)
        return FileResponse(requested / "index.html", headers=fresh)
    if (static / "index.html").exists():
        return FileResponse(static / "index.html", headers=fresh)
    raise HTTPException(404, "Build the web app or start the Vite development server")
