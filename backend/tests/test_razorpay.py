import hashlib
import hmac
import json

import httpx
import pytest
from fastapi.testclient import TestClient

from app.core.config import get_settings
from app.db.session import Base, get_engine, get_session_factory, reset_db_engine
from app.main import create_app
from app.models.bakery import Category, Order, Product, ProductVariant
from app.models.conversation import Customer, MessageLog, WebhookEvent
from app.services.razorpay_service import (
    to_paise,
    verify_payment_link_callback_signature,
    verify_webhook_signature,
)


def _sign_webhook(raw_body: bytes, secret: str) -> str:
    return hmac.new(secret.encode("utf-8"), raw_body, hashlib.sha256).hexdigest()


def _sign_callback(link_id: str, ref_id: str, status: str, pay_id: str, key_secret: str) -> str:
    msg = f"{link_id}|{ref_id}|{status}|{pay_id}"
    return hmac.new(key_secret.encode("utf-8"), msg.encode("utf-8"), hashlib.sha256).hexdigest()


@pytest.fixture()
def rzp_client(tmp_path, monkeypatch):
    db_file = tmp_path / "test_razorpay.db"
    monkeypatch.setenv("DATABASE_URL", f"sqlite:///{db_file.as_posix()}")
    monkeypatch.setenv("WHATSAPP_ACCESS_TOKEN", "")
    monkeypatch.setenv("WHATSAPP_PHONE_NUMBER_ID", "")
    monkeypatch.setenv("WHATSAPP_APP_SECRET", "")
    monkeypatch.setenv("RAZORPAY_KEY_ID", "rzp_test_dummy")
    monkeypatch.setenv("RAZORPAY_KEY_SECRET", "test_key_secret_123")
    monkeypatch.setenv("RAZORPAY_WEBHOOK_SECRET", "test_wh_secret_456")
    monkeypatch.setenv("RAZORPAY_CALLBACK_BASE_URL", "https://api.bakebridge.shop")

    get_settings.cache_clear()
    reset_db_engine()
    Base.metadata.create_all(bind=get_engine())
    app = create_app()

    with TestClient(app) as client:
        yield client

    reset_db_engine()
    get_settings.cache_clear()


def _seed_order(phone: str = "919800111222", status: str = "PENDING", total: float = 850.0) -> str:
    db = get_session_factory()()
    cust = db.query(Customer).filter_by(whatsapp_number=phone).first()
    if not cust:
        cust = Customer(whatsapp_number=phone, name="Riya Patel")
        db.add(cust)
        db.flush()
    order = Order(
        order_number="BB-RZP-101",
        customer_id=cust.id,
        total_quantity=1,
        subtotal=total,
        final_total=total,
        fulfilment_type="pickup",
        requested_datetime="25 Dec, 3 PM – 5 PM",
        order_status=status,
        payment_status="PAYMENT_PENDING",
        razorpay_payment_link_id="plink_test_001",
        razorpay_payment_link_url="https://rzp.io/i/test001",
    )
    db.add(order)
    db.commit()
    order_no = order.order_number
    db.close()
    return order_no


def test_to_paise_and_signature_helpers():
    assert to_paise(850) == 85000
    assert to_paise("123.45") == 12345
    assert to_paise(99.995) == 10000
    with pytest.raises(ValueError):
        to_paise(0)

    raw = b'{"event":"payment_link.paid"}'
    sig = _sign_webhook(raw, "wh_sec")
    assert verify_webhook_signature(raw, sig, "wh_sec") is True
    assert verify_webhook_signature(raw, "wrong", "wh_sec") is False
    assert verify_webhook_signature(raw, sig, "") is False

    cb_sig = _sign_callback("plink_1", "BB-1", "paid", "pay_1", "key_sec")
    assert verify_payment_link_callback_signature(
        payment_link_id="plink_1",
        payment_link_reference_id="BB-1",
        payment_link_status="paid",
        payment_id="pay_1",
        signature=cb_sig,
        key_secret="key_sec",
    ) is True
    assert verify_payment_link_callback_signature(
        payment_link_id="plink_1",
        payment_link_reference_id="BB-1",
        payment_link_status="paid",
        payment_id="pay_1",
        signature="bad_sig",
        key_secret="key_sec",
    ) is False


def test_webhook_auto_confirms_and_sends_payment_then_confirmation_once(rzp_client):
    order_no = _seed_order()
    body = json.dumps({
        "event": "payment_link.paid",
        "payload": {
            "payment_link": {
                "entity": {
                    "id": "plink_test_001",
                    "reference_id": order_no,
                    "notes": {"order_number": order_no},
                }
            },
            "payment": {"entity": {"id": "pay_test_999"}},
        },
    }).encode("utf-8")

    # Missing/invalid signature rejected
    r_bad = rzp_client.post(
        "/api/v1/payments/razorpay/webhook",
        content=body,
        headers={"Content-Type": "application/json", "X-Razorpay-Signature": "invalid"},
    )
    assert r_bad.status_code == 403

    # Valid signature succeeds, marks PAID + CONFIRMED, sends payment_received FIRST then order_confirmation SECOND
    sig = _sign_webhook(body, "test_wh_secret_456")
    r_ok = rzp_client.post(
        "/api/v1/payments/razorpay/webhook",
        content=body,
        headers={
            "Content-Type": "application/json",
            "X-Razorpay-Signature": sig,
            "X-Razorpay-Event-Id": "evt_rzp_1",
        },
    )
    assert r_ok.status_code == 200
    data = r_ok.json()
    assert data["processed"] is True
    assert data["templates_sent"] == ["payment_received", "order_confirmation"]

    # Duplicate webhook delivery is cleanly ignored (no duplicate WhatsApp messages)
    r_dup = rzp_client.post(
        "/api/v1/payments/razorpay/webhook",
        content=body,
        headers={
            "Content-Type": "application/json",
            "X-Razorpay-Signature": sig,
            "X-Razorpay-Event-Id": "evt_rzp_1",
        },
    )
    assert r_dup.status_code == 200
    assert r_dup.json()["processed"] is False

    db = get_session_factory()()
    order = db.query(Order).filter_by(order_number=order_no).first()
    assert order.payment_status == "PAID"
    assert order.order_status == "CONFIRMED"
    assert order.razorpay_payment_id == "pay_test_999"

    tpl_logs = (
        db.query(MessageLog)
        .filter_by(whatsapp_number="919800111222", direction="outbound", message_type="template")
        .order_by(MessageLog.id.asc())
        .all()
    )
    names = [json.loads(l.payload_json)["template"]["name"] for l in tpl_logs]
    assert names == ["payment_received", "order_confirmation"]

    paid_params = [p["text"] for p in json.loads(tpl_logs[0].payload_json)["template"]["components"][0]["parameters"]]
    confirm_params = [p["text"] for p in json.loads(tpl_logs[1].payload_json)["template"]["components"][0]["parameters"]]
    assert paid_params == ["Riya Patel", order_no, "850"]
    assert confirm_params == ["Riya Patel", order_no, "850", "25 Dec, 3 PM – 5 PM"]
    db.close()


def test_webhook_rejects_when_secret_unset(rzp_client, monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "razorpay_webhook_secret", "")
    r = rzp_client.post("/api/v1/payments/razorpay/webhook", json={"event": "payment_link.paid"})
    assert r.status_code == 503


def test_callback_verifies_signature_and_dedupes_with_webhook(rzp_client):
    order_no = _seed_order()

    # Invalid signature -> 400 HTML
    r_bad = rzp_client.get(
        "/api/v1/payments/razorpay/callback",
        params={
            "razorpay_payment_id": "pay_cb_1",
            "razorpay_payment_link_id": "plink_test_001",
            "razorpay_payment_link_reference_id": "<script>alert(1)</script>",
            "razorpay_payment_link_status": "paid",
            "razorpay_signature": "bad",
        },
    )
    assert r_bad.status_code == 400
    assert "<script>" not in r_bad.text

    # Valid callback marks PAID + CONFIRMED and sends both templates in exact order
    cb_sig = _sign_callback("plink_test_001", order_no, "paid", "pay_cb_1", "test_key_secret_123")
    r_ok = rzp_client.get(
        "/api/v1/payments/razorpay/callback",
        params={
            "razorpay_payment_id": "pay_cb_1",
            "razorpay_payment_link_id": "plink_test_001",
            "razorpay_payment_link_reference_id": order_no,
            "razorpay_payment_link_status": "paid",
            "razorpay_signature": cb_sig,
        },
    )
    assert r_ok.status_code == 200
    assert "Order Confirmed" in r_ok.text
    assert order_no in r_ok.text

    # Subsequent webhook for same order MUST NOT re-send messages
    body = json.dumps({
        "event": "payment_link.paid",
        "payload": {
            "payment_link": {"entity": {"id": "plink_test_001", "reference_id": order_no}},
            "payment": {"entity": {"id": "pay_cb_1"}},
        },
    }).encode("utf-8")
    wh_sig = _sign_webhook(body, "test_wh_secret_456")
    r_wh = rzp_client.post(
        "/api/v1/payments/razorpay/webhook",
        content=body,
        headers={"Content-Type": "application/json", "X-Razorpay-Signature": wh_sig},
    )
    assert r_wh.status_code == 200
    assert r_wh.json()["processed"] is False

    db = get_session_factory()()
    tpl_logs = (
        db.query(MessageLog)
        .filter_by(whatsapp_number="919800111222", direction="outbound", message_type="template")
        .order_by(MessageLog.id.asc())
        .all()
    )
    assert [json.loads(l.payload_json)["template"]["name"] for l in tpl_logs] == [
        "payment_received",
        "order_confirmation",
    ]
    assert db.query(WebhookEvent).count() == 1
    db.close()


def test_cancelled_order_payment_does_not_resurrect_order(rzp_client):
    order_no = _seed_order(status="CANCELLED")
    body = json.dumps({
        "event": "payment_link.paid",
        "payload": {
            "payment_link": {"entity": {"id": "plink_test_001", "reference_id": order_no}},
            "payment": {"entity": {"id": "pay_cancel_1"}},
        },
    }).encode("utf-8")
    sig = _sign_webhook(body, "test_wh_secret_456")
    r = rzp_client.post(
        "/api/v1/payments/razorpay/webhook",
        content=body,
        headers={"Content-Type": "application/json", "X-Razorpay-Signature": sig},
    )
    assert r.status_code == 200
    assert r.json()["templates_sent"] == ["payment_received"]

    db = get_session_factory()()
    order = db.query(Order).filter_by(order_number=order_no).first()
    assert order.payment_status == "PAID"
    assert order.order_status == "CANCELLED"
    db.close()


def test_whatsapp_confirm_order_sends_razorpay_payment_link(rzp_client, monkeypatch):
    # Seed active cake
    db = get_session_factory()()
    cat = Category(name="Cakes", slug="cakes", is_active=True)
    db.add(cat)
    db.flush()
    prod = Product(product_code="CK-1", name="Truffle Cake", category_id=cat.id, is_active=True)
    db.add(prod)
    db.flush()
    var = ProductVariant(product_id=prod.id, weight="1 KG", price=900, is_available=True, is_made_to_order=True)
    db.add(var)
    db.commit()
    var_id = var.id
    db.close()

    captured_rzp: list[dict] = []

    class DummyResp:
        status_code = 200
        text = "{}"

        def json(self):
            return {"id": "plink_live_mock", "short_url": "https://rzp.io/i/mock900"}

    class DummyAsyncClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def post(self, url, json=None, auth=None):
            captured_rzp.append({"url": url, "json": json, "auth": auth})
            return DummyResp()

    monkeypatch.setattr(httpx, "AsyncClient", DummyAsyncClient)

    def send(msg_id: str, msg: dict):
        return rzp_client.post(
            "/api/v1/whatsapp/webhook",
            json={
                "entry": [{
                    "changes": [{
                        "value": {
                            "contacts": [{"profile": {"name": "Rudra"}}],
                            "messages": [{"id": msg_id, "from": "919900222333", **msg}],
                        }
                    }]
                }]
            },
        )

    assert send("wm1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert send("wm2", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_order"}}}).status_code == 200
    assert send("wm3", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": f"prod_{prod.id}"}}}).status_code == 200
    assert send("wm4", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": f"var_{var_id}"}}}).status_code == 200
    assert send("wm5", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "qty_1"}}}).status_code == 200
    assert send("wm6", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "checkout_pickup"}}}).status_code == 200
    assert send("wm7", {"type": "text", "text": {"body": "Tomorrow 5 PM"}}).status_code == 200
    assert send("wm8", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "confirm_order"}}}).status_code == 200

    assert len(captured_rzp) == 1
    assert captured_rzp[0]["url"].endswith("/payment_links")
    assert captured_rzp[0]["json"]["amount"] == 90000
    assert captured_rzp[0]["json"]["currency"] == "INR"
    assert captured_rzp[0]["auth"] == ("rzp_test_dummy", "test_key_secret_123")

    db = get_session_factory()()
    order = db.query(Order).first()
    assert order.razorpay_payment_link_id == "plink_live_mock"
    assert order.razorpay_payment_link_url == "https://rzp.io/i/mock900"
    assert order.order_status == "PENDING"
    assert order.payment_status == "PAYMENT_PENDING"

    logs = (
        db.query(MessageLog)
        .filter_by(whatsapp_number="919900222333", direction="outbound")
        .order_by(MessageLog.id.asc())
        .all()
    )
    assert logs[-1].message_type == "text"
    assert "https://rzp.io/i/mock900" in json.loads(logs[-1].payload_json)["text"]["body"]
    order_received_logs = [
        l for l in logs
        if l.message_type == "template"
        and json.loads(l.payload_json)["template"]["name"] == "order_received"
    ]
    assert len(order_received_logs) == 0
    db.close()
