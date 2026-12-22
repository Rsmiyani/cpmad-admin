from datetime import datetime, timedelta, timezone
from decimal import Decimal
from uuid import uuid4

import httpx
import jwt
import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.core.config import Settings, get_settings
from app.db.session import Base, get_db
from app.main import create_app
from app.models.admin_user import AdminUser, AdminVerifiedSession
from app.models.bakery import Order, OrderItem
from app.models.conversation import Conversation, Customer, MessageLog
from app.models.custom_cake import CustomCakeImage, CustomCakeRequest, SupportTicket
from app.services.backend_client import MainBackendClient
from app.services.category_service import CategoryService
from app.services.inventory_service import InventoryService
from app.services.order_service import OrderService
from app.services.product_service import ProductService
from app.services.supabase_storage import SupabaseStorageService
from app.services.template_service import TEMPLATE_REGISTRY

TEST_JWT_SECRET = "test-super-secret-jwt-key-with-at-least-32-bytes"
TEST_SUPABASE_URL = "https://exampleproject.supabase.co"


def _make_settings() -> Settings:
    return Settings(
        environment="test",
        database_url="sqlite:///:memory:",
        supabase_url=TEST_SUPABASE_URL,
        supabase_jwt_secret=TEST_JWT_SECRET,
        supabase_jwt_audience="authenticated",
        whatsapp_access_token="",
        whatsapp_phone_number_id="",
        supabase_service_role_key="",
    )


def _create_admin_headers(db_session) -> dict[str, str]:
    admin_id = uuid4()
    session_id = uuid4()
    admin = AdminUser(
        id=admin_id,
        email="owner@bakebridge.shop",
        full_name="BakeBridge Owner",
        role="admin",
        is_active=True,
    )
    verified = AdminVerifiedSession(
        session_id=session_id,
        admin_user_id=admin_id,
    )
    db_session.add(admin)
    db_session.add(verified)
    db_session.commit()

    now = datetime.now(timezone.utc)
    token = jwt.encode(
        {
            "sub": str(admin_id),
            "email": "owner@bakebridge.shop",
            "role": "authenticated",
            "aud": "authenticated",
            "iss": f"{TEST_SUPABASE_URL}/auth/v1",
            "session_id": str(session_id),
            "amr": [{"method": "otp", "timestamp": int(now.timestamp())}],
            "iat": int(now.timestamp()),
            "exp": int((now + timedelta(minutes=30)).timestamp()),
        },
        TEST_JWT_SECRET,
        algorithm="HS256",
    )
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture()
def ctx():
    engine = create_engine(
        "sqlite:///:memory:",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
    TestingSession = sessionmaker(bind=engine, autocommit=False, autoflush=False, expire_on_commit=False)
    Base.metadata.create_all(bind=engine)
    settings = _make_settings()
    app = create_app(settings_override=settings)

    def override_get_db():
        db = TestingSession()
        try:
            yield db
        finally:
            db.close()

    app.dependency_overrides[get_db] = override_get_db
    app.dependency_overrides[get_settings] = lambda: settings

    client = TestClient(app)
    db = TestingSession()
    headers = _create_admin_headers(db)
    db.close()

    yield client, TestingSession, headers

    Base.metadata.drop_all(bind=engine)
    engine.dispose()


def test_template_registry_contains_exact_17_approved_templates():
    expected_counts = {
        "order_received": 3,
        "order_confirmation": 4,
        "payment_pending": 3,
        "payment_received": 3,
        "order_preparing": 2,
        "order_ready": 3,
        "pickup_reminder": 4,
        "order_dispatched": 3,
        "order_delivered": 3,
        "order_modified": 4,
        "order_rescheduled": 4,
        "order_cancelled": 2,
        "refund_processed": 4,
        "cake_design_approval": 4,
        "order_delay_notice": 4,
        "address_clarification": 4,
        "delivery_attempt_failed": 4,
    }
    assert set(TEMPLATE_REGISTRY.keys()) == set(expected_counts.keys())
    for name, count in expected_counts.items():
        meta = TEMPLATE_REGISTRY[name]
        assert meta["approved"] is True
        assert meta["language"] == "en"
        assert meta["param_count"] == count


@pytest.mark.asyncio
async def test_always_sends_approved_template_with_exact_params(ctx):
    import json
    from app.models.conversation import MessageLog
    from app.services.template_service import TemplateService, build_order_template_variables

    _, SessionLocal, _ = ctx
    db = SessionLocal()
    try:
        cust = Customer(
            whatsapp_number="919000111222",
            name="Riya\nPatel",
            last_incoming_message_at=datetime.now(timezone.utc),  # inside 24h window!
        )
        db.add(cust)
        db.flush()
        order = Order(
            order_number="BB-TPL-01",
            customer_id=cust.id,
            total_quantity=1,
            subtotal=700,
            final_total=700,
            fulfilment_type="pickup",
            requested_datetime="25 Dec, 5 PM",
            order_status="PENDING",
            payment_status="PAYMENT_PENDING",
        )
        db.add(order)
        db.commit()

        vars_confirm = build_order_template_variables(order, cust.name, "order_confirmation")
        assert vars_confirm == ["Riya Patel", "BB-TPL-01", "700", "25 Dec, 5 PM"]

        tpl_svc = TemplateService(db)
        await tpl_svc.send_notification(
            whatsapp_number=cust.whatsapp_number,
            template_name="order_confirmation",
            variables=vars_confirm,
            fallback_text="ignored when force_template=True",
        )
        log = (
            db.query(MessageLog)
            .filter_by(whatsapp_number=cust.whatsapp_number, direction="outbound")
            .order_by(MessageLog.id.desc())
            .first()
        )
        assert log is not None
        assert log.message_type == "template"
        payload = json.loads(log.payload_json)
        assert payload["template"]["name"] == "order_confirmation"
        assert payload["template"]["language"]["code"] == "en"
        sent_params = [p["text"] for p in payload["template"]["components"][0]["parameters"]]
        assert sent_params == ["Riya Patel", "BB-TPL-01", "700", "25 Dec, 5 PM"]

        # Mismatched parameter count must raise immediately instead of sending broken Meta payload
        with pytest.raises(ValueError, match="expects 4 parameter"):
            await tpl_svc.send_notification(
                whatsapp_number=cust.whatsapp_number,
                template_name="order_confirmation",
                variables=["only", "two"],
                fallback_text="nope",
            )
    finally:
        db.close()


@pytest.mark.asyncio
async def test_supabase_create_signed_url_auth_modes(monkeypatch):
    # Unconfigured returns None cleanly
    storage = SupabaseStorageService()
    storage.base_url = ""
    storage.service_key = ""
    assert await storage.create_signed_url("requests/a.png") is None

    captured: list[dict] = []

    class DummyResp:
        def __init__(self, status_code: int, payload: dict):
            self.status_code = status_code
            self._payload = payload

        def raise_for_status(self):
            if self.status_code >= 400:
                raise httpx.HTTPStatusError("err", request=None, response=None)

        def json(self):
            return self._payload

    class DummyClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def post(self, url, json=None, headers=None):
            captured.append({"url": url, "json": json, "headers": headers})
            if "fail.png" in url:
                return DummyResp(500, {})
            return DummyResp(200, {"signedURL": "/object/sign/custom-cake-images/requests/a.png?token=xyz"})

    monkeypatch.setattr(httpx, "AsyncClient", DummyClient)

    # sb_secret_* uses apikey without Authorization
    storage.base_url = "https://proj.supabase.co"
    storage.service_key = "sb_secret_test123"
    storage.bucket = "custom-cake-images"
    signed = await storage.create_signed_url("requests/a.png", expires_in=900)
    assert signed == "https://proj.supabase.co/storage/v1/object/sign/custom-cake-images/requests/a.png?token=xyz"
    assert captured[-1]["headers"]["apikey"] == "sb_secret_test123"
    assert "Authorization" not in captured[-1]["headers"]

    # Legacy JWT key uses Authorization: Bearer
    storage.service_key = "eyJhbGciOiJIUzI1NiJ9.legacy"
    signed2 = await storage.create_signed_url("requests/a.png")
    assert signed2 is not None
    assert captured[-1]["headers"]["Authorization"] == "Bearer eyJhbGciOiJIUzI1NiJ9.legacy"

    # Failure returns None cleanly
    assert await storage.create_signed_url("requests/fail.png") is None


def test_all_new_admin_endpoints_require_auth(ctx):
    client, _, _ = ctx
    checks = [
        ("GET", "/api/v1/orders"),
        ("GET", "/api/v1/orders/BB123456"),
        ("PATCH", "/api/v1/orders/1/status"),
        ("PATCH", "/api/v1/orders/1/payment"),
        ("POST", "/api/v1/orders/1/modify"),
        ("POST", "/api/v1/orders/1/reschedule"),
        ("POST", "/api/v1/orders/1/pickup-reminder"),
        ("POST", "/api/v1/orders/1/cancel"),
        ("GET", "/api/v1/customers"),
        ("GET", "/api/v1/inquiries"),
        ("POST", "/api/v1/inquiries/custom-cakes/CC-1/quote"),
        ("POST", "/api/v1/inquiries/custom-cakes/CC-1/decline"),
        ("POST", "/api/v1/inquiries/support/1/resolve"),
        ("GET", "/api/v1/dashboard/overview"),
    ]
    for method, path in checks:
        resp = client.request(method, path)
        assert resp.status_code == 401, f"{method} {path} returned {resp.status_code}"


def test_orders_enriched_and_full_lifecycle(ctx):
    client, SessionLocal, headers = ctx
    db = SessionLocal()
    cat = CategoryService(db).create_category("Celebration Cakes")
    prod = ProductService(db).create_product(
        product_code="GK-10",
        name="Belgian Chocolate",
        category_id=cat.id,
        is_active=True,
        needs_review=False,
        variants=[
            {
                "weight": "1 KG",
                "price": 1200.0,
                "is_made_to_order": False,
                "stock_quantity": 5,
            }
        ],
    )
    order_svc = OrderService(db)
    order = order_svc.create_order(
        whatsapp_number="9876543210",
        customer_name="Aarav Patel",
        items=[{"product_id": prod.id, "selected_weight": "1 KG", "quantity": 2}],
        fulfilment_type="delivery",
        delivery_address="CG Road Flat, Ahmedabad — https://www.google.com/maps?q=23.0301,72.5802",
        requested_datetime="26 Dec, 5 PM",
    )
    order_id = order.id
    order_number = order.order_number
    variant_id = prod.variants[0].id
    assert InventoryService(db).get_by_product(prod.id)[0].stock_quantity == 3

    # Also test a second order for cancellation stock restore
    order2 = order_svc.create_order(
        whatsapp_number="9876543210",
        customer_name="Aarav Patel",
        items=[{"product_id": prod.id, "selected_weight": "1 KG", "quantity": 1}],
        fulfilment_type="pickup",
        requested_datetime="27 Dec, 3 PM",
    )
    order2_id = order2.id
    assert InventoryService(db).get_by_product(prod.id)[0].stock_quantity == 2
    db.close()

    # GET /orders and GET /orders/{order_number}
    r_list = client.get("/api/v1/orders", headers=headers)
    assert r_list.status_code == 200
    assert len(r_list.json()) == 2

    r_get = client.get(f"/api/v1/orders/{order_number}", headers=headers)
    assert r_get.status_code == 200
    detail = r_get.json()
    assert detail["order_number"] == order_number
    assert detail["customer_name"] == "Aarav Patel"
    assert detail["customer_phone"] == "919876543210"
    assert detail["final_total"] == 2400.0
    assert detail["amount_paid"] == 0.0
    assert detail["delivery_maps_url"] == "https://www.google.com/maps?q=23.0301,72.5802"
    assert detail["delivery_place_label"] == "CG Road Flat, Ahmedabad"
    assert len(detail["items"]) == 1
    assert detail["items"][0]["product_code"] == "GK-10"

    # Numeric lookup works too
    assert client.get(f"/api/v1/orders/{order_id}", headers=headers).status_code == 200

    # Invalid transition PENDING -> DISPATCHED returns 400
    r_bad = client.patch(f"/api/v1/orders/{order_id}/status", json={"status": "DISPATCHED"}, headers=headers)
    assert r_bad.status_code == 400

    # Valid lifecycle: CONFIRMED -> PREPARING -> READY -> DISPATCHED
    for status in ("CONFIRMED", "PREPARING", "READY", "DISPATCHED"):
        r_st = client.patch(f"/api/v1/orders/{order_id}/status", json={"status": status}, headers=headers)
        assert r_st.status_code == 200
        assert r_st.json()["order_status"] == status

    # Payment transitions: PAID -> amount_paid matches final_total; REFUNDED -> amount_paid 0.0
    r_paid = client.patch(
        f"/api/v1/orders/{order_id}/payment",
        json={"payment_status": "PAID", "note": "UPI verified"},
        headers=headers,
    )
    assert r_paid.status_code == 200
    assert r_paid.json()["payment_status"] == "PAID"
    assert r_paid.json()["amount_paid"] == 2400.0

    r_pend = client.patch(
        f"/api/v1/orders/{order_id}/payment",
        json={"payment_status": "PAYMENT_PENDING", "send_reminder": True},
        headers=headers,
    )
    assert r_pend.status_code == 200
    assert r_pend.json()["payment_status"] == "PAYMENT_PENDING"

    r_ref = client.patch(
        f"/api/v1/orders/{order_id}/payment",
        json={"payment_status": "REFUNDED"},
        headers=headers,
    )
    assert r_ref.status_code == 200
    assert r_ref.json()["payment_status"] == "REFUNDED"
    assert r_ref.json()["amount_paid"] == 0.0

    # Modify order (negative total rejected)
    r_neg = client.post(f"/api/v1/orders/{order_id}/modify", json={"final_total": -10}, headers=headers)
    assert r_neg.status_code == 422

    r_mod = client.post(
        f"/api/v1/orders/{order_id}/modify",
        json={"final_total": 2650.0, "requested_datetime": "28 Dec, 6 PM", "note": "Added topper"},
        headers=headers,
    )
    assert r_mod.status_code == 200
    assert r_mod.json()["final_total"] == 2650.0
    assert r_mod.json()["requested_datetime"] == "28 Dec, 6 PM"

    # Reschedule
    r_res = client.post(
        f"/api/v1/orders/{order_id}/reschedule",
        json={"requested_datetime": "29 Dec, 4 PM"},
        headers=headers,
    )
    assert r_res.status_code == 200
    assert r_res.json()["requested_datetime"] == "29 Dec, 4 PM"

    # Pickup reminder
    r_rem = client.post(f"/api/v1/orders/{order_id}/pickup-reminder", headers=headers)
    assert r_rem.status_code == 200
    assert len(r_rem.json()["template_history"]) >= 1

    # Cancel order2 restores stock from 2 -> 3
    r_cancel = client.post(f"/api/v1/orders/{order2_id}/cancel", headers=headers)
    assert r_cancel.status_code == 200
    assert r_cancel.json()["order_status"] == "CANCELLED"

    db = SessionLocal()
    restored = InventoryService(db).get_by_product(prod.id)[0]
    assert restored.id == variant_id
    assert restored.stock_quantity == 3
    db.close()


def test_customers_enriched_aggregation(ctx):
    client, SessionLocal, headers = ctx
    db = SessionLocal()
    prod = ProductService(db).create_product(
        product_code="GK-20",
        name="Red Velvet",
        is_active=True,
        needs_review=False,
        variants=[{"weight": "500 GM", "price": 500.0}],
    )
    osvc = OrderService(db)
    o1 = osvc.create_order(
        whatsapp_number="9998887776",
        customer_name="Meera Shah",
        items=[{"product_id": prod.id, "selected_weight": "500 GM", "quantity": 1}],
        fulfilment_type="delivery",
        delivery_address="Home — https://maps.app.goo.gl/meera1",
    )
    o2 = osvc.create_order(
        whatsapp_number="9998887776",
        customer_name="Meera Shah",
        items=[{"product_id": prod.id, "selected_weight": "500 GM", "quantity": 2}],
        fulfilment_type="delivery",
        delivery_address="Home — https://maps.app.goo.gl/meera1",  # duplicate URL should dedupe
    )
    o3 = osvc.create_order(
        whatsapp_number="9998887776",
        customer_name="Meera Shah",
        items=[{"product_id": prod.id, "selected_weight": "500 GM", "quantity": 1}],
        fulfilment_type="pickup",
    )
    osvc.cancel_order(o3.id)  # excluded from total_spent
    o4 = osvc.create_order(
        whatsapp_number="9998887776",
        customer_name="Meera Shah",
        items=[{"product_id": prod.id, "selected_weight": "500 GM", "quantity": 1}],
        fulfilment_type="pickup",
    )
    osvc.update_payment_status(o4.id, "REFUNDED")  # excluded from total_spent
    db.close()

    resp = client.get("/api/v1/customers", headers=headers)
    assert resp.status_code == 200
    data = resp.json()
    assert len(data) == 1
    meera = data[0]
    assert meera["name"] == "Meera Shah"
    assert meera["total_orders"] == 4
    assert meera["active_orders"] == 3  # o1, o2, o4 (o3 cancelled)
    assert meera["total_spent"] == 1500.0  # o1 (500) + o2 (1000)
    assert len(meera["saved_locations"]) == 1
    assert meera["saved_locations"][0]["maps_url"] == "https://maps.app.goo.gl/meera1"
    assert meera["saved_locations"][0]["label"] == "Home"
    assert set(meera["order_numbers"]) == {o1.order_number, o2.order_number, o3.order_number, o4.order_number}


@pytest.mark.asyncio
async def test_inquiries_quote_accept_decline_and_support_resolve(ctx, monkeypatch):
    client, SessionLocal, headers = ctx

    async def fake_signed_url(self, object_path: str, expires_in: int = 3600):
        return f"https://signed.example/{object_path}"

    monkeypatch.setattr(SupabaseStorageService, "create_signed_url", fake_signed_url)

    db = SessionLocal()
    draft = CustomCakeRequest(
        request_code="CC-DRAFT",
        whatsapp_number="919111222333",
        status="DETAILS_PENDING",
    )
    req = CustomCakeRequest(
        request_code="CC-100",
        whatsapp_number="919111222333",
        customer_name="Riya",
        weight="1.5 KG",
        flavour="Red Velvet",
        fulfilment_type="delivery",
        required_date="30 Dec, 6 PM",
        special_instructions="Customer notes: Floral topper\nDelivery Location: Navrangpura — https://www.google.com/maps?q=23.0365,72.5611",
        status="QUOTE_PENDING",
    )
    req.images.append(
        CustomCakeImage(storage_path="requests/cc100.png", mime_type="image/png", file_size_bytes=1234)
    )
    req_decline = CustomCakeRequest(
        request_code="CC-101",
        whatsapp_number="919111222444",
        customer_name="Dev",
        weight="1 KG",
        flavour="Vanilla",
        status="QUOTE_PENDING",
    )
    ticket = SupportTicket(whatsapp_number="919555666777", description="Need help with my order", status="OPEN")
    conv_sup = Conversation(whatsapp_number="919555666777", state="HUMAN_SUPPORT", human_handoff=True)
    db.add_all([draft, req, req_decline, ticket, conv_sup])
    db.commit()
    ticket_id = ticket.id
    db.close()

    # GET /inquiries hides DETAILS_PENDING, returns signed URLs & maps url
    r_inq = client.get("/api/v1/inquiries", headers=headers)
    assert r_inq.status_code == 200
    rows = r_inq.json()
    codes = {row["request_code"] for row in rows}
    assert codes == {"CC-100", "CC-101", f"SUP-{ticket_id}"}
    cc100 = next(r for r in rows if r["request_code"] == "CC-100")
    assert cc100["type"] == "custom_cake"
    assert cc100["image_urls"] == ["https://signed.example/requests/cc100.png"]
    assert cc100["delivery_maps_url"] == "https://www.google.com/maps?q=23.0365,72.5611"
    sup = next(r for r in rows if r["request_code"] == f"SUP-{ticket_id}")
    assert sup["type"] == "support"
    assert sup["human_handoff_active"] is True

    # Quote CC-100
    r_quote = client.post(
        "/api/v1/inquiries/custom-cakes/CC-100/quote",
        json={"quoted_price": 2400.0, "cake_summary": "1.5 KG Red Velvet Floral"},
        headers=headers,
    )
    assert r_quote.status_code == 200
    assert r_quote.json()["status"] == "AWAITING_CUSTOMER_APPROVAL"
    assert r_quote.json()["quoted_price"] == 2400.0

    db = SessionLocal()
    conv_cc = db.query(Conversation).filter_by(whatsapp_number="919111222333").first()
    assert conv_cc is not None and conv_cc.state == "CUSTOM_CAKE_APPROVAL_PENDING"

    # Accepting quote calls create_order_from_custom_cake and creates real DB Order + OrderItem (idempotent)
    backend_client = MainBackendClient(db)
    order_res1 = await backend_client.create_order_from_custom_cake("CC-100", {"whatsapp_number": "919111222333", "quoted_price": 2400.0})
    order_res2 = await backend_client.create_order_from_custom_cake("CC-100", {"whatsapp_number": "919111222333", "quoted_price": 2400.0})
    assert order_res1["order_id"] == order_res2["order_id"]
    created_order = db.query(Order).filter_by(idempotency_key="custom:CC-100").first()
    assert created_order is not None
    assert created_order.order_source == "whatsapp"
    assert created_order.fulfilment_type == "delivery"
    assert float(created_order.final_total) == 2400.0
    items = db.query(OrderItem).filter_by(order_id=created_order.id).all()
    assert len(items) == 1
    assert items[0].product_code == "CUSTOM"
    db.close()

    # Decline CC-101
    r_dec = client.post(
        "/api/v1/inquiries/custom-cakes/CC-101/decline",
        json={"reason": "Fully booked"},
        headers=headers,
    )
    assert r_dec.status_code == 200
    assert r_dec.json()["status"] == "REJECTED"

    # Resolve support ticket clears human_handoff & resets HUMAN_SUPPORT -> MAIN_MENU
    r_res = client.post(
        f"/api/v1/inquiries/support/{ticket_id}/resolve",
        json={"resume_bot": True, "note": "Called customer"},
        headers=headers,
    )
    assert r_res.status_code == 200
    assert r_res.json()["status"] == "RESOLVED"
    assert r_res.json()["human_handoff_active"] is False

    db = SessionLocal()
    conv_after = db.query(Conversation).filter_by(whatsapp_number="919555666777").first()
    assert conv_after.human_handoff is False
    assert conv_after.state == "MAIN_MENU"
    db.close()


def test_dashboard_overview_empty_and_populated(ctx):
    client, SessionLocal, headers = ctx

    # Empty DB safety across all ranges
    for range_key, expected_len in (("daily", 7), ("weekly", 4), ("monthly", 6)):
        r = client.get(f"/api/v1/dashboard/overview?range={range_key}", headers=headers)
        assert r.status_code == 200
        body = r.json()
        assert body["pending_confirmations_count"] == 0
        assert body["orders_today_count"] == 0
        assert body["monthly_revenue"] == 0.0
        assert body["pending_payments_amount"] == 0.0
        assert body["open_inquiries_count"] == 0
        assert len(body["orders_series"]) == expected_len
        assert body["top_categories"] == []
        assert body["pending_orders"] == []
        assert body["recent_orders"] == []

    # Invalid range returns 400
    assert client.get("/api/v1/dashboard/overview?range=yearly", headers=headers).status_code == 400

    # Populate DB
    db = SessionLocal()
    cat = CategoryService(db).create_category("Pastries")
    prod = ProductService(db).create_product(
        product_code="GK-30",
        name="Pineapple Pastry",
        category_id=cat.id,
        is_active=True,
        needs_review=False,
        variants=[{"weight": "500 GM", "price": 400.0}],
    )
    osvc = OrderService(db)
    osvc.create_order(
        whatsapp_number="919000111222",
        customer_name="Neha",
        items=[{"product_id": prod.id, "selected_weight": "500 GM", "quantity": 2}],
        fulfilment_type="pickup",
    )
    o_del = osvc.create_order(
        whatsapp_number="919000111333",
        customer_name="Kabir",
        items=[{"product_id": prod.id, "selected_weight": "500 GM", "quantity": 1}],
        fulfilment_type="delivery",
        delivery_address="Satellite — https://maps.app.goo.gl/kabir",
    )
    osvc.update_payment_status(o_del.id, "PAID")
    db.add(CustomCakeRequest(request_code="CC-DASH", whatsapp_number="919000111444", status="QUOTE_PENDING"))
    db.add(SupportTicket(whatsapp_number="919000111555", description="Timing query", status="OPEN"))
    db.commit()
    db.close()

    r_pop = client.get("/api/v1/dashboard/overview?range=monthly", headers=headers)
    assert r_pop.status_code == 200
    ov = r_pop.json()
    assert ov["pending_confirmations_count"] == 2
    assert ov["orders_today_count"] == 2
    assert ov["two_day_pickups_count"] == 1
    assert ov["two_day_deliveries_count"] == 1
    assert ov["monthly_revenue"] == 1200.0
    assert ov["pending_payments_amount"] == 800.0
    assert ov["open_inquiries_count"] == 2
    assert len(ov["top_categories"]) == 1
    assert ov["top_categories"][0]["name"] == "Pastries"
    assert ov["top_categories"][0]["percentage"] == 100.0
    assert len(ov["quick_alerts"]) >= 3
    assert len(ov["pending_orders"]) == 2
    assert len(ov["upcoming_schedule"]) == 2
    assert ov["upcoming_schedule"][0]["day_label"].startswith("Today (")
    assert ov["upcoming_schedule"][0]["pickups"] == 1
    assert ov["upcoming_schedule"][0]["deliveries"] == 1
    assert ov["upcoming_schedule"][1]["day_label"].startswith("Tomorrow (")
    assert ov["quick_alerts"][0]["subtitle"]
    assert len(ov["recent_orders"]) == 2

    # Summary endpoint still works
    assert client.get("/api/v1/dashboard/summary", headers=headers).status_code == 200
