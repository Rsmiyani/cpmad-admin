import json
import logging
from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session, joinedload

from app.api.deps import get_current_admin
from app.db.session import get_db
from app.models.admin_user import AdminUser
from app.models.bakery import Order
from app.models.conversation import Customer, MessageLog
from app.models.custom_cake import CustomCakeRequest
from app.services.catalogue_importer import import_catalogue
from app.services.category_service import CategoryService
from app.services.customer_service import CustomerService
from app.services.inventory_service import InventoryService
from app.services.order_service import OrderService
from app.services.product_service import ProductService
from app.services.supabase_storage import SupabaseStorageService
from app.services.template_service import TemplateService, build_order_template_variables
from app.utils.location import extract_delivery_label, extract_maps_url

logger = logging.getLogger("bakebridge.bakery_api")

router = APIRouter(tags=["Bakery"])

_STATUS_TEMPLATE_MAP: dict[str, str] = {
    "CONFIRMED": "order_confirmation",
    "PREPARING": "order_preparing",
    "READY": "order_ready",
    "DISPATCHED": "order_dispatched",
    "COMPLETED": "order_delivered",
    "CANCELLED": "order_cancelled",
}


def _as_utc(dt: datetime | None) -> datetime | None:
    if dt is None:
        return None
    return dt.replace(tzinfo=timezone.utc) if dt.tzinfo is None else dt.astimezone(timezone.utc)


def _iso(dt: datetime | None) -> str | None:
    utc = _as_utc(dt)
    return utc.isoformat() if utc else None


def _parse_message_log(log: MessageLog) -> dict:
    template_name: str | None = None
    preview = ""
    try:
        payload = json.loads(log.payload_json or "{}")
    except (ValueError, TypeError):
        payload = {}

    if isinstance(payload, dict):
        tpl = payload.get("template")
        if isinstance(tpl, dict):
            template_name = tpl.get("name")
            comps = tpl.get("components") or []
            params: list[str] = []
            for comp in comps:
                if isinstance(comp, dict) and comp.get("type") == "body":
                    for p in comp.get("parameters") or []:
                        if isinstance(p, dict) and p.get("text") is not None:
                            params.append(str(p["text"]))
            preview = f"Template: {template_name}" + (f" ({', '.join(params)})" if params else "")
        elif isinstance(payload.get("text"), dict):
            preview = str(payload["text"].get("body") or "")[:200]
        elif isinstance(payload.get("interactive"), dict):
            body = payload["interactive"].get("body") or {}
            preview = str(body.get("text") or "")[:200]

    return {
        "id": log.id,
        "message_type": log.message_type,
        "template_name": template_name,
        "status": log.status,
        "created_at": _iso(log.created_at),
        "preview": preview,
    }


async def _build_custom_cake_payload(
    req: CustomCakeRequest | None,
    storage: SupabaseStorageService,
) -> dict | None:
    if req is None:
        return None
    image_urls: list[str] = []
    for img in (req.images or []):
        signed = await storage.create_signed_url(img.storage_path)
        if signed:
            image_urls.append(signed)
    return {
        "request_code": req.request_code,
        "flavour": req.flavour or "Custom Cake",
        "weight": req.weight,
        "notes": req.special_instructions or "",
        "image_urls": image_urls,
        "photo_captions": [],
    }


def _serialize_order(
    order: Order,
    customer: Customer | None,
    phone_logs: list[MessageLog] | None = None,
    custom_cake: dict | None = None,
) -> dict:
    maps_url = extract_maps_url(order.delivery_address)
    place_label = extract_delivery_label(order.delivery_address) if order.delivery_address else None
    amount_paid = float(order.final_total) if order.payment_status == "PAID" else 0.0

    template_history: list[dict] = []
    if phone_logs:
        order_num = order.order_number
        for log in phone_logs:
            if log.direction != "outbound":
                continue
            if (order_num and order_num in (log.payload_json or "")) or log.message_type == "template":
                template_history.append(_parse_message_log(log))

    return {
        "id": order.id,
        "order_number": order.order_number,
        "customer_id": order.customer_id,
        "customer_name": customer.name if customer else None,
        "customer_phone": customer.whatsapp_number if customer else None,
        "total_quantity": order.total_quantity,
        "subtotal": float(order.subtotal),
        "additional_charges": float(order.additional_charges),
        "discount": float(order.discount),
        "final_total": float(order.final_total),
        "amount_paid": amount_paid,
        "fulfilment_type": order.fulfilment_type,
        "delivery_address": order.delivery_address,
        "delivery_place_label": place_label,
        "delivery_maps_url": maps_url,
        "requested_datetime": order.requested_datetime,
        "payment_status": order.payment_status,
        "order_status": order.order_status,
        "order_source": order.order_source,
        "notes": custom_cake["notes"] if custom_cake else "",
        "custom_cake": custom_cake,
        "created_at": _iso(order.created_at),
        "updated_at": _iso(order.updated_at),
        "items": [
            {
                "id": item.id,
                "product_id": item.product_id,
                "product_code": item.product_code,
                "product_name_snapshot": item.product_name_snapshot,
                "selected_weight": item.selected_weight,
                "quantity": item.quantity,
                "unit_price_snapshot": float(item.unit_price_snapshot),
                "line_total": float(item.line_total),
            }
            for item in (order.items or [])
        ],
        "template_history": template_history[:50],
    }


async def _enrich_single_order(db: Session, order: Order) -> dict:
    customer = db.query(Customer).filter(Customer.id == order.customer_id).first()
    phone_logs: list[MessageLog] = []
    if customer and customer.whatsapp_number:
        phone_logs = (
            db.query(MessageLog)
            .filter(
                MessageLog.whatsapp_number == customer.whatsapp_number,
                MessageLog.direction == "outbound",
            )
            .order_by(MessageLog.id.desc())
            .limit(100)
            .all()
        )
    cc_req = (
        db.query(CustomCakeRequest)
        .options(joinedload(CustomCakeRequest.images))
        .filter(CustomCakeRequest.main_backend_order_id == order.order_number)
        .first()
    )
    custom_cake = await _build_custom_cake_payload(cc_req, SupabaseStorageService())
    return _serialize_order(order, customer, phone_logs, custom_cake)


async def _safe_send_order_template(
    db: Session,
    order: Order,
    template_name: str,
    fallback_text: str,
    *,
    reason: str | None = None,
    note: str | None = None,
    eta: str | None = None,
    missing_info: str | None = None,
    contact_phone: str | None = None,
) -> None:
    customer = db.query(Customer).filter(Customer.id == order.customer_id).first()
    if not customer or not customer.whatsapp_number:
        return
    try:
        variables = build_order_template_variables(
            order,
            customer.name,
            template_name,
            reason=reason,
            note=note,
            eta=eta,
            missing_info=missing_info,
            contact_phone=contact_phone,
        )
        tpl_service = TemplateService(db)
        await tpl_service.send_notification(
            whatsapp_number=customer.whatsapp_number,
            template_name=template_name,
            variables=variables,
            fallback_text=fallback_text,
            force_template=True,
        )
    except Exception as exc:
        logger.warning(
            "Failed to send WhatsApp template '%s' for order %s: %s",
            template_name,
            order.order_number,
            exc,
        )


def _resolve_order_or_404(db: Session, order_ref: str | int) -> Order:
    order = OrderService(db).get_by_ref(order_ref)
    if not order:
        raise HTTPException(status_code=404, detail="Order not found")
    return order


class CategoryCreate(BaseModel):
    name: str
    description: str | None = None


class CategoryUpdate(BaseModel):
    name: str | None = None
    description: str | None = None
    is_active: bool | None = None


class VariantIn(BaseModel):
    weight: str
    price: float | None = None
    is_available: bool = True
    stock_quantity: int | None = None
    is_made_to_order: bool = True


class ProductCreate(BaseModel):
    product_code: str
    name: str | None = None
    description: str | None = None
    category_id: int | None = None
    image_url: str | None = None
    is_active: bool = False
    is_featured: bool = False
    variants: list[VariantIn] = []


class ProductUpdate(BaseModel):
    name: str | None = None
    description: str | None = None
    category_id: int | None = None
    image_url: str | None = None
    is_active: bool | None = None
    is_featured: bool | None = None
    needs_review: bool | None = None
    review_notes: str | None = None


class CustomerCreate(BaseModel):
    whatsapp_number: str
    name: str | None = None
    address: str | None = None
    email: str | None = None


class OrderItemIn(BaseModel):
    product_id: int
    selected_weight: str
    quantity: int


class OrderCreate(BaseModel):
    whatsapp_number: str
    customer_name: str | None = None
    fulfilment_type: str = "pickup"
    delivery_address: str | None = None
    requested_datetime: str | None = None
    items: list[OrderItemIn]


class OrderStatusUpdate(BaseModel):
    status: str
    reason: str | None = None


class OrderPaymentUpdate(BaseModel):
    payment_status: str
    send_reminder: bool = False
    note: str | None = None


class OrderModifyPayload(BaseModel):
    final_total: float | None = Field(default=None, ge=0)
    requested_datetime: str | None = None
    delivery_address: str | None = None
    note: str | None = None


class OrderReschedulePayload(BaseModel):
    requested_datetime: str


class InventoryAdjust(BaseModel):
    variant_id: int
    change_amount: int
    reason: str = "Admin adjustment"


@router.get("/categories")
def list_categories(include_inactive: bool = False, db: Session = Depends(get_db)):
    cats = CategoryService(db).list_categories(include_inactive=include_inactive)
    return [{"id": c.id, "name": c.name, "slug": c.slug, "is_active": c.is_active} for c in cats]


@router.post("/categories")
def create_category(
    payload: CategoryCreate,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    c = CategoryService(db).create_category(payload.name, payload.description)
    return {"id": c.id, "name": c.name, "slug": c.slug, "is_active": c.is_active}


@router.put("/categories/{category_id}")
def update_category(
    category_id: int,
    payload: CategoryUpdate,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    c = CategoryService(db).update_category(category_id, payload.name, payload.description, payload.is_active)
    if not c:
        raise HTTPException(status_code=404, detail="Category not found")
    return {"id": c.id, "name": c.name, "slug": c.slug, "is_active": c.is_active}


@router.get("/products")
def list_products(active_only: bool = True, featured_only: bool = False, db: Session = Depends(get_db)):
    products = ProductService(db).list_products(active_only=active_only, featured_only=featured_only)
    return [
        {
            "id": p.id,
            "product_code": p.product_code,
            "name": p.name,
            "is_active": p.is_active,
            "is_featured": p.is_featured,
            "needs_review": p.needs_review,
            "variants": [
                {"id": v.id, "weight": v.weight, "price": float(v.price) if v.price is not None else None, "is_available": v.is_available}
                for v in p.variants
            ],
        }
        for p in products
    ]


@router.get("/products/{product_id}")
def get_product(product_id: int, db: Session = Depends(get_db)):
    p = ProductService(db).get_by_id(product_id)
    if not p:
        raise HTTPException(status_code=404, detail="Product not found")
    return {
        "id": p.id,
        "product_code": p.product_code,
        "name": p.name,
        "is_active": p.is_active,
        "is_featured": p.is_featured,
        "needs_review": p.needs_review,
        "variants": [
            {"id": v.id, "weight": v.weight, "price": float(v.price) if v.price is not None else None, "is_available": v.is_available}
            for v in p.variants
        ],
    }


@router.post("/products")
def create_product(
    payload: ProductCreate,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    p = ProductService(db).create_product(
        product_code=payload.product_code,
        name=payload.name,
        description=payload.description,
        category_id=payload.category_id,
        image_url=payload.image_url,
        is_active=payload.is_active,
        is_featured=payload.is_featured,
        needs_review=False,
        variants=[v.model_dump() for v in payload.variants],
    )
    return {"id": p.id, "product_code": p.product_code}


@router.put("/products/{product_id}")
def update_product(
    product_id: int,
    payload: ProductUpdate,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    p = ProductService(db).update_product(product_id, **payload.model_dump(exclude_unset=True))
    if not p:
        raise HTTPException(status_code=404, detail="Product not found")
    return {"id": p.id, "product_code": p.product_code, "is_active": p.is_active}


@router.delete("/products/{product_id}")
def deactivate_product(
    product_id: int,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    p = ProductService(db).deactivate_product(product_id)
    if not p:
        raise HTTPException(status_code=404, detail="Product not found")
    return {"id": p.id, "is_active": p.is_active}


@router.post("/products/import-catalogue")
def run_catalogue_import(
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    return import_catalogue(db)


@router.get("/customers")
def list_customers(db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    customers = CustomerService(db).list_customers()
    if not customers:
        return []

    cust_ids = [c.id for c in customers]
    orders = (
        db.query(Order)
        .filter(Order.customer_id.in_(cust_ids))
        .order_by(Order.created_at.desc(), Order.id.desc())
        .all()
    )
    orders_by_cust: dict[int, list[Order]] = {}
    for o in orders:
        orders_by_cust.setdefault(o.customer_id, []).append(o)

    result: list[dict] = []
    for c in customers:
        cust_orders = orders_by_cust.get(c.id, [])
        total_orders = len(cust_orders)
        active_orders = sum(1 for o in cust_orders if o.order_status not in {"COMPLETED", "CANCELLED"})
        total_spent = sum(
            float(o.final_total)
            for o in cust_orders
            if o.order_status != "CANCELLED" and o.payment_status != "REFUNDED"
        )
        last_order_dt = max((_as_utc(o.created_at) for o in cust_orders if o.created_at), default=None)
        activity_candidates = [
            dt
            for dt in (_as_utc(c.last_incoming_message_at), last_order_dt, _as_utc(c.updated_at))
            if dt is not None
        ]
        last_active_dt = max(activity_candidates, default=None)

        saved_locations: list[dict] = []
        seen_urls: set[str] = set()
        for o in cust_orders:
            maps_url = extract_maps_url(o.delivery_address)
            if maps_url and maps_url not in seen_urls:
                seen_urls.add(maps_url)
                saved_locations.append(
                    {
                        "label": extract_delivery_label(o.delivery_address) or "Delivery location",
                        "maps_url": maps_url,
                        "order_number": o.order_number,
                    }
                )

        result.append(
            {
                "id": c.id,
                "whatsapp_number": c.whatsapp_number,
                "name": c.name,
                "address": c.address,
                "email": c.email,
                "total_orders": total_orders,
                "active_orders": active_orders,
                "total_spent": round(total_spent, 2),
                "last_order_at": last_order_dt.isoformat() if last_order_dt else None,
                "last_active_at": last_active_dt.isoformat() if last_active_dt else None,
                "saved_locations": saved_locations,
                "order_numbers": [o.order_number for o in cust_orders],
            }
        )
    return result


@router.get("/customers/{customer_id}")
def get_customer(customer_id: int, db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    c = CustomerService(db).get_by_id(customer_id)
    if not c:
        raise HTTPException(status_code=404, detail="Customer not found")
    return {"id": c.id, "whatsapp_number": c.whatsapp_number, "name": c.name, "address": c.address, "email": c.email}


@router.post("/customers")
def create_customer(payload: CustomerCreate, db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    c = CustomerService(db).get_or_create_by_phone(payload.whatsapp_number, payload.name, payload.address, payload.email)
    return {"id": c.id, "whatsapp_number": c.whatsapp_number}


@router.get("/orders")
async def list_orders(db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    orders = OrderService(db).list_orders()
    if not orders:
        return []

    cust_ids = list({o.customer_id for o in orders})
    customers = db.query(Customer).filter(Customer.id.in_(cust_ids)).all()
    cust_map = {c.id: c for c in customers}

    phones = [c.whatsapp_number for c in customers if c.whatsapp_number]
    logs_by_phone: dict[str, list[MessageLog]] = {}
    if phones:
        logs = (
            db.query(MessageLog)
            .filter(MessageLog.whatsapp_number.in_(phones), MessageLog.direction == "outbound")
            .order_by(MessageLog.id.desc())
            .all()
        )
        for log in logs:
            logs_by_phone.setdefault(log.whatsapp_number, []).append(log)

    order_numbers = [o.order_number for o in orders]
    cc_requests = (
        db.query(CustomCakeRequest)
        .options(joinedload(CustomCakeRequest.images))
        .filter(CustomCakeRequest.main_backend_order_id.in_(order_numbers))
        .all()
    )
    cc_map: dict[str, CustomCakeRequest] = {
        r.main_backend_order_id: r for r in cc_requests if r.main_backend_order_id
    }
    storage = SupabaseStorageService()

    result = []
    for o in orders:
        custom_cake = await _build_custom_cake_payload(cc_map.get(o.order_number), storage)
        cust = cust_map.get(o.customer_id)
        logs = logs_by_phone.get(cust.whatsapp_number, []) if cust else []
        result.append(_serialize_order(o, cust, logs, custom_cake))
    return result


@router.get("/orders/{order_ref}")
async def get_order(order_ref: str, db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    order = _resolve_order_or_404(db, order_ref)
    return await _enrich_single_order(db, order)


@router.post("/orders")
def create_order(payload: OrderCreate, db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    try:
        o = OrderService(db).create_order(
            whatsapp_number=payload.whatsapp_number,
            items=[i.model_dump() for i in payload.items],
            fulfilment_type=payload.fulfilment_type,
            delivery_address=payload.delivery_address,
            requested_datetime=payload.requested_datetime,
            customer_name=payload.customer_name,
            order_source="admin",
        )
        return {"id": o.id, "order_number": o.order_number, "final_total": float(o.final_total)}
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.patch("/orders/{order_id}/status")
async def update_order_status(
    order_id: str,
    payload: OrderStatusUpdate,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    existing = _resolve_order_or_404(db, order_id)
    try:
        order = OrderService(db).update_status(existing.id, payload.status)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    tpl_name = _STATUS_TEMPLATE_MAP.get(order.order_status)
    if tpl_name:
        reason_suffix = f" Reason: {payload.reason.strip()}" if payload.reason and payload.reason.strip() else ""
        fallback = f"Update on your BakeBridge order {order.order_number}: status is now {order.order_status}.{reason_suffix}"
        await _safe_send_order_template(
            db,
            order,
            tpl_name,
            fallback,
            reason=payload.reason,
        )
    return await _enrich_single_order(db, order)


@router.patch("/orders/{order_id}/payment")
async def update_order_payment(
    order_id: str,
    payload: OrderPaymentUpdate,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    existing = _resolve_order_or_404(db, order_id)
    try:
        order = OrderService(db).update_payment_status(existing.id, payload.payment_status)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    note_suffix = f" Note: {payload.note.strip()}" if payload.note and payload.note.strip() else ""
    if order.payment_status == "PAID":
        await _safe_send_order_template(
            db,
            order,
            "payment_received",
            f"Payment received for BakeBridge order {order.order_number} (₹{float(order.final_total):.2f}). Thank you!{note_suffix}",
            note=payload.note,
        )
    elif order.payment_status == "REFUNDED":
        await _safe_send_order_template(
            db,
            order,
            "refund_processed",
            f"Refund processed for BakeBridge order {order.order_number} (₹{float(order.final_total):.2f}).{note_suffix}",
            note=payload.note,
        )
    elif payload.send_reminder or order.payment_status == "PAYMENT_PENDING":
        await _safe_send_order_template(
            db,
            order,
            "payment_pending",
            f"Payment reminder for BakeBridge order {order.order_number}: ₹{float(order.final_total):.2f} is pending.{note_suffix}",
            note=payload.note,
        )

    return await _enrich_single_order(db, order)


@router.post("/orders/{order_id}/modify")
async def modify_order(
    order_id: str,
    payload: OrderModifyPayload,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    existing = _resolve_order_or_404(db, order_id)
    try:
        order = OrderService(db).modify_order(
            existing.id,
            final_total=payload.final_total,
            requested_datetime=payload.requested_datetime,
            delivery_address=payload.delivery_address,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    note_suffix = f" Note: {payload.note.strip()}" if payload.note and payload.note.strip() else ""
    fallback = (
        f"Your BakeBridge order {order.order_number} has been updated. "
        f"Total: ₹{float(order.final_total):.2f}."
        + (f" Schedule: {order.requested_datetime}." if order.requested_datetime else "")
        + note_suffix
    )
    await _safe_send_order_template(
        db,
        order,
        "order_modified",
        fallback,
        note=payload.note,
    )
    return await _enrich_single_order(db, order)


@router.post("/orders/{order_id}/reschedule")
async def reschedule_order(
    order_id: str,
    payload: OrderReschedulePayload,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    existing = _resolve_order_or_404(db, order_id)
    try:
        order = OrderService(db).reschedule_order(existing.id, payload.requested_datetime)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    await _safe_send_order_template(
        db,
        order,
        "order_rescheduled",
        f"Your BakeBridge order {order.order_number} has been rescheduled to {order.requested_datetime}.",
    )
    return await _enrich_single_order(db, order)


@router.post("/orders/{order_id}/pickup-reminder")
async def send_pickup_reminder(
    order_id: str,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    order = _resolve_order_or_404(db, order_id)
    when = order.requested_datetime or "soon"
    await _safe_send_order_template(
        db,
        order,
        "pickup_reminder",
        f"Reminder: Your BakeBridge order {order.order_number} is ready for pickup ({when}).",
    )
    return await _enrich_single_order(db, order)


@router.post("/orders/{order_id}/cancel")
async def cancel_order(
    order_id: str,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    existing = _resolve_order_or_404(db, order_id)
    try:
        order = OrderService(db).cancel_order(existing.id)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    await _safe_send_order_template(
        db,
        order,
        "order_cancelled",
        f"Your BakeBridge order {order.order_number} has been cancelled.",
    )
    return await _enrich_single_order(db, order)


@router.get("/inventory")
def list_inventory(db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    return [
        {"variant_id": v.id, "product_id": v.product_id, "weight": v.weight, "is_available": v.is_available, "stock_quantity": v.stock_quantity}
        for v in InventoryService(db).list_inventory()
    ]


@router.get("/inventory/{product_id}")
def get_inventory(product_id: int, db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    return [
        {"variant_id": v.id, "weight": v.weight, "is_available": v.is_available, "stock_quantity": v.stock_quantity}
        for v in InventoryService(db).get_by_product(product_id)
    ]


@router.patch("/inventory/{product_id}")
def adjust_inventory(product_id: int, payload: InventoryAdjust, db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    v = InventoryService(db).adjust_stock(payload.variant_id, payload.change_amount, payload.reason)
    if not v or v.product_id != product_id:
        raise HTTPException(status_code=404, detail="Variant not found for product")
    return {"variant_id": v.id, "stock_quantity": v.stock_quantity}
