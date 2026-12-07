"""Creating several tasks at once, reopening, labels and date ranges over REST."""

MISSING = "00000000-0000-0000-0000-000000000000"


def test_bulk_create_makes_each_task_and_reports_failures(client):
    project = client.post("/api/v1/projects", json={"name": "Kitchen", "space": "work"}).json()
    chosen = "7d3c2b1a-0000-4000-8000-000000000001"
    body = {
        "tasks": [
            {"title": "Buy paint", "project_id": project["id"], "labels": ["Errands"]},
            {"title": "Call electrician", "id": chosen, "due_date": "2026-12-05"},
            {"title": "Lost", "project_id": MISSING},
        ]
    }
    response = client.post("/api/v1/tasks/create", json=body)
    assert response.status_code == 200, response.text
    result = response.json()
    assert (result["created"], result["failed"]) == (2, 1)
    first, second, third = result["results"]
    assert first["task"]["space"] == "work" and first["task"]["labels"] == ["errands"]
    assert second["task"]["id"] == chosen and second["index"] == 1
    assert (third["ok"], third["status"], third["task"]) == (False, 404, None)
    # Repeating the request returns the task with the chosen id instead of a copy.
    again = client.post("/api/v1/tasks/create", json={"tasks": [body["tasks"][1]]}).json()
    assert (again["created"], again["existing"]) == (0, 1)
    assert again["results"][0]["task"]["id"] == chosen and again["results"][0]["existing"] is True
    assert first["existing"] is False
    assert len(client.get("/api/v1/tasks", params={"q": "electrician"}).json()) == 1


def test_bulk_create_validates_the_request(client):
    chosen = "7d3c2b1a-0000-4000-8000-000000000002"
    assert client.post("/api/v1/tasks/create", json={"tasks": []}).status_code == 422
    twice = {"tasks": [{"title": "a", "id": chosen}, {"title": "b", "id": chosen}]}
    assert client.post("/api/v1/tasks/create", json=twice).status_code == 422
    too_many = {"tasks": [{"title": f"t{n}"} for n in range(101)]}
    assert client.post("/api/v1/tasks/create", json=too_many).status_code == 422


def test_bulk_create_cannot_take_another_accounts_id(workspace):
    client, other, _ = workspace
    chosen = "7d3c2b1a-0000-4000-8000-000000000003"
    client.post("/api/v1/tasks", json={"title": "Mine", "id": chosen})
    body = {"tasks": [{"title": "Theirs", "id": chosen}]}
    result = client.post("/api/v1/tasks/create", json=body, headers=other).json()
    assert result["results"][0]["status"] == 409
    assert client.get(f"/api/v1/tasks/{chosen}").json()["title"] == "Mine"


def test_reopen_with_and_without_undo(client):
    task = client.post("/api/v1/tasks", json={"title": "Stretch", "due_date": "2026-12-01", "recurrence": "daily"})
    task = task.json()
    done = client.post(f"/api/v1/tasks/{task['id']}/complete", json={"version": 1}).json()
    assert client.post(f"/api/v1/tasks/{task['id']}/reopen", json={"version": 1}).status_code == 409
    undone = client.post(f"/api/v1/tasks/{task['id']}/reopen", json={"version": done["version"], "undo": True})
    assert undone.status_code == 200 and undone.json()["completed"] is False
    assert len(client.get("/api/v1/tasks", params={"q": "Stretch"}).json()) == 1
    done = client.post(f"/api/v1/tasks/{task['id']}/complete", json={"version": undone.json()["version"]}).json()
    reopened = client.post(f"/api/v1/tasks/{task['id']}/reopen", json={"version": done["version"]}).json()
    assert reopened["completed"] is False and reopened["completed_at"] is None
    # A plain reopen keeps the next occurrence.
    assert len(client.get("/api/v1/tasks", params={"q": "Stretch"}).json()) == 2


def test_labels_count_open_and_all_tasks_per_space(client):
    client.post("/api/v1/tasks", json={"title": "a", "labels": ["home", "phone"]})
    client.post("/api/v1/tasks", json={"title": "b", "labels": ["home"], "completed": True})
    client.post("/api/v1/tasks", json={"title": "c", "labels": ["desk"], "space": "work"})
    assert client.get("/api/v1/labels").json() == [
        {"name": "desk", "open_tasks": 1, "total_tasks": 1},
        {"name": "home", "open_tasks": 1, "total_tasks": 2},
        {"name": "phone", "open_tasks": 1, "total_tasks": 1},
    ]
    assert [label["name"] for label in client.get("/api/v1/labels", params={"space": "work"}).json()] == ["desk"]


def test_due_after_and_due_before_bound_the_list(client):
    for day in ("2026-12-01", "2026-12-05", "2026-12-10"):
        client.post("/api/v1/tasks", json={"title": day, "due_date": day})
    client.post("/api/v1/tasks", json={"title": "someday"})
    found = client.get("/api/v1/tasks", params={"due_after": "2026-12-05", "due_before": "2026-12-10"}).json()
    assert [t["title"] for t in found] == ["2026-12-05", "2026-12-10"]
