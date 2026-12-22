import html
import logging

from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from fastapi.responses import HTMLResponse
from sqlalchemy.orm import Session

from app.core.config import get_settings
from app.db.session import get_db
from app.models.bakery import Order
from app.services.razorpay_service import (
    RazorpayService,
    verify_payment_link_callback_signature,
    verify_webhook_signature,
)

logger = logging.getLogger("bakebridge.payments")

router = APIRouter(prefix="/payments/razorpay", tags=["payments"])


def _render_result_page(title: str, message: str, *, success: bool, order_number: str = "") -> str:
    safe_title = html.escape(title)
    safe_message = html.escape(message)
    safe_order = html.escape(order_number)
    accent = "#1E7F4F" if success else "#C2410C"
    badge_bg = "#E7F6EE" if success else "#FEF0E7"
    badge_text = "Payment Successful" if success else "Payment Notice"
    order_html = (
        f'<div class="order-box">Order ID: <strong>{safe_order}</strong></div>'
        if safe_order
        else ""
    )
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>{safe_title} · BakeBridge</title>
  <style>
    body {{
      margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      background: #FFF8F0; color: #3D2414; min-height: 100vh;
      display: flex; align-items: center; justify-content: center; padding: 20px; box-sizing: border-box;
    }}
    .card {{
      background: #FFFFFF; border: 1px solid #F0DFCC; border-radius: 18px;
      padding: 32px 28px; max-width: 440px; width: 100%; text-align: center;
      box-shadow: 0 8px 24px rgba(61, 36, 20, 0.06);
    }}
    .badge {{
      display: inline-block; padding: 6px 14px; border-radius: 999px;
      background: {badge_bg}; color: {accent}; font-weight: 700; font-size: 13px; margin-bottom: 14px;
    }}
    h1 {{ margin: 0 0 10px; font-size: 22px; }}
    p {{ margin: 0 0 18px; color: #7C5C46; line-height: 1.5; font-size: 15px; }}
    .order-box {{
      background: #FFF8F0; border: 1px solid #F0DFCC; border-radius: 10px;
      padding: 10px 14px; margin-bottom: 18px; font-size: 14px;
    }}
    .hint {{ font-size: 13px; color: #9A7B66; margin: 0; }}
  </style>
</head>
<body>
  <div class="card">
    <div class="badge">{badge_text}</div>
    <h1>{safe_title}</h1>
    {order_html}
    <p>{safe_message}</p>
    <p class="hint">You can close this tab and return to WhatsApp.</p>
  </div>
</body>
</html>"""


def _find_order_for_payment(
    db: Session,
    *,
    order_number: str | None = None,
    payment_link_id: str | None = None,
) -> Order | None:
    if payment_link_id:
        order = db.query(Order).filter(Order.razorpay_payment_link_id == payment_link_id).first()
        if order:
            return order
    if order_number:
        return db.query(Order).filter(Order.order_number == order_number).first()
    return None


@router.post("/webhook")
async def razorpay_webhook(request: Request, db: Session = Depends(get_db)):
    """Receive signed Razorpay payment webhooks and auto-confirm paid orders."""
    settings = get_settings()
    if not settings.razorpay_webhook_secret.strip():
        logger.error("RAZORPAY_WEBHOOK_SECRET is not configured; rejecting webhook.")
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Razorpay webhook secret is not configured.",
        )

    raw_body = await request.body()
    signature = request.headers.get("X-Razorpay-Signature")
    if not verify_webhook_signature(raw_body, signature, settings.razorpay_webhook_secret.strip()):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Invalid Razorpay webhook signature.",
        )

    try:
        payload = await request.json()
    except Exception:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid JSON payload.")

    event_name = str(payload.get("event") or "")
    if event_name not in {"payment_link.paid", "payment.captured"}:
        return {"status": "ignored", "event": event_name}

    event_header_id = request.headers.get("X-Razorpay-Event-Id")
    payment_link_entity = ((payload.get("payload") or {}).get("payment_link") or {}).get("entity") or {}
    payment_entity = ((payload.get("payload") or {}).get("payment") or {}).get("entity") or {}

    payment_link_id = payment_link_entity.get("id")
    payment_id = payment_entity.get("id")
    notes = payment_link_entity.get("notes") or payment_entity.get("notes") or {}
    order_number = payment_link_entity.get("reference_id") or (notes.get("order_number") if isinstance(notes, dict) else None)

    order = _find_order_for_payment(
        db,
        order_number=order_number,
        payment_link_id=payment_link_id,
    )
    if not order:
        logger.warning(
            "Razorpay %s webhook did not match any order (order_number=%s, link_id=%s).",
            event_name,
            order_number,
            payment_link_id,
        )
        return {"status": "ignored", "reason": "order_not_found"}

    event_key = f"rzp:{event_header_id}" if event_header_id else (f"rzp:pay:{payment_id}" if payment_id else None)
    processed, templates_sent = await RazorpayService(db).finalize_paid_order(
        order.id,
        payment_id=payment_id,
        payment_link_id=payment_link_id,
        event_key=event_key,
    )
    return {
        "status": "ok",
        "processed": processed,
        "order_number": order.order_number,
        "templates_sent": templates_sent,
    }


@router.get("/callback", response_class=HTMLResponse)
async def razorpay_payment_callback(
    razorpay_payment_id: str = Query(default=""),
    razorpay_payment_link_id: str = Query(default=""),
    razorpay_payment_link_reference_id: str = Query(default=""),
    razorpay_payment_link_status: str = Query(default=""),
    razorpay_signature: str = Query(default=""),
    db: Session = Depends(get_db),
):
    """Verify Razorpay Payment Link redirect callback and auto-confirm order."""
    settings = get_settings()
    valid = verify_payment_link_callback_signature(
        payment_link_id=razorpay_payment_link_id,
        payment_link_reference_id=razorpay_payment_link_reference_id,
        payment_link_status=razorpay_payment_link_status,
        payment_id=razorpay_payment_id,
        signature=razorpay_signature,
        key_secret=settings.razorpay_key_secret.strip(),
    )
    if not valid:
        return HTMLResponse(
            content=_render_result_page(
                "Could not verify payment",
                "We couldn't verify this payment callback. If money was deducted, please message BakeBridge on WhatsApp.",
                success=False,
                order_number=razorpay_payment_link_reference_id,
            ),
            status_code=status.HTTP_400_BAD_REQUEST,
        )

    if razorpay_payment_link_status.lower() != "paid":
        return HTMLResponse(
            content=_render_result_page(
                "Payment not completed",
                f"Payment status is '{razorpay_payment_link_status}'. You can use the link in WhatsApp to complete payment.",
                success=False,
                order_number=razorpay_payment_link_reference_id,
            ),
            status_code=status.HTTP_200_OK,
        )

    order = _find_order_for_payment(
        db,
        order_number=razorpay_payment_link_reference_id,
        payment_link_id=razorpay_payment_link_id,
    )
    if not order:
        return HTMLResponse(
            content=_render_result_page(
                "Order not found",
                "Your payment was received, but we couldn't locate the order record. Please share your Order ID on WhatsApp.",
                success=False,
                order_number=razorpay_payment_link_reference_id,
            ),
            status_code=status.HTTP_404_NOT_FOUND,
        )

    await RazorpayService(db).finalize_paid_order(
        order.id,
        payment_id=razorpay_payment_id,
        payment_link_id=razorpay_payment_link_id,
        event_key=f"rzp:pay:{razorpay_payment_id}" if razorpay_payment_id else None,
    )
    return HTMLResponse(
        content=_render_result_page(
            "Thank you! Order Confirmed",
            "We have received your payment and confirmed your order. Your receipt and confirmation have been sent on WhatsApp.",
            success=True,
            order_number=order.order_number,
        ),
        status_code=status.HTTP_200_OK,
    )
