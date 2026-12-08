"""Deep think's baseline: the task event log, push counts, progress figures and the rollout phase."""

from datetime import timedelta

from sqlalchemy import update

from tasks.db import Task, now

WEB = {"X-Tasks-Client": "web"}


def add(client, title, **fields):
    response = client.post("/api/v1/tasks", json={"title": title, **fields})
    assert response.status_code == 201, response.text
    return response.json()


def patch(client, task, headers=None, **changes):
    response = client.patch(
        f"/api/v1/tasks/{task['id']}", json={"version": task["version"], **changes}, headers=headers
    )
    assert response.status_code == 200, response.text
    return response.json()


def history(client, task_id):
    response = client.get(f"/api/v1/tasks/{task_id}/events")
    assert response.status_code == 200, response.text
    return response.json()


def test_push_count_counts_only_moves_to_a_later_day(client):
    task = add(client, "Send the NDA", due_date="2026-12-07")
    assert task["push_count"] == 0
    task = patch(client, task, due_date="2026-12-08")
    task = patch(client, task, due_date="2026-12-10")
    task = patch(client, task, due_date="2026-12-09")  # Brought forward.
    task = patch(client, task, due_date=None)  # Removed.
    task = patch(client, task, due_date="2026-12-20")  # Added again.
    task = patch(client, task, title="Send the NDA to Dana")
    assert task["push_count"] == 2
    listed = client.get("/api/v1/tasks").json()
    assert listed[0]["push_count"] == 2
    moves = [e["data"] for e in history(client, task["id"]) if e["kind"] == "rescheduled"]
    assert [m["later"] for m in reversed(moves)] == [True, True, False, False, False]
    assert moves[-1] == {"from": "2026-12-07", "to": "2026-12-08", "later": True}


def test_every_change_is_recorded_with_its_source(client, workspace):
    _, other, _ = workspace
    task = add(client, "Call Mom", due_date="2026-12-07", due_time="18:00")
    task = patch(client, task, headers=WEB, priority=1, labels=["family"], description="About the holidays")
    task = client.post(f"/api/v1/tasks/{task['id']}/snooze", json={"minutes": 30}).json()
    task = client.post(f"/api/v1/tasks/{task['id']}/complete", json={"version": task["version"]}).json()
    task = client.post(
        f"/api/v1/tasks/{task['id']}/reopen", json={"version": task["version"]}, headers={"X-Tasks-Client": "siri"}
    ).json()
    response = client.delete(f"/api/v1/tasks/{task['id']}", params={"version": task["version"]})
    assert response.status_code == 204
    events = list(reversed(history(client, task["id"])))
    assert [e["kind"] for e in events] == ["created", "edited", "snoozed", "completed", "reopened", "deleted"]
    # The test token is a native (Apple) session; a header names the client.
    assert [e["source"] for e in events] == ["apple", "web", "apple", "apple", "siri", "apple"]
    edited = events[1]["data"]["changes"]
    assert edited["priority"] == {"from": 4, "to": 1}
    assert edited["labels"] == {"from": [], "to": ["family"]}
    assert edited["description"] == {"changed": True}
    assert events[-1]["data"] == {"title": "Call Mom", "completed": False}
    assert all(e["space"] == "personal" for e in events)
    # Someone else's history stays private, even for a deleted task.
    assert client.get(f"/api/v1/tasks/{task['id']}/events", headers=other).json() == []


def test_moving_a_task_records_its_new_project_and_space(client):
    project = client.post("/api/v1/projects", json={"name": "Clients", "space": "work"}).json()
    task = add(client, "Draft proposal")
    task = patch(client, task, project_id=project["id"])
    moved = history(client, task["id"])[0]
    assert moved["kind"] == "edited"
    assert (moved["project_id"], moved["space"]) == (project["id"], "work")
    assert moved["data"]["changes"]["space"] == {"from": "personal", "to": "work"}


def test_bulk_changes_and_recurring_successors_are_recorded(client):
    first = add(client, "Water plants", due_date="2026-12-07", recurrence="weekly")
    second = add(client, "Pay rent", due_date="2026-12-07")
    response = client.patch(
        "/api/v1/tasks",
        json={
            "tasks": [{"task_id": t["id"], "version": t["version"]} for t in (first, second)],
            "changes": {"due_date": "2026-12-08"},
        },
        headers={"X-Tasks-Client": "web"},
    )
    assert response.json()["changed"] == 2
    assert client.get(f"/api/v1/tasks/{second['id']}").json()["push_count"] == 1
    first = client.get(f"/api/v1/tasks/{first['id']}").json()
    done = client.post(f"/api/v1/tasks/{first['id']}/complete", json={"version": first["version"]}).json()
    successor = history(client, done["successor_id"])
    assert [e["kind"] for e in successor] == ["created"]
    assert successor[0]["data"] == {"recurring_from": first["id"], "due_date": "2026-12-15"}
    assert client.get(f"/api/v1/tasks/{done['successor_id']}").json()["push_count"] == 0
    # Undo removes the untouched successor, and the history says so.
    client.post(f"/api/v1/tasks/{done['id']}/reopen", json={"version": done["version"], "undo": True})
    assert history(client, done["successor_id"])[0]["kind"] == "deleted"


def test_bulk_create_records_each_task(client):
    response = client.post("/api/v1/tasks/create", json={"tasks": [{"title": "One"}, {"title": "Two"}]})
    for result in response.json()["results"]:
        assert [e["kind"] for e in history(client, result["task"]["id"])] == ["created"]


def test_progress_figures_by_space(client, workspace):
    _, other, session = workspace
    work = client.post("/api/v1/projects", json={"name": "Clients", "space": "work"}).json()
    stuck = add(client, "Send the NDA", project_id=work["id"], due_date="2026-12-01")
    for day in ("2026-12-02", "2026-12-03", "2026-12-04"):
        stuck = patch(client, stuck, due_date=day)
    pushed_once = add(client, "Reply to my sister", due_date="2026-12-01")
    patch(client, pushed_once, due_date="2026-12-02")
    quick = add(client, "Book flights", project_id=work["id"])
    slow = add(client, "File taxes", project_id=work["id"])
    add(client, "Open personal task")
    with session() as db:
        db.execute(update(Task).where(Task.id == slow["id"]).values(created_at=now() - timedelta(days=5)))
        db.commit()
    client.post(f"/api/v1/tasks/{quick['id']}/complete", json={"version": quick["version"]})
    client.post(f"/api/v1/tasks/{slow['id']}/complete", json={"version": slow["version"]})
    body = client.get("/api/v1/progress", params={"days": 7, "time_zone": "America/New_York"}).json()
    assert body["recording_since"] is not None
    assert (body["days"], body["time_zone"]) == (7, "America/New_York")
    figures = {item["space"]: item for item in body["spaces"]}
    assert list(figures) == ["work", "personal"]
    work_figures = figures["work"]
    assert work_figures["completed"]["count"] == 2
    assert work_figures["completed"]["done_within_1_day"] == 0.5
    assert work_figures["completed"]["done_within_3_days"] == 0.5
    assert work_figures["completed"]["by_project"][0]["name"] == "Clients"
    assert (work_figures["open_tasks"], work_figures["stuck_tasks"], work_figures["stuck_share"]) == (1, 1, 1.0)
    assert work_figures["pushes"] == 3
    assert [(t["title"], t["push_count"]) for t in work_figures["most_pushed"]] == [("Send the NDA", 3)]
    assert len(work_figures["completed_per_day"]) == 7
    assert sum(day["count"] for day in work_figures["completed_per_day"]) == 2
    personal = figures["personal"]
    assert (personal["open_tasks"], personal["stuck_tasks"], personal["pushes"]) == (2, 0, 1)
    assert personal["completed"]["median_days"] is None
    only_work = client.get("/api/v1/progress", params={"space": "work"}).json()
    assert [item["space"] for item in only_work["spaces"]] == ["work"]
    assert client.get("/api/v1/progress", params={"time_zone": "Mars/Base"}).status_code == 422
    theirs = client.get("/api/v1/progress", headers=other).json()
    assert theirs["recording_since"] is None
    assert all(item["open_tasks"] == 0 for item in theirs["spaces"])


def test_planning_setting_is_always_phase_three(client, workspace):
    _, other, _ = workspace
    # Apps from 0.5.1 read this to decide what to show; deep think is always on, so they show everything.
    assert client.get("/api/v1/planning/settings").json() == {"phase": 3, "updated_at": None}
    saved = client.put("/api/v1/planning/settings", json={"phase": 1})
    assert saved.status_code == 200 and saved.json()["phase"] == 3
    assert client.get("/api/v1/planning/settings").json()["phase"] == 3
    assert client.put("/api/v1/planning/settings", json={"phase": 4}).status_code == 422
    assert client.get("/api/v1/planning/settings", headers=other).json()["phase"] == 3


def test_agent_credential_is_recorded_as_agent(client, workspace):
    from tasks.auth import issue
    from tasks.db import User

    _, _, session = workspace
    with session() as db:
        owner = db.query(User).filter_by(apple_sub="owner").one()
        token, _ = issue(db, owner, "agent", "Agent run")
    task = add(client, "Plan the offsite")
    headers = {"Authorization": "Bearer " + token, "X-Tasks-Client": "mcp"}
    patch(client, task, headers=headers, priority=2)
    assert history(client, task["id"])[0]["source"] == "agent"


def test_project_and_heading_changes_record_moved_tasks(client):
    project = client.post("/api/v1/projects", json={"name": "Clients", "space": "work"}).json()
    heading = client.post(f"/api/v1/projects/{project['id']}/headings", json={"name": "Contracts"}).json()
    task = add(client, "Send the NDA", heading_id=heading["id"])
    client.patch(f"/api/v1/projects/{project['id']}", json={"space": "personal"}, headers=WEB)
    moved = history(client, task["id"])[0]
    assert (moved["kind"], moved["space"], moved["source"]) == ("edited", "personal", "web")
    assert moved["data"]["changes"] == {"space": {"from": "work", "to": "personal"}}
    other = add(client, "Countersign", heading_id=heading["id"])
    assert client.delete(f"/api/v1/headings/{heading['id']}").status_code == 204
    assert history(client, task["id"])[0]["data"]["changes"] == {"heading_id": {"from": heading["id"], "to": None}}
    second = client.post(f"/api/v1/projects/{project['id']}/headings", json={"name": "Signed"}).json()
    patch(client, client.get(f"/api/v1/tasks/{other['id']}").json(), heading_id=second["id"])
    assert client.delete(f"/api/v1/projects/{project['id']}").status_code == 204
    dropped = history(client, task["id"])[0]
    assert dropped["project_id"] is None
    assert dropped["data"]["changes"] == {"project_id": {"from": project["id"], "to": None}}
    assert history(client, other["id"])[0]["data"]["changes"] == {
        "project_id": {"from": project["id"], "to": None},
        "heading_id": {"from": second["id"], "to": None},
    }
    assert client.get(f"/api/v1/tasks/{task['id']}").json()["version"] == 4


def test_restoring_a_completed_task_records_its_completion(client):
    task = add(client, "Restored", completed=True, completed_at="2026-12-01T10:00:00Z")
    assert [e["kind"] for e in reversed(history(client, task["id"]))] == ["created", "completed"]


def test_a_stale_version_records_nothing(client):
    task = add(client, "Pay rent", due_date="2026-12-07")
    patch(client, task, due_date="2026-12-08")
    stale = client.patch(f"/api/v1/tasks/{task['id']}", json={"version": task["version"], "due_date": "2026-12-09"})
    assert stale.status_code == 409
    assert [e["kind"] for e in history(client, task["id"])] == ["rescheduled", "created"]
    assert client.get(f"/api/v1/tasks/{task['id']}").json()["push_count"] == 1
