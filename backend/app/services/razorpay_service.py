import asyncio
import hashlib
import hmac
import logging
from decimal import Decimal, ROUND_HALF_UP

import httpx
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.core.config import get_settings
from app.models.bakery import Order
from app.models.conversation import Customer, WebhookEvent
from app.services.template_service import TemplateService, build_order_template_variables

logger = logging.getLogger("bakebridge.razorpay")

RAZORPAY_API_BASE = "https://api.razorpay.com/v1"


def to_paise(amount: Decimal | float | int) -> int:
    """Convert INR amount to integer paise using exact Decimal rounding."""
    dec = Decimal(str(amount)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    paise = int((dec * 100).to_integral_value(rounding=ROUND_HALF_UP))
    if paise <= 0:
        raise ValueError("Payment amount must be greater than zero.")
    return paise


def verify_webhook_signature(raw_body: bytes, signature: str | None, secret: str | None) -> bool:
    """Verify Razorpay webhook X-Razorpay-Signature (HMAC-SHA256 hex digest). Fails closed."""
    if not secret or not signature:
        return False
    expected = hmac.new(secret.encode("utf-8"), raw_body, hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, signature.strip())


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


class RazorpayService:
    """Creates Razorpay Payment Links and idempotently finalizes paid orders."""

    def __init__(self, db: Session):
        self.db = db
        self.settings = get_settings()

    @property
    def is_configured(self) -> bool:
        return bool(self.settings.razorpay_key_id.strip() and self.settings.razorpay_key_secret.strip())

    def _callback_url(self) -> str:
        base = (self.settings.razorpay_callback_base_url or "https://api.bakebridge.shop").rstrip("/")
        return f"{base}/api/v1/payments/razorpay/callback"

    def _format_contact(self, phone: str | None) -> str:
        raw = "".join(ch for ch in (phone or "") if ch.isdigit())
        if not raw:
            return ""
        return f"+{raw}"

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

        amount_paise = to_paise(order.final_total)
        customer_name = (customer.name if customer and customer.name else None) or "BakeBridge Customer"
        contact = self._format_contact(customer.whatsapp_number if customer else "")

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
            async with httpx.AsyncClient(timeout=15.0) as client:
                resp = await client.post(
                    f"{RAZORPAY_API_BASE}/payment_links",
                    json=payload,
                    auth=(self.settings.razorpay_key_id.strip(), self.settings.razorpay_key_secret.strip()),
                )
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

            order.razorpay_payment_link_id = link_id
            order.razorpay_payment_link_url = short_url
            self.db.commit()
            self.db.refresh(order)
            return {"id": link_id, "short_url": short_url}
        except Exception:
            logger.exception("Unexpected error creating Razorpay payment link for %s", order.order_number)
            return None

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
        if event_key:
            exists = (
                self.db.query(WebhookEvent)
                .filter(WebhookEvent.event_key == event_key)
                .first()
            )
            if exists:
                return False, []

        order = (
            self.db.query(Order)
            .filter(Order.id == order_id)
            .with_for_update()
            .first()
        )
        if not order:
            return False, []

        if order.payment_status == "PAID":
            if event_key:
                try:
                    self.db.add(WebhookEvent(event_key=event_key, event_type="razorpay_payment", processed=True))
                    self.db.commit()
                except IntegrityError:
                    self.db.rollback()
            return False, []

        auto_confirmed = False
        try:
            order.payment_status = "PAID"
            if payment_id:
                order.razorpay_payment_id = payment_id
            if payment_link_id and not order.razorpay_payment_link_id:
                order.razorpay_payment_link_id = payment_link_id

            if order.order_status == "PENDING":
                order.order_status = "CONFIRMED"
                auto_confirmed = True
            elif order.order_status == "CANCELLED":
                logger.warning(
                    "Payment %s received for CANCELLED order %s; keeping CANCELLED for manual refund.",
                    payment_id,
                    order.order_number,
                )

            if event_key:
                self.db.add(WebhookEvent(event_key=event_key, event_type="razorpay_payment", processed=True))

            self.db.commit()
            self.db.refresh(order)
        except IntegrityError:
            self.db.rollback()
            return False, []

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
