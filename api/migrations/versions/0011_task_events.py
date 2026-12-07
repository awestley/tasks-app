"""Task history for deep think's baseline: an event per task change, a push count per task, and the rollout phase."""

import sqlalchemy as sa
from alembic import op

revision = "0011"
down_revision = "0010"


def upgrade():
    op.create_table(
        "task_events",
        sa.Column("id", sa.Integer, primary_key=True, autoincrement=True),
        sa.Column("user_id", sa.String(36), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("task_id", sa.String(36), nullable=False),
        sa.Column("project_id", sa.String(36), nullable=True),
        sa.Column("space", sa.String(10), nullable=False, server_default="personal"),
        sa.Column("kind", sa.String(20), nullable=False),
        sa.Column("source", sa.String(10), nullable=False, server_default="api"),
        sa.Column("at", sa.DateTime, nullable=False),
        sa.Column("data", sa.JSON, nullable=False),
    )
    op.create_index("ix_task_events_user_id", "task_events", ["user_id"])
    op.create_index("ix_task_events_task_id", "task_events", ["task_id"])
    op.create_index("ix_task_events_at", "task_events", ["at"])
    # A plain column needs no table rebuild on SQLite, so the deliveries that reference tasks are untouched.
    op.add_column("tasks", sa.Column("push_count", sa.Integer, nullable=False, server_default="0"))
    op.create_table(
        "planning_settings",
        sa.Column("user_id", sa.String(36), sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("phase", sa.Integer, nullable=False, server_default="0"),
        sa.Column("updated_at", sa.DateTime, nullable=False),
    )


def downgrade():
    op.drop_table("planning_settings")
    # Outside batch mode, so SQLite (3.35 or later) drops the column in place instead of rebuilding tasks.
    op.drop_column("tasks", "push_count")
    op.drop_index("ix_task_events_at", table_name="task_events")
    op.drop_index("ix_task_events_task_id", table_name="task_events")
    op.drop_index("ix_task_events_user_id", table_name="task_events")
    op.drop_table("task_events")
