"""Lists are projects shown in their own section, and headings group tasks inside a project or list."""

from uuid import uuid4

from test_spaces import create, patch


def test_lists_are_projects_with_their_own_kind(client):
    project = create(client, "projects", name="Launch")
    packing = create(client, "projects", name="Packing", kind="list")
    assert project["kind"] == "project" and packing["kind"] == "list"
    assert packing["headings"] == []
    lists = client.get("/api/v1/projects", params={"kind": "list"}).json()
    assert [p["id"] for p in lists] == [packing["id"]]
    turned = client.patch(f"/api/v1/projects/{project['id']}", json={"kind": "list"}).json()
    assert turned["kind"] == "list"
    assert client.post("/api/v1/projects", json={"name": "X", "kind": "folder"}).status_code == 422


def test_headings_keep_their_order_and_belong_to_the_project(client):
    packing = create(client, "projects", name="Packing", kind="list")
    clothes = create(client, f"projects/{packing['id']}/headings", name="Clothes")
    toiletries = create(client, f"projects/{packing['id']}/headings", name="Toiletries")
    assert (clothes["position"], toiletries["position"]) == (0, 1)
    client.patch(f"/api/v1/headings/{clothes['id']}", json={"position": 5, "name": "Clothing"})
    names = [h["name"] for h in client.get(f"/api/v1/projects/{packing['id']}").json()["headings"]]
    assert names == ["Toiletries", "Clothing"]
    # Replaying a create with the same id returns the heading.
    chosen = str(uuid4())
    first = client.post(f"/api/v1/projects/{packing['id']}/headings", json={"id": chosen, "name": "Shoes"})
    again = client.post(f"/api/v1/projects/{packing['id']}/headings", json={"id": chosen, "name": "Shoes"})
    assert (first.status_code, again.status_code) == (201, 200)


def test_a_heading_puts_a_task_in_its_project(client):
    packing = create(client, "projects", name="Packing", kind="list", space="work")
    other = create(client, "projects", name="Gifts", kind="list")
    clothes = create(client, f"projects/{packing['id']}/headings", name="Clothes")
    task = create(client, "tasks", title="Socks", heading_id=clothes["id"])
    assert (task["project_id"], task["heading_id"], task["space"]) == (packing["id"], clothes["id"], "work")
    mismatch = client.post(
        "/api/v1/tasks", json={"title": "Hat", "heading_id": clothes["id"], "project_id": other["id"]}
    )
    assert mismatch.status_code == 422
    # Moving to another project without a heading takes the task out of its heading.
    moved = patch(client, task, project_id=other["id"])
    assert (moved["project_id"], moved["heading_id"], moved["space"]) == (other["id"], None, "personal")
    # Giving only a heading moves it back.
    back = patch(client, moved, heading_id=clothes["id"])
    assert (back["project_id"], back["heading_id"], back["space"]) == (packing["id"], clothes["id"], "work")
    # Edits that leave the project alone keep the heading.
    assert patch(client, back, title="Wool socks")["heading_id"] == clothes["id"]
    listed = client.get("/api/v1/tasks", params={"heading_id": clothes["id"]}).json()
    assert [t["title"] for t in listed] == ["Wool socks"]


def test_bulk_moves_tasks_under_a_heading(client):
    packing = create(client, "projects", name="Packing", kind="list")
    clothes = create(client, f"projects/{packing['id']}/headings", name="Clothes")
    tasks = [create(client, "tasks", title=t) for t in ("Shirts", "Belt")]
    result = client.patch(
        "/api/v1/tasks",
        json={
            "tasks": [{"task_id": t["id"], "version": t["version"]} for t in tasks],
            "changes": {"heading_id": clothes["id"]},
        },
    ).json()
    assert result["changed"] == 2
    for task in client.get("/api/v1/tasks", params={"project_id": packing["id"]}).json():
        assert task["heading_id"] == clothes["id"]


def test_deleting_a_heading_keeps_its_tasks(client):
    packing = create(client, "projects", name="Packing", kind="list")
    clothes = create(client, f"projects/{packing['id']}/headings", name="Clothes")
    task = create(client, "tasks", title="Socks", heading_id=clothes["id"])
    assert client.delete(f"/api/v1/headings/{clothes['id']}").status_code == 204
    kept = client.get(f"/api/v1/tasks/{task['id']}").json()
    assert (kept["project_id"], kept["heading_id"], kept["version"]) == (packing["id"], None, task["version"] + 1)
    assert client.get(f"/api/v1/projects/{packing['id']}").json()["headings"] == []


def test_deleting_a_list_sends_its_tasks_to_inbox_and_removes_headings(client):
    packing = create(client, "projects", name="Packing", kind="list")
    clothes = create(client, f"projects/{packing['id']}/headings", name="Clothes")
    task = create(client, "tasks", title="Socks", heading_id=clothes["id"])
    assert client.delete(f"/api/v1/projects/{packing['id']}").status_code == 204
    kept = client.get(f"/api/v1/tasks/{task['id']}").json()
    assert (kept["project_id"], kept["heading_id"]) == (None, None)
    assert client.patch(f"/api/v1/headings/{clothes['id']}", json={"name": "X"}).status_code == 404


def test_headings_are_private(workspace, client):
    other_client, other_headers, _ = workspace
    packing = create(client, "projects", name="Packing", kind="list")
    clothes = create(client, f"projects/{packing['id']}/headings", name="Clothes")
    assert (
        other_client.patch(f"/api/v1/headings/{clothes['id']}", json={"name": "X"}, headers=other_headers).status_code
        == 404
    )
    assert (
        other_client.post(
            f"/api/v1/projects/{packing['id']}/headings", json={"name": "X"}, headers=other_headers
        ).status_code
        == 404
    )
    # Another account's heading is treated as gone: the task is created without it.
    stranger = other_client.post(
        "/api/v1/tasks", json={"title": "T", "heading_id": clothes["id"]}, headers=other_headers
    ).json()
    assert (stranger["heading_id"], stranger["project_id"]) == (None, None)


def test_a_heading_deleted_elsewhere_does_not_lose_the_task(client):
    packing = create(client, "projects", name="Packing", kind="list")
    clothes = create(client, f"projects/{packing['id']}/headings", name="Clothes")
    task = create(client, "tasks", title="Socks", project_id=packing["id"])
    client.delete(f"/api/v1/headings/{clothes['id']}")
    queued = create(client, "tasks", title="Hat", project_id=packing["id"], heading_id=clothes["id"])
    assert (queued["project_id"], queued["heading_id"]) == (packing["id"], None)
    edited = patch(client, task, heading_id=clothes["id"], title="Wool socks")
    assert (edited["project_id"], edited["heading_id"], edited["title"]) == (packing["id"], None, "Wool socks")


def test_uncheck_resets_a_list(client):
    packing = create(client, "projects", name="Packing", kind="list")
    items = [create(client, "tasks", title=t, project_id=packing["id"]) for t in ("Socks", "Hat", "Charger")]
    for item in items[:2]:
        patch(client, item, completed=True)
    result = client.post(f"/api/v1/projects/{packing['id']}/uncheck").json()
    assert (result["changed"], result["failed"]) == (2, 0)
    tasks = client.get("/api/v1/tasks", params={"project_id": packing["id"]}).json()
    assert not any(t["completed"] for t in tasks) and len(tasks) == 3
    assert client.post(f"/api/v1/projects/{packing['id']}/uncheck").json()["changed"] == 0
