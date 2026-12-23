# ==============================================================================
# FILE OVERVIEW:
# This file is the "brain" of BakeBridge's WhatsApp chatbot.
# It is a persistent, rule-based STATE MACHINE that guides customers step by step
# through WhatsApp — without needing unpredictable AI guesses.
#
# WHAT IS A STATE MACHINE? (Top viva question!)
# Think of it like a board game or ATM screen:
#   - At any moment, each customer is standing on ONE square (called `conv.state`),
#     like "MAIN_MENU", "SELECT_WEIGHT", "SELECT_QUANTITY", or "AWAITING_CONFIRMATION".
#   - We save that square AND the customer's temporary answers (their cart, chosen
#     cake, pickup/delivery date, custom cake notes) as JSON inside the database
#     (`Conversation.state` and `Conversation.context_json`).
#   - Because it is stored in the database ("persistent"), even if our server restarts
#     mid-order, the customer picks up right where they left off!
#
# MAIN FLOWS INSIDE THIS FILE:
#   1. Regular Quick-Pick Order:
#      MAIN_MENU -> BROWSE_PRODUCTS -> [SELECT_VARIANT] -> SELECT_QUANTITY
#      -> [SELECT_QUANTITY_CUSTOM] -> SELECT_FULFILLMENT -> COLLECT_CUSTOMER_DETAILS
#      -> [COLLECT_DELIVERY_TIME] -> AWAITING_CONFIRMATION -> Order + Razorpay/Template
#   2. Catalogue Cake Order (PDF code like GK-01):
#      MAIN_MENU -> ENTER_CAKE_CODE -> SELECT_WEIGHT -> SELECT_QUANTITY -> ...
#   3. Custom Cake Request (photo + quote flow):
#      MAIN_MENU -> CUSTOM_CAKE_IMAGE_PENDING (1-3 photos) -> CUSTOM_CAKE_WEIGHT
#      -> CUSTOM_CAKE_FLAVOUR -> CUSTOM_CAKE_DETAILS -> CUSTOM_CAKE_FULFILMENT
#      -> CUSTOM_CAKE_FULFILMENT_DETAILS -> [CUSTOM_CAKE_DELIVERY_TIME]
#      -> CUSTOM_CAKE_CONFIRM -> Admin quotes later -> CUSTOM_CAKE_APPROVAL_PENDING
#   4. Self-Service Actions:
#      ORDER_TRACKING, ORDER_CANCELLATION, HUMAN_SUPPORT (pauses bot via human_handoff)
#
# How it fits into BakeBridge:
#   Meta Webhook -> `message_processor.py` (guards/dedup) -> `ConversationFlow.handle_message()`
#   -> talks to `MainBackendClient` (orders/products), `WhatsAppClient` (replies),
#      `MediaService` + `SupabaseStorageService` (custom cake photos), `RazorpayService`
#      (payment links), and `TemplateService` (Meta-approved notifications).
# ==============================================================================

# Converts the customer's temporary cart/context dictionary to and from a JSON text string.
import json
# Regular expressions used to recognize Google Maps links and valid Order IDs.
import re
# Generates short unique codes like "BB-CUSTOM-A1B2C3" for custom cake requests.
import uuid
# Python date object used when picking pickup/delivery dates.
from datetime import date
# SQLAlchemy database session type.
from sqlalchemy.orm import Session

# Reads app settings (like the public PDF catalogue URL).
from app.core.config import get_settings
# Order database model (used when fetching an Order object to build a Razorpay payment link).
from app.models.bakery import Order
# Database models storing each customer's chatbot state and profile.
from app.models.conversation import Conversation, Customer
# Database models for custom cake photo requests and human support tickets.
from app.models.custom_cake import CustomCakeImage, CustomCakeRequest, SupportTicket
# Helper client that reads products/variants and creates/tracks/cancels orders.
from app.services.backend_client import MainBackendClient
# Downloads customer-sent images from WhatsApp's servers.
from app.services.media_service import MediaService
# Generates online payment links if Razorpay is configured.
from app.services.razorpay_service import RazorpayService
# Uploads custom cake reference photos privately to Supabase Storage.
from app.services.supabase_storage import SupabaseStorageService
# Sends Meta-approved WhatsApp utility templates and formats plain rupee amounts.
from app.services.template_service import TemplateService, format_plain_amount
# Sends all WhatsApp messages (text, buttons, lists, location request, PDF).
from app.services.whatsapp_client import WhatsAppClient
# Formats gram weights (e.g., 1500 -> "1.5 KG") and cleans typed cake codes (e.g., "gk 1" -> "GK-01").
from app.utils.pricing import format_weight_label, normalize_cake_code
# Date and 2-hour time slot helpers (prep-time checks, shop hours 9 AM - 10 PM, parsing).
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
# Validates uploaded image file bytes (type/size) and typed quantities (1..50).
from app.utils.validators import validate_image_bytes, validate_positive_quantity


# ==============================================================================
# CLASS: ConversationFlow
# WHAT: The complete rule-based WhatsApp ordering state machine for BakeBridge.
# WHY:  Keeps every customer's conversation organized, predictable, and saved in
#       the database so ordering works reliably on WhatsApp with zero guesswork.
# INPUTS:  `db` (Session): SQLAlchemy database session.
# OUTPUTS: Async `handle_message(phone, sender_name, message)` method that drives every step.
# HOW:  Uses class-level constants for menus/rules/regexes, loads the customer's
#       `Conversation` row (`state` + `context_json`), handles the incoming message
#       based on that current state, updates the DB state, and sends the next prompt.
# ==============================================================================
class ConversationFlow:
    """Persistent, rule-based state machine for BakeBridge WhatsApp ordering."""

    # Regex pattern that matches Google Maps URLs pasted by a customer for delivery.
    _MAPS_URL_RE = re.compile(
        r"https?://(?:www\.|maps\.)?(?:google\.[a-z.]+/maps|goo\.gl/maps|maps\.app\.goo\.gl)\S*",
        re.IGNORECASE,
    )
    # Regex allowing Order IDs of 4 to 32 letters, numbers, or hyphens (e.g., "BB1001").
    _ORDER_ID_RE = re.compile(r"^[A-Za-z0-9-]{4,32}$")
    # Global "escape hatch" words that always reset the chat back to the Main Menu.
    _RESET_COMMANDS = {"menu", "restart", "start"}
    # Casual greetings that open the Main Menu when not already in the middle of an order.
    _GREETING_WORDS = {"hi", "hello", "hey"}
    # Maximum number of design reference photos allowed per custom cake request.
    MAX_CUSTOM_CAKE_IMAGES = 3
    # Allowed custom cake weights in grams: 500, 1000, 1500, ..., 5000 (500 GM to 5 KG).
    CUSTOM_CAKE_WEIGHTS_G = tuple(range(500, 5001, 500))
    # Fixed list of flavour menu rows shown in the custom cake flow: (row_id, title, description).
    CUSTOM_CAKE_FLAVOURS = (
        ("cc_flv_choc_truffle", "Chocolate Truffle", "Rich ganache cake"),
        ("cc_flv_butterscotch", "Butterscotch", "Crunchy caramel flavour"),
        ("cc_flv_red_velvet", "Red Velvet", "Cream cheese frosting"),
        ("cc_flv_pineapple", "Pineapple", "Fresh & fruity classic"),
        ("cc_flv_vanilla", "Vanilla", "Light & classic sponge"),
        ("cc_flv_black_forest", "Black Forest", "Chocolate & cherry"),
        ("cc_flv_other", "Other", "Mention flavour in notes"),
    )

    # WHAT: Wires up all helper services needed during a WhatsApp conversation.
    # WHY:  So every method in ConversationFlow can talk to DB, WhatsApp, backend, media, and storage.
    # INPUTS:  `db` (Session): Active SQLAlchemy database session.
    # OUTPUTS: None.
    # HOW:  Saves `db`, loads config settings, and instantiates the 4 service clients.
    def __init__(self, db: Session):
        # Database session for reading/saving conversations, orders, custom cakes, and tickets.
        self.db = db
        # App configuration (env vars like catalogue PDF URL).
        self.settings = get_settings()
        # Sends WhatsApp replies to customers.
        self.wa = WhatsAppClient(db)
        # Reads products/variants and creates/tracks/cancels orders.
        self.backend = MainBackendClient(db)
        # Downloads photos sent by customers from Meta's servers.
        self.media = MediaService()
        # Uploads those photos privately to Supabase Storage.
        self.storage = SupabaseStorageService()

    # WHAT: Finds a customer's existing Conversation row, or creates a brand-new one at "WELCOME".
    # WHY:  Every phone number needs its own independent saved state so customers don't mix up carts.
    # INPUTS:  `phone` (str): Customer's WhatsApp phone number.
    # OUTPUTS: (Conversation): The customer's persisted Conversation database object.
    # HOW:  Queries by `whatsapp_number`; if none exists, inserts a new row with state="WELCOME" and empty context "{}".
    def _get_or_create_conv(self, phone: str) -> Conversation:
        # Look up the saved conversation for this phone number.
        conv = self.db.query(Conversation).filter(Conversation.whatsapp_number == phone).first()
        if not conv:
            # First-ever chat with this customer: start them on the WELCOME state with an empty JSON cart/context.
            conv = Conversation(whatsapp_number=phone, state="WELCOME", context_json="{}")
            self.db.add(conv)
            self.db.commit()
            # Refresh loads any database-generated fields (like `id` or timestamps).
            self.db.refresh(conv)
        return conv

    # WHAT: Updates the customer's current state (and optionally their saved context JSON) in the database.
    # WHY:  Committing right away guarantees the bot remembers the exact step even if the server restarts.
    # INPUTS:
    #   - `conv` (Conversation): The customer's Conversation row.
    #   - `state` (str): The new state name (e.g., "SELECT_QUANTITY").
    #   - `context` (dict | None): Optional dictionary to save as `context_json`. If None, keeps existing context.
    # OUTPUTS: None.
    # HOW:  Updates `conv.state`, serializes `context` to JSON text if passed, and commits to DB.
    def _set_state(self, conv: Conversation, state: str, context: dict | None = None) -> None:
        # Move the customer to the new state machine step.
        conv.state = state
        # Only overwrite `context_json` when the caller explicitly passes a new dict.
        if context is not None:
            conv.context_json = json.dumps(context)
        # Save immediately so the state change persists.
        self.db.commit()

    # WHAT: Filters a product's variants down to only those that are available AND have a real price.
    # WHY:  Prevents customers from selecting sold-out weights or unpriced placeholder items.
    # INPUTS:  `product` (dict): Product dictionary returned by `MainBackendClient`.
    # OUTPUTS: (list[dict]): List of sellable variant dictionaries.
    # HOW:  List comprehension checking `is_available` is True and `price` is not None.
    @staticmethod
    def _priced_available_variants(product: dict) -> list[dict]:
        return [
            v for v in product.get("variants", [])
            if v.get("is_available") and v.get("price") is not None
        ]

    # WHAT: Checks if a product variant has enough stock for the total requested quantity.
    # WHY:  Prevents overselling ready-made items while allowing made-to-order cakes without strict stock limits.
    # INPUTS:  `variant` (dict): Live variant info. `total_qty` (int): Existing cart qty + newly requested qty.
    # OUTPUTS: (tuple[bool, str]): `(True, "")` if okay, or `(False, user_friendly_error_message)`.
    # HOW:  Rejects if unavailable; allows immediately if made-to-order; otherwise compares `stock_quantity < total_qty`.
    @staticmethod
    def _check_variant_stock(variant: dict, total_qty: int) -> tuple[bool, str]:
        # First verify the variant wasn't marked unavailable by the admin.
        if not variant.get("is_available"):
            return False, f"Weight {variant.get('weight')} is currently unavailable."
        # Made-to-order cakes are baked fresh after ordering, so no stock limit check applies.
        if variant.get("is_made_to_order", True):
            return True, ""
        # Ready-made items check exact available stock count (if configured).
        stock = variant.get("stock_quantity")
        if stock is not None and stock < total_qty:
            return False, f"Sorry, only {stock} left in stock for {variant.get('weight')}."
        return True, ""

    # WHAT: Resets the customer to the MAIN_MENU state (clearing their temporary context) and sends the main menu list.
    # WHY:  Gives customers a clean starting point whenever they say "hi", type "menu", or finish/cancel a flow.
    # INPUTS:  `phone` (str): Customer phone number. `conv` (Conversation): Customer conversation row.
    # OUTPUTS: None.
    # HOW:  Calls `_set_state(conv, "MAIN_MENU", {})` and sends a 5-option WhatsApp interactive list.
    async def _send_main_menu(self, phone: str, conv: Conversation) -> None:
        # Transition to MAIN_MENU and wipe any old cart/temporary draft data.
        self._set_state(conv, "MAIN_MENU", {})
        # Send the 5-row interactive menu list inside WhatsApp.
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

    # WHAT: The central traffic controller for EVERY verified incoming WhatsApp message.
    # WHY:  Inspects who sent it, what type it is (text, button/list tap, photo, location),
    #       and which state the customer is currently in, then runs the exact matching step.
    # INPUTS:
    #   - `phone` (str): Sender's WhatsApp phone number.
    #   - `sender_name` (str): Sender's WhatsApp profile display name.
    #   - `message` (dict): Raw WhatsApp message JSON object (already passed dedup/ordering guards).
    # OUTPUTS: None (updates DB state and sends replies via `WhatsAppClient`).
    # HOW:
    #   1. Load/create customer's Conversation row and extract `msg_type`, `wa_msg_id`, and trimmed `text`.
    #   2. Ignore emoji reactions.
    #   3. Handle global commands (`menu`/`restart`/`start` resets & turns off human handoff; greetings open menu).
    #   4. If `human_handoff` is True, stay quiet so the human bakery staff can chat freely!
    #   5. Extract `reply_id` if the customer tapped a button or list row.
    #   6. Handle top-level menu option taps (`menu_order`, `menu_catalogue`, `menu_custom`, `menu_track`, etc.).
    #   7. Parse saved `context_json` and route into the matching `if conv.state == "..."` block.
    #   8. If nothing matched, keep the user on their current step with a gentle reminder (or show main menu).
    async def handle_message(self, phone: str, sender_name: str, message: dict) -> None:
        # Load this customer's saved state and context (or create a new WELCOME record).
        conv = self._get_or_create_conv(phone)
        # Message type from Meta: "text", "interactive", "image", "location", "reaction", etc.
        msg_type = message.get("type")
        # Unique WhatsApp message ID (reused later as an idempotency key when placing orders!).
        wa_msg_id = message.get("id")
        # Extract the text body only if it's a text message; strip extra leading/trailing spaces.
        text = message.get("text", {}).get("body", "").strip() if msg_type == "text" else ""

        # Ignore emoji reactions (e.g., customer reacting 👍 to a message) so we don't spam prompts.
        if msg_type == "reaction":
            return

        # Convert text to lowercase once for case-insensitive command/greeting checks.
        lower_text = text.lower()
        # Global reset escape hatch: typing "menu", "restart", or "start" always exits any flow
        # and turns OFF human handoff so the bot resumes control.
        if lower_text in self._RESET_COMMANDS:
            conv.human_handoff = False
            await self._send_main_menu(phone, conv)
            return

        # If customer says "hi/hello/hey" while idle (WELCOME or MAIN_MENU), show the main menu.
        if lower_text in self._GREETING_WORDS and not conv.human_handoff and conv.state in {"WELCOME", "MAIN_MENU"}:
            await self._send_main_menu(phone, conv)
            return

        # Human handoff guard: when a support ticket is active, the bot stays completely silent
        # so it doesn't interrupt the human bakery staff replying manually.
        if conv.human_handoff:
            return

        # Extract the ID of whichever button or list row the customer tapped (if interactive).
        reply_id = None
        if msg_type == "interactive":
            inter = message.get("interactive", {})
            # Meta stores button taps under `button_reply.id` and list taps under `list_reply.id`.
            reply_id = (
                inter.get("button_reply", {}).get("id")
                if inter.get("type") == "button_reply"
                else inter.get("list_reply", {}).get("id")
            )

        # --- Top-level Main Menu button/list actions ---
        # "Place an Order" (or legacy "menu_browse") opens the quick-pick product list.
        if reply_id in {"menu_browse", "menu_order"}:
            await self._show_products(phone, conv)
            return
        # "Browse from Catalogue" sends the PDF catalogue and waits for a GK-XX cake code.
        if reply_id == "menu_catalogue":
            await self._send_catalogue_pdf(phone, conv)
            return
        # "Custom Cake" starts the photo-upload custom cake wizard.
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
        # "Track My Order" moves to ORDER_TRACKING and asks for an Order ID.
        if reply_id == "menu_track":
            self._set_state(conv, "ORDER_TRACKING", {})
            await self.wa.send_text(phone, "Please enter your Order ID (e.g., BB1001):")
            return
        # "Cancel My Order" moves to ORDER_CANCELLATION and asks for an Order ID.
        if reply_id == "menu_cancel":
            self._set_state(conv, "ORDER_CANCELLATION", {})
            await self.wa.send_text(phone, "Please enter the Order ID you would like to cancel:")
            return
        # "Contact Support" moves to HUMAN_SUPPORT and asks the customer to describe their issue.
        if reply_id == "menu_support":
            self._set_state(conv, "HUMAN_SUPPORT", {})
            await self.wa.send_text(phone, "Please describe your issue and our bakery team will assist you shortly:")
            return

        # Parse the saved temporary conversation data (cart, selected product, date, notes) from JSON string to dict.
        context = json.loads(conv.context_json or "{}")

        # Catalogue code entry (either inside ENTER_CAKE_CODE state or direct GK-XX typed)
        # If the user is explicitly in the ENTER_CAKE_CODE step, look up whatever code they typed.
        if conv.state == "ENTER_CAKE_CODE" and text:
            await self._handle_cake_code_lookup(phone, conv, context, text)
            return

        # Shortcut: even from WELCOME/MAIN_MENU/BROWSE_PRODUCTS, if someone types "GK-01" directly, jump right into it!
        if conv.state in {"WELCOME", "MAIN_MENU", "BROWSE_PRODUCTS"} and text:
            direct_code = normalize_cake_code(text)
            if direct_code and direct_code.startswith("GK-"):
                await self._handle_cake_code_lookup(phone, conv, context, text)
                return

        # --- STATE: SELECT_WEIGHT (for PDF catalogue cakes with proportional weights like 1 KG, 1.5 KG...) ---
        if conv.state == "SELECT_WEIGHT" and reply_id and reply_id.startswith("wt_"):
            # Extract the gram integer from button/list ID like "wt_1500" -> 1500.
            try:
                selected_weight_g = int(reply_id.split("_", 1)[1])
            except ValueError:
                await self.wa.send_text(phone, "Invalid weight selection. Please pick a weight from the list.")
                return
            # Re-fetch live product info from the backend so prices/availability are always fresh.
            prod_ctx = context.get("selected_product") or {}
            product = await self.backend.get_product(prod_ctx.get("id")) if prod_ctx.get("id") else None
            options = (product or {}).get("weight_options") or []
            # Find the matching weight option dictionary for the chosen gram value.
            matched = next((o for o in options if o["weight_g"] == selected_weight_g), None)
            if not product or not product.get("available") or not matched:
                await self.wa.send_text(
                    phone,
                    "That weight is unavailable for this cake (below minimum weight or over 5 KG). Please choose from the options sent.",
                )
                return
            # Save the selected weight/price in context and advance to SELECT_QUANTITY.
            context["selected_weight"] = matched
            await self._prompt_quantity(phone, conv, context, product["name"], matched["weight"], matched["price"])
            return

        # --- STATE: BROWSE_PRODUCTS (picking a quick-pick cake from the menu list) ---
        if conv.state == "BROWSE_PRODUCTS" and reply_id and reply_id.startswith("prod_"):
            # Parse product database ID from list row ID like "prod_12" -> 12.
            try:
                prod_id = int(reply_id.split("_", 1)[1])
            except ValueError:
                await self.wa.send_text(phone, "Invalid product selection. Please choose an item from the menu.")
                return
            # Fetch fresh product + variants from the backend.
            product = await self.backend.get_product(prod_id)
            variants = self._priced_available_variants(product) if product else []
            if not product or not product.get("available") or not variants:
                await self.wa.send_text(phone, "Sorry, that product is currently unavailable. Please choose another.")
                return

            # Remember which product the customer picked.
            context["selected_product"] = {
                "id": product["id"],
                "product_code": product["product_code"],
                "name": product["name"],
            }
            # Shortcut: if there is only 1 weight variant, auto-select it and jump straight to quantity!
            if len(variants) == 1:
                v = variants[0]
                context["selected_variant"] = {
                    "id": v["id"],
                    "weight": v["weight"],
                    "price": v["price"],
                }
                await self._prompt_quantity(phone, conv, context, product["name"], v["weight"], v["price"])
                return

            # Otherwise move to SELECT_VARIANT and show weights as buttons (<=3) or list (>3, Meta limit!).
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
                                # Meta interactive lists allow up to 10 rows per section.
                                for v in variants[:10]
                            ],
                        }
                    ],
                )
            return

        # --- STATE: SELECT_VARIANT (choosing weight for a regular quick-pick product) ---
        if conv.state == "SELECT_VARIANT" and reply_id and reply_id.startswith("var_"):
            # Extract variant ID from button/list ID like "var_5" -> 5.
            try:
                selected_vid = int(reply_id.split("_", 1)[1])
            except ValueError:
                await self.wa.send_text(phone, "Invalid weight selection. Please choose a valid button.")
                return
            # Re-fetch product from backend so price and availability cannot be stale.
            prod_ctx = context.get("selected_product") or {}
            product = await self.backend.get_product(prod_ctx.get("id")) if prod_ctx.get("id") else None
            variants = self._priced_available_variants(product) if product else []
            # Find the chosen variant among live available variants.
            matched = next((v for v in variants if v["id"] == selected_vid), None)
            if not product or not product.get("available") or not matched:
                await self.wa.send_text(phone, "Sorry, that weight is no longer available. Please choose another product.")
                await self._show_products(phone, conv)
                return
            # Save chosen variant and ask how many they want.
            context["selected_variant"] = {
                "id": matched["id"],
                "weight": matched["weight"],
                "price": matched["price"],
            }
            await self._prompt_quantity(phone, conv, context, product["name"], matched["weight"], matched["price"])
            return

        # --- STATE: SELECT_QUANTITY ("1" button, "More" button, or typing a number directly) ---
        if conv.state == "SELECT_QUANTITY":
            # Fast tap for quantity = 1.
            if reply_id == "qty_1":
                await self._add_quantity_to_cart(phone, conv, context, 1)
                return
            # "More" transitions to SELECT_QUANTITY_CUSTOM and asks for a number between 2 and 50.
            if reply_id == "qty_more":
                self._set_state(conv, "SELECT_QUANTITY_CUSTOM", context)
                await self.wa.send_text(
                    phone,
                    "Please enter the quantity you would like (between *2 and 50*):",
                )
                return
            # Also accept if the customer simply types a number (e.g., "3") instead of tapping a button.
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

        # --- STATE: SELECT_QUANTITY_CUSTOM (waiting for a typed number 2..50) ---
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

        # --- STATE: SELECT_FULFILLMENT (Add More / Pickup / Home Delivery) ---
        if conv.state == "SELECT_FULFILLMENT":
            # Let customer add another cake to the same cart.
            if reply_id == "add_more":
                await self._show_products(phone, conv)
                return
            if reply_id in {"checkout_pickup", "checkout_delivery"}:
                # Store "pickup" or "delivery" in context and advance to COLLECT_CUSTOMER_DETAILS.
                fulfilment = "pickup" if reply_id == "checkout_pickup" else "delivery"
                context["fulfilment_type"] = fulfilment
                self._set_state(conv, "COLLECT_CUSTOMER_DETAILS", context)
                if fulfilment == "pickup":
                    # Pickup goes straight to picking a date/time slot.
                    await self._send_date_picker(
                        phone,
                        conv,
                        "COLLECT_CUSTOMER_DETAILS",
                        context,
                        fulfilment_label="Pickup",
                    )
                else:
                    # Delivery asks for a GPS location pin (or Google Maps link) first.
                    await self.wa.send_location_request(
                        phone,
                        "Please share your delivery location using the button below (or paste a Google Maps link).",
                    )
                return

        # --- STATE: COLLECT_CUSTOMER_DETAILS (Pickup date/time OR Delivery location pin/link) ---
        if conv.state == "COLLECT_CUSTOMER_DETAILS":
            fulfilment = context.get("fulfilment_type", "pickup")

            if fulfilment == "delivery":
                # Try reading a Google Maps URL from either a WhatsApp GPS pin or pasted text.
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
                # Location saved! Move to COLLECT_DELIVERY_TIME and ask for delivery date.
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
            # For pickup, delegate date/slot handling to our shared scheduling helper.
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

        # --- STATE: COLLECT_DELIVERY_TIME (Delivery date & 2-hour slot picker) ---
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

        # --- STATE: AWAITING_CONFIRMATION (Final Confirm Order / Cancel step) ---
        if conv.state == "AWAITING_CONFIRMATION":
            if reply_id == "confirm_order":
                # Idempotency key ensures tapping "Confirm" twice / webhook retry NEVER creates two orders.
                idempotency_key = f"wa:{phone}:{wa_msg_id}" if wa_msg_id else None
                try:
                    # Ask the backend client to validate live prices/stock and create the real Order in DB.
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
                    # Order validation failed (e.g., item sold out at last second) — reset and explain cleanly.
                    self._set_state(conv, "MAIN_MENU", {})
                    await self.wa.send_text(phone, f"Could not place order: {exc}\n\nType *menu* to start again.")
                    return

                # Order created! Clear cart/context and return state machine to MAIN_MENU.
                self._set_state(conv, "MAIN_MENU", {})
                # Look up customer profile to personalize the message/payment link.
                customer = self.db.query(Customer).filter(Customer.whatsapp_number == phone).first()
                customer_name = sender_name or (customer.name if customer else None) or "Customer"
                # Format rupee amount WITHOUT "₹" (for templates that already include "₹").
                plain_amount = format_plain_amount(order["final_total"])

                # If Razorpay online payments are configured, generate and send a payment link!
                rzp = RazorpayService(self.db)
                if rzp.is_configured:
                    # Load the full SQLAlchemy Order object needed by RazorpayService.
                    order_obj = (
                        self.db.query(Order)
                        .filter(Order.order_number == order["order_id"])
                        .first()
                    )
                    # Ask Razorpay to create a short payment URL for this order.
                    link = await rzp.create_payment_link(order_obj, customer) if order_obj else None
                    if link and link.get("short_url"):
                        await self.wa.send_text(
                            phone,
                            "Please complete your payment to confirm your order:\n\n"
                            f"Order ID: *{order['order_id']}*\n"
                            f"Amount: *₹{plain_amount}*\n\n"
                            f"Pay securely via Razorpay:\n{link['short_url']}\n\n"
                            "As soon as payment is done, you'll receive your payment receipt and order confirmation here.",
                        )
                    else:
                        # Payment link API failed temporarily — tell customer the bakery team will follow up.
                        await self.wa.send_text(
                            phone,
                            f"Order *{order['order_id']}* received (₹{plain_amount}).\n\n"
                            "We couldn't generate your payment link right now. Our bakery team will share it with you shortly.",
                        )
                    return

                # If Razorpay is NOT configured, send the official Meta-approved `order_received` template.
                fallback_text = (
                    f"Order received! Order ID: *{order['order_id']}*\n"
                    f"Total: ₹{order['final_total']:.2f}\n"
                    f"Status: {order['status']}\n\n"
                    "Our bakery team will confirm your order shortly. Type *menu* anytime to return to the main menu."
                )
                tpl_service = TemplateService(self.db)
                # Reuse the same WhatsAppClient instance (same DB session).
                tpl_service.client = self.wa
                await tpl_service.send_notification(
                    whatsapp_number=phone,
                    template_name="order_received",
                    variables=[customer_name, order["order_id"], plain_amount],
                    fallback_text=fallback_text,
                    force_template=True,
                )
                return
            # Customer tapped "Cancel" — return cleanly to the main menu.
            if reply_id == "cancel_flow":
                await self._send_main_menu(phone, conv)
                return

        # Global cancel button for every step of the Custom Cake wizard.
        # Marks any half-finished DB draft as CANCELLED so it won't clutter the admin dashboard.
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

        # --- STATE: CUSTOM_CAKE_IMAGE_PENDING (uploading 1 to 3 reference photos) ---
        if conv.state == "CUSTOM_CAKE_IMAGE_PENDING":
            # Count how many reference photos have already been saved for this draft.
            image_count = int(context.get("image_count") or 0)
            # Customer tapped "Done Uploading" — proceed only if at least 1 photo exists.
            if reply_id == "cc_done_images":
                if image_count < 1:
                    await self.wa.send_text(
                        phone,
                        "Please send at least *1 reference photo* of your cake design before continuing.",
                    )
                    return
                await self._send_custom_cake_weight_list(phone, conv, context)
                return

            # Reject non-image messages gracefully without losing already uploaded photos.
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

            # If customer already hit the 3-photo limit, politely move them forward to weight selection.
            if image_count >= self.MAX_CUSTOM_CAKE_IMAGES:
                await self._send_custom_cake_weight_list(
                    phone,
                    conv,
                    context,
                    lead_in=f"Maximum {self.MAX_CUSTOM_CAKE_IMAGES} photos already saved. Let's pick your cake weight!",
                )
                return

            # Extract Meta's media ID and optional photo caption.
            image_obj = message.get("image") or {}
            media_id = image_obj.get("id")
            caption = str(image_obj.get("caption") or "").strip()
            try:
                # 1. Download raw image bytes from WhatsApp servers.
                raw_bytes = await self.media.download_whatsapp_media(media_id)
                # 2. Verify it's a safe image format & acceptable size (prevents malicious/corrupt uploads).
                valid, mime_or_err, ext = validate_image_bytes(raw_bytes)
                if not valid:
                    await self.wa.send_text(phone, mime_or_err)
                    return
                # 3. Upload the image privately to Supabase Storage so it never expires.
                storage_path = await self.storage.upload_custom_cake_image(raw_bytes, mime_or_err, ext)
            except Exception:
                # Catch download/upload failures cleanly so the customer can retry sending the photo.
                await self.wa.send_text(phone, "Sorry, we couldn't process that image. Please try sending it again.")
                return

            # Find the existing CustomCakeRequest draft for this chat, or create a brand-new draft.
            req_code = context.get("request_code")
            req = (
                self.db.query(CustomCakeRequest)
                .filter(CustomCakeRequest.request_code == req_code, CustomCakeRequest.whatsapp_number == phone)
                .first()
                if req_code
                else None
            )
            if not req:
                # Generate a short readable code like "BB-CUSTOM-4F9A2C".
                req_code = f"BB-CUSTOM-{uuid.uuid4().hex[:6].upper()}"
                req = CustomCakeRequest(
                    request_code=req_code,
                    whatsapp_number=phone,
                    customer_name=context.get("sender_name") or sender_name,
                    # Status stays DETAILS_PENDING until customer finishes and submits the wizard.
                    status="DETAILS_PENDING",
                )
                self.db.add(req)
                # Flush assigns `req.id` so the child CustomCakeImage row can link to it.
                self.db.flush()

            # Save metadata about the uploaded Supabase image (NOT the raw file!) in the database.
            self.db.add(
                CustomCakeImage(
                    request_id=req.id,
                    storage_path=storage_path,
                    mime_type=mime_or_err,
                    file_size_bytes=len(raw_bytes),
                )
            )
            self.db.commit()

            # Update photo counter and collect any caption text in the conversation context.
            image_count += 1
            captions = list(context.get("captions") or [])
            if caption:
                captions.append(caption)
            context["request_code"] = req_code
            context["image_count"] = image_count
            context["captions"] = captions

            # Auto-advance to weight selection once the 3rd photo is saved.
            if image_count >= self.MAX_CUSTOM_CAKE_IMAGES:
                await self._send_custom_cake_weight_list(
                    phone,
                    conv,
                    context,
                    lead_in=f"Photo {image_count}/{self.MAX_CUSTOM_CAKE_IMAGES} saved! Now let's select your cake weight.",
                )
                return

            # Otherwise keep waiting for more photos or a tap on "Done Uploading".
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

        # --- STATE: CUSTOM_CAKE_WEIGHT (picking desired weight from 500 GM to 5 KG) ---
        if conv.state == "CUSTOM_CAKE_WEIGHT":
            if reply_id and reply_id.startswith("cc_wt_"):
                # Parse gram value from row ID like "cc_wt_1500" -> 1500.
                try:
                    weight_g = int(reply_id.split("_", 2)[2])
                except (ValueError, IndexError):
                    await self.wa.send_text(phone, "Invalid weight selection. Please pick a weight from the list.")
                    return
                # Confirm the chosen weight is one of our allowed 500g..5000g options.
                if weight_g not in self.CUSTOM_CAKE_WEIGHTS_G:
                    await self.wa.send_text(phone, "Please select a valid weight from 500 GM to 5 KG.")
                    return
                # Save formatted weight label (e.g., "1.5 KG") and ask for flavour next.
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

        # --- STATE: CUSTOM_CAKE_FLAVOUR (picking cake flavour from list) ---
        if conv.state == "CUSTOM_CAKE_FLAVOUR":
            # Build a quick lookup map: {"cc_flv_vanilla": "Vanilla", ...}.
            flavour_map = {fid: title for fid, title, _ in self.CUSTOM_CAKE_FLAVOURS}
            if reply_id in flavour_map:
                chosen_flavour = flavour_map[reply_id]
                context["flavour"] = chosen_flavour
                # Advance to optional notes/details step.
                self._set_state(conv, "CUSTOM_CAKE_DETAILS", context)
                # Remind the customer to write their flavour if they selected "Other".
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

        # --- STATE: CUSTOM_CAKE_DETAILS (free-text notes or "skip") ---
        if conv.state == "CUSTOM_CAKE_DETAILS" and text:
            # Typing "skip" stores an empty note string; otherwise save the customer's exact instructions.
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

        # --- STATE: CUSTOM_CAKE_FULFILMENT (Pickup vs Home Delivery) ---
        if conv.state == "CUSTOM_CAKE_FULFILMENT":
            if reply_id in {"cc_fulfil_pickup", "cc_fulfil_delivery"}:
                fulfilment = "pickup" if reply_id == "cc_fulfil_pickup" else "delivery"
                context["fulfilment_type"] = fulfilment
                self._set_state(conv, "CUSTOM_CAKE_FULFILMENT_DETAILS", context)
                if fulfilment == "pickup":
                    # Pickup jumps straight to date/time slot picker.
                    await self._send_date_picker(
                        phone,
                        conv,
                        "CUSTOM_CAKE_FULFILMENT_DETAILS",
                        context,
                        fulfilment_label="Pickup",
                    )
                else:
                    # Delivery asks for a GPS pin or Google Maps link first.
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

        # --- STATE: CUSTOM_CAKE_FULFILMENT_DETAILS (Pickup date/slot OR Delivery location) ---
        if conv.state == "CUSTOM_CAKE_FULFILMENT_DETAILS":
            fulfilment = context.get("fulfilment_type", "pickup")
            if fulfilment == "delivery":
                # Extract Google Maps link from location pin or pasted message.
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
                # Now move to delivery date/time picker.
                await self._send_date_picker(
                    phone,
                    conv,
                    "CUSTOM_CAKE_DELIVERY_TIME",
                    context,
                    fulfilment_label="Delivery",
                    intro_prefix="Location saved! ",
                )
                return
            # Pickup date/slot input handled by the shared scheduling helper.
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

        # --- STATE: CUSTOM_CAKE_DELIVERY_TIME (Delivery date & 2-hour slot for custom cake) ---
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

        # --- STATE: CUSTOM_CAKE_CONFIRM (Submitting the request for admin price quote) ---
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
                # Safety check: if the draft vanished somehow, send user back to main menu.
                if not req:
                    await self._send_main_menu(phone, conv)
                    return

                # Gather final values and save them on the CustomCakeRequest DB row.
                fulfilment = context.get("fulfilment_type", "pickup")
                fulfilment_details = str(context.get("fulfilment_details") or "").strip()
                notes_combined = self._combine_custom_cake_notes(context, include_fulfilment=True)

                # Slice strings to match database column max lengths so DB inserts never fail.
                req.weight = str(context.get("weight") or "")[:40] or None
                req.flavour = str(context.get("flavour") or "")[:80] or None
                req.fulfilment_type = fulfilment[:20]
                req_time = str(context.get("requested_datetime") or "").strip()
                if req_time:
                    req.required_date = req_time[:60]
                elif fulfilment == "pickup" and fulfilment_details:
                    req.required_date = fulfilment_details[:60]
                req.special_instructions = notes_combined or None
                # Move status from DETAILS_PENDING -> QUOTE_PENDING so bakery admin sees it ready to quote!
                req.status = "QUOTE_PENDING"
                self.db.commit()

                # Reset conversation to MAIN_MENU and confirm submission.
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

        # --- STATE: CUSTOM_CAKE_APPROVAL_PENDING (Customer accepts/rejects admin's quoted price) ---
        if conv.state == "CUSTOM_CAKE_APPROVAL_PENDING" and reply_id in {"accept_quote", "reject_quote"}:
            req_code = context.get("request_code")
            req = self.db.query(CustomCakeRequest).filter(CustomCakeRequest.request_code == req_code).first()
            if not req:
                await self._send_main_menu(phone, conv)
                return
            if reply_id == "accept_quote":
                # Convert the accepted custom cake request into a real Order in the backend!
                order = await self.backend.create_order_from_custom_cake(
                    req_code, {"whatsapp_number": phone, "quoted_price": float(req.quoted_price or 0)}
                )
                req.status = "ORDER_CREATED"
                req.main_backend_order_id = order["order_id"]
                self.db.commit()
                self._set_state(conv, "MAIN_MENU", {})
                await self.wa.send_text(phone, f"Quotation accepted! Your custom cake order *{order['order_id']}* is confirmed.")
            else:
                # Customer declined the price quote — mark request REJECTED and return to menu.
                req.status = "REJECTED"
                self.db.commit()
                self._set_state(conv, "MAIN_MENU", {})
                await self.wa.send_text(phone, "Quotation declined. Type *menu* anytime if you'd like to start a new request.")
            return

        # --- STATE: ORDER_TRACKING (Customer enters Order ID like BB1001 to check status) ---
        if conv.state == "ORDER_TRACKING":
            # Validate format before querying the backend.
            if not text or not self._looks_like_order_id(text):
                await self.wa.send_text(
                    phone,
                    "Please enter a valid Order ID (e.g., *BB1001*) to track your order, or type *menu* to cancel.",
                )
                return
            # Pass `phone` so customers can ONLY view their own orders (privacy/security check!).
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

        # --- STATE: ORDER_CANCELLATION (Customer enters Order ID to cancel) ---
        if conv.state == "ORDER_CANCELLATION":
            if not text or not self._looks_like_order_id(text):
                await self.wa.send_text(
                    phone,
                    "Please enter a valid Order ID (e.g., *BB1001*) to cancel your order, or type *menu* to go back.",
                )
                return
            # Ask backend to cancel (backend also checks ownership and whether status allows cancellation).
            result = await self.backend.cancel_order(text, phone)
            self._set_state(conv, "MAIN_MENU", {})
            if result.get("cancelled"):
                await self.wa.send_text(phone, f"Order *{text}* has been cancelled.")
            else:
                await self.wa.send_text(phone, f"Could not cancel order: {result.get('reason', 'Unknown error')}")
            return

        # --- STATE: HUMAN_SUPPORT (Logs ticket and pauses bot so staff can reply directly) ---
        if conv.state == "HUMAN_SUPPORT":
            # If they just typed "hi", gently ask for their actual issue description.
            if lower_text in self._GREETING_WORDS:
                await self.wa.send_text(
                    phone,
                    "Hi! Please briefly describe your issue (for example, your order ID or question) so our bakery team can help you right away.\n\nType *menu* anytime to cancel.",
                )
                return
            # Ignore empty messages or pure emoji/punctuation without any letters/digits.
            if not text or not any(ch.isalnum() for ch in text):
                await self.wa.send_text(
                    phone,
                    "Please describe your issue in a short message so our bakery team can assist you, or type *menu* to cancel.",
                )
                return
            # Save the support ticket and turn ON `human_handoff` so the bot stays quiet until reset.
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
        # Look up the matching gentle reminder for the user's current step.
        prompt = state_prompts.get(conv.state)
        if prompt:
            await self.wa.send_text(phone, prompt)
            return

        # Ultimate fallback (e.g., brand new WELCOME user sent something unexpected): show the main menu.
        await self._send_main_menu(phone, conv)

    # ==========================================================================
    # METHOD: _send_catalogue_pdf
    # WHAT: Sends the BakeBridge PDF cake catalogue and moves the customer to ENTER_CAKE_CODE.
    # WHY:  So customers can view all ~150 cake designs in the PDF and reply with a code (e.g. GK-01).
    # INPUTS:  `phone` (str): Customer phone number. `conv` (Conversation): Conversation row.
    # OUTPUTS: None.
    # HOW:  Keeps existing context (cart intact!), switches state to ENTER_CAKE_CODE,
    #       sends the PDF document if a URL is configured, then sends clear reply instructions.
    # ==========================================================================
    async def _send_catalogue_pdf(self, phone: str, conv: Conversation) -> None:
        # Preserve any items already in the customer's cart while switching states.
        context = json.loads(conv.context_json or "{}")
        self._set_state(conv, "ENTER_CAKE_CODE", context)
        # Resolve the configured public URL for the PDF catalogue.
        pdf_url = self.settings.resolved_catalogue_pdf_url
        if pdf_url:
            # Send the PDF file directly inside WhatsApp.
            await self.wa.send_document(
                to=phone,
                document_url=pdf_url,
                filename="BakeBridge-Catalogue.pdf",
                caption="BakeBridge Cake Catalogue",
            )
        # Explain how to order by typing the cake code.
        await self.wa.send_text(
            phone,
            "Here is our cake catalogue!\n\n"
            "To order, just reply with the cake code (for example, *GK-01*).\n"
            "We'll show you all available weights up to 5 KG with prices.",
        )

    # ==========================================================================
    # METHOD: _handle_cake_code_lookup
    # WHAT: Looks up a typed cake code (like "gk 1" -> "GK-01") and displays its weight/price options.
    # WHY:  Customers may type codes in messy ways ("gk1", "GK 01"). Normalizing and checking
    #       live backend pricing handles both catalogue cakes AND quick-pick products smoothly.
    # INPUTS:  `phone` (str), `conv` (Conversation), `context` (dict), `raw_text` (str): Typed text.
    # OUTPUTS: None.
    # HOW:
    #   1. Normalize the typed text with `normalize_cake_code()`.
    #   2. Fetch the product by code from `MainBackendClient`.
    #   3. If it's a normal quick-pick product, show its variants (or jump to quantity if only 1).
    #   4. If it's a PDF catalogue cake, show its proportional weight options up to 5 KG
    #      as buttons (<=3) or list (>3, Meta limit). If unpriced, mark as "price on request".
    # ==========================================================================
    async def _handle_cake_code_lookup(
        self,
        phone: str,
        conv: Conversation,
        context: dict,
        raw_text: str,
    ) -> None:
        # Clean up variations like "gk 1" or "GK01" into standard "GK-01".
        code = normalize_cake_code(raw_text)
        if not code:
            await self.wa.send_text(
                phone,
                "Please reply with a valid cake code from the catalogue (for example, *GK-01*), or type *menu* to go back.",
            )
            return

        # Query backend for the cake matching this code.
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
            # Remember selected quick-pick product.
            context["selected_product"] = {
                "id": product["id"],
                "product_code": product["product_code"],
                "name": product["name"],
                "is_catalogue_item": False,
            }
            # Auto-select if only 1 variant exists.
            if len(variants) == 1:
                v = variants[0]
                context["selected_variant"] = {"id": v["id"], "weight": v["weight"], "price": v["price"]}
                await self._prompt_quantity(phone, conv, context, product["name"], v["weight"], v["price"])
                return
            # Otherwise ask the customer to pick a weight variant (max 3 buttons per Meta API).
            self._set_state(conv, "SELECT_VARIANT", context)
            await self.wa.send_buttons(
                phone,
                f"Select weight for *{product['name']}*:",
                [(f"var_{v['id']}", f"{v['weight']} ₹{v['price']:.0f}") for v in variants[:3]],
            )
            return

        # Catalogue cake branch: check calculated proportional weight options (min weight -> 5 KG).
        options = product.get("weight_options") or []
        if not product.get("available") or not options:
            # Unpriced catalogue cakes require a manual quote from bakery support.
            await self.wa.send_text(
                phone,
                f"Cake *{code}* is currently *price on request*.\n"
                "Please type *menu* and tap *Contact Support* for a quote, or reply with another cake code.",
            )
            return

        # Save the selected catalogue cake in conversation context.
        context["selected_product"] = {
            "id": product["id"],
            "product_code": product["product_code"],
            "name": product["name"],
            "is_catalogue_item": True,
        }

        # If only 1 weight exists (e.g., min weight is 5 KG), auto-select it and ask quantity.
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

        # Move to SELECT_WEIGHT and display buttons (<=3) or list (>3, capped at 10 rows per Meta limit).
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

    # ==========================================================================
    # METHOD: _show_products
    # WHAT: Displays the quick-pick bakery menu as a WhatsApp list, plus a link to the PDF catalogue.
    # WHY:  Meta lists hold max 10 rows per section — so we show up to 9 quick-pick items
    #       and reserve row #10 for "Browse from Catalogue" (which opens all 150 PDF cakes).
    # INPUTS:  `phone` (str), `conv` (Conversation).
    # OUTPUTS: None.
    # HOW:  Fetches products, filters out catalogue items, builds up to 9 rows with price previews,
    #       appends the catalogue PDF row, transitions to BROWSE_PRODUCTS, and sends the list.
    # ==========================================================================
    async def _show_products(self, phone: str, conv: Conversation) -> None:
        # Load all products from the backend.
        products = await self.backend.get_products()
        # Keep only regular quick-pick cakes (catalogue items are accessed via the PDF code flow).
        quick_picks = [p for p in products if not p.get("is_catalogue_item")]
        # Move state to BROWSE_PRODUCTS while keeping any existing cart intact.
        self._set_state(conv, "BROWSE_PRODUCTS", json.loads(conv.context_json or "{}"))
        rows = []
        # Take at most 9 products so row #10 can always be "Browse from Catalogue".
        for p in quick_picks[:9]:
            variants = self._priced_available_variants(p)
            if len(variants) > 1:
                # Show starting price when multiple weights exist.
                min_price = min(v["price"] for v in variants)
                desc = f"{len(variants)} weights from ₹{min_price:.0f}"
            elif variants:
                # Single weight: show exact weight and price.
                desc = f"{variants[0]['weight']} - ₹{variants[0]['price']:.2f}"
            else:
                desc = "Unavailable"
            rows.append({
                "id": f"prod_{p['id']}",
                # Meta enforces a 24-character limit on list row titles.
                "title": p["name"][:24],
                "description": desc,
            })
        # Always include row #10 linking to the full PDF catalogue.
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

    # ==========================================================================
    # METHOD: _prompt_quantity
    # WHAT: Moves the customer to SELECT_QUANTITY and asks "1" vs "More".
    # WHY:  Most bakery orders are quantity 1, so giving a one-tap "1" button speeds up checkout.
    # INPUTS:  `phone`, `conv`, `context`, `product_name`, `weight_label`, `price`, optional `extra_line`.
    # OUTPUTS: None.
    # HOW:  Saves SELECT_QUANTITY state and sends two reply buttons: qty_1 and qty_more.
    # ==========================================================================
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

    # ==========================================================================
    # METHOD: _add_quantity_to_cart
    # WHAT: Adds the chosen item + weight + quantity into the customer's JSON cart in `context`.
    # WHY:  Supports multi-item carts, merges duplicates (same cake + same weight adds quantity),
    #       and re-checks live availability/stock right before adding.
    # INPUTS:  `phone`, `conv`, `context`, `qty` (int).
    # OUTPUTS: None.
    # HOW:
    #   1. Re-fetch the live product from backend.
    #   2. Handle catalogue items (matched by `selected_weight_g`) vs regular items (`variant_id` + stock check).
    #   3. Merge into existing cart row if already present, otherwise append a new cart row.
    #   4. Clear temporary `selected_*` keys, move to SELECT_FULFILLMENT, and send Add More / Pickup / Delivery buttons.
    # ==========================================================================
    async def _add_quantity_to_cart(
        self,
        phone: str,
        conv: Conversation,
        context: dict,
        qty: int,
    ) -> None:
        # Re-fetch product live so we never add a cake that was just disabled by admin.
        prod_ctx = context.get("selected_product") or {}
        product = await self.backend.get_product(prod_ctx.get("id")) if prod_ctx.get("id") else None
        if not product or not product.get("available"):
            await self.wa.send_text(phone, "Sorry, that item is no longer available.")
            await self._send_main_menu(phone, conv)
            return

        # Load the customer's current cart list (empty list if first item).
        cart = context.get("cart", [])
        # --- Branch A: Catalogue cake (weight identified by grams) ---
        if product.get("is_catalogue_item"):
            wt_ctx = context.get("selected_weight") or {}
            # Confirm chosen weight option is still available live.
            matched = next(
                (o for o in (product.get("weight_options") or []) if o["weight_g"] == wt_ctx.get("weight_g")),
                None,
            )
            if not matched:
                await self.wa.send_text(phone, "Selected weight is no longer available. Please choose again.")
                await self._send_catalogue_pdf(phone, conv)
                return
            # Check if this exact cake + weight is already in the cart.
            existing_item = next(
                (
                    i for i in cart
                    if i.get("product_id") == product["id"]
                    and i.get("selected_weight_g") == matched["weight_g"]
                ),
                None,
            )
            if existing_item:
                # Same cake + weight already in cart: just add to its quantity.
                existing_item["quantity"] += qty
            else:
                # Brand new line item in cart.
                cart.append({
                    "product_id": product["id"],
                    "product_code": product["product_code"],
                    "is_catalogue_item": True,
                    "selected_weight_g": matched["weight_g"],
                    "weight": matched["weight"],
                    "name": product["name"],
                    "quantity": qty,
                })
            # Save updated cart and remove temporary selection keys.
            context["cart"] = cart
            context.pop("selected_product", None)
            context.pop("selected_weight", None)
            # Move to SELECT_FULFILLMENT so user can add more items or check out.
            self._set_state(conv, "SELECT_FULFILLMENT", context)
            await self.wa.send_buttons(
                phone,
                f"Added {qty} x {product['name']} ({matched['weight']}, ₹{matched['price']:.2f} each) to your cart.\n\nWould you like to add more items or proceed?",
                [("add_more", "Add More"), ("checkout_pickup", "Pickup"), ("checkout_delivery", "Home Delivery")],
            )
            return

        # --- Branch B: Regular quick-pick item (weight identified by variant_id) ---
        var_ctx = context.get("selected_variant") or {}
        variants = self._priced_available_variants(product)
        live_variant = next((v for v in variants if v["id"] == var_ctx.get("id")), None)
        if not live_variant:
            await self.wa.send_text(phone, "Sorry, that item is no longer available.")
            await self._send_main_menu(phone, conv)
            return

        # Check if this product + variant is already in the cart.
        existing_item = next(
            (i for i in cart if i.get("product_id") == product["id"] and i.get("variant_id") == live_variant["id"]),
            None,
        )
        # Verify combined quantity (already in cart + new qty) does not exceed live stock.
        combined_qty = (existing_item["quantity"] if existing_item else 0) + qty
        ok, stock_msg = self._check_variant_stock(live_variant, combined_qty)
        if not ok:
            await self.wa.send_text(phone, stock_msg)
            return

        if existing_item:
            # Update quantity on existing cart row.
            existing_item["quantity"] = combined_qty
        else:
            # Add a new cart row.
            cart.append({
                "product_id": product["id"],
                "product_code": product["product_code"],
                "variant_id": live_variant["id"],
                "weight": live_variant["weight"],
                "name": product["name"],
                "quantity": qty,
            })
        # Persist updated cart, clear temporary selection keys, and ask Add More / Pickup / Delivery.
        context["cart"] = cart
        context.pop("selected_product", None)
        context.pop("selected_variant", None)
        self._set_state(conv, "SELECT_FULFILLMENT", context)
        await self.wa.send_buttons(
            phone,
            f"Added {qty} x {product['name']} ({live_variant['weight']}) to your cart.\n\nWould you like to add more items or proceed?",
            [("add_more", "Add More"), ("checkout_pickup", "Pickup"), ("checkout_delivery", "Home Delivery")],
        )

    # ==========================================================================
    # METHOD: _send_order_summary
    # WHAT: Re-validates every item in the cart against live backend prices/stock and shows the final summary.
    # WHY:  Never trust prices stored earlier in a cart — a bakery admin might update a price or mark
    #       something sold out while the customer was picking a delivery time.
    # INPUTS:  `phone`, `conv`, `context`.
    # OUTPUTS: None.
    # HOW:  Loops over `cart`, re-fetches live price/stock for each item, totals the bill,
    #       trims to Meta's 1024-char button body limit, sets state AWAITING_CONFIRMATION,
    #       and sends Confirm Order / Cancel buttons.
    # ==========================================================================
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
        # Re-verify every cart item against live backend data before showing the bill.
        for item in cart:
            prod = await self.backend.get_product(item["product_id"])
            if not prod or not prod.get("available"):
                await self.wa.send_text(
                    phone,
                    f"Sorry, *{item.get('name', 'an item')}* ({item.get('weight', '')}) is no longer available. Please restart your order.",
                )
                await self._send_main_menu(phone, conv)
                return

            # Catalogue cake line item calculation.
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

            # Regular quick-pick line item calculation + stock check.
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
        # For delivery, show the preferred slot on a separate line (pickup already puts it in fulfilment_details).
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
        # Meta limits interactive button body text to 1024 characters.
        if len(summary) > 1024:
            summary = summary[:1021] + "..."
        self._set_state(conv, "AWAITING_CONFIRMATION", context)
        await self.wa.send_buttons(
            phone,
            summary,
            [("confirm_order", "Confirm Order"), ("cancel_flow", "Cancel")],
        )

    # ==========================================================================
    # METHOD: _send_date_picker
    # WHAT: Sends a WhatsApp list of the next 7 available dates plus an "Other Date" option.
    # WHY:  Shared by BOTH regular orders and custom cakes for both pickup and delivery.
    # INPUTS:  `phone`, `conv`, `state_name`, `context`, `fulfilment_label`, `intro_prefix`.
    # OUTPUTS: None.
    # HOW:  Clears old date flags, saves state, builds 7 date rows + "date_other", and sends the list.
    # ==========================================================================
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
        # Clear any previously picked date or "Other Date" typing flag.
        context.pop("selected_date", None)
        context.pop("awaiting_other_date", None)
        self._set_state(conv, state_name, context)
        # Build up to 7 upcoming available dates (respecting Meta's 24/72 char limits).
        rows = [
            {"id": iso_id, "title": title[:24], "description": desc[:72]}
            for iso_id, title, desc in get_available_date_options(days=7)
        ]
        # Add an option allowing the customer to type a date further in the future.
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

    # ==========================================================================
    # METHOD: _send_time_slot_picker
    # WHAT: Sends the available 2-hour pickup/delivery time slots for a chosen date.
    # WHY:  Filters out past hours and respects the bakery's 2-hour prep time + 9 AM - 10 PM hours.
    # INPUTS:  `phone`, `conv`, `state_name`, `context`, `target_date` (date), `fulfilment_label`.
    # OUTPUTS: None.
    # HOW:  Gets valid slots for `target_date`; if none remain today, sends date picker again.
    #       Otherwise saves `selected_date` as ISO string and sends the slot list + "Change Date".
    # ==========================================================================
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
        # Ask the scheduling helper which 2-hour windows are still valid for this date.
        slots = get_available_time_slots(target_date)
        if not slots:
            # No slots left (e.g., too late tonight) — politely re-show the date picker.
            await self._send_date_picker(
                phone,
                conv,
                state_name,
                context,
                fulfilment_label=fulfilment_label,
                intro_prefix="No slots remain for that date. ",
            )
            return
        # Save the selected date as ISO text (e.g., "2026-12-25") in JSON context.
        context["selected_date"] = target_date.isoformat()
        context.pop("awaiting_other_date", None)
        self._set_state(conv, state_name, context)
        rows = [
            {"id": slot_id, "title": label[:24], "description": f"{target_date.day} {target_date.strftime('%b %Y')}"}
            for slot_id, label in slots
        ]
        # Allow customer to go back and change the date easily.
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

    # ==========================================================================
    # METHOD: _complete_schedule_selection
    # WHAT: Saves the final chosen date+slot and moves to either Custom Cake Confirm or Order Summary.
    # WHY:  Avoids duplicating the final scheduling transition across 4 different states.
    # INPUTS:  `phone`, `conv`, `context`, `formatted_slot` (str), `fulfilment` (str), `is_custom_cake` (bool).
    # OUTPUTS: None.
    # HOW:  Cleans temporary picker keys, saves `requested_datetime` (and `fulfilment_details` for pickup),
    #       then either shows the Custom Cake summary or calls `_send_order_summary()`.
    # ==========================================================================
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
        # Remove temporary date-picker flags now that a valid slot is locked in.
        context.pop("selected_date", None)
        context.pop("awaiting_other_date", None)
        # For pickup orders, the slot IS the fulfilment detail (delivery keeps the Maps link there).
        if fulfilment == "pickup":
            context["fulfilment_details"] = formatted_slot
        context["requested_datetime"] = formatted_slot

        if is_custom_cake:
            # Custom cake: show summary with Submit Request / Cancel buttons.
            summary = self._build_custom_cake_summary(context)
            self._set_state(conv, "CUSTOM_CAKE_CONFIRM", context)
            await self.wa.send_buttons(
                phone,
                summary,
                [("cc_submit", "Submit Request"), ("cancel_flow", "Cancel")],
            )
            return
        # Regular order: re-validate cart prices/stock and show Order Summary.
        await self._send_order_summary(phone, conv, context)

    # ==========================================================================
    # METHOD: _handle_schedule_input
    # WHAT: Shared handler for EVERY date/time picker tap or typed date/time string.
    # WHY:  Both regular orders and custom cakes use the exact same date & slot logic.
    # INPUTS:  `phone`, `conv`, `context`, `reply_id`, `text`, `fulfilment`, `state_name`, `is_custom_cake`.
    # OUTPUTS: None.
    # HOW:  Handles `change_date`, `date_other`, `date_YYYY-MM-DD`, `slot_*`, expired taps,
    #       typed custom date (after tapping Other Date), and natural typed date/time ("Tomorrow 5 PM").
    # ==========================================================================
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

        # User wants to pick a different date.
        if reply_id == "change_date":
            await self._send_date_picker(
                phone, conv, state_name, context, fulfilment_label=fulfilment_label
            )
            return

        # User wants to type a date outside the next 7 days.
        if reply_id == "date_other":
            context["awaiting_other_date"] = True
            self._set_state(conv, state_name, context)
            await self.wa.send_text(
                phone,
                f"Please type your preferred {fulfilment_label.lower()} date (for example, *5 Jan* or *12/01*).",
            )
            return

        # User tapped one of the 7 list dates (ID looks like "date_2026-12-25").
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

        # User tapped a 2-hour time slot (ID looks like "slot_...").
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
            # Re-check that the tapped slot is still valid (e.g., clock didn't cross prep-time cutoff!).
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

        # Any other button/list tap here is stale/expired.
        if reply_id:
            await self.wa.send_text(
                phone,
                f"That option is from an earlier step and has expired. Please choose your {fulfilment_label.lower()} date/time above, or type *menu* to cancel.",
            )
            return

        # Non-text non-button input (e.g. sticker) is ignored politely.
        if not text:
            return

        # If we asked the user to type a date after "Other Date", parse just the date first.
        if context.get("awaiting_other_date"):
            ok, parsed = parse_date_only(text)
            if not ok:
                await self.wa.send_text(phone, str(parsed))
                return
            await self._send_time_slot_picker(
                phone, conv, state_name, context, parsed, fulfilment_label=fulfilment_label
            )
            return

        # Fallback: also allow customers to directly type a full date+time like "Tomorrow 5 PM".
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

    # ==========================================================================
    # METHOD: _looks_like_order_id
    # WHAT: Quickly validates whether typed text looks like a BakeBridge Order ID (e.g., "BB1001").
    # WHY:  Avoids hitting the database with random sentences like "hello where is my cake".
    # INPUTS:  `text` (str).
    # OUTPUTS: (bool): True if 4-32 alphanumeric/hyphen chars AND contains at least one digit.
    # HOW:  Matches against `_ORDER_ID_RE` and checks `any(ch.isdigit())`.
    # ==========================================================================
    @classmethod
    def _looks_like_order_id(cls, text: str) -> bool:
        cleaned = text.strip()
        return bool(cls._ORDER_ID_RE.match(cleaned)) and any(ch.isdigit() for ch in cleaned)

    # ==========================================================================
    # METHOD: _extract_delivery_location
    # WHAT: Turns a WhatsApp GPS location pin OR a pasted Google Maps link into a saved string.
    # WHY:  Gives bakery delivery drivers exact clickable coordinates.
    # INPUTS:  `msg_type`, `message` (dict), `text` (str).
    # OUTPUTS: (tuple[str | None, str | None]): `(location_string, error_code)`.
    #          Error codes: None (success), "missing_coords", "not_a_link", or "ignore".
    # HOW:  For "location" messages, reads latitude/longitude and formats a Google Maps URL;
    #       for text messages, searches with `_MAPS_URL_RE`.
    # ==========================================================================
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
            # Build a clickable Google Maps URL directly from the GPS coordinates.
            maps_url = f"https://www.google.com/maps?q={lat},{lng}"
            # Include optional place name/address if WhatsApp provided them.
            label_parts = [
                str(loc.get("name", "")).strip(),
                str(loc.get("address", "")).strip(),
            ]
            extra = ", ".join(p for p in label_parts if p)
            return (f"{extra} — {maps_url}" if extra else maps_url), None
        if text:
            # Check if the typed text contains a Google Maps link.
            match = self._MAPS_URL_RE.search(text)
            if match:
                return match.group(0), None
            return None, "not_a_link"
        return None, "ignore"

    # ==========================================================================
    # METHOD: _cancel_custom_cake_draft
    # WHAT: Marks an abandoned custom cake draft as "CANCELLED" in the database.
    # WHY:  Prevents half-finished drafts from staying in DETAILS_PENDING forever.
    # INPUTS:  `phone` (str), `req_code` (str | None).
    # OUTPUTS: None.
    # HOW:  Looks up the request by code + phone; only cancels if still DETAILS_PENDING.
    # ==========================================================================
    def _cancel_custom_cake_draft(self, phone: str, req_code: str | None) -> None:
        if not req_code:
            return
        req = (
            self.db.query(CustomCakeRequest)
            .filter(CustomCakeRequest.request_code == req_code, CustomCakeRequest.whatsapp_number == phone)
            .first()
        )
        # Never cancel a request that was already submitted or turned into an order.
        if req and req.status == "DETAILS_PENDING":
            req.status = "CANCELLED"
            self.db.commit()

    # ==========================================================================
    # METHOD: _send_custom_cake_weight_list
    # WHAT: Switches to CUSTOM_CAKE_WEIGHT and sends a list of weights from 500 GM to 5 KG.
    # WHY:  Called from multiple places (Done Uploading, 3rd photo reached, or extra photo sent).
    # INPUTS:  `phone`, `conv`, `context`, optional `lead_in` message prefix.
    # OUTPUTS: None.
    # HOW:  Sets state, builds one list row per weight in `CUSTOM_CAKE_WEIGHTS_G`, and sends list.
    # ==========================================================================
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

    # ==========================================================================
    # METHOD: _combine_custom_cake_notes
    # WHAT: Merges photo captions, customer instructions, and (optionally) fulfilment details into one text block.
    # WHY:  The bakery admin wants to read every detail for a custom cake in one neat place when quoting.
    # INPUTS:  `context` (dict), `include_fulfilment` (bool).
    # OUTPUTS: (str): Multi-line combined notes string.
    # HOW:  Collects non-empty sections into `parts` and joins them with newlines.
    # ==========================================================================
    @staticmethod
    def _combine_custom_cake_notes(context: dict, *, include_fulfilment: bool = False) -> str:
        parts: list[str] = []
        # Include any captions the customer wrote under their reference photos.
        captions = [str(c).strip() for c in (context.get("captions") or []) if str(c).strip()]
        if captions:
            parts.append("Photo notes: " + " | ".join(captions))
        # Include free-text details typed during CUSTOM_CAKE_DETAILS.
        notes = str(context.get("notes") or "").strip()
        if notes:
            parts.append("Customer notes: " + notes)
        # Optionally append delivery Maps link or pickup slot (saved on the DB row on submit).
        if include_fulfilment:
            fulfilment = context.get("fulfilment_type", "pickup")
            fulfilment_details = str(context.get("fulfilment_details") or "").strip()
            if fulfilment_details:
                label = "Delivery Location" if fulfilment == "delivery" else "Pickup"
                parts.append(f"{label}: {fulfilment_details}")
        return "\n".join(parts)

    # ==========================================================================
    # METHOD: _build_custom_cake_summary
    # WHAT: Formats the confirmation preview card for a custom cake request before submission.
    # WHY:  Lets the customer double-check photos, weight, flavour, notes, and date before sending to admin.
    # INPUTS:  `context` (dict).
    # OUTPUTS: (str): Formatted summary text capped at Meta's 1024-character button body limit.
    # HOW:  Reads fields from `context`, trims notes preview to 350 chars, formats summary, caps at 1024 chars.
    # ==========================================================================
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
        # Shorten notes preview if very long so the whole summary stays comfortable on a phone screen.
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
        # Enforce Meta's 1024-char limit on interactive button body text.
        return summary if len(summary) <= 1024 else summary[:1021] + "..."
