from datetime import datetime, timedelta, timezone
from sqlalchemy.orm import Session

from app.models.conversation import Customer
from app.services.whatsapp_client import WhatsAppClient

TEMPLATE_REGISTRY: dict[str, dict] = {
    "order_received": {"approved": True, "language": "en"},
    "order_confirmation": {"approved": True, "language": "en"},
    "payment_pending": {"approved": True, "language": "en"},
    "payment_received": {"approved": True, "language": "en"},
    "order_preparing": {"approved": True, "language": "en"},
    "order_ready": {"approved": True, "language": "en"},
    "pickup_reminder": {"approved": True, "language": "en"},
    "order_dispatched": {"approved": True, "language": "en"},
    "order_modified": {"approved": True, "language": "en"},
    "order_rescheduled": {"approved": True, "language": "en"},
    "order_cancelled": {"approved": True, "language": "en"},
    "refund_processed": {"approved": True, "language": "en"},
}


class TemplateService:
    """Manages WhatsApp message templates and 24-hour customer service window rules."""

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
    ) -> str | None:
        if self.is_service_window_open(whatsapp_number):
            return await self.client.send_text(whatsapp_number, fallback_text)

        meta = TEMPLATE_REGISTRY.get(template_name)
        if not meta or not meta.get("approved"):
            raise ValueError(f"Template '{template_name}' is not approved or not registered.")

        components = (
            [{"type": "body", "parameters": [{"type": "text", "text": str(v)} for v in variables]}]
            if variables
            else None
        )
        return await self.client.send_template(
            to=whatsapp_number,
            template_name=template_name,
            language_code=meta.get("language", "en"),
            components=components,
        )
