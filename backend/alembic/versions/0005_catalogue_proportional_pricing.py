"""Add proportional catalogue pricing columns to products

Revision ID: 0005_catalogue_pricing
Revises: 0004_bakery_tables
Create Date: 2026-12-22
"""

from alembic import op
import sqlalchemy as sa

revision = "0005_catalogue_pricing"
down_revision = "0004_bakery_tables"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("products") as batch_op:
        batch_op.add_column(sa.Column("min_weight_g", sa.Integer(), nullable=True))
        batch_op.add_column(sa.Column("max_weight_g", sa.Integer(), nullable=True))
        batch_op.add_column(sa.Column("weight_step_g", sa.Integer(), nullable=True))
        batch_op.add_column(sa.Column("base_price", sa.Numeric(precision=10, scale=2), nullable=True))
        batch_op.add_column(
            sa.Column(
                "is_catalogue_item",
                sa.Boolean(),
                nullable=False,
                server_default=sa.false(),
            )
        )


def downgrade() -> None:
    with op.batch_alter_table("products") as batch_op:
        batch_op.drop_column("is_catalogue_item")
        batch_op.drop_column("base_price")
        batch_op.drop_column("weight_step_g")
        batch_op.drop_column("max_weight_g")
        batch_op.drop_column("min_weight_g")
