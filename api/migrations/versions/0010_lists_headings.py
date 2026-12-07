"""Lists and headings. A project can be a list, and tasks can sit under a named heading in their project."""

import sqlalchemy as sa
from alembic import op

revision = "0010"
down_revision = "0009"


def sqlite():
    return op.get_bind().dialect.name == "sqlite"


def upgrade():
    op.add_column("projects", sa.Column("kind", sa.String(10), nullable=False, server_default="project"))
    op.create_index("ix_projects_kind", "projects", ["kind"])
    op.create_table(
        "headings",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("user_id", sa.String(36), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("project_id", sa.String(36), sa.ForeignKey("projects.id", ondelete="CASCADE"), nullable=False),
        sa.Column("name", sa.String(100), nullable=False),
        sa.Column("position", sa.Integer, nullable=False, server_default="0"),
        sa.Column("created_at", sa.DateTime, nullable=False),
    )
    op.create_index("ix_headings_user_id", "headings", ["user_id"])
    op.create_index("ix_headings_project_id", "headings", ["project_id"])
    if sqlite():
        # SQLite adds a referencing column in place. Rebuilding tasks instead would drop the old table, and with
        # foreign keys on, that deletes every reminder delivery that points at a task.
        op.execute("ALTER TABLE tasks ADD COLUMN heading_id VARCHAR(36) REFERENCES headings (id) ON DELETE SET NULL")
    else:
        op.add_column("tasks", sa.Column("heading_id", sa.String(36), nullable=True))
        op.create_foreign_key("fk_tasks_heading_id", "tasks", "headings", ["heading_id"], ["id"], ondelete="SET NULL")
    op.create_index("ix_tasks_heading_id", "tasks", ["heading_id"])


def downgrade():
    op.drop_index("ix_tasks_heading_id", table_name="tasks")
    if sqlite():
        # SQLite can only drop a referencing column by rebuilding tasks, which deletes the deliveries that point
        # at tasks. Set them aside and put them back.
        op.execute("CREATE TEMPORARY TABLE kept_deliveries AS SELECT * FROM reminder_deliveries")
        with op.batch_alter_table("tasks") as batch:
            batch.drop_column("heading_id")
        op.execute("INSERT OR IGNORE INTO reminder_deliveries SELECT * FROM kept_deliveries")
        op.execute("DROP TABLE kept_deliveries")
    else:
        op.drop_constraint("fk_tasks_heading_id", "tasks", type_="foreignkey")
        op.drop_column("tasks", "heading_id")
    op.drop_table("headings")
    op.drop_index("ix_projects_kind", table_name="projects")
    op.drop_column("projects", "kind")
