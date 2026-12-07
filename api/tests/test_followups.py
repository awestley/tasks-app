"""Follow-ups: start checks, stuck tasks, almost-done goals, the daily check-in, answers and back-off."""

from datetime import date, datetime, timedelta

import pytest
from sqlalchemy import select
from test_notifications import alerts, deliveries, pushes, save_settings  # noqa: F401
from test_push import create_due, push_config, register_apns, simulation  # noqa: F401

from tasks import reminders
from tasks.db import FollowUp, NotificationSettings, PlanningSettings, Project, Task, User
from tasks.followups import IGNORED_LIMIT
from tasks.push import web_payload
from tasks.reminders import tick

# 15:00 in New York on 2099-10-30.
DUE_TIME = datetime(2099, 10, 30, 19, 0)


def owner_id(sessions):
    with sessions() as db:
        return db.scalar(select(User.id).where(User.apple_sub == "owner"))


def set_phase(sessions, phase=3):
    with sessions() as db:
        user_id = db.scalar(select(User.id).where(User.apple_sub == "owner"))
        row = db.get(PlanningSettings, user_id) or PlanningSettings(user_id=user_id)
        row.phase = phase
        db.add(row)
        db.commit()


def make_goal(client, sessions, steps=1, final=False, name="Taxes", **due):
    project = client.post("/api/v1/projects", json={"name": name}).json()
    tasks = [
        create_due(client, title=f"Step {n + 1}", project_id=project["id"], reminder_minutes=0, **due)
        for n in range(steps)
    ]
    last = None
    if final:
        last = client.post("/api/v1/tasks", json={"title": "Submit the return", "project_id": project["id"]}).json()
    with sessions() as db:
        row = db.get(Project, project["id"])
        row.state = "active"
        row.next_task_id = tasks[0]["id"] if tasks else None
        row.final_task_id = last and last["id"]
        db.commit()
    return project, tasks, last


def rows(sessions, kind=None):
    with sessions() as db:
        query = select(FollowUp).order_by(FollowUp.scheduled_for)
        if kind:
            query = query.where(FollowUp.kind == kind)
        return db.scalars(query).all()


@pytest.fixture
def phase3(workspace):
    set_phase(workspace[2])
    return workspace


def test_settings_include_follow_ups_and_keep_them_when_left_out(workspace):
    client, other, _ = workspace
    settings = client.get("/api/v1/notifications/settings").json()
    assert settings["checkin_time"] is None
    assert settings["followups_active"] is False
    assert settings["followups"]["start"] == {"on": True, "paused": False, "paused_at": None}
    assert set(settings["followups"]) == {"start", "stuck", "almost", "checkin"}
    saved = save_settings(client, checkin_time="17:30", followups={"stuck": {"on": False}})
    assert saved["checkin_time"] == "17:30"
    assert saved["followups"]["stuck"]["on"] is False
    # An older client saves without the new fields and must not reset them.
    kept = save_settings(client, summary_time="08:00", summary_zone="UTC", time_sensitive_priority=1)
    assert kept["checkin_time"] == "17:30"
    assert kept["followups"]["stuck"]["on"] is False
    assert save_settings(client, checkin_time=None)["checkin_time"] is None
    for bad in (
        {"checkin_time": "7:00"},
        {"followups": {"weekly": {"on": True}}},
        {"followups": {"start": {"paused": True}}},
    ):
        assert client.put("/api/v1/notifications/settings", json=bad).status_code == 422
    assert client.get("/api/v1/notifications/settings", headers=other).json()["followups"]["stuck"]["on"] is True


def test_start_check_replaces_the_reminder_at_the_due_time(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    _, (task,), _ = make_goal(client, sessions)
    tick(sessions, DUE_TIME)
    tick(sessions, DUE_TIME + timedelta(minutes=1))
    # Reminders can go out up to a day late; the follow-up still stands in for this one.
    tick(sessions, DUE_TIME + timedelta(hours=2, minutes=1))
    assert deliveries(sessions) == [("start", DUE_TIME, "sent")]
    (sent,) = alerts(pushes)
    assert sent["payload"]["aps"]["category"] == "FOLLOWUP_START"
    assert sent["payload"]["aps"]["alert"]["body"] == "Time to start"
    assert sent["payload"]["aps"]["alert"]["subtitle"] == "Taxes"
    assert sent["payload"]["task_id"] == task["id"]
    assert sent["headers"]["apns-collapse-id"] == "task-" + task["id"]
    (row,) = rows(sessions)
    assert sent["payload"]["followup_id"] == row.id
    assert row.sent_at is not None and row.space == "personal"


def test_no_follow_ups_before_phase_3(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    make_goal(client, sessions)
    set_phase(sessions, 2)
    tick(sessions, DUE_TIME)
    assert deliveries(sessions) == [("reminder", DUE_TIME, "sent")]
    assert rows(sessions) == []


def test_turned_off_kind_leaves_the_reminder(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    make_goal(client, sessions)
    save_settings(client, followups={"start": {"on": False}})
    tick(sessions, DUE_TIME)
    assert deliveries(sessions) == [("reminder", DUE_TIME, "sent")]


def test_answers_from_the_notification(phase3, pushes):  # noqa: F811
    client, other, sessions = phase3
    register_apns(client)
    _, (task,), _ = make_goal(client, sessions)
    tick(sessions, DUE_TIME)
    (row,) = rows(sessions)
    path = f"/api/v1/followups/{row.id}/answer"
    assert client.post(path, json={"answer": "done"}, headers=other).status_code == 404
    assert client.post(path, json={"answer": "later"}).status_code == 422
    moved = client.post(path, json={"answer": "not_today"}, headers={"X-Tasks-Client": "apple"})
    assert moved.status_code == 200, moved.text
    assert moved.json()["followup"]["answer"] == "not_today"
    # The task was due 2099-10-30; today is earlier, so tomorrow is a day after the real today.
    moved_to = date.fromisoformat(moved.json()["task"]["due_date"])
    assert moved.json()["task"]["due_time"] == "15:00"
    assert moved_to != date(2099, 10, 30)
    # The first answer stands.
    assert client.post(path, json={"answer": "done"}).json()["task"]["completed"] is False
    with sessions() as db:
        second = FollowUp(
            user_id=row.user_id,
            kind="start",
            key="start:again",
            task_id=task["id"],
            space="personal",
            scheduled_for=DUE_TIME,
            sent_at=DUE_TIME,
        )
        db.add(second)
        db.commit()
        second_id = second.id
    done = client.post(f"/api/v1/followups/{second_id}/answer", json={"answer": "done"}).json()
    assert done["task"]["completed"] is True
    events = client.get(f"/api/v1/tasks/{task['id']}/events").json()
    assert "completed" in [event["kind"] for event in events]
    listed = client.get("/api/v1/followups").json()
    assert {item["id"] for item in listed} == {row.id, second_id}
    assert client.get("/api/v1/followups", headers=other).json() == []


def test_open_only_follow_ups_refuse_task_answers(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    save_settings(client, checkin_time="09:00", summary_zone="America/New_York")
    tick(sessions, datetime(2099, 10, 30, 13, 0))
    (row,) = rows(sessions, "checkin")
    path = f"/api/v1/followups/{row.id}/answer"
    assert client.post(path, json={"answer": "done"}).status_code == 422
    assert client.post(path, json={"answer": "opened"}).json()["followup"]["answer"] == "opened"


def test_stuck_follow_up_once_per_three_pushes(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    task = create_due(client, title="Call mom", reminder_minutes=0)
    with sessions() as db:
        db.get(Task, task["id"]).push_count = 3
        db.commit()
    tick(sessions, DUE_TIME)
    tick(sessions, DUE_TIME + timedelta(minutes=5))
    assert deliveries(sessions) == [("stuck", DUE_TIME, "sent")]
    (sent,) = alerts(pushes)
    assert sent["payload"]["aps"]["category"] == "FOLLOWUP_OPEN"
    assert sent["payload"]["aps"]["alert"]["body"] == "Pushed back 3 times. Open to find the hard part."
    assert rows(sessions)[0].key == f"stuck:{task['id']}:1"


def test_stuck_without_a_time_comes_at_nine(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    task = create_due(client, title="Send the NDA", due_time=None, reminder_minutes=None)
    with sessions() as db:
        db.get(Task, task["id"]).push_count = 4
        db.commit()
    nine = datetime(2099, 10, 30, 13, 0)
    tick(sessions, nine - timedelta(minutes=1))
    assert deliveries(sessions) == []
    tick(sessions, nine)
    assert deliveries(sessions) == [("stuck", nine, "sent")]


def complete(client, task):
    version = client.get("/api/v1/tasks/" + task["id"]).json()["version"]
    response = client.post(f"/api/v1/tasks/{task['id']}/complete", json={"version": version})
    assert response.status_code == 200, response.text


def test_almost_done_waits_for_the_next_check_in_time(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    save_settings(client, checkin_time="18:00", summary_zone="America/New_York")
    project, steps, final = make_goal(client, sessions, steps=3, final=True, due_date="2099-11-20")
    noticed = datetime(2099, 10, 30, 14, 0)
    tick(sessions, noticed - timedelta(hours=1))
    assert rows(sessions, "almost") == []
    complete(client, steps[0])
    tick(sessions, noticed)
    (row,) = rows(sessions, "almost")
    assert row.scheduled_for == datetime(2099, 10, 30, 22, 0)
    assert row.task_id == steps[1]["id"]
    tick(sessions, row.scheduled_for)
    assert ("almost", row.scheduled_for, "sent") in deliveries(sessions)
    sent = [p for p in alerts(pushes) if p["payload"]["kind"] == "almost"]
    assert sent[0]["payload"]["aps"]["alert"]["title"] == "Taxes"
    assert sent[0]["payload"]["aps"]["alert"]["body"] == "2 left, then: Submit the return"
    # Once per goal.
    tick(sessions, row.scheduled_for + timedelta(days=1))
    assert len(rows(sessions, "almost")) == 1


def test_almost_done_is_dropped_when_no_longer_true(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    _, steps, _ = make_goal(client, sessions, steps=3, final=True, due_date="2099-11-20")
    complete(client, steps[0])
    tick(sessions, datetime(2099, 10, 30, 10, 0))
    (row,) = rows(sessions, "almost")
    client.post("/api/v1/tasks", json={"title": "Another step", "project_id": steps[0]["project_id"]})
    tick(sessions, row.scheduled_for)
    assert deliveries(sessions, "almost") == [("almost", row.scheduled_for, "cancelled")]


def test_daily_check_in_counts_by_space(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    save_settings(client, checkin_time="09:00", summary_zone="America/New_York")
    create_due(client, title="Work thing", space="work", due_date="2099-10-30")
    create_due(client, title="Home thing", due_date="2099-10-29")
    at = datetime(2099, 10, 30, 13, 0)
    tick(sessions, at - timedelta(minutes=1))
    assert deliveries(sessions, "checkin") == []
    tick(sessions, at)
    tick(sessions, at + timedelta(hours=1))
    assert deliveries(sessions, "checkin") == [("checkin", at, "sent")]
    (sent,) = [p for p in alerts(pushes) if p["payload"]["kind"] == "checkin"]
    assert sent["payload"]["aps"]["alert"]["title"] == "Check-in"
    assert sent["payload"]["aps"]["alert"]["body"] == "Work: 0 done, 1 due · Personal: 0 done, 1 due"
    assert "task_id" not in sent["payload"]
    assert rows(sessions, "checkin")[0].space == "both"


def test_three_ignored_in_a_row_pause_the_kind_and_the_check_in_mentions_it_once(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    save_settings(client, checkin_time="09:00", summary_zone="America/New_York")
    user_id = owner_id(sessions)
    earlier = DUE_TIME - timedelta(days=5)
    with sessions() as db:
        for n in range(IGNORED_LIMIT):
            at = earlier + timedelta(days=n)
            db.add(
                FollowUp(
                    user_id=user_id, kind="start", key=f"start:x:{n}", space="personal", scheduled_for=at, sent_at=at
                )
            )
        db.commit()
    make_goal(client, sessions)
    tick(sessions, DUE_TIME)
    # Paused, so the plain reminder goes out instead.
    assert deliveries(sessions) == [("reminder", DUE_TIME, "sent")]
    paused = client.get("/api/v1/notifications/settings").json()["followups"]["start"]
    assert paused["paused"] is True
    next_checkin = datetime(2099, 10, 31, 13, 0)
    tick(sessions, next_checkin)
    body = [p for p in alerts(pushes) if p["payload"]["kind"] == "checkin"][0]["payload"]["aps"]["alert"]["body"]
    assert body.endswith("Paused after 3 unanswered: Start checks. Change in Settings.")
    with sessions() as db:
        assert db.get(NotificationSettings, user_id).followups["start"]["asked"] == "checkin:2099-10-31"
    resumed = save_settings(client, followups={"start": {"on": True, "paused": False}})
    assert resumed["followups"]["start"]["paused"] is False


def test_an_answer_or_finishing_the_task_counts_as_answered(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    user_id = owner_id(sessions)
    earlier = DUE_TIME - timedelta(days=5)
    with sessions() as db:
        for n in range(IGNORED_LIMIT):
            at = earlier + timedelta(days=n)
            db.add(
                FollowUp(
                    user_id=user_id,
                    kind="start",
                    key=f"start:x:{n}",
                    space="personal",
                    scheduled_for=at,
                    sent_at=at,
                    answered_at=at if n == 1 else None,
                )
            )
        db.commit()
    make_goal(client, sessions)
    tick(sessions, DUE_TIME)
    assert deliveries(sessions) == [("start", DUE_TIME, "sent")]


def test_web_payload_carries_category_and_follow_up(phase3, push_config, monkeypatch):  # noqa: F811
    client, _, sessions = phase3
    assert client.post("/api/v1/push/subscriptions", json=push_config).status_code == 201
    sent = []
    monkeypatch.setattr(reminders, "send_push", lambda endpoint, message, delivery_id, tag: sent.append((message, tag)))
    make_goal(client, sessions)
    tick(sessions, DUE_TIME)
    ((message, tag),) = sent
    payload = web_payload(message, "delivery", tag)
    assert payload["category"] == "FOLLOWUP_START"
    assert payload["followup_id"] == rows(sessions)[0].id
    assert payload["actions"] is False
    # The follow-up stands in for the reminder, so it replaces the browser's own reminder.
    assert payload["tag"].startswith("reminder-")


def test_an_old_stuck_follow_up_does_not_stop_the_start_check(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    _, (task,), _ = make_goal(client, sessions)
    user_id = owner_id(sessions)
    with sessions() as db:
        db.get(Task, task["id"]).push_count = 4
        earlier = DUE_TIME - timedelta(days=1)
        db.add(
            FollowUp(
                user_id=user_id,
                kind="stuck",
                key=f"stuck:{task['id']}:1",
                task_id=task["id"],
                space="personal",
                scheduled_for=earlier,
                sent_at=earlier,
                answered_at=earlier,
            )
        )
        db.commit()
    tick(sessions, DUE_TIME)
    assert deliveries(sessions) == [("start", DUE_TIME, "sent")]


def test_every_device_gets_the_paused_note(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client, "aa")
    register_apns(client, "bb")
    save_settings(client, checkin_time="09:00", summary_zone="America/New_York")
    user_id = owner_id(sessions)
    with sessions() as db:
        row = db.get(NotificationSettings, user_id)
        row.followups = {"stuck": {"on": True, "paused_at": "2099-10-29T13:00:00", "asked": False}}
        db.commit()
    tick(sessions, datetime(2099, 10, 30, 13, 0))
    bodies = [p["payload"]["aps"]["alert"]["body"] for p in alerts(pushes) if p["payload"]["kind"] == "checkin"]
    assert len(bodies) == 2
    assert all(body.endswith("Paused after 3 unanswered: Stuck follow-ups. Change in Settings.") for body in bodies)
    tick(sessions, datetime(2099, 10, 31, 13, 0))
    later = [p["payload"]["aps"]["alert"]["body"] for p in alerts(pushes) if p["payload"]["kind"] == "checkin"][2:]
    assert later == ["Nothing due", "Nothing due"]


def test_resume_alone_does_not_turn_a_kind_on(workspace):
    client, _, sessions = workspace
    save_settings(client, followups={"stuck": {"on": False}})
    user_id = owner_id(sessions)
    with sessions() as db:
        row = db.get(NotificationSettings, user_id)
        row.followups = {**row.followups, "stuck": {**row.followups["stuck"], "paused_at": "2099-10-29T13:00:00"}}
        db.commit()
    resumed = save_settings(client, followups={"stuck": {"paused": False}})
    assert resumed["followups"]["stuck"] == {"on": False, "paused": False, "paused_at": None}


def test_the_first_answer_stands(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    make_goal(client, sessions)
    tick(sessions, DUE_TIME)
    (row,) = rows(sessions)
    path = f"/api/v1/followups/{row.id}/answer"
    assert client.post(path, json={"answer": "opened"}).json()["followup"]["answer"] == "opened"
    assert client.post(path, json={"answer": "started"}).json()["followup"]["answer"] == "started"
    assert client.post(path, json={"answer": "opened"}).json()["followup"]["answer"] == "started"
    answered = client.post(path, json={"answer": "done"}).json()
    assert answered["followup"]["answer"] == "started"
    assert answered["task"]["completed"] is False


def test_a_goal_planned_with_two_steps_left_has_not_moved_yet(phase3, pushes):  # noqa: F811
    client, _, sessions = phase3
    register_apns(client)
    make_goal(client, sessions, steps=2, final=True, due_date="2099-11-20")
    tick(sessions, datetime(2099, 10, 30, 14, 0))
    assert rows(sessions, "almost") == []
