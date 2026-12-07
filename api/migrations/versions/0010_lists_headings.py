"""Lists and headings. A project can be a list, and tasks can sit under a named heading in their project."""

import sqlalchemy as sa
from alembic import op

revision = "0010"
down_revision = "0009"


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
    with op.batch_alter_table("tasks") as batch:
        batch.add_column(sa.Column("heading_id", sa.String(36), nullable=True))
        batch.create_foreign_key("fk_tasks_heading_id", "headings", ["heading_id"], ["id"], ondelete="SET NULL")
        batch.create_index("ix_tasks_heading_id", ["heading_id"])


def downgrade():
    with op.batch_alter_table("tasks") as batch:
        batch.drop_index("ix_tasks_heading_id")
        batch.drop_constraint("fk_tasks_heading_id", type_="foreignkey")
        batch.drop_column("heading_id")
    op.drop_table("headings")
    op.drop_index("ix_projects_kind", table_name="projects")
    op.drop_column("projects", "kind")
