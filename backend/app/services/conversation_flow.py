import json
import uuid
from sqlalchemy.orm import Session

from app.core.config import get_settings
from app.models.conversation import Conversation
from app.models.custom_cake import CustomCakeImage, CustomCakeRequest, SupportTicket
from app.services.backend_client import MainBackendClient
from app.services.media_service import MediaService
from app.services.supabase_storage import SupabaseStorageService
from app.services.whatsapp_client import WhatsAppClient
from app.utils.pricing import normalize_cake_code
from app.utils.validators import validate_image_bytes, validate_positive_quantity


class ConversationFlow:
    """Persistent, rule-based state machine for BakeBridge WhatsApp ordering."""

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
                        {"id": "menu_browse", "title": "Browse Products", "description": "View our fresh cakes & pastries"},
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

        if text.lower() in {"hi", "hello", "menu", "restart", "start"}:
            conv.human_handoff = False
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
            self._set_state(conv, "CUSTOM_CAKE_IMAGE_PENDING", {"sender_name": sender_name})
            await self.wa.send_text(
                phone,
                "Great! Let's create your custom cake.\n\nPlease send us a reference image of the cake design you want.",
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

        if conv.state in {"MAIN_MENU", "BROWSE_PRODUCTS"} and text:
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
            self._set_state(conv, "SELECT_QUANTITY", context)
            await self.wa.send_text(
                phone,
                f"You selected *{product['name']}* ({matched['weight']}, ₹{matched['price']:.2f}).\nHow many would you like?",
            )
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
                self._set_state(conv, "SELECT_QUANTITY", context)
                await self.wa.send_text(
                    phone,
                    f"You selected *{product['name']}* ({v['weight']}, ₹{v['price']:.2f}).\nHow many would you like?",
                )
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
            self._set_state(conv, "SELECT_QUANTITY", context)
            await self.wa.send_text(
                phone,
                f"You selected *{product['name']}* ({matched['weight']}, ₹{matched['price']:.2f}).\nHow many would you like?",
            )
            return

        if conv.state == "SELECT_QUANTITY" and text:
            qty = validate_positive_quantity(text)
            if not qty:
                await self.wa.send_text(phone, "Please enter a valid quantity (1 to 50).")
                return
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
            return

        if conv.state == "SELECT_FULFILLMENT":
            if reply_id == "add_more":
                await self._show_products(phone, conv)
                return
            if reply_id in {"checkout_pickup", "checkout_delivery"}:
                fulfilment = "pickup" if reply_id == "checkout_pickup" else "delivery"
                context["fulfilment_type"] = fulfilment
                self._set_state(conv, "COLLECT_CUSTOMER_DETAILS", context)
                prompt = (
                    "Please enter your preferred pickup date and time (e.g., Tomorrow 5 PM):"
                    if fulfilment == "pickup"
                    else "Please enter your full delivery address (Street, Area, City, Pincode):"
                )
                await self.wa.send_text(phone, prompt)
                return

        if conv.state == "COLLECT_CUSTOMER_DETAILS" and text:
            context["fulfilment_details"] = text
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
            summary = (
                f"Your Order Summary\n\n{lines}\n\n"
                f"Total: ₹{total:.2f}\n"
                f"Fulfilment: {context['fulfilment_type'].title()} ({text})\n\n"
                "Would you like to confirm this order?"
            )
            self._set_state(conv, "AWAITING_CONFIRMATION", context)
            await self.wa.send_buttons(phone, summary, [("confirm_order", "Confirm Order"), ("cancel_flow", "Cancel")])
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
                        "idempotency_key": idempotency_key,
                    })
                except ValueError as exc:
                    self._set_state(conv, "MAIN_MENU", {})
                    await self.wa.send_text(phone, f"Could not place order: {exc}\n\nType *menu* to start again.")
                    return

                self._set_state(conv, "MAIN_MENU", {})
                await self.wa.send_text(
                    phone,
                    f"Order Confirmed! Order ID: *{order['order_id']}*\n"
                    f"Total: ₹{order['final_total']:.2f}\n"
                    f"Status: {order['status']}\n\n"
                    "Type *menu* anytime to return to the main menu.",
                )
                return
            if reply_id == "cancel_flow":
                await self._send_main_menu(phone, conv)
                return

        if conv.state == "CUSTOM_CAKE_IMAGE_PENDING":
            if msg_type != "image":
                await self.wa.send_text(phone, "Please send a *photo/image* of the cake design you want.")
                return
            media_id = message.get("image", {}).get("id")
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

            req_code = f"BB-CUSTOM-{uuid.uuid4().hex[:6].upper()}"
            req = CustomCakeRequest(
                request_code=req_code,
                whatsapp_number=phone,
                customer_name=sender_name,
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
            self._set_state(conv, "CUSTOM_CAKE_DETAILS", {"request_code": req_code})
            form_url = f"{self.settings.admin_app_url.rstrip('/')}/custom-cake/{req_code}"
            await self.wa.send_text(
                phone,
                f"Thank you for sharing your cake design!\n\nPlease complete the following form so our bakery team can understand your requirements:\n{form_url}",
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

        if conv.state == "ORDER_TRACKING" and text:
            order = await self.backend.get_order_status(text, phone)
            self._set_state(conv, "MAIN_MENU", {})
            if not order:
                await self.wa.send_text(phone, f"Order *{text}* was not found for your number.")
            else:
                await self.wa.send_text(phone, f"Your order *{order['order_id']}* is currently *{order['status']}*.")
            return

        if conv.state == "ORDER_CANCELLATION" and text:
            result = await self.backend.cancel_order(text, phone)
            self._set_state(conv, "MAIN_MENU", {})
            if result.get("cancelled"):
                await self.wa.send_text(phone, f"Order *{text}* has been cancelled.")
            else:
                await self.wa.send_text(phone, f"Could not cancel order: {result.get('reason', 'Unknown error')}")
            return

        if conv.state == "HUMAN_SUPPORT" and text:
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

        if conv.state == "CUSTOM_CAKE_DETAILS":
            await self.wa.send_text(
                phone,
                "Please complete the custom cake form link sent above, or type *menu* to return to the main menu.",
            )
            return

        if conv.state == "MAIN_MENU":
            await self.wa.send_text(
                phone,
                "Please tap *Open Menu* above to choose an option, or type *menu* to see the menu again.",
            )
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
                self._set_state(conv, "SELECT_QUANTITY", context)
                await self.wa.send_text(phone, f"You selected *{product['name']}* ({v['weight']}, ₹{v['price']:.2f}).\nHow many would you like?")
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
            self._set_state(conv, "SELECT_QUANTITY", context)
            await self.wa.send_text(
                phone,
                f"You selected *{product['name']}* ({opt['weight']}, ₹{opt['price']:.2f}).\n"
                f"Minimum weight is {product['min_weight']}.\n\n"
                "How many would you like?",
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
