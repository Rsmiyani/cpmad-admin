# =============================================================================
# FILE OVERVIEW: backend/app/services/order_service.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file is the "heart" of order management in BakeBridge. It creates new
#   orders, calculates exact totals on the server (never trusting prices sent by
#   a user!), deducts/restores stock, enforces valid order status transitions,
#   and supports modifying, rescheduling, cancelling, and updating payment status.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - Both the Admin Dashboard (`bakery.py`) and the WhatsApp chatbot
#     (`backend_client.py`) create and manage orders through `OrderService`.
#
# KEY TERMS FOR VIVA:
#   - State Machine (`ALLOWED_TRANSITIONS`): A strict map defining which status
#     changes are legal (e.g., `PENDING` -> `CONFIRMED` is allowed, but
#     `COMPLETED` -> `PENDING` is forbidden!).
#   - Server-side pricing: We ALWAYS calculate item prices from our database
#     (never from client input) so hackers cannot tamper with prices.
#   - Idempotency key: Prevents duplicate orders if a user taps "Confirm" twice
#     or a network retry resends the same request.
#   - Atomic transaction (`try` / `commit` / `rollback`): Creating the `Order`,
#     adding `OrderItem` rows, and deducting stock all succeed together OR all
#     undo together if ANY step fails!
#   - Snapshot columns (`product_name_snapshot`, `unit_price_snapshot`): Save
#     the exact name and price at purchase time so future menu edits never change
#     old order receipts.
# =============================================================================

# `Decimal` keeps rupee calculations exact (avoids floating-point rounding bugs).
from decimal import Decimal
# `uuid` generates short random codes for unique order numbers (e.g., `BB3F9A12`).
import uuid
# `Session` = DB connection; `joinedload` = eager-load order line items in one query.
from sqlalchemy.orm import Session, joinedload

# Database models.
from app.models.bakery import Order, OrderItem, Product, ProductVariant
# Helper services for customers and stock management.
from app.services.customer_service import CustomerService
from app.services.inventory_service import InventoryService
# Helpers for Option A proportional-weight catalogue cakes (e.g., price scales from min weight up to 5 KG).
from app.utils.pricing import (
    DEFAULT_MAX_WEIGHT_G,
    DEFAULT_WEIGHT_STEP_G,
    calculate_proportional_price,
    format_weight_label,
    parse_weight_to_grams,
)

# Order lifecycle state machine: maps CURRENT status -> set of ALLOWED next statuses.
# Example: A COMPLETED or CANCELLED order maps to `set()` (empty) — it cannot change again!
ALLOWED_TRANSITIONS: dict[str, set[str]] = {
    "PENDING": {"CONFIRMED", "CANCELLED"},
    "CONFIRMED": {"PREPARING", "CANCELLED"},
    "PREPARING": {"READY", "CANCELLED"},
    "READY": {"DISPATCHED", "COMPLETED"},
    "DISPATCHED": {"COMPLETED"},
    "COMPLETED": set(),
    "CANCELLED": set(),
}

# Allowlist of valid payment states an order can have.
ALLOWED_PAYMENT_STATUSES: set[str] = {
    "PAYMENT_PENDING",
    "PARTIAL",
    "PAID",
    "REFUNDED",
}


# -----------------------------------------------------------------------------
# CLASS: OrderService
# -----------------------------------------------------------------------------
# WHAT: Centralizes all business rules and database queries for orders.
# WHY: Guarantees WhatsApp orders and Admin orders follow the exact same pricing,
#      inventory, and status-transition rules.
class OrderService:
    # Store DB session and compose `CustomerService` + `InventoryService` helpers.
    def __init__(self, db: Session):
        self.db = db
        self.customers = CustomerService(db)
        self.inventory = InventoryService(db)

    # -------------------------------------------------------------------------
    # METHOD: list_orders
    # -------------------------------------------------------------------------
    # WHAT: Fetches all orders (with their line items preloaded), newest first.
    # WHY: Powers the Admin Portal's Orders table.
    def list_orders(self) -> list[Order]:
        return self.db.query(Order).options(joinedload(Order.items)).order_by(Order.id.desc()).all()

    # -------------------------------------------------------------------------
    # METHOD: get_by_id
    # -------------------------------------------------------------------------
    # WHAT: Finds one order by its numeric database primary key `id`.
    # INPUTS: order_id (int).
    # OUTPUTS: Order | None (with `.items` preloaded).
    def get_by_id(self, order_id: int) -> Order | None:
        return self.db.query(Order).options(joinedload(Order.items)).filter(Order.id == order_id).first()

    # -------------------------------------------------------------------------
    # METHOD: get_by_order_number
    # -------------------------------------------------------------------------
    # WHAT: Finds one order by its human-readable order code (e.g., `"BB3F9A12"`).
    # INPUTS: order_number (str) — trimmed and uppercased automatically.
    # OUTPUTS: Order | None.
    def get_by_order_number(self, order_number: str) -> Order | None:
        return (
            self.db.query(Order)
            .options(joinedload(Order.items))
            .filter(Order.order_number == order_number.strip().upper())
            .first()
        )

    # -------------------------------------------------------------------------
    # METHOD: get_by_ref
    # -------------------------------------------------------------------------
    # WHAT: Smart lookup that accepts EITHER a numeric DB ID (e.g. `42`) OR an
    #       order code string (e.g. `"BB3F9A12"`).
    # WHY: API endpoints like `/orders/{order_ref}` can conveniently accept both!
    # INPUTS: order_ref (str | int).
    # OUTPUTS: Order | None.
    # HOW: If `ref` contains only digits, try `get_by_id` first; otherwise (or if
    #      no numeric match exists) try `get_by_order_number`.
    def get_by_ref(self, order_ref: str | int) -> Order | None:
        ref = str(order_ref).strip()
        if not ref:
            return None
        if ref.isdigit():
            by_id = self.get_by_id(int(ref))
            if by_id:
                return by_id
        return self.get_by_order_number(ref)

    # -------------------------------------------------------------------------
    # METHOD: create_order
    # -------------------------------------------------------------------------
    # WHAT: Validates items, computes server-side prices, deducts stock, and saves
    #       a new `Order` + its `OrderItem` rows atomically in one transaction.
    # WHY: Prevents double orders, tampered prices, and overselling stock.
    # INPUTS:
    #   - whatsapp_number (str): Customer's phone number.
    #   - items (list[dict]): Each dict has `product_id`, `quantity`, and weight/variant info.
    #   - fulfilment_type (str): `"pickup"` (default) or `"delivery"`.
    #   - delivery_address / requested_datetime / customer_name: Optional order details.
    #   - order_source (str): `"whatsapp"` or `"admin"`.
    #   - idempotency_key (str | None): Optional duplicate-prevention token.
    # OUTPUTS:
    #   - Order: The newly created (or previously created, if idempotent) Order row.
    # HOW (step-by-step):
    #   1. If `idempotency_key` matches an existing order, return it immediately.
    #   2. Reject empty orders (`if not items`).
    #   3. Get or create the `Customer` row from `whatsapp_number`.
    #   4. Inside a `try` block, loop over every requested item:
    #      - Verify product exists and is active, and `qty > 0`.
    #      - Option A (catalogue cake): parse weight in grams and calculate exact
    #        proportional price server-side.
    #      - Option B (standard variant product): find matching `ProductVariant` by
    #        `variant_id` or `weight`, check stock availability, and stage stock deduction
    #        with `commit=False`.
    #   5. Generate unique `BBxxxxxx` order number, add `Order`, `flush()` to get `order.id`,
    #      attach `order.id` to each `OrderItem`, add them all, and `commit()`.
    #   6. If ANY error occurs anywhere above, `db.rollback()` undoes EVERYTHING cleanly!
    def create_order(
        self,
        whatsapp_number: str,
        items: list[dict],
        fulfilment_type: str = "pickup",
        delivery_address: str | None = None,
        requested_datetime: str | None = None,
        customer_name: str | None = None,
        order_source: str = "whatsapp",
        idempotency_key: str | None = None,
    ) -> Order:
        # Idempotency guard: return the already-created order if this key was used before.
        if idempotency_key:
            existing = self.db.query(Order).filter(Order.idempotency_key == idempotency_key).first()
            if existing:
                return existing

        # Reject empty carts immediately.
        if not items:
            raise ValueError("Order must contain at least one item.")

        # Reuse existing customer record or create one automatically.
        customer = self.customers.get_or_create_by_phone(whatsapp_number, name=customer_name)
        subtotal = Decimal("0.00")
        total_qty = 0
        order_items: list[OrderItem] = []

        # Atomic transaction block: either ALL items & stock changes save, or NONE do.
        try:
            for req_item in items:
                product = self.db.query(Product).filter(Product.id == req_item["product_id"]).first()
                if not product or not product.is_active:
                    raise ValueError(f"Product {req_item['product_id']} is not available.")

                variant_id = req_item.get("variant_id")
                raw_weight = req_item.get("selected_weight")
                raw_weight_g = req_item.get("selected_weight_g")
                qty = int(req_item["quantity"])
                if qty <= 0:
                    raise ValueError("Quantity must be positive.")

                # Option A: proportional-weight catalogue cakes (server-side min..5 KG validation)
                if product.is_catalogue_item and product.min_weight_g is not None:
                    if product.base_price is None:
                        raise ValueError(f"Price not configured for {product.product_code}.")
                    # Prefer explicit grams; otherwise parse label text like "1.5 KG" -> 1500.
                    weight_g = (
                        int(raw_weight_g)
                        if raw_weight_g is not None
                        else parse_weight_to_grams(raw_weight)
                    )
                    if weight_g is None:
                        raise ValueError(f"Weight is required for {product.product_code}.")

                    # Always calculate proportional price on the server so totals can't be spoofed.
                    unit_price = calculate_proportional_price(
                        min_weight_g=product.min_weight_g,
                        base_price=product.base_price,
                        selected_weight_g=weight_g,
                        max_weight_g=product.max_weight_g or DEFAULT_MAX_WEIGHT_G,
                        weight_step_g=product.weight_step_g or DEFAULT_WEIGHT_STEP_G,
                    )
                    selected_label = format_weight_label(weight_g)
                    line_total = unit_price * qty
                    subtotal += line_total
                    total_qty += qty

                    # Save snapshot of name, weight, and unit price at time of purchase.
                    order_items.append(
                        OrderItem(
                            product_id=product.id,
                            product_code=product.product_code,
                            product_name_snapshot=product.name or product.product_code,
                            selected_weight=selected_label,
                            quantity=qty,
                            unit_price_snapshot=unit_price,
                            line_total=line_total,
                        )
                    )
                    # Skip the fixed-variant branch below and move to the next item.
                    continue

                # Option B: standard product with explicit `ProductVariant` rows (e.g., 500G, 1KG).
                if variant_id is not None:
                    variant = (
                        self.db.query(ProductVariant)
                        .filter(
                            ProductVariant.id == int(variant_id),
                            ProductVariant.product_id == product.id,
                        )
                        .first()
                    )
                    if not variant:
                        raise ValueError(f"Variant {variant_id} not found for {product.product_code}.")
                elif raw_weight:
                    weight = str(raw_weight).strip().upper()
                    variant = (
                        self.db.query(ProductVariant)
                        .filter(ProductVariant.product_id == product.id, ProductVariant.weight == weight)
                        .first()
                    )
                else:
                    raise ValueError(f"Variant or weight is required for {product.product_code}.")

                if not variant or variant.price is None:
                    label = raw_weight or variant_id
                    raise ValueError(f"Price not configured for {product.product_code} ({label}).")

                # Verify this variant is available and has enough stock for `qty`.
                ok, msg = self.inventory.check_availability(variant, qty)
                if not ok:
                    raise ValueError(msg)

                unit_price = Decimal(variant.price)
                line_total = unit_price * qty
                subtotal += line_total
                total_qty += qty

                order_items.append(
                    OrderItem(
                        product_id=product.id,
                        product_code=product.product_code,
                        product_name_snapshot=product.name or product.product_code,
                        selected_weight=variant.weight,
                        quantity=qty,
                        unit_price_snapshot=unit_price,
                        line_total=line_total,
                    )
                )
                # `commit=False` stages the stock deduction inside THIS transaction instead of committing early.
                self.inventory.adjust_stock(variant.id, -qty, f"Order deduction", commit=False)

            # Generate a short readable order code like `"BB4A9C1E"`.
            order_number = f"BB{uuid.uuid4().hex[:6].upper()}"
            order = Order(
                order_number=order_number,
                customer_id=customer.id,
                total_quantity=total_qty,
                subtotal=subtotal,
                additional_charges=Decimal("0.00"),
                discount=Decimal("0.00"),
                final_total=subtotal,
                fulfilment_type=fulfilment_type,
                delivery_address=delivery_address,
                requested_datetime=requested_datetime,
                order_source=order_source,
                idempotency_key=idempotency_key,
            )
            self.db.add(order)
            # `flush()` sends INSERT temporarily so SQLAlchemy populates `order.id` for child items.
            self.db.flush()
            for oi in order_items:
                oi.order_id = order.id
                self.db.add(oi)
            # Single atomic commit saves Order + OrderItems + stock deductions together.
            self.db.commit()
            self.db.refresh(order)
            return order
        except Exception:
            # Undo every staged DB change if ANY step threw an error.
            self.db.rollback()
            raise

    # -------------------------------------------------------------------------
    # METHOD: _restore_order_stock
    # -------------------------------------------------------------------------
    # WHAT: Adds deducted item quantities back into stock when an order is cancelled.
    # WHY: Prevents cancelled orders from permanently reducing available inventory.
    # INPUTS: order (Order).
    # HOW: Loops through `order.items`, skips custom items (`product_id` is None)
    #      and made-to-order variants, and calls `adjust_stock(+qty, ..., commit=False)`
    #      so it commits atomically with the status change.
    def _restore_order_stock(self, order: Order) -> None:
        for item in order.items:
            if not item.product_id:
                continue
            variant = (
                self.db.query(ProductVariant)
                .filter(
                    ProductVariant.product_id == item.product_id,
                    ProductVariant.weight == item.selected_weight,
                )
                .first()
            )
            if variant and not variant.is_made_to_order:
                self.inventory.adjust_stock(
                    variant.id,
                    item.quantity,
                    f"Order {order.order_number} cancelled stock restore",
                    commit=False,
                )

    # -------------------------------------------------------------------------
    # METHOD: update_status
    # -------------------------------------------------------------------------
    # WHAT: Moves an order to a new lifecycle status after checking `ALLOWED_TRANSITIONS`.
    # WHY: Stops impossible jumps (like marking a `CANCELLED` order `DELIVERED`).
    # INPUTS: order_id (int), new_status (str).
    # OUTPUTS: Updated `Order` row.
    # HOW: Check order exists -> check transition is legal -> restore stock if
    #      transitioning into `CANCELLED` -> commit and refresh.
    def update_status(self, order_id: int, new_status: str) -> Order:
        order = self.get_by_id(order_id)
        if not order:
            raise ValueError("Order not found.")
        target = new_status.strip().upper()
        # Reject any jump not listed in the `ALLOWED_TRANSITIONS` state machine.
        if target not in ALLOWED_TRANSITIONS.get(order.order_status, set()):
            raise ValueError(f"Invalid transition from {order.order_status} to {target}.")
        if target == "CANCELLED" and order.order_status != "CANCELLED":
            self._restore_order_stock(order)
        order.order_status = target
        self.db.commit()
        self.db.refresh(order)
        return order

    # -------------------------------------------------------------------------
    # METHOD: update_payment_status
    # -------------------------------------------------------------------------
    # WHAT: Updates an order's payment status (e.g., `PAYMENT_PENDING` -> `PAID`).
    # WHY: Validates against `ALLOWED_PAYMENT_STATUSES` so typos can't corrupt reports.
    # INPUTS: order_id (int), payment_status (str).
    # OUTPUTS: Updated `Order` row.
    def update_payment_status(self, order_id: int, payment_status: str) -> Order:
        order = self.get_by_id(order_id)
        if not order:
            raise ValueError("Order not found.")
        target = payment_status.strip().upper()
        if target not in ALLOWED_PAYMENT_STATUSES:
            raise ValueError(
                f"Invalid payment status '{payment_status}'. Allowed: {', '.join(sorted(ALLOWED_PAYMENT_STATUSES))}."
            )
        order.payment_status = target
        self.db.commit()
        self.db.refresh(order)
        return order

    # -------------------------------------------------------------------------
    # METHOD: modify_order
    # -------------------------------------------------------------------------
    # WHAT: Updates an order's `final_total`, `requested_datetime`, and/or `delivery_address`.
    # WHY: Lets admins adjust delivery charges, discounts, time, or address after booking.
    # INPUTS: order_id (int) plus keyword-only optional fields to update.
    # OUTPUTS: Updated `Order` row.
    # NOTE: Empty strings on datetime/address become `None`; `final_total` cannot be negative.
    def modify_order(
        self,
        order_id: int,
        *,
        final_total: float | None = None,
        requested_datetime: str | None = None,
        delivery_address: str | None = None,
    ) -> Order:
        order = self.get_by_id(order_id)
        if not order:
            raise ValueError("Order not found.")
        if final_total is not None:
            new_total = Decimal(str(final_total)).quantize(Decimal("0.01"))
            if new_total < 0:
                raise ValueError("final_total must be >= 0.")
            order.final_total = new_total
        if requested_datetime is not None:
            order.requested_datetime = requested_datetime.strip() or None
        if delivery_address is not None:
            order.delivery_address = delivery_address.strip() or None
        self.db.commit()
        self.db.refresh(order)
        return order

    # -------------------------------------------------------------------------
    # METHOD: reschedule_order
    # -------------------------------------------------------------------------
    # WHAT: Changes an order's pickup/delivery date & time (`requested_datetime`).
    # WHY: Quick dedicated operation for rescheduling without touching total or address.
    # INPUTS: order_id (int), requested_datetime (str — must not be blank).
    # OUTPUTS: Updated `Order` row.
    def reschedule_order(self, order_id: int, requested_datetime: str) -> Order:
        order = self.get_by_id(order_id)
        if not order:
            raise ValueError("Order not found.")
        cleaned = (requested_datetime or "").strip()
        if not cleaned:
            raise ValueError("requested_datetime is required.")
        order.requested_datetime = cleaned
        self.db.commit()
        self.db.refresh(order)
        return order

    # -------------------------------------------------------------------------
    # METHOD: cancel_order
    # -------------------------------------------------------------------------
    # WHAT: Convenience shortcut that cancels an order using `update_status`.
    # WHY: Reuses all state-machine checks and automatic stock restoration logic!
    def cancel_order(self, order_id: int) -> Order:
        return self.update_status(order_id, "CANCELLED")
