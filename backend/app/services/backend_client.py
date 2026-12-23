# =============================================================================
# FILE OVERVIEW: backend/app/services/backend_client.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file acts as a "bridge" (adapter) allowing the WhatsApp chatbot to
#   read the cake catalogue, place orders, check order status, cancel orders,
#   and convert approved custom cake quotes into real orders.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - Originally, the WhatsApp bot might have talked to the main backend over
#     HTTP. Because both live in the same FastAPI app now, `MainBackendClient`
#     calls `ProductService` and `OrderService` directly in-process (faster and
#     more reliable!).
#   - It formats DB objects into clean Python dicts tailored for the bot.
#
# KEY TERMS FOR VIVA:
#   - Adapter Pattern: A wrapper class that translates data between two parts
#     of an app (here: DB services <-> WhatsApp bot logic).
#   - Idempotency key: A unique tag (like `"custom:CC-1234"`) that guarantees
#     clicking "Accept" twice on WhatsApp does NOT create two duplicate orders!
#   - Snapshot fields: `product_name_snapshot` and `unit_price_snapshot` freeze
#     the name and price at the moment of purchase so future menu edits don't
#     rewrite old receipts.
# =============================================================================

# `Decimal` prevents floating-point rounding bugs when dealing with prices.
from decimal import Decimal
# `uuid` generates short random unique codes for custom cake order numbers (`BB-C-XXXXXX`).
import uuid
# SQLAlchemy database session type.
from sqlalchemy.orm import Session

# Database models.
from app.models.bakery import Order, OrderItem
from app.models.custom_cake import CustomCakeRequest
# Core business-logic services.
from app.services.customer_service import CustomerService, normalize_phone
from app.services.order_service import OrderService
from app.services.product_service import ProductService
# Helper to extract a clean delivery address line from custom cake notes.
from app.utils.location import extract_delivery_line
# Helpers for catalogue cakes priced proportionally by weight (e.g., 500g, 1kg, 1.5kg...).
from app.utils.pricing import (
    DEFAULT_MAX_WEIGHT_G,
    DEFAULT_WEIGHT_STEP_G,
    format_weight_label,
    generate_allowed_weights,
)


# -----------------------------------------------------------------------------
# CLASS: MainBackendClient
# -----------------------------------------------------------------------------
# WHAT: Provides bot-friendly async methods backed directly by the shared DB services.
# WHY: Lets the WhatsApp bot stay clean and decoupled from raw SQLAlchemy models.
class MainBackendClient:
    """Direct in-process adapter connecting WhatsApp to shared BakeBridge services."""

    # Initialize references to the DB session and the shared Product/Order services.
    def __init__(self, db: Session):
        self.db = db
        self.products = ProductService(db)
        self.orders = OrderService(db)

    # -------------------------------------------------------------------------
    # METHOD: _serialize_variant
    # -------------------------------------------------------------------------
    # WHAT: Turns one `ProductVariant` DB row into a plain dictionary.
    # WHY: JSON/bot logic works with plain Python dicts, not SQLAlchemy objects.
    # INPUTS: v (ProductVariant).
    # OUTPUTS: dict with id, weight, price, availability, stock, made-to-order flag.
    def _serialize_variant(self, v) -> dict:
        return {
            "id": v.id,
            "weight": v.weight,
            # Convert Decimal to float for JSON-friendly dict (None stays None).
            "price": float(v.price) if v.price is not None else None,
            "is_available": v.is_available,
            "stock_quantity": v.stock_quantity,
            "is_made_to_order": v.is_made_to_order,
        }

    # -------------------------------------------------------------------------
    # METHOD: _serialize_product
    # -------------------------------------------------------------------------
    # WHAT: Turns a `Product` DB row (supporting BOTH fixed-variant products AND
    #       proportional-weight catalogue cakes) into a single standard dict.
    # WHY: Catalogue cakes generate weight options dynamically from `min_weight_g`
    #      and `base_price`, while normal products store fixed `ProductVariant` rows.
    # INPUTS: p (Product).
    # OUTPUTS: dict with complete product info, weight options, base price, and availability.
    # HOW:
    #   1. Find priced & available fixed variants (pick the first as default).
    #   2. Safely read catalogue attributes with `getattr(...)` (handles optional columns).
    #   3. If it's a catalogue cake, compute allowed weight options (e.g., 1kg..5kg).
    #   4. Decide `available` based on whether it has valid weights or priced variants.
    def _serialize_product(self, p) -> dict:
        # Filter to variants that actually have a price set AND are available.
        priced_variants = [v for v in p.variants if v.price is not None and v.is_available]
        # Prefer first priced available variant; otherwise fall back to first variant (or None).
        first_variant = priced_variants[0] if priced_variants else (p.variants[0] if p.variants else None)
        # `getattr(obj, "attr", default)` safely reads an attribute even if absent.
        is_cat = bool(getattr(p, "is_catalogue_item", False))
        min_wg = getattr(p, "min_weight_g", None)
        max_wg = getattr(p, "max_weight_g", None) or DEFAULT_MAX_WEIGHT_G
        step_wg = getattr(p, "weight_step_g", None) or DEFAULT_WEIGHT_STEP_G
        base_price = getattr(p, "base_price", None)
        # Dynamically build weight+price options (e.g. 500g, 1kg, 1.5kg...) for catalogue cakes.
        weight_options = (
            generate_allowed_weights(
                min_weight_g=min_wg,
                base_price=base_price,
                max_weight_g=max_wg,
                weight_step_g=step_wg,
            )
            if (is_cat and min_wg and base_price is not None)
            else []
        )
        # Catalogue cake is available if active + has generated weights; normal item needs priced variants.
        available = (
            (p.is_active and bool(weight_options))
            if is_cat
            else (p.is_active and bool(priced_variants))
        )
        return {
            "id": p.id,
            "product_code": p.product_code,
            "name": p.name or p.product_code,
            "is_catalogue_item": is_cat,
            "catalogue_page": p.catalogue_page,
            "min_weight_g": min_wg,
            "min_weight": format_weight_label(min_wg) if min_wg else None,
            "max_weight_g": max_wg,
            "weight_step_g": step_wg,
            "base_price": float(base_price) if base_price is not None else None,
            "weight_options": weight_options,
            "variant_id": first_variant.id if first_variant else None,
            "weight": (format_weight_label(min_wg) if (is_cat and min_wg) else (first_variant.weight if first_variant else None)),
            "price": (
                float(base_price)
                if (is_cat and base_price is not None)
                else (float(first_variant.price) if first_variant and first_variant.price is not None else 0.0)
            ),
            "available": available,
            "variants": [self._serialize_variant(v) for v in p.variants],
        }

    # -------------------------------------------------------------------------
    # METHODS: get_products, get_product, get_product_by_code
    # -------------------------------------------------------------------------
    # WHAT: Fetch active products, one product by DB ID, or one by product code.
    # WHY: Used by the WhatsApp bot when displaying the menu or resolving user choices.
    # NOTE: Declared `async def` so callers can `await` them just like an HTTP client.
    async def get_products(self) -> list[dict]:
        return [self._serialize_product(p) for p in self.products.list_products(active_only=True)]

    async def get_product(self, product_id: int) -> dict | None:
        p = self.products.get_by_id(product_id)
        return self._serialize_product(p) if p else None

    async def get_product_by_code(self, code: str) -> dict | None:
        p = self.products.get_by_code(code)
        return self._serialize_product(p) if p else None

    # -------------------------------------------------------------------------
    # METHOD: create_order
    # -------------------------------------------------------------------------
    # WHAT: Translates a WhatsApp bot order payload into the format expected by
    #       `OrderService.create_order(...)` and returns a short summary dict.
    # WHY: Keeps payload normalization (like `weight` vs `selected_weight`) in one place.
    # INPUTS:
    #   - order_payload (dict): Contains `whatsapp_number`, `items`, `fulfilment_type`, etc.
    # OUTPUTS:
    #   - dict: `{"order_id": order.order_number, "status": ..., "final_total": ...}`.
    # HOW:
    #   1. Normalize each requested item and verify it specifies a variant or weight.
    #   2. Map delivery vs pickup details into the right DB columns.
    #   3. Call `OrderService.create_order` with `order_source="whatsapp"`.
    async def create_order(self, order_payload: dict) -> dict:
        items = []
        for item in order_payload.get("items", []):
            variant_id = item.get("variant_id")
            weight = item.get("weight") or item.get("selected_weight")
            weight_g = item.get("selected_weight_g")
            # Reject ambiguous items that don't specify which size/weight the customer wants.
            if variant_id is None and not weight and weight_g is None:
                raise ValueError(f"Missing variant/weight for product {item.get('product_id')}.")
            entry = {
                "product_id": item["product_id"],
                "quantity": item["quantity"],
            }
            if variant_id is not None:
                entry["variant_id"] = variant_id
            if weight:
                entry["selected_weight"] = weight
            if weight_g is not None:
                entry["selected_weight_g"] = weight_g
            items.append(entry)

        # Delegate actual price calculation, stock checks, and DB transaction to `OrderService`.
        order = self.orders.create_order(
            whatsapp_number=order_payload["whatsapp_number"],
            items=items,
            fulfilment_type=order_payload.get("fulfilment_type") or "pickup",
            delivery_address=order_payload.get("fulfilment_details") if order_payload.get("fulfilment_type") == "delivery" else None,
            requested_datetime=(
                order_payload.get("requested_datetime")
                or (
                    order_payload.get("fulfilment_details")
                    if order_payload.get("fulfilment_type") != "delivery"
                    else None
                )
            ),
            customer_name=order_payload.get("customer_name"),
            order_source="whatsapp",
            idempotency_key=order_payload.get("idempotency_key"),
        )
        return {"order_id": order.order_number, "status": order.order_status, "final_total": float(order.final_total)}

    # -------------------------------------------------------------------------
    # METHOD: get_order_status
    # -------------------------------------------------------------------------
    # WHAT: Returns an order's current status ONLY IF it belongs to the asking customer.
    # WHY: Security! Stops Customer A from spying on Customer B's order status
    #      by guessing an order number on WhatsApp.
    # INPUTS: order_id (str), whatsapp_number (str).
    # OUTPUTS: dict with `order_id` and `status`, or `None` if missing / not owned by user.
    async def get_order_status(self, order_id: str, whatsapp_number: str) -> dict | None:
        order = self.orders.get_by_order_number(order_id)
        if not order:
            return None
        from app.models.conversation import Customer
        cust = self.db.query(Customer).filter(Customer.id == order.customer_id).first()
        # Ownership check: compare normalized phone numbers so formatting doesn't matter.
        if not cust or cust.whatsapp_number != normalize_phone(whatsapp_number):
            return None
        return {"order_id": order.order_number, "status": order.order_status}

    # -------------------------------------------------------------------------
    # METHOD: cancel_order
    # -------------------------------------------------------------------------
    # WHAT: Cancels a customer's order after verifying they actually own it.
    # WHY: Prevents one user from cancelling someone else's cake order, and
    #      returns friendly errors instead of crashing if the order is already shipped.
    # INPUTS: order_id (str), whatsapp_number (str).
    # OUTPUTS: dict like `{"cancelled": True, ...}` or `{"cancelled": False, "reason": ...}`.
    async def cancel_order(self, order_id: str, whatsapp_number: str) -> dict:
        order = self.orders.get_by_order_number(order_id)
        if not order:
            return {"cancelled": False, "reason": "Order not found."}
        from app.models.conversation import Customer
        cust = self.db.query(Customer).filter(Customer.id == order.customer_id).first()
        # Same ownership guard: return generic "Order not found." so we don't leak existence.
        if not cust or cust.whatsapp_number != normalize_phone(whatsapp_number):
            return {"cancelled": False, "reason": "Order not found."}
        try:
            updated = self.orders.cancel_order(order.id)
            return {"cancelled": True, "order_id": updated.order_number, "status": updated.order_status}
        except ValueError as exc:
            # Example: cancelling an already COMPLETED order raises ValueError in OrderService.
            return {"cancelled": False, "reason": str(exc)}

    # -------------------------------------------------------------------------
    # METHOD: create_order_from_custom_cake
    # -----------------------------------------------------------------------------
    # WHAT: Converts an accepted `CustomCakeRequest` quotation into a real `Order`
    #       with order number prefix `BB-C-...` and marks the request `ORDER_CREATED`.
    # WHY: Custom cakes aren't regular catalogue items — their price comes from
    #      the baker's approved quote, not from `ProductVariant`.
    # INPUTS:
    #   - request_code (str): Custom cake request ID (e.g., `"CC-1234"`).
    #   - payload (dict): Fallback details (phone, price, delivery address, etc.).
    # OUTPUTS:
    #   - dict: `order_id`, `status`, `final_total`, `request_code`.
    # HOW:
    #   1. IDEMPOTENCY CHECK: Look for an existing order with `idempotency_key = "custom:<code"`.
    #      If the customer double-tapped "Accept", immediately return that existing order!
    #   2. Load the `CustomCakeRequest` row, phone number, and exact `Decimal` quoted price.
    #   3. Get or create the `Customer` row.
    #   4. Extract delivery address (if delivery) and build a descriptive snapshot name.
    #   5. Create `Order` (already `CONFIRMED`, `PAYMENT_PENDING`), flush to get `order.id`,
    #      then insert a single `OrderItem` with `product_code="CUSTOM"`.
    #   6. Link `req.main_backend_order_id = order.order_number` and commit everything together.
    async def create_order_from_custom_cake(self, request_code: str, payload: dict) -> dict:
        # Idempotency key guarantees at most ONE order per custom cake request code.
        idempotency_key = f"custom:{request_code}"
        existing = self.db.query(Order).filter(Order.idempotency_key == idempotency_key).first()
        if existing:
            return {
                "order_id": existing.order_number,
                "status": existing.order_status,
                "final_total": float(existing.final_total),
                "request_code": request_code,
            }

        req = (
            self.db.query(CustomCakeRequest)
            .filter(CustomCakeRequest.request_code == request_code)
            .first()
        )
        raw_phone = payload.get("whatsapp_number") or (req.whatsapp_number if req else "")
        if not raw_phone:
            raise ValueError(f"Cannot create custom cake order for {request_code}: missing customer phone.")

        raw_price = payload.get("quoted_price")
        if raw_price is None and req is not None:
            raw_price = req.quoted_price
        # Round strictly to 2 decimal places as `Decimal` so money math is exact.
        quoted_price = Decimal(str(raw_price if raw_price is not None else 0)).quantize(Decimal("0.01"))
        if quoted_price < 0:
            raise ValueError("Quoted price cannot be negative.")

        # Reuse existing customer or create one automatically from the phone number.
        customer = CustomerService(self.db).get_or_create_by_phone(
            raw_phone,
            name=(req.customer_name if req else payload.get("customer_name")),
        )
        fulfilment_type = (req.fulfilment_type if req and req.fulfilment_type else payload.get("fulfilment_type") or "pickup")
        delivery_address = None
        if fulfilment_type == "delivery" and req and req.special_instructions:
            # Pull just the address/location line if present inside special instructions.
            delivery_address = extract_delivery_line(req.special_instructions) or req.special_instructions
        elif fulfilment_type == "delivery":
            delivery_address = payload.get("delivery_address")

        requested_datetime = req.required_date if req else payload.get("requested_datetime")
        flavour = (req.flavour if req else None) or ""
        product_name = f"Custom Cake ({flavour})" if flavour else "Custom Cake"
        # Trim to 40 chars so it always fits inside the DB column width.
        selected_weight = (req.weight if req and req.weight else "Custom")[:40]

        # `BB-C-` prefix marks custom cake orders visually for the baker.
        order_number = f"BB-C-{uuid.uuid4().hex[:6].upper()}"
        order = Order(
            order_number=order_number,
            customer_id=customer.id,
            total_quantity=1,
            subtotal=quoted_price,
            additional_charges=Decimal("0.00"),
            discount=Decimal("0.00"),
            final_total=quoted_price,
            fulfilment_type=fulfilment_type,
            delivery_address=delivery_address,
            requested_datetime=requested_datetime,
            payment_status="PAYMENT_PENDING",
            # Since the baker already quoted it and the customer just accepted, start as CONFIRMED.
            order_status="CONFIRMED",
            order_source="whatsapp",
            idempotency_key=idempotency_key,
        )
        self.db.add(order)
        # Flush assigns `order.id` so the child `OrderItem` below can reference it.
        self.db.flush()

        item = OrderItem(
            order_id=order.id,
            # Custom cakes don't belong to a standard catalogue product row.
            product_id=None,
            product_code="CUSTOM",
            product_name_snapshot=product_name[:150],
            selected_weight=selected_weight,
            quantity=1,
            unit_price_snapshot=quoted_price,
            line_total=quoted_price,
        )
        self.db.add(item)
        # Link the custom cake inquiry back to its newly created order number.
        if req is not None:
            req.main_backend_order_id = order.order_number
            req.status = "ORDER_CREATED"
        # Permanently save order, item, and updated inquiry in one atomic commit.
        self.db.commit()
        self.db.refresh(order)

        return {
            "order_id": order.order_number,
            "status": order.order_status,
            "final_total": float(order.final_total),
            "request_code": request_code,
        }
