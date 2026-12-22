import json
import re
import uuid
from datetime import date
from sqlalchemy.orm import Session

from app.core.config import get_settings
from app.models.bakery import Order
from app.models.conversation import Conversation, Customer
from app.models.custom_cake import CustomCakeImage, CustomCakeRequest, SupportTicket
from app.services.backend_client import MainBackendClient
from app.services.media_service import MediaService
from app.services.razorpay_service import RazorpayService
from app.services.supabase_storage import SupabaseStorageService
from app.services.template_service import TemplateService, format_plain_amount
from app.services.whatsapp_client import WhatsAppClient
from app.utils.pricing import format_weight_label, normalize_cake_code
from app.utils.scheduling import (
    format_date_slot_label,
    format_slot_label,
    get_available_date_options,
    get_available_time_slots,
    get_earliest_order_time,
    get_slot_label,
    parse_date_only,
    validate_order_datetime,
)
from app.utils.validators import validate_image_bytes, validate_positive_quantity


class ConversationFlow:
    """Persistent, rule-based state machine for BakeBridge WhatsApp ordering."""

    _MAPS_URL_RE = re.compile(
        r"https?://(?:www\.|maps\.)?(?:google\.[a-z.]+/maps|goo\.gl/maps|maps\.app\.goo\.gl)\S*",
        re.IGNORECASE,
    )
    _ORDER_ID_RE = re.compile(r"^[A-Za-z0-9-]{4,32}$")
    _RESET_COMMANDS = {"menu", "restart", "start"}
    _GREETING_WORDS = {"hi", "hello", "hey"}
    MAX_CUSTOM_CAKE_IMAGES = 3
    CUSTOM_CAKE_WEIGHTS_G = tuple(range(500, 5001, 500))
    CUSTOM_CAKE_FLAVOURS = (
        ("cc_flv_choc_truffle", "Chocolate Truffle", "Rich ganache cake"),
        ("cc_flv_butterscotch", "Butterscotch", "Crunchy caramel flavour"),
        ("cc_flv_red_velvet", "Red Velvet", "Cream cheese frosting"),
        ("cc_flv_pineapple", "Pineapple", "Fresh & fruity classic"),
        ("cc_flv_vanilla", "Vanilla", "Light & classic sponge"),
        ("cc_flv_black_forest", "Black Forest", "Chocolate & cherry"),
        ("cc_flv_other", "Other", "Mention flavour in notes"),
    )

    def __init__(self, db: Session):
        self.db = db
        self.settings = get_settings()
        self.wa = WhatsAppClient(db)
        self.backend = MainBackendClient(db)
        self.media = MediaService()
        self.storage = SupabaseStorageService()

    def _get_or_create_conv(self, phone: str) -> Conversation:
        conv = self.db.query(Conversation).filter(Conversation.whatsapp_number == phone).first()
        if not conv:
            conv = Conversation(whatsapp_number=phone, state="WELCOME", context_json="{}")
            self.db.add(conv)
            self.db.commit()
            self.db.refresh(conv)
        return conv

    def _set_state(self, conv: Conversation, state: str, context: dict | None = None) -> None:
        conv.state = state
        if context is not None:
            conv.context_json = json.dumps(context)
        self.db.commit()

    @staticmethod
    def _priced_available_variants(product: dict) -> list[dict]:
        return [
            v for v in product.get("variants", [])
            if v.get("is_available") and v.get("price") is not None
        ]

    @staticmethod
    def _check_variant_stock(variant: dict, total_qty: int) -> tuple[bool, str]:
        if not variant.get("is_available"):
            return False, f"Weight {variant.get('weight')} is currently unavailable."
        if variant.get("is_made_to_order", True):
            return True, ""
        stock = variant.get("stock_quantity")
        if stock is not None and stock < total_qty:
            return False, f"Sorry, only {stock} left in stock for {variant.get('weight')}."
        return True, ""

    async def _send_main_menu(self, phone: str, conv: Conversation) -> None:
        self._set_state(conv, "MAIN_MENU", {})
        await self.wa.send_list(
            to=phone,
            header="Welcome to BakeBridge!",
            body="We are happy to help you with your bakery orders.\n\nHow can we help you today?",
            button_label="Open Menu",
            sections=[
                {
                    "title": "BakeBridge Services",
                    "rows": [
                        {"id": "menu_order", "title": "Place an Order", "description": "Order from our catalogue"},
                        {"id": "menu_custom", "title": "Custom Cake", "description": "Design your own cake with a photo"},
                        {"id": "menu_track", "title": "Track My Order", "description": "Check live order status"},
                        {"id": "menu_cancel", "title": "Cancel My Order", "description": "Request order cancellation"},
                        {"id": "menu_support", "title": "Contact Support", "description": "Talk to our bakery team"},
                    ],
                }
            ],
        )

    async def handle_message(self, phone: str, sender_name: str, message: dict) -> None:
        conv = self._get_or_create_conv(phone)
        msg_type = message.get("type")
        wa_msg_id = message.get("id")
        text = message.get("text", {}).get("body", "").strip() if msg_type == "text" else ""

        if msg_type == "reaction":
            return

        lower_text = text.lower()
        if lower_text in self._RESET_COMMANDS:
            conv.human_handoff = False
            await self._send_main_menu(phone, conv)
            return

        if lower_text in self._GREETING_WORDS and not conv.human_handoff and conv.state in {"WELCOME", "MAIN_MENU"}:
            await self._send_main_menu(phone, conv)
            return

        if conv.human_handoff:
            return

        reply_id = None
        if msg_type == "interactive":
            inter = message.get("interactive", {})
            reply_id = (
                inter.get("button_reply", {}).get("id")
                if inter.get("type") == "button_reply"
                else inter.get("list_reply", {}).get("id")
            )

        if reply_id in {"menu_browse", "menu_order"}:
            await self._show_products(phone, conv)
            return
        if reply_id == "menu_catalogue":
            await self._send_catalogue_pdf(phone, conv)
            return
        if reply_id == "menu_custom":
            self._set_state(
                conv,
                "CUSTOM_CAKE_IMAGE_PENDING",
                {"sender_name": sender_name, "image_count": 0, "captions": []},
            )
            await self.wa.send_text(
                phone,
                "Great! Let's create your custom cake.\n\n"
                "Please send *1 to 3 reference photos* of the cake design you want. "
                "You can also include notes in the photo caption.\n\n"
                "Type *menu* anytime to cancel.",
            )
            return
        if reply_id == "menu_track":
            self._set_state(conv, "ORDER_TRACKING", {})
            await self.wa.send_text(phone, "Please enter your Order ID (e.g., BB1001):")
            return
        if reply_id == "menu_cancel":
            self._set_state(conv, "ORDER_CANCELLATION", {})
            await self.wa.send_text(phone, "Please enter the Order ID you would like to cancel:")
            return
        if reply_id == "menu_support":
            self._set_state(conv, "HUMAN_SUPPORT", {})
            await self.wa.send_text(phone, "Please describe your issue and our bakery team will assist you shortly:")
            return

        context = json.loads(conv.context_json or "{}")

        # Catalogue code entry (either inside ENTER_CAKE_CODE state or direct GK-XX typed)
        if conv.state == "ENTER_CAKE_CODE" and text:
            await self._handle_cake_code_lookup(phone, conv, context, text)
            return

        if conv.state in {"WELCOME", "MAIN_MENU", "BROWSE_PRODUCTS"} and text:
            direct_code = normalize_cake_code(text)
            if direct_code and direct_code.startswith("GK-"):
                await self._handle_cake_code_lookup(phone, conv, context, text)
                return

        if conv.state == "SELECT_WEIGHT" and reply_id and reply_id.startswith("wt_"):
            try:
                selected_weight_g = int(reply_id.split("_", 1)[1])
            except ValueError:
                await self.wa.send_text(phone, "Invalid weight selection. Please pick a weight from the list.")
                return
            prod_ctx = context.get("selected_product") or {}
            product = await self.backend.get_product(prod_ctx.get("id")) if prod_ctx.get("id") else None
            options = (product or {}).get("weight_options") or []
            matched = next((o for o in options if o["weight_g"] == selected_weight_g), None)
            if not product or not product.get("available") or not matched:
                await self.wa.send_text(
                    phone,
                    "That weight is unavailable for this cake (below minimum weight or over 5 KG). Please choose from the options sent.",
                )
                return
            context["selected_weight"] = matched
            await self._prompt_quantity(phone, conv, context, product["name"], matched["weight"], matched["price"])
            return

        if conv.state == "BROWSE_PRODUCTS" and reply_id and reply_id.startswith("prod_"):
            try:
                prod_id = int(reply_id.split("_", 1)[1])
            except ValueError:
                await self.wa.send_text(phone, "Invalid product selection. Please choose an item from the menu.")
                return
            product = await self.backend.get_product(prod_id)
            variants = self._priced_available_variants(product) if product else []
            if not product or not product.get("available") or not variants:
                await self.wa.send_text(phone, "Sorry, that product is currently unavailable. Please choose another.")
                return

            context["selected_product"] = {
                "id": product["id"],
                "product_code": product["product_code"],
                "name": product["name"],
            }
            if len(variants) == 1:
                v = variants[0]
                context["selected_variant"] = {
                    "id": v["id"],
                    "weight": v["weight"],
                    "price": v["price"],
                }
                await self._prompt_quantity(phone, conv, context, product["name"], v["weight"], v["price"])
                return

            self._set_state(conv, "SELECT_VARIANT", context)
            if len(variants) <= 3:
                await self.wa.send_buttons(
                    phone,
                    f"Select weight for *{product['name']}*:",
                    [(f"var_{v['id']}", f"{v['weight']} ₹{v['price']:.0f}") for v in variants],
                )
            else:
                await self.wa.send_list(
                    to=phone,
                    header=product["name"][:60],
                    body="Select your preferred weight:",
                    button_label="Choose Weight",
                    sections=[
                        {
                            "title": "Available Weights",
                            "rows": [
                                {
                                    "id": f"var_{v['id']}",
                                    "title": v["weight"][:24],
                                    "description": f"₹{v['price']:.2f}",
                                }
                                for v in variants[:10]
                            ],
                        }
                    ],
                )
            return

        if conv.state == "SELECT_VARIANT" and reply_id and reply_id.startswith("var_"):
            try:
                selected_vid = int(reply_id.split("_", 1)[1])
            except ValueError:
                await self.wa.send_text(phone, "Invalid weight selection. Please choose a valid button.")
                return
            prod_ctx = context.get("selected_product") or {}
            product = await self.backend.get_product(prod_ctx.get("id")) if prod_ctx.get("id") else None
            variants = self._priced_available_variants(product) if product else []
            matched = next((v for v in variants if v["id"] == selected_vid), None)
            if not product or not product.get("available") or not matched:
                await self.wa.send_text(phone, "Sorry, that weight is no longer available. Please choose another product.")
                await self._show_products(phone, conv)
                return
            context["selected_variant"] = {
                "id": matched["id"],
                "weight": matched["weight"],
                "price": matched["price"],
            }
            await self._prompt_quantity(phone, conv, context, product["name"], matched["weight"], matched["price"])
            return

        if conv.state == "SELECT_QUANTITY":
            if reply_id == "qty_1":
                await self._add_quantity_to_cart(phone, conv, context, 1)
                return
            if reply_id == "qty_more":
                self._set_state(conv, "SELECT_QUANTITY_CUSTOM", context)
                await self.wa.send_text(
                    phone,
                    "Please enter the quantity you would like (between *2 and 50*):",
                )
                return
            if text:
                qty = validate_positive_quantity(text)
                if not qty:
                    await self.wa.send_text(
                        phone,
                        "Please tap *1* or *More* above (or enter a valid quantity from 1 to 50).",
                    )
                    return
                await self._add_quantity_to_cart(phone, conv, context, qty)
                return

        if conv.state == "SELECT_QUANTITY_CUSTOM" and text:
            qty = validate_positive_quantity(text)
            if not qty or qty < 2:
                await self.wa.send_text(
                    phone,
                    "Please enter a valid quantity between *2 and 50*, or type *menu* to cancel.",
                )
                return
            await self._add_quantity_to_cart(phone, conv, context, qty)
            return

        if conv.state == "SELECT_FULFILLMENT":
            if reply_id == "add_more":
                await self._show_products(phone, conv)
                return
            if reply_id in {"checkout_pickup", "checkout_delivery"}:
                fulfilment = "pickup" if reply_id == "checkout_pickup" else "delivery"
                context["fulfilment_type"] = fulfilment
                self._set_state(conv, "COLLECT_CUSTOMER_DETAILS", context)
                if fulfilment == "pickup":
                    await self._send_date_picker(
                        phone,
                        conv,
                        "COLLECT_CUSTOMER_DETAILS",
                        context,
                        fulfilment_label="Pickup",
                    )
                else:
                    await self.wa.send_location_request(
                        phone,
                        "Please share your delivery location using the button below (or paste a Google Maps link).",
                    )
                return

        if conv.state == "COLLECT_CUSTOMER_DETAILS":
            fulfilment = context.get("fulfilment_type", "pickup")

            if fulfilment == "delivery":
                fulfilment_details, loc_err = self._extract_delivery_location(msg_type, message, text)
                if loc_err == "missing_coords":
                    await self.wa.send_text(
                        phone,
                        "We couldn't read those coordinates. Please share your location pin again or paste a Google Maps link.",
                    )
                    return
                if loc_err == "not_a_link":
                    await self.wa.send_location_request(
                        phone,
                        "Please tap *Send Location* below (or attach 📎 → Location), or paste a valid Google Maps link for delivery.",
                    )
                    return
                if loc_err == "ignore":
                    return
                context["fulfilment_details"] = fulfilment_details
                await self._send_date_picker(
                    phone,
                    conv,
                    "COLLECT_DELIVERY_TIME",
                    context,
                    fulfilment_label="Delivery",
                    intro_prefix="Location saved! ",
                )
                return
            await self._handle_schedule_input(
                phone,
                conv,
                context,
                reply_id=reply_id,
                text=text,
                fulfilment="pickup",
                state_name="COLLECT_CUSTOMER_DETAILS",
                is_custom_cake=False,
            )
            return

        if conv.state == "COLLECT_DELIVERY_TIME":
            await self._handle_schedule_input(
                phone,
                conv,
                context,
                reply_id=reply_id,
                text=text,
                fulfilment="delivery",
                state_name="COLLECT_DELIVERY_TIME",
                is_custom_cake=False,
            )
            return

        if conv.state == "AWAITING_CONFIRMATION":
            if reply_id == "confirm_order":
                idempotency_key = f"wa:{phone}:{wa_msg_id}" if wa_msg_id else None
                try:
                    order = await self.backend.create_order({
                        "whatsapp_number": phone,
                        "customer_name": sender_name,
                        "items": context.get("cart", []),
                        "fulfilment_type": context.get("fulfilment_type"),
                        "fulfilment_details": context.get("fulfilment_details"),
                        "requested_datetime": context.get("requested_datetime"),
                        "idempotency_key": idempotency_key,
                    })
                except ValueError as exc:
                    self._set_state(conv, "MAIN_MENU", {})
                    await self.wa.send_text(phone, f"Could not place order: {exc}\n\nType *menu* to start again.")
                    return

                self._set_state(conv, "MAIN_MENU", {})
                customer = self.db.query(Customer).filter(Customer.whatsapp_number == phone).first()
                customer_name = sender_name or (customer.name if customer else None) or "Customer"
                plain_amount = format_plain_amount(order["final_total"])

                rzp = RazorpayService(self.db)
                if rzp.is_configured:
                    order_obj = (
                        self.db.query(Order)
                        .filter(Order.order_number == order["order_id"])
                        .first()
                    )
                    link = await rzp.create_payment_link(order_obj, customer) if order_obj else None
                    if link and link.get("short_url"):
                        await self.wa.send_text(
                            phone,
                            "Please complete your payment to automatically confirm your order:\n\n"
                            f"Order ID: *{order['order_id']}*\n"
                            f"Amount: *₹{plain_amount}*\n\n"
                            f"Pay securely via Razorpay:\n{link['short_url']}\n\n"
                            "As soon as payment is done, you'll receive your payment receipt and order confirmation here automatically.",
                        )
                    else:
                        await self.wa.send_text(
                            phone,
                            f"Order *{order['order_id']}* received (₹{plain_amount}).\n\n"
                            "We couldn't generate your payment link right now. Our bakery team will share it with you shortly.",
                        )
                    return

                fallback_text = (
                    f"Order received! Order ID: *{order['order_id']}*\n"
                    f"Total: ₹{order['final_total']:.2f}\n"
                    f"Status: {order['status']}\n\n"
                    "Our bakery team will confirm your order shortly. Type *menu* anytime to return to the main menu."
                )
                tpl_service = TemplateService(self.db)
                tpl_service.client = self.wa
                await tpl_service.send_notification(
                    whatsapp_number=phone,
                    template_name="order_received",
                    variables=[customer_name, order["order_id"], plain_amount],
                    fallback_text=fallback_text,
                    force_template=True,
                )
                return
            if reply_id == "cancel_flow":
                await self._send_main_menu(phone, conv)
                return

        if reply_id == "cancel_flow" and conv.state in {
            "CUSTOM_CAKE_IMAGE_PENDING",
            "CUSTOM_CAKE_WEIGHT",
            "CUSTOM_CAKE_FLAVOUR",
            "CUSTOM_CAKE_DETAILS",
            "CUSTOM_CAKE_FULFILMENT",
            "CUSTOM_CAKE_FULFILMENT_DETAILS",
            "CUSTOM_CAKE_DELIVERY_TIME",
            "CUSTOM_CAKE_CONFIRM",
        }:
            self._cancel_custom_cake_draft(phone, context.get("request_code"))
            await self._send_main_menu(phone, conv)
            return

        if conv.state == "CUSTOM_CAKE_IMAGE_PENDING":
            image_count = int(context.get("image_count") or 0)
            if reply_id == "cc_done_images":
                if image_count < 1:
                    await self.wa.send_text(
                        phone,
                        "Please send at least *1 reference photo* of your cake design before continuing.",
                    )
                    return
                await self._send_custom_cake_weight_list(phone, conv, context)
                return

            if msg_type != "image":
                if reply_id:
                    await self.wa.send_text(
                        phone,
                        "That option is from an earlier step and has expired. Please send a photo or use the latest buttons above.",
                    )
                    return
                if image_count == 0:
                    await self.wa.send_text(
                        phone,
                        "Please send a *photo/image* of the cake design you want (up to 3 photos).",
                    )
                else:
                    remaining = self.MAX_CUSTOM_CAKE_IMAGES - image_count
                    await self.wa.send_buttons(
                        phone,
                        f"You have uploaded {image_count}/{self.MAX_CUSTOM_CAKE_IMAGES} photo(s). "
                        f"Send up to {remaining} more, or tap *Done Uploading* to continue.",
                        [("cc_done_images", "Done Uploading"), ("cancel_flow", "Cancel")],
                    )
                return

            if image_count >= self.MAX_CUSTOM_CAKE_IMAGES:
                await self._send_custom_cake_weight_list(
                    phone,
                    conv,
                    context,
                    lead_in=f"Maximum {self.MAX_CUSTOM_CAKE_IMAGES} photos already saved. Let's pick your cake weight!",
                )
                return

            image_obj = message.get("image") or {}
            media_id = image_obj.get("id")
            caption = str(image_obj.get("caption") or "").strip()
            try:
                raw_bytes = await self.media.download_whatsapp_media(media_id)
                valid, mime_or_err, ext = validate_image_bytes(raw_bytes)
                if not valid:
                    await self.wa.send_text(phone, mime_or_err)
                    return
                storage_path = await self.storage.upload_custom_cake_image(raw_bytes, mime_or_err, ext)
            except Exception:
                await self.wa.send_text(phone, "Sorry, we couldn't process that image. Please try sending it again.")
                return

            req_code = context.get("request_code")
            req = (
                self.db.query(CustomCakeRequest)
                .filter(CustomCakeRequest.request_code == req_code, CustomCakeRequest.whatsapp_number == phone)
                .first()
                if req_code
                else None
            )
            if not req:
                req_code = f"BB-CUSTOM-{uuid.uuid4().hex[:6].upper()}"
                req = CustomCakeRequest(
                    request_code=req_code,
                    whatsapp_number=phone,
                    customer_name=context.get("sender_name") or sender_name,
                    status="DETAILS_PENDING",
                )
                self.db.add(req)
                self.db.flush()

            self.db.add(
                CustomCakeImage(
                    request_id=req.id,
                    storage_path=storage_path,
                    mime_type=mime_or_err,
                    file_size_bytes=len(raw_bytes),
                )
            )
            self.db.commit()

            image_count += 1
            captions = list(context.get("captions") or [])
            if caption:
                captions.append(caption)
            context["request_code"] = req_code
            context["image_count"] = image_count
            context["captions"] = captions

            if image_count >= self.MAX_CUSTOM_CAKE_IMAGES:
                await self._send_custom_cake_weight_list(
                    phone,
                    conv,
                    context,
                    lead_in=f"Photo {image_count}/{self.MAX_CUSTOM_CAKE_IMAGES} saved! Now let's select your cake weight.",
                )
                return

            self._set_state(conv, "CUSTOM_CAKE_IMAGE_PENDING", context)
            remaining = self.MAX_CUSTOM_CAKE_IMAGES - image_count
            caption_note = f"\nNote saved: _{caption[:120]}_" if caption else ""
            await self.wa.send_buttons(
                phone,
                f"Photo {image_count}/{self.MAX_CUSTOM_CAKE_IMAGES} saved!{caption_note}\n\n"
                f"Send another photo (up to {remaining} more), or tap *Done Uploading* to continue.",
                [("cc_done_images", "Done Uploading"), ("cancel_flow", "Cancel")],
            )
            return

        if conv.state == "CUSTOM_CAKE_WEIGHT":
            if reply_id and reply_id.startswith("cc_wt_"):
                try:
                    weight_g = int(reply_id.split("_", 2)[2])
                except (ValueError, IndexError):
                    await self.wa.send_text(phone, "Invalid weight selection. Please pick a weight from the list.")
                    return
                if weight_g not in self.CUSTOM_CAKE_WEIGHTS_G:
                    await self.wa.send_text(phone, "Please select a valid weight from 500 GM to 5 KG.")
                    return
                context["weight"] = format_weight_label(weight_g)
                self._set_state(conv, "CUSTOM_CAKE_FLAVOUR", context)
                await self.wa.send_list(
                    to=phone,
                    header="Select Cake Flavour",
                    body=f"Weight selected: *{context['weight']}*\n\nWhich flavour would you like?",
                    button_label="Choose Flavour",
                    sections=[
                        {
                            "title": "Available Flavours",
                            "rows": [
                                {"id": fid, "title": title, "description": desc}
                                for fid, title, desc in self.CUSTOM_CAKE_FLAVOURS
                            ],
                        }
                    ],
                )
                return
            if not reply_id:
                await self.wa.send_text(
                    phone,
                    "Please tap *Choose Weight* above to pick your cake weight, or type *menu* to cancel.",
                )
                return

        if conv.state == "CUSTOM_CAKE_FLAVOUR":
            flavour_map = {fid: title for fid, title, _ in self.CUSTOM_CAKE_FLAVOURS}
            if reply_id in flavour_map:
                chosen_flavour = flavour_map[reply_id]
                context["flavour"] = chosen_flavour
                self._set_state(conv, "CUSTOM_CAKE_DETAILS", context)
                other_hint = (
                    "\n• Since you selected *Other*, please mention your preferred flavour too."
                    if chosen_flavour == "Other"
                    else ""
                )
                await self.wa.send_text(
                    phone,
                    f"Great choice! *{context.get('weight', '')} {chosen_flavour}*\n\n"
                    "Share any details for your cake (optional):\n"
                    "• Occasion, message on cake, needed date, shape, or eggless preference"
                    f"{other_hint}\n"
                    "• Example: _Birthday, 'Happy Birthday Riya', 25 Dec, Round, eggless_\n\n"
                    "_(Custom cakes usually need 24–48 hrs notice. Reply *skip* to continue without notes.)_",
                )
                return
            if not reply_id:
                await self.wa.send_text(
                    phone,
                    "Please tap *Choose Flavour* above to select a flavour, or type *menu* to cancel.",
                )
                return

        if conv.state == "CUSTOM_CAKE_DETAILS" and text:
            context["notes"] = "" if text.lower() == "skip" else text
            self._set_state(conv, "CUSTOM_CAKE_FULFILMENT", context)
            await self.wa.send_buttons(
                phone,
                "How would you like to receive your custom cake?",
                [
                    ("cc_fulfil_pickup", "Pickup"),
                    ("cc_fulfil_delivery", "Home Delivery"),
                    ("cancel_flow", "Cancel"),
                ],
            )
            return

        if conv.state == "CUSTOM_CAKE_FULFILMENT":
            if reply_id in {"cc_fulfil_pickup", "cc_fulfil_delivery"}:
                fulfilment = "pickup" if reply_id == "cc_fulfil_pickup" else "delivery"
                context["fulfilment_type"] = fulfilment
                self._set_state(conv, "CUSTOM_CAKE_FULFILMENT_DETAILS", context)
                if fulfilment == "pickup":
                    await self._send_date_picker(
                        phone,
                        conv,
                        "CUSTOM_CAKE_FULFILMENT_DETAILS",
                        context,
                        fulfilment_label="Pickup",
                    )
                else:
                    await self.wa.send_location_request(
                        phone,
                        "Please share your delivery location using the button below (or paste a Google Maps link).",
                    )
                return
            if not reply_id:
                await self.wa.send_text(
                    phone,
                    "Please choose *Pickup* or *Home Delivery* using the buttons above, or type *menu* to cancel.",
                )
                return

        if conv.state == "CUSTOM_CAKE_FULFILMENT_DETAILS":
            fulfilment = context.get("fulfilment_type", "pickup")
            if fulfilment == "delivery":
                fulfilment_details, loc_err = self._extract_delivery_location(msg_type, message, text)
                if loc_err == "missing_coords":
                    await self.wa.send_text(
                        phone,
                        "We couldn't read those coordinates. Please share your location pin again or paste a Google Maps link.",
                    )
                    return
                if loc_err == "not_a_link":
                    await self.wa.send_location_request(
                        phone,
                        "Please tap *Send Location* below (or attach 📎 → Location), or paste a valid Google Maps link for delivery.",
                    )
                    return
                if loc_err == "ignore":
                    return
                context["fulfilment_details"] = fulfilment_details
                await self._send_date_picker(
                    phone,
                    conv,
                    "CUSTOM_CAKE_DELIVERY_TIME",
                    context,
                    fulfilment_label="Delivery",
                    intro_prefix="Location saved! ",
                )
                return
            await self._handle_schedule_input(
                phone,
                conv,
                context,
                reply_id=reply_id,
                text=text,
                fulfilment="pickup",
                state_name="CUSTOM_CAKE_FULFILMENT_DETAILS",
                is_custom_cake=True,
            )
            return

        if conv.state == "CUSTOM_CAKE_DELIVERY_TIME":
            await self._handle_schedule_input(
                phone,
                conv,
                context,
                reply_id=reply_id,
                text=text,
                fulfilment="delivery",
                state_name="CUSTOM_CAKE_DELIVERY_TIME",
                is_custom_cake=True,
            )
            return

        if conv.state == "CUSTOM_CAKE_CONFIRM":
            if reply_id == "cc_submit":
                req_code = context.get("request_code")
                req = (
                    self.db.query(CustomCakeRequest)
                    .filter(CustomCakeRequest.request_code == req_code, CustomCakeRequest.whatsapp_number == phone)
                    .first()
                    if req_code
                    else None
                )
                if not req:
                    await self._send_main_menu(phone, conv)
                    return

                fulfilment = context.get("fulfilment_type", "pickup")
                fulfilment_details = str(context.get("fulfilment_details") or "").strip()
                notes_combined = self._combine_custom_cake_notes(context, include_fulfilment=True)

                req.weight = str(context.get("weight") or "")[:40] or None
                req.flavour = str(context.get("flavour") or "")[:80] or None
                req.fulfilment_type = fulfilment[:20]
                req_time = str(context.get("requested_datetime") or "").strip()
                if req_time:
                    req.required_date = req_time[:60]
                elif fulfilment == "pickup" and fulfilment_details:
                    req.required_date = fulfilment_details[:60]
                req.special_instructions = notes_combined or None
                req.status = "QUOTE_PENDING"
                self.db.commit()

                self._set_state(conv, "MAIN_MENU", {})
                await self.wa.send_text(
                    phone,
                    f"Custom cake request *{req.request_code}* submitted!\n\n"
                    "Our bakery team will review your design and send you a price quotation here on WhatsApp shortly.\n\n"
                    "Type *menu* anytime to return to the main menu.",
                )
                return
            if not reply_id:
                await self.wa.send_text(
                    phone,
                    "Please tap *Submit Request* to send your custom cake request, or *Cancel* to start over.",
                )
                return

        if conv.state == "CUSTOM_CAKE_APPROVAL_PENDING" and reply_id in {"accept_quote", "reject_quote"}:
            req_code = context.get("request_code")
            req = self.db.query(CustomCakeRequest).filter(CustomCakeRequest.request_code == req_code).first()
            if not req:
                await self._send_main_menu(phone, conv)
                return
            if reply_id == "accept_quote":
                order = await self.backend.create_order_from_custom_cake(
                    req_code, {"whatsapp_number": phone, "quoted_price": float(req.quoted_price or 0)}
                )
                req.status = "ORDER_CREATED"
                req.main_backend_order_id = order["order_id"]
                self.db.commit()
                self._set_state(conv, "MAIN_MENU", {})
                await self.wa.send_text(phone, f"Quotation accepted! Your custom cake order *{order['order_id']}* is confirmed.")
            else:
                req.status = "REJECTED"
                self.db.commit()
                self._set_state(conv, "MAIN_MENU", {})
                await self.wa.send_text(phone, "Quotation declined. Type *menu* anytime if you'd like to start a new request.")
            return

        if conv.state == "ORDER_TRACKING":
            if not text or not self._looks_like_order_id(text):
                await self.wa.send_text(
                    phone,
                    "Please enter a valid Order ID (e.g., *BB1001*) to track your order, or type *menu* to cancel.",
                )
                return
            order = await self.backend.get_order_status(text, phone)
            if not order:
                await self.wa.send_text(
                    phone,
                    f"Order *{text}* was not found for your number.\n"
                    "Please double-check your Order ID and try again, or type *menu* to return to the menu.",
                )
                return
            self._set_state(conv, "MAIN_MENU", {})
            await self.wa.send_text(phone, f"Your order *{order['order_id']}* is currently *{order['status']}*.")
            return

        if conv.state == "ORDER_CANCELLATION":
            if not text or not self._looks_like_order_id(text):
                await self.wa.send_text(
                    phone,
                    "Please enter a valid Order ID (e.g., *BB1001*) to cancel your order, or type *menu* to go back.",
                )
                return
            result = await self.backend.cancel_order(text, phone)
            self._set_state(conv, "MAIN_MENU", {})
            if result.get("cancelled"):
                await self.wa.send_text(phone, f"Order *{text}* has been cancelled.")
            else:
                await self.wa.send_text(phone, f"Could not cancel order: {result.get('reason', 'Unknown error')}")
            return

        if conv.state == "HUMAN_SUPPORT":
            if lower_text in self._GREETING_WORDS:
                await self.wa.send_text(
                    phone,
                    "Hi! Please briefly describe your issue (for example, your order ID or question) so our bakery team can help you right away.\n\nType *menu* anytime to cancel.",
                )
                return
            if not text or not any(ch.isalnum() for ch in text):
                await self.wa.send_text(
                    phone,
                    "Please describe your issue in a short message so our bakery team can assist you, or type *menu* to cancel.",
                )
                return
            self.db.add(SupportTicket(whatsapp_number=phone, description=text))
            conv.human_handoff = True
            self.db.commit()
            await self.wa.send_text(
                phone,
                "Thank you! Your support request has been logged and our bakery team will reply here shortly.",
            )
            return

        # Handle stale/expired interactive button or list taps without resetting active state
        # or spamming the full Welcome menu repeatedly.
        if reply_id:
            await self.wa.send_text(
                phone,
                "That option is from an earlier step and has expired. Please use the latest message above, or type *menu* to start over.",
            )
            return

        # Keep the customer inside their active step on stray emojis, stickers, greetings,
        # or unexpected messages instead of resetting to the Welcome menu.
        state_prompts = {
            "BROWSE_PRODUCTS": "Please tap *View Products* above to choose a cake (or reply with a cake code like *GK-01*), or type *menu* to start over.",
            "ENTER_CAKE_CODE": "Please reply with a cake code from the catalogue (e.g., *GK-01*), or type *menu* to go back.",
            "SELECT_WEIGHT": "Please choose a weight from the options above, or type *menu* to cancel.",
            "SELECT_VARIANT": "Please select a weight from the options above, or type *menu* to cancel.",
            "SELECT_QUANTITY": "Please tap *1* or *More* above to choose your quantity, or type *menu* to cancel.",
            "SELECT_QUANTITY_CUSTOM": "Please enter a valid quantity between *2 and 50*, or type *menu* to cancel.",
            "SELECT_FULFILLMENT": "Please tap *Add More*, *Pickup*, or *Home Delivery* above to continue, or type *menu* to cancel.",
            "COLLECT_DELIVERY_TIME": "Please tap *Choose Date* / *Choose Slot* above (or type a date and time like *Tomorrow 5 PM*), or type *menu* to cancel.",
            "AWAITING_CONFIRMATION": "Please tap *Confirm Order* or *Cancel* above to continue, or type *menu* to start over.",
            "CUSTOM_CAKE_WEIGHT": "Please tap *Choose Weight* above to pick your cake weight, or type *menu* to cancel.",
            "CUSTOM_CAKE_FLAVOUR": "Please tap *Choose Flavour* above to select a flavour, or type *menu* to cancel.",
            "CUSTOM_CAKE_DETAILS": "Please reply with your cake details (or type *skip* to continue without notes), or type *menu* to cancel.",
            "CUSTOM_CAKE_FULFILMENT": "Please choose *Pickup* or *Home Delivery* above, or type *menu* to cancel.",
            "CUSTOM_CAKE_DELIVERY_TIME": "Please tap *Choose Date* / *Choose Slot* above (or type a date and time like *Tomorrow 5 PM*), or type *menu* to cancel.",
            "CUSTOM_CAKE_CONFIRM": "Please tap *Submit Request* or *Cancel* above to continue, or type *menu* to start over.",
            "CUSTOM_CAKE_APPROVAL_PENDING": "Please tap *Accept* or *Reject* on your quotation above, or type *menu* to return to the menu.",
            "MAIN_MENU": "Please tap *Open Menu* above to choose an option, or type *menu* to see the menu again.",
        }
        prompt = state_prompts.get(conv.state)
        if prompt:
            await self.wa.send_text(phone, prompt)
            return

        await self._send_main_menu(phone, conv)

    async def _send_catalogue_pdf(self, phone: str, conv: Conversation) -> None:
        context = json.loads(conv.context_json or "{}")
        self._set_state(conv, "ENTER_CAKE_CODE", context)
        pdf_url = self.settings.resolved_catalogue_pdf_url
        if pdf_url:
            await self.wa.send_document(
                to=phone,
                document_url=pdf_url,
                filename="BakeBridge-Catalogue.pdf",
                caption="BakeBridge Cake Catalogue",
            )
        await self.wa.send_text(
            phone,
            "Here is our cake catalogue!\n\n"
            "To order, just reply with the cake code (for example, *GK-01*).\n"
            "We'll show you all available weights up to 5 KG with prices.",
        )

    async def _handle_cake_code_lookup(
        self,
        phone: str,
        conv: Conversation,
        context: dict,
        raw_text: str,
    ) -> None:
        code = normalize_cake_code(raw_text)
        if not code:
            await self.wa.send_text(
                phone,
                "Please reply with a valid cake code from the catalogue (for example, *GK-01*), or type *menu* to go back.",
            )
            return

        product = await self.backend.get_product_by_code(code)
        if not product:
            await self.wa.send_text(
                phone,
                f"Sorry, we couldn't find cake code *{code}* in our catalogue.\n"
                "Please double-check the code (e.g., *GK-01*) and try again, or type *menu* to go back.",
            )
            return

        if not product.get("is_catalogue_item"):
            # Handle quick-pick product lookup by code if someone typed TST-01
            variants = self._priced_available_variants(product)
            if not product.get("available") or not variants:
                await self.wa.send_text(phone, f"Sorry, *{code}* is currently unavailable.")
                return
            context["selected_product"] = {
                "id": product["id"],
                "product_code": product["product_code"],
                "name": product["name"],
                "is_catalogue_item": False,
            }
            if len(variants) == 1:
                v = variants[0]
                context["selected_variant"] = {"id": v["id"], "weight": v["weight"], "price": v["price"]}
                await self._prompt_quantity(phone, conv, context, product["name"], v["weight"], v["price"])
                return
            self._set_state(conv, "SELECT_VARIANT", context)
            await self.wa.send_buttons(
                phone,
                f"Select weight for *{product['name']}*:",
                [(f"var_{v['id']}", f"{v['weight']} ₹{v['price']:.0f}") for v in variants[:3]],
            )
            return

        options = product.get("weight_options") or []
        if not product.get("available") or not options:
            await self.wa.send_text(
                phone,
                f"Cake *{code}* is currently *price on request*.\n"
                "Please type *menu* and tap *Contact Support* for a quote, or reply with another cake code.",
            )
            return

        context["selected_product"] = {
            "id": product["id"],
            "product_code": product["product_code"],
            "name": product["name"],
            "is_catalogue_item": True,
        }

        if len(options) == 1:
            opt = options[0]
            context["selected_weight"] = opt
            await self._prompt_quantity(
                phone,
                conv,
                context,
                product["name"],
                opt["weight"],
                opt["price"],
                extra_line=f"\nMinimum weight is {product['min_weight']}.",
            )
            return

        self._set_state(conv, "SELECT_WEIGHT", context)
        if len(options) <= 3:
            await self.wa.send_buttons(
                phone,
                f"*{product['name']}* (Min: {product['min_weight']})\nSelect your weight:",
                [(f"wt_{o['weight_g']}", f"{o['weight']} ₹{o['price']:.0f}") for o in options],
            )
        else:
            await self.wa.send_list(
                to=phone,
                header=product["name"][:60],
                body=f"Minimum weight: {product['min_weight']} (up to 5 KG).\nSelect your preferred weight:",
                button_label="Choose Weight",
                sections=[
                    {
                        "title": "Available Weights",
                        "rows": [
                            {
                                "id": f"wt_{o['weight_g']}",
                                "title": o["weight"][:24],
                                "description": f"₹{o['price']:.2f}",
                            }
                            for o in options[:10]
                        ],
                    }
                ],
            )

    async def _show_products(self, phone: str, conv: Conversation) -> None:
        products = await self.backend.get_products()
        quick_picks = [p for p in products if not p.get("is_catalogue_item")]
        self._set_state(conv, "BROWSE_PRODUCTS", json.loads(conv.context_json or "{}"))
        rows = []
        for p in quick_picks[:9]:
            variants = self._priced_available_variants(p)
            if len(variants) > 1:
                min_price = min(v["price"] for v in variants)
                desc = f"{len(variants)} weights from ₹{min_price:.0f}"
            elif variants:
                desc = f"{variants[0]['weight']} - ₹{variants[0]['price']:.2f}"
            else:
                desc = "Unavailable"
            rows.append({
                "id": f"prod_{p['id']}",
                "title": p["name"][:24],
                "description": desc,
            })
        rows.append({
            "id": "menu_catalogue",
            "title": "Browse from Catalogue",
            "description": "Get PDF & order by cake code",
        })
        await self.wa.send_list(
            to=phone,
            header="BakeBridge Menu",
            body="Select a cake below, or browse our full PDF catalogue:",
            button_label="View Products",
            sections=[{"title": "Available Items", "rows": rows}],
        )

    async def _prompt_quantity(
        self,
        phone: str,
        conv: Conversation,
        context: dict,
        product_name: str,
        weight_label: str,
        price: float,
        *,
        extra_line: str = "",
    ) -> None:
        self._set_state(conv, "SELECT_QUANTITY", context)
        await self.wa.send_buttons(
            phone,
            f"You selected *{product_name}* ({weight_label}, ₹{price:.2f}).{extra_line}\n\nHow many would you like?",
            [("qty_1", "1"), ("qty_more", "More")],
        )

    async def _add_quantity_to_cart(
        self,
        phone: str,
        conv: Conversation,
        context: dict,
        qty: int,
    ) -> None:
        prod_ctx = context.get("selected_product") or {}
        product = await self.backend.get_product(prod_ctx.get("id")) if prod_ctx.get("id") else None
        if not product or not product.get("available"):
            await self.wa.send_text(phone, "Sorry, that item is no longer available.")
            await self._send_main_menu(phone, conv)
            return

        cart = context.get("cart", [])
        if product.get("is_catalogue_item"):
            wt_ctx = context.get("selected_weight") or {}
            matched = next(
                (o for o in (product.get("weight_options") or []) if o["weight_g"] == wt_ctx.get("weight_g")),
                None,
            )
            if not matched:
                await self.wa.send_text(phone, "Selected weight is no longer available. Please choose again.")
                await self._send_catalogue_pdf(phone, conv)
                return
            existing_item = next(
                (
                    i for i in cart
                    if i.get("product_id") == product["id"]
                    and i.get("selected_weight_g") == matched["weight_g"]
                ),
                None,
            )
            if existing_item:
                existing_item["quantity"] += qty
            else:
                cart.append({
                    "product_id": product["id"],
                    "product_code": product["product_code"],
                    "is_catalogue_item": True,
                    "selected_weight_g": matched["weight_g"],
                    "weight": matched["weight"],
                    "name": product["name"],
                    "quantity": qty,
                })
            context["cart"] = cart
            context.pop("selected_product", None)
            context.pop("selected_weight", None)
            self._set_state(conv, "SELECT_FULFILLMENT", context)
            await self.wa.send_buttons(
                phone,
                f"Added {qty} x {product['name']} ({matched['weight']}, ₹{matched['price']:.2f} each) to your cart.\n\nWould you like to add more items or proceed?",
                [("add_more", "Add More"), ("checkout_pickup", "Pickup"), ("checkout_delivery", "Home Delivery")],
            )
            return

        var_ctx = context.get("selected_variant") or {}
        variants = self._priced_available_variants(product)
        live_variant = next((v for v in variants if v["id"] == var_ctx.get("id")), None)
        if not live_variant:
            await self.wa.send_text(phone, "Sorry, that item is no longer available.")
            await self._send_main_menu(phone, conv)
            return

        existing_item = next(
            (i for i in cart if i.get("product_id") == product["id"] and i.get("variant_id") == live_variant["id"]),
            None,
        )
        combined_qty = (existing_item["quantity"] if existing_item else 0) + qty
        ok, stock_msg = self._check_variant_stock(live_variant, combined_qty)
        if not ok:
            await self.wa.send_text(phone, stock_msg)
            return

        if existing_item:
            existing_item["quantity"] = combined_qty
        else:
            cart.append({
                "product_id": product["id"],
                "product_code": product["product_code"],
                "variant_id": live_variant["id"],
                "weight": live_variant["weight"],
                "name": product["name"],
                "quantity": qty,
            })
        context["cart"] = cart
        context.pop("selected_product", None)
        context.pop("selected_variant", None)
        self._set_state(conv, "SELECT_FULFILLMENT", context)
        await self.wa.send_buttons(
            phone,
            f"Added {qty} x {product['name']} ({live_variant['weight']}) to your cart.\n\nWould you like to add more items or proceed?",
            [("add_more", "Add More"), ("checkout_pickup", "Pickup"), ("checkout_delivery", "Home Delivery")],
        )

    async def _send_order_summary(
        self,
        phone: str,
        conv: Conversation,
        context: dict,
    ) -> None:
        fulfilment = context.get("fulfilment_type", "pickup")
        fulfilment_details = context.get("fulfilment_details", "-")
        requested_datetime = str(context.get("requested_datetime") or "").strip()
        cart = context.get("cart", [])
        total = 0.0
        summary_lines = []
        for item in cart:
            prod = await self.backend.get_product(item["product_id"])
            if not prod or not prod.get("available"):
                await self.wa.send_text(
                    phone,
                    f"Sorry, *{item.get('name', 'an item')}* ({item.get('weight', '')}) is no longer available. Please restart your order.",
                )
                await self._send_main_menu(phone, conv)
                return

            if prod.get("is_catalogue_item"):
                matched = next(
                    (
                        o for o in (prod.get("weight_options") or [])
                        if o["weight_g"] == item.get("selected_weight_g")
                    ),
                    None,
                )
                if not matched:
                    await self.wa.send_text(
                        phone,
                        f"Sorry, *{item.get('name', 'an item')}* ({item.get('weight', '')}) is no longer available. Please restart your order.",
                    )
                    await self._send_main_menu(phone, conv)
                    return
                line_total = float(matched["price"]) * item["quantity"]
                total += line_total
                summary_lines.append(
                    f"{prod['name']} ({matched['weight']}) - {item['quantity']} x ₹{matched['price']:.2f}"
                )
                continue

            variants = self._priced_available_variants(prod)
            live_var = next((v for v in variants if v["id"] == item.get("variant_id")), None)
            if not live_var:
                await self.wa.send_text(
                    phone,
                    f"Sorry, *{item.get('name', 'an item')}* ({item.get('weight', '')}) is no longer available. Please restart your order.",
                )
                await self._send_main_menu(phone, conv)
                return
            ok, stock_msg = self._check_variant_stock(live_var, item["quantity"])
            if not ok:
                await self.wa.send_text(phone, stock_msg)
                await self._send_main_menu(phone, conv)
                return
            line_total = float(live_var["price"]) * item["quantity"]
            total += line_total
            summary_lines.append(
                f"{prod['name']} ({live_var['weight']}) - {item['quantity']} x ₹{live_var['price']:.2f}"
            )

        lines = "\n".join(summary_lines)
        time_line = (
            f"\nPreferred Time: {requested_datetime}"
            if (fulfilment == "delivery" and requested_datetime)
            else ""
        )
        summary = (
            f"Your Order Summary\n\n{lines}\n\n"
            f"Total: ₹{total:.2f}\n"
            f"Fulfilment: {fulfilment.title()} ({fulfilment_details}){time_line}\n\n"
            "Would you like to confirm this order?"
        )
        if len(summary) > 1024:
            summary = summary[:1021] + "..."
        self._set_state(conv, "AWAITING_CONFIRMATION", context)
        await self.wa.send_buttons(
            phone,
            summary,
            [("confirm_order", "Confirm Order"), ("cancel_flow", "Cancel")],
        )

    async def _send_date_picker(
        self,
        phone: str,
        conv: Conversation,
        state_name: str,
        context: dict,
        *,
        fulfilment_label: str,
        intro_prefix: str = "",
    ) -> None:
        context.pop("selected_date", None)
        context.pop("awaiting_other_date", None)
        self._set_state(conv, state_name, context)
        rows = [
            {"id": iso_id, "title": title[:24], "description": desc[:72]}
            for iso_id, title, desc in get_available_date_options(days=7)
        ]
        rows.append(
            {
                "id": "date_other",
                "title": "Other Date",
                "description": "Type a later date (e.g. 5 Jan)",
            }
        )
        await self.wa.send_list(
            to=phone,
            header=f"{fulfilment_label} Date",
            body=(
                f"{intro_prefix}Please choose your preferred {fulfilment_label.lower()} date.\n"
                "_(At least *2 hours* prep time needed · Hours: *9:00 AM – 10:00 PM*.)_"
            ),
            button_label="Choose Date",
            sections=[{"title": "Available Dates", "rows": rows}],
        )

    async def _send_time_slot_picker(
        self,
        phone: str,
        conv: Conversation,
        state_name: str,
        context: dict,
        target_date: date,
        *,
        fulfilment_label: str,
    ) -> None:
        slots = get_available_time_slots(target_date)
        if not slots:
            await self._send_date_picker(
                phone,
                conv,
                state_name,
                context,
                fulfilment_label=fulfilment_label,
                intro_prefix="No slots remain for that date. ",
            )
            return
        context["selected_date"] = target_date.isoformat()
        context.pop("awaiting_other_date", None)
        self._set_state(conv, state_name, context)
        rows = [
            {"id": slot_id, "title": label[:24], "description": f"{target_date.day} {target_date.strftime('%b %Y')}"}
            for slot_id, label in slots
        ]
        rows.append(
            {
                "id": "change_date",
                "title": "Change Date",
                "description": "Pick a different date",
            }
        )
        date_heading = f"{target_date.strftime('%a')}, {target_date.day} {target_date.strftime('%b')}"
        await self.wa.send_list(
            to=phone,
            header=f"{fulfilment_label} Time",
            body=f"Date selected: *{date_heading}*\nNow choose your preferred 2-hour {fulfilment_label.lower()} slot:",
            button_label="Choose Slot",
            sections=[{"title": "Available Time Slots", "rows": rows}],
        )

    async def _complete_schedule_selection(
        self,
        phone: str,
        conv: Conversation,
        context: dict,
        formatted_slot: str,
        *,
        fulfilment: str,
        is_custom_cake: bool,
    ) -> None:
        context.pop("selected_date", None)
        context.pop("awaiting_other_date", None)
        if fulfilment == "pickup":
            context["fulfilment_details"] = formatted_slot
        context["requested_datetime"] = formatted_slot

        if is_custom_cake:
            summary = self._build_custom_cake_summary(context)
            self._set_state(conv, "CUSTOM_CAKE_CONFIRM", context)
            await self.wa.send_buttons(
                phone,
                summary,
                [("cc_submit", "Submit Request"), ("cancel_flow", "Cancel")],
            )
            return
        await self._send_order_summary(phone, conv, context)

    async def _handle_schedule_input(
        self,
        phone: str,
        conv: Conversation,
        context: dict,
        *,
        reply_id: str | None,
        text: str,
        fulfilment: str,
        state_name: str,
        is_custom_cake: bool,
    ) -> None:
        fulfilment_label = "Pickup" if fulfilment == "pickup" else "Delivery"

        if reply_id == "change_date":
            await self._send_date_picker(
                phone, conv, state_name, context, fulfilment_label=fulfilment_label
            )
            return

        if reply_id == "date_other":
            context["awaiting_other_date"] = True
            self._set_state(conv, state_name, context)
            await self.wa.send_text(
                phone,
                f"Please type your preferred {fulfilment_label.lower()} date (for example, *5 Jan* or *12/01*).",
            )
            return

        if reply_id and reply_id.startswith("date_"):
            raw_iso = reply_id[len("date_"):]
            try:
                chosen_date = date.fromisoformat(raw_iso)
            except ValueError:
                await self._send_date_picker(
                    phone, conv, state_name, context, fulfilment_label=fulfilment_label
                )
                return
            await self._send_time_slot_picker(
                phone, conv, state_name, context, chosen_date, fulfilment_label=fulfilment_label
            )
            return

        if reply_id and reply_id.startswith("slot_"):
            raw_date = context.get("selected_date")
            slot_label = get_slot_label(reply_id)
            if not raw_date or not slot_label:
                await self._send_date_picker(
                    phone, conv, state_name, context, fulfilment_label=fulfilment_label
                )
                return
            try:
                chosen_date = date.fromisoformat(raw_date)
            except ValueError:
                await self._send_date_picker(
                    phone, conv, state_name, context, fulfilment_label=fulfilment_label
                )
                return
            valid_ids = {sid for sid, _ in get_available_time_slots(chosen_date)}
            if reply_id not in valid_ids:
                await self._send_time_slot_picker(
                    phone, conv, state_name, context, chosen_date, fulfilment_label=fulfilment_label
                )
                return
            await self._complete_schedule_selection(
                phone,
                conv,
                context,
                format_date_slot_label(chosen_date, slot_label),
                fulfilment=fulfilment,
                is_custom_cake=is_custom_cake,
            )
            return

        if reply_id:
            await self.wa.send_text(
                phone,
                f"That option is from an earlier step and has expired. Please choose your {fulfilment_label.lower()} date/time above, or type *menu* to cancel.",
            )
            return

        if not text:
            return

        if context.get("awaiting_other_date"):
            ok, parsed = parse_date_only(text)
            if not ok:
                await self.wa.send_text(phone, str(parsed))
                return
            await self._send_time_slot_picker(
                phone, conv, state_name, context, parsed, fulfilment_label=fulfilment_label
            )
            return

        ok, result = validate_order_datetime(text)
        if not ok:
            await self.wa.send_text(phone, result)
            return
        await self._complete_schedule_selection(
            phone,
            conv,
            context,
            result,
            fulfilment=fulfilment,
            is_custom_cake=is_custom_cake,
        )

    @classmethod
    def _looks_like_order_id(cls, text: str) -> bool:
        cleaned = text.strip()
        return bool(cls._ORDER_ID_RE.match(cleaned)) and any(ch.isdigit() for ch in cleaned)

    def _extract_delivery_location(
        self, msg_type: str | None, message: dict, text: str
    ) -> tuple[str | None, str | None]:
        """Extract a Google Maps link from a WhatsApp location pin or text message."""
        if msg_type == "location":
            loc = message.get("location") or {}
            lat = loc.get("latitude")
            lng = loc.get("longitude")
            if lat is None or lng is None:
                return None, "missing_coords"
            maps_url = f"https://www.google.com/maps?q={lat},{lng}"
            label_parts = [
                str(loc.get("name", "")).strip(),
                str(loc.get("address", "")).strip(),
            ]
            extra = ", ".join(p for p in label_parts if p)
            return (f"{extra} — {maps_url}" if extra else maps_url), None
        if text:
            match = self._MAPS_URL_RE.search(text)
            if match:
                return match.group(0), None
            return None, "not_a_link"
        return None, "ignore"

    def _cancel_custom_cake_draft(self, phone: str, req_code: str | None) -> None:
        if not req_code:
            return
        req = (
            self.db.query(CustomCakeRequest)
            .filter(CustomCakeRequest.request_code == req_code, CustomCakeRequest.whatsapp_number == phone)
            .first()
        )
        if req and req.status == "DETAILS_PENDING":
            req.status = "CANCELLED"
            self.db.commit()

    async def _send_custom_cake_weight_list(
        self,
        phone: str,
        conv: Conversation,
        context: dict,
        *,
        lead_in: str | None = None,
    ) -> None:
        self._set_state(conv, "CUSTOM_CAKE_WEIGHT", context)
        count = int(context.get("image_count") or 0)
        body = (
            f"{lead_in}\n\nSelect your preferred cake weight (500 GM to 5 KG):"
            if lead_in
            else f"{count} reference photo(s) attached.\n\nSelect your preferred cake weight (500 GM to 5 KG):"
        )
        await self.wa.send_list(
            to=phone,
            header="Select Cake Weight",
            body=body,
            button_label="Choose Weight",
            sections=[
                {
                    "title": "Weight Options",
                    "rows": [
                        {
                            "id": f"cc_wt_{wg}",
                            "title": format_weight_label(wg)[:24],
                            "description": "Custom quote",
                        }
                        for wg in self.CUSTOM_CAKE_WEIGHTS_G
                    ],
                }
            ],
        )

    @staticmethod
    def _combine_custom_cake_notes(context: dict, *, include_fulfilment: bool = False) -> str:
        parts: list[str] = []
        captions = [str(c).strip() for c in (context.get("captions") or []) if str(c).strip()]
        if captions:
            parts.append("Photo notes: " + " | ".join(captions))
        notes = str(context.get("notes") or "").strip()
        if notes:
            parts.append("Customer notes: " + notes)
        if include_fulfilment:
            fulfilment = context.get("fulfilment_type", "pickup")
            fulfilment_details = str(context.get("fulfilment_details") or "").strip()
            if fulfilment_details:
                label = "Delivery Location" if fulfilment == "delivery" else "Pickup"
                parts.append(f"{label}: {fulfilment_details}")
        return "\n".join(parts)

    def _build_custom_cake_summary(self, context: dict) -> str:
        req_code = context.get("request_code", "")
        count = int(context.get("image_count") or 0)
        weight = context.get("weight", "-")
        flavour = context.get("flavour", "-")
        fulfilment = context.get("fulfilment_type", "pickup")
        fulfilment_details = context.get("fulfilment_details", "-")
        requested_datetime = str(context.get("requested_datetime") or "").strip()
        time_line = (
            f"\nPreferred Time: {requested_datetime}"
            if (fulfilment == "delivery" and requested_datetime)
            else ""
        )
        notes_preview = self._combine_custom_cake_notes(context, include_fulfilment=False) or "None"
        if len(notes_preview) > 350:
            notes_preview = notes_preview[:347] + "..."
        summary = (
            f"Custom Cake Summary\n\n"
            f"Request ID: *{req_code}*\n"
            f"Photos: {count}\n"
            f"Weight: {weight}\n"
            f"Flavour: {flavour}\n"
            f"Notes: {notes_preview}\n"
            f"Fulfilment: {fulfilment.title()} ({fulfilment_details}){time_line}\n\n"
            "Submit this request for a price quotation?"
        )
        return summary if len(summary) <= 1024 else summary[:1021] + "..."
