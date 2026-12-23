# ==============================================================================
# FILE OVERVIEW:
# This file manages BakeBridge's 17 Meta-approved WhatsApp Utility Templates.
#
# WHY DO TEMPLATES EXIST? (Very common viva question!)
# WhatsApp has a strict business rule:
#   - You can send normal free-form text messages ONLY within 24 hours after the
#     customer last messaged you (called the "24-hour customer service window").
#   - Outside that 24-hour window (for example, sending "Your cake is ready!"
#     2 days after the order was placed), Meta BLOCKS free-form messages!
#   - To message a customer anytime for genuine order updates, you MUST use a
#     pre-approved "Utility Template" registered inside Meta Business Manager.
#   - Meta also strictly checks template rules: exact template name, exact
#     language ("en"), exact number of {{1}}, {{2}} placeholders, NO newlines,
#     NO tabs, NO 4+ consecutive spaces, and NO empty placeholder values.
#
# How it fits into BakeBridge:
# 1. `TEMPLATE_REGISTRY` lists all 17 approved templates and their exact parameter counts.
# 2. Helper functions clean text, format INR amounts (without "₹" since Meta templates
#    already have "₹{{n}}" built in), and build the exact parameter list for an Order.
# 3. `TemplateService.send_notification()` validates everything before asking
#    `WhatsAppClient` to send the template (or plain text if allowed and window is open).
# ==============================================================================

# Date/time tools for IST timezone conversion and checking the 24-hour WhatsApp window.
from datetime import datetime, timedelta, timezone
# Used in type hint for currency amounts coming from SQLAlchemy models.
from decimal import Decimal
# Regex library used to clean invalid whitespace and split dates/times from strings.
import re
# SQLAlchemy database session type.
from sqlalchemy.orm import Session

# Customer model used to check `last_incoming_message_at` for the 24-hour service window.
from app.models.conversation import Customer
# The WhatsApp API sender class that actually transmits template/text messages.
from app.services.whatsapp_client import WhatsAppClient

# Indian Standard Time (UTC + 5 hours 30 minutes) so dates match the bakery's local clock.
IST = timezone(timedelta(hours=5, minutes=30))

# Exact Meta-approved BakeBridge Utility templates (verified via Meta Graph API WABA 4586532151616968).
# All templates are lang="en", status="APPROVED", no headers or buttons.
# `param_count` tells us the exact number of {{1}}..{{n}} variables Meta expects — if we send
# the wrong count, Meta rejects the entire message!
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


# ==============================================================================
# FUNCTION: clean_template_param
# WHAT: Cleans any text before inserting it into a Meta WhatsApp template variable ({{1}}, {{2}}...).
# WHY:  Meta's API immediately rejects templates containing newlines, tabs, excessive spaces,
#       empty strings, or overly long text.
# INPUTS:
#   - `value` (object): Raw data to clean (could be str, int, None, etc.).
#   - `fallback` (str): Safe replacement if the cleaned value turns out empty (default "N/A").
#   - `max_len` (int): Maximum allowed length (default 900 chars, under Meta's limits).
# OUTPUTS: (str): Clean, single-line, non-empty string trimmed to `max_len`.
# HOW:  Converts to string, replaces newlines/tabs with spaces, collapses repeated spaces,
#       strips edges, applies fallback if blank, and truncates to `max_len`.
# ==============================================================================
def clean_template_param(value: object, *, fallback: str = "N/A", max_len: int = 900) -> str:
    """Sanitize a WhatsApp template body variable (no newlines, tabs, or >4 spaces; never empty)."""
    # Turn value into text safely (if None, treat as empty string "").
    raw = str(value if value is not None else "")
    # Replace any line breaks (\r, \n) or tab characters (\t) with a single space.
    cleaned = re.sub(r"[\r\n\t]+", " ", raw)
    # Collapse 2 or more consecutive spaces into just 1 space, then trim leading/trailing spaces.
    cleaned = re.sub(r" {2,}", " ", cleaned).strip()
    # Meta forbids empty template parameters — return fallback text if nothing is left.
    if not cleaned:
        return fallback
    # Cut off at `max_len` characters so we never exceed Meta's size limits.
    return cleaned[:max_len]


# ==============================================================================
# FUNCTION: format_plain_amount
# WHAT: Formats a money amount as a clean plain number WITHOUT the "₹" symbol.
# WHY:  Our approved Meta templates already have "₹{{3}}" written inside them.
#       If we sent "₹500", the customer would see "₹₹500" by mistake!
# INPUTS:  `amount` (Decimal | float | int | None): The rupee amount.
# OUTPUTS: (str): Clean number like "500" (if whole) or "500.50" (if decimals exist).
# HOW:  Converts to float, drops ".00" for whole numbers, otherwise shows 2 decimal places.
# ==============================================================================
def format_plain_amount(amount: Decimal | float | int | None) -> str:
    """Format INR amount WITHOUT currency symbol because approved templates already include '₹{{n}}'."""
    # Convert Decimal/int/None safely to float (None becomes 0.0).
    val = float(amount or 0)
    # Show "500" instead of "500.00" when there are no paise.
    if val.is_integer():
        return str(int(val))
    # Otherwise keep exactly 2 decimal places (e.g., "499.50").
    return f"{val:.2f}"


# ==============================================================================
# FUNCTION: today_ist_label
# WHAT: Returns today's date in India as a friendly string like "23 December 2026".
# WHY:  Used as a default/fallback date for templates (like `order_delivered`).
# INPUTS:  None.
# OUTPUTS: (str): Formatted date string in IST.
# HOW:  Reads current time in the IST timezone and formats day + full month name + year.
# ==============================================================================
def today_ist_label() -> str:
    # Get the current date and time in Indian Standard Time.
    now = datetime.now(IST)
    # Build "DD Month YYYY" without a leading zero on single-digit days.
    return f"{now.day} {now.strftime('%B %Y')}"


# ==============================================================================
# FUNCTION: split_date_time
# WHAT: Splits a combined schedule text (like "Tomorrow, 6 PM") into separate (date, time) pieces.
# WHY:  Several Meta templates have TWO separate placeholders: one for Date and one for Time.
# INPUTS:  `raw` (str | None): Combined schedule string from the order.
# OUTPUTS: (tuple[str, str]): A pair `(date_part, time_part)`.
# HOW:
#   1. Clean the input string. If empty -> return (today's date, "As scheduled").
#   2. If there's a comma, split on the first comma (left = date, right = time).
#   3. Otherwise search with regex for a time pattern (like "5 PM" or "17:30") and separate it.
#   4. Fallback: use the full text as date and "As scheduled" as time.
# ==============================================================================
def split_date_time(raw: str | None) -> tuple[str, str]:
    """Split schedule strings like 'Tomorrow, 6 PM' or '25 Dec , 5PM' into (date, time) params."""
    # Sanitize the raw string first (allow empty so we can detect missing schedule).
    text = clean_template_param(raw or "", fallback="")
    # If no schedule was recorded at all, fall back to today's date and generic time text.
    if not text:
        return today_ist_label(), "As scheduled"
    # Best case: string contains a comma like "Tomorrow, 4:00 PM – 6:00 PM".
    if "," in text:
        # Split only on the FIRST comma so any extra commas stay in the time part.
        left, right = text.split(",", 1)
        return (
            clean_template_param(left, fallback=today_ist_label()),
            clean_template_param(right, fallback="As scheduled"),
        )
    # If there's no comma, try finding a clock time like "5pm", "6:30 PM", or "18:00" using regex.
    time_match = re.search(r"\b(\d{1,2}(?::\d{2})?\s*(?:am|pm)|\d{1,2}:\d{2})\b", text, re.IGNORECASE)
    if time_match:
        # Extract the matched time text.
        time_part = time_match.group(1).strip()
        # Take whatever remains before (or after) the time as the date text.
        date_part = text[: time_match.start()].strip(" ,-") or text[time_match.end():].strip(" ,-")
        return (
            clean_template_param(date_part, fallback=today_ist_label()),
            clean_template_param(time_part, fallback="As scheduled"),
        )
    # If no time could be detected, put everything in date and use "As scheduled" for time.
    return text, "As scheduled"


# ==============================================================================
# FUNCTION: build_order_items_summary
# WHAT: Builds a short one-line summary of the cakes inside an order.
# WHY:  Templates like `order_modified` and `cake_design_approval` need a brief
#       description of what was ordered without overflowing message limits.
# INPUTS:  `order`: An Order database object with an `items` list.
# OUTPUTS: (str): Summary like "1 x Chocolate Cake (1 KG), +2 more" or "Custom Order".
# HOW:  Formats up to the first 5 items, appends "+X more" if extra items exist, then sanitizes.
# ==============================================================================
def build_order_items_summary(order) -> str:
    # Safely read `order.items` (if missing or None, use an empty list).
    items = list(getattr(order, "items", None) or [])
    # If no line items exist, assume it's a custom cake order.
    if not items:
        return "Custom Order"
    # Build readable text for at most the first 5 items so the message stays short.
    parts = [
        f"{item.quantity} x {item.product_name_snapshot} ({item.selected_weight})"
        for item in items[:5]
    ]
    # If there are more than 5 items, summarize the rest as "+N more".
    if len(items) > 5:
        parts.append(f"+{len(items) - 5} more")
    # Join all items with commas and sanitize for Meta template rules.
    return clean_template_param(", ".join(parts), fallback="Order items")


# ==============================================================================
# FUNCTION: build_order_template_variables
# WHAT: Builds the EXACT ordered list of placeholder values (`{{1}}`, `{{2}}`, ...)
#       required by a specific Meta-approved template.
# WHY:  Every template in Meta Business Manager expects variables in a specific order
#       and exact count. Putting the mapping in one place prevents mismatched variables
#       (like putting the price where the Order ID belongs!).
# INPUTS:
#   - `order`: Order database object.
#   - `customer_name` (str | None): Customer's name.
#   - `template_name` (str): One of the 17 registered template names.
#   - `reason`, `note`, `eta`, `missing_info`, `contact_phone`: Optional extra details
#     used by operational templates (delay, modification, refund, address clarification, etc.).
# OUTPUTS: (list[str]): Ordered list of sanitized strings matching {{1}}..{{n}}.
# HOW:  Prepares common fields (name, order number, amount, date, time) and returns the
#       exact list required for each template name, or raises ValueError if unsupported.
# ==============================================================================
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
    # Pre-compute the common sanitized fields reused across most templates.
    name = clean_template_param(customer_name, fallback="Customer")
    order_no = clean_template_param(order.order_number, fallback="ORDER")
    # Plain rupee amount WITHOUT "₹" because Meta templates already contain "₹{{n}}".
    amount = format_plain_amount(order.final_total)
    # Split requested date/time into separate pieces for templates that need both.
    date_part, time_part = split_date_time(order.requested_datetime)
    # Keep the full combined schedule string too.
    schedule = clean_template_param(order.requested_datetime, fallback=today_ist_label())

    # 2-param templates: [name, order_number]
    if template_name in {"order_preparing", "order_cancelled"}:
        return [name, order_no]
    # 3-param templates: [name, order_number, amount]
    if template_name in {"order_received", "payment_pending", "payment_received"}:
        return [name, order_no, amount]
    # 4-param confirmation: [name, order_number, amount, full_schedule]
    if template_name == "order_confirmation":
        return [name, order_no, amount, schedule]
    # 3-param ready notice: [name, order_number, date]
    if template_name == "order_ready":
        return [name, order_no, date_part]
    # 3-param dispatched notice: [name, order_number, eta_or_time]
    if template_name == "order_dispatched":
        return [name, order_no, clean_template_param(eta or time_part, fallback="Shortly")]
    # 3-param delivered notice: [name, order_number, today's date in IST]
    if template_name == "order_delivered":
        return [name, order_no, today_ist_label()]
    # 4-param date+time templates: [name, order_number, date, time]
    if template_name in {"pickup_reminder", "order_rescheduled"}:
        return [name, order_no, date_part, time_part]
    # 4-param modified order: [name, order_number, change_details_or_items, new_amount]
    if template_name == "order_modified":
        details = clean_template_param(note, fallback=build_order_items_summary(order))
        return [name, order_no, details, amount]
    # 4-param refund notice: [name, order_number, amount, refund_reference]
    if template_name == "refund_processed":
        ref = clean_template_param(note, fallback=f"REF-{order_no}")
        return [name, order_no, amount, ref]
    # 4-param delay notice: [name, order_number, reason, eta]
    if template_name == "order_delay_notice":
        return [
            name,
            order_no,
            clean_template_param(reason, fallback="High order volume"),
            clean_template_param(eta, fallback="Soon"),
        ]
    # 4-param address help: [name, order_number, current_address, missing_detail]
    if template_name == "address_clarification":
        return [
            name,
            order_no,
            clean_template_param(order.delivery_address, fallback="Shared location"),
            clean_template_param(missing_info, fallback="Landmark / flat number"),
        ]
    # 4-param failed delivery: [name, order_number, reason, contact_phone]
    if template_name == "delivery_attempt_failed":
        return [
            name,
            order_no,
            clean_template_param(reason, fallback="Customer unavailable"),
            clean_template_param(contact_phone, fallback="BakeBridge support"),
        ]
    # 4-param custom cake approval: [name, order_number, cake_items_summary, design_note]
    if template_name == "cake_design_approval":
        return [
            name,
            order_no,
            clean_template_param(build_order_items_summary(order), fallback="Custom cake"),
            clean_template_param(note, fallback="As requested"),
        ]
    # Guard against typos or unregistered template names.
    raise ValueError(f"Unsupported template '{template_name}'.")


# ==============================================================================
# CLASS: TemplateService
# WHAT: Enforces Meta's template & 24-hour service window rules and sends notifications.
# WHY:  Protects BakeBridge from accidentally sending unapproved templates, wrong
#       parameter counts, or free-form messages that Meta would block.
# INPUTS:  `db` (Session): SQLAlchemy database session.
# OUTPUTS: Methods `is_service_window_open()` and `send_notification()`.
# HOW:  Uses `TEMPLATE_REGISTRY` to validate every template call, checks `Customer`
#       timestamps for the 24-hour window, sanitizes variables, and calls `WhatsAppClient`.
# ==============================================================================
class TemplateService:
    """Manages Meta-approved WhatsApp Utility templates."""

    # WHAT: Sets up TemplateService with a DB session and a WhatsAppClient sender.
    # WHY:  DB is needed to look up when the customer last messaged us; client sends the message.
    # INPUTS:  `db` (Session): Database session.
    # OUTPUTS: None.
    # HOW:  Saves `self.db` and creates `WhatsAppClient(db)`.
    def __init__(self, db: Session):
        # Store the database session.
        self.db = db
        # Reusable WhatsApp sender (also logs messages to MessageLog).
        self.client = WhatsAppClient(db)

    # WHAT: Checks whether the customer's 24-hour WhatsApp reply window is currently open.
    # WHY:  Meta allows free-form text ONLY within 24 hours of the customer's last incoming message.
    #       After 24 hours, ONLY approved templates are allowed.
    # INPUTS:  `whatsapp_number` (str): Customer's phone number.
    # OUTPUTS: (bool): True if customer messaged us less than 24 hours ago, False otherwise.
    # HOW:  Looks up `customer.last_incoming_message_at`, attaches UTC timezone if missing,
    #       and checks `(now - last_at) < 24 hours`.
    def is_service_window_open(self, whatsapp_number: str) -> bool:
        # Find the customer record by phone number.
        customer = self.db.query(Customer).filter(Customer.whatsapp_number == whatsapp_number).first()
        # If customer doesn't exist or has never sent us a message, window is closed.
        if not customer or not customer.last_incoming_message_at:
            return False
        # Get the timestamp of their most recent incoming message.
        last_at = customer.last_incoming_message_at
        # Some databases (like SQLite) strip timezone info — assume UTC so subtraction works.
        if last_at.tzinfo is None:
            last_at = last_at.replace(tzinfo=timezone.utc)
        # Return True if strictly less than 24 hours have passed since their last message.
        return (datetime.now(timezone.utc) - last_at) < timedelta(hours=24)

    # WHAT: Validates and sends a WhatsApp notification (approved template, or fallback text if permitted).
    # WHY:  Central gatekeeper that enforces EVERY Meta template rule before anything hits the API.
    # INPUTS:
    #   - `whatsapp_number` (str): Recipient phone number.
    #   - `template_name` (str): Must exist in `TEMPLATE_REGISTRY` and be approved.
    #   - `variables` (list[str]): Values to fill into `{{1}}..{{n}}`.
    #   - `fallback_text` (str): Plain text version used only when `force_template=False` and window is open.
    #   - `force_template` (bool): When True (default), always send the official Meta template.
    # OUTPUTS: (str | None): Meta's WhatsApp message ID if sent, or None if failed/simulated.
    # HOW:
    #   1. Confirm template exists and is approved in `TEMPLATE_REGISTRY`.
    #   2. Confirm `len(variables)` matches Meta's exact `param_count`.
    #   3. If `force_template` is False AND 24-hour window is open, send plain `fallback_text`.
    #   4. Otherwise sanitize every variable, wrap them in Meta's `"body"` components JSON,
    #      and call `self.client.send_template()`.
    async def send_notification(
        self,
        whatsapp_number: str,
        template_name: str,
        variables: list[str],
        fallback_text: str,
        *,
        force_template: bool = True,
    ) -> str | None:
        # Rule 1: Look up template metadata and verify it is registered and approved by Meta.
        meta = TEMPLATE_REGISTRY.get(template_name)
        if not meta or not meta.get("approved"):
            raise ValueError(f"Template '{template_name}' is not approved or not registered.")

        # Rule 2: Verify we are sending the exact number of variables Meta expects.
        expected_count = meta.get("param_count")
        if expected_count is not None and len(variables) != expected_count:
            raise ValueError(
                f"Template '{template_name}' expects {expected_count} parameter(s), got {len(variables)}."
            )

        # If caller allows plain text and the 24-hour window is open, send the simpler text message.
        if not force_template and self.is_service_window_open(whatsapp_number):
            return await self.client.send_text(whatsapp_number, fallback_text)

        # Rule 3: Clean every variable (no newlines, tabs, extra spaces, or empty strings).
        sanitized = [clean_template_param(v) for v in variables]
        # Build the exact JSON `components` format Meta requires for template body parameters.
        components = (
            [{"type": "body", "parameters": [{"type": "text", "text": v} for v in sanitized]}]
            if sanitized
            else None
        )
        # Hand off to WhatsAppClient to actually send the template via Meta's Cloud API.
        return await self.client.send_template(
            to=whatsapp_number,
            template_name=template_name,
            language_code=meta.get("language", "en"),
            components=components,
        )
