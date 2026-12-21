import json
import logging
from datetime import datetime, timezone

from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.models.conversation import Customer, MessageLog, WebhookEvent
from app.services.conversation_flow import ConversationFlow

logger = logging.getLogger("bakebridge.message_processor")

# Reject inbound messages older than 5 minutes so Meta's 24-hour retry queue
# never replays stale messages into a customer's live conversation state.
MAX_INBOUND_MESSAGE_AGE_SECONDS = 300
# Allow minor clock skew when comparing consecutive inbound message timestamps.
OUT_OF_ORDER_GRACE_SECONDS = 2


def _parse_meta_timestamp(message: dict) -> int | None:
    raw = message.get("timestamp")
    if raw is None or raw == "":
        return None
    try:
        ts = int(raw)
        return ts if ts > 0 else None
    except (TypeError, ValueError):
        return None


def _is_stale_message(message: dict, *, max_age_seconds: int = MAX_INBOUND_MESSAGE_AGE_SECONDS) -> bool:
    ts = _parse_meta_timestamp(message)
    if ts is None:
        return False
    age = datetime.now(timezone.utc).timestamp() - ts
    return age > max_age_seconds


class MessageProcessor:
    """Processes incoming Meta WhatsApp webhook payloads with deduplication and ordering guards."""

    def __init__(self, db: Session):
        self.db = db
        self.flow = ConversationFlow(db)

    def _is_duplicate_event(self, event_key: str, event_type: str) -> bool:
        existing = self.db.query(WebhookEvent).filter(WebhookEvent.event_key == event_key).first()
        if existing:
            return True
        self.db.add(WebhookEvent(event_key=event_key, event_type=event_type))
        try:
            self.db.commit()
            return False
        except IntegrityError:
            self.db.rollback()
            logger.info("Concurrent duplicate webhook event ignored: %s", event_key)
            return True

    def _latest_inbound_meta_timestamp(self, phone: str) -> int | None:
        recent_rows = (
            self.db.query(MessageLog.payload_json)
            .filter(
                MessageLog.whatsapp_number == phone,
                MessageLog.direction == "inbound",
                MessageLog.status == "received",
            )
            .order_by(MessageLog.id.desc())
            .limit(10)
            .all()
        )
        latest: int | None = None
        for (payload_json,) in recent_rows:
            try:
                data = json.loads(payload_json or "{}")
            except Exception:
                continue
            ts = _parse_meta_timestamp(data)
            if ts is not None and (latest is None or ts > latest):
                latest = ts
        return latest

    def _is_out_of_order(self, phone: str, message: dict) -> bool:
        msg_ts = _parse_meta_timestamp(message)
        if msg_ts is None:
            return False
        latest_ts = self._latest_inbound_meta_timestamp(phone)
        if latest_ts is None:
            return False
        return msg_ts < (latest_ts - OUT_OF_ORDER_GRACE_SECONDS)

    def _record_inbound_log(self, sender_phone: str, wa_msg_id: str, message: dict, status: str) -> bool:
        self.db.add(
            MessageLog(
                whatsapp_message_id=wa_msg_id,
                whatsapp_number=sender_phone,
                direction="inbound",
                message_type=message.get("type", "unknown"),
                payload_json=json.dumps(message),
                status=status,
            )
        )
        try:
            self.db.commit()
            return True
        except IntegrityError:
            self.db.rollback()
            logger.info("Duplicate inbound MessageLog ignored: %s", wa_msg_id)
            return False

    def _touch_customer(self, phone: str, name: str) -> None:
        customer = self.db.query(Customer).filter(Customer.whatsapp_number == phone).first()
        now = datetime.now(timezone.utc)
        if not customer:
            customer = Customer(whatsapp_number=phone, name=name or None, last_incoming_message_at=now)
            self.db.add(customer)
        else:
            if name and not customer.name:
                customer.name = name
            customer.last_incoming_message_at = now
        try:
            self.db.commit()
        except IntegrityError:
            self.db.rollback()

    async def process_webhook_payload(self, body: dict) -> None:
        for entry in body.get("entry", []):
            for change in entry.get("changes", []):
                value = change.get("value", {})

                for status_obj in value.get("statuses", []):
                    wa_id = status_obj.get("id")
                    new_status = status_obj.get("status")
                    if wa_id and new_status:
                        msg_log = self.db.query(MessageLog).filter(MessageLog.whatsapp_message_id == wa_id).first()
                        if msg_log:
                            msg_log.status = new_status
                            try:
                                self.db.commit()
                            except IntegrityError:
                                self.db.rollback()

                contacts = value.get("contacts", [])
                sender_name = contacts[0].get("profile", {}).get("name", "") if contacts else ""
                messages = list(value.get("messages", []))
                # Process messages within the same webhook batch in chronological order
                messages.sort(key=lambda m: _parse_meta_timestamp(m) or 0)

                for message in messages:
                    wa_msg_id = message.get("id")
                    sender_phone = message.get("from", "")
                    if not sender_phone or not wa_msg_id:
                        continue
                    if self._is_duplicate_event(wa_msg_id, "message"):
                        continue

                    if _is_stale_message(message):
                        logger.warning(
                            "Ignoring stale WhatsApp message %s from %s (timestamp=%s)",
                            wa_msg_id,
                            sender_phone,
                            message.get("timestamp"),
                        )
                        self._record_inbound_log(sender_phone, wa_msg_id, message, status="stale_ignored")
                        continue

                    if self._is_out_of_order(sender_phone, message):
                        logger.warning(
                            "Ignoring out-of-order WhatsApp message %s from %s (timestamp=%s)",
                            wa_msg_id,
                            sender_phone,
                            message.get("timestamp"),
                        )
                        self._record_inbound_log(sender_phone, wa_msg_id, message, status="out_of_order_ignored")
                        continue

                    self._touch_customer(sender_phone, sender_name)
                    if not self._record_inbound_log(sender_phone, wa_msg_id, message, status="received"):
                        continue

                    try:
                        await self.flow.handle_message(sender_phone, sender_name, message)
                    except Exception:
                        self.db.rollback()
                        logger.exception(
                            "Failed handling WhatsApp message %s from %s",
                            wa_msg_id,
                            sender_phone,
                        )
