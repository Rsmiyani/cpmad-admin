# =============================================================================
# FILE OVERVIEW: backend/app/services/razorpay_service.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file integrates BakeBridge with Razorpay (our online payment gateway):
#     1. Converts rupee amounts into "paise" safely (₹100.50 -> 10050 paise).
#     2. Verifies cryptographic HMAC-SHA256 signatures from Razorpay webhooks
#        and browser redirect callbacks (so hackers can't fake "I paid!").
#     3. Creates Razorpay Payment Links that customers tap inside WhatsApp.
#     4. Finalizes paid orders atomically & idempotently, then sends approved
#        WhatsApp confirmation templates in strict order.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - Bot calls `create_payment_link(...)` after creating an order so the user
#     can pay online.
#   - `payments.py` calls `verify_webhook_signature`,
#     `verify_payment_link_callback_signature`, and `finalize_paid_order`.
#
# KEY TERMS FOR VIVA:
#   - Paise: Razorpay requires ALL amounts as whole integer paise (₹1 = 100 paise)
#     to avoid decimal rounding bugs over JSON.
#   - HMAC-SHA256: A mathematical "wax seal" computed from the message + secret key.
#     Only someone who knows the secret key can produce the exact matching digest.
#   - `hmac.compare_digest`: Compares two signatures in constant time to defend
#     against "timing attacks" (hackers measuring microsecond comparison differences).
#   - Idempotency (`WebhookEvent` table + `with_for_update()`): Ensures even if
#     Razorpay sends the SAME webhook 3 times (or webhook & callback race at the
#     same millisecond), we mark the order PAID and send WhatsApp messages ONLY ONCE!
#   - Row lock (`with_for_update()`): Tells the DB "lock this order row until I
#     finish updating it" so two simultaneous requests can't collide.
# =============================================================================

# `asyncio.sleep` adds a tiny non-blocking delay between two WhatsApp templates so they arrive in order.
import asyncio
# `hashlib` provides the SHA-256 hashing algorithm used inside HMAC.
import hashlib
# `hmac` computes and safely compares cryptographic signatures.
import hmac
# `logging` writes payment warnings/errors to the server log.
import logging
# `Decimal` + `ROUND_HALF_UP` do exact financial rounding (no binary float errors!).
from decimal import Decimal, ROUND_HALF_UP

# `httpx` makes async HTTP calls to Razorpay's REST API.
import httpx
# `IntegrityError` fires if a duplicate unique `event_key` hits the DB at the exact same instant.
from sqlalchemy.exc import IntegrityError
# SQLAlchemy session type.
from sqlalchemy.orm import Session

# Reads Razorpay API keys and callback URL from `.env` configuration.
from app.core.config import get_settings
# DB models: `Order`, `Customer`, and `WebhookEvent` (tracks already-processed event keys).
from app.models.bakery import Order
from app.models.conversation import Customer, WebhookEvent
# Helpers to send Meta-approved WhatsApp templates.
from app.services.template_service import TemplateService, build_order_template_variables

logger = logging.getLogger("bakebridge.razorpay")

# Official base URL of Razorpay's v1 REST API.
RAZORPAY_API_BASE = "https://api.razorpay.com/v1"


# -----------------------------------------------------------------------------
# FUNCTION: to_paise
# -----------------------------------------------------------------------------
# WHAT: Converts a rupee amount (e.g., `499.50`) into integer paise (`49950`).
# WHY: Razorpay refuses rupee decimals — it only accepts whole-number paise.
#      Using `Decimal` avoids classic float bugs like `19.99 * 100 = 1998.9999999`.
# INPUTS: amount (Decimal | float | int) — order total in INR.
# OUTPUTS: int — strictly positive amount in paise.
# HOW:
#   1. Convert to `Decimal` via `str()` and round to 2 decimal places (`ROUND_HALF_UP`).
#   2. Multiply by 100 and convert to an exact integer.
#   3. Reject zero or negative amounts with `ValueError`.
def to_paise(amount: Decimal | float | int) -> int:
    """Convert INR amount to integer paise using exact Decimal rounding."""
    dec = Decimal(str(amount)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    paise = int((dec * 100).to_integral_value(rounding=ROUND_HALF_UP))
    if paise <= 0:
        raise ValueError("Payment amount must be greater than zero.")
    return paise


# -----------------------------------------------------------------------------
# FUNCTION: verify_webhook_signature
# -----------------------------------------------------------------------------
# WHAT: Checks that a Razorpay webhook's `X-Razorpay-Signature` header matches
#       the HMAC-SHA256 hash of the raw request body using our webhook secret.
# WHY: Prevents attackers from sending fake "payment successful" JSON to get free cakes!
# INPUTS:
#   - raw_body (bytes): Exact unparsed HTTP body bytes received from Razorpay.
#   - signature (str | None): Value of `X-Razorpay-Signature` header.
#   - secret (str | None): Our secret `RAZORPAY_WEBHOOK_SECRET`.
# OUTPUTS:
#   - bool: `True` if genuine, `False` otherwise ("fails closed" if missing!).
# HOW:
#   1. Immediately return `False` if secret or signature is missing.
#   2. Compute expected hex HMAC-SHA256 digest of `raw_body`.
#   3. Compare safely using constant-time `hmac.compare_digest`.
def verify_webhook_signature(raw_body: bytes, signature: str | None, secret: str | None) -> bool:
    """Verify Razorpay webhook X-Razorpay-Signature (HMAC-SHA256 hex digest). Fails closed."""
    if not secret or not signature:
        return False
    expected = hmac.new(secret.encode("utf-8"), raw_body, hashlib.sha256).hexdigest()
    # Constant-time comparison defends against timing side-channel attacks.
    return hmac.compare_digest(expected, signature.strip())


# -----------------------------------------------------------------------------
# FUNCTION: verify_payment_link_callback_signature
# -----------------------------------------------------------------------------
# WHAT: Verifies the signature on Razorpay's browser redirect callback URL.
# WHY: Without this, anyone could edit `?razorpay_payment_link_status=paid` in
#      the URL bar and trick our app into confirming an unpaid order!
# INPUTS:
#   - payment_link_id, payment_link_reference_id, payment_link_status, payment_id:
#     Values from Razorpay's redirect query parameters.
#   - signature: `razorpay_signature` query parameter.
#   - key_secret: Our Razorpay API key secret (note: callback uses `key_secret`,
#     whereas webhook uses `webhook_secret`!).
# OUTPUTS: bool (`True` if authentic, `False` otherwise).
# HOW: Joins the four fields with `|` exactly as Razorpay documents, computes
#      HMAC-SHA256 using `key_secret`, and compares using `compare_digest`.
def verify_payment_link_callback_signature(
    *,
    payment_link_id: str,
    payment_link_reference_id: str,
    payment_link_status: str,
    payment_id: str,
    signature: str | None,
    key_secret: str | None,
) -> bool:
    """Verify Razorpay Payment Link redirect callback signature.

    Per Razorpay docs: HMAC-SHA256(key_secret,
    f"{payment_link_id}|{payment_link_reference_id}|{payment_link_status}|{payment_id}")
    """
    if not key_secret or not signature:
        return False
    if not (payment_link_id and payment_link_reference_id and payment_link_status and payment_id):
        return False
    payload = f"{payment_link_id}|{payment_link_reference_id}|{payment_link_status}|{payment_id}"
    expected = hmac.new(key_secret.encode("utf-8"), payload.encode("utf-8"), hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, signature.strip())


# -----------------------------------------------------------------------------
# CLASS: RazorpayService
# -----------------------------------------------------------------------------
# WHAT: Handles creating Razorpay Payment Links and safely finalizing paid orders.
# WHY: Keeps all payment gateway logic, locking, idempotency, and notification
#      ordering inside one reliable service class.
class RazorpayService:
    """Creates Razorpay Payment Links and idempotently finalizes paid orders."""

    def __init__(self, db: Session):
        self.db = db
        self.settings = get_settings()

    # `@property` lets callers check `service.is_configured` like a simple variable.
    @property
    def is_configured(self) -> bool:
        return bool(self.settings.razorpay_key_id.strip() and self.settings.razorpay_key_secret.strip())

    # Builds the public URL where Razorpay redirects customers after payment.
    def _callback_url(self) -> str:
        base = (self.settings.razorpay_callback_base_url or "https://api.bakebridge.shop").rstrip("/")
        return f"{base}/api/v1/payments/razorpay/callback"

    # Formats phone numbers as `+<digits>` (e.g., `+919876543210`) for Razorpay's customer object.
    def _format_contact(self, phone: str | None) -> str:
        raw = "".join(ch for ch in (phone or "") if ch.isdigit())
        if not raw:
            return ""
        return f"+{raw}"

    # -------------------------------------------------------------------------
    # METHOD: create_payment_link
    # -------------------------------------------------------------------------
    # WHAT: Generates a hosted Razorpay payment webpage link (UPI/Card/Netbanking)
    #       for an order and saves its ID & URL onto the `Order` row.
    # WHY: Customers simply tap the link inside WhatsApp to pay securely.
    # INPUTS:
    #   - order (Order): The BakeBridge order to collect payment for.
    #   - customer (Customer | None): Optional customer record to prefill name/phone/email.
    # OUTPUTS:
    #   - dict `{"id": link_id, "short_url": short_url}` on success, or `None` on failure/skip.
    # HOW:
    #   1. Skip gracefully if Razorpay keys aren't configured.
    #   2. Reuse existing link if one was already generated (prevents duplicate links!).
    #   3. Convert `order.final_total` to integer paise using `to_paise()`.
    #   4. POST JSON payload to `https://api.razorpay.com/v1/payment_links` using
    #      HTTP Basic Auth (`key_id`, `key_secret`).
    #   5. Save `id` and `short_url` to the `Order` row in the database and return them.
    async def create_payment_link(
        self,
        order: Order,
        customer: Customer | None = None,
    ) -> dict | None:
        """Create a Razorpay Payment Link for an Order and persist its ID & URL."""
        if not self.is_configured:
            logger.warning("Razorpay credentials are not configured; skipping payment link for %s.", order.order_number)
            return None

        # Return existing link if one was already generated for this order
        if order.razorpay_payment_link_id and order.razorpay_payment_link_url:
            return {
                "id": order.razorpay_payment_link_id,
                "short_url": order.razorpay_payment_link_url,
            }

        # Razorpay requires exact integer paise (₹1 = 100 paise).
        amount_paise = to_paise(order.final_total)
        customer_name = (customer.name if customer and customer.name else None) or "BakeBridge Customer"
        contact = self._format_contact(customer.whatsapp_number if customer else "")

        # Build Razorpay API request body; `**({...} if cond else {})` adds optional keys cleanly.
        payload: dict = {
            "amount": amount_paise,
            "currency": "INR",
            "accept_partial": False,
            "reference_id": order.order_number,
            "description": f"BakeBridge Order {order.order_number}",
            "customer": {
                "name": customer_name[:120],
                **({"contact": contact} if contact else {}),
                **({"email": customer.email} if customer and customer.email else {}),
            },
            # Turn off Razorpay's own SMS/email because BakeBridge notifies via WhatsApp!
            "notify": {"sms": False, "email": False},
            "reminder_enable": False,
            "notes": {
                "order_number": order.order_number,
                **({"whatsapp_number": customer.whatsapp_number} if customer else {}),
            },
            "callback_url": self._callback_url(),
            "callback_method": "get",
        }

        try:
            # Make an async POST request with a 15s timeout and Basic Auth credentials.
            async with httpx.AsyncClient(timeout=15.0) as client:
                resp = await client.post(
                    f"{RAZORPAY_API_BASE}/payment_links",
                    json=payload,
                    auth=(self.settings.razorpay_key_id.strip(), self.settings.razorpay_key_secret.strip()),
                )
            # Log and return None if Razorpay responded with an error HTTP status (4xx/5xx).
            if resp.status_code >= 400:
                logger.error(
                    "Razorpay create payment link failed (%s) for %s: %s",
                    resp.status_code,
                    order.order_number,
                    resp.text[:500],
                )
                return None

            data = resp.json()
            link_id = data.get("id")
            short_url = data.get("short_url")
            if not link_id or not short_url:
                logger.error("Razorpay response missing id/short_url for %s: %s", order.order_number, data)
                return None

            # Persist the link ID & short URL so future webhook/callback lookups match this order.
            order.razorpay_payment_link_id = link_id
            order.razorpay_payment_link_url = short_url
            self.db.commit()
            self.db.refresh(order)
            return {"id": link_id, "short_url": short_url}
        except Exception:
            logger.exception("Unexpected error creating Razorpay payment link for %s", order.order_number)
            return None

    # -------------------------------------------------------------------------
    # METHOD: finalize_paid_order
    # -------------------------------------------------------------------------
    # WHAT: Safely marks an order `PAID`, auto-confirms it if still `PENDING`,
    #       records the event key for duplicate protection, and sends WhatsApp
    #       confirmation templates in strict order (`payment_received` THEN
    #       `order_confirmation`).
    # WHY: Both the webhook AND browser callback call this method — sometimes at
    #      almost the exact same millisecond! Double-checks + DB row lock +
    #      `WebhookEvent` unique constraint make it 100% idempotent (runs once only).
    # INPUTS:
    #   - order_id (int): Database ID of the Order.
    #   - payment_id (str | None): Razorpay `pay_...` ID.
    #   - payment_link_id (str | None): Razorpay `plink_...` ID.
    #   - event_key (str | None): Unique deduplication key (e.g., `"rzp:evt_123"`).
    # OUTPUTS:
    #   - tuple[bool, list[str]]: `(was_processed, list_of_templates_sent)`.
    # HOW:
    #   1. If `event_key` already exists in `WebhookEvent`, exit early (`False, []`).
    #   2. Lock the Order row using `.with_for_update()` to serialize concurrent calls.
    #   3. If already `PAID`, record the event key (so retries skip faster) and return `False, []`.
    #   4. Update payment status, IDs, auto-confirm if `PENDING` (warn if `CANCELLED`),
    #      add `WebhookEvent`, and commit. If a race triggers `IntegrityError`, rollback cleanly.
    #   5. After DB commit succeeds, send `payment_received` template FIRST, wait 2 seconds,
    #      then send `order_confirmation` (only when auto-confirmed) so WhatsApp displays them in order.
    async def finalize_paid_order(
        self,
        order_id: int,
        *,
        payment_id: str | None = None,
        payment_link_id: str | None = None,
        event_key: str | None = None,
    ) -> tuple[bool, list[str]]:
        """Atomically mark an order PAID, auto-confirm if PENDING, and notify via WhatsApp.

        Sends approved Meta templates strictly in order:
          1. payment_received
          2. order_confirmation (when auto-transitioned from PENDING -> CONFIRMED)

        Returns (was_processed, list_of_templates_sent).
        """
        # Layer 1 of idempotency: skip immediately if we already recorded this exact event key.
        if event_key:
            exists = (
                self.db.query(WebhookEvent)
                .filter(WebhookEvent.event_key == event_key)
                .first()
            )
            if exists:
                return False, []

        # Layer 2 of idempotency: lock this specific Order row until commit/rollback completes.
        order = (
            self.db.query(Order)
            .filter(Order.id == order_id)
            .with_for_update()
            .first()
        )
        if not order:
            return False, []

        # Layer 3 of idempotency: if another request already marked it PAID, don't notify again.
        if order.payment_status == "PAID":
            if event_key:
                try:
                    self.db.add(WebhookEvent(event_key=event_key, event_type="razorpay_payment", processed=True))
                    self.db.commit()
                except IntegrityError:
                    # Another thread inserted this exact event_key at the same moment — safe to ignore.
                    self.db.rollback()
            return False, []

        auto_confirmed = False
        try:
            order.payment_status = "PAID"
            if payment_id:
                order.razorpay_payment_id = payment_id
            if payment_link_id and not order.razorpay_payment_link_id:
                order.razorpay_payment_link_id = payment_link_id

            # Auto-confirm PENDING orders right upon payment; warn staff if customer paid a CANCELLED order.
            if order.order_status == "PENDING":
                order.order_status = "CONFIRMED"
                auto_confirmed = True
            elif order.order_status == "CANCELLED":
                logger.warning(
                    "Payment %s received for CANCELLED order %s; keeping CANCELLED for manual refund.",
                    payment_id,
                    order.order_number,
                )

            # Save the unique event key in the SAME transaction as marking the order PAID.
            if event_key:
                self.db.add(WebhookEvent(event_key=event_key, event_type="razorpay_payment", processed=True))

            self.db.commit()
            self.db.refresh(order)
        except IntegrityError:
            # If two concurrent webhooks raced past step 1, the DB unique constraint saves us here.
            self.db.rollback()
            return False, []

        # Look up the customer's WhatsApp number so we can send confirmations.
        customer = self.db.query(Customer).filter(Customer.id == order.customer_id).first()
        if not customer or not customer.whatsapp_number:
            return True, []

        tpl_service = TemplateService(self.db)
        customer_name = customer.name or "Customer"
        sent_templates: list[str] = []

        # 1. Payment received MUST be sent first
        paid_vars = build_order_template_variables(order, customer_name, "payment_received")
        await tpl_service.send_notification(
            whatsapp_number=customer.whatsapp_number,
            template_name="payment_received",
            variables=paid_vars,
            fallback_text=f"Payment received for order {order.order_number} (₹{paid_vars[2]}). Thank you!",
            force_template=True,
        )
        sent_templates.append("payment_received")

        # 2. Order confirmation MUST be sent second (short gap preserves WhatsApp delivery order)
        if auto_confirmed:
            # Non-blocking 2-second pause so Meta delivers message #1 before message #2.
            await asyncio.sleep(2.0)
            confirm_vars = build_order_template_variables(order, customer_name, "order_confirmation")
            await tpl_service.send_notification(
                whatsapp_number=customer.whatsapp_number,
                template_name="order_confirmation",
                variables=confirm_vars,
                fallback_text=(
                    f"Order {order.order_number} is confirmed! "
                    f"Total: ₹{confirm_vars[2]} · Schedule: {confirm_vars[3]}."
                ),
                force_template=True,
            )
            sent_templates.append("order_confirmation")

        return True, sent_templates
