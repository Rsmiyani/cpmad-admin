import json
from fastapi import APIRouter, Depends, Header, HTTPException, Query, Request
from fastapi.responses import PlainTextResponse
from pydantic import BaseModel
from sqlalchemy.orm import Session

from app.core.config import Settings, get_settings
from app.core.whatsapp_security import require_internal_api_key, verify_webhook_signature
from app.db.session import get_db
from app.models.bakery import Order
from app.models.conversation import Conversation, Customer
from app.models.custom_cake import CustomCakeRequest
from app.services.message_processor import MessageProcessor
from app.services.template_service import TemplateService, build_order_template_variables
from app.services.whatsapp_client import WhatsAppClient

router = APIRouter(prefix="/whatsapp", tags=["WhatsApp"])


@router.get("/webhook")
def verify_webhook(
    hub_mode: str | None = Query(default=None, alias="hub.mode"),
    hub_verify_token: str | None = Query(default=None, alias="hub.verify_token"),
    hub_challenge: str | None = Query(default=None, alias="hub.challenge"),
    settings: Settings = Depends(get_settings),
):
    """Meta WhatsApp Cloud API webhook verification endpoint."""
    if hub_mode == "subscribe" and hub_verify_token == settings.whatsapp_verify_token:
        return PlainTextResponse(content=hub_challenge or "", status_code=200)
    raise HTTPException(status_code=403, detail="Invalid verify token")


@router.post("/webhook")
async def receive_webhook(
    request: Request,
    x_hub_signature_256: str | None = Header(default=None, alias="X-Hub-Signature-256"),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    """Receive incoming WhatsApp messages and status updates with signature verification."""
    raw_body = await request.body()
    if not verify_webhook_signature(raw_body, x_hub_signature_256, settings.whatsapp_app_secret):
        raise HTTPException(status_code=403, detail="Invalid webhook signature")

    try:
        payload = json.loads(raw_body.decode("utf-8"))
    except Exception:
        raise HTTPException(status_code=400, detail="Malformed JSON payload")

    processor = MessageProcessor(db)
    await processor.process_webhook_payload(payload)
    return {"status": "received"}


class OrderStatusChangedPayload(BaseModel):
    whatsapp_number: str
    order_id: str
    new_status: str


class QuotationCreatedPayload(BaseModel):
    request_code: str
    quoted_price: float
    cake_summary: str = "Custom Cake"


@router.post("/internal/order-status-changed", dependencies=[Depends(require_internal_api_key)])
async def notify_order_status_changed(payload: OrderStatusChangedPayload, db: Session = Depends(get_db)):
    tpl_service = TemplateService(db)
    template_map = {
        "CONFIRMED": "order_confirmation",
        "PREPARING": "order_preparing",
        "READY": "order_ready",
        "DISPATCHED": "order_dispatched",
        "COMPLETED": "order_delivered",
        "CANCELLED": "order_cancelled",
    }
    tpl_name = template_map.get(payload.new_status.upper(), "order_confirmation")
    order = db.query(Order).filter(Order.order_number == payload.order_id.strip().upper()).first()
    customer = db.query(Customer).filter(Customer.whatsapp_number == payload.whatsapp_number).first()
    if order:
        variables = build_order_template_variables(order, customer.name if customer else None, tpl_name)
    else:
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
    fallback = f"Update on your BakeBridge order {payload.order_id}: Status is now {payload.new_status}."
    await tpl_service.send_notification(
        whatsapp_number=payload.whatsapp_number,
        template_name=tpl_name,
        variables=variables,
        fallback_text=fallback,
        force_template=True,
    )
    return {"status": "notified"}


@router.post("/internal/quotation-created", dependencies=[Depends(require_internal_api_key)])
async def notify_quotation_created(payload: QuotationCreatedPayload, db: Session = Depends(get_db)):
    req = db.query(CustomCakeRequest).filter(CustomCakeRequest.request_code == payload.request_code).first()
    if not req:
        raise HTTPException(status_code=404, detail="Custom cake request not found")

    req.quoted_price = payload.quoted_price
    req.status = "AWAITING_CUSTOMER_APPROVAL"

    conv = db.query(Conversation).filter(Conversation.whatsapp_number == req.whatsapp_number).first()
    if conv:
        conv.state = "CUSTOM_CAKE_APPROVAL_PENDING"
        conv.context_json = json.dumps({"request_code": req.request_code})
    db.commit()

    wa = WhatsAppClient(db)
    body = (
        f"Hello! Your custom cake quotation is ready.\n\n"
        f"Request ID: {req.request_code}\n"
        f"Details: {payload.cake_summary}\n"
        f"Quoted Price: ₹{payload.quoted_price:.2f}\n\n"
        "Would you like to accept this quotation?"
    )
    await wa.send_buttons(
        to=req.whatsapp_number,
        body=body,
        buttons=[("accept_quote", "Accept"), ("reject_quote", "Reject")],
    )
    return {"status": "quotation_sent"}
