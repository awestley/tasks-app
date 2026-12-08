"""Deep think conversations, with a fake model. The fake MCP server calls the real API in process with the turn's
own credential, so changes, events and undo run through the same code as in use. No network and no API key."""

import asyncio
import json
import os
import threading
import time
from contextlib import asynccontextmanager
from datetime import date, timedelta
from types import SimpleNamespace

import httpx
import pytest
from mcp.types import CallToolResult, ListToolsResult, TextContent, Tool, ToolAnnotations
from sqlalchemy import create_engine, event, select, update
from sqlalchemy.orm import sessionmaker

from tasks import agent, conversations
from tasks.auth import issue
from tasks.config import settings
from tasks.db import Base, Conversation, Credential, Task, User, get_db, now
from tasks.main import app, rate_windows


def tool(name, destructive=False, read_only=False):
    return Tool(
        name=name,
        description=name,
        inputSchema={"type": "object"},
        annotations=ToolAnnotations(destructiveHint=destructive, readOnlyHint=read_only),
    )


TOOLS = [
    tool("get_task", read_only=True),
    tool("get_planning_context", read_only=True),
    tool("update_task"),
    tool("update_tasks"),
    tool("complete_task"),
    tool("snooze_task"),
    tool("set_next_step"),
    tool("delete_task", destructive=True),
    # Never offered in a conversation.
    tool("apply_plan"),
    tool("create_project"),
    tool("delete_project", destructive=True),
]


class ApiSession:
    """The app's MCP tools, reduced to the REST calls they make."""

    def __init__(self, token):
        self.token = token
        self.calls = []

    async def list_tools(self):
        return ListToolsResult(tools=TOOLS)

    async def call_tool(self, name, arguments):
        self.calls.append((name, arguments))
        task = str(arguments.get("task_id")).removeprefix("pc://tasks/task/")
        routes = {
            "get_task": ("GET", f"/api/v1/tasks/{task}", None),
            "update_task": (
                "PATCH",
                f"/api/v1/tasks/{task}",
                {**arguments.get("changes", {}), "version": arguments.get("version")},
            ),
            "update_tasks": (
                "PATCH",
                "/api/v1/tasks",
                {"tasks": arguments.get("tasks"), "changes": arguments.get("changes")},
            ),
            "complete_task": ("POST", f"/api/v1/tasks/{task}/complete", {"version": arguments.get("version")}),
            "snooze_task": ("POST", f"/api/v1/tasks/{task}/snooze", {"minutes": arguments.get("minutes")}),
            "set_next_step": (
                "POST",
                f"/api/v1/tasks/{task}/next-step",
                {k: v for k, v in arguments.items() if k == "cue"},
            ),
            "delete_task": ("DELETE", f"/api/v1/tasks/{task}?version={arguments.get('version')}", None),
        }
        if name not in routes:
            return CallToolResult(content=[TextContent(type="text", text="{}")], isError=False)
        method, path, body = routes[name]
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://tasks.internal") as http:
            response = await http.request(method, path, json=body, headers={"Authorization": "Bearer " + self.token})
        return CallToolResult(
            content=[TextContent(type="text", text=response.text)], isError=response.status_code >= 400
        )


class FakeRunner:
    """Calls the planned tools in order, as the model would. A step's arguments may be a function, called when the
    step runs, so it can read the task's current version."""

    def __init__(self, tools, plan, text="", stop_reason="end_turn"):
        self.tools = {t.name: t for t in tools}
        self.plan, self.text, self.stop_reason = plan, text, stop_reason
        self.closed = False
        self.results = []

    async def close(self):
        self.closed = True

    async def until_done(self):
        for name, arguments in self.plan:
            if self.closed:
                break
            arguments = arguments() if callable(arguments) else arguments
            try:
                self.results.append((name, await self.tools[name].call(arguments)))
            except Exception as error:  # A tool error goes back to the model, as in the SDK.
                self.results.append((name, error))
        content = [SimpleNamespace(type="text", text=self.text)] if self.text else []
        return SimpleNamespace(content=content, stop_reason="tool_use" if self.closed else self.stop_reason)


@pytest.fixture
def workspace(application_client, tmp_path):
    """A workspace in a database file, so the turn running in the background and the test's own requests use
    separate connections, as they do in use. The shared in-memory database has one connection for every thread."""
    test_url = os.getenv("TEST_DATABASE_URL")
    if test_url:
        engine = create_engine(test_url)
        Base.metadata.drop_all(engine)
    else:
        engine = create_engine(f"sqlite:///{tmp_path / 'conversations.db'}", connect_args={"check_same_thread": False})

        @event.listens_for(engine, "connect")
        def setup(connection, _):
            connection.execute("PRAGMA foreign_keys=ON")
            connection.execute("PRAGMA busy_timeout=5000")

    Base.metadata.create_all(engine)
    session = sessionmaker(engine, expire_on_commit=False)
    with session() as db:
        first = User(apple_sub="owner", name="Owner", email="owner@example.test")
        second = User(apple_sub="other", name="Other", email="other@example.test")
        db.add_all([first, second])
        db.commit()
        owner_token, _ = issue(db, first, "native")
        other_token, _ = issue(db, second, "native")

    def override():
        with session() as db:
            yield db

    app.dependency_overrides[get_db] = override
    rate_windows.clear()
    client = application_client
    client.cookies.clear()
    client.headers["Authorization"] = "Bearer " + owner_token
    yield client, {"Authorization": "Bearer " + other_token}, session
    app.dependency_overrides.clear()
    engine.dispose()


@pytest.fixture
def client(workspace):
    return workspace[0]


@pytest.fixture
def harness(workspace, monkeypatch):
    client, other, session = workspace
    monkeypatch.setattr(settings, "anthropic_api_key", "test-key")
    monkeypatch.setattr(agent, "SessionLocal", session)
    monkeypatch.setattr(conversations, "SessionLocal", session)
    state = SimpleNamespace(turns=[], requests=[], runners=[], sessions=[])

    @asynccontextmanager
    async def sessions(token):
        api = ApiSession(token)
        state.sessions.append(api)
        yield [("tasks", api), ("notebook", ApiSession(token))]

    def tool_runner(**request):
        state.requests.append(request)
        plan, text = state.turns.pop(0) if state.turns else ([], "")
        runner = FakeRunner(request["tools"], plan, text)
        state.runners.append(runner)
        return runner

    monkeypatch.setattr(agent, "open_sessions", sessions)
    fake = SimpleNamespace(beta=SimpleNamespace(messages=SimpleNamespace(tool_runner=tool_runner)))
    monkeypatch.setattr(agent, "client", lambda: fake)
    # Until planning is always on, the plan routes need phase 1.
    assert client.put("/api/v1/planning/settings", json={"phase": 3}).status_code == 200
    return SimpleNamespace(client=client, other=other, session=session, state=state)


def reply(text, **fields):
    return ("reply", {"text": text, **fields})


def wait(client, conversation_id):
    for _ in range(300):
        found = client.get(f"/api/v1/conversations/{conversation_id}").json()
        if found["status"] != "thinking":
            return found
        time.sleep(0.02)
    raise AssertionError("turn did not finish")


def send(harness, conversation_id, text, plan, final_text=""):
    harness.state.turns.append((plan, final_text))
    response = harness.client.post(f"/api/v1/conversations/{conversation_id}/messages", json={"text": text})
    assert response.status_code == 202, response.text
    assert response.json()["status"] == "thinking"
    return wait(harness.client, conversation_id)


def task(client, **fields):
    response = client.post("/api/v1/tasks", json={"title": "Email the landlord", **fields})
    assert response.status_code == 201, response.text
    return response.json()


def version_of(harness, task_id):
    """Read inside a turn, where the test client cannot be called."""
    with harness.session() as db:
        return db.scalar(select(Task.version).where(Task.id == task_id))


def current(client, task_id):
    return client.get(f"/api/v1/tasks/{task_id}").json()


def test_plan_conversation_from_a_project(harness):
    client, state = harness.client, harness.state
    project = client.post("/api/v1/projects", json={"name": "Taxes 2026", "space": "work"}).json()
    state.turns.append(
        (
            [
                ("get_planning_context", {"project_id": project["id"]}),
                reply("What will be true when this is finished?", stage="done"),
            ],
            "",
        )
    )
    started = client.post("/api/v1/conversations", json={"kind": "plan", "project_id": project["id"]})
    assert started.status_code == 201, started.text
    assert started.json()["status"] == "thinking"
    found = wait(client, started.json()["id"])
    assert found["status"] == "your_turn"
    assert (found["title"], found["space"], found["project_id"], found["stage"]) == (
        "Taxes 2026",
        "work",
        project["id"],
        "done",
    )
    assert [m["text"] for m in found["messages"]] == ["What will be true when this is finished?"]

    request = state.requests[0]
    assert request["model"] == settings.agent_model
    assert project["id"] in request["messages"][0]["content"]
    assert "Start the conversation." in request["messages"][0]["content"]
    offered = sorted(t.name for t in request["tools"])
    assert offered == sorted(
        [
            "get_task",
            "get_planning_context",
            "update_task",
            "update_tasks",
            "complete_task",
            "snooze_task",
            "set_next_step",
            "delete_task",
            "reply",
            "propose_plan",
            "set_goal_state",
        ]
    )
    assert "apply_plan" not in offered and "create_project" not in offered
    # The turn's credential is gone afterwards.
    with harness.session() as db:
        assert not db.scalars(select(Credential).where(Credential.kind == "agent")).all()

    # Opening it again resumes the same conversation.
    again = client.post("/api/v1/conversations", json={"kind": "plan", "project_id": project["id"]})
    assert again.status_code == 200 and again.json()["id"] == found["id"]

    # The confidence question shows a scale instead of chips, and the plan reaches the Plan column as a draft.
    items = [
        {"id": "final", "kind": "final", "title": "Submit the tax return"},
        {
            "id": "s1",
            "kind": "step",
            "title": "List the missing documents",
            "cue": "After lunch, then I list them",
            "effort_minutes": 20,
        },
        {"id": "s2", "kind": "step", "title": "Email the accountant"},
        {"id": "m1", "kind": "milestone", "title": "File"},
    ]
    found = send(
        harness,
        found["id"],
        "The return is submitted",
        [
            ("propose_plan", {"outcome": "The return is submitted", "items": items}),
            reply("How confident are you, 0 to 10?", scale=True, choices=["ignored"], stage="why"),
        ],
    )
    latest = found["messages"][-1]
    assert latest["scale"] == {"min": 0, "max": 10} and latest["choices"] == []
    assert found["stage"] == "why" and found["draft_id"]
    draft = client.get(f"/api/v1/plans/{found['draft_id']}").json()
    assert [i["title"] for i in draft["items"]][:2] == ["Submit the tax return", "List the missing documents"]
    assert draft["project_id"] == project["id"] and draft["kind"] == "deep_think"

    # Updating the plan replaces the same draft rather than starting another.
    items[2]["title"] = "Call the accountant"
    found = send(harness, found["id"], "7", [("propose_plan", {"items": items}), reply("Ready.", stage="review")])
    assert found["draft_id"] == draft["id"]
    assert client.get(f"/api/v1/plans/{draft['id']}").json()["items"][2]["title"] == "Call the accountant"
    # The model saw the earlier turns as text, the scale, and the Plan column as it is now.
    sent = state.requests[-1]["messages"]
    assert sent[-1]["role"] == "user" and sent[-1]["content"].startswith("7")
    assert "[0 to 10 scale]" in sent[-2]["content"]
    assert "Call the accountant" not in sent[-1]["content"] and "Email the accountant" in sent[-1]["content"]

    # Adding the plan writes it and leaves a closing message in the conversation.
    applied = client.post(
        f"/api/v1/plans/{draft['id']}/apply",
        json={"decisions": [{"item_id": i["id"], "decision": "accept"} for i in items], "next_item_id": "s1"},
    )
    assert applied.status_code == 200, applied.text
    found = client.get(f"/api/v1/conversations/{found['id']}").json()
    assert found["messages"][-1]["text"] == "Added 3 tasks to Taxes 2026. Next: List the missing documents."
    assert found["status"] == "your_turn" and found["messages"][-1]["choices"] == []


def test_plan_from_a_task_moves_the_task_into_the_new_goal(harness):
    client = harness.client
    original = task(client, title="Do taxes", space="work")
    harness.state.turns.append(([reply("What will be true when this is finished?")], ""))
    started = client.post("/api/v1/conversations", json={"kind": "plan", "task_id": original["id"]}).json()
    found = wait(client, started["id"])
    assert (found["task_id"], found["project_id"], found["space"]) == (original["id"], None, "work")
    assert "set_goal_state" not in [t.name for t in harness.state.requests[0]["tools"]]
    # Without a final item, the task itself is the final task.
    found = send(
        harness,
        found["id"],
        "Filed",
        [
            ("propose_plan", {"items": [{"id": "a", "kind": "step", "title": "Find last year's return"}]}),
            reply("Ready."),
        ],
    )
    draft = client.get(f"/api/v1/plans/{found['draft_id']}").json()
    assert draft["task_id"] == original["id"] and draft["name"] == "Do taxes" and draft["space"] == "work"
    assert [(i["id"], i["kind"], i["title"]) for i in draft["items"]][0] == ("task", "final", "Do taxes")
    applied = client.post(
        f"/api/v1/plans/{draft['id']}/apply",
        json={"decisions": [{"item_id": "task", "decision": "accept"}, {"item_id": "a", "decision": "accept"}]},
    ).json()
    goal = applied["project"]
    assert goal["name"] == "Do taxes" and goal["state"] == "active" and goal["space"] == "work"
    assert goal["final_task_id"] == original["id"]
    assert current(client, original["id"])["project_id"] == goal["id"]
    assert [t["title"] for t in applied["created"]] == ["Find last year's return"]
    assert client.get(f"/api/v1/conversations/{found['id']}").json()["project_id"] == goal["id"]


def test_renamed_task_item_becomes_a_new_task(harness):
    client = harness.client
    original = task(client, title="Do taxes")
    harness.state.turns.append(([reply("Done when?")], ""))
    conversation = wait(
        client, client.post("/api/v1/conversations", json={"kind": "plan", "task_id": original["id"]}).json()["id"]
    )
    found = send(
        harness,
        conversation["id"],
        "x",
        [("propose_plan", {"items": [{"id": "task", "kind": "final", "title": "Do taxes"}]}), reply("Ready.")],
    )
    applied = client.post(
        f"/api/v1/plans/{found['draft_id']}/apply",
        json={"decisions": [{"item_id": "task", "decision": "edit", "changes": {"title": "Submit the return"}}]},
    ).json()
    assert applied["project"]["final_task_id"] != original["id"]
    assert current(client, original["id"])["project_id"] is None


def test_unstick_opens_with_its_question_and_splits_onto_the_task(harness):
    client = harness.client
    project = client.post("/api/v1/projects", json={"name": "Home"}).json()
    stuck = task(client, title="Sort the garage", project_id=project["id"], due_date="2026-12-01")
    client.post(f"/api/v1/tasks/{stuck['id']}/next-step", json={})
    with harness.session() as db:
        db.execute(update(Task).where(Task.id == stuck["id"]).values(push_count=3))
        db.commit()
    started = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": stuck["id"]})
    assert started.status_code == 201
    found = started.json()
    assert found["status"] == "your_turn" and found["stage"] is None
    assert found["messages"][0]["text"] == "This has moved 3 times. What's the hard part?"
    assert found["messages"][0]["choices"] == [
        "It's too big",
        "Not sure what to say",
        "It could take forever",
        "I just don't want to",
    ]
    assert not harness.state.requests  # No model call to open it.
    steps = [
        {"id": "1", "title": "Clear one shelf", "effort_minutes": 10},
        {"id": "2", "title": "Take boxes to the tip"},
    ]
    found = send(harness, found["id"], "It's too big", [("propose_plan", {"items": steps}), reply("Check the Plan.")])
    # The quick replies are gone once answered.
    assert all(m["choices"] == [] for m in found["messages"][:-1])
    draft = client.get(f"/api/v1/plans/{found['draft_id']}").json()
    assert draft["kind"] == "unstick" and draft["task_id"] == stuck["id"]
    applied = client.post(
        f"/api/v1/plans/{draft['id']}/apply",
        json={"decisions": [{"item_id": "1", "decision": "accept"}, {"item_id": "2", "decision": "accept"}]},
    )
    assert applied.status_code == 200, applied.text
    created = applied.json()["created"]
    assert [t["id"] for t in created][0] == stuck["id"]
    first = current(client, stuck["id"])
    assert (first["title"], first["effort_minutes"], first["push_count"], first["due_date"]) == (
        "Clear one shelf",
        10,
        0,
        "2026-12-01",
    )
    assert created[1]["project_id"] == project["id"] and created[1]["title"] == "Take boxes to the tip"
    assert client.get(f"/api/v1/projects/{project['id']}").json()["next_task_id"] == stuck["id"]
    assert (
        client.get(f"/api/v1/conversations/{found['id']}").json()["messages"][-1]["text"]
        == "Split into 2 steps. Next: Clear one shelf."
    )


def test_a_split_in_inbox_makes_no_project(harness):
    client = harness.client
    stuck = task(client, title="Reply to Sam")
    found = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": stuck["id"]}).json()
    assert found["messages"][0]["text"] == "What's the hard part?"
    found = send(
        harness,
        found["id"],
        "big",
        [
            (
                "propose_plan",
                {"items": [{"id": "1", "title": "Open the thread"}, {"id": "2", "title": "Write two lines"}]},
            ),
            reply("Plan ready."),
        ],
    )
    projects = len(client.get("/api/v1/projects").json())
    applied = client.post(
        f"/api/v1/plans/{found['draft_id']}/apply",
        json={"decisions": [{"item_id": "1", "decision": "accept"}, {"item_id": "2", "decision": "accept"}]},
    ).json()
    assert applied["project"] is None and len(client.get("/api/v1/projects").json()) == projects
    assert [t["project_id"] for t in applied["created"]] == [None, None]
    # A split has steps only.
    found = send(
        harness,
        found["id"],
        "again",
        [("propose_plan", {"items": [{"id": "f", "kind": "final", "title": "Done"}]}), reply("x")],
    )
    assert isinstance(harness.state.runners[-1].results[0][1], Exception)


def test_direct_changes_are_listed_and_undone(harness):
    client = harness.client
    project = client.post("/api/v1/projects", json={"name": "Home"}).json()
    item = task(client, due_date=date.today().isoformat(), project_id=project["id"], labels=["home"])
    found = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": item["id"]}).json()
    tomorrow = (date.today() + timedelta(days=1)).isoformat()

    def move():
        version = version_of(harness, item["id"])
        return {
            "task_id": item["id"],
            "version": version,
            "changes": {"due_date": tomorrow, "cue": "After lunch, I write it", "labels": ["home", "waiting"]},
        }

    found = send(
        harness,
        found["id"],
        "I just don't want to",
        [
            ("update_task", move),
            ("set_next_step", {"task_id": item["id"]}),
            reply("Done. Anything else?", choices=["No", "Yes"]),
        ],
    )
    changes = found["messages"][-1]["changes"]
    assert len(changes) == 2
    assert changes[0]["summary"] == (
        "moved Email the landlord to tomorrow, set the cue for it: After lunch, I write it, "
        "added the label waiting to it"
    )
    assert changes[1]["summary"] == "made Email the landlord the next step"
    assert found["messages"][-1]["choices"] == ["No", "Yes"]
    moved = current(client, item["id"])
    assert (moved["due_date"], moved["cue"], moved["push_count"]) == (tomorrow, "After lunch, I write it", 1)

    undone = client.post(f"/api/v1/conversations/{found['id']}/changes/{changes[0]['id']}/undo")
    assert undone.status_code == 200, undone.text
    assert undone.json()["messages"][-1]["changes"][0]["undone"] is True
    back = current(client, item["id"])
    assert (back["due_date"], back["cue"], back["labels"]) == (item["due_date"], None, ["home"])
    # Twice changes nothing.
    assert client.post(f"/api/v1/conversations/{found['id']}/changes/{changes[0]['id']}/undo").status_code == 200
    client.post(f"/api/v1/conversations/{found['id']}/changes/{changes[1]['id']}/undo")
    assert client.get(f"/api/v1/projects/{project['id']}").json()["next_task_id"] is None
    # The model hears what changed and what was undone.
    found = send(harness, found["id"], "ok", [reply("Fine.")])
    assert "(undone by the user)" in harness.state.requests[-1]["messages"][-2]["content"]


def test_undo_is_refused_after_a_later_edit_and_restores_completion(harness):
    client = harness.client
    item = task(client, due_date="2026-12-10", recurrence="weekly")
    harness.state.turns.append(
        ([reply("Anything to move?", choices=["All good", "Move something", "Something's stuck"])], "")
    )
    found = wait(client, client.post("/api/v1/conversations", json={"kind": "checkin"}).json()["id"])
    found = send(
        harness,
        found["id"],
        "I did it",
        [
            ("complete_task", lambda: {"task_id": item["id"], "version": version_of(harness, item["id"])}),
            reply("Marked done."),
        ],
    )
    change = found["messages"][-1]["changes"][0]
    assert change["summary"] == "completed Email the landlord"
    successor = current(client, item["id"])["successor_id"]
    assert successor
    client.post(f"/api/v1/conversations/{found['id']}/changes/{change['id']}/undo")
    assert current(client, item["id"])["completed"] is False
    assert client.get(f"/api/v1/tasks/{successor}").status_code == 404

    found = send(
        harness,
        found["id"],
        "move it",
        [
            (
                "update_task",
                lambda: {
                    "task_id": item["id"],
                    "version": version_of(harness, item["id"]),
                    "changes": {"priority": 1},
                },
            ),
            reply("Moved."),
        ],
    )
    change = found["messages"][-1]["changes"][0]
    client.patch(f"/api/v1/tasks/{item['id']}", json={"priority": 2, "version": version_of(harness, item["id"])})
    refused = client.post(f"/api/v1/conversations/{found['id']}/changes/{change['id']}/undo")
    assert refused.status_code == 409


def test_delete_needs_a_one_word_confirm_and_can_be_undone(harness):
    client = harness.client
    item = task(client, description="Ask about the boiler", priority=2)
    found = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": item["id"]}).json()
    delete = lambda: {"task_id": item["id"], "version": version_of(harness, item["id"])}  # noqa: E731
    found = send(
        harness,
        found["id"],
        "delete it",
        [("delete_task", delete), reply("Delete Email the landlord? Reply yes.", choices=["Yes", "No"])],
    )
    assert isinstance(harness.state.runners[-1].results[0][1], Exception)
    assert client.get(f"/api/v1/tasks/{item['id']}").status_code == 200
    found = send(harness, found["id"], "Yes.", [("delete_task", delete), reply("Deleted.")])
    assert client.get(f"/api/v1/tasks/{item['id']}").status_code == 404
    change = found["messages"][-1]["changes"][0]
    assert change["summary"] == "deleted Email the landlord"
    client.post(f"/api/v1/conversations/{found['id']}/changes/{change['id']}/undo")
    back = current(client, item["id"])
    assert (back["title"], back["description"], back["priority"]) == ("Email the landlord", "Ask about the boiler", 2)


def test_goal_state_change_is_recorded(harness):
    client = harness.client
    project = client.post("/api/v1/projects", json={"name": "Learn Portuguese", "state": "active"}).json()
    harness.state.turns.append(([("set_goal_state", {"state": "someday"}), reply("Moved to someday.")], ""))
    found = wait(
        client, client.post("/api/v1/conversations", json={"kind": "plan", "project_id": project["id"]}).json()["id"]
    )
    change = found["messages"][-1]["changes"][0]
    assert change["summary"] == "moved Learn Portuguese to someday"
    assert client.get(f"/api/v1/projects/{project['id']}").json()["state"] == "someday"
    client.post(f"/api/v1/conversations/{found['id']}/changes/{change['id']}/undo")
    assert client.get(f"/api/v1/projects/{project['id']}").json()["state"] == "active"


def test_one_turn_at_a_time_close_and_ownership(harness, monkeypatch):
    client = harness.client
    item = task(client)
    found = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": item["id"]}).json()
    gate = threading.Event()
    original = conversations.think

    async def slow(conversation_id):
        while not gate.is_set():
            await asyncio.sleep(0.01)
        await original(conversation_id)

    monkeypatch.setattr(conversations, "think", slow)
    harness.state.turns.append(([reply("ok")], ""))
    assert client.post(f"/api/v1/conversations/{found['id']}/messages", json={"text": "hi"}).status_code == 202
    assert client.post(f"/api/v1/conversations/{found['id']}/messages", json={"text": "again"}).status_code == 409
    assert client.get(f"/api/v1/conversations/{found['id']}", headers=harness.other).status_code == 404
    assert client.post(f"/api/v1/conversations/{found['id']}/close", headers=harness.other).status_code == 404
    closed = client.post(f"/api/v1/conversations/{found['id']}/close").json()
    assert closed["status"] == "closed"
    gate.set()
    time.sleep(0.2)
    after = client.get(f"/api/v1/conversations/{found['id']}").json()
    # The turn still finishes, but the conversation stays closed.
    assert after["status"] == "closed" and after["messages"][-1]["text"] == "ok"
    assert client.post(f"/api/v1/conversations/{found['id']}/messages", json={"text": "x"}).status_code == 409
    # A closed conversation is not resumed.
    fresh = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": item["id"]})
    assert fresh.status_code == 201 and fresh.json()["id"] != found["id"]


def test_listing_and_targets(harness):
    client = harness.client
    work = task(client, title="Quarterly report", space="work")
    home = task(client, title="Call the plumber")
    a = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": work["id"]}).json()
    b = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": home["id"]}).json()
    harness.state.turns.append(([reply("Today: ...")], ""))
    c = wait(client, client.post("/api/v1/conversations", json={"kind": "checkin"}).json()["id"])
    client.post(f"/api/v1/conversations/{b['id']}/close")
    listed = client.get("/api/v1/conversations", params={"open": "true", "space": "work"}).json()
    assert {item["id"] for item in listed} == {a["id"], c["id"]}
    assert [item["id"] for item in client.get("/api/v1/conversations", params={"task_id": home["id"]}).json()] == [
        b["id"]
    ]
    assert client.get("/api/v1/conversations", headers=harness.other).json() == []
    lst = client.post("/api/v1/projects", json={"name": "Packing", "kind": "list"}).json()
    bad = [
        {"kind": "plan"},
        {"kind": "plan", "project_id": lst["id"]},
        {"kind": "unstick", "project_id": lst["id"]},
        {"kind": "checkin", "task_id": home["id"]},
    ]
    for body in bad:
        assert client.post("/api/v1/conversations", json=body).status_code == 422, body
    assert (
        client.post(
            "/api/v1/conversations", json={"kind": "unstick", "task_id": home["id"]}, headers=harness.other
        ).status_code
        == 404
    )
    # A stale check-in from an earlier day is closed and a new one starts.
    with harness.session() as db:
        db.execute(
            update(Conversation).where(Conversation.id == c["id"]).values(created_at=now() - timedelta(hours=13))
        )
        db.commit()
    harness.state.turns.append(([reply("Today: ...")], ""))
    d = client.post("/api/v1/conversations", json={"kind": "checkin"})
    assert d.status_code == 201
    wait(client, d.json()["id"])
    assert "The last check-in was" in harness.state.requests[-1]["messages"][0]["content"]
    assert client.get(f"/api/v1/conversations/{c['id']}").json()["status"] == "closed"


def test_failures_and_fallbacks(harness, monkeypatch):
    client = harness.client
    item = task(client)
    found = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": item["id"]}).json()
    # A plain text answer without the reply tool still reaches the user.
    found = send(harness, found["id"], "hm", [], final_text="What part is hard?")
    assert found["status"] == "your_turn" and found["messages"][-1]["text"] == "What part is hard?"

    @asynccontextmanager
    async def broken(token):
        raise ConnectionError("unreachable")
        yield

    monkeypatch.setattr(agent, "open_sessions", broken)
    found = send(harness, found["id"], "hello", [])
    assert found["status"] == "failed" and "ConnectionError" in found["error"]
    with harness.session() as db:
        assert not db.scalars(select(Credential).where(Credential.kind == "agent")).all()
    # A failed turn can be retried with a new message.
    monkeypatch.undo()
    assert client.post(f"/api/v1/conversations/{found['id']}/messages", json={"text": "again"}).status_code in (
        202,
        503,
    )


def test_restart_marks_thinking_turns_failed(harness):
    item = task(harness.client)
    found = harness.client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": item["id"]}).json()
    with harness.session() as db:
        db.execute(update(Conversation).where(Conversation.id == found["id"]).values(status="thinking"))
        db.commit()
    conversations.interrupted_turns()
    found = harness.client.get(f"/api/v1/conversations/{found['id']}").json()
    assert found["status"] == "failed" and found["error"] == "Interrupted by a server restart."


def test_unconfigured_assistant(client, monkeypatch):
    monkeypatch.setattr(settings, "anthropic_api_key", "")
    item = task(client)
    response = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": item["id"]})
    assert response.status_code == 503
    assert response.json()["detail"] == "Deep think needs the assistant set up on the server."


def test_summaries_name_days_and_times():
    zone = conversations.ZoneInfo("America/New_York")
    today = date(2026, 12, 8)
    assert conversations.day_name(today, today) == "today"
    assert conversations.day_name(date(2026, 12, 11), today) == "Friday"
    assert conversations.day_name(date(2026, 12, 25), today) == "Dec 25"
    assert conversations.day_name(date(2027, 1, 5), today) == "Jan 5, 2027"
    assert conversations.clock("15:30") == "3:30 PM" and conversations.clock("09:00") == "9 AM"
    assert zone.key == "America/New_York"
    assert json.dumps(conversations.plain([date(2026, 1, 2)])) == '["2026-01-02"]'


def test_ids_given_as_refs_are_recorded_and_still_need_a_confirm(harness):
    client = harness.client
    item = task(client)
    ref = "pc://tasks/task/" + item["id"]
    found = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": item["id"]}).json()
    found = send(
        harness,
        found["id"],
        "Move it",
        [
            ("delete_task", lambda: {"task_id": ref, "version": version_of(harness, item["id"])}),
            ("snooze_task", {"task_id": ref, "minutes": 60}),
            reply("Snoozed."),
        ],
    )
    assert isinstance(harness.state.runners[-1].results[0][1], Exception)
    assert client.get(f"/api/v1/tasks/{item['id']}").status_code == 200
    change = found["messages"][-1]["changes"][0]
    assert change["summary"].startswith("snoozed Email the landlord until ")
    client.post(f"/api/v1/conversations/{found['id']}/changes/{change['id']}/undo")
    assert current(client, item["id"])["snoozed_until"] is None


def test_proposing_again_after_adding_keeps_what_was_added(harness):
    client = harness.client
    project = client.post("/api/v1/projects", json={"name": "Taxes 2026"}).json()
    harness.state.turns.append(([reply("Done when?")], ""))
    found = wait(
        client, client.post("/api/v1/conversations", json={"kind": "plan", "project_id": project["id"]}).json()["id"]
    )
    items = [
        {"id": "final", "kind": "final", "title": "Submit the return"},
        {"id": "s1", "kind": "step", "title": "List the documents"},
    ]
    found = send(harness, found["id"], "x", [("propose_plan", {"items": items}), reply("Ready.")])
    accept = lambda ids: {"decisions": [{"item_id": i, "decision": "accept"} for i in ids]}  # noqa: E731
    assert client.post(f"/api/v1/plans/{found['draft_id']}/apply", json=accept(["final", "s1"])).status_code == 200
    items.append({"id": "s2", "kind": "step", "title": "Book the accountant"})
    found = send(harness, found["id"], "one more", [("propose_plan", {"items": items}), reply("Added a step.")])
    assert "already added" in str(harness.state.runners[-1].results[0][1])
    draft = client.get(f"/api/v1/plans/{found['draft_id']}").json()
    assert draft["status"] == "open" and [i["id"] for i in draft["items"]] == ["final", "s1", "s2"]
    assert client.post(f"/api/v1/plans/{draft['id']}/apply", json=accept(["s2"])).status_code == 200
    titles = sorted(t["title"] for t in client.get("/api/v1/tasks", params={"project_id": project["id"]}).json())
    assert titles == ["Book the accountant", "List the documents", "Submit the return"]


def test_splitting_a_final_task_keeps_it_and_a_retry_is_safe(harness):
    client = harness.client
    project = client.post("/api/v1/projects", json={"name": "Taxes"}).json()
    final = task(client, title="Submit the return", project_id=project["id"])
    client.patch(f"/api/v1/projects/{project['id']}", json={"final_task_id": final["id"]})
    found = client.post("/api/v1/conversations", json={"kind": "unstick", "task_id": final["id"]}).json()
    steps = [{"id": "1", "title": "Open the form"}, {"id": "2", "title": "Fill in page one"}]
    found = send(harness, found["id"], "big", [("propose_plan", {"items": steps}), reply("Plan ready.")])
    body = {"decisions": [{"item_id": "1", "decision": "accept"}, {"item_id": "2", "decision": "accept"}]}
    first = client.post(f"/api/v1/plans/{found['draft_id']}/apply", json=body).json()
    assert current(client, final["id"])["title"] == "Submit the return"
    assert [t["title"] for t in first["created"]] == ["Open the form", "Fill in page one"]
    goal = client.get(f"/api/v1/projects/{project['id']}").json()
    assert goal["final_task_id"] == final["id"] and goal["next_task_id"] == first["created"][0]["id"]
    again = client.post(f"/api/v1/plans/{found['draft_id']}/apply", json={"decisions": []})
    assert again.status_code == 200 and [t["id"] for t in again.json()["created"]] == [
        t["id"] for t in first["created"]
    ]
