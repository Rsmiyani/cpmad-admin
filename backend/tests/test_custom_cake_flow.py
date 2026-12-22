from io import BytesIO
import json
import os

from fastapi.testclient import TestClient
from PIL import Image
import pytest

from app.core.config import get_settings
from app.db.session import Base, get_engine, get_session_factory, reset_db_engine
from app.main import create_app
from app.models.conversation import Conversation, MessageLog
from app.models.custom_cake import CustomCakeImage, CustomCakeRequest
from app.services.media_service import MediaService
from app.services.supabase_storage import SupabaseStorageService


def _make_png_bytes(color: tuple[int, int, int] = (255, 138, 0)) -> bytes:
    buf = BytesIO()
    Image.new("RGB", (32, 32), color=color).save(buf, format="PNG")
    return buf.getvalue()


@pytest.fixture(scope="module")
def cc_client(tmp_path_factory):
    db_file = tmp_path_factory.mktemp("cc_db") / "test_cc.db"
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


@pytest.fixture(autouse=True)
def _mock_media_and_storage(monkeypatch):
    png_bytes = _make_png_bytes()
    upload_counter = {"n": 0}

    async def fake_download(self, media_id: str) -> bytes:
        return png_bytes

    async def fake_upload(self, data: bytes, mime_type: str, extension: str) -> str:
        upload_counter["n"] += 1
        return f"requests/test-{upload_counter['n']}.{extension}"

    settings = get_settings()
    monkeypatch.setattr(settings, "whatsapp_app_secret", "")
    monkeypatch.setattr(settings, "whatsapp_access_token", "")
    monkeypatch.setattr(MediaService, "download_whatsapp_media", fake_download)
    monkeypatch.setattr(SupabaseStorageService, "upload_custom_cake_image", fake_upload)


def _wa_event(client: TestClient, phone: str, msg_id: str, msg_body: dict):
    return client.post(
        "/api/v1/whatsapp/webhook",
        json={
            "entry": [
                {
                    "changes": [
                        {
                            "value": {
                                "contacts": [{"profile": {"name": "Custom Tester"}}],
                                "messages": [{"from": phone, "id": msg_id, **msg_body}],
                            }
                        }
                    ]
                }
            ]
        },
    )


def _last_outbound(phone: str) -> MessageLog:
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


def test_custom_cake_full_in_chat_delivery_pin_flow_and_quotation(cc_client, monkeypatch):
    phone = "919888000111"

    assert _wa_event(cc_client, phone, "wamid.cc1", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc2",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_custom"}}},
    ).status_code == 200

    # Reject text when no image uploaded yet
    assert _wa_event(cc_client, phone, "wamid.cc_txt", {"type": "text", "text": {"body": "chocolate"}}).status_code == 200
    assert "photo" in _last_outbound(phone).payload_json.lower()

    # Upload photo 1 with caption -> must NOT send external form URL
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_img1",
        {"type": "image", "image": {"id": "media_1", "caption": "Pink floral topper with pearls"}},
    ).status_code == 200
    out1 = _last_outbound(phone)
    assert "localhost" not in out1.payload_json
    assert "/custom-cake/" not in out1.payload_json
    assert "cc_done_images" in out1.payload_json
    assert "Pink floral topper" in out1.payload_json

    # Upload photo 2 without caption
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_img2",
        {"type": "image", "image": {"id": "media_2"}},
    ).status_code == 200
    out2 = _last_outbound(phone)
    assert "2/3" in out2.payload_json

    # Tap Done Uploading -> sends 10-row weight list (500 GM to 5 KG)
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_done",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "cc_done_images"}}},
    ).status_code == 200
    wt_payload = json.loads(_last_outbound(phone).payload_json)
    wt_rows = wt_payload["interactive"]["action"]["sections"][0]["rows"]
    assert len(wt_rows) == 10
    assert wt_rows[0]["id"] == "cc_wt_500"
    assert wt_rows[0]["title"] == "500 GM"
    assert wt_rows[-1]["id"] == "cc_wt_5000"
    assert wt_rows[-1]["title"] == "5 KG"

    # Pick 1.5 KG -> sends 7-row flavour list
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_wt",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "cc_wt_1500"}}},
    ).status_code == 200
    flv_payload = json.loads(_last_outbound(phone).payload_json)
    flv_rows = flv_payload["interactive"]["action"]["sections"][0]["rows"]
    flv_titles = [r["title"] for r in flv_rows]
    assert flv_titles == [
        "Chocolate Truffle",
        "Butterscotch",
        "Red Velvet",
        "Pineapple",
        "Vanilla",
        "Black Forest",
        "Other",
    ]

    # Pick Red Velvet -> prompts for occasion/message/date with skip hint
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_flv",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "cc_flv_red_velvet"}}},
    ).status_code == 200
    assert "skip" in _last_outbound(phone).payload_json.lower()

    # Send details -> asks Pickup or Home Delivery
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_det",
        {"type": "text", "text": {"body": "Birthday, 'Happy Birthday Riya', 25 Dec, Round, eggless"}},
    ).status_code == 200
    fulfil_out = _last_outbound(phone).payload_json
    assert "cc_fulfil_pickup" in fulfil_out
    assert "cc_fulfil_delivery" in fulfil_out

    # Choose Home Delivery -> sends native location_request_message
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_del",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "cc_fulfil_delivery"}}},
    ).status_code == 200
    assert "location_request_message" in _last_outbound(phone).payload_json

    # Plain non-link text stays in CUSTOM_CAKE_FULFILMENT_DETAILS
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_badloc",
        {"type": "text", "text": {"body": "near city mall"}},
    ).status_code == 200
    db = get_session_factory()()
    assert db.query(Conversation).filter_by(whatsapp_number=phone).first().state == "CUSTOM_CAKE_FULFILMENT_DETAILS"
    db.close()

    # Native WhatsApp location pin -> asks delivery time (>= 2 hrs) -> summary with Submit Request / Cancel
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_pin",
        {
            "type": "location",
            "location": {
                "latitude": 23.0301,
                "longitude": 72.5802,
                "name": "CG Road Flat",
                "address": "Ahmedabad",
            },
        },
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_pin_soon",
        {"type": "text", "text": {"body": "asap"}},
    ).status_code == 200
    db = get_session_factory()()
    assert db.query(Conversation).filter_by(whatsapp_number=phone).first().state == "CUSTOM_CAKE_DELIVERY_TIME"
    db.close()

    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_pin_time",
        {"type": "text", "text": {"body": "Tomorrow 6 PM"}},
    ).status_code == 200
    summary_out = _last_outbound(phone).payload_json
    assert "cc_submit" in summary_out
    assert "1.5 KG" in summary_out
    assert "Red Velvet" in summary_out
    assert "Tomorrow, 6 PM" in summary_out
    assert "https://www.google.com/maps?q=23.0301,72.5802" in summary_out

    # Submit request -> QUOTE_PENDING saved with both images + caption + notes + maps link
    assert _wa_event(
        cc_client,
        phone,
        "wamid.cc_sub",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "cc_submit"}}},
    ).status_code == 200

    db = get_session_factory()()
    conv = db.query(Conversation).filter_by(whatsapp_number=phone).first()
    assert conv.state == "MAIN_MENU"
    req = db.query(CustomCakeRequest).filter_by(whatsapp_number=phone).first()
    assert req is not None
    assert req.status == "QUOTE_PENDING"
    assert req.weight == "1.5 KG"
    assert req.flavour == "Red Velvet"
    assert req.fulfilment_type == "delivery"
    assert "Pink floral topper with pearls" in req.special_instructions
    assert "Happy Birthday Riya" in req.special_instructions
    assert "https://www.google.com/maps?q=23.0301,72.5802" in req.special_instructions
    assert db.query(CustomCakeImage).filter_by(request_id=req.id).count() == 2
    req_code = req.request_code
    db.close()

    # Existing quotation-created internal endpoint integrates seamlessly
    monkeypatch.setattr(get_settings(), "internal_api_key", "cc-test-key")
    resp = cc_client.post(
        "/api/v1/whatsapp/internal/quotation-created",
        json={"request_code": req_code, "quoted_price": 2400.0, "cake_summary": "1.5 KG Red Velvet Custom"},
        headers={"X-Internal-API-Key": "cc-test-key"},
    )
    assert resp.status_code == 200
    db = get_session_factory()()
    assert db.query(CustomCakeRequest).filter_by(request_code=req_code).first().status == "AWAITING_CUSTOMER_APPROVAL"
    assert db.query(Conversation).filter_by(whatsapp_number=phone).first().state == "CUSTOM_CAKE_APPROVAL_PENDING"
    db.close()


def test_custom_cake_three_photos_auto_advance_other_skip_and_pickup(cc_client):
    phone = "919888000222"

    assert _wa_event(cc_client, phone, "wamid.p0", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.p1",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_custom"}}},
    ).status_code == 200

    for idx in (1, 2, 3):
        body = {"type": "image", "image": {"id": f"m_{idx}"}}
        if idx == 1:
            body["image"]["caption"] = "Two tier pastel theme"
        assert _wa_event(cc_client, phone, f"wamid.p_img{idx}", body).status_code == 200

    # Third image automatically advances to weight list
    db = get_session_factory()()
    assert db.query(Conversation).filter_by(whatsapp_number=phone).first().state == "CUSTOM_CAKE_WEIGHT"
    db.close()

    assert _wa_event(
        cc_client,
        phone,
        "wamid.p_wt",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "cc_wt_3000"}}},
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.p_flv",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "cc_flv_other"}}},
    ).status_code == 200
    assert "other" in _last_outbound(phone).payload_json.lower()

    # Reply "skip" for optional notes -> photo caption must still be preserved
    assert _wa_event(cc_client, phone, "wamid.p_skip", {"type": "text", "text": {"body": "skip"}}).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.p_pick",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "cc_fulfil_pickup"}}},
    ).status_code == 200
    assert _wa_event(cc_client, phone, "wamid.p_time", {"type": "text", "text": {"body": "28 Dec, 4 PM"}}).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.p_sub",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "cc_submit"}}},
    ).status_code == 200

    db = get_session_factory()()
    req = db.query(CustomCakeRequest).filter_by(whatsapp_number=phone).first()
    assert req is not None
    assert req.status == "QUOTE_PENDING"
    assert req.weight == "3 KG"
    assert req.flavour == "Other"
    assert req.fulfilment_type == "pickup"
    assert req.required_date == "28 Dec, 4 PM"
    assert "Two tier pastel theme" in req.special_instructions
    assert "Customer notes:" not in req.special_instructions
    assert db.query(CustomCakeImage).filter_by(request_id=req.id).count() == 3
    db.close()


def test_custom_cake_cancel_marks_draft_cancelled(cc_client):
    phone = "919888000333"

    assert _wa_event(cc_client, phone, "wamid.x0", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.x1",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_custom"}}},
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.x2",
        {"type": "image", "image": {"id": "mx_1"}},
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.x3",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "cancel_flow"}}},
    ).status_code == 200

    db = get_session_factory()()
    assert db.query(Conversation).filter_by(whatsapp_number=phone).first().state == "MAIN_MENU"
    req = db.query(CustomCakeRequest).filter_by(whatsapp_number=phone).first()
    assert req is not None and req.status == "CANCELLED"
    db.close()


def test_custom_cake_long_notes_and_maps_link_fallback(cc_client):
    phone = "919888000444"
    long_note = "Eggless fondant theme with golden stars. " * 20  # > 800 chars

    assert _wa_event(cc_client, phone, "wamid.l0", {"type": "text", "text": {"body": "Hi"}}).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.l1",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "menu_custom"}}},
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.l2",
        {"type": "image", "image": {"id": "ml_1"}},
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.l3",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "cc_done_images"}}},
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.l4",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "cc_wt_2000"}}},
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.l5",
        {"type": "interactive", "interactive": {"type": "list_reply", "list_reply": {"id": "cc_flv_butterscotch"}}},
    ).status_code == 200
    assert _wa_event(cc_client, phone, "wamid.l6", {"type": "text", "text": {"body": long_note}}).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.l7",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "cc_fulfil_delivery"}}},
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.l8",
        {"type": "text", "text": {"body": "Drop here: https://maps.app.goo.gl/custom123"}},
    ).status_code == 200
    assert _wa_event(
        cc_client,
        phone,
        "wamid.l8_time",
        {"type": "text", "text": {"body": "Tomorrow 7 PM"}},
    ).status_code == 200

    summary_payload = json.loads(_last_outbound(phone).payload_json)
    assert len(summary_payload["interactive"]["body"]["text"]) <= 1024

    assert _wa_event(
        cc_client,
        phone,
        "wamid.l9",
        {"type": "interactive", "interactive": {"type": "button_reply", "button_reply": {"id": "cc_submit"}}},
    ).status_code == 200

    db = get_session_factory()()
    req = db.query(CustomCakeRequest).filter_by(whatsapp_number=phone).first()
    assert req is not None
    assert req.status == "QUOTE_PENDING"
    assert long_note.strip() in req.special_instructions
    assert "https://maps.app.goo.gl/custom123" in req.special_instructions
    db.close()
