from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.orm import Session, joinedload

from app.api.deps import get_current_admin
from app.core.config import Settings, get_settings
from app.db.session import get_db
from app.models.admin_user import AdminUser
from app.models.bakery import Category, Order, OrderItem, Product
from app.models.conversation import Customer
from app.models.custom_cake import CustomCakeRequest, SupportTicket
from app.schemas.auth import AdminUserOut, DashboardModulePlaceholder, DashboardSummaryResponse
from app.utils.location import extract_maps_url
from app.utils.scheduling import IST, _extract_date, _extract_time

router = APIRouter(prefix="/dashboard", tags=["Dashboard"])

_CATEGORY_COLORS = ["#D97706", "#B45309", "#F59E0B", "#78350F", "#92400E"]
_ACTIVE_STATUSES = {"PENDING", "CONFIRMED", "PREPARING", "READY", "DISPATCHED"}
_OPEN_INQUIRY_STATUSES = {"QUOTE_PENDING", "AWAITING_CUSTOMER_APPROVAL"}


def _as_utc(dt: datetime | None) -> datetime | None:
    if dt is None:
        return None
    return dt.replace(tzinfo=timezone.utc) if dt.tzinfo is None else dt.astimezone(timezone.utc)


def _iso(dt: datetime | None) -> str | None:
    utc = _as_utc(dt)
    return utc.isoformat() if utc else None


def _month_start(dt: datetime) -> datetime:
    return datetime(dt.year, dt.month, 1, tzinfo=timezone.utc)


def _shift_months(dt: datetime, delta_months: int) -> datetime:
    total = (dt.year * 12 + (dt.month - 1)) + delta_months
    year, month_idx = divmod(total, 12)
    return datetime(year, month_idx + 1, 1, tzinfo=timezone.utc)


def _build_orders_series(orders: list[Order], range_key: str, now: datetime) -> list[dict]:
    valid_orders = [o for o in orders if o.order_status != "CANCELLED"]
    series: list[dict] = []

    if range_key == "daily":
        today_start = datetime(now.year, now.month, now.day, tzinfo=timezone.utc)
        for offset in range(6, -1, -1):
            start = today_start - timedelta(days=offset)
            end = start + timedelta(days=1)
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


def _build_two_day_schedule(active_orders: list[Order], now_utc: datetime) -> list[dict]:
    """Group active orders into Today, Tomorrow (and Upcoming if any later orders exist)."""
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
        sort_key = (9999, 12, 31, 23, 59)
        display_slot = raw or "Time TBD"

        if raw and "T" in raw:
            try:
                parsed = datetime.fromisoformat(raw.replace("Z", "+00:00")).astimezone(IST)
                target_date = parsed.date()
                hour12 = parsed.hour % 12 or 12
                minute_part = f":{parsed.minute:02d}" if parsed.minute else ""
                ampm = "AM" if parsed.hour < 12 else "PM"
                display_slot = f"{hour12}{minute_part} {ampm}"
                sort_key = (parsed.year, parsed.month, parsed.day, parsed.hour, parsed.minute)
            except ValueError:
                pass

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
        if key == "later" and total == 0:
            continue
        if b["slots"]:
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


def _order_preview(order: Order, cust_map: dict[int, Customer]) -> dict:
    cust = cust_map.get(order.customer_id)
    item_names = [f"{i.quantity}x {i.product_name_snapshot}" for i in (order.items or [])]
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


@router.get("/summary", response_model=DashboardSummaryResponse)
def get_dashboard_summary(
    admin: AdminUser = Depends(get_current_admin),
    settings: Settings = Depends(get_settings),
) -> DashboardSummaryResponse:
    """Protected initial dashboard endpoint verifying backend admin authorization."""
    return DashboardSummaryResponse(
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


@router.get("/overview")
def get_dashboard_overview(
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

    orders = (
        db.query(Order)
        .options(joinedload(Order.items))
        .order_by(Order.created_at.desc(), Order.id.desc())
        .all()
    )
    customers = db.query(Customer).all()
    cust_map = {c.id: c for c in customers}

    pending_orders_all = [o for o in orders if o.order_status == "PENDING"]
    active_orders = [o for o in orders if o.order_status in _ACTIVE_STATUSES]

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
    if prev_month_revenue > 0:
        pct = ((monthly_revenue - prev_month_revenue) / prev_month_revenue) * 100.0
        sign = "+" if pct > 0 else ""
        monthly_revenue_delta_text = f"{sign}{pct:.1f}% vs last month"
    elif monthly_revenue > 0:
        monthly_revenue_delta_text = "New revenue this month"
    else:
        monthly_revenue_delta_text = "No change vs last month"

    pending_payments_amount = round(
        sum(
            float(o.final_total)
            for o in orders
            if o.order_status != "CANCELLED" and o.payment_status in {"PAYMENT_PENDING", "PARTIAL"}
        ),
        2,
    )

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
        for idx, (name, count) in enumerate(
            sorted(cat_counts.items(), key=lambda kv: kv[1], reverse=True)[:5]
        ):
            top_categories.append(
                {
                    "name": name,
                    "orders": count,
                    "percentage": round((count / total_units) * 100.0, 1),
                    "color_hex": _CATEGORY_COLORS[idx % len(_CATEGORY_COLORS)],
                }
            )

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
