from datetime import datetime, timedelta, timezone
from decimal import Decimal
import re
from sqlalchemy.orm import Session

from app.models.conversation import Customer
from app.services.whatsapp_client import WhatsAppClient

IST = timezone(timedelta(hours=5, minutes=30))

# Exact Meta-approved BakeBridge Utility templates (verified via Meta Graph API WABA 4586532151616968).
# All templates are lang="en", status="APPROVED", no headers or buttons.
TEMPLATE_REGISTRY: dict[str, dict] = {
    # 13 Core Order / Payment / Schedule Templates
    "order_received": {"approved": True, "language": "en", "param_count": 3},
    "order_confirmation": {"approved": True, "language": "en", "param_count": 4},
    "payment_pending": {"approved": True, "language": "en", "param_count": 3},
    "payment_received": {"approved": True, "language": "en", "param_count": 3},
    "order_preparing": {"approved": True, "language": "en", "param_count": 2},
    "order_ready": {"approved": True, "language": "en", "param_count": 3},
    "pickup_reminder": {"approved": True, "language": "en", "param_count": 4},
    "order_dispatched": {"approved": True, "language": "en", "param_count": 3},
    "order_delivered": {"approved": True, "language": "en", "param_count": 3},
    "order_modified": {"approved": True, "language": "en", "param_count": 4},
    "order_rescheduled": {"approved": True, "language": "en", "param_count": 4},
    "order_cancelled": {"approved": True, "language": "en", "param_count": 2},
    "refund_processed": {"approved": True, "language": "en", "param_count": 4},
    # 4 Operational Bakery Templates
    "cake_design_approval": {"approved": True, "language": "en", "param_count": 4},
    "order_delay_notice": {"approved": True, "language": "en", "param_count": 4},
    "address_clarification": {"approved": True, "language": "en", "param_count": 4},
    "delivery_attempt_failed": {"approved": True, "language": "en", "param_count": 4},
}


def clean_template_param(value: object, *, fallback: str = "N/A", max_len: int = 900) -> str:
    """Sanitize a WhatsApp template body variable (no newlines, tabs, or >4 spaces; never empty)."""
    raw = str(value if value is not None else "")
    cleaned = re.sub(r"[\r\n\t]+", " ", raw)
    cleaned = re.sub(r" {2,}", " ", cleaned).strip()
    if not cleaned:
        return fallback
    return cleaned[:max_len]


def format_plain_amount(amount: Decimal | float | int | None) -> str:
    """Format INR amount WITHOUT currency symbol because approved templates already include '₹{{n}}'."""
    val = float(amount or 0)
    if val.is_integer():
        return str(int(val))
    return f"{val:.2f}"


def today_ist_label() -> str:
    now = datetime.now(IST)
    return f"{now.day} {now.strftime('%B %Y')}"


def split_date_time(raw: str | None) -> tuple[str, str]:
    """Split schedule strings like 'Tomorrow, 6 PM' or '25 Dec , 5PM' into (date, time) params."""
    text = clean_template_param(raw or "", fallback="")
    if not text:
        return today_ist_label(), "As scheduled"
    if "," in text:
        left, right = text.split(",", 1)
        return (
            clean_template_param(left, fallback=today_ist_label()),
            clean_template_param(right, fallback="As scheduled"),
        )
    time_match = re.search(r"\b(\d{1,2}(?::\d{2})?\s*(?:am|pm)|\d{1,2}:\d{2})\b", text, re.IGNORECASE)
    if time_match:
        time_part = time_match.group(1).strip()
        date_part = text[: time_match.start()].strip(" ,-") or text[time_match.end():].strip(" ,-")
        return (
            clean_template_param(date_part, fallback=today_ist_label()),
            clean_template_param(time_part, fallback="As scheduled"),
        )
    return text, "As scheduled"


def build_order_items_summary(order) -> str:
    items = list(getattr(order, "items", None) or [])
    if not items:
        return "Custom Order"
    parts = [
        f"{item.quantity} x {item.product_name_snapshot} ({item.selected_weight})"
        for item in items[:5]
    ]
    if len(items) > 5:
        parts.append(f"+{len(items) - 5} more")
    return clean_template_param(", ".join(parts), fallback="Order items")


def build_order_template_variables(
    order,
    customer_name: str | None,
    template_name: str,
    *,
    reason: str | None = None,
    note: str | None = None,
    eta: str | None = None,
    missing_info: str | None = None,
    contact_phone: str | None = None,
) -> list[str]:
    """Build the exact Meta-approved {{1}}..{{n}} body parameter list for an Order."""
    name = clean_template_param(customer_name, fallback="Customer")
    order_no = clean_template_param(order.order_number, fallback="ORDER")
    amount = format_plain_amount(order.final_total)
    date_part, time_part = split_date_time(order.requested_datetime)
    schedule = clean_template_param(order.requested_datetime, fallback=today_ist_label())

    if template_name in {"order_preparing", "order_cancelled"}:
        return [name, order_no]
    if template_name in {"order_received", "payment_pending", "payment_received"}:
        return [name, order_no, amount]
    if template_name == "order_confirmation":
        return [name, order_no, amount, schedule]
    if template_name == "order_ready":
        return [name, order_no, date_part]
    if template_name == "order_dispatched":
        return [name, order_no, clean_template_param(eta or time_part, fallback="Shortly")]
    if template_name == "order_delivered":
        return [name, order_no, today_ist_label()]
    if template_name in {"pickup_reminder", "order_rescheduled"}:
        return [name, order_no, date_part, time_part]
    if template_name == "order_modified":
        details = clean_template_param(note, fallback=build_order_items_summary(order))
        return [name, order_no, details, amount]
    if template_name == "refund_processed":
        ref = clean_template_param(note, fallback=f"REF-{order_no}")
        return [name, order_no, amount, ref]
    if template_name == "order_delay_notice":
        return [
            name,
            order_no,
            clean_template_param(reason, fallback="High order volume"),
            clean_template_param(eta, fallback="Soon"),
        ]
    if template_name == "address_clarification":
        return [
            name,
            order_no,
            clean_template_param(order.delivery_address, fallback="Shared location"),
            clean_template_param(missing_info, fallback="Landmark / flat number"),
        ]
    if template_name == "delivery_attempt_failed":
        return [
            name,
            order_no,
            clean_template_param(reason, fallback="Customer unavailable"),
            clean_template_param(contact_phone, fallback="BakeBridge support"),
        ]
    if template_name == "cake_design_approval":
        return [
            name,
            order_no,
            clean_template_param(build_order_items_summary(order), fallback="Custom cake"),
            clean_template_param(note, fallback="As requested"),
        ]
    raise ValueError(f"Unsupported template '{template_name}'.")


class TemplateService:
    """Manages Meta-approved WhatsApp Utility templates."""

    def __init__(self, db: Session):
        self.db = db
        self.client = WhatsAppClient(db)

    def is_service_window_open(self, whatsapp_number: str) -> bool:
        customer = self.db.query(Customer).filter(Customer.whatsapp_number == whatsapp_number).first()
        if not customer or not customer.last_incoming_message_at:
            return False
        last_at = customer.last_incoming_message_at
        if last_at.tzinfo is None:
            last_at = last_at.replace(tzinfo=timezone.utc)
        return (datetime.now(timezone.utc) - last_at) < timedelta(hours=24)

    async def send_notification(
        self,
        whatsapp_number: str,
        template_name: str,
        variables: list[str],
        fallback_text: str,
        *,
        force_template: bool = True,
    ) -> str | None:
        meta = TEMPLATE_REGISTRY.get(template_name)
        if not meta or not meta.get("approved"):
            raise ValueError(f"Template '{template_name}' is not approved or not registered.")

        expected_count = meta.get("param_count")
        if expected_count is not None and len(variables) != expected_count:
            raise ValueError(
                f"Template '{template_name}' expects {expected_count} parameter(s), got {len(variables)}."
            )

        if not force_template and self.is_service_window_open(whatsapp_number):
            return await self.client.send_text(whatsapp_number, fallback_text)

        sanitized = [clean_template_param(v) for v in variables]
        components = (
            [{"type": "body", "parameters": [{"type": "text", "text": v} for v in sanitized]}]
            if sanitized
            else None
        )
        return await self.client.send_template(
            to=whatsapp_number,
            template_name=template_name,
            language_code=meta.get("language", "en"),
            components=components,
        )
