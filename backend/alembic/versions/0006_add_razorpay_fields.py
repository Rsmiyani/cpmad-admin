"""Add Razorpay payment link columns to orders

Revision ID: 0006_add_razorpay_fields
Revises: 0005_catalogue_pricing
Create Date: 2026-12-23
"""

from alembic import op
import sqlalchemy as sa

revision = "0006_add_razorpay_fields"
down_revision = "0005_catalogue_pricing"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("orders") as batch_op:
        batch_op.add_column(sa.Column("razorpay_payment_link_id", sa.String(length=64), nullable=True))
        batch_op.add_column(sa.Column("razorpay_payment_link_url", sa.String(length=500), nullable=True))
        batch_op.add_column(sa.Column("razorpay_payment_id", sa.String(length=64), nullable=True))
        batch_op.create_index("ix_orders_razorpay_payment_link_id", ["razorpay_payment_link_id"])
        batch_op.create_index("ix_orders_razorpay_payment_id", ["razorpay_payment_id"])


def downgrade() -> None:
    with op.batch_alter_table("orders") as batch_op:
        batch_op.drop_index("ix_orders_razorpay_payment_id")
        batch_op.drop_index("ix_orders_razorpay_payment_link_id")
        batch_op.drop_column("razorpay_payment_id")
        batch_op.drop_column("razorpay_payment_link_url")
        batch_op.drop_column("razorpay_payment_link_id")
