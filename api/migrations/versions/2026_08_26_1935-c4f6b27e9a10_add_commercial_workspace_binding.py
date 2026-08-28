"""add commercial workspace singleton binding

Revision ID: c4f6b27e9a10
Revises: 89919253ca7a
Create Date: 2026-08-26 19:35:00

"""

import sqlalchemy as sa
from alembic import op

from models.types import StringUUID

revision = "c4f6b27e9a10"
down_revision = "89919253ca7a"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table("commercial_workspace_binding",
        sa.Column("singleton_key", sa.Integer(), nullable=False),
        sa.Column("tenant_id", StringUUID(), nullable=False),
        sa.CheckConstraint("singleton_key = 1", name="commercial_workspace_binding_singleton_check"),
        sa.ForeignKeyConstraint(["tenant_id"], ["tenants.id"], ondelete="RESTRICT"),
        sa.PrimaryKeyConstraint("singleton_key"),
        sa.UniqueConstraint("tenant_id", name="commercial_workspace_binding_tenant_unique"),
    )

    # Preserve a compatible existing Community installation. Multiple existing
    # workspaces are deliberately left unbound so runtime reports an explicit
    # state error without deleting or selecting user data.
    if not op.get_context().as_sql:
        connection = op.get_bind()
        tenant_ids = list(connection.execute(sa.text("SELECT id FROM tenants LIMIT 2")).scalars())
        if len(tenant_ids) == 1:
            connection.execute(
                sa.text(
                    "INSERT INTO commercial_workspace_binding (singleton_key, tenant_id) "
                    "VALUES (1, :tenant_id)"
                ),
                {"tenant_id": tenant_ids[0]},
            )


def downgrade() -> None:
    op.drop_table("commercial_workspace_binding")
