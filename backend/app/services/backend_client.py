from decimal import Decimal
import uuid
from sqlalchemy.orm import Session

from app.models.bakery import Order, OrderItem
from app.models.custom_cake import CustomCakeRequest
from app.services.customer_service import CustomerService, normalize_phone
from app.services.order_service import OrderService
from app.services.product_service import ProductService
from app.utils.location import extract_delivery_line
from app.utils.pricing import (
    DEFAULT_MAX_WEIGHT_G,
    DEFAULT_WEIGHT_STEP_G,
    format_weight_label,
    generate_allowed_weights,
)


class MainBackendClient:
    """Direct in-process adapter connecting WhatsApp to shared BakeBridge services."""

    def __init__(self, db: Session):
        self.db = db
        self.products = ProductService(db)
        self.orders = OrderService(db)

    def _serialize_variant(self, v) -> dict:
        return {
            "id": v.id,
            "weight": v.weight,
            "price": float(v.price) if v.price is not None else None,
            "is_available": v.is_available,
            "stock_quantity": v.stock_quantity,
            "is_made_to_order": v.is_made_to_order,
        }

    def _serialize_product(self, p) -> dict:
        priced_variants = [v for v in p.variants if v.price is not None and v.is_available]
        first_variant = priced_variants[0] if priced_variants else (p.variants[0] if p.variants else None)
        is_cat = bool(getattr(p, "is_catalogue_item", False))
        min_wg = getattr(p, "min_weight_g", None)
        max_wg = getattr(p, "max_weight_g", None) or DEFAULT_MAX_WEIGHT_G
        step_wg = getattr(p, "weight_step_g", None) or DEFAULT_WEIGHT_STEP_G
        base_price = getattr(p, "base_price", None)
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

    async def get_products(self) -> list[dict]:
        return [self._serialize_product(p) for p in self.products.list_products(active_only=True)]

    async def get_product(self, product_id: int) -> dict | None:
        p = self.products.get_by_id(product_id)
        return self._serialize_product(p) if p else None

    async def get_product_by_code(self, code: str) -> dict | None:
        p = self.products.get_by_code(code)
        return self._serialize_product(p) if p else None

    async def create_order(self, order_payload: dict) -> dict:
        items = []
        for item in order_payload.get("items", []):
            variant_id = item.get("variant_id")
            weight = item.get("weight") or item.get("selected_weight")
            weight_g = item.get("selected_weight_g")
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

    async def get_order_status(self, order_id: str, whatsapp_number: str) -> dict | None:
        order = self.orders.get_by_order_number(order_id)
        if not order:
            return None
        from app.models.conversation import Customer
        cust = self.db.query(Customer).filter(Customer.id == order.customer_id).first()
        if not cust or cust.whatsapp_number != normalize_phone(whatsapp_number):
            return None
        return {"order_id": order.order_number, "status": order.order_status}

    async def cancel_order(self, order_id: str, whatsapp_number: str) -> dict:
        order = self.orders.get_by_order_number(order_id)
        if not order:
            return {"cancelled": False, "reason": "Order not found."}
        from app.models.conversation import Customer
        cust = self.db.query(Customer).filter(Customer.id == order.customer_id).first()
        if not cust or cust.whatsapp_number != normalize_phone(whatsapp_number):
            return {"cancelled": False, "reason": "Order not found."}
        try:
            updated = self.orders.cancel_order(order.id)
            return {"cancelled": True, "order_id": updated.order_number, "status": updated.order_status}
        except ValueError as exc:
            return {"cancelled": False, "reason": str(exc)}

    async def create_order_from_custom_cake(self, request_code: str, payload: dict) -> dict:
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
        quoted_price = Decimal(str(raw_price if raw_price is not None else 0)).quantize(Decimal("0.01"))
        if quoted_price < 0:
            raise ValueError("Quoted price cannot be negative.")

        customer = CustomerService(self.db).get_or_create_by_phone(
            raw_phone,
            name=(req.customer_name if req else payload.get("customer_name")),
        )
        fulfilment_type = (req.fulfilment_type if req and req.fulfilment_type else payload.get("fulfilment_type") or "pickup")
        delivery_address = None
        if fulfilment_type == "delivery" and req and req.special_instructions:
            delivery_address = extract_delivery_line(req.special_instructions) or req.special_instructions
        elif fulfilment_type == "delivery":
            delivery_address = payload.get("delivery_address")

        requested_datetime = req.required_date if req else payload.get("requested_datetime")
        flavour = (req.flavour if req else None) or ""
        product_name = f"Custom Cake ({flavour})" if flavour else "Custom Cake"
        selected_weight = (req.weight if req and req.weight else "Custom")[:40]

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
            order_status="CONFIRMED",
            order_source="whatsapp",
            idempotency_key=idempotency_key,
        )
        self.db.add(order)
        self.db.flush()

        item = OrderItem(
            order_id=order.id,
            product_id=None,
            product_code="CUSTOM",
            product_name_snapshot=product_name[:150],
            selected_weight=selected_weight,
            quantity=1,
            unit_price_snapshot=quoted_price,
            line_total=quoted_price,
        )
        self.db.add(item)
        if req is not None:
            req.main_backend_order_id = order.order_number
            req.status = "ORDER_CREATED"
        self.db.commit()
        self.db.refresh(order)

        return {
            "order_id": order.order_number,
            "status": order.order_status,
            "final_total": float(order.final_total),
            "request_code": request_code,
        }
