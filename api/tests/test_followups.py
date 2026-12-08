"""Follow-ups: start checks, stuck tasks, almost-done goals, the daily check-in, answers and back-off.

Follow-ups are always on: no planning phase or other setting turns them on."""

from datetime import date, datetime, timedelta

from sqlalchemy import select
from test_notifications import alerts, deliveries, pushes, save_settings  # noqa: F401
from test_push import create_due, push_config, register_apns, simulation  # noqa: F401

from tasks import reminders
from tasks.db import (
    FollowUp,
    NotificationSettings,
    PlanningSettings,
    Project,
    PushSubscription,
    ReminderDelivery,
    Task,
    User,
)
from tasks.followups import IGNORED_LIMIT
from tasks.push import web_payload
from tasks.reminders import tick

# 15:00 in New York on 2099-10-30.
DUE_TIME = datetime(2099, 10, 30, 19, 0)


def owner_id(sessions):
    with sessions() as db:
        return db.scalar(select(User.id).where(User.apple_sub == "owner"))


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


def test_settings_include_follow_ups_and_keep_them_when_left_out(workspace):
    client, other, _ = workspace
    settings = client.get("/api/v1/notifications/settings").json()
    assert settings["checkin_time"] is None
    assert settings["followups_active"] is True
    assert settings["followups"]["start"] == {"on": True, "paused": False, "paused_at": None}
    assert set(settings["followups"]) == {"start", "stuck", "almost"}
    # The check-in follows summary_time. A 0.5.1 app may still send checkin_time or followups.checkin: ignored.
    saved = save_settings(
        client, checkin_time="17:30", followups={"stuck": {"on": False}, "checkin": {"on": False, "paused": False}}
    )
    assert saved["checkin_time"] is None and "checkin" not in saved["followups"]
    assert saved["followups"]["stuck"]["on"] is False
    # An older client saves without the new fields and must not reset them.
    kept = save_settings(client, summary_time="08:00", summary_zone="UTC", time_sensitive_priority=1)
    assert kept["followups"]["stuck"]["on"] is False
    for bad in (
        {"checkin_time": "7:00"},
        {"followups": {"weekly": {"on": True}}},
        {"followups": {"start": {"paused": True}}},
    ):
        assert client.put("/api/v1/notifications/settings", json=bad).status_code == 422
    assert client.get("/api/v1/notifications/settings", headers=other).json()["followups"]["stuck"]["on"] is True


def test_start_check_replaces_the_reminder_at_the_due_time(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    _, (task,), _ = make_goal(client, sessions)
    tick(sessions, DUE_TIME)
    tick(sessions, DUE_TIME + timedelta(minutes=1))
    # Reminders can go out up to a day late; the follow-up still stands in for this one.
    tick(sessions, DUE_TIME + timedelta(hours=2, minutes=1))
    assert deliveries(sessions) == [("start", DUE_TIME, "sent")]
    (sent,) = alerts(pushes)
    assert sent["payload"]["aps"]["category"] == "FOLLOWUP_START"
    assert sent["payload"]["answers"] == ["done", "not_today", "started"]
    assert sent["payload"]["open"] == {"task_id": task["id"]}
    assert sent["payload"]["aps"]["alert"]["body"] == "Time to start"
    assert sent["payload"]["aps"]["alert"]["subtitle"] == "Taxes"
    assert sent["payload"]["task_id"] == task["id"]
    assert sent["headers"]["apns-collapse-id"] == "task-" + task["id"]
    (row,) = rows(sessions)
    assert sent["payload"]["followup_id"] == row.id
    assert row.sent_at is not None and row.space == "personal"


def test_a_phase_stored_by_an_older_version_turns_nothing_off(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    make_goal(client, sessions)
    with sessions() as db:
        db.merge(PlanningSettings(user_id=owner_id(sessions), phase=0))
        db.commit()
    tick(sessions, DUE_TIME)
    assert deliveries(sessions) == [("start", DUE_TIME, "sent")]


def test_turned_off_kind_leaves_the_reminder(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    make_goal(client, sessions)
    save_settings(client, followups={"start": {"on": False}})
    tick(sessions, DUE_TIME)
    assert deliveries(sessions) == [("reminder", DUE_TIME, "sent")]


def test_answers_from_the_notification(workspace, pushes):  # noqa: F811
    client, other, sessions = workspace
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


def test_open_only_follow_ups_refuse_task_answers(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    save_settings(client, summary_time="09:00", summary_zone="America/New_York")
    tick(sessions, datetime(2099, 10, 30, 13, 0))
    (row,) = rows(sessions, "checkin")
    path = f"/api/v1/followups/{row.id}/answer"
    assert client.post(path, json={"answer": "done"}).status_code == 422
    assert client.post(path, json={"answer": "opened"}).json()["followup"]["answer"] == "opened"


def test_stuck_follow_up_once_per_three_pushes(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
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
    assert sent["payload"]["open"] == {"conversation": "unstick", "task_id": task["id"]}
    assert "answers" not in sent["payload"]
    assert rows(sessions)[0].key == f"stuck:{task['id']}:1"


def test_stuck_without_a_time_comes_at_nine(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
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


def test_almost_done_waits_for_the_next_check_in_time(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    save_settings(client, summary_time="18:00", summary_zone="America/New_York")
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
    assert sent[0]["payload"]["open"] == {"project_id": project["id"]}
    # Once per goal.
    tick(sessions, row.scheduled_for + timedelta(days=1))
    assert len(rows(sessions, "almost")) == 1


def test_almost_done_is_dropped_when_no_longer_true(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    _, steps, _ = make_goal(client, sessions, steps=3, final=True, due_date="2099-11-20")
    complete(client, steps[0])
    tick(sessions, datetime(2099, 10, 30, 10, 0))
    (row,) = rows(sessions, "almost")
    client.post("/api/v1/tasks", json={"title": "Another step", "project_id": steps[0]["project_id"]})
    tick(sessions, row.scheduled_for)
    assert deliveries(sessions, "almost") == [("almost", row.scheduled_for, "cancelled")]


def test_daily_check_in_leads_with_next_steps_at_the_summary_time(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    save_settings(client, summary_time="09:00", summary_zone="America/New_York")
    create_due(client, title="Work thing", space="work", due_date="2099-10-30")
    create_due(client, title="Home thing", due_date="2099-10-29")
    project, (step,), _ = make_goal(client, sessions, name="Lease", due_date="2099-11-20")
    client.patch(f"/api/v1/tasks/{step['id']}", json={"title": "Email the landlord", "version": step["version"]})
    at = datetime(2099, 10, 30, 13, 0)
    tick(sessions, at - timedelta(minutes=1))
    assert deliveries(sessions, "checkin") == []
    tick(sessions, at)
    tick(sessions, at + timedelta(hours=1))
    # One daily notification: no separate summary.
    assert [kind for kind, *_ in deliveries(sessions) if kind in ("checkin", "summary")] == ["checkin"]
    assert deliveries(sessions, "checkin") == [("checkin", at, "sent")]
    (sent,) = [p for p in alerts(pushes) if p["payload"]["kind"] == "checkin"]
    aps = sent["payload"]["aps"]
    assert aps["alert"] == {"title": "Today", "body": "Next: Email the landlord. 1 due today, 1 overdue."}
    assert aps["interruption-level"] == "active" and aps["category"] == "FOLLOWUP_OPEN"
    assert sent["payload"]["open"] == {"conversation": "checkin"}
    assert "task_id" not in sent["payload"]
    assert rows(sessions, "checkin")[0].space == "both"


def test_check_in_names_two_next_steps_then_a_count(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    save_settings(client, summary_time="09:00", summary_zone="America/New_York")
    for n, name in enumerate(("Taxes", "Lease", "Garden")):
        make_goal(client, sessions, name=name, due_date=f"2099-11-2{n}")
    tick(sessions, datetime(2099, 10, 30, 13, 0))
    (sent,) = alerts(pushes)
    assert sent["payload"]["aps"]["alert"]["body"] == "Next: Step 1 · Step 1 · 1 more."


def test_check_in_time_is_ignored_and_the_check_in_never_pauses(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    save_settings(client, summary_time="09:00", summary_zone="America/New_York", checkin_time="17:00")
    create_due(client, title="Home thing", due_date="2099-10-29")
    user_id = owner_id(sessions)
    earlier = datetime(2099, 10, 20, 13, 0)
    with sessions() as db:
        # Three unanswered check-ins, and a pause stored by an older version.
        for n in range(IGNORED_LIMIT):
            at = earlier + timedelta(days=n)
            db.add(
                FollowUp(
                    user_id=user_id, kind="checkin", key=f"checkin:x{n}", space="both", scheduled_for=at, sent_at=at
                )
            )
        row = db.get(NotificationSettings, user_id)
        row.followups = {"checkin": {"on": False, "paused_at": "2099-10-25T13:00:00"}}
        db.commit()
    tick(sessions, datetime(2099, 10, 30, 21, 0))
    assert deliveries(sessions, "checkin") == []
    tick(sessions, datetime(2099, 10, 30, 13, 0))
    assert deliveries(sessions, "checkin") == [("checkin", datetime(2099, 10, 30, 13, 0), "sent")]


def test_a_pause_alone_sends_no_check_in_and_waits_for_one_with_something_to_say(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    save_settings(client, summary_time="09:00", summary_zone="America/New_York")
    user_id = owner_id(sessions)
    with sessions() as db:
        row = db.get(NotificationSettings, user_id)
        row.followups = {"start": {"on": True, "paused_at": "2099-10-29T13:00:00", "asked": False}}
        db.commit()
    tick(sessions, datetime(2099, 10, 30, 13, 0))
    assert deliveries(sessions, "checkin") == [("checkin", datetime(2099, 10, 30, 13, 0), "cancelled")]
    create_due(client, title="Home thing", due_date="2099-10-30", due_time=None, reminder_minutes=None)
    tick(sessions, datetime(2099, 10, 31, 13, 0))
    (sent,) = [p for p in alerts(pushes) if p["payload"]["kind"] == "checkin"]
    assert sent["payload"]["aps"]["alert"]["body"] == (
        "1 overdue. Paused after 3 unanswered: Start checks. Change in Settings."
    )
    assert sent["payload"]["aps"]["interruption-level"] == "passive"


def test_no_check_in_without_a_summary_time(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    make_goal(client, sessions, due_date="2099-11-20")
    for hour in range(24):
        tick(sessions, datetime(2099, 10, 30, hour, 0))
    assert rows(sessions, "checkin") == []


def test_a_summary_queued_before_the_merge_is_not_sent(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    save_settings(client, summary_time="09:00", summary_zone="America/New_York")
    create_due(client, title="Home thing", due_date="2099-10-29")
    at = datetime(2099, 10, 30, 13, 0)
    with sessions() as db:
        endpoint = db.scalar(select(PushSubscription))
        db.add(
            ReminderDelivery(
                subscription_id=endpoint.id, kind="summary", key="summary:2099-10-30", scheduled_for=at, next_attempt=at
            )
        )
        db.commit()
    tick(sessions, at)
    assert ("summary", at, "cancelled") in deliveries(sessions)
    assert [p["payload"]["kind"] for p in alerts(pushes) if p["payload"]["kind"] != "reminder"] == ["checkin"]


def test_three_ignored_in_a_row_pause_the_kind_and_the_check_in_mentions_it_once(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    save_settings(client, summary_time="09:00", summary_zone="America/New_York")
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


def test_an_answer_or_finishing_the_task_counts_as_answered(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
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


def test_web_payload_carries_category_and_follow_up(workspace, push_config, monkeypatch):  # noqa: F811
    client, _, sessions = workspace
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
    assert payload["answers"] == ["done", "not_today", "started"]
    assert payload["open"] == {"task_id": rows(sessions)[0].task_id}
    assert payload["level"] == "active"
    # The follow-up stands in for the reminder, so it replaces the browser's own reminder.
    assert payload["tag"].startswith("reminder-")


def test_an_old_stuck_follow_up_does_not_stop_the_start_check(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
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


def test_every_device_gets_the_paused_note(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client, "aa")
    register_apns(client, "bb")
    save_settings(client, summary_time="09:00", summary_zone="America/New_York")
    create_due(client, title="Home thing", due_date="2099-10-29")
    user_id = owner_id(sessions)
    with sessions() as db:
        row = db.get(NotificationSettings, user_id)
        row.followups = {"stuck": {"on": True, "paused_at": "2099-10-29T13:00:00", "asked": False}}
        db.commit()
    tick(sessions, datetime(2099, 10, 30, 13, 0))
    bodies = [p["payload"]["aps"]["alert"]["body"] for p in alerts(pushes) if p["payload"]["kind"] == "checkin"]
    assert len(bodies) == 2
    assert bodies == ["1 overdue. Paused after 3 unanswered: Stuck. Change in Settings."] * 2
    tick(sessions, datetime(2099, 10, 31, 13, 0))
    later = [p["payload"]["aps"]["alert"]["body"] for p in alerts(pushes) if p["payload"]["kind"] == "checkin"][2:]
    assert later == ["1 overdue.", "1 overdue."]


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


def test_the_first_answer_stands(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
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


def test_a_goal_planned_with_two_steps_left_has_not_moved_yet(workspace, pushes):  # noqa: F811
    client, _, sessions = workspace
    register_apns(client)
    make_goal(client, sessions, steps=2, final=True, due_date="2099-11-20")
    tick(sessions, datetime(2099, 10, 30, 14, 0))
    assert rows(sessions, "almost") == []
