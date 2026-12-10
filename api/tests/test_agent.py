"""The in-app agent, with a fake model and fake MCP servers. No network and no API key are used."""

import asyncio
import json
import time
from contextlib import asynccontextmanager
from datetime import date, timedelta
from types import SimpleNamespace

import pytest
from mcp.types import CallToolResult, ListToolsResult, TextContent, Tool, ToolAnnotations
from sqlalchemy import select

from tasks import agent
from tasks.config import settings
from tasks.db import Credential


class FakeSession:
    def __init__(self, tools, results=None):
        self.tools = tools
        self.results = results or {}
        self.calls = []

    async def list_tools(self):
        return ListToolsResult(tools=self.tools)

    async def call_tool(self, name, arguments):
        self.calls.append((name, arguments))
        value = self.results.get(name, {"ok": True})
        return CallToolResult(content=[TextContent(type="text", text=json.dumps(value))], isError=False)


def tool(name, destructive=False, read_only=False):
    return Tool(
        name=name,
        description=name,
        inputSchema={"type": "object", "properties": {"task_id": {"type": "string"}}},
        annotations=ToolAnnotations(destructiveHint=destructive, readOnlyHint=read_only),
    )


class FakeRunner:
    """Calls the named tools in order, as the model would, then ends with a summary."""

    def __init__(self, tools, plan, stop_reason="end_turn", delay=0):
        self.tools = {t.name: t for t in tools}
        self.plan, self.stop_reason, self.delay = plan, stop_reason, delay

    async def until_done(self):
        await asyncio.sleep(self.delay)
        for name, arguments in self.plan:
            await self.tools[name].call(arguments)
        text = SimpleNamespace(type="text", text="Added a checklist and linked the trip note.")
        return SimpleNamespace(content=[text], stop_reason=self.stop_reason)


@pytest.fixture
def harness(workspace, monkeypatch):
    client, other, session = workspace
    monkeypatch.setattr(settings, "anthropic_api_key", "test-key")
    monkeypatch.setattr(agent, "SessionLocal", session)
    tasks_server = FakeSession(
        [tool("get_task", read_only=True), tool("update_task"), tool("delete_task", destructive=True)]
    )
    notebook = FakeSession([tool("search_notes", read_only=True), tool("delete_note"), tool("get_task")])
    state = SimpleNamespace(plan=[], stop_reason="end_turn", delay=0, tokens=[], request=None)

    @asynccontextmanager
    async def sessions(token):
        state.tokens.append(token)
        yield [("tasks", tasks_server), ("notebook", notebook)]

    def tool_runner(**request):
        state.request = request
        return FakeRunner(request["tools"], state.plan, state.stop_reason, state.delay)

    monkeypatch.setattr(agent, "open_sessions", sessions)
    fake_client = SimpleNamespace(beta=SimpleNamespace(messages=SimpleNamespace(tool_runner=tool_runner)))
    monkeypatch.setattr(agent, "client", lambda: fake_client)
    return SimpleNamespace(client=client, other=other, session=session, state=state, tasks=tasks_server, notes=notebook)


def make(client):
    return client.post("/api/v1/tasks", json={"title": "Plan Lisbon trip"}).json()


def wait(client, run_id):
    for _ in range(200):
        run = client.get(f"/api/v1/agent-runs/{run_id}").json()
        if run["status"] not in agent.ACTIVE:
            return run
        time.sleep(0.02)
    raise AssertionError("run did not finish")


def test_run_records_actions_and_revokes_its_credential(harness):
    task = make(harness.client)
    harness.state.plan = [("get_task", {"task_id": task["id"]}), ("search_notes", {"task_id": "Lisbon"})]
    started = harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={"instruction": "Use my trip notes"})
    assert started.status_code == 202, started.text
    run = wait(harness.client, started.json()["id"])
    assert run["status"] == "done"
    assert run["summary"].startswith("Added a checklist")
    assert [(a["server"], a["tool"], a["ok"]) for a in run["actions"]] == [
        ("tasks", "get_task", True),
        ("notebook", "search_notes", True),
    ]
    request = harness.state.request
    assert request["model"] == settings.agent_model
    assert "Use my trip notes" in request["messages"][0]["content"]
    assert task["id"] in request["messages"][0]["content"]
    # Destructive and blocked tools are never offered, and a duplicate name keeps the first server's tool.
    assert sorted(t.name for t in request["tools"]) == ["get_task", "search_notes", "update_task"]
    with harness.session() as db:
        assert not db.scalars(select(Credential).where(Credential.kind == "agent")).all()
    assert harness.state.tokens and harness.state.tokens[0].startswith("tw_")
    listed = harness.client.get(f"/api/v1/tasks/{task['id']}/agent-runs").json()
    assert [item["id"] for item in listed] == [run["id"]]


def test_one_active_run_per_account_and_ownership(harness):
    task = make(harness.client)
    harness.state.delay = 0.3
    first = harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={})
    assert first.status_code == 202
    assert harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={}).status_code == 409
    assert harness.client.get(f"/api/v1/agent-runs/{first.json()['id']}", headers=harness.other).status_code == 404
    assert (
        harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={}, headers=harness.other).status_code == 404
    )
    wait(harness.client, first.json()["id"])


@pytest.mark.parametrize(
    ("stop_reason", "error"),
    [("refusal", "The model declined this request."), ("tool_use", "Stopped after the maximum number of steps.")],
)
def test_unfinished_runs_are_failures(harness, stop_reason, error):
    task = make(harness.client)
    harness.state.stop_reason = stop_reason
    run = wait(harness.client, harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={}).json()["id"])
    assert run["status"] == "failed" and run["error"] == error


def test_errors_are_recorded(harness, monkeypatch):
    task = make(harness.client)

    @asynccontextmanager
    async def broken(token):
        raise ConnectionError("unreachable")
        yield

    monkeypatch.setattr(agent, "open_sessions", broken)
    run = wait(harness.client, harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={}).json()["id"])
    assert run["status"] == "failed" and "ConnectionError" in run["error"]
    # Errors from inside MCP task groups are reported by their cause.
    assert agent.explain(agent.root_cause(ExceptionGroup("x", [ExceptionGroup("y", [TimeoutError()])]))) == (
        "Stopped after the time limit."
    )
    with harness.session() as db:
        assert not db.scalars(select(Credential).where(Credential.kind == "agent")).all()


def test_unconfigured_agent_is_unavailable(client, monkeypatch):
    monkeypatch.setattr(settings, "anthropic_api_key", "")
    assert client.get("/api/v1/agent").json() == {"available": False, "servers": []}
    task = make(client)
    assert client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={}).status_code == 503


def test_agent_credentials_cannot_manage_credentials(workspace):
    client, _, session = workspace
    from tasks.auth import issue
    from tasks.db import User

    with session() as db:
        owner = db.scalars(select(User).where(User.apple_sub == "owner")).one()
        token, _ = issue(db, owner, "agent", "Agent run")
    headers = {"Authorization": "Bearer " + token}
    assert client.get("/api/v1/tasks", headers=headers).status_code == 200
    assert client.get("/api/v1/tokens", headers=headers).status_code == 403
    assert client.post("/api/v1/tokens", json={"name": "x"}, headers=headers).status_code == 403
    assert all(item["kind"] != "agent" for item in client.get("/api/v1/sessions").json())


def test_the_summary_names_servers_that_could_not_be_reached(harness, monkeypatch):
    servers = [{"name": "notebook", "url": "https://n.test/mcp"}, {"name": "calendar", "url": "https://c.test/mcp"}]
    monkeypatch.setattr(settings, "agent_mcp_servers", json.dumps(servers))
    task = make(harness.client)
    run = wait(harness.client, harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={}).json()["id"])
    assert run["status"] == "done"
    assert run["summary"].endswith("\nCould not reach calendar.")
    assert "Could not be reached: calendar." in harness.state.request["messages"][0]["content"]


def test_server_list_is_validated(monkeypatch):
    monkeypatch.setattr(settings, "agent_mcp_servers", '[{"name": "notebook", "url": "https://n.test/mcp"}]')
    assert [s.name for s in agent.configured_servers()] == ["notebook"]
    monkeypatch.setattr(settings, "agent_mcp_servers", "not json")
    with pytest.raises(RuntimeError):
        agent.configured_servers()


def test_flesh_out_changes_only_its_own_task(harness):
    task, other = make(harness.client), make(harness.client)
    harness.tasks.tools += [
        tool("link_item"),
        tool("create_tasks"),
        tool("reopen_task"),
        tool("propose_plan"),
        tool("list_tasks", read_only=True),
    ]
    run = wait(harness.client, harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={}).json()["id"])
    assert run["status"] == "done"
    tools = {t.name: t for t in harness.state.request["tools"]}
    # Of this app's tools that change something, only those for the task itself are offered, even unblocked.
    assert sorted(tools) == ["get_task", "link_item", "list_tasks", "search_notes", "update_task"]

    async def attempt(name, arguments):
        try:
            await tools[name].call(arguments)
        except agent.ToolError as error:
            return str(error)

    assert task["id"] in asyncio.run(attempt("update_task", {"task_id": other["id"], "version": 1, "changes": {}}))
    assert asyncio.run(attempt("link_item", {"project_id": "p1", "ref": "pc://notes/note/n1"}))
    assert (
        asyncio.run(attempt("update_task", {"task_id": "pc://tasks/task/" + task["id"].upper(), "version": 1})) is None
    )
    for changes, undo in (({"completed": True}, False), ({"project_id": "p1"}, False), ({}, True)):
        arguments = {"task_id": task["id"], "version": 1, "changes": changes, "undo": undo}
        assert "does not complete" in asyncio.run(attempt("update_task", arguments))
    assert [name for name, _ in harness.tasks.calls] == ["update_task"]


def test_server_tokens_come_from_the_environment_or_the_env_file(tmp_path, monkeypatch):
    env_file = tmp_path / ".env"
    env_file.write_text("NOTEBOOK_TOKEN=from-file\n")
    monkeypatch.setitem(settings.model_config, "env_file", str(env_file))
    monkeypatch.delenv("NOTEBOOK_TOKEN", raising=False)
    assert agent.server_token("NOTEBOOK_TOKEN") == "from-file"
    assert agent.server_token("MISSING_TOKEN") == ""
    monkeypatch.setenv("NOTEBOOK_TOKEN", "from-env")
    assert agent.server_token("NOTEBOOK_TOKEN") == "from-env"
    monkeypatch.setitem(settings.model_config, "env_file", None)
    monkeypatch.delenv("NOTEBOOK_TOKEN")
    assert agent.server_token("NOTEBOOK_TOKEN") == ""


def test_an_unreachable_optional_server_is_skipped(monkeypatch):
    """The MCP HTTP client reports a refused connection or a 401 from a background task, by cancelling the task
    waiting on initialize. That must skip the server, not end the run."""
    import anyio

    @asynccontextmanager
    async def client(url, headers=None):
        async with anyio.create_task_group() as group:
            if "down" in url:

                async def fail():
                    raise ConnectionError("401 Unauthorized")

                group.start_soon(fail)
            yield url, None, None

    class Session:
        def __init__(self, read, write):
            self.url = read

        async def __aenter__(self):
            return self

        async def __aexit__(self, *_):
            return False

        async def initialize(self):
            await anyio.sleep(60 if "down" in self.url or "hangs" in self.url else 0)

        async def list_tools(self):
            await anyio.sleep(60 if "lists-slowly" in self.url else 0)
            return ListToolsResult(tools=[])

    monkeypatch.setattr(agent, "streamablehttp_client", client)
    monkeypatch.setattr(agent, "ClientSession", Session)
    servers = [
        {"name": "notebook", "url": "https://down.test/mcp"},
        {"name": "slow", "url": "https://hangs.test/mcp"},
        {"name": "lists", "url": "https://lists-slowly.test/mcp"},
        {"name": "other", "url": "https://up.test/mcp"},
    ]
    monkeypatch.setattr(settings, "agent_mcp_servers", json.dumps(servers))
    monkeypatch.setattr(settings, "agent_connect_timeout_seconds", 0.05)

    async def opened():
        async with agent.open_sessions("token") as sessions:
            return [(name, session.url) for name, session in sessions]

    assert asyncio.run(opened()) == [("tasks", settings.agent_tasks_url + "/mcp/"), ("other", "https://up.test/mcp")]
    # This app's own server is required.
    monkeypatch.setattr(settings, "agent_tasks_url", "https://down.test")
    with pytest.raises(agent.OwnServerUnavailable) as failure:
        asyncio.run(opened())
    assert isinstance(agent.root_cause(failure.value.__cause__), ConnectionError)
    assert agent.explain(failure.value).startswith("Could not open the connection to this app's own tools.")


# The Stuck action: read-only runs that end with a proposal the user accepts, edits or rejects.


def stuck_run(harness, task, mode, proposal, instruction=""):
    harness.state.plan = [("get_task", {"task_id": task["id"]}), ("propose", proposal)]
    started = harness.client.post(
        f"/api/v1/tasks/{task['id']}/agent-runs", json={"mode": mode, "instruction": instruction}
    )
    assert started.status_code == 202, started.text
    assert started.json()["mode"] == mode
    return wait(harness.client, started.json()["id"])


# A date still ahead, in every time zone, whenever the tests run.
SOON = (date.today() + timedelta(days=10)).isoformat()


def dated(client, **fields):
    body = {"title": "Send the NDA to Acme", "due_date": SOON, "due_time": "09:00", "priority": 2}
    return client.post("/api/v1/tasks", json={**body, **fields}).json()


SPLIT = {
    "hard_part": "Unclear which NDA version to send",
    "steps": [{"title": "Find the signed NDA template", "effort_minutes": 5}, {"title": "Email Sam the NDA"}],
    "cue": "After my first coffee, I open the templates folder",
}


def test_stuck_runs_only_read_and_end_with_a_pending_proposal(harness):
    task = dated(harness.client)
    run = stuck_run(harness, task, "split", SPLIT, instruction="It is the Acme one")
    assert run["status"] == "done" and run["proposal_status"] == "pending"
    assert run["proposal"]["steps"][1] == {"title": "Email Sam the NDA", "effort_minutes": None}
    assert run["proposal"]["cue"].startswith("After my first coffee")
    request = harness.state.request
    assert request["system"] == agent.UNSTICK
    assert "The user chose: split" in request["messages"][0]["content"]
    assert "It is the Acme one" in request["messages"][0]["content"]
    # Only read-only tools and the proposal tool are offered, so nothing changes before the user accepts.
    assert sorted(t.name for t in request["tools"]) == ["get_task", "propose", "search_notes"]
    assert harness.client.get(f"/api/v1/tasks/{task['id']}").json()["version"] == task["version"]
    # A Flesh out run has no proposal.
    assert harness.client.get("/api/v1/agent").json()["available"]


def test_accepting_a_split_puts_the_first_step_in_the_tasks_place(harness):
    project = harness.client.post("/api/v1/projects", json={"name": "Clients", "space": "work"}).json()
    task = dated(harness.client, project_id=project["id"], labels=["acme"])
    run = stuck_run(harness, task, "split", SPLIT)
    accepted = harness.client.post(f"/api/v1/agent-runs/{run['id']}/accept")
    assert accepted.status_code == 200, accepted.text
    body = accepted.json()
    assert body["run"]["proposal_status"] == "accepted"
    first, second = body["created"]
    assert first["title"] == "Find the signed NDA template" and first["effort_minutes"] == 5
    assert (first["due_date"], first["due_time"], first["priority"]) == (SOON, "09:00", 2)
    assert first["cue"] == SPLIT["cue"] and second["cue"] is None
    assert second["due_date"] is None
    assert all(item["project_id"] == project["id"] and item["space"] == "work" for item in body["created"])
    assert all(item["labels"] == ["acme"] for item in body["created"])
    assert body["task"]["due_date"] is None and body["task"]["title"] == task["title"]
    # Answered once only.
    assert harness.client.post(f"/api/v1/agent-runs/{run['id']}/accept").status_code == 409
    assert harness.client.post(f"/api/v1/agent-runs/{run['id']}/reject").status_code == 409


def test_an_overdue_tasks_first_step_starts_today(harness):
    task = dated(harness.client, due_date=(date.today() - timedelta(days=4)).isoformat(), time_zone="UTC")
    run = stuck_run(harness, task, "split", SPLIT)
    first, second = harness.client.post(f"/api/v1/agent-runs/{run['id']}/accept").json()["created"]
    assert first["due_date"] == agent_today("UTC") and first["due_time"] == "09:00"
    assert second["due_date"] is None


def agent_today(zone):
    from tasks.contract import local_today

    return local_today(zone).isoformat()


def test_accepting_with_edits_and_a_draft(harness):
    task = dated(harness.client, description="Mom asked about Sunday.")
    proposal = {"hard_part": "An awkward call", "draft": "Hi Mom, Sunday works. [time?]", "cue": "After dinner, I call"}
    run = stuck_run(harness, task, "draft", proposal)
    edited = {"draft": "Hi Mom, Sunday at 2 works.", "minutes": 3}
    body = harness.client.post(f"/api/v1/agent-runs/{run['id']}/accept", json=edited).json()
    assert body["task"]["description"] == "Mom asked about Sunday.\n\nDraft:\nHi Mom, Sunday at 2 works."
    assert body["task"]["cue"] == "After dinner, I call" and body["task"]["effort_minutes"] == 3
    assert body["task"]["due_date"] == SOON and body["created"] == []
    assert body["run"]["proposal"]["draft"] == "Hi Mom, Sunday at 2 works."


def test_time_limit_and_reject(harness):
    task = dated(harness.client)
    proposal = {"hard_part": "No set moment", "minutes": 10, "cue": "After lunch, I open the NDA"}
    run = stuck_run(harness, task, "time_limit", proposal)
    body = harness.client.post(f"/api/v1/agent-runs/{run['id']}/accept").json()
    assert (body["task"]["effort_minutes"], body["task"]["cue"]) == (10, "After lunch, I open the NDA")
    other = stuck_run(harness, task, "time_limit", proposal)
    assert harness.client.post(f"/api/v1/agent-runs/{other['id']}/accept", headers=harness.other).status_code == 404
    rejected = harness.client.post(f"/api/v1/agent-runs/{other['id']}/reject")
    assert rejected.json()["proposal_status"] == "rejected"
    assert harness.client.get(f"/api/v1/tasks/{task['id']}").json()["version"] == body["task"]["version"]
    assert harness.client.post(f"/api/v1/agent-runs/{other['id']}/accept").status_code == 409


def test_runs_without_a_proposal_fail_and_flesh_out_has_none(harness):
    task = make(harness.client)
    harness.state.plan = [("get_task", {"task_id": task["id"]})]
    run = wait(
        harness.client,
        harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={"mode": "split"}).json()["id"],
    )
    assert run["status"] == "failed" and run["error"] == "The agent finished without a proposal."
    flesh = wait(harness.client, harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={}).json()["id"])
    assert flesh["mode"] == "flesh_out" and flesh["proposal"] is None
    assert harness.client.post(f"/api/v1/agent-runs/{flesh['id']}/accept").status_code == 409
    assert harness.client.post(f"/api/v1/tasks/{task['id']}/agent-runs", json={"mode": "x"}).status_code == 422


def test_the_proposal_tool_checks_its_input():
    found = []
    propose = agent.proposal_tool("split", found)
    with pytest.raises(agent.ToolError):
        asyncio.run(propose.call({"hard_part": "x", "steps": [{"title": "Only one"}], "cue": "c"}))
    asyncio.run(propose.call(SPLIT))
    assert found[0]["steps"][0]["title"] == "Find the signed NDA template"
    with pytest.raises(agent.ToolError):
        asyncio.run(propose.call(SPLIT))


def test_a_deleted_task_closes_the_proposal_and_an_empty_cue_keeps_the_old_one(harness):
    task = dated(harness.client)
    proposal = {"hard_part": "No set moment", "minutes": 10, "cue": "After lunch, I open the NDA"}
    run = stuck_run(harness, task, "time_limit", proposal)
    current = harness.client.patch(
        f"/api/v1/tasks/{task['id']}", json={"version": task["version"], "cue": "Before standup, I start"}
    ).json()
    body = harness.client.post(f"/api/v1/agent-runs/{run['id']}/accept", json={"cue": ""}).json()
    assert body["task"]["cue"] == "Before standup, I start" and body["run"]["proposal_status"] == "accepted"
    other = stuck_run(harness, task, "time_limit", proposal)
    version = body["task"]["version"]
    assert harness.client.delete(f"/api/v1/tasks/{task['id']}?version={version}").status_code in (200, 204)
    gone = harness.client.post(f"/api/v1/agent-runs/{other['id']}/accept")
    assert gone.status_code == 409 and gone.json()["detail"] == "The task was deleted."
    assert harness.client.get(f"/api/v1/agent-runs/{other['id']}").json()["proposal_status"] == "rejected"
    assert current["cue"] == "Before standup, I start"


def test_a_failed_accept_leaves_the_proposal_pending(harness):
    task = dated(harness.client)
    run = stuck_run(harness, task, "draft", {"hard_part": "x", "draft": "Hi", "cue": "After lunch, I send it"})
    refused = harness.client.post(f"/api/v1/agent-runs/{run['id']}/accept", json={"draft": ""})
    assert refused.status_code == 422
    assert harness.client.get(f"/api/v1/agent-runs/{run['id']}").json()["proposal_status"] == "pending"
