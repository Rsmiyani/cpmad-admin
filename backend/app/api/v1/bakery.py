# =============================================================================
# FILE OVERVIEW: backend/app/api/v1/bakery.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This is the main CRUD & operations API file for BakeBridge's bakery data!
#   It defines HTTP endpoints for:
#     - Categories (`/categories`)
#     - Products & catalogue import (`/products`)
#     - Customers with order stats & saved delivery pins (`/customers`)
#     - Orders: list, view, create, change status, update payment, modify,
#       reschedule, pickup reminder, and cancel (`/orders`)
#     - Inventory stock viewing and manual adjustments (`/inventory`)
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - Think of this file as the "waiter" between the React Admin Dashboard and
#     the service layer ("kitchen"). It checks admin login, validates incoming
#     JSON with Pydantic, calls the right Service (`OrderService`,
#     `ProductService`, etc.), sends WhatsApp template updates when order status
#     or payment changes, and returns clean JSON.
#
# KEY TERMS FOR VIVA:
#   - REST HTTP verbs: `GET` = read, `POST` = create/action, `PUT` = replace/edit,
#     `PATCH` = partial update, `DELETE` = remove/deactivate.
#   - `Depends(get_current_admin)`: Authentication guard — blocks non-admins!
#     (`_admin` starts with `_` simply because the endpoint doesn't need to use
#     the admin object itself once authentication passes.)
#   - `HTTPException(status_code=404)`: Cleanly stops and sends HTTP 404 Not Found.
#   - `exclude_unset=True`: On `PUT /products/{id}`, only updates fields that the
#     caller actually sent in JSON (doesn't wipe omitted fields to `None`!).
#   - Batch loading with `in_` + dicts: In `list_orders` and `list_customers`,
#     we fetch related rows in 1 bulk query instead of 1 query per row (avoids
#     the slow "N+1 query problem").
#   - Signed URLs: Temporary private Supabase links for custom cake reference images.
#   - Template sending (`_safe_send_order_template`): Sends pre-approved Meta
#     WhatsApp messages inside `try/except` so a temporary WhatsApp outage never
#     rolls back or crashes an admin's order update!
# =============================================================================

# `json` parses stored WhatsApp message payload logs into readable previews.
import json
# `logging` records warnings if optional WhatsApp template sends fail.
import logging
# UTC timestamp utilities.
from datetime import datetime, timezone

# FastAPI routing, dependency injection, and HTTP error helper.
from fastapi import APIRouter, Depends, HTTPException
# Pydantic validates incoming JSON payloads (`Field(ge=0)` forbids negative totals).
from pydantic import BaseModel, Field
# SQLAlchemy DB session and `joinedload` (eager-load child rows in one query).
from sqlalchemy.orm import Session, joinedload

# Admin authentication dependency.
from app.api.deps import get_current_admin
# DB session lifecycle dependency.
from app.db.session import get_db
# Database models.
from app.models.admin_user import AdminUser
from app.models.bakery import Order
from app.models.conversation import Customer, MessageLog
from app.models.custom_cake import CustomCakeRequest
# Business-logic services called by endpoints below.
from app.services.catalogue_importer import import_catalogue
from app.services.category_service import CategoryService
from app.services.customer_service import CustomerService
from app.services.inventory_service import InventoryService
from app.services.order_service import OrderService
from app.services.product_service import ProductService
# Private image link generator (Supabase Storage).
from app.services.supabase_storage import SupabaseStorageService
# Meta-approved WhatsApp template sender and variable builder.
from app.services.template_service import TemplateService, build_order_template_variables
# Helpers to pull short place names and Google Maps links out of delivery addresses.
from app.utils.location import extract_delivery_label, extract_maps_url

logger = logging.getLogger("bakebridge.bakery_api")

# Groups all endpoints in this file under the `"Bakery"` section in Swagger UI (`/docs`).
router = APIRouter(tags=["Bakery"])

# Maps each order status -> the Meta-approved WhatsApp template name to send automatically.
_STATUS_TEMPLATE_MAP: dict[str, str] = {
    "CONFIRMED": "order_confirmation",
    "PREPARING": "order_preparing",
    "READY": "order_ready",
    "DISPATCHED": "order_dispatched",
    "COMPLETED": "order_delivered",
    "CANCELLED": "order_cancelled",
}


# -----------------------------------------------------------------------------
# HELPER FUNCTIONS: _as_utc, _iso
# -----------------------------------------------------------------------------
# WHAT: Normalize datetimes to timezone-aware UTC and convert them to ISO strings.
# WHY: Prevents naive-vs-aware comparison crashes and produces standard JSON dates.
def _as_utc(dt: datetime | None) -> datetime | None:
    if dt is None:
        return None
    return dt.replace(tzinfo=timezone.utc) if dt.tzinfo is None else dt.astimezone(timezone.utc)


def _iso(dt: datetime | None) -> str | None:
    utc = _as_utc(dt)
    return utc.isoformat() if utc else None


# -----------------------------------------------------------------------------
# FUNCTION: _parse_message_log
# -----------------------------------------------------------------------------
# WHAT: Turns a raw `MessageLog` DB row into a compact, human-readable dict
#       describing a WhatsApp message/template sent to the customer.
# WHY: Meta's outgoing JSON payloads are deeply nested; the Admin Order Drawer
#      just wants a clean timeline line like `"Template: order_ready (Priya, BB1234)"`.
# INPUTS: log (MessageLog).
# OUTPUTS: dict with `id`, `message_type`, `template_name`, `status`, `created_at`, `preview`.
# HOW: Safely parses `payload_json`, inspects whether it is a `template`, `text`,
#      or `interactive` message, extracts readable preview text (max 200 chars),
#      and returns a flat summary dict.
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
            # Walk through Meta's template component structure to collect body variable values.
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


# -----------------------------------------------------------------------------
# FUNCTION: _build_custom_cake_payload
# -----------------------------------------------------------------------------
# WHAT: Builds the nested `custom_cake` dict attached to custom orders, including
#       freshly signed private image URLs from Supabase Storage.
# WHY: Lets the baker see the customer's reference photo and flavour/weight notes
#      directly inside the Order Detail screen!
# INPUTS: req (CustomCakeRequest | None), storage (SupabaseStorageService).
# OUTPUTS: dict | None (`None` for regular catalogue orders).
async def _build_custom_cake_payload(
    req: CustomCakeRequest | None,
    storage: SupabaseStorageService,
) -> dict | None:
    if req is None:
        return None
    image_urls: list[str] = []
    for img in (req.images or []):
        # Generates a temporary signed URL so private storage images load safely in browser.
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


# -----------------------------------------------------------------------------
# FUNCTION: _serialize_order
# -----------------------------------------------------------------------------
# WHAT: Combines an `Order` with its customer info, WhatsApp outbound template
#       history, Google Maps link, and optional custom-cake details into one
#       complete JSON-ready dictionary.
# WHY: Keeps the exact API response shape identical across `GET /orders`,
#      `GET /orders/{ref}`, and all order mutation endpoints (`PATCH /status`, etc.).
# INPUTS: order, customer, phone_logs (optional), custom_cake (optional).
# OUTPUTS: dict ready for FastAPI to send as JSON.
def _serialize_order(
    order: Order,
    customer: Customer | None,
    phone_logs: list[MessageLog] | None = None,
    custom_cake: dict | None = None,
) -> dict:
    # Pull clickable Google Maps link and short place label out of `delivery_address` text.
    maps_url = extract_maps_url(order.delivery_address)
    place_label = extract_delivery_label(order.delivery_address) if order.delivery_address else None
    amount_paid = float(order.final_total) if order.payment_status == "PAID" else 0.0

    # Keep only outbound logs related to this order number (or any template message).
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
        # Cap history to the 50 most recent messages so JSON stays snappy.
        "template_history": template_history[:50],
    }


# -----------------------------------------------------------------------------
# FUNCTION: _enrich_single_order
# -----------------------------------------------------------------------------
# WHAT: Fetches customer, recent outbound WhatsApp logs (last 100), and any linked
#       `CustomCakeRequest` (with signed photo URLs) for one single order, then
#       serializes it.
# WHY: Reused at the end of every single-order endpoint so the UI immediately gets
#      the fresh, complete order object (including the newly sent template log!).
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


# -----------------------------------------------------------------------------
# FUNCTION: _safe_send_order_template
# -----------------------------------------------------------------------------
# WHAT: Sends a Meta-approved WhatsApp order template notification to the customer,
#       catching any errors safely so the admin action still succeeds.
# WHY: If Meta's servers briefly time out after the baker clicks "Mark Preparing",
#      the database MUST keep the updated status instead of throwing a 500 error!
# INPUTS: db, order, template_name, fallback_text, plus optional extra fields
#         (`reason`, `note`, `eta`, `missing_info`, `contact_phone`).
# OUTPUTS: None (logs a warning if sending fails).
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
        # Build the exact list of `{{1}}`, `{{2}}`, ... variables expected by the Meta template.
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
        # Fail-safe logging: never break an admin update because of a notification hiccup.
        logger.warning(
            "Failed to send WhatsApp template '%s' for order %s: %s",
            template_name,
            order.order_number,
            exc,
        )


# -----------------------------------------------------------------------------
# FUNCTION: _resolve_order_or_404
# -----------------------------------------------------------------------------
# WHAT: Looks up an order by either numeric ID or `BB...` order number, or raises
#       HTTP 404 immediately if it doesn't exist.
# WHY: Avoids repeating the same 4-line lookup + 404 check in 7 different endpoints!
def _resolve_order_or_404(db: Session, order_ref: str | int) -> Order:
    order = OrderService(db).get_by_ref(order_ref)
    if not order:
        raise HTTPException(status_code=404, detail="Order not found")
    return order


# =============================================================================
# PYDANTIC SCHEMAS (Input JSON Shapes & Validation)
# =============================================================================
# WHAT: Define what fields clients are allowed/required to send in POST/PUT/PATCH
#       requests. FastAPI rejects invalid types/missing fields automatically with 422.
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
    # `ge=0` prevents negative order totals.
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


# =============================================================================
# CATEGORY ENDPOINTS
# =============================================================================
# WHAT: Read all categories (public), or create/update a category (admin only).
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


# =============================================================================
# PRODUCT ENDPOINTS
# =============================================================================
# WHAT: Browse products/variants (public), or create/edit/deactivate products
#       and bulk-import the bakery PDF catalogue (admin only).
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
        # `model_dump()` converts each Pydantic `VariantIn` object into a plain dict.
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
    # `exclude_unset=True` sends ONLY fields included in the JSON request body (partial update safe!).
    p = ProductService(db).update_product(product_id, **payload.model_dump(exclude_unset=True))
    if not p:
        raise HTTPException(status_code=404, detail="Product not found")
    return {"id": p.id, "product_code": p.product_code, "is_active": p.is_active}


# Soft-deletes a product by setting `is_active = False` (keeps old order references intact).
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


# Triggers the catalogue importer script to load cakes/prices from the bakery catalogue source.
@router.post("/products/import-catalogue")
def run_catalogue_import(
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    return import_catalogue(db)


# =============================================================================
# CUSTOMER ENDPOINTS (Admin only)
# =============================================================================
# WHAT: Lists all customers enriched with computed stats: total orders, active
#       orders, lifetime spend, last active timestamp, and unique saved delivery
#       Google Maps pins.
# HOW (batching for speed):
#   1. Load all customers.
#   2. Fetch ALL their orders in ONE query using `Order.customer_id.in_(cust_ids)`.
#   3. Group orders per customer inside a Python dict (`orders_by_cust`).
#   4. Compute stats and deduplicate saved map URLs using a Python `set`.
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
    # `setdefault` creates an empty list the first time we see a customer ID, then appends.
    orders_by_cust: dict[int, list[Order]] = {}
    for o in orders:
        orders_by_cust.setdefault(o.customer_id, []).append(o)

    result: list[dict] = []
    for c in customers:
        cust_orders = orders_by_cust.get(c.id, [])
        total_orders = len(cust_orders)
        active_orders = sum(1 for o in cust_orders if o.order_status not in {"COMPLETED", "CANCELLED"})
        # Lifetime spend excludes cancelled and refunded orders.
        total_spent = sum(
            float(o.final_total)
            for o in cust_orders
            if o.order_status != "CANCELLED" and o.payment_status != "REFUNDED"
        )
        last_order_dt = max((_as_utc(o.created_at) for o in cust_orders if o.created_at), default=None)
        # Most recent interaction across WhatsApp messages, orders, and profile updates.
        activity_candidates = [
            dt
            for dt in (_as_utc(c.last_incoming_message_at), last_order_dt, _as_utc(c.updated_at))
            if dt is not None
        ]
        last_active_dt = max(activity_candidates, default=None)

        # Deduplicate saved delivery locations by Google Maps URL.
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


# =============================================================================
# ORDER ENDPOINTS (Admin only)
# =============================================================================
# -----------------------------------------------------------------------------
# ENDPOINT: GET /orders
# -----------------------------------------------------------------------------
# WHAT: Lists all orders enriched with customer details, WhatsApp template logs,
#       and custom cake info (including signed reference-photo URLs).
# WHY: Uses 3 bulk queries (`in_`) + dictionary maps instead of querying inside
#      a loop (avoids N+1 slowdown!).
@router.get("/orders")
async def list_orders(db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    orders = OrderService(db).list_orders()
    if not orders:
        return []

    # Bulk-load unique customers into `cust_map` (`customer_id -> Customer`).
    cust_ids = list({o.customer_id for o in orders})
    customers = db.query(Customer).filter(Customer.id.in_(cust_ids)).all()
    cust_map = {c.id: c for c in customers}

    # Bulk-load outbound WhatsApp message logs grouped by phone number.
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

    # Bulk-load linked custom cake requests (with images preloaded) keyed by order number.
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


# Fetches a single enriched order by numeric ID or `BB...` order number.
@router.get("/orders/{order_ref}")
async def get_order(order_ref: str, db: Session = Depends(get_db), _admin: AdminUser = Depends(get_current_admin)):
    order = _resolve_order_or_404(db, order_ref)
    return await _enrich_single_order(db, order)


# Creates a manual order placed by the admin from the dashboard (`order_source="admin"`).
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
        # Turn business-rule errors (invalid product, bad stock, etc.) into HTTP 400 Bad Request.
        raise HTTPException(status_code=400, detail=str(exc))


# Updates order status (enforces state machine) and automatically sends the matching WhatsApp template.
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

    # Automatically notify the customer on WhatsApp if this status has an approved template.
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


# Updates payment status (`PAID`, `REFUNDED`, `PAYMENT_PENDING`, etc.) and sends the right WhatsApp template.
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


# Modifies order total, schedule, or delivery address and notifies the customer via `order_modified` template.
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


# Reschedules an order's pickup/delivery date & time and notifies the customer via `order_rescheduled`.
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


# Sends a friendly WhatsApp pickup reminder template without changing order status.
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


# Cancels an order (restoring ready-made stock automatically) and sends `order_cancelled`.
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


# =============================================================================
# INVENTORY ENDPOINTS (Admin only)
# =============================================================================
# WHAT: View stock across all products/variants or manually add/subtract stock.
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
    # Extra safety check: ensure the variant actually belongs to the `product_id` in the URL!
    if not v or v.product_id != product_id:
        raise HTTPException(status_code=404, detail="Variant not found for product")
    return {"variant_id": v.id, "stock_quantity": v.stock_quantity}
