import sqlite3

from alembic import command
from sqlalchemy import create_engine, event, inspect, text

from tasks.migrations import migration_config, upgrade_local_database


def test_upgrade_fresh_database_and_repeated_start(tmp_path):
    engine = create_engine("sqlite:///" + str(tmp_path / "fresh.db"))
    upgrade_local_database(engine)
    upgrade_local_database(engine)
    assert "checklist" in {c["name"] for c in inspect(engine).get_columns("tasks")}
    assert "ref" in {c["name"] for c in inspect(engine).get_columns("links")}
    assert "actions" in {c["name"] for c in inspect(engine).get_columns("agent_runs")}
    assert "space" in {c["name"] for c in inspect(engine).get_columns("projects")}
    assert {"kind", "icon"} <= {c["name"] for c in inspect(engine).get_columns("projects")}
    assert "heading_id" in {c["name"] for c in inspect(engine).get_columns("tasks")}
    assert "push_count" in {c["name"] for c in inspect(engine).get_columns("tasks")}
    assert {"task_events", "planning_settings", "plan_drafts", "followups"} <= set(inspect(engine).get_table_names())
    assert {"outcome", "state", "next_task_id"} <= {c["name"] for c in inspect(engine).get_columns("projects")}
    assert {"cue", "effort_minutes", "origin"} <= {c["name"] for c in inspect(engine).get_columns("tasks")}
    assert {"mode", "proposal"} <= {c["name"] for c in inspect(engine).get_columns("agent_runs")}
    assert {"conversations", "conversation_messages", "conversation_changes"} <= set(inspect(engine).get_table_names())
    assert "task_id" in {c["name"] for c in inspect(engine).get_columns("plan_drafts")}
    with engine.connect() as connection:
        assert connection.scalar(text("SELECT version_num FROM alembic_version")) == "0015"
    engine.dispose()


def test_adopt_original_database_preserves_tasks_and_creates_backup(tmp_path):
    path = tmp_path / "legacy.db"
    engine = create_engine("sqlite:///" + str(path))
    config = migration_config()
    with engine.begin() as connection:
        config.attributes["connection"] = connection
        command.upgrade(config, "0001")
        connection.execute(text("DROP TABLE alembic_version"))
        connection.execute(
            text(
                "INSERT INTO users (id,apple_sub,email,name,created_at) VALUES ('owner','apple-id','owner@example.test','Owner','2026-10-26')"
            )
        )
        connection.execute(
            text(
                "INSERT INTO tasks (id,user_id,title,description,priority,labels,completed,created_at,updated_at,version) VALUES ('task','owner','Keep my task','Original notes',2,'[\"work\"]',0,'2026-10-26','2026-10-26',7)"
            )
        )
    upgrade_local_database(engine)
    with engine.connect() as connection:
        row = connection.execute(text("SELECT title,description,version,checklist FROM tasks")).one()
        assert tuple(row) == ("Keep my task", "Original notes", 7, "[]")
    backups = list((tmp_path / ".backups").glob("*.sqlite"))
    assert len(backups) == 1
    with sqlite3.connect(backups[0]) as connection:
        assert connection.execute("SELECT title FROM tasks").fetchone()[0] == "Keep my task"
        assert "checklist" not in {r[1] for r in connection.execute("PRAGMA table_info(tasks)")}
    upgrade_local_database(engine)
    assert len(list((tmp_path / ".backups").glob("*.sqlite"))) == 1
    engine.dispose()


def test_0005_keys_existing_deliveries_and_downgrades(tmp_path):
    engine = create_engine("sqlite:///" + str(tmp_path / "keys.db"))
    config = migration_config()
    with engine.begin() as connection:
        config.attributes["connection"] = connection
        command.upgrade(config, "0004")
        connection.execute(
            text("INSERT INTO users (id,apple_sub,email,name,created_at) VALUES ('u','a','e','n','2026-10-26')")
        )
        connection.execute(
            text(
                "INSERT INTO tasks (id,user_id,title,description,priority,labels,checklist,completed,created_at,"
                "updated_at,version,time_zone) VALUES ('t','u','T','',4,'[]','[]',0,'2026-10-26','2026-10-26',1,'UTC')"
            )
        )
        connection.execute(text("INSERT INTO push_subscriptions VALUES ('s','u','i','apns','n','{}','2026-10-26')"))
        connection.execute(
            text(
                "INSERT INTO reminder_deliveries (id,task_id,subscription_id,scheduled_for,status,attempts,next_attempt)"
                " VALUES ('d','t','s','2099-10-30 18:45:00.000000','sent',1,'2026-10-26')"
            )
        )
        command.upgrade(config, "0005")
        # The same key the delivery loop computes, so a reminder sent before the upgrade is not sent again.
        assert connection.execute(text("SELECT kind, key FROM reminder_deliveries")).one() == (
            "reminder",
            "reminder:t:2099-10-30T18:45:00",
        )
        assert connection.execute(text("SELECT alert_style FROM tasks")).scalar() == "notification"
        connection.execute(
            text(
                "INSERT INTO reminder_deliveries (id,subscription_id,kind,key,scheduled_for,status,attempts,"
                "next_attempt) VALUES ('sync','s','sync','sync:t:1','2099-10-30 19:00:00','pending',0,'2026-10-26')"
            )
        )
        command.downgrade(config, "0004")
        assert connection.execute(text("SELECT id FROM reminder_deliveries")).scalars().all() == ["d"]
        assert "snoozed_until" not in {c["name"] for c in inspect(connection).get_columns("tasks")}
        command.upgrade(config, "head")
    engine.dispose()


def test_0010_keeps_reminder_deliveries_with_foreign_keys_on(tmp_path):
    # The app's engine enforces foreign keys, and rebuilding the tasks table would cascade-delete deliveries.
    engine = create_engine("sqlite:///" + str(tmp_path / "lists.db"))
    event.listen(engine, "connect", lambda connection, _: connection.execute("PRAGMA foreign_keys=ON"))
    config = migration_config()
    with engine.begin() as connection:
        config.attributes["connection"] = connection
        command.upgrade(config, "0009")
        connection.execute(
            text("INSERT INTO users (id,apple_sub,email,name,created_at) VALUES ('u','a','e','n','2026-10-26')")
        )
        connection.execute(
            text(
                "INSERT INTO tasks (id,user_id,title,description,priority,labels,checklist,completed,created_at,"
                "updated_at,version,time_zone) VALUES ('t','u','T','',4,'[]','[]',0,'2026-10-26','2026-10-26',1,'UTC')"
            )
        )
        connection.execute(text("INSERT INTO push_subscriptions VALUES ('s','u','i','apns','n','{}','2026-10-26')"))
        connection.execute(
            text(
                "INSERT INTO reminder_deliveries (id,task_id,subscription_id,kind,key,scheduled_for,status,attempts,"
                "next_attempt) VALUES ('d','t','s','reminder','reminder:t:1','2099-10-30 18:45:00','sent',1,'2026-10-26')"
            )
        )
        command.upgrade(config, "0010")
        assert connection.execute(text("SELECT id FROM reminder_deliveries")).scalars().all() == ["d"]
        fks = {fk["referred_table"] for fk in inspect(connection).get_foreign_keys("tasks")}
        assert "headings" in fks
        command.downgrade(config, "0009")
        assert connection.execute(text("SELECT id FROM reminder_deliveries")).scalars().all() == ["d"]
        assert "heading_id" not in {c["name"] for c in inspect(connection).get_columns("tasks")}
        command.upgrade(config, "head")
        assert connection.execute(text("SELECT id FROM reminder_deliveries")).scalars().all() == ["d"]
    engine.dispose()


def test_0011_adds_history_without_touching_tasks_or_deliveries(tmp_path):
    engine = create_engine("sqlite:///" + str(tmp_path / "history.db"))
    event.listen(engine, "connect", lambda connection, _: connection.execute("PRAGMA foreign_keys=ON"))
    config = migration_config()
    with engine.begin() as connection:
        config.attributes["connection"] = connection
        command.upgrade(config, "0010")
        connection.execute(
            text("INSERT INTO users (id,apple_sub,email,name,created_at) VALUES ('u','a','e','n','2026-10-26')")
        )
        connection.execute(
            text(
                "INSERT INTO tasks (id,user_id,title,description,priority,labels,checklist,completed,created_at,"
                "updated_at,version,time_zone) VALUES ('t','u','T','',4,'[]','[]',0,'2026-10-26','2026-10-26',3,'UTC')"
            )
        )
        connection.execute(text("INSERT INTO push_subscriptions VALUES ('s','u','i','apns','n','{}','2026-10-26')"))
        connection.execute(
            text(
                "INSERT INTO reminder_deliveries (id,task_id,subscription_id,kind,key,scheduled_for,status,attempts,"
                "next_attempt) VALUES ('d','t','s','reminder','reminder:t:1','2099-10-30 18:45:00','sent',1,'2026-10-26')"
            )
        )
        command.upgrade(config, "0011")
        assert connection.execute(text("SELECT version, push_count FROM tasks")).one() == (3, 0)
        assert connection.execute(text("SELECT id FROM reminder_deliveries")).scalars().all() == ["d"]
        connection.execute(
            text(
                "INSERT INTO task_events (user_id,task_id,space,kind,source,at,data) "
                "VALUES ('u','t','personal','created','web','2026-12-07','{}')"
            )
        )
        command.downgrade(config, "0010")
        assert "push_count" not in {c["name"] for c in inspect(connection).get_columns("tasks")}
        assert "task_events" not in inspect(connection).get_table_names()
        assert connection.execute(text("SELECT id FROM reminder_deliveries")).scalars().all() == ["d"]
        command.upgrade(config, "head")
    engine.dispose()


def test_0012_and_0013_keep_existing_data_and_downgrade(tmp_path):
    engine = create_engine("sqlite:///" + str(tmp_path / "goals.db"))
    event.listen(engine, "connect", lambda connection, _: connection.execute("PRAGMA foreign_keys=ON"))
    config = migration_config()
    with engine.begin() as connection:
        config.attributes["connection"] = connection
        command.upgrade(config, "0011")
        connection.execute(
            text("INSERT INTO users (id,apple_sub,email,name,created_at) VALUES ('u','a','e','n','2026-10-26')")
        )
        connection.execute(
            text("INSERT INTO projects (id,user_id,name,color,created_at) VALUES ('p','u','P','#000000','2026-10-26')")
        )
        connection.execute(
            text(
                "INSERT INTO tasks (id,user_id,project_id,title,description,priority,labels,checklist,completed,"
                "created_at,updated_at,version,time_zone) "
                "VALUES ('t','u','p','T','',4,'[]','[]',0,'2026-10-26','2026-10-26',3,'UTC')"
            )
        )
        connection.execute(text("INSERT INTO push_subscriptions VALUES ('s','u','i','apns','n','{}','2026-10-26')"))
        connection.execute(
            text(
                "INSERT INTO reminder_deliveries (id,task_id,subscription_id,kind,key,scheduled_for,status,attempts,"
                "next_attempt) VALUES ('d','t','s','reminder','reminder:t:1','2099-10-30 18:45:00','sent',1,'2026-10-26')"
            )
        )
        connection.execute(
            text(
                "INSERT INTO notification_settings (user_id,summary_zone,time_sensitive_priority,updated_at) "
                "VALUES ('u','UTC',1,'2026-10-26')"
            )
        )
        connection.execute(
            text(
                "INSERT INTO agent_runs (id,user_id,task_id,instruction,status,summary,actions,created_at) "
                "VALUES ('r','u','t','','done','','[]','2026-10-26')"
            )
        )
        command.upgrade(config, "head")
        assert connection.execute(text("SELECT state, next_task_id FROM projects")).one() == (None, None)
        assert connection.execute(text("SELECT version, cue, effort_minutes FROM tasks")).one() == (3, None, None)
        assert connection.execute(text("SELECT followups FROM notification_settings")).scalar() == "{}"
        assert connection.execute(text("SELECT mode FROM agent_runs")).scalar() == "flesh_out"
        assert connection.execute(text("SELECT id FROM reminder_deliveries")).scalars().all() == ["d"]
        command.downgrade(config, "0011")
        assert "cue" not in {c["name"] for c in inspect(connection).get_columns("tasks")}
        assert "outcome" not in {c["name"] for c in inspect(connection).get_columns("projects")}
        assert not {"plan_drafts", "followups"} & set(inspect(connection).get_table_names())
        assert connection.execute(text("SELECT id FROM reminder_deliveries")).scalars().all() == ["d"]
        command.upgrade(config, "head")
    engine.dispose()


def test_migrations_match_the_models(tmp_path):
    from alembic.autogenerate import compare_metadata
    from alembic.migration import MigrationContext

    from tasks.db import Base

    engine = create_engine("sqlite:///" + str(tmp_path / "models.db"))
    upgrade_local_database(engine)
    with engine.connect() as connection:
        differences = compare_metadata(MigrationContext.configure(connection), Base.metadata)
    engine.dispose()
    # SQLite reflects 0010's in-place heading_id foreign key without its ON DELETE, so it shows as changed.
    heading_key = [d for d in differences if d[0] in {"add_fk", "remove_fk"} and d[1].table.name == "tasks"]
    assert len(heading_key) <= 2
    assert [d for d in differences if d not in heading_key] == []
