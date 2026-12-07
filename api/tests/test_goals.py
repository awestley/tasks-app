"""Deep think goals on projects, and the planning fields on tasks (migration 0012)."""


def project(client, **fields):
    response = client.post("/api/v1/projects", json={"name": "File taxes", **fields})
    assert response.status_code == 201, response.text
    return response.json()


def task(client, **fields):
    response = client.post("/api/v1/tasks", json={"title": "Step", **fields})
    assert response.status_code == 201, response.text
    return response.json()


def test_plain_projects_are_unchanged(client):
    plain = project(client)
    assert {k: plain[k] for k in ("outcome", "why", "state", "final_task_id", "next_task_id")} == dict.fromkeys(
        ("outcome", "why", "state", "final_task_id", "next_task_id")
    )


def test_an_outcome_makes_an_active_goal_in_either_space(client):
    work = project(client, space="work")
    goal = client.patch(
        f"/api/v1/projects/{work['id']}", json={"outcome": "Return submitted", "why": "Avoid the late fee"}
    ).json()
    assert (goal["state"], goal["outcome"], goal["why"], goal["space"]) == (
        "active",
        "Return submitted",
        "Avoid the late fee",
        "work",
    )
    parked = client.patch(f"/api/v1/projects/{work['id']}", json={"state": "someday"}).json()
    assert parked["state"] == "someday"
    # An explicit null turns it back into a plain project, even with an outcome.
    plain = client.patch(f"/api/v1/projects/{work['id']}", json={"state": None, "why": "Changed"}).json()
    assert (plain["state"], plain["outcome"]) == (None, "Return submitted")
    cleared = client.patch(f"/api/v1/projects/{work['id']}", json={"why": "  ", "outcome": None}).json()
    assert (cleared["why"], cleared["outcome"]) == (None, None)
    created = project(client, space="personal", outcome="Kitchen painted")
    assert created["state"] == "active"
    assert client.patch(f"/api/v1/projects/{work['id']}", json={"state": "paused"}).status_code == 422
    assert client.patch(f"/api/v1/projects/{work['id']}", json={"why": "x" * 301}).status_code == 422


def test_final_task_and_next_step_must_be_in_the_project(client, workspace):
    _, other, _ = workspace
    goal = project(client)
    elsewhere = project(client, name="Other")
    final = task(client, title="Submit the return", project_id=goal["id"])
    first = task(client, title="Find last year's return", project_id=goal["id"])
    stray = task(client, project_id=elsewhere["id"])
    response = client.patch(
        f"/api/v1/projects/{goal['id']}", json={"final_task_id": final["id"], "next_task_id": first["id"]}
    )
    assert response.status_code == 200
    assert (response.json()["state"], response.json()["next_task_id"]) == ("active", first["id"])
    refused = client.patch(f"/api/v1/projects/{goal['id']}", json={"next_task_id": stray["id"]})
    assert refused.status_code == 422 and "next step" in refused.json()["detail"]
    theirs = client.post("/api/v1/tasks", json={"title": "Theirs"}, headers=other).json()
    assert client.patch(f"/api/v1/projects/{goal['id']}", json={"final_task_id": theirs["id"]}).status_code == 422


def test_goal_tasks_are_cleared_when_they_leave_or_are_deleted(client):
    goal = project(client)
    final = task(client, title="Submit the return", project_id=goal["id"])
    first = task(client, title="Find last year's return", project_id=goal["id"])
    client.patch(f"/api/v1/projects/{goal['id']}", json={"final_task_id": final["id"], "next_task_id": first["id"]})
    moved = client.patch(f"/api/v1/tasks/{first['id']}", json={"version": first["version"], "project_id": None})
    assert moved.status_code == 200
    after = client.get(f"/api/v1/projects/{goal['id']}").json()
    assert (after["next_task_id"], after["final_task_id"]) == (None, final["id"])
    assert client.delete(f"/api/v1/tasks/{final['id']}", params={"version": final["version"]}).status_code == 204
    after = client.get(f"/api/v1/projects/{goal['id']}").json()
    assert after["final_task_id"] is None
    # The goal stays a goal; only the pointers are cleared.
    assert after["state"] == "active"


def test_task_planning_fields(client):
    step = task(client, title="Send the NDA", cue="After lunch, I send the NDA", effort_minutes=10)
    assert (step["cue"], step["effort_minutes"], step["origin"]) == ("After lunch, I send the NDA", 10, None)
    listed = client.get("/api/v1/tasks").json()[0]
    assert listed["cue"] == "After lunch, I send the NDA"
    changed = client.patch(
        f"/api/v1/tasks/{step['id']}", json={"version": step["version"], "effort_minutes": 20, "cue": None}
    ).json()
    assert (changed["cue"], changed["effort_minutes"]) == (None, 20)
    assert client.post("/api/v1/tasks", json={"title": "Too long", "effort_minutes": 1441}).status_code == 422
    assert client.post("/api/v1/tasks", json={"title": "Too long", "cue": "x" * 301}).status_code == 422
    events = client.get(f"/api/v1/tasks/{step['id']}/events").json()
    assert events[0]["data"]["changes"] == {
        "cue": {"from": "After lunch, I send the NDA", "to": None},
        "effort_minutes": {"from": 10, "to": 20},
    }


def test_recurring_successor_keeps_its_cue(client):
    routine = task(client, title="Weekly review", due_date="2026-12-07", recurrence="weekly", cue="Friday at 4pm")
    done = client.post(f"/api/v1/tasks/{routine['id']}/complete", json={"version": routine["version"]}).json()
    assert client.get(f"/api/v1/tasks/{done['successor_id']}").json()["cue"] == "Friday at 4pm"


def test_a_new_project_cannot_take_an_inbox_task(client):
    inbox = task(client, title="Unfiled")
    refused = client.post("/api/v1/projects", json={"name": "Goal", "final_task_id": inbox["id"]})
    assert refused.status_code == 422


def test_a_recurring_next_step_moves_to_its_next_occurrence(client):
    goal = project(client)
    routine = task(client, project_id=goal["id"], due_date="2026-12-07", recurrence="weekly", origin="draft-1")
    client.patch(f"/api/v1/projects/{goal['id']}", json={"next_task_id": routine["id"]})
    done = client.post(f"/api/v1/tasks/{routine['id']}/complete", json={"version": routine["version"]}).json()
    assert client.get(f"/api/v1/projects/{goal['id']}").json()["next_task_id"] == done["successor_id"]
    assert client.get(f"/api/v1/tasks/{done['successor_id']}").json()["origin"] is None
