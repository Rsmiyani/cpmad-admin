from decimal import Decimal
import uuid
from sqlalchemy.orm import Session, joinedload

from app.models.bakery import Order, OrderItem, Product, ProductVariant
from app.services.customer_service import CustomerService
from app.services.inventory_service import InventoryService
from app.utils.pricing import (
    DEFAULT_MAX_WEIGHT_G,
    DEFAULT_WEIGHT_STEP_G,
    calculate_proportional_price,
    format_weight_label,
    parse_weight_to_grams,
)

ALLOWED_TRANSITIONS: dict[str, set[str]] = {
    "PENDING": {"CONFIRMED", "CANCELLED"},
    "CONFIRMED": {"PREPARING", "CANCELLED"},
    "PREPARING": {"READY", "CANCELLED"},
    "READY": {"DISPATCHED", "COMPLETED"},
    "DISPATCHED": {"COMPLETED"},
    "COMPLETED": set(),
    "CANCELLED": set(),
}

ALLOWED_PAYMENT_STATUSES: set[str] = {
    "PAYMENT_PENDING",
    "PARTIAL",
    "PAID",
    "REFUNDED",
}


class OrderService:
    def __init__(self, db: Session):
        self.db = db
        self.customers = CustomerService(db)
        self.inventory = InventoryService(db)

    def list_orders(self) -> list[Order]:
        return self.db.query(Order).options(joinedload(Order.items)).order_by(Order.id.desc()).all()

    def get_by_id(self, order_id: int) -> Order | None:
        return self.db.query(Order).options(joinedload(Order.items)).filter(Order.id == order_id).first()

    def get_by_order_number(self, order_number: str) -> Order | None:
        return (
            self.db.query(Order)
            .options(joinedload(Order.items))
            .filter(Order.order_number == order_number.strip().upper())
            .first()
        )

    def get_by_ref(self, order_ref: str | int) -> Order | None:
        ref = str(order_ref).strip()
        if not ref:
            return None
        if ref.isdigit():
            by_id = self.get_by_id(int(ref))
            if by_id:
                return by_id
        return self.get_by_order_number(ref)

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
        if idempotency_key:
            existing = self.db.query(Order).filter(Order.idempotency_key == idempotency_key).first()
            if existing:
                return existing

        if not items:
            raise ValueError("Order must contain at least one item.")

        customer = self.customers.get_or_create_by_phone(whatsapp_number, name=customer_name)
        subtotal = Decimal("0.00")
        total_qty = 0
        order_items: list[OrderItem] = []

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
                    weight_g = (
                        int(raw_weight_g)
                        if raw_weight_g is not None
                        else parse_weight_to_grams(raw_weight)
                    )
                    if weight_g is None:
                        raise ValueError(f"Weight is required for {product.product_code}.")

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
                    continue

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
                self.inventory.adjust_stock(variant.id, -qty, f"Order deduction", commit=False)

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
            self.db.flush()
            for oi in order_items:
                oi.order_id = order.id
                self.db.add(oi)
            self.db.commit()
            self.db.refresh(order)
            return order
        except Exception:
            self.db.rollback()
            raise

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

    def update_status(self, order_id: int, new_status: str) -> Order:
        order = self.get_by_id(order_id)
        if not order:
            raise ValueError("Order not found.")
        target = new_status.strip().upper()
        if target not in ALLOWED_TRANSITIONS.get(order.order_status, set()):
            raise ValueError(f"Invalid transition from {order.order_status} to {target}.")
        if target == "CANCELLED" and order.order_status != "CANCELLED":
            self._restore_order_stock(order)
        order.order_status = target
        self.db.commit()
        self.db.refresh(order)
        return order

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

    def cancel_order(self, order_id: int) -> Order:
        return self.update_status(order_id, "CANCELLED")
