# =============================================================================
# FILE OVERVIEW: backend/app/api/v1/dashboard.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file powers the Admin Dashboard home page (`/dashboard/overview` and
#   `/dashboard/summary`). It crunches live numbers from the database:
#     - KPI cards (orders today, pending confirmations, monthly revenue, pending
#       payments, open inquiries, pickups vs deliveries).
#     - Chart data series (daily: last 7 days, weekly: last 4 weeks, monthly:
#       last 6 months).
#     - Top cake categories pie/bar breakdown.
#     - Today / Tomorrow / Upcoming schedule grouped in Indian Standard Time (IST).
#     - Quick alert badges and recent/pending order previews.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - Every endpoint requires a logged-in admin (`Depends(get_current_admin)`).
#   - The React dashboard home page fetches `GET /dashboard/overview?range=weekly`
#     to render all charts, stats, and upcoming bakery tasks.
#
# KEY TERMS FOR VIVA:
#   - UTC vs IST (`IST = UTC + 5:30`): Databases store timestamps in UTC (world
#     standard time). When grouping "Today" and "Tomorrow" pickups for an Indian
#     bakery, we convert UTC -> IST so a 1:00 AM IST order isn't shown on yesterday!
#   - `outerjoin` (LEFT OUTER JOIN): Connects `OrderItem -> Product -> Category`
#     while KEEPING custom cakes whose `product_id` is `None` (an inner join
#     would accidentally hide all custom cake orders!).
#   - Walrus operator (`:=`): `(created := _as_utc(o.created_at))` assigns a
#     variable AND uses it inside an `if` condition on the same line.
#   - `divmod(total, 12)`: Returns `(quotient, remainder)` in one step — handy
#     for shifting months across year boundaries (e.g., Jan minus 1 month = Dec).
# =============================================================================

# Date, time, duration (`timedelta`), and UTC timezone utilities.
from datetime import datetime, timedelta, timezone

# FastAPI routing, dependency injection, errors, and query parameter helpers.
from fastapi import APIRouter, Depends, HTTPException, Query
# SQLAlchemy DB session and `joinedload` (eager-load order items in one query).
from sqlalchemy.orm import Session, joinedload

# Auth guard ensuring only logged-in admins can read dashboard analytics.
from app.api.deps import get_current_admin
# App configuration settings.
from app.core.config import Settings, get_settings
# DB session provider per request.
from app.db.session import get_db
# Database models queried for dashboard metrics.
from app.models.admin_user import AdminUser
from app.models.bakery import Category, Order, OrderItem, Product
from app.models.conversation import Customer
from app.models.custom_cake import CustomCakeRequest, SupportTicket
# Pydantic response models for `/dashboard/summary`.
from app.schemas.auth import AdminUserOut, DashboardModulePlaceholder, DashboardSummaryResponse
# Extracts Google Maps links from delivery addresses.
from app.utils.location import extract_maps_url
# IST timezone constant and helpers that parse casual dates/times like "Tomorrow, 5 PM".
from app.utils.scheduling import IST, _extract_date, _extract_time

# All routes here start with `/api/v1/dashboard`.
router = APIRouter(prefix="/dashboard", tags=["Dashboard"])

# Warm bakery color palette cycled through for the "Top Categories" chart.
_CATEGORY_COLORS = ["#D97706", "#B45309", "#F59E0B", "#78350F", "#92400E"]
# Orders that are still in progress (excludes COMPLETED and CANCELLED).
_ACTIVE_STATUSES = {"PENDING", "CONFIRMED", "PREPARING", "READY", "DISPATCHED"}
# Custom cake requests still waiting on the baker or customer.
_OPEN_INQUIRY_STATUSES = {"QUOTE_PENDING", "AWAITING_CUSTOMER_APPROVAL"}


# -----------------------------------------------------------------------------
# FUNCTION: _as_utc
# -----------------------------------------------------------------------------
# WHAT: Ensures a Python `datetime` is timezone-aware in UTC.
# WHY: Python crashes if you compare a "naive" datetime (no timezone) with an
#      "aware" datetime (has UTC). Normalizing everything to UTC prevents crashes.
def _as_utc(dt: datetime | None) -> datetime | None:
    if dt is None:
        return None
    # `.replace(tzinfo=...)` tags a naive DB timestamp as UTC; `.astimezone(...)` converts non-UTC.
    return dt.replace(tzinfo=timezone.utc) if dt.tzinfo is None else dt.astimezone(timezone.utc)


# -----------------------------------------------------------------------------
# FUNCTION: _iso
# -----------------------------------------------------------------------------
# WHAT: Converts a `datetime` to a UTC ISO-8601 string for JSON responses.
def _iso(dt: datetime | None) -> str | None:
    utc = _as_utc(dt)
    return utc.isoformat() if utc else None


# -----------------------------------------------------------------------------
# FUNCTION: _month_start
# -----------------------------------------------------------------------------
# WHAT: Returns midnight on the 1st day of the given datetime's month (UTC).
# EXAMPLE: `2026-12-23 15:40` -> `2026-12-01 00:00`.
def _month_start(dt: datetime) -> datetime:
    return datetime(dt.year, dt.month, 1, tzinfo=timezone.utc)


# -----------------------------------------------------------------------------
# FUNCTION: _shift_months
# -----------------------------------------------------------------------------
# WHAT: Moves a month-start datetime forward or backward by `delta_months`.
# WHY: Simple `timedelta(days=30)` is inaccurate because months have 28–31 days!
# HOW: Converts `(year, month)` into total months since year 0, adds `delta_months`,
#      and uses `divmod(total, 12)` to convert back into `(new_year, new_month_0_to_11)`.
def _shift_months(dt: datetime, delta_months: int) -> datetime:
    total = (dt.year * 12 + (dt.month - 1)) + delta_months
    year, month_idx = divmod(total, 12)
    return datetime(year, month_idx + 1, 1, tzinfo=timezone.utc)


# -----------------------------------------------------------------------------
# FUNCTION: _build_orders_series
# -----------------------------------------------------------------------------
# WHAT: Groups non-cancelled orders into time buckets for the dashboard trend chart.
# WHY: Lets admins switch the chart between `"daily"`, `"weekly"`, and `"monthly"`.
# INPUTS:
#   - orders (list[Order]): All orders from the DB.
#   - range_key (str): `"daily"` (last 7 days), `"weekly"` (last 4 weeks), or `"monthly"` (last 6 months).
#   - now (datetime): Current UTC time.
# OUTPUTS:
#   - list[dict]: Each point has `label`, `orders` (count), and `revenue` (sum).
# HOW: Loops backward over each time window `[start, end)`, filters orders created
#      inside that window, counts them, and sums their `final_total`.
def _build_orders_series(orders: list[Order], range_key: str, now: datetime) -> list[dict]:
    # Cancelled orders are excluded from order volume and revenue charts.
    valid_orders = [o for o in orders if o.order_status != "CANCELLED"]
    series: list[dict] = []

    if range_key == "daily":
        today_start = datetime(now.year, now.month, now.day, tzinfo=timezone.utc)
        # `range(6, -1, -1)` counts 6, 5, 4, 3, 2, 1, 0 so oldest day is first and today is last.
        for offset in range(6, -1, -1):
            start = today_start - timedelta(days=offset)
            end = start + timedelta(days=1)
            # Walrus operator `:=` saves `_as_utc(o.created_at)` into `created` while checking `is not None`.
            bucket = [
                o for o in valid_orders
                if (created := _as_utc(o.created_at)) is not None and start <= created < end
            ]
            series.append(
                {
                    "label": start.strftime("%d %b"),
                    "orders": len(bucket),
                    "revenue": round(sum(float(o.final_total) for o in bucket), 2),
                }
            )
    elif range_key == "weekly":
        today_start = datetime(now.year, now.month, now.day, tzinfo=timezone.utc)
        # 4 rolling 7-day windows: Wk 1 (oldest) -> Wk 4 (most recent 7 days).
        for week_idx in range(3, -1, -1):
            end = today_start + timedelta(days=1) - timedelta(days=week_idx * 7)
            start = end - timedelta(days=7)
            bucket = [
                o for o in valid_orders
                if (created := _as_utc(o.created_at)) is not None and start <= created < end
            ]
            series.append(
                {
                    "label": f"Wk {4 - week_idx}",
                    "orders": len(bucket),
                    "revenue": round(sum(float(o.final_total) for o in bucket), 2),
                }
            )
    else:  # monthly
        cur_month = _month_start(now)
        # Last 6 calendar months using exact `_shift_months` math.
        for offset in range(5, -1, -1):
            start = _shift_months(cur_month, -offset)
            end = _shift_months(start, 1)
            bucket = [
                o for o in valid_orders
                if (created := _as_utc(o.created_at)) is not None and start <= created < end
            ]
            series.append(
                {
                    "label": start.strftime("%b"),
                    "orders": len(bucket),
                    "revenue": round(sum(float(o.final_total) for o in bucket), 2),
                }
            )

    return series


# -----------------------------------------------------------------------------
# FUNCTION: _build_two_day_schedule
# -----------------------------------------------------------------------------
# WHAT: Groups active orders into **Today**, **Tomorrow**, and **Upcoming (Later)**
#       buckets using Indian Standard Time (IST), counting pickups vs deliveries
#       and showing the earliest upcoming time slot.
# WHY: Customers type dates in many formats — sometimes ISO (`"2026-12-23T17:00"`),
#      sometimes casual WhatsApp text (`"Tomorrow, 5 PM"`). This function parses
#      BOTH and sorts everything into the right IST day for the bakery kitchen!
# INPUTS:
#   - active_orders (list[Order]): Orders still active (not completed/cancelled).
#   - now_utc (datetime): Current time in UTC.
# OUTPUTS:
#   - list[dict]: Schedule cards with `day_label`, `pickups`, `deliveries`, `next_slot`.
# HOW:
#   1. Convert `now_utc` to IST (`now_local`) to compute India's real `today` and `tomorrow`.
#   2. Prepare three buckets: `today`, `tomorrow`, `later`.
#   3. For each active order, try parsing `requested_datetime` as ISO first; if that
#      fails, fall back to `_extract_date` / `_extract_time` natural-language parsers.
#   4. Assign to `today` (also catches overdue/undated orders), `tomorrow`, or `later`.
#   5. Increment `deliveries` or `pickups`, sort slots by `(year, month, day, hour, minute)`,
#      and omit `later` if it has zero orders.
def _build_two_day_schedule(active_orders: list[Order], now_utc: datetime) -> list[dict]:
    """Group active orders into Today, Tomorrow (and Upcoming if any later orders exist)."""
    # Convert UTC clock to Indian Standard Time (UTC+5:30) so midnight boundaries match the bakery.
    now_local = now_utc.astimezone(IST)
    today = now_local.date()
    tomorrow = today + timedelta(days=1)

    buckets: dict[str, dict] = {
        "today": {
            "day_label": f"Today ({today.day} {today.strftime('%b')})",
            "pickups": 0,
            "deliveries": 0,
            "slots": [],
        },
        "tomorrow": {
            "day_label": f"Tomorrow ({tomorrow.day} {tomorrow.strftime('%b')})",
            "pickups": 0,
            "deliveries": 0,
            "slots": [],
        },
        "later": {
            "day_label": "Upcoming (Later)",
            "pickups": 0,
            "deliveries": 0,
            "slots": [],
        },
    }

    for o in active_orders:
        raw = (o.requested_datetime or "").strip()
        target_date = None
        # Default sort tuple puts unknown times at the very end when sorting ascending.
        sort_key = (9999, 12, 31, 23, 59)
        display_slot = raw or "Time TBD"

        # Strategy 1: Parse strict ISO-8601 datetime strings (e.g., "2026-12-23T11:30:00Z").
        if raw and "T" in raw:
            try:
                # Replace trailing "Z" with "+00:00" for Python `fromisoformat` compatibility, then convert to IST.
                parsed = datetime.fromisoformat(raw.replace("Z", "+00:00")).astimezone(IST)
                target_date = parsed.date()
                # Convert 24-hour clock to friendly 12-hour AM/PM display (e.g., 17:00 -> "5 PM").
                hour12 = parsed.hour % 12 or 12
                minute_part = f":{parsed.minute:02d}" if parsed.minute else ""
                ampm = "AM" if parsed.hour < 12 else "PM"
                display_slot = f"{hour12}{minute_part} {ampm}"
                sort_key = (parsed.year, parsed.month, parsed.day, parsed.hour, parsed.minute)
            except ValueError:
                pass

        # Strategy 2: Fall back to casual text parsing (e.g., "Tomorrow, 6 PM" or "25 Dec · Evening").
        if target_date is None and raw:
            extracted_date, _ = _extract_date(raw, now_local)
            extracted_time = _extract_time(raw)
            if extracted_date is not None:
                target_date = extracted_date
                h, m = extracted_time if extracted_time else (23, 59)
                sort_key = (target_date.year, target_date.month, target_date.day, h, m)
                if "," in raw:
                    display_slot = raw.split(",", 1)[1].strip() or raw
                elif "·" in raw:
                    display_slot = raw.split("·", 1)[1].strip() or raw

        # Place undated or overdue orders into "today" so bakers immediately notice and prioritize them.
        if target_date is None or target_date <= today:
            key = "today"
        elif target_date == tomorrow:
            key = "tomorrow"
        else:
            key = "later"
            if target_date is not None:
                date_tag = f"{target_date.day} {target_date.strftime('%b')}"
                if date_tag.lower() not in display_slot.lower():
                    display_slot = f"{date_tag}, {display_slot}"

        bucket = buckets[key]
        if o.fulfilment_type == "delivery":
            bucket["deliveries"] += 1
        else:
            bucket["pickups"] += 1
        bucket["slots"].append((sort_key, display_slot))

    result: list[dict] = []
    for key in ("today", "tomorrow", "later"):
        b = buckets[key]
        total = b["pickups"] + b["deliveries"]
        # Hide the "Upcoming (Later)" card if there are no future orders beyond tomorrow.
        if key == "later" and total == 0:
            continue
        if b["slots"]:
            # Sort by the `(year, month, day, hour, minute)` tuple so index 0 is the earliest slot!
            b["slots"].sort(key=lambda item: item[0])
            next_slot = f"Next: {b['slots'][0][1]}"
        else:
            next_slot = "No orders scheduled"
        result.append(
            {
                "day_label": b["day_label"],
                "pickups": b["pickups"],
                "deliveries": b["deliveries"],
                "next_slot": next_slot,
            }
        )
    return result


# -----------------------------------------------------------------------------
# FUNCTION: _order_preview
# -----------------------------------------------------------------------------
# WHAT: Creates a compact summary dict for an order card on the dashboard.
# WHY: The home page only needs short previews (customer, "2x Truffle Cake +1 more",
#      total, status), not the full heavy order payload.
def _order_preview(order: Order, cust_map: dict[int, Customer]) -> dict:
    cust = cust_map.get(order.customer_id)
    item_names = [f"{i.quantity}x {i.product_name_snapshot}" for i in (order.items or [])]
    # Show up to 2 item names, then collapse the rest into "+N more".
    items_summary = ", ".join(item_names[:2])
    if len(item_names) > 2:
        items_summary += f" +{len(item_names) - 2} more"
    return {
        "id": order.id,
        "order_number": order.order_number,
        "customer_name": cust.name if cust else None,
        "customer_phone": cust.whatsapp_number if cust else None,
        "items_summary": items_summary or "Order items",
        "final_total": float(order.final_total),
        "fulfilment_type": order.fulfilment_type,
        "requested_datetime": order.requested_datetime,
        "delivery_maps_url": extract_maps_url(order.delivery_address),
        "order_status": order.order_status,
        "payment_status": order.payment_status,
        "created_at": _iso(order.created_at),
    }


# -----------------------------------------------------------------------------
# ENDPOINT: GET /dashboard/summary
# -----------------------------------------------------------------------------
# WHAT: Lightweight protected endpoint confirming admin login & returning portal modules.
# WHY: Used by the frontend during initial dashboard shell loading to verify JWT auth.
# INPUTS: admin (injected via `get_current_admin`), settings (`get_settings`).
# OUTPUTS: `DashboardSummaryResponse` validated by Pydantic (`response_model=...`).
@router.get("/summary", response_model=DashboardSummaryResponse)
def get_dashboard_summary(
    admin: AdminUser = Depends(get_current_admin),
    settings: Settings = Depends(get_settings),
) -> DashboardSummaryResponse:
    """Protected initial dashboard endpoint verifying backend admin authorization."""
    return DashboardSummaryResponse(
        # `model_validate` converts the SQLAlchemy `AdminUser` object into a safe public schema (no password hash!).
        admin=AdminUserOut.model_validate(admin),
        environment=settings.environment,
        message="Welcome to the BakeBridge Admin Portal. Authentication and role verification are active.",
        modules=[
            DashboardModulePlaceholder(
                key="orders",
                title="Order Management",
                description="Review custom cake requests, approvals, and fulfillment schedules.",
                status="coming_soon",
            ),
            DashboardModulePlaceholder(
                key="bakers",
                title="Baker Directory",
                description="Manage verified artisan bakers, storefronts, and capacity.",
                status="coming_soon",
            ),
            DashboardModulePlaceholder(
                key="catalog",
                title="Cake Catalog",
                description="Curate seasonal collections, flavors, and pricing tiers.",
                status="coming_soon",
            ),
            DashboardModulePlaceholder(
                key="analytics",
                title="Operations Insights",
                description="Track conversion metrics, delivery timeliness, and store health.",
                status="coming_soon",
            ),
        ],
    )


# -----------------------------------------------------------------------------
# ENDPOINT: GET /dashboard/overview
# -----------------------------------------------------------------------------
# WHAT: Computes and returns ALL live KPIs, chart data, top categories, quick
#       alerts, upcoming IST schedule, pending orders, and recent orders.
# WHY: One single API call populates the entire Admin Dashboard home screen fast!
# INPUTS:
#   - range (`range_param`): `"daily"`, `"weekly"` (default), or `"monthly"`.
#   - db (Session): Active DB session.
#   - _admin (AdminUser): Verifies the caller is a logged-in admin.
# OUTPUTS:
#   - dict containing every metric and list needed by the dashboard UI.
# HOW (step-by-step):
#   1. Validate `range` parameter (400 error if invalid).
#   2. Compute date boundaries (`today_start`, `yesterday_start`, `this_month_start`, `prev_month_start`).
#   3. Load orders (with items via `joinedload`) and customers into a fast dict lookup map.
#   4. Count today vs yesterday orders, active pickups vs deliveries, monthly revenue vs last month,
#      pending payment amount, and open custom cake / support inquiries.
#   5. Query top 5 categories using `outerjoin` so custom cakes (`product_id=None`) aren't dropped!
#   6. Build actionable `quick_alerts` banners for pending orders, quotes, tickets, and payments.
#   7. Return the combined dashboard JSON payload.
@router.get("/overview")
def get_dashboard_overview(
    # Reads `?range=weekly` from the URL query string (`alias="range"` avoids shadowing Python's `range()`!).
    range_param: str = Query(default="weekly", alias="range"),
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
) -> dict:
    range_key = range_param.strip().lower()
    if range_key not in {"daily", "weekly", "monthly"}:
        raise HTTPException(
            status_code=400,
            detail="Invalid range parameter. Must be one of: daily, weekly, monthly.",
        )

    now = datetime.now(timezone.utc)
    today_start = datetime(now.year, now.month, now.day, tzinfo=timezone.utc)
    yesterday_start = today_start - timedelta(days=1)
    this_month_start = _month_start(now)
    prev_month_start = _shift_months(this_month_start, -1)

    # Fetch all orders newest-first with their line items eager-loaded in one SQL JOIN.
    orders = (
        db.query(Order)
        .options(joinedload(Order.items))
        .order_by(Order.created_at.desc(), Order.id.desc())
        .all()
    )
    customers = db.query(Customer).all()
    # Dictionary map (`customer_id -> Customer`) gives instant O(1) lookup below.
    cust_map = {c.id: c for c in customers}

    pending_orders_all = [o for o in orders if o.order_status == "PENDING"]
    active_orders = [o for o in orders if o.order_status in _ACTIVE_STATUSES]

    # Compare non-cancelled orders placed today vs yesterday.
    orders_today_count = sum(
        1
        for o in orders
        if o.order_status != "CANCELLED"
        and (c := _as_utc(o.created_at)) is not None
        and c >= today_start
    )
    orders_yesterday_count = sum(
        1
        for o in orders
        if o.order_status != "CANCELLED"
        and (c := _as_utc(o.created_at)) is not None
        and yesterday_start <= c < today_start
    )
    diff_today = orders_today_count - orders_yesterday_count
    orders_today_delta_text = (
        f"+{diff_today} vs yesterday"
        if diff_today > 0
        else (f"{diff_today} vs yesterday" if diff_today < 0 else "0 vs yesterday")
    )

    two_day_pickups_count = sum(1 for o in active_orders if o.fulfilment_type == "pickup")
    two_day_deliveries_count = sum(1 for o in active_orders if o.fulfilment_type == "delivery")

    # Revenue excludes CANCELLED and REFUNDED orders.
    monthly_revenue = round(
        sum(
            float(o.final_total)
            for o in orders
            if o.order_status != "CANCELLED"
            and o.payment_status != "REFUNDED"
            and (c := _as_utc(o.created_at)) is not None
            and c >= this_month_start
        ),
        2,
    )
    prev_month_revenue = sum(
        float(o.final_total)
        for o in orders
        if o.order_status != "CANCELLED"
        and o.payment_status != "REFUNDED"
        and (c := _as_utc(o.created_at)) is not None
        and prev_month_start <= c < this_month_start
    )
    # Guard against division-by-zero when last month had 0 revenue.
    if prev_month_revenue > 0:
        pct = ((monthly_revenue - prev_month_revenue) / prev_month_revenue) * 100.0
        sign = "+" if pct > 0 else ""
        monthly_revenue_delta_text = f"{sign}{pct:.1f}% vs last month"
    elif monthly_revenue > 0:
        monthly_revenue_delta_text = "New revenue this month"
    else:
        monthly_revenue_delta_text = "No change vs last month"

    # Total rupee amount still waiting to be collected from active non-cancelled orders.
    pending_payments_amount = round(
        sum(
            float(o.final_total)
            for o in orders
            if o.order_status != "CANCELLED" and o.payment_status in {"PAYMENT_PENDING", "PARTIAL"}
        ),
        2,
    )

    # Count open custom cake inquiries and open human support tickets directly in SQL.
    quote_pending_count = (
        db.query(CustomCakeRequest)
        .filter(CustomCakeRequest.status == "QUOTE_PENDING")
        .count()
    )
    open_custom_count = (
        db.query(CustomCakeRequest)
        .filter(CustomCakeRequest.status.in_(_OPEN_INQUIRY_STATUSES))
        .count()
    )
    open_support_count = (
        db.query(SupportTicket)
        .filter(SupportTicket.status == "OPEN")
        .count()
    )
    open_inquiries_count = open_custom_count + open_support_count

    # Top categories across non-cancelled order items
    cat_counts: dict[str, int] = {}
    valid_order_ids = [o.id for o in orders if o.order_status != "CANCELLED"]
    if valid_order_ids:
        # `outerjoin` (LEFT JOIN) keeps items even if `product_id` or `category_id` is NULL (e.g., custom cakes).
        rows = (
            db.query(OrderItem.product_code, OrderItem.quantity, Category.name)
            .outerjoin(Product, OrderItem.product_id == Product.id)
            .outerjoin(Category, Product.category_id == Category.id)
            .filter(OrderItem.order_id.in_(valid_order_ids))
            .all()
        )
        for product_code, qty, cat_name in rows:
            if product_code == "CUSTOM":
                label = "Custom Cakes"
            elif cat_name:
                label = cat_name
            else:
                label = "Classic Cakes"
            cat_counts[label] = cat_counts.get(label, 0) + int(qty or 1)

    total_units = sum(cat_counts.values())
    top_categories: list[dict] = []
    if total_units > 0:
        # Sort categories by highest count first and keep only the top 5 for the chart.
        for idx, (name, count) in enumerate(
            sorted(cat_counts.items(), key=lambda kv: kv[1], reverse=True)[:5]
        ):
            top_categories.append(
                {
                    "name": name,
                    "orders": count,
                    "percentage": round((count / total_units) * 100.0, 1),
                    # Modulo `%` wraps safely around the color list if needed.
                    "color_hex": _CATEGORY_COLORS[idx % len(_CATEGORY_COLORS)],
                }
            )

    # Build clickable alert cards pointing admins to whichever page needs attention right now.
    quick_alerts: list[dict] = []
    if pending_orders_all:
        quick_alerts.append(
            {
                "id": "pending_orders",
                "severity": "warning",
                "title": f"{len(pending_orders_all)} order(s) awaiting confirmation",
                "subtitle": "Confirm new orders to begin preparation.",
                "time_ago": "Live",
                "action_route": "/orders",
            }
        )
    if quote_pending_count:
        quick_alerts.append(
            {
                "id": "quote_pending",
                "severity": "info",
                "title": f"{quote_pending_count} custom cake quote(s) pending",
                "subtitle": "Review reference photos and send quotations.",
                "time_ago": "Live",
                "action_route": "/inquiries",
            }
        )
    if open_support_count:
        quick_alerts.append(
            {
                "id": "open_support",
                "severity": "urgent",
                "title": f"{open_support_count} open support ticket(s)",
                "subtitle": "Customers are waiting for team assistance.",
                "time_ago": "Live",
                "action_route": "/inquiries",
            }
        )
    if pending_payments_amount > 0:
        quick_alerts.append(
            {
                "id": "pending_payments",
                "severity": "info",
                "title": f"₹{pending_payments_amount:,.2f} pending payments",
                "subtitle": "Follow up with payment reminders if needed.",
                "time_ago": "Live",
                "action_route": "/orders",
            }
        )

    # Final JSON response consumed by the React Admin Dashboard overview screen.
    return {
        "range": range_key,
        "pending_confirmations_count": len(pending_orders_all),
        "orders_today_count": orders_today_count,
        "orders_today_delta_text": orders_today_delta_text,
        "two_day_pickups_count": two_day_pickups_count,
        "two_day_deliveries_count": two_day_deliveries_count,
        "monthly_revenue": monthly_revenue,
        "monthly_revenue_delta_text": monthly_revenue_delta_text,
        "pending_payments_amount": pending_payments_amount,
        "open_inquiries_count": open_inquiries_count,
        "orders_series": _build_orders_series(orders, range_key, now),
        "top_categories": top_categories,
        "pending_orders": [_order_preview(o, cust_map) for o in pending_orders_all[:5]],
        "quick_alerts": quick_alerts,
        "upcoming_schedule": _build_two_day_schedule(active_orders, now),
        "recent_orders": [_order_preview(o, cust_map) for o in orders[:6]],
    }
