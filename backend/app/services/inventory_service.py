# =============================================================================
# FILE OVERVIEW: backend/app/services/inventory_service.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file tracks cake stock quantities and checks whether a requested
#   product variant (specific weight like "500G" or "1KG") can be ordered.
#   It also keeps an audit log (`InventoryTransaction`) of every stock change.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - `order_service.py` checks availability and deducts stock when an order is
#     placed, and restores stock if an order is cancelled.
#   - `bakery.py` exposes admin endpoints (`/inventory`) so staff can view and
#     manually adjust stock counts.
#
# KEY TERMS FOR VIVA:
#   - Made-to-order (`is_made_to_order`): Freshly baked when ordered, so we
#     don't restrict it by a warehouse stock count.
#   - `joinedload`: A SQLAlchemy trick to fetch the parent `Product` together
#     with `ProductVariant` in a single query instead of making many slow queries
#     (prevents the "N+1 query problem").
#   - `commit=False`: Lets `order_service.py` bundle stock deduction WITH order
#     creation into ONE safe database transaction (all succeed or all roll back).
# =============================================================================

# `Session` = DB connection; `joinedload` = load related table data in one SQL JOIN.
from sqlalchemy.orm import Session, joinedload

# Import models for stock audit logs and product weight variants.
from app.models.bakery import InventoryTransaction, ProductVariant


# -----------------------------------------------------------------------------
# CLASS: InventoryService
# -----------------------------------------------------------------------------
# WHAT: Centralizes stock reading, availability checks, and stock updates.
# WHY: Prevents overselling ready-made items and keeps a complete history of
#      every manual or order-driven stock adjustment.
# INPUTS:
#   - db (Session): Active database session.
# OUTPUTS:
#   - An `InventoryService` object for managing `ProductVariant` stock.
class InventoryService:
    # Store the database session for use by all methods below.
    def __init__(self, db: Session):
        self.db = db

    # -------------------------------------------------------------------------
    # METHOD: list_inventory
    # -------------------------------------------------------------------------
    # WHAT: Lists every product variant in the database along with its product info.
    # WHY: Powers the Admin Portal's inventory screen.
    # INPUTS: None.
    # OUTPUTS: list[ProductVariant] sorted by variant ID ascending.
    # HOW: Uses `joinedload(ProductVariant.product)` so each variant already has
    #      its parent product attached without extra database round-trips.
    def list_inventory(self) -> list[ProductVariant]:
        return self.db.query(ProductVariant).options(joinedload(ProductVariant.product)).order_by(ProductVariant.id.asc()).all()

    # -------------------------------------------------------------------------
    # METHOD: get_by_product
    # -------------------------------------------------------------------------
    # WHAT: Gets all weight/price variants belonging to one specific product.
    # WHY: Powers `GET /inventory/{product_id}` in `bakery.py`.
    # INPUTS:
    #   - product_id (int): The parent product's database ID.
    # OUTPUTS:
    #   - list[ProductVariant]: All variants for that product (empty list if none).
    # HOW: Runs a `SELECT ... WHERE product_id = <product_id>`.
    def get_by_product(self, product_id: int) -> list[ProductVariant]:
        return self.db.query(ProductVariant).filter(ProductVariant.product_id == product_id).all()

    # -------------------------------------------------------------------------
    # METHOD: check_availability
    # -------------------------------------------------------------------------
    # WHAT: Decides if a customer can buy `quantity` units of a specific variant.
    # WHY: Stops customers from ordering unavailable or out-of-stock cakes.
    # INPUTS:
    #   - variant (ProductVariant): The specific weight option being checked.
    #   - quantity (int): How many units the customer wants to buy.
    # OUTPUTS:
    #   - tuple[bool, str]: `(True/False, human-readable reason message)`.
    # HOW:
    #   1. If the variant is switched off (`is_available` is False), reject it.
    #   2. If it is baked on demand (`is_made_to_order` is True), always allow it.
    #   3. If a numeric stock limit is tracked and is lower than `quantity`, reject it.
    #   4. Otherwise, approve it as "In stock".
    def check_availability(self, variant: ProductVariant, quantity: int) -> tuple[bool, str]:
        # Hard block if admin marked this weight unavailable.
        if not variant.is_available:
            return False, f"Weight {variant.weight} is currently unavailable."
        # Made-to-order cakes are baked fresh, so they don't run out of shelf stock.
        if variant.is_made_to_order:
            return True, "Available (made to order)"
        # Ready-made items: verify tracked stock is enough for requested quantity.
        if variant.stock_quantity is not None and variant.stock_quantity < quantity:
            return False, f"Insufficient stock for {variant.weight}. Available: {variant.stock_quantity}"
        return True, "In stock"

    # -------------------------------------------------------------------------
    # METHOD: adjust_stock
    # -------------------------------------------------------------------------
    # WHAT: Adds or subtracts stock for a variant and logs the change in the
    #       `InventoryTransaction` audit table.
    # WHY: Tracks why stock moved (e.g., "-2 Order deduction", "+5 Admin adjustment",
    #      "+2 Order cancelled stock restore").
    # INPUTS:
    #   - variant_id (int): ID of the `ProductVariant` to update.
    #   - change_amount (int): Positive to add stock, negative to deduct stock.
    #   - reason (str): Short text explaining why stock changed.
    #   - commit (bool): If True (default), saves right away. If False, leaves it
    #                    staged so a caller (like `create_order`) can commit everything together.
    # OUTPUTS:
    #   - ProductVariant | None: The updated variant, or `None` if ID wasn't found.
    # HOW:
    #   1. Find the variant row; return `None` if missing.
    #   2. If not made-to-order, update `stock_quantity` while clamping at 0 using `max(0, ...)`
    #      so stock can never become negative.
    #   3. Insert an `InventoryTransaction` audit log entry.
    #   4. Commit and refresh only if `commit=True`.
    def adjust_stock(self, variant_id: int, change_amount: int, reason: str, commit: bool = True) -> ProductVariant | None:
        # Look up the variant row by its primary key ID.
        variant = self.db.query(ProductVariant).filter(ProductVariant.id == variant_id).first()
        if not variant:
            return None
        # Only alter numeric stock counts for ready-made (non made-to-order) variants.
        if not variant.is_made_to_order:
            # Treat `None` stock as `0` so math doesn't crash.
            current = variant.stock_quantity or 0
            # `max(0, ...)` ensures stock never drops below zero.
            variant.stock_quantity = max(0, current + change_amount)
        # Always record an audit trail entry for transparency and debugging.
        self.db.add(InventoryTransaction(variant_id=variant.id, change_amount=change_amount, reason=reason))
        # Commit right away for standalone admin edits; skip commit when inside a larger transaction.
        if commit:
            self.db.commit()
            self.db.refresh(variant)
        return variant
