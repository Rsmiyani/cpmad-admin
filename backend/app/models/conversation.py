# ==============================================================================
# FILE OVERVIEW: backend/app/models/conversation.py
# ==============================================================================
# Plain English: Defines the 4 database tables that make the WhatsApp chatbot
# remember who customers are, where they are in the ordering conversation,
# every message sent/received, and which webhooks were already processed.
#
# How it fits into BakeBridge:
#   - Customer: Contact profile saved from WhatsApp (phone number, name, address).
#   - Conversation: The chatbot's "memory bookmark" (current step + temp cart JSON).
#   - MessageLog: History of every incoming/outgoing WhatsApp message.
#   - WebhookEvent: Duplicate-blocker so Meta/Razorpay retries don't run twice!
#
# Analogy: Think of Conversation like a bookmark in a cookbook showing which
# step the customer is on (e.g., "CHOOSING_WEIGHT") plus a sticky note
# (context_json) holding their temporary shopping cart.
# ==============================================================================

# datetime and timezone let us store timezone-aware UTC timestamps.
from datetime import datetime, timezone
# SQLAlchemy column types for building table blueprints.
from sqlalchemy import Boolean, Column, DateTime, Integer, String, Text

# Base parent class so SQLAlchemy registers these tables.
from app.db.session import Base


# ------------------------------------------------------------------------------
# HELPER FUNCTION: _utcnow
# WHAT: Returns the current time in UTC.
# WHY:  Avoids local server timezone bugs; passed as default=_utcnow (callable)
#       so each new row gets the exact time it was created.
# INPUTS:  None.
# OUTPUTS: timezone-aware UTC datetime.
# HOW:     Calls datetime.now(timezone.utc).
# ------------------------------------------------------------------------------
def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


# ------------------------------------------------------------------------------
# CLASS (TABLE): Customer  ->  "customers"
# WHAT: Stores each WhatsApp customer's contact profile and last message time.
# WHY:  So returning customers don't have to re-type their name/address, and so
#       we know whether we are inside Meta's 24-hour free-form reply window.
# INPUTS:  whatsapp_number (unique ID), optional name/phone/address/email.
# OUTPUTS: One customer profile row in the "customers" table.
# HOW:     Indexed & unique on whatsapp_number for instant lookups on every message.
# ------------------------------------------------------------------------------
class Customer(Base):
    __tablename__ = "customers"

    id = Column(Integer, primary_key=True, index=True)
    # Customer's WhatsApp phone number (unique — one profile per phone number).
    whatsapp_number = Column(String(20), unique=True, nullable=False, index=True)
    name = Column(String(120), nullable=True)
    alternate_phone = Column(String(20), nullable=True)
    address = Column(Text, nullable=True)
    email = Column(String(150), nullable=True)
    # Optional ID linking this customer to the separate main storefront backend.
    main_backend_customer_id = Column(String(64), nullable=True)
    # Tracks WhatsApp's 24-hour customer service messaging rule.
    last_incoming_message_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)
    updated_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow, onupdate=_utcnow)


# ------------------------------------------------------------------------------
# CLASS (TABLE): Conversation  ->  "conversations"
# WHAT: Tracks each customer's active chatbot step (state machine) and temp data.
# WHY:  HTTP/webhooks are stateless — without this table, the bot would forget
#       what the customer said 5 seconds ago!
# INPUTS:  whatsapp_number, state (e.g., "WELCOME"), context_json, human_handoff.
# OUTPUTS: One active conversation-state row per WhatsApp number.
# HOW:     context_json stores a JSON string (like '{"cake": "GK-01", "qty": 1}')
#          for temporary selections before an actual Order row is created.
# ------------------------------------------------------------------------------
class Conversation(Base):
    __tablename__ = "conversations"

    id = Column(Integer, primary_key=True, index=True)
    whatsapp_number = Column(String(20), unique=True, nullable=False, index=True)
    # Current step in the chatbot flow (e.g., "WELCOME", "SELECT_WEIGHT", "CHECKOUT").
    state = Column(String(50), nullable=False, default="WELCOME")
    # JSON text holding temporary choices (cart items, selected date/slot, etc.).
    context_json = Column(Text, nullable=False, default="{}")
    # True = pause the automated bot so a real bakery staff member can reply directly!
    human_handoff = Column(Boolean, nullable=False, default=False)
    updated_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow, onupdate=_utcnow)


# ------------------------------------------------------------------------------
# CLASS (TABLE): MessageLog  ->  "messages"
# WHAT: Stores a log of every incoming and outgoing WhatsApp message.
# WHY:  Useful for viewing chat history in the Admin Dashboard, debugging bot
#       bugs, and avoiding duplicate processing of the same WhatsApp message ID.
# INPUTS:  whatsapp_message_id, whatsapp_number, direction, message_type, payload_json, status.
# OUTPUTS: One message history row in the "messages" table.
# HOW:     direction is "inbound" (customer -> bot) or "outbound" (bot -> customer).
# ------------------------------------------------------------------------------
class MessageLog(Base):
    __tablename__ = "messages"

    id = Column(Integer, primary_key=True, index=True)
    # Meta's unique message ID (e.g., "wamid.HBg..."). unique=True blocks duplicate logs.
    whatsapp_message_id = Column(String(128), unique=True, nullable=True, index=True)
    whatsapp_number = Column(String(20), nullable=False, index=True)
    # "inbound" (from customer) or "outbound" (sent by BakeBridge).
    direction = Column(String(16), nullable=False)
    # e.g., "text", "image", "interactive", "document", "template".
    message_type = Column(String(32), nullable=False)
    # Full raw message content stored safely as JSON text.
    payload_json = Column(Text, nullable=False, default="{}")
    status = Column(String(32), nullable=False, default="received")
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)


# ------------------------------------------------------------------------------
# CLASS (TABLE): WebhookEvent  ->  "webhook_events"
# WHAT: Records unique event keys of webhooks we have already handled ("idempotency").
# WHY:  Meta and Razorpay retry sending the same webhook if our server responds
#       slightly slowly. Checking event_key here prevents sending double replies
#       or processing the same payment twice!
# INPUTS:  event_key (unique ID), event_type (e.g., "whatsapp" or "razorpay").
# OUTPUTS: One deduplication receipt row.
# HOW:     Before processing a webhook, code checks if event_key already exists.
# ------------------------------------------------------------------------------
class WebhookEvent(Base):
    __tablename__ = "webhook_events"

    id = Column(Integer, primary_key=True, index=True)
    # Unique fingerprint of the webhook event. unique=True enforces dedup at the DB level!
    event_key = Column(String(128), unique=True, nullable=False, index=True)
    event_type = Column(String(32), nullable=False)
    processed = Column(Boolean, nullable=False, default=True)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)
