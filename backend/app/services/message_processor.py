# ==============================================================================
# FILE OVERVIEW:
# This file is BakeBridge's "webhook security guard & message receptionist".
# Whenever someone sends a message to the BakeBridge WhatsApp number (or when
# Meta tells us a message was "sent / delivered / read"), Meta sends a JSON
# webhook packet to our backend. This file checks that packet carefully BEFORE
# handing any customer message to `ConversationFlow` (the ordering chatbot).
#
# How it fits into BakeBridge:
# 1. Meta's servers send a webhook POST to our webhook route.
# 2. The webhook route passes that JSON payload to `MessageProcessor.process_webhook_payload()`.
# 3. This file performs 4 CRITICAL safety checks (especially deduplication!):
#    a) Delivery status updates: updates `MessageLog.status` (e.g., sent -> delivered -> read).
#    b) Deduplication: Meta sometimes sends the SAME message twice on retries; we record
#       each `wa_msg_id` in the `WebhookEvent` table (with a unique DB constraint) so a
#       message is NEVER processed twice (prevents double orders!).
#    c) Stale message guard: ignores messages older than 5 minutes so Meta's 24-hour retry
#       queue cannot replay old messages into a customer's live conversation later.
#    d) Out-of-order guard: ignores an older message that arrives AFTER a newer message
#       from the same customer (with a 2-second grace window for tiny clock differences).
# 4. Only fresh, unique, in-order messages are passed to `ConversationFlow.handle_message()`.
# ==============================================================================

# Converts message dictionaries to/from JSON strings for database storage.
import json
# Python's logging library for recording warnings, info, and unexpected errors.
import logging
# Date/time helpers for comparing message timestamps against "now" in UTC.
from datetime import datetime, timezone

# Database error raised when two concurrent requests try to insert the same unique key.
from sqlalchemy.exc import IntegrityError
# SQLAlchemy database session type.
from sqlalchemy.orm import Session

# Database tables: Customer profile, MessageLog (chat history), WebhookEvent (dedup ledger).
from app.models.conversation import Customer, MessageLog, WebhookEvent
# The rule-based WhatsApp chatbot state machine that actually replies to customers.
from app.services.conversation_flow import ConversationFlow

# Named logger so logs clearly trace back to message_processor.
logger = logging.getLogger("bakebridge.message_processor")

# Reject inbound messages older than 5 minutes so Meta's 24-hour retry queue
# never replays stale messages into a customer's live conversation state.
# 300 seconds = 5 minutes.
MAX_INBOUND_MESSAGE_AGE_SECONDS = 300
# Allow minor clock skew when comparing consecutive inbound message timestamps.
# If two servers' clocks differ by 1-2 seconds, we don't mistakenly drop a valid message.
OUT_OF_ORDER_GRACE_SECONDS = 2


# ==============================================================================
# FUNCTION: _parse_meta_timestamp
# WHAT: Safely reads and converts Meta's message timestamp into a positive integer (Unix seconds).
# WHY:  Meta sends timestamps as strings like "1700000123", or they could be missing/malformed.
#       We need a clean integer before doing any math like "how old is this message?".
# INPUTS:  `message` (dict): One WhatsApp message object from Meta's webhook payload.
# OUTPUTS: (int | None): Unix timestamp in seconds if valid & positive, otherwise None.
# HOW:  Reads `message.get("timestamp")`, converts to `int` inside try/except, checks > 0.
# ==============================================================================
def _parse_meta_timestamp(message: dict) -> int | None:
    # Grab the raw timestamp value from the message dictionary.
    raw = message.get("timestamp")
    # If missing or empty string, we have no usable timestamp.
    if raw is None or raw == "":
        return None
    # Safely try converting it to a whole number (Unix epoch seconds).
    try:
        ts = int(raw)
        # Only accept positive timestamps; 0 or negative values are invalid.
        return ts if ts > 0 else None
    # If the value was something non-numeric (like "abc"), return None instead of crashing.
    except (TypeError, ValueError):
        return None


# ==============================================================================
# FUNCTION: _is_stale_message
# WHAT: Checks if an incoming WhatsApp message is too old (default: older than 5 minutes).
# WHY:  If our server goes down briefly, Meta retries old webhooks for up to 24 hours.
#       Replaying an old "Confirm Order" or "1" hours later could corrupt the customer's
#       current order or place an unwanted order.
# INPUTS:
#   - `message` (dict): One WhatsApp message dictionary.
#   - `max_age_seconds` (int): Maximum allowed age in seconds (defaults to 300s = 5 min).
# OUTPUTS: (bool): True if the message is stale (should be ignored), False otherwise.
# HOW:  Compares current UTC time minus the message's timestamp against `max_age_seconds`.
# ==============================================================================
def _is_stale_message(message: dict, *, max_age_seconds: int = MAX_INBOUND_MESSAGE_AGE_SECONDS) -> bool:
    # Parse the message's send time into integer seconds.
    ts = _parse_meta_timestamp(message)
    # If there's no valid timestamp, don't drop it as stale (fail open safely).
    if ts is None:
        return False
    # Calculate how many seconds ago the message was sent (current UTC epoch - message epoch).
    age = datetime.now(timezone.utc).timestamp() - ts
    # Return True if it is older than the allowed limit (e.g., > 300 seconds).
    return age > max_age_seconds


# ==============================================================================
# CLASS: MessageProcessor
# WHAT: Processes incoming Meta WhatsApp webhook payloads with deduplication,
#       staleness, and ordering protection.
# WHY:  Webhooks in real life are messy: Meta can deliver duplicates, retries,
#       and out-of-order messages. This class guarantees every customer message
#       is handled at most once, in the right order, and never crashes the webhook.
# INPUTS:  `db` (Session): SQLAlchemy database session.
# OUTPUTS: Async `process_webhook_payload(body)` method.
# HOW:  Stores the DB session and creates a `ConversationFlow` instance to handle
#       verified messages. Uses `WebhookEvent` and `MessageLog` tables as safety ledgers.
# ==============================================================================
class MessageProcessor:
    """Processes incoming Meta WhatsApp webhook payloads with deduplication and ordering guards."""

    # WHAT: Initializes MessageProcessor with a database session and the chatbot flow.
    # WHY:  So all webhook guard methods and the conversation state machine share the same DB session.
    # INPUTS:  `db` (Session): Active database session.
    # OUTPUTS: None.
    # HOW:  Saves `self.db` and constructs `ConversationFlow(db)`.
    def __init__(self, db: Session):
        # Store the database session for querying/inserting WebhookEvent, MessageLog, and Customer.
        self.db = db
        # Create the ordering chatbot handler that will receive verified messages.
        self.flow = ConversationFlow(db)

    # WHAT: Checks if a webhook event (message ID) has already been seen — AND locks it in DB.
    # WHY:  THIS IS DEDUPLICATION (a favorite viva question!).
    #       If Meta sends the same webhook twice (even at the exact same millisecond!),
    #       we must process it ONLY ONCE so customers never get double replies or double orders.
    # INPUTS:
    #   - `event_key` (str): Unique ID of the event (usually WhatsApp's `wa_msg_id`).
    #   - `event_type` (str): Category string (e.g., "message").
    # OUTPUTS: (bool): True if duplicate (skip it!), False if brand new (safe to process).
    # HOW:
    #   1. First check if `event_key` already exists in `WebhookEvent`. If yes -> duplicate.
    #   2. Otherwise insert a new `WebhookEvent` row and commit immediately.
    #   3. If two requests raced at the exact same instant, the database's UNIQUE constraint
    #      raises `IntegrityError` for the second one -> rollback and treat it as a duplicate!
    def _is_duplicate_event(self, event_key: str, event_type: str) -> bool:
        # Step 1: Fast lookup to see if we already recorded this exact WhatsApp message ID.
        existing = self.db.query(WebhookEvent).filter(WebhookEvent.event_key == event_key).first()
        if existing:
            # Already processed before — tell caller to ignore it.
            return True
        # Step 2: Claim this message ID by inserting it into the `webhook_events` table.
        self.db.add(WebhookEvent(event_key=event_key, event_type=event_type))
        try:
            # Commit immediately so any parallel webhook request sees this ID is taken.
            self.db.commit()
            # Brand new event — caller is cleared to process it.
            return False
        except IntegrityError:
            # Step 3: Race condition caught! Another request inserted the same ID first.
            # Undo our failed transaction so the DB session stays healthy.
            self.db.rollback()
            # Log that the concurrent duplicate was safely blocked.
            logger.info("Concurrent duplicate webhook event ignored: %s", event_key)
            # Tell caller to skip this duplicate.
            return True

    # WHAT: Finds the newest Meta timestamp among the last 10 accepted inbound messages for a customer.
    # WHY:  Used by `_is_out_of_order()` to check whether an incoming message is older than
    #       something the customer already sent and we already processed.
    # INPUTS:  `phone` (str): Customer's WhatsApp phone number.
    # OUTPUTS: (int | None): The latest Unix timestamp in seconds, or None if no prior messages exist.
    # HOW:  Queries the 10 most recent `"received"` inbound `MessageLog` rows, parses each JSON
    #       payload, extracts its timestamp, and keeps the maximum value.
    def _latest_inbound_meta_timestamp(self, phone: str) -> int | None:
        # Fetch the raw JSON payloads of the 10 newest accepted inbound messages from this customer.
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
        # Start with no known latest timestamp.
        latest: int | None = None
        # Loop through each row's JSON string (tuple unpacking because query selected 1 column).
        for (payload_json,) in recent_rows:
            try:
                # Turn the saved JSON string back into a Python dictionary.
                data = json.loads(payload_json or "{}")
            except Exception:
                # Skip any corrupt/unparseable row instead of crashing.
                continue
            # Extract Meta's timestamp from that saved message.
            ts = _parse_meta_timestamp(data)
            # Update `latest` if this timestamp is valid and newer than what we had.
            if ts is not None and (latest is None or ts > latest):
                latest = ts
        # Return the newest timestamp seen so far (or None if none existed).
        return latest

    # WHAT: Checks if an incoming message arrived out of order (older than the customer's latest processed message).
    # WHY:  Prevents delayed older messages from stepping backwards in the ordering state machine
    #       (for example, an old "menu" arriving after the user already tapped "Place an Order").
    # INPUTS:  `phone` (str): Customer phone number. `message` (dict): Incoming message dictionary.
    # OUTPUTS: (bool): True if out of order (should ignore), False if okay to process.
    # HOW:  Compares `msg_ts` to `latest_ts - OUT_OF_ORDER_GRACE_SECONDS` (allows 2s clock jitter).
    def _is_out_of_order(self, phone: str, message: dict) -> bool:
        # Parse the timestamp of the incoming message.
        msg_ts = _parse_meta_timestamp(message)
        # If no valid timestamp exists, don't block it.
        if msg_ts is None:
            return False
        # Look up the latest timestamp we've already processed for this customer.
        latest_ts = self._latest_inbound_meta_timestamp(phone)
        # If this is the customer's first recorded message, it cannot be out of order.
        if latest_ts is None:
            return False
        # Ignore if strictly older than (latest_ts - 2 seconds grace window).
        return msg_ts < (latest_ts - OUT_OF_ORDER_GRACE_SECONDS)

    # WHAT: Saves an incoming WhatsApp message into the `MessageLog` table.
    # WHY:  Acts as both an audit trail (even for ignored stale/out-of-order messages) AND
    #       a second line of deduplication (since `whatsapp_message_id` is unique in `MessageLog`).
    # INPUTS:
    #   - `sender_phone` (str): Customer's WhatsApp number.
    #   - `wa_msg_id` (str): Meta's unique message ID.
    #   - `message` (dict): Raw message JSON dictionary.
    #   - `status` (str): Outcome tag ("received", "stale_ignored", or "out_of_order_ignored").
    # OUTPUTS: (bool): True if inserted cleanly, False if a duplicate `wa_msg_id` collided.
    # HOW:  Adds a `MessageLog` row, commits, and catches `IntegrityError` to rollback safely.
    def _record_inbound_log(self, sender_phone: str, wa_msg_id: str, message: dict, status: str) -> bool:
        # Stage a new inbound MessageLog record with the full raw JSON payload.
        self.db.add(
            MessageLog(
                whatsapp_message_id=wa_msg_id,
                whatsapp_number=sender_phone,
                direction="inbound",
                # Save message type like "text", "interactive", "image", "location" (fallback "unknown").
                message_type=message.get("type", "unknown"),
                # Serialize the dict into a JSON string for DB storage.
                payload_json=json.dumps(message),
                status=status,
            )
        )
        try:
            # Save the row permanently.
            self.db.commit()
            return True
        except IntegrityError:
            # Second deduplication safety net: if this message ID already exists in MessageLog, undo and ignore.
            self.db.rollback()
            logger.info("Duplicate inbound MessageLog ignored: %s", wa_msg_id)
            return False

    # WHAT: Creates the customer profile if new, or updates their name and "last messaged at" time.
    # WHY:  1. Keeps the bakery's customer list up to date automatically.
    #       2. `last_incoming_message_at` tracks Meta's 24-hour free-form reply window
    #          (used by `TemplateService.is_service_window_open()`).
    # INPUTS:  `phone` (str): Customer's WhatsApp number. `name` (str): WhatsApp profile name.
    # OUTPUTS: None.
    # HOW:  Looks up Customer by phone; creates if missing, otherwise fills blank name and refreshes timestamp.
    def _touch_customer(self, phone: str, name: str) -> None:
        # Check if we already have a Customer record for this phone number.
        customer = self.db.query(Customer).filter(Customer.whatsapp_number == phone).first()
        # Capture the exact current UTC timestamp.
        now = datetime.now(timezone.utc)
        if not customer:
            # First time this customer messaged us — create a new Customer row.
            customer = Customer(whatsapp_number=phone, name=name or None, last_incoming_message_at=now)
            self.db.add(customer)
        else:
            # Returning customer: fill in their WhatsApp name only if we didn't already have one.
            if name and not customer.name:
                customer.name = name
            # Always update the last-message timestamp to reset Meta's 24-hour service window clock.
            customer.last_incoming_message_at = now
        try:
            # Save the new/updated customer record.
            self.db.commit()
        except IntegrityError:
            # If two simultaneous messages tried creating the same customer at once, rollback safely.
            self.db.rollback()

    # WHAT: Main entry point that unpacks a full Meta WhatsApp webhook JSON payload and processes everything inside.
    # WHY:  Meta wraps events inside nested arrays (`entry` -> `changes` -> `value` -> `statuses` / `messages`).
    #       One webhook packet can contain status updates AND/OR multiple customer messages.
    # INPUTS:  `body` (dict): The raw JSON payload received from Meta's webhook POST request.
    # OUTPUTS: None (updates database and triggers bot replies via `ConversationFlow`).
    # HOW:
    #   1. Loop through every `entry` and `change` in the payload.
    #   2. Process `statuses` (update MessageLog to delivered/read/failed).
    #   3. Extract sender's profile name from `contacts`.
    #   4. Sort `messages` oldest-to-newest by timestamp so batch messages run in natural order.
    #   5. For each message: validate IDs -> dedup (`WebhookEvent`) -> stale check -> out-of-order check
    #      -> update customer -> log (`MessageLog`) -> call `self.flow.handle_message()`.
    #   6. Wrap `handle_message` in try/except so one bad message rolls back cleanly and never crashes the batch.
    async def process_webhook_payload(self, body: dict) -> None:
        # Meta's webhook format wraps data in an outer list called "entry".
        for entry in body.get("entry", []):
            # Each entry contains a list of "changes".
            for change in entry.get("changes", []):
                # Inside each change, the real WhatsApp data lives under "value".
                value = change.get("value", {})

                # --- PART 1: Delivery status receipts (sent / delivered / read / failed) ---
                for status_obj in value.get("statuses", []):
                    # The WhatsApp message ID whose status just changed.
                    wa_id = status_obj.get("id")
                    # The new delivery status string from Meta.
                    new_status = status_obj.get("status")
                    # Only update if both fields are present.
                    if wa_id and new_status:
                        # Find that exact message in our MessageLog table.
                        msg_log = self.db.query(MessageLog).filter(MessageLog.whatsapp_message_id == wa_id).first()
                        if msg_log:
                            # Update its status (e.g., from "sent" to "delivered" or "read").
                            msg_log.status = new_status
                            try:
                                # Save the updated status.
                                self.db.commit()
                            except IntegrityError:
                                # Roll back safely on any rare DB conflict.
                                self.db.rollback()

                # --- PART 2: Incoming customer messages ---
                # Read the sender's WhatsApp profile name from the `contacts` array if available.
                contacts = value.get("contacts", [])
                sender_name = contacts[0].get("profile", {}).get("name", "") if contacts else ""
                # Copy the list of messages so sorting doesn't mutate the caller's dictionary.
                messages = list(value.get("messages", []))
                # Process messages within the same webhook batch in chronological order
                # (oldest timestamp first, so "Hi" followed by "menu" happens in the right sequence).
                messages.sort(key=lambda m: _parse_meta_timestamp(m) or 0)

                # Inspect and handle each incoming message one by one.
                for message in messages:
                    # Meta's unique message ID (used for deduplication).
                    wa_msg_id = message.get("id")
                    # Sender's phone number.
                    sender_phone = message.get("from", "")
                    # Skip malformed entries that are missing either sender phone or message ID.
                    if not sender_phone or not wa_msg_id:
                        continue
                    # GUARD 1 (Deduplication): skip if we've already seen this exact message ID.
                    if self._is_duplicate_event(wa_msg_id, "message"):
                        continue

                    # GUARD 2 (Staleness): skip if Meta is replaying a message older than 5 minutes.
                    if _is_stale_message(message):
                        logger.warning(
                            "Ignoring stale WhatsApp message %s from %s (timestamp=%s)",
                            wa_msg_id,
                            sender_phone,
                            message.get("timestamp"),
                        )
                        # Still log it as "stale_ignored" so we have a record of why we skipped it.
                        self._record_inbound_log(sender_phone, wa_msg_id, message, status="stale_ignored")
                        continue

                    # GUARD 3 (Ordering): skip if this message is older than a message we already processed.
                    if self._is_out_of_order(sender_phone, message):
                        logger.warning(
                            "Ignoring out-of-order WhatsApp message %s from %s (timestamp=%s)",
                            wa_msg_id,
                            sender_phone,
                            message.get("timestamp"),
                        )
                        # Log it as "out_of_order_ignored" for debugging/audit visibility.
                        self._record_inbound_log(sender_phone, wa_msg_id, message, status="out_of_order_ignored")
                        continue

                    # Create/update customer record and refresh their 24-hour WhatsApp service window.
                    self._touch_customer(sender_phone, sender_name)
                    # Save message as "received"; if MessageLog detects a duplicate ID, skip it too.
                    if not self._record_inbound_log(sender_phone, wa_msg_id, message, status="received"):
                        continue

                    # Message passed ALL guards — hand it to the chatbot state machine!
                    try:
                        await self.flow.handle_message(sender_phone, sender_name, message)
                    except Exception:
                        # If chatbot code crashes on this message, rollback the DB session so it stays usable
                        # for the next message, and log the full error traceback.
                        self.db.rollback()
                        logger.exception(
                            "Failed handling WhatsApp message %s from %s",
                            wa_msg_id,
                            sender_phone,
                        )
