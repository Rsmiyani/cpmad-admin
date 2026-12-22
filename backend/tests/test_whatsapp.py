import hashlib
import hmac
import json
import os
import pytest
from fastapi.testclient import TestClient

from app.core.config import get_settings
from app.db.session import Base, get_engine, get_session_factory, reset_db_engine
from app.main import create_app
from app.models.bakery import Order, OrderItem, ProductVariant
from app.models.conversation import Conversation, MessageLog
from app.models.custom_cake import CustomCakeRequest
from app.services.product_service import ProductService


@pytest.fixture(scope="module")
def wa_client(tmp_path_factory):
    db_file = tmp_path_factory.mktemp("wa_db") / "test_wa.db"
    prev_db = os.environ.get("DATABASE_URL")
    os.environ["DATABASE_URL"] = f"sqlite:///{db_file.as_posix()}"
    get_settings.cache_clear()
    reset_db_engine()
    Base.metadata.create_all(bind=get_engine())
    app = create_app()
    with TestClient(app) as c:
        yield c
    reset_db_engine()
    if prev_db is None:
        os.environ.pop("DATABASE_URL", None)
    else:
        os.environ["DATABASE_URL"] = prev_db
    get_settings.cache_clear()


def _send_wa_event(client: TestClient, phone: str, msg_id: str, msg_body: dict, name: str = "Test Customer"):
    return client.post(
        "/api/v1/whatsapp/webhook",
        json={
            "entry": [
                {
                    "changes": [
                        {
                            "value": {
                                "contacts": [{"profile": {"name": name}}],
                                "messages": [{"from": phone, "id": msg_id, **msg_body}],
                            }
                        }
                    ]
                }
            ]
        },
    )


def _get_or_create_product(code: str, name: str, variants: list[dict]):
    db = get_session_factory()()
    try:
        ps = ProductService(db)
        prod = ps.get_by_code(code)
        if not prod:
            prod = ps.create_product(
                product_code=code,
                name=name,
                is_active=True,
                needs_review=False,
                variants=variants,
            )
        return prod.id, [(v.id, v.weight, float(v.price)) for v in prod.variants]
    finally:
        db.close()


def test_whatsapp_webhook_verify_success(wa_client):
    settings = get_settings()
    resp = wa_client.get(
        "/api/v1/whatsapp/webhook",
        params={
            "hub.mode": "subscribe",
            "hub.verify_token": settings.whatsapp_verify_token,
            "hub.challenge": "123456",
        },
    )
    assert resp.status_code == 200
    assert resp.text == "123456"


def test_whatsapp_webhook_verify_invalid_token(wa_client):
    resp = wa_client.get(
        "/api/v1/whatsapp/webhook",
        params={
            "hub.mode": "subscribe",
            "hub.verify_token": "wrong_token",
            "hub.challenge": "123456",
        },
    )
    assert resp.status_code == 403


def test_whatsapp_webhook_signature_validation(wa_client, monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "test_secret")
    body = json.dumps({"entry": []}).encode("utf-8")

    resp_bad = wa_client.post(
        "/api/v1/whatsapp/webhook",
        content=body,
        headers={"X-Hub-Signature-256": "sha256=invalid"},
    )
    assert resp_bad.status_code == 403

    sig = hmac.new(b"test_secret", body, hashlib.sha256).hexdigest()
    resp_good = wa_client.post(
        "/api/v1/whatsapp/webhook",
        content=body,
        headers={"X-Hub-Signature-256": f"sha256={sig}"},
    )
    assert resp_good.status_code == 200


def test_whatsapp_multi_variant_cart_and_order_persistence(wa_client, monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    prod_id, variants = _get_or_create_product(
        "GK-MULTI-01",
        "Belgian Truffle",
        [
            {"weight": "500 GM", "price": 500.0},
            {"weight": "1 KG", "price": 950.0},
        ],
    )
    one_kg_id = next(vid for vid, w, _ in variants if w == "1 KG")
    phone = "919876543210"

    assert _send_wa_event(wa_client, phone, "wamid.m1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.m1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.m2", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_browse"}}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.m3", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": f"prod_{prod_id}"}}}).status_code == 200

    db = get_session_factory()()
    conv = db.query(Conversation).filter(Conversation.whatsapp_number == phone).first()
    assert conv.state == "SELECT_VARIANT"
    db.close()

    assert _send_wa_event(wa_client, phone, "wamid.m4", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": f"var_{one_kg_id}"}}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.m5", {"type": "text", "text": {"body": "2"}}).status_code == 200

    db = get_session_factory()()
    conv = db.query(Conversation).filter(Conversation.whatsapp_number == phone).first()
    cart = json.loads(conv.context_json)["cart"]
    assert cart[0]["variant_id"] == one_kg_id
    assert cart[0]["weight"] == "1 KG"
    assert cart[0]["quantity"] == 2
    assert db.query(MessageLog).filter(MessageLog.whatsapp_message_id == "wamid.m1").count() == 1
    db.close()

    assert _send_wa_event(wa_client, phone, "wamid.m6", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "checkout_pickup"}}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.m7", {"type": "text", "text": {"body": "Tomorrow 5 PM"}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.m8", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "confirm_order"}}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.m8", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "confirm_order"}}}).status_code == 200

    db = get_session_factory()()
    orders = db.query(Order).filter(Order.idempotency_key == f"wa:{phone}:wamid.m8").all()
    assert len(orders) == 1
    assert float(orders[0].final_total) == 1900.0
    assert orders[0].total_quantity == 2
    order_items = db.query(OrderItem).filter(OrderItem.order_id == orders[0].id).all()
    assert len(order_items) == 1
    assert order_items[0].selected_weight == "1 KG"
    assert float(order_items[0].unit_price_snapshot) == 950.0
    outbound_received = [
        log
        for log in db.query(MessageLog)
        .filter(MessageLog.whatsapp_number == phone, MessageLog.direction == "outbound", MessageLog.message_type == "template")
        .all()
        if json.loads(log.payload_json).get("template", {}).get("name") == "order_received"
    ]
    assert len(outbound_received) == 1
    tpl_payload = json.loads(outbound_received[0].payload_json)["template"]
    assert tpl_payload["language"]["code"] == "en"
    tpl_params = [p["text"] for p in tpl_payload["components"][0]["parameters"]]
    assert tpl_params[1] == orders[0].order_number
    assert tpl_params[2] == "1900"
    db.close()


def test_whatsapp_stock_validation_blocks_over_order(wa_client, monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    prod_id, variants = _get_or_create_product(
        "GK-STOCK-01",
        "Limited Pastry",
        [{"weight": "500 GM", "price": 400.0, "is_made_to_order": False, "stock_quantity": 2}],
    )
    vid = variants[0][0]
    phone = "919900001122"

    assert _send_wa_event(wa_client, phone, "wamid.s1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.s2", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_browse"}}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.s3", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": f"prod_{prod_id}"}}}).status_code == 200
    assert _send_wa_event(wa_client, phone, "wamid.s4", {"type": "text", "text": {"body": "5"}}).status_code == 200

    db = get_session_factory()()
    conv = db.query(Conversation).filter(Conversation.whatsapp_number == phone).first()
    assert conv.state == "SELECT_QUANTITY"
    assert "cart" not in json.loads(conv.context_json)
    v = db.query(ProductVariant).filter(ProductVariant.id == vid).first()
    assert v.stock_quantity == 2
    db.close()


def test_internal_endpoints_require_api_key(wa_client, monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    db = get_session_factory()()
    req = db.query(CustomCakeRequest).filter(CustomCakeRequest.request_code == "BB-CUSTOM-AUTH1").first()
    if not req:
        db.add(CustomCakeRequest(request_code="BB-CUSTOM-AUTH1", whatsapp_number="919111222333", status="QUOTE_PENDING"))
        db.commit()
    db.close()

    status_payload = {"whatsapp_number": "919111222333", "order_id": "BB1001", "new_status": "PREPARING"}
    quote_payload = {"request_code": "BB-CUSTOM-AUTH1", "quoted_price": 1500.0, "cake_summary": "2 KG Chocolate"}

    monkeypatch.setattr(settings, "internal_api_key", "")
    assert wa_client.post("/api/v1/whatsapp/internal/order-status-changed", json=status_payload).status_code == 503
    assert wa_client.post("/api/v1/whatsapp/internal/quotation-created", json=quote_payload).status_code == 503

    monkeypatch.setattr(settings, "internal_api_key", "super-secret-test-key")
    assert wa_client.post("/api/v1/whatsapp/internal/order-status-changed", json=status_payload).status_code == 401
    assert wa_client.post(
        "/api/v1/whatsapp/internal/order-status-changed",
        json=status_payload,
        headers={"X-Internal-API-Key": "wrong-key"},
    ).status_code == 401
    assert wa_client.post(
        "/api/v1/whatsapp/internal/quotation-created",
        json=quote_payload,
        headers={"X-Internal-API-Key": "wrong-key"},
    ).status_code == 401

    assert wa_client.post(
        "/api/v1/whatsapp/internal/order-status-changed",
        json=status_payload,
        headers={"X-Internal-API-Key": "super-secret-test-key"},
    ).status_code == 200
    assert wa_client.post(
        "/api/v1/whatsapp/internal/quotation-created",
        json=quote_payload,
        headers={"X-Internal-API-Key": "super-secret-test-key"},
    ).status_code == 200


def test_stale_replayed_meta_message_is_ignored_and_acked(wa_client, monkeypatch):
    import time

    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    prod_id, _ = _get_or_create_product(
        "GK-STALE-01",
        "Stale Test Cake",
        [{"weight": "500 GM", "price": 500.0}, {"weight": "1 KG", "price": 900.0}],
    )
    phone = "919555000111"
    now_ts = int(time.time())

    assert _send_wa_event(
        wa_client, phone, "wamid.st1", {"type": "text", "timestamp": str(now_ts - 5), "text": {"body": "Hi"}}
    ).status_code == 200
    assert _send_wa_event(
        wa_client,
        phone,
        "wamid.st2",
        {"type": "interactive", "timestamp": str(now_ts - 3), "interactive": {"type": "list_reply", "list_reply": {"id": "menu_browse"}}},
    ).status_code == 200
    assert _send_wa_event(
        wa_client,
        phone,
        "wamid.st3",
        {"type": "interactive", "timestamp": str(now_ts - 1), "interactive": {"type": "list_reply", "list_reply": {"id": f"prod_{prod_id}"}}},
    ).status_code == 200

    db = get_session_factory()()
    outbound_before = db.query(MessageLog).filter(MessageLog.whatsapp_number == phone, MessageLog.direction == "outbound").count()
    db.close()

    # Replay a 23.5-hour-old "menu" webhook from yesterday
    stale_ts = str(now_ts - 84600)
    resp = _send_wa_event(
        wa_client, phone, "wamid.st_old", {"type": "text", "timestamp": stale_ts, "text": {"body": "menu"}}
    )
    assert resp.status_code == 200

    db = get_session_factory()()
    conv = db.query(Conversation).filter(Conversation.whatsapp_number == phone).first()
    assert conv.state == "SELECT_VARIANT"
    stale_log = db.query(MessageLog).filter(MessageLog.whatsapp_message_id == "wamid.st_old").first()
    assert stale_log is not None and stale_log.status == "stale_ignored"
    outbound_after = db.query(MessageLog).filter(MessageLog.whatsapp_number == phone, MessageLog.direction == "outbound").count()
    assert outbound_after == outbound_before
    db.close()


def test_out_of_order_message_is_ignored(wa_client, monkeypatch):
    import time

    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    phone = "919555000222"
    now_ts = int(time.time())

    assert _send_wa_event(
        wa_client, phone, "wamid.oo1", {"type": "text", "timestamp": str(now_ts), "text": {"body": "Hi"}}
    ).status_code == 200
    assert _send_wa_event(
        wa_client,
        phone,
        "wamid.oo2",
        {"type": "interactive", "timestamp": str(now_ts), "interactive": {"type": "list_reply", "list_reply": {"id": "menu_browse"}}},
    ).status_code == 200

    # Message from 60 seconds ago arrives late (within 5 min freshness window, but older than latest)
    resp = _send_wa_event(
        wa_client, phone, "wamid.oo_late", {"type": "text", "timestamp": str(now_ts - 60), "text": {"body": "menu"}}
    )
    assert resp.status_code == 200

    db = get_session_factory()()
    conv = db.query(Conversation).filter(Conversation.whatsapp_number == phone).first()
    assert conv.state == "BROWSE_PRODUCTS"
    late_log = db.query(MessageLog).filter(MessageLog.whatsapp_message_id == "wamid.oo_late").first()
    assert late_log is not None and late_log.status == "out_of_order_ignored"
    db.close()


def test_stale_button_preserves_state_and_reaction_is_silent(wa_client, monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    prod_id, _ = _get_or_create_product(
        "GK-BTN-01",
        "Button Guard Cake",
        [{"weight": "500 GM", "price": 500.0}, {"weight": "1 KG", "price": 900.0}],
    )
    phone = "919555000333"

    assert _send_wa_event(wa_client, phone, "wamid.bg1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _send_wa_event(
        wa_client, phone, "wamid.bg2", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_browse"}}}
    ).status_code == 200
    # Malformed product ID must return 200 cleanly without crashing
    assert _send_wa_event(
        wa_client, phone, "wamid.bg_bad", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "prod_abc"}}}
    ).status_code == 200
    assert _send_wa_event(
        wa_client, phone, "wamid.bg3", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": f"prod_{prod_id}"}}}
    ).status_code == 200

    # Tap an expired product button while in SELECT_VARIANT -> must NOT reset to MAIN_MENU
    assert _send_wa_event(
        wa_client, phone, "wamid.bg_stale", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": f"prod_{prod_id}"}}}
    ).status_code == 200

    db = get_session_factory()()
    conv = db.query(Conversation).filter(Conversation.whatsapp_number == phone).first()
    assert conv.state == "SELECT_VARIANT"
    last_out = db.query(MessageLog).filter(MessageLog.whatsapp_number == phone, MessageLog.direction == "outbound").order_by(MessageLog.id.desc()).first()
    assert "expired" in last_out.payload_json.lower()
    count_before_reaction = db.query(MessageLog).filter(MessageLog.whatsapp_number == phone, MessageLog.direction == "outbound").count()
    db.close()

    # Reaction webhook must be ignored silently
    assert _send_wa_event(
        wa_client, phone, "wamid.bg_react", {"type": "reaction", "reaction": {"emoji": "👍"}}
    ).status_code == 200
    db = get_session_factory()()
    assert db.query(MessageLog).filter(MessageLog.whatsapp_number == phone, MessageLog.direction == "outbound").count() == count_before_reaction
    db.close()


def test_batched_messages_sorted_chronologically_and_main_menu_text_no_spam(wa_client, monkeypatch):
    import time

    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    phone = "919555000444"
    now_ts = int(time.time())

    # Send second event BEFORE first event inside one webhook batch
    resp = wa_client.post(
        "/api/v1/whatsapp/webhook",
        json={
            "entry": [
                {
                    "changes": [
                        {
                            "value": {
                                "contacts": [{"profile": {"name": "Batch Tester"}}],
                                "messages": [
                                    {
                                        "from": phone,
                                        "id": "wamid.bt2",
                                        "timestamp": str(now_ts),
                                        "type": "interactive",
                                        "interactive": {"type": "list_reply", "list_reply": {"id": "menu_browse"}},
                                    },
                                    {
                                        "from": phone,
                                        "id": "wamid.bt1",
                                        "timestamp": str(now_ts - 1),
                                        "type": "text",
                                        "text": {"body": "Hi"},
                                    },
                                ],
                            }
                        }
                    ]
                }
            ]
        },
    )
    assert resp.status_code == 200
    db = get_session_factory()()
    conv = db.query(Conversation).filter(Conversation.whatsapp_number == phone).first()
    assert conv.state == "BROWSE_PRODUCTS"
    db.close()

    # Unknown text in MAIN_MENU replies with short text instead of another full Welcome list
    phone2 = "919555000555"
    assert _send_wa_event(wa_client, phone2, "wamid.mm1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _send_wa_event(wa_client, phone2, "wamid.mm2", {"type": "text", "text": {"body": "random text"}}).status_code == 200
    db = get_session_factory()()
    outs = db.query(MessageLog).filter(MessageLog.whatsapp_number == phone2, MessageLog.direction == "outbound").order_by(MessageLog.id.asc()).all()
    assert len(outs) == 2
    assert outs[0].message_type == "interactive"
    assert outs[1].message_type == "text"
    db.close()


def test_greetings_and_emojis_do_not_reset_active_flows(wa_client, monkeypatch):
    from app.models.custom_cake import SupportTicket

    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    def _last_out(phone: str) -> MessageLog:
        db = get_session_factory()()
        try:
            return (
                db.query(MessageLog)
                .filter_by(whatsapp_number=phone, direction="outbound")
                .order_by(MessageLog.id.desc())
                .first()
            )
        finally:
            db.close()

    # Edge case 1: Track My Order -> "Hi", text emoji, sticker emoji all stay in ORDER_TRACKING
    p_track = "919444000111"
    assert _send_wa_event(wa_client, p_track, "wamid.tr0", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _send_wa_event(
        wa_client, p_track, "wamid.tr1", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_track"}}}
    ).status_code == 200

    for idx, body in enumerate([
        {"type": "text", "text": {"body": "Hi"}},
        {"type": "text", "text": {"body": "😊"}},
        {"type": "sticker", "sticker": {"id": "stk_1"}},
    ]):
        assert _send_wa_event(wa_client, p_track, f"wamid.tr_bad_{idx}", body).status_code == 200
        out = _last_out(p_track).payload_json
        assert "Welcome to BakeBridge" not in out
        assert "valid Order ID" in out
        db = get_session_factory()()
        assert db.query(Conversation).filter_by(whatsapp_number=p_track).first().state == "ORDER_TRACKING"
        db.close()

    # Explicit "menu" still resets back to Welcome menu
    assert _send_wa_event(wa_client, p_track, "wamid.tr_menu", {"type": "text", "text": {"body": "menu"}}).status_code == 200
    assert "Welcome to BakeBridge" in _last_out(p_track).payload_json

    # Edge case 2: SELECT_FULFILLMENT -> text emoji, sticker, "Hi" keep cart and state intact
    prod_id, _ = _get_or_create_product(
        "GK-EMOJI-01",
        "Emoji Guard Cake",
        [{"weight": "500 GM", "price": 500.0}],
    )
    p_cart = "919444000222"
    assert _send_wa_event(wa_client, p_cart, "wamid.em0", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _send_wa_event(
        wa_client, p_cart, "wamid.em1", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_order"}}}
    ).status_code == 200
    assert _send_wa_event(
        wa_client, p_cart, "wamid.em2", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": f"prod_{prod_id}"}}}
    ).status_code == 200
    assert _send_wa_event(wa_client, p_cart, "wamid.em3", {"type": "text", "text": {"body": "1"}}).status_code == 200

    for idx, body in enumerate([
        {"type": "text", "text": {"body": "👍"}},
        {"type": "sticker", "sticker": {"id": "stk_2"}},
        {"type": "text", "text": {"body": "Hi"}},
    ]):
        assert _send_wa_event(wa_client, p_cart, f"wamid.em_bad_{idx}", body).status_code == 200
        out = _last_out(p_cart).payload_json
        assert "Welcome to BakeBridge" not in out
        assert "Add More" in out
        db = get_session_factory()()
        conv = db.query(Conversation).filter_by(whatsapp_number=p_cart).first()
        assert conv.state == "SELECT_FULFILLMENT"
        assert len(json.loads(conv.context_json)["cart"]) == 1
        db.close()

    # Edge case 3: Contact Support -> "Hi" & emoji stay in HUMAN_SUPPORT without bogus tickets
    p_sup = "919444000333"
    assert _send_wa_event(wa_client, p_sup, "wamid.sp0", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _send_wa_event(
        wa_client, p_sup, "wamid.sp1", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_support"}}}
    ).status_code == 200

    for idx, body in enumerate([
        {"type": "text", "text": {"body": "Hi"}},
        {"type": "text", "text": {"body": "🙏"}},
        {"type": "sticker", "sticker": {"id": "stk_3"}},
    ]):
        assert _send_wa_event(wa_client, p_sup, f"wamid.sp_bad_{idx}", body).status_code == 200
        out = _last_out(p_sup).payload_json
        assert "Welcome to BakeBridge" not in out
        assert "describe your issue" in out.lower()
        db = get_session_factory()()
        conv = db.query(Conversation).filter_by(whatsapp_number=p_sup).first()
        assert conv.state == "HUMAN_SUPPORT"
        assert conv.human_handoff is False
        assert db.query(SupportTicket).filter_by(whatsapp_number=p_sup).count() == 0
        db.close()

    # Real issue description creates the ticket and enables human_handoff
    assert _send_wa_event(
        wa_client, p_sup, "wamid.sp_real", {"type": "text", "text": {"body": "My delivery for BB1001 is delayed"}}
    ).status_code == 200
    db = get_session_factory()()
    assert db.query(Conversation).filter_by(whatsapp_number=p_sup).first().human_handoff is True
    assert db.query(SupportTicket).filter_by(whatsapp_number=p_sup).count() == 1
    db.close()
