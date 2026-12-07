"""Deep think follow-ups (a daily check-in time, each kind's state, and one row per follow-up sent), and the
agent run fields the Stuck action needs to return a proposal instead of changing the task."""

import sqlalchemy as sa
from alembic import op

revision = "0013"
down_revision = "0012"


def upgrade():
    op.add_column("notification_settings", sa.Column("checkin_time", sa.String(5), nullable=True))
    op.add_column("notification_settings", sa.Column("followups", sa.JSON, nullable=False, server_default="{}"))
    op.create_table(
        "followups",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("user_id", sa.String(36), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("kind", sa.String(10), nullable=False),
        sa.Column("task_id", sa.String(36), sa.ForeignKey("tasks.id", ondelete="CASCADE"), nullable=True),
        sa.Column("space", sa.String(10), nullable=False),
        sa.Column("key", sa.String(120), nullable=False),
        sa.Column("scheduled_for", sa.DateTime, nullable=False),
        sa.Column("sent_at", sa.DateTime, nullable=True),
        sa.Column("answered_at", sa.DateTime, nullable=True),
        sa.Column("answer", sa.String(12), nullable=True),
        sa.Column("created_at", sa.DateTime, nullable=False),
        sa.UniqueConstraint("user_id", "key", name="uq_followup_key"),
    )
    op.create_index("ix_followups_user_id", "followups", ["user_id"])
    op.create_index("ix_followups_task_id", "followups", ["task_id"])
    op.add_column("agent_runs", sa.Column("mode", sa.String(12), nullable=False, server_default="flesh_out"))
    op.add_column("agent_runs", sa.Column("proposal", sa.JSON, nullable=True))
    op.add_column("agent_runs", sa.Column("proposal_status", sa.String(10), nullable=True))


def downgrade():
    op.drop_column("agent_runs", "proposal_status")
    op.drop_column("agent_runs", "proposal")
    op.drop_column("agent_runs", "mode")
    op.drop_index("ix_followups_task_id", table_name="followups")
    op.drop_index("ix_followups_user_id", table_name="followups")
    op.drop_table("followups")
    op.drop_column("notification_settings", "followups")
    op.drop_column("notification_settings", "checkin_time")
