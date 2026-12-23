# =============================================================================
# FILE OVERVIEW: backend/app/api/v1/payments.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file handles Razorpay payment confirmations for BakeBridge in TWO ways:
#     1. `/payments/razorpay/webhook`: Server-to-server background message sent
#        directly by Razorpay's servers when a customer pays.
#     2. `/payments/razorpay/callback`: The webpage the customer's browser is
#        redirected to right after they finish paying on Razorpay's link.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - Customers pay online using a Razorpay Payment Link created by
#     `razorpay_service.py`.
#   - Whichever signal arrives first (webhook OR browser callback) verifies the
#     secret HMAC signature and calls `RazorpayService.finalize_paid_order(...)`
#     to mark the order PAID, confirm it, and send WhatsApp confirmations.
#   - Because `finalize_paid_order` is IDEMPOTENT, if both webhook and callback
#     arrive, the customer is NOT charged/confirmed/notified twice!
#
# KEY TERMS FOR VIVA:
#   - Webhook vs Callback: A webhook is reliable server-to-server (works even
#     if the user closes their browser). A callback is what the user sees right
#     away in their browser. Having both makes payments rock-solid.
#   - XSS escaping (`html.escape`): Converts `<script>` into harmless text so
#     hackers can't inject malicious JavaScript into our thank-you HTML page.
#   - Signature verification: Proves the request genuinely came from Razorpay.
# =============================================================================

# `html` lets us safely escape text before placing it inside HTML pages.
import html
# `logging` writes diagnostic messages (warnings/errors) to server logs.
import logging

# FastAPI imports for routes, DB dependency, errors, query params, raw requests, HTTP codes.
from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
# `HTMLResponse` tells FastAPI to return a styled web page instead of JSON.
from fastapi.responses import HTMLResponse
# SQLAlchemy DB session type.
from sqlalchemy.orm import Session

# App settings loader (contains Razorpay secrets).
from app.core.config import get_settings
# DB session provider used with `Depends(get_db)`.
from app.db.session import get_db
# `Order` database model.
from app.models.bakery import Order
# Payment service and cryptographic signature-checking helpers.
from app.services.razorpay_service import (
    RazorpayService,
    verify_payment_link_callback_signature,
    verify_webhook_signature,
)

# Create a named logger so payment logs are easy to filter in server output.
logger = logging.getLogger("bakebridge.payments")

# All routes in this file start with `/api/v1/payments/razorpay`.
router = APIRouter(prefix="/payments/razorpay", tags=["payments"])


# -----------------------------------------------------------------------------
# FUNCTION: _render_result_page
# -----------------------------------------------------------------------------
# WHAT: Builds a clean, mobile-friendly HTML page shown to the customer after
#       paying (either "Payment Successful" or "Payment Notice").
# WHY: After paying on Razorpay, the browser needs a friendly confirmation screen
#      telling the customer to return to WhatsApp.
# INPUTS:
#   - title (str): Main headline on the card.
#   - message (str): Friendly explanation text.
#   - success (bool): Keyword-only flag choosing green (success) or orange (notice).
#   - order_number (str): Optional BakeBridge order ID to display in a highlight box.
# OUTPUTS:
#   - str: Complete HTML document string ready for `HTMLResponse`.
# HOW:
#   1. Escape all dynamic strings with `html.escape()` to prevent XSS attacks.
#   2. Choose green or orange badge colors based on `success`.
#   3. Insert an optional order ID box only if `order_number` is non-empty.
#   4. Return the complete HTML string using a Python f-string (note `{{` and `}}`
#      escape literal curly braces inside CSS!).
def _render_result_page(title: str, message: str, *, success: bool, order_number: str = "") -> str:
    # Escape user/URL strings so characters like `<`, `>`, `&` cannot break HTML or run scripts.
    safe_title = html.escape(title)
    safe_message = html.escape(message)
    safe_order = html.escape(order_number)
    # Pick green theme when payment succeeded, orange notice theme otherwise.
    accent = "#1E7F4F" if success else "#C2410C"
    badge_bg = "#E7F6EE" if success else "#FEF0E7"
    badge_text = "Payment Successful" if success else "Payment Notice"
    # Only render the Order ID box when we actually have an order number to show.
    order_html = (
        f'<div class="order-box">Order ID: <strong>{safe_order}</strong></div>'
        if safe_order
        else ""
    )
    # Inline CSS keeps the page self-contained with zero external file dependencies.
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


# -----------------------------------------------------------------------------
# FUNCTION: _find_order_for_payment
# -----------------------------------------------------------------------------
# WHAT: Finds the BakeBridge `Order` matching a Razorpay payment notification.
# WHY: Razorpay sends us `payment_link_id` and/or `order_number` (stored as
#      `reference_id`). Checking link ID first is most exact, with order number
#      as a reliable backup.
# INPUTS:
#   - db (Session): Database session.
#   - order_number (str | None): BakeBridge order code like `"BB12AB34"`.
#   - payment_link_id (str | None): Razorpay link ID like `"plink_..."`.
# OUTPUTS:
#   - Order | None: Matching Order row, or `None` if not found.
# HOW:
#   1. Try matching `Order.razorpay_payment_link_id == payment_link_id`.
#   2. If not found (or not provided), try matching `Order.order_number == order_number`.
#   3. Return `None` if neither matches.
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


# -----------------------------------------------------------------------------
# ENDPOINT: POST /payments/razorpay/webhook
# -----------------------------------------------------------------------------
# WHAT: Receives signed background payment events directly from Razorpay's servers.
# WHY: Guarantees orders are marked PAID and confirmed even if the customer closes
#      their browser tab right after UPI/card payment completes!
# INPUTS:
#   - request (Request): Raw HTTP POST request from Razorpay.
#   - db (Session): Database session injected via `Depends(get_db)`.
# OUTPUTS:
#   - JSON status dict (`ok`, `ignored`, etc.).
#   - 503 if webhook secret isn't configured; 403 if signature is invalid; 400 if bad JSON.
# HOW:
#   1. Check that `razorpay_webhook_secret` is configured (fail closed if missing!).
#   2. Read raw bytes (`await request.body()`) and verify `X-Razorpay-Signature` with HMAC-SHA256.
#   3. Parse JSON and ignore event types other than `payment_link.paid` / `payment.captured`.
#   4. Extract IDs from Razorpay's nested JSON payload (`payment_link_id`, `payment_id`, `order_number`).
#   5. Look up the matching `Order` in our DB.
#   6. Build a unique `event_key` for idempotency (prevents double-processing retries).
#   7. Call `RazorpayService(db).finalize_paid_order(...)` to mark PAID, confirm, and notify.
@router.post("/webhook")
async def razorpay_webhook(request: Request, db: Session = Depends(get_db)):
    """Receive signed Razorpay payment webhooks and auto-confirm paid orders."""
    settings = get_settings()
    # Fail closed: if we have no secret configured, refuse all webhooks instead of trusting blindly.
    if not settings.razorpay_webhook_secret.strip():
        logger.error("RAZORPAY_WEBHOOK_SECRET is not configured; rejecting webhook.")
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Razorpay webhook secret is not configured.",
        )

    # Read exact raw bytes BEFORE parsing JSON because HMAC checks every single byte.
    raw_body = await request.body()
    # Grab Razorpay's cryptographic signature header.
    signature = request.headers.get("X-Razorpay-Signature")
    # Reject forged or tampered requests with HTTP 403 Forbidden.
    if not verify_webhook_signature(raw_body, signature, settings.razorpay_webhook_secret.strip()):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Invalid Razorpay webhook signature.",
        )

    # Safely parse the verified body as JSON.
    try:
        payload = await request.json()
    except Exception:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid JSON payload.")

    # Ignore unrelated Razorpay events (only react when money is actually paid/captured).
    event_name = str(payload.get("event") or "")
    if event_name not in {"payment_link.paid", "payment.captured"}:
        return {"status": "ignored", "event": event_name}

    # `X-Razorpay-Event-Id` uniquely identifies this webhook delivery (for duplicate protection).
    event_header_id = request.headers.get("X-Razorpay-Event-Id")
    # Safely drill into Razorpay's nested JSON using `or {}` so missing keys never crash with AttributeError.
    payment_link_entity = ((payload.get("payload") or {}).get("payment_link") or {}).get("entity") or {}
    payment_entity = ((payload.get("payload") or {}).get("payment") or {}).get("entity") or {}

    payment_link_id = payment_link_entity.get("id")
    payment_id = payment_entity.get("id")
    # Custom metadata (`notes`) may live on either the payment link entity or the payment entity.
    notes = payment_link_entity.get("notes") or payment_entity.get("notes") or {}
    order_number = payment_link_entity.get("reference_id") or (notes.get("order_number") if isinstance(notes, dict) else None)

    # Match this payment to an order in our database.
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
        # Return 200 "ignored" so Razorpay doesn't retry an unknown order forever.
        return {"status": "ignored", "reason": "order_not_found"}

    # Build an idempotency key so duplicate webhook retries are skipped safely.
    event_key = f"rzp:{event_header_id}" if event_header_id else (f"rzp:pay:{payment_id}" if payment_id else None)
    # Atomically mark order PAID, auto-confirm if PENDING, and send WhatsApp templates.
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


# -----------------------------------------------------------------------------
# ENDPOINT: GET /payments/razorpay/callback
# -----------------------------------------------------------------------------
# WHAT: Browser redirect page Razorpay sends the customer to right after paying.
# WHY: Gives immediate visual confirmation to the customer AND acts as a fast
#      second trigger to finalize the order if the background webhook hasn't arrived yet.
# INPUTS (URL query parameters added by Razorpay):
#   - razorpay_payment_id: Unique payment ID (`pay_...`).
#   - razorpay_payment_link_id: Payment link ID (`plink_...`).
#   - razorpay_payment_link_reference_id: Our BakeBridge `order_number`.
#   - razorpay_payment_link_status: Status string (must be `"paid"` to confirm).
#   - razorpay_signature: HMAC signature proving URL params weren't edited by a user!
#   - db (Session): Database session.
# OUTPUTS:
#   - `HTMLResponse`: Styled BakeBridge confirmation or notice page.
# HOW:
#   1. Verify the callback signature with `key_secret` (prevents someone manually
#      typing `?razorpay_payment_link_status=paid` in their browser!).
#   2. If status isn't `"paid"`, show a "Payment not completed" page.
#   3. Look up the matching order (404 HTML page if missing).
#   4. Call `finalize_paid_order(...)` (safe even if webhook already ran!).
#   5. Return the green "Thank you! Order Confirmed" HTML page.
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
    # Cryptographically verify that Razorpay (not a hacker editing the URL bar!) generated these params.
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

    # Signature is valid, now verify the link was actually paid (not cancelled/expired).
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

    # Locate the BakeBridge order matching this payment.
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

    # Finalize idempotently: if webhook already finalized this payment, this safely does nothing extra!
    await RazorpayService(db).finalize_paid_order(
        order.id,
        payment_id=razorpay_payment_id,
        payment_link_id=razorpay_payment_link_id,
        event_key=f"rzp:pay:{razorpay_payment_id}" if razorpay_payment_id else None,
    )
    # Render the friendly green confirmation screen.
    return HTMLResponse(
        content=_render_result_page(
            "Thank you! Order Confirmed",
            "We have received your payment and confirmed your order. Your receipt and confirmation have been sent on WhatsApp.",
            success=True,
            order_number=order.order_number,
        ),
        status_code=status.HTTP_200_OK,
    )
