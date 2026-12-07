"""Deep think: plan drafts, applying them a milestone at a time, the next step, stuck tasks and planning context,
over REST and over MCP."""

import pytest
from sqlalchemy import select
from test_mcp import mcp  # noqa: F401 (fixture)

from tasks.db import PlanDraft, PlanningSettings, Task, User


def turn_on(session, apple_sub="owner"):
    with session() as db:
        user = db.scalar(select(User).where(User.apple_sub == apple_sub))
        db.merge(PlanningSettings(user_id=user.id, phase=1))
        db.commit()


def push(session, task_id, count):
    with session() as db:
        db.get(Task, task_id).push_count = count
        db.commit()


@pytest.fixture
def planner(workspace):
    client, other, session = workspace
    turn_on(session)
    return client, other, session


def tax_plan(**extra):
    return {
        "name": "Taxes",
        "space": "work",
        "outcome": "The 2026 return is filed",
        "why": "No late fee this year",
        "confidence": 6,
        "obstacle": "I put off finding the documents",
        "assumptions": ["Estimates are guesses"],
        "items": [
            {"id": "final", "title": "Submit the tax return", "kind": "final"},
            {"id": "s1", "title": "List the missing documents", "cue": "After lunch Monday", "effort_minutes": 20},
            {"id": "s2", "title": "Email the accountant the list"},
            {"id": "s3", "title": "Fill in the income section", "milestone": "Draft the return"},
            {"id": "m2", "title": "Draft the return", "kind": "milestone"},
            {"id": "s4", "title": "Buy tax software"},
        ],
        **extra,
    }


def test_routes_are_off_until_phase_one(workspace):
    client, _, session = workspace
    assert client.post("/api/v1/plans", json=tax_plan()).status_code == 409
    assert client.get("/api/v1/planning/context").status_code == 409
    turn_on(session)
    assert client.get("/api/v1/planning/context").status_code == 200


def test_a_proposed_plan_changes_nothing_until_applied(planner):
    client, other, session = planner
    turn_on(session, "other")
    draft = client.post("/api/v1/plans", json=tax_plan()).json()
    assert draft["status"] == "open" and draft["project_id"] is None and draft["space"] == "work"
    assert {item["status"] for item in draft["items"]} == {"proposed"}
    assert client.get("/api/v1/tasks").json() == [] and client.get("/api/v1/projects").json() == []
    assert client.get(f"/api/v1/plans/{draft['id']}", headers=other).status_code == 404
    # Nothing is written for items the user has not decided on.
    untouched = client.post(f"/api/v1/plans/{draft['id']}/apply", json={}).json()
    assert untouched["created"] == [] and client.get("/api/v1/tasks").json() == []


def test_apply_writes_the_first_milestone_and_the_final_task(planner):
    client, _, _ = planner
    draft = client.post("/api/v1/plans", json=tax_plan()).json()
    decisions = [
        {"item_id": "final", "decision": "accept"},
        {"item_id": "s1", "decision": "accept"},
        {"item_id": "s2", "decision": "edit", "changes": {"title": "Email Sam the list"}},
        {"item_id": "s3", "decision": "accept"},
        {"item_id": "m2", "decision": "accept"},
        {"item_id": "s4", "decision": "reject"},
    ]
    applied = client.post(f"/api/v1/plans/{draft['id']}/apply", json={"decisions": decisions}).json()
    project = applied["project"]
    assert project["name"] == "Taxes" and project["space"] == "work"
    assert project["outcome"] == "The 2026 return is filed" and project["state"] == "active"
    titles = {task["title"]: task for task in applied["created"]}
    assert set(titles) == {"Submit the tax return", "List the missing documents", "Email Sam the list"}
    assert all(task["origin"] == draft["id"] and task["space"] == "work" for task in applied["created"])
    first = titles["List the missing documents"]
    assert first["cue"] == "After lunch Monday" and first["effort_minutes"] == 20
    assert project["final_task_id"] == titles["Submit the tax return"]["id"]
    assert project["next_task_id"] == first["id"] == applied["next_task_id"]
    assert applied["deferred"] == ["s3"]
    statuses = {item["id"]: item["status"] for item in applied["draft"]["items"]}
    assert statuses == {
        "final": "accepted",
        "s1": "accepted",
        "s2": "edited",
        "s3": "accepted",
        "m2": "accepted",
        "s4": "rejected",
    }
    assert applied["draft"]["status"] == "open" and applied["draft"]["project_id"] == project["id"]

    # The next milestone is written on request; the current next step stays while it is open.
    later = client.post(f"/api/v1/plans/{draft['id']}/apply", json={}).json()
    assert [task["title"] for task in later["created"]] == ["Fill in the income section"]
    assert later["next_task_id"] == first["id"] and later["deferred"] == []
    assert later["draft"]["status"] == "applied"
    # Applied items cannot be decided again.
    again = {"decisions": [{"item_id": "s1", "decision": "reject"}]}
    assert client.post(f"/api/v1/plans/{draft['id']}/apply", json=again).status_code == 422


def test_plan_rules(planner):
    client, _, _ = planner
    no_final = {**tax_plan(), "items": [{"title": "Start"}]}
    assert client.post("/api/v1/plans", json=no_final).status_code == 422
    two_finals = {**tax_plan(), "items": [{"title": "A", "kind": "final"}, {"title": "B", "kind": "final"}]}
    assert client.post("/api/v1/plans", json=two_finals).status_code == 422
    draft = client.post("/api/v1/plans", json=tax_plan()).json()
    accept = {"decisions": [{"item_id": "final", "decision": "accept"}]}
    project = client.post(f"/api/v1/plans/{draft['id']}/apply", json=accept).json()["project"]
    # An existing goal with an open final task cannot get a second one.
    second = {"project_id": project["id"], "items": [{"title": "Submit again", "kind": "final"}]}
    assert client.post("/api/v1/plans", json=second).status_code == 422
    steps = client.post("/api/v1/plans", json={"project_id": project["id"], "items": [{"title": "Find the W-2"}]})
    assert steps.status_code == 201 and steps.json()["space"] == "work"
    bad_next = {"decisions": [], "next_item_id": "missing"}
    assert client.post(f"/api/v1/plans/{steps.json()['id']}/apply", json=bad_next).status_code == 422
    # A retried propose with the same id returns the same draft.
    chosen = "6f1c2b8e-1d7a-4f5e-9a51-0c6d2b9e4a11"
    assert client.post("/api/v1/plans", json=tax_plan(id=chosen)).status_code == 201
    assert client.post("/api/v1/plans", json=tax_plan(id=chosen)).status_code == 200
    discarded = client.post(f"/api/v1/plans/{chosen}/discard").json()
    assert discarded["status"] == "discarded"
    assert client.post(f"/api/v1/plans/{chosen}/apply", json=accept).status_code == 409


def test_apply_is_safe_to_repeat_and_keeps_the_rules(planner):
    client, _, session = planner
    late = {**tax_plan(), "items": [{"title": "Submit", "kind": "final", "due_time": "09:00"}]}
    assert client.post("/api/v1/plans", json=late).status_code == 422
    items = [
        {"id": "b1", "title": "Later step", "milestone": "Later"},
        {"id": "a1", "title": "First step"},
        {"id": "m", "title": "Later", "kind": "milestone"},
        {"id": "f", "title": "Submit", "kind": "final"},
    ]
    draft = client.post("/api/v1/plans", json={**tax_plan(), "items": items}).json()
    decisions = [{"item_id": i, "decision": "accept"} for i in ("b1", "a1", "m", "f")]
    first = client.post(f"/api/v1/plans/{draft['id']}/apply", json={"decisions": decisions}).json()
    # Steps without a milestone come first, whatever their order in the plan.
    assert {t["title"] for t in first["created"]} == {"First step", "Submit"}
    # A crash after writing a task but before saving the draft: the retry finds the task instead of a duplicate.
    with session() as db:
        stored = db.get(PlanDraft, draft["id"])
        stored.items = [{**item, "task_id": None} if item["id"] == "a1" else item for item in stored.items]
        db.commit()
    retried = client.post(f"/api/v1/plans/{draft['id']}/apply", json={}).json()
    project_tasks = client.get(f"/api/v1/tasks?project_id={first['project']['id']}").json()
    assert sorted(t["title"] for t in project_tasks) == ["First step", "Submit"]
    assert retried["created"] == []
    later = client.post(f"/api/v1/plans/{draft['id']}/apply", json={}).json()
    assert [t["title"] for t in later["created"]] == ["Later step"]
    # An accepted milestone item is never written, so it does not keep the draft open.
    assert later["draft"]["status"] == "applied" and later["deferred"] == []

    # A second plan for the goal cannot add another open final task, even by editing an item into one.
    project_id = first["project"]["id"]
    extra = client.post("/api/v1/plans", json={"project_id": project_id, "items": [{"id": "x", "title": "Also"}]})
    edit = {"decisions": [{"item_id": "x", "decision": "edit", "changes": {"kind": "final"}}]}
    assert client.post(f"/api/v1/plans/{extra.json()['id']}/apply", json=edit).status_code == 422
    # A finished task cannot become the next step.
    done = next(t for t in project_tasks if t["title"] == "First step")
    client.post(f"/api/v1/tasks/{done['id']}/complete", json={"version": done["version"]})
    again = {"decisions": [{"item_id": "x", "decision": "accept"}], "next_item_id": "a1"}
    assert client.post(f"/api/v1/plans/{draft['id']}/apply", json=again).status_code == 422

    # A plan for a deleted goal is set aside.
    assert client.delete(f"/api/v1/projects/{project_id}").status_code == 204
    gone = client.post(f"/api/v1/plans/{extra.json()['id']}/apply", json={})
    assert gone.status_code == 409
    assert client.get(f"/api/v1/plans/{extra.json()['id']}").json()["status"] == "discarded"


def test_next_step_and_cue(planner):
    client, _, _ = planner
    project = client.post("/api/v1/projects", json={"name": "Family", "space": "personal"}).json()
    call = client.post("/api/v1/tasks", json={"title": "Call Mom", "project_id": project["id"]}).json()
    result = client.post(f"/api/v1/tasks/{call['id']}/next-step", json={"cue": "After dinner Sunday"}).json()
    assert result["project"]["next_task_id"] == call["id"] and result["project"]["state"] == "active"
    assert result["task"]["cue"] == "After dinner Sunday" and result["task"]["version"] == 2
    # Omitting the cue keeps it; null clears it.
    kept = client.post(f"/api/v1/tasks/{call['id']}/next-step", json={}).json()
    assert kept["task"]["cue"] == "After dinner Sunday"
    cleared = client.post(f"/api/v1/tasks/{call['id']}/next-step", json={"cue": None}).json()
    assert cleared["task"]["cue"] is None
    inbox = client.post("/api/v1/tasks", json={"title": "Reply to Ana"}).json()
    assert client.post(f"/api/v1/tasks/{inbox['id']}/next-step", json={}).status_code == 422


def test_stuck_tasks_by_space(planner):
    client, other, session = planner
    work = client.post("/api/v1/tasks", json={"title": "Send the NDA", "space": "work"}).json()
    home = client.post("/api/v1/tasks", json={"title": "Reply to my sister"}).json()
    fresh = client.post("/api/v1/tasks", json={"title": "Water plants"}).json()
    push(session, work["id"], 4)
    push(session, home["id"], 3)
    push(session, fresh["id"], 1)
    found = client.get("/api/v1/tasks/stuck").json()
    assert [task["title"] for task in found] == ["Send the NDA", "Reply to my sister"]
    assert [task["push_count"] for task in found] == [4, 3]
    assert [t["title"] for t in client.get("/api/v1/tasks/stuck?space=personal").json()] == ["Reply to my sister"]
    assert len(client.get("/api/v1/tasks/stuck?min_pushes=1").json()) == 3
    assert client.get("/api/v1/tasks/stuck", headers=other).status_code == 409


def test_planning_context(planner):
    client, _, session = planner
    draft = client.post("/api/v1/plans", json=tax_plan()).json()
    decisions = [{"item_id": i, "decision": "accept"} for i in ("final", "s1", "s2")]
    project = client.post(f"/api/v1/plans/{draft['id']}/apply", json={"decisions": decisions}).json()["project"]
    done = client.post("/api/v1/tasks", json={"title": "Email the landlord", "space": "work"}).json()
    client.post(f"/api/v1/tasks/{done['id']}/complete", json={"version": 1})
    goal_tasks = client.get(f"/api/v1/tasks?project_id={project['id']}").json()
    push(session, goal_tasks[1]["id"], 3)

    context = client.get(f"/api/v1/planning/context?project_id={project['id']}&similar_to=email the bank").json()
    assert context["space"] == "work" and context["goal"]["project"]["id"] == project["id"]
    assert context["goal"]["next_task"]["title"] == "List the missing documents"
    assert context["goal"]["final_task"]["title"] == "Submit the tax return"
    assert context["goal"]["open_tasks"] == 3 and context["goal"]["done_tasks"] == 0
    assert len(context["tasks"]) == 3 and [t["push_count"] for t in context["stuck"]] == [3]
    assert [t["title"] for t in context["similar"]] == ["Email the landlord"]
    assert context["durations"]["count"] == 1 and context["recent_completions"] == []

    overview = client.get("/api/v1/planning/context?space=work").json()
    assert [g["project"]["name"] for g in overview["goals"]] == ["Taxes"]
    assert [c["title"] for c in overview["recent_completions"]] == ["Email the landlord"]
    assert client.get("/api/v1/planning/context?space=personal").json()["goals"] == []
    client.patch(f"/api/v1/projects/{project['id']}", json={"state": "someday"})
    assert client.get("/api/v1/planning/context").json()["someday_goals"] == 1


def test_deep_think_over_mcp(mcp):  # noqa: F811
    tools = {tool["name"]: tool for tool in mcp("tools/list")["result"]["tools"]}
    assert {"get_planning_context", "propose_plan", "apply_plan", "set_next_step", "list_stuck_tasks"} <= set(tools)
    assert tools["get_planning_context"]["annotations"]["readOnlyHint"] is True
    assert tools["list_stuck_tasks"]["annotations"]["readOnlyHint"] is True
    assert tools["apply_plan"]["annotations"]["destructiveHint"] is False
    prompts = {prompt["name"] for prompt in mcp("prompts/list")["result"]["prompts"]}
    assert {"deep_think", "unstick_task", "daily_checkin"} <= prompts

    def prompt(name, arguments):
        return mcp("prompts/get", {"name": name, "arguments": arguments})["result"]["messages"][0]["content"]["text"]

    text = prompt("deep_think", {"project_id": "pc://tasks/project/abc"})
    assert "get_planning_context(project_id='abc')" in text and "propose_plan" in text and "win test" in text
    assert "space='work'" in prompt("deep_think", {"goal": "Sort out taxes", "space": "work"})
    assert "What's hard about it?" in prompt("unstick_task", {"task_id": "t1"})
    assert "both the Work and the Personal space" in prompt("daily_checkin", {})
    assert "phase 1" in mcp.failure("get_planning_context", {})


def test_plan_flow_over_mcp(mcp, workspace):  # noqa: F811
    turn_on(workspace[2])
    draft = mcp.tool("propose_plan", {**tax_plan(), "items": tax_plan()["items"][:3]})
    assert mcp.tool("list_tasks") == []
    decisions = [{"item_id": i, "decision": "accept"} for i in ("final", "s1")]
    decisions.append({"item_id": "s2", "decision": "edit", "changes": {"cue": "Friday at 9"}})
    applied = mcp.tool("apply_plan", {"plan_id": draft["id"], "decisions": decisions, "next_item_id": "s2"})
    email = next(task for task in applied["created"] if task["title"] == "Email the accountant the list")
    assert applied["next_task_id"] == email["id"] and email["cue"] == "Friday at 9"
    context = mcp.tool("get_planning_context", {"project_id": applied["project"]["ref"]})
    assert context["goal"]["next_task"]["id"] == email["id"]
    first = next(task for task in applied["created"] if task["title"] == "List the missing documents")
    moved = mcp.tool("set_next_step", {"task_id": first["ref"], "cue": "After lunch"})
    assert moved["project"]["next_task_id"] == first["id"] and moved["task"]["cue"] == "After lunch"
    assert mcp.tool("set_next_step", {"task_id": first["id"], "clear_cue": True})["task"]["cue"] is None
    push(workspace[2], first["id"], 3)
    assert [t["id"] for t in mcp.tool("list_stuck_tasks", {"space": "work"})] == [first["id"]]
    assert mcp.tool("list_stuck_tasks", {"space": "personal"}) == []
    goal = mcp.tool("update_project", {"project_id": applied["project"]["id"], "why": "", "state": "someday"})
    assert goal["why"] is None and goal["state"] == "someday"
    task = mcp.tool("create_task", {"title": "Call Mom", "cue": "After dinner", "effort_minutes": 10})
    assert task["cue"] == "After dinner" and task["effort_minutes"] == 10
    edited = mcp.tool("update_task", {"task_id": task["id"], "version": 1, "changes": {"effort_minutes": 15}})
    assert edited["effort_minutes"] == 15
    assert "plan_id" in mcp.failure("apply_plan", {"plan_id": "x", "decisions": []})
