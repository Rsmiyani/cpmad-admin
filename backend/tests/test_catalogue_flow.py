import json
import os
from decimal import Decimal
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.core.config import get_settings
from app.db.session import Base, get_engine, get_session_factory, reset_db_engine
from app.main import create_app
from app.models.bakery import Order, OrderItem, Product
from app.models.conversation import Conversation, MessageLog
from app.services.catalogue_importer import import_catalogue_from_json
from app.utils.pricing import (
    calculate_proportional_price,
    generate_allowed_weights,
    normalize_cake_code,
)

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
CAKES_JSON = REPO_ROOT / "assets" / "BakeBridge_Cakes.json"


@pytest.fixture(scope="module")
def cat_client(tmp_path_factory):
    db_file = tmp_path_factory.mktemp("cat_db") / "test_cat.db"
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


def _wa_event(client: TestClient, phone: str, msg_id: str, msg_body: dict):
    return client.post(
        "/api/v1/whatsapp/webhook",
        json={
            "entry": [
                {
                    "changes": [
                        {
                            "value": {
                                "contacts": [{"profile": {"name": "Catalogue Tester"}}],
                                "messages": [{"from": phone, "id": msg_id, **msg_body}],
                            }
                        }
                    ]
                }
            ]
        },
    )


def test_normalize_cake_code():
    assert normalize_cake_code("gk01") == "GK-01"
    assert normalize_cake_code("GK 1") == "GK-01"
    assert normalize_cake_code("gk-001") == "GK-01"
    assert normalize_cake_code("GK-124") == "GK-124"
    assert normalize_cake_code("TST-01") == "TST-01"
    assert normalize_cake_code("hello world") is None
    assert normalize_cake_code("GK-0") is None


def test_proportional_pricing_and_bounds():
    # GK-01: min 500g, base Rs 350 -> 10 steps up to 5 KG
    opts = generate_allowed_weights(min_weight_g=500, base_price=350)
    assert len(opts) == 10
    assert opts[0] == {"weight_g": 500, "weight": "500 GM", "price": 350.0}
    assert opts[2] == {"weight_g": 1500, "weight": "1.5 KG", "price": 1050.0}
    assert opts[-1] == {"weight_g": 5000, "weight": "5 KG", "price": 3500.0}

    # GK-39: Rs 800 total for 2 KG -> 2.5 KG = Rs 1000, 5 KG = Rs 2000
    assert calculate_proportional_price(min_weight_g=2000, base_price=800, selected_weight_g=2500) == Decimal("1000.00")
    assert calculate_proportional_price(min_weight_g=2000, base_price=800, selected_weight_g=5000) == Decimal("2000.00")

    # Below min weight rejected
    with pytest.raises(ValueError, match="Minimum weight"):
        calculate_proportional_price(min_weight_g=1000, base_price=700, selected_weight_g=500)
    # Above 5 KG rejected
    with pytest.raises(ValueError, match="Maximum weight"):
        calculate_proportional_price(min_weight_g=500, base_price=350, selected_weight_g=5500)
    # Off 500g step rejected
    with pytest.raises(ValueError, match="increments"):
        calculate_proportional_price(min_weight_g=500, base_price=350, selected_weight_g=750)


def test_json_import_idempotent_and_deduped(cat_client):
    db = get_session_factory()()
    try:
        r1 = import_catalogue_from_json(db, CAKES_JSON, activate_priced=True)
        assert r1["total_json_rows"] == 152
        assert r1["unique_codes"] == 150
        assert r1["activated"] == 150
        assert r1["missing_price_codes"] == []
        assert r1["duplicates_deduped"] == ["GK-124", "GK-89"]

        # Re-running is idempotent
        r2 = import_catalogue_from_json(db, CAKES_JSON, activate_priced=True)
        assert r2["created"] == 0
        assert db.query(Product).filter_by(is_catalogue_item=True).count() == 150

        gk89 = db.query(Product).filter_by(product_code="GK-89").first()
        assert gk89.min_weight_g == 2000 and float(gk89.base_price) == 1400.0
        gk124 = db.query(Product).filter_by(product_code="GK-124").first()
        assert gk124.min_weight_g == 3000 and float(gk124.base_price) == 2100.0
        gk39 = db.query(Product).filter_by(product_code="GK-39").first()
        assert gk39.min_weight_g == 2000 and float(gk39.base_price) == 800.0
        gk76 = db.query(Product).filter_by(product_code="GK-76").first()
        assert gk76.min_weight_g == 2000 and float(gk76.base_price) == 1500.0
        gk30 = db.query(Product).filter_by(product_code="GK-30").first()
        assert gk30.is_active is True and gk30.min_weight_g == 1500 and float(gk30.base_price) == 1300.0
    finally:
        db.close()


def test_whatsapp_catalogue_pdf_and_code_order_flow(cat_client, monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")
    monkeypatch.setattr(
        settings,
        "catalogue_pdf_url",
        "https://example.supabase.co/storage/v1/object/public/catalogue-assets/BakeBridge-Catalogue.pdf",
    )

    phone = "919666000111"
    assert _wa_event(cat_client, phone, "wamid.c1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(
        cat_client,
        phone,
        "wamid.c2",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_browse"}}},
    ).status_code == 200

    # Verify "Browse from Catalogue" appears in product list
    db = get_session_factory()()
    browse_msg = db.query(MessageLog).filter_by(whatsapp_number=phone, direction="outbound").order_by(MessageLog.id.desc()).first()
    assert "menu_catalogue" in browse_msg.payload_json
    assert "Browse from Catalogue" in browse_msg.payload_json
    db.close()

    # Tap "Browse from Catalogue" -> sends PDF document + enters ENTER_CAKE_CODE
    assert _wa_event(
        cat_client,
        phone,
        "wamid.c3",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_catalogue"}}},
    ).status_code == 200

    db = get_session_factory()()
    conv = db.query(Conversation).filter_by(whatsapp_number=phone).first()
    assert conv.state == "ENTER_CAKE_CODE"
    doc_msg = db.query(MessageLog).filter_by(whatsapp_number=phone, direction="outbound", message_type="document").first()
    assert doc_msg is not None and "BakeBridge-Catalogue.pdf" in doc_msg.payload_json
    db.close()

    # Type lowercase code without hyphen -> normalized to GK-01, sends 10 weight options
    assert _wa_event(cat_client, phone, "wamid.c4", {"type": "text", "text": {"body": "gk01"}}).status_code == 200
    db = get_session_factory()()
    conv = db.query(Conversation).filter_by(whatsapp_number=phone).first()
    assert conv.state == "SELECT_WEIGHT"
    wt_msg = db.query(MessageLog).filter_by(whatsapp_number=phone, direction="outbound").order_by(MessageLog.id.desc()).first()
    payload = json.loads(wt_msg.payload_json)
    rows = payload["interactive"]["action"]["sections"][0]["rows"]
    assert len(rows) == 10
    assert rows[0]["id"] == "wt_500"
    assert rows[-1]["id"] == "wt_5000"
    db.close()

    # Reject invalid weight (>5 KG) -> stays in SELECT_WEIGHT
    assert _wa_event(
        cat_client,
        phone,
        "wamid.c4_bad",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "wt_5500"}}},
    ).status_code == 200
    db = get_session_factory()()
    assert db.query(Conversation).filter_by(whatsapp_number=phone).first().state == "SELECT_WEIGHT"
    db.close()

    # Choose 1.5 KG (Rs 1050) x 2 = Rs 2100
    assert _wa_event(
        cat_client,
        phone,
        "wamid.c5",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "wt_1500"}}},
    ).status_code == 200
    assert _wa_event(cat_client, phone, "wamid.c6", {"type": "text", "text": {"body": "2"}}).status_code == 200
    assert _wa_event(
        cat_client,
        phone,
        "wamid.c7",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "checkout_pickup"}}},
    ).status_code == 200
    assert _wa_event(cat_client, phone, "wamid.c8", {"type": "text", "text": {"body": "Tomorrow 6 PM"}}).status_code == 200
    assert _wa_event(
        cat_client,
        phone,
        "wamid.c9",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "confirm_order"}}},
    ).status_code == 200

    db = get_session_factory()()
    order = db.query(Order).filter_by(idempotency_key=f"wa:{phone}:wamid.c9").first()
    assert order is not None
    assert float(order.final_total) == 2100.0
    oi = db.query(OrderItem).filter_by(order_id=order.id).first()
    assert oi.product_code == "GK-01"
    assert oi.selected_weight == "1.5 KG"
    assert float(oi.unit_price_snapshot) == 1050.0
    db.close()

    # Unpriced/inactive catalogue cake politely responds "price on request"
    db = get_session_factory()()
    if not db.query(Product).filter_by(product_code="GK-999").first():
        db.add(
            Product(
                product_code="GK-999",
                name="Catalogue Cake GK-999",
                is_catalogue_item=True,
                min_weight_g=1000,
                max_weight_g=5000,
                weight_step_g=500,
                base_price=None,
                is_active=False,
                needs_review=True,
            )
        )
        db.commit()
    db.close()

    phone2 = "919666000222"
    assert _wa_event(cat_client, phone2, "wamid.u1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(cat_client, phone2, "wamid.u2", {"type": "text", "text": {"body": "GK-999"}}).status_code == 200
    db = get_session_factory()()
    last_out = db.query(MessageLog).filter_by(whatsapp_number=phone2, direction="outbound").order_by(MessageLog.id.desc()).first()
    assert "price on request" in last_out.payload_json.lower()
    db.close()

    # 5 KG-only cake (GK-125) skips weight picker straight to SELECT_QUANTITY
    phone3 = "919666000333"
    assert _wa_event(cat_client, phone3, "wamid.k1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(cat_client, phone3, "wamid.k2", {"type": "text", "text": {"body": "GK-125"}}).status_code == 200
    db = get_session_factory()()
    assert db.query(Conversation).filter_by(whatsapp_number=phone3).first().state == "SELECT_QUANTITY"
    db.close()


def test_main_menu_hides_browse_products_and_delivery_uses_location(cat_client, monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    # Ensure catalogue is imported
    db = get_session_factory()()
    import_catalogue_from_json(db, CAKES_JSON, activate_priced=True)
    db.close()

    # 1. Verify "Browse Products" is NOT in Main Menu
    phone = "919777000111"
    assert _wa_event(cat_client, phone, "wamid.loc1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    db = get_session_factory()()
    menu_msg = db.query(MessageLog).filter_by(whatsapp_number=phone, direction="outbound").order_by(MessageLog.id.desc()).first()
    assert "Browse Products" not in menu_msg.payload_json
    assert "Place an Order" in menu_msg.payload_json
    db.close()

    # 2. Native WhatsApp location pin flow
    assert _wa_event(cat_client, phone, "wamid.loc2", {"type": "text", "text": {"body": "GK-01"}}).status_code == 200
    assert _wa_event(
        cat_client, phone, "wamid.loc3", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "wt_1000"}}}
    ).status_code == 200
    assert _wa_event(cat_client, phone, "wamid.loc4", {"type": "text", "text": {"body": "1"}}).status_code == 200
    assert _wa_event(
        cat_client, phone, "wamid.loc5", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "checkout_delivery"}}}
    ).status_code == 200

    db = get_session_factory()()
    req_msg = db.query(MessageLog).filter_by(whatsapp_number=phone, direction="outbound").order_by(MessageLog.id.desc()).first()
    assert "location_request_message" in req_msg.payload_json
    db.close()

    # Plain non-link text stays in COLLECT_CUSTOMER_DETAILS and re-prompts for location
    assert _wa_event(cat_client, phone, "wamid.loc_bad", {"type": "text", "text": {"body": "near the park"}}).status_code == 200
    db = get_session_factory()()
    assert db.query(Conversation).filter_by(whatsapp_number=phone).first().state == "COLLECT_CUSTOMER_DETAILS"
    db.close()

    # Share native location pin -> asks for delivery time (>= 2 hours prep lead time)
    assert _wa_event(
        cat_client,
        phone,
        "wamid.loc6",
        {
            "type": "location",
            "location": {
                "latitude": 23.0225,
                "longitude": 72.5714,
                "name": "Navrangpura Home",
                "address": "Ahmedabad, Gujarat",
            },
        },
    ).status_code == 200
    assert _wa_event(cat_client, phone, "wamid.loc6_soon", {"type": "text", "text": {"body": "in 30 min"}}).status_code == 200
    db = get_session_factory()()
    assert db.query(Conversation).filter_by(whatsapp_number=phone).first().state == "COLLECT_DELIVERY_TIME"
    db.close()

    assert _wa_event(cat_client, phone, "wamid.loc6_time", {"type": "text", "text": {"body": "Tomorrow 6 PM"}}).status_code == 200
    assert _wa_event(
        cat_client, phone, "wamid.loc7", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "confirm_order"}}}
    ).status_code == 200

    db = get_session_factory()()
    order = db.query(Order).filter_by(idempotency_key=f"wa:{phone}:wamid.loc7").first()
    assert order is not None
    assert order.fulfilment_type == "delivery"
    assert order.requested_datetime == "Tomorrow, 6 PM"
    assert "https://www.google.com/maps?q=23.0225,72.5714" in order.delivery_address
    assert "Navrangpura Home" in order.delivery_address
    db.close()

    # 3. Google Maps link pasted as text also accepted
    phone2 = "919777000222"
    assert _wa_event(cat_client, phone2, "wamid.gl1", {"type": "text", "text": {"body": "GK-125"}}).status_code == 200
    assert _wa_event(cat_client, phone2, "wamid.gl2", {"type": "text", "text": {"body": "1"}}).status_code == 200
    assert _wa_event(
        cat_client, phone2, "wamid.gl3", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "checkout_delivery"}}}
    ).status_code == 200
    assert _wa_event(
        cat_client, phone2, "wamid.gl4", {"type": "text", "text": {"body": "Here is my pin https://maps.app.goo.gl/xyz123"}}
    ).status_code == 200
    assert _wa_event(
        cat_client, phone2, "wamid.gl4_time", {"type": "text", "text": {"body": "Tomorrow 5 PM"}}
    ).status_code == 200
    assert _wa_event(
        cat_client, phone2, "wamid.gl5", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "confirm_order"}}}
    ).status_code == 200

    db = get_session_factory()()
    order2 = db.query(Order).filter_by(idempotency_key=f"wa:{phone2}:wamid.gl5").first()
    assert order2 is not None
    assert order2.delivery_address == "https://maps.app.goo.gl/xyz123"
    db.close()


def test_quantity_one_and_more_buttons_flow(cat_client, monkeypatch):
    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    db = get_session_factory()()
    import_catalogue_from_json(db, CAKES_JSON, activate_priced=True)
    db.close()

    # Path A: Tap "1" button -> immediately adds qty=1 and enters SELECT_FULFILLMENT
    p1 = "919777000333"
    assert _wa_event(cat_client, p1, "wamid.q1_a", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(cat_client, p1, "wamid.q1_b", {"type": "text", "text": {"body": "GK-125"}}).status_code == 200

    db = get_session_factory()()
    qty_prompt = db.query(MessageLog).filter_by(whatsapp_number=p1, direction="outbound").order_by(MessageLog.id.desc()).first()
    qty_payload = json.loads(qty_prompt.payload_json)
    btns = [(b["reply"]["id"], b["reply"]["title"]) for b in qty_payload["interactive"]["action"]["buttons"]]
    assert btns == [("qty_1", "1"), ("qty_more", "More")]
    db.close()

    assert _wa_event(
        cat_client,
        p1,
        "wamid.q1_c",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "qty_1"}}},
    ).status_code == 200

    db = get_session_factory()()
    conv1 = db.query(Conversation).filter_by(whatsapp_number=p1).first()
    assert conv1.state == "SELECT_FULFILLMENT"
    assert json.loads(conv1.context_json)["cart"][0]["quantity"] == 1
    db.close()

    # Path B: Tap "More" button -> asks for 2 to 50, rejects 1/51/emoji, accepts 4
    p2 = "919777000444"
    assert _wa_event(cat_client, p2, "wamid.qm_a", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(cat_client, p2, "wamid.qm_b", {"type": "text", "text": {"body": "GK-01"}}).status_code == 200
    assert _wa_event(
        cat_client,
        p2,
        "wamid.qm_c",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "wt_1000"}}},
    ).status_code == 200
    assert _wa_event(
        cat_client,
        p2,
        "wamid.qm_more",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "qty_more"}}},
    ).status_code == 200

    for idx, bad_msg in enumerate([
        {"type": "text", "text": {"body": "1"}},
        {"type": "text", "text": {"body": "51"}},
        {"type": "text", "text": {"body": "two"}},
        {"type": "sticker", "sticker": {"id": "stk_q"}},
    ]):
        assert _wa_event(cat_client, p2, f"wamid.qm_bad_{idx}", bad_msg).status_code == 200
        db = get_session_factory()()
        assert db.query(Conversation).filter_by(whatsapp_number=p2).first().state == "SELECT_QUANTITY_CUSTOM"
        db.close()

    assert _wa_event(cat_client, p2, "wamid.qm_ok", {"type": "text", "text": {"body": "4"}}).status_code == 200
    db = get_session_factory()()
    conv2 = db.query(Conversation).filter_by(whatsapp_number=p2).first()
    assert conv2.state == "SELECT_FULFILLMENT"
    assert json.loads(conv2.context_json)["cart"][0]["quantity"] == 4
    db.close()


def test_two_step_date_and_time_slot_picker_flow(cat_client, monkeypatch):
    from app.core.config import get_settings
    from app.models.conversation import Conversation, MessageLog
    from app.models.bakery import Order

    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_access_token", "")

    db = get_session_factory()()
    import_catalogue_from_json(db, CAKES_JSON, activate_priced=True)
    db.close()

    phone = "919777000555"
    assert _wa_event(cat_client, phone, "wamid.sp_1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(cat_client, phone, "wamid.sp_2", {"type": "text", "text": {"body": "GK-125"}}).status_code == 200
    assert _wa_event(
        cat_client, phone, "wamid.sp_3", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "qty_1"}}}
    ).status_code == 200
    assert _wa_event(
        cat_client, phone, "wamid.sp_4", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "checkout_pickup"}}}
    ).status_code == 200

    # Verify interactive date list has 7 days + Other Date (8 rows <= 10 max)
    db = get_session_factory()()
    date_msg = db.query(MessageLog).filter_by(whatsapp_number=phone, direction="outbound").order_by(MessageLog.id.desc()).first()
    date_payload = json.loads(date_msg.payload_json)
    assert date_payload["interactive"]["type"] == "list"
    date_rows = date_payload["interactive"]["action"]["sections"][0]["rows"]
    assert len(date_rows) == 8
    assert date_rows[-1]["id"] == "date_other"
    first_future_date_id = date_rows[1]["id"]
    db.close()

    # Tap Other Date -> type "5 Jan" -> shows 7 two-hour slots + Change Date (8 rows)
    assert _wa_event(
        cat_client, phone, "wamid.sp_5", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "date_other"}}}
    ).status_code == 200
    assert _wa_event(cat_client, phone, "wamid.sp_6", {"type": "text", "text": {"body": "5 Jan"}}).status_code == 200

    db = get_session_factory()()
    slot_msg = db.query(MessageLog).filter_by(whatsapp_number=phone, direction="outbound").order_by(MessageLog.id.desc()).first()
    slot_payload = json.loads(slot_msg.payload_json)
    slot_rows = slot_payload["interactive"]["action"]["sections"][0]["rows"]
    assert len(slot_rows) == 8
    assert slot_rows[0]["id"] == "slot_09_11"
    assert slot_rows[6]["id"] == "slot_21_22"
    assert slot_rows[-1]["id"] == "change_date"
    db.close()

    # Tap Change Date -> pick Tomorrow -> pick 3 PM - 5 PM -> order summary
    assert _wa_event(
        cat_client, phone, "wamid.sp_7", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "change_date"}}}
    ).status_code == 200
    assert _wa_event(
        cat_client, phone, "wamid.sp_8", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": first_future_date_id}}}
    ).status_code == 200
    assert _wa_event(
        cat_client, phone, "wamid.sp_9", {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "slot_15_17"}}}
    ).status_code == 200

    db = get_session_factory()()
    conv = db.query(Conversation).filter_by(whatsapp_number=phone).first()
    assert conv.state == "AWAITING_CONFIRMATION"
    ctx = json.loads(conv.context_json)
    assert "3 PM – 5 PM" in ctx["requested_datetime"]
    assert "selected_date" not in ctx
    assert "awaiting_other_date" not in ctx
    db.close()

    assert _wa_event(
        cat_client, phone, "wamid.sp_10", {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "confirm_order"}}}
    ).status_code == 200

    db = get_session_factory()()
    order = db.query(Order).filter(Order.idempotency_key.like(f"wa:{phone}:%")).first()
    assert order is not None
    assert "3 PM – 5 PM" in order.requested_datetime
    db.close()
