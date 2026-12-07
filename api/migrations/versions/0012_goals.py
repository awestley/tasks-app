"""Deep think goals: a project can have an outcome, a why, a state, a final task and a next step; a task can have
a cue, an effort guess and the plan draft it came from; and proposed plans are kept as drafts."""

import sqlalchemy as sa
from alembic import op

revision = "0012"
down_revision = "0011"

# Names and types, not Column objects: a Column belongs to the first table it is added to.
PROJECT_COLUMNS = (
    ("outcome", sa.Text),
    ("why", lambda: sa.String(300)),
    ("state", lambda: sa.String(10)),
    ("final_task_id", lambda: sa.String(36)),
    ("next_task_id", lambda: sa.String(36)),
)
TASK_COLUMNS = (("cue", lambda: sa.String(300)), ("effort_minutes", sa.Integer), ("origin", lambda: sa.String(36)))


def upgrade():
    # Plain columns without foreign keys, so SQLite adds them in place and never rebuilds tasks or projects
    # (a rebuild would cascade-delete the reminder deliveries that reference tasks).
    for name, kind in PROJECT_COLUMNS:
        op.add_column("projects", sa.Column(name, kind(), nullable=True))
    for name, kind in TASK_COLUMNS:
        op.add_column("tasks", sa.Column(name, kind(), nullable=True))
    op.create_table(
        "plan_drafts",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("user_id", sa.String(36), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("project_id", sa.String(36), sa.ForeignKey("projects.id", ondelete="SET NULL"), nullable=True),
        sa.Column("name", sa.String(100), nullable=True),
        sa.Column("kind", sa.String(20), nullable=False, server_default="deep_think"),
        sa.Column("space", sa.String(10), nullable=False, server_default="personal"),
        sa.Column("outcome", sa.Text, nullable=True),
        sa.Column("why", sa.String(300), nullable=True),
        sa.Column("confidence", sa.Integer, nullable=True),
        sa.Column("obstacle", sa.Text, nullable=True),
        sa.Column("assumptions", sa.JSON, nullable=False),
        sa.Column("items", sa.JSON, nullable=False),
        sa.Column("status", sa.String(10), nullable=False, server_default="open"),
        sa.Column("created_at", sa.DateTime, nullable=False),
        sa.Column("applied_at", sa.DateTime, nullable=True),
    )
    op.create_index("ix_plan_drafts_user_id", "plan_drafts", ["user_id"])
    op.create_index("ix_plan_drafts_project_id", "plan_drafts", ["project_id"])


def downgrade():
    op.drop_index("ix_plan_drafts_project_id", table_name="plan_drafts")
    op.drop_index("ix_plan_drafts_user_id", table_name="plan_drafts")
    op.drop_table("plan_drafts")
    # Outside batch mode, so SQLite (3.35 or later) drops each column in place.
    for name, _ in reversed(TASK_COLUMNS):
        op.drop_column("tasks", name)
    for name, _ in reversed(PROJECT_COLUMNS):
        op.drop_column("projects", name)
