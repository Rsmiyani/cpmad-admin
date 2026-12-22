import json
import logging
from datetime import datetime, timezone
from decimal import Decimal

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session, joinedload

from app.api.deps import get_current_admin
from app.db.session import get_db
from app.models.admin_user import AdminUser
from app.models.conversation import Conversation, Customer
from app.models.custom_cake import CustomCakeRequest, SupportTicket
from app.services.supabase_storage import SupabaseStorageService
from app.services.whatsapp_client import WhatsAppClient
from app.utils.location import extract_maps_url

logger = logging.getLogger("bakebridge.inquiries_api")

router = APIRouter(prefix="/inquiries", tags=["Inquiries"])

_VISIBLE_CUSTOM_CAKE_STATUSES = (
    "QUOTE_PENDING",
    "AWAITING_CUSTOMER_APPROVAL",
    "ORDER_CREATED",
    "REJECTED",
)


def _iso(dt: datetime | None) -> str | None:
    if dt is None:
        return None
    utc = dt.replace(tzinfo=timezone.utc) if dt.tzinfo is None else dt.astimezone(timezone.utc)
    return utc.isoformat()


async def _serialize_custom_cake(
    req: CustomCakeRequest,
    storage: SupabaseStorageService,
    cust_name: str | None,
    conv: Conversation | None,
) -> dict:
    image_urls: list[str] = []
    for img in req.images or []:
        signed = await storage.create_signed_url(img.storage_path)
        if signed:
            image_urls.append(signed)

    summary_parts = [p for p in (req.weight, req.flavour) if p]
    summary = " ".join(summary_parts) + " Custom Cake" if summary_parts else "Custom Cake Request"

    return {
        "id": req.id,
        "request_code": req.request_code,
        "type": "custom_cake",
        "status": req.status,
        "customer_name": req.customer_name or cust_name,
        "customer_phone": req.whatsapp_number,
        "summary": summary,
        "created_at": _iso(req.created_at),
        "linked_order_number": req.main_backend_order_id,
        "weight": req.weight,
        "flavour": req.flavour,
        "notes": req.special_instructions,
        "fulfilment_type": req.fulfilment_type,
        "required_date": req.required_date,
        "delivery_maps_url": extract_maps_url(req.special_instructions),
        "image_urls": image_urls,
        "quoted_price": float(req.quoted_price) if req.quoted_price is not None else None,
        "issue_description": None,
        "human_handoff_active": bool(conv.human_handoff) if conv else False,
    }


def _serialize_support_ticket(
    ticket: SupportTicket,
    cust_name: str | None,
    conv: Conversation | None,
) -> dict:
    desc = ticket.description or ""
    summary = (desc[:97] + "...") if len(desc) > 100 else (desc or "Support request")
    return {
        "id": ticket.id,
        "request_code": f"SUP-{ticket.id}",
        "type": "support",
        "status": ticket.status,
        "customer_name": cust_name,
        "customer_phone": ticket.whatsapp_number,
        "summary": summary,
        "created_at": _iso(ticket.created_at),
        "linked_order_number": None,
        "weight": None,
        "flavour": None,
        "notes": None,
        "fulfilment_type": None,
        "required_date": None,
        "delivery_maps_url": None,
        "image_urls": [],
        "quoted_price": None,
        "issue_description": desc,
        "human_handoff_active": bool(conv.human_handoff) if conv else False,
    }


def _load_phone_maps(db: Session, phones: set[str]) -> tuple[dict[str, str | None], dict[str, Conversation]]:
    if not phones:
        return {}, {}
    customers = db.query(Customer).filter(Customer.whatsapp_number.in_(phones)).all()
    cust_name_map = {c.whatsapp_number: c.name for c in customers}
    convs = db.query(Conversation).filter(Conversation.whatsapp_number.in_(phones)).all()
    conv_map = {c.whatsapp_number: c for c in convs}
    return cust_name_map, conv_map


class CustomCakeQuotePayload(BaseModel):
    quoted_price: float = Field(..., ge=0)
    cake_summary: str = "Custom Cake"


class CustomCakeDeclinePayload(BaseModel):
    reason: str = ""


class SupportResolvePayload(BaseModel):
    resume_bot: bool = True
    note: str = ""


@router.get("")
async def list_inquiries(
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    cakes = (
        db.query(CustomCakeRequest)
        .options(joinedload(CustomCakeRequest.images))
        .filter(CustomCakeRequest.status.in_(_VISIBLE_CUSTOM_CAKE_STATUSES))
        .order_by(CustomCakeRequest.id.desc())
        .all()
    )
    tickets = db.query(SupportTicket).order_by(SupportTicket.id.desc()).all()

    phones = {r.whatsapp_number for r in cakes} | {t.whatsapp_number for t in tickets}
    cust_name_map, conv_map = _load_phone_maps(db, phones)
    storage = SupabaseStorageService()

    items: list[dict] = []
    for req in cakes:
        items.append(
            await _serialize_custom_cake(
                req,
                storage,
                cust_name_map.get(req.whatsapp_number),
                conv_map.get(req.whatsapp_number),
            )
        )
    for ticket in tickets:
        items.append(
            _serialize_support_ticket(
                ticket,
                cust_name_map.get(ticket.whatsapp_number),
                conv_map.get(ticket.whatsapp_number),
            )
        )

    items.sort(key=lambda row: row.get("created_at") or "", reverse=True)
    return items


@router.post("/custom-cakes/{request_code}/quote")
async def quote_custom_cake(
    request_code: str,
    payload: CustomCakeQuotePayload,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    req = (
        db.query(CustomCakeRequest)
        .options(joinedload(CustomCakeRequest.images))
        .filter(CustomCakeRequest.request_code == request_code)
        .first()
    )
    if not req:
        raise HTTPException(status_code=404, detail="Custom cake request not found")

    req.quoted_price = Decimal(str(payload.quoted_price)).quantize(Decimal("0.01"))
    req.status = "AWAITING_CUSTOMER_APPROVAL"

    conv = db.query(Conversation).filter(Conversation.whatsapp_number == req.whatsapp_number).first()
    if conv:
        conv.state = "CUSTOM_CAKE_APPROVAL_PENDING"
        conv.context_json = json.dumps({"request_code": req.request_code})
    else:
        conv = Conversation(
            whatsapp_number=req.whatsapp_number,
            state="CUSTOM_CAKE_APPROVAL_PENDING",
            context_json=json.dumps({"request_code": req.request_code}),
        )
        db.add(conv)

    db.commit()
    db.refresh(req)

    try:
        wa = WhatsAppClient(db)
        body = (
            f"Hello! Your custom cake quotation is ready.\n\n"
            f"Request ID: {req.request_code}\n"
            f"Details: {payload.cake_summary}\n"
            f"Quoted Price: ₹{float(req.quoted_price):.2f}\n\n"
            "Would you like to accept this quotation?"
        )
        await wa.send_buttons(
            to=req.whatsapp_number,
            body=body,
            buttons=[("accept_quote", "Accept"), ("reject_quote", "Reject")],
        )
    except Exception as exc:
        logger.warning("Failed to send quotation buttons for %s: %s", req.request_code, exc)

    cust_name_map, conv_map = _load_phone_maps(db, {req.whatsapp_number})
    return await _serialize_custom_cake(
        req,
        SupabaseStorageService(),
        cust_name_map.get(req.whatsapp_number),
        conv_map.get(req.whatsapp_number),
    )


@router.post("/custom-cakes/{request_code}/decline")
async def decline_custom_cake(
    request_code: str,
    payload: CustomCakeDeclinePayload,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    req = (
        db.query(CustomCakeRequest)
        .options(joinedload(CustomCakeRequest.images))
        .filter(CustomCakeRequest.request_code == request_code)
        .first()
    )
    if not req:
        raise HTTPException(status_code=404, detail="Custom cake request not found")

    req.status = "REJECTED"
    reason = payload.reason.strip()
    if reason:
        existing_notes = (req.special_instructions or "").strip()
        req.special_instructions = (
            f"{existing_notes}\nDecline reason: {reason}" if existing_notes else f"Decline reason: {reason}"
        )
    db.commit()
    db.refresh(req)

    cust_name_map, conv_map = _load_phone_maps(db, {req.whatsapp_number})
    return await _serialize_custom_cake(
        req,
        SupabaseStorageService(),
        cust_name_map.get(req.whatsapp_number),
        conv_map.get(req.whatsapp_number),
    )


@router.post("/support/{ticket_id}/resolve")
def resolve_support_ticket(
    ticket_id: int,
    payload: SupportResolvePayload,
    db: Session = Depends(get_db),
    _admin: AdminUser = Depends(get_current_admin),
):
    ticket = db.query(SupportTicket).filter(SupportTicket.id == ticket_id).first()
    if not ticket:
        raise HTTPException(status_code=404, detail="Support ticket not found")

    ticket.status = "RESOLVED"
    conv = db.query(Conversation).filter(Conversation.whatsapp_number == ticket.whatsapp_number).first()
    if payload.resume_bot and conv:
        conv.human_handoff = False
        if conv.state == "HUMAN_SUPPORT":
            conv.state = "MAIN_MENU"

    db.commit()
    db.refresh(ticket)

    cust_name_map, conv_map = _load_phone_maps(db, {ticket.whatsapp_number})
    return _serialize_support_ticket(
        ticket,
        cust_name_map.get(ticket.whatsapp_number),
        conv_map.get(ticket.whatsapp_number),
    )
