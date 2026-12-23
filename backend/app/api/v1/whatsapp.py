# =============================================================================
# FILE OVERVIEW: backend/app/api/v1/whatsapp.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file is the "front door" connecting Meta's WhatsApp Cloud API to our
#   BakeBridge backend. It receives messages sent by customers on WhatsApp and
#   also exposes two internal endpoints so our system can push order updates
#   and custom-cake price quotations back to customers.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   1. Meta calls `GET /whatsapp/webhook` ONCE during setup to prove we own this server.
#   2. Every time a customer texts our bakery WhatsApp number, Meta sends a POST
#      request to `POST /whatsapp/webhook`, which hands the message to `MessageProcessor`.
#   3. Internal services/admin tools can call `/whatsapp/internal/...` (protected
#      by an internal API key) to send WhatsApp template notifications or quote buttons.
#
# KEY TERMS FOR VIVA:
#   - Webhook: Instead of our server repeatedly asking Meta "any new messages?",
#     Meta automatically pushes new messages to our URL as soon as they arrive.
#   - HMAC Signature (`X-Hub-Signature-256`): A cryptographic stamp proving the
#     webhook really came from Meta and wasn't forged by a hacker.
#   - `Depends(...)`: FastAPI "dependency injection" — automatically runs helper
#     functions (like getting DB session, config settings, or verifying API key)
#     before our endpoint code runs.
#   - WhatsApp Template: A pre-approved message format required by Meta when
#     messaging a customer outside the 24-hour reply window.
# =============================================================================

# `json` converts raw text strings from Meta into Python dictionaries.
import json
# FastAPI helpers: routing, dependencies, HTTP headers, errors, query params, raw request.
from fastapi import APIRouter, Depends, Header, HTTPException, Query, Request
# `PlainTextResponse` returns plain text (Meta's webhook verification expects plain text, not JSON).
from fastapi.responses import PlainTextResponse
# Pydantic validates incoming JSON payloads automatically (rejects bad/missing fields).
from pydantic import BaseModel
# SQLAlchemy database session type.
from sqlalchemy.orm import Session

# App config loader (`get_settings`) and settings class.
from app.core.config import Settings, get_settings
# Security helpers: internal API key check and Meta HMAC-SHA256 webhook verification.
from app.core.whatsapp_security import require_internal_api_key, verify_webhook_signature
# Dependency that opens and safely closes a DB session per HTTP request.
from app.db.session import get_db
# Database models used in this file.
from app.models.bakery import Order
from app.models.conversation import Conversation, Customer
from app.models.custom_cake import CustomCakeRequest
# `MessageProcessor` contains the WhatsApp chatbot state machine.
from app.services.message_processor import MessageProcessor
# Template helpers build and send Meta-approved notification templates.
from app.services.template_service import TemplateService, build_order_template_variables
# Low-level client that actually sends text/buttons over Meta's Graph API.
from app.services.whatsapp_client import WhatsAppClient

# Group all routes in this file under `/api/v1/whatsapp` in FastAPI docs.
router = APIRouter(prefix="/whatsapp", tags=["WhatsApp"])


# -----------------------------------------------------------------------------
# ENDPOINT: GET /whatsapp/webhook
# -----------------------------------------------------------------------------
# WHAT: One-time handshake endpoint Meta calls when you register a webhook URL.
# WHY: Proves to Meta that THIS backend actually belongs to us and knows the
#      secret `whatsapp_verify_token`.
# INPUTS (query parameters sent by Meta):
#   - hub.mode: Must be `"subscribe"`.
#   - hub.verify_token: Must match our secret `settings.whatsapp_verify_token`.
#   - hub.challenge: A random code Meta wants echoed back as plain text.
# OUTPUTS:
#   - 200 OK with plain text `hub_challenge` if valid.
#   - 403 Forbidden if the token doesn't match.
# HOW:
#   1. Compare `hub_mode` and `hub_verify_token` against our saved secret.
#   2. Echo back `hub_challenge` as plain text (not JSON!) if valid; else raise 403.
@router.get("/webhook")
def verify_webhook(
    # `Query(alias="hub.mode")` reads `?hub.mode=...` even though dots aren't valid in Python variable names.
    hub_mode: str | None = Query(default=None, alias="hub.mode"),
    hub_verify_token: str | None = Query(default=None, alias="hub.verify_token"),
    hub_challenge: str | None = Query(default=None, alias="hub.challenge"),
    # `Depends(get_settings)` automatically injects app settings.
    settings: Settings = Depends(get_settings),
):
    """Meta WhatsApp Cloud API webhook verification endpoint."""
    if hub_mode == "subscribe" and hub_verify_token == settings.whatsapp_verify_token:
        # Meta requires the exact challenge string back in plain text with HTTP 200.
        return PlainTextResponse(content=hub_challenge or "", status_code=200)
    # `HTTPException` immediately stops the function and sends an error response.
    raise HTTPException(status_code=403, detail="Invalid verify token")


# -----------------------------------------------------------------------------
# ENDPOINT: POST /whatsapp/webhook
# -----------------------------------------------------------------------------
# WHAT: Receives every incoming WhatsApp message, button click, image, and status update.
# WHY: This is how the BakeBridge bot hears what customers are saying.
# INPUTS:
#   - request (Request): Raw HTTP request (we need the exact unparsed bytes for signature check).
#   - X-Hub-Signature-256 header: Meta's cryptographic signature of the payload.
#   - db (Session): Database session injected by FastAPI.
#   - settings (Settings): App settings containing `whatsapp_app_secret`.
# OUTPUTS:
#   - `{"status": "received"}` on success (HTTP 200 tells Meta "stop retrying").
#   - 403 if signature is fake/invalid; 400 if JSON is broken.
# HOW:
#   1. Read the raw request body bytes (`await request.body()`).
#   2. Verify the HMAC signature using our secret app key (blocks fake requests).
#   3. Parse the bytes from UTF-8 text into a Python dictionary via `json.loads`.
#   4. Pass the payload to `MessageProcessor` to run the bot logic and send replies.
#   5. Return `{"status": "received"}`.
@router.post("/webhook")
# `async def` lets FastAPI serve other users while waiting for network/DB calls inside.
async def receive_webhook(
    request: Request,
    # Reads the HTTP header `X-Hub-Signature-256` sent by Meta.
    x_hub_signature_256: str | None = Header(default=None, alias="X-Hub-Signature-256"),
    # Injects a DB session and app settings automatically via `Depends`.
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    """Receive incoming WhatsApp messages and status updates with signature verification."""
    # MUST read raw bytes BEFORE parsing JSON because HMAC depends on exact byte-for-byte text.
    raw_body = await request.body()
    # Reject immediately if signature doesn't match (prevents spoofed messages from attackers).
    if not verify_webhook_signature(raw_body, x_hub_signature_256, settings.whatsapp_app_secret):
        raise HTTPException(status_code=403, detail="Invalid webhook signature")

    try:
        # Decode raw bytes as UTF-8 text and parse JSON into a Python dict.
        payload = json.loads(raw_body.decode("utf-8"))
    except Exception:
        # 400 Bad Request = the sender gave us malformed JSON.
        raise HTTPException(status_code=400, detail="Malformed JSON payload")

    # Hand the verified Meta payload to our chatbot engine (`MessageProcessor`).
    processor = MessageProcessor(db)
    # `await` waits for async processing (e.g., sending WhatsApp replies) without blocking the server.
    await processor.process_webhook_payload(payload)
    return {"status": "received"}


# -----------------------------------------------------------------------------
# PYDANTIC SCHEMA: OrderStatusChangedPayload
# -----------------------------------------------------------------------------
# WHAT: Defines the exact JSON shape expected by `/internal/order-status-changed`.
# WHY: FastAPI validates incoming JSON against this class before running the endpoint.
class OrderStatusChangedPayload(BaseModel):
    whatsapp_number: str
    order_id: str
    new_status: str


# -----------------------------------------------------------------------------
# PYDANTIC SCHEMA: QuotationCreatedPayload
# -----------------------------------------------------------------------------
# WHAT: Defines the exact JSON shape expected by `/internal/quotation-created`.
# WHY: Ensures `request_code` and `quoted_price` are present with the right types.
class QuotationCreatedPayload(BaseModel):
    request_code: str
    quoted_price: float
    # Default label used if caller doesn't specify a custom summary.
    cake_summary: str = "Custom Cake"


# -----------------------------------------------------------------------------
# ENDPOINT: POST /whatsapp/internal/order-status-changed
# -----------------------------------------------------------------------------
# WHAT: Sends a WhatsApp status notification template to a customer when an order's
#       status changes (e.g., CONFIRMED -> PREPARING -> READY -> DELIVERED).
# WHY: Keeps customers informed automatically without the baker manually texting each one.
# SECURITY: `dependencies=[Depends(require_internal_api_key)]` blocks public callers —
#           only trusted internal services with the right API key can call this.
# INPUTS:
#   - payload (OrderStatusChangedPayload): phone number, order ID, new status.
#   - db (Session): Database session.
# OUTPUTS:
#   - `{"status": "notified"}`.
# HOW:
#   1. Map the order status string to the matching Meta-approved template name.
#   2. Look up the Order and Customer in the DB so we can fill in exact template variables.
#   3. If the Order isn't found in DB, use safe fallback variable lists so sending still works.
#   4. Call `tpl_service.send_notification(..., force_template=True)`.
@router.post("/internal/order-status-changed", dependencies=[Depends(require_internal_api_key)])
async def notify_order_status_changed(payload: OrderStatusChangedPayload, db: Session = Depends(get_db)):
    tpl_service = TemplateService(db)
    # Dictionary translating internal order statuses to Meta-approved template names.
    template_map = {
        "CONFIRMED": "order_confirmation",
        "PREPARING": "order_preparing",
        "READY": "order_ready",
        "DISPATCHED": "order_dispatched",
        "COMPLETED": "order_delivered",
        "CANCELLED": "order_cancelled",
    }
    # Default to `order_confirmation` if an unexpected status string is passed.
    tpl_name = template_map.get(payload.new_status.upper(), "order_confirmation")
    # Look up matching Order and Customer rows so we can include real name/total/schedule.
    order = db.query(Order).filter(Order.order_number == payload.order_id.strip().upper()).first()
    customer = db.query(Customer).filter(Customer.whatsapp_number == payload.whatsapp_number).first()
    if order:
        # Build the exact ordered list of `{{1}}`, `{{2}}`, ... variables expected by Meta.
        variables = build_order_template_variables(order, customer.name if customer else None, tpl_name)
    else:
        # Safety fallback if order row wasn't found locally (still prevents crash).
        cust_name = (customer.name if customer and customer.name else "Customer")
        fallback_vars = {
            "order_preparing": [cust_name, payload.order_id],
            "order_cancelled": [cust_name, payload.order_id],
            "order_ready": [cust_name, payload.order_id, "Today"],
            "order_dispatched": [cust_name, payload.order_id, "Shortly"],
            "order_delivered": [cust_name, payload.order_id, "Today"],
            "order_confirmation": [cust_name, payload.order_id, "0", "As scheduled"],
        }
        variables = fallback_vars[tpl_name]
    # Plain text fallback used only if template sending falls back to regular text.
    fallback = f"Update on your BakeBridge order {payload.order_id}: Status is now {payload.new_status}."
    # `force_template=True` guarantees Meta-approved template delivery even outside 24h window.
    await tpl_service.send_notification(
        whatsapp_number=payload.whatsapp_number,
        template_name=tpl_name,
        variables=variables,
        fallback_text=fallback,
        force_template=True,
    )
    return {"status": "notified"}


# -----------------------------------------------------------------------------
# ENDPOINT: POST /whatsapp/internal/quotation-created
# -----------------------------------------------------------------------------
# WHAT: Saves the baker's quoted price for a custom cake request, moves the
#       customer's chat state to approval-pending, and sends WhatsApp Accept/Reject buttons.
# WHY: Lets customers approve or reject custom cake prices with a single tap!
# SECURITY: Protected by `require_internal_api_key`.
# INPUTS:
#   - payload (QuotationCreatedPayload): request_code, quoted_price, cake_summary.
#   - db (Session): Database session.
# OUTPUTS:
#   - `{"status": "quotation_sent"}` on success; 404 if request code doesn't exist.
# HOW:
#   1. Find the `CustomCakeRequest` by `request_code` (404 if missing).
#   2. Save `quoted_price` and change status to `"AWAITING_CUSTOMER_APPROVAL"`.
#   3. Update the customer's `Conversation` state so the bot knows what the next
#      button click (`accept_quote` / `reject_quote`) refers to.
#   4. Commit DB changes, then send interactive WhatsApp buttons via `WhatsAppClient`.
@router.post("/internal/quotation-created", dependencies=[Depends(require_internal_api_key)])
async def notify_quotation_created(payload: QuotationCreatedPayload, db: Session = Depends(get_db)):
    # Look up the custom cake inquiry by its code (e.g., "CC-1234").
    req = db.query(CustomCakeRequest).filter(CustomCakeRequest.request_code == payload.request_code).first()
    if not req:
        raise HTTPException(status_code=404, detail="Custom cake request not found")

    # Record the quoted price and move request status forward.
    req.quoted_price = payload.quoted_price
    req.status = "AWAITING_CUSTOMER_APPROVAL"

    # Point the customer's active chatbot conversation at this exact quotation request.
    conv = db.query(Conversation).filter(Conversation.whatsapp_number == req.whatsapp_number).first()
    if conv:
        conv.state = "CUSTOM_CAKE_APPROVAL_PENDING"
        # Save request_code as JSON string so the bot remembers which cake is being approved.
        conv.context_json = json.dumps({"request_code": req.request_code})
    # Permanently save both request and conversation updates before messaging the user.
    db.commit()

    # Send interactive WhatsApp message with two clickable buttons: Accept and Reject.
    wa = WhatsAppClient(db)
    body = (
        f"Hello! Your custom cake quotation is ready.\n\n"
        f"Request ID: {req.request_code}\n"
        f"Details: {payload.cake_summary}\n"
        f"Quoted Price: ₹{payload.quoted_price:.2f}\n\n"
        "Would you like to accept this quotation?"
    )
    # Each tuple is `(internal_button_id, visible_button_label)`.
    await wa.send_buttons(
        to=req.whatsapp_number,
        body=body,
        buttons=[("accept_quote", "Accept"), ("reject_quote", "Reject")],
    )
    return {"status": "quotation_sent"}
