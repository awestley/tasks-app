"""Project icons. A project or list can show a chosen icon in place of its # or progress pie."""

import sqlalchemy as sa
from alembic import op

revision = "0015"
down_revision = "0014"


def upgrade():
    # Added in place on SQLite too: a nullable column with no default needs no table rebuild.
    op.add_column("projects", sa.Column("icon", sa.String(20), nullable=True))


def downgrade():
    # A plain DROP COLUMN (SQLite 3.35 and later). A batch rebuild would drop projects, and with foreign keys on
    # that deletes every heading.
    op.drop_column("projects", "icon")
