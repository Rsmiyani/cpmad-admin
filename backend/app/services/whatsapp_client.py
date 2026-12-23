# ==============================================================================
# FILE OVERVIEW:
# This file is BakeBridge's "WhatsApp postman". Whenever the app wants to send
# ANY message to a customer on WhatsApp — plain text, clickable buttons, popup
# menu lists, location requests, PDF catalogues, or pre-approved notification
# templates — it calls the `WhatsAppClient` class in this file.
#
# How it fits into BakeBridge:
# 1. `conversation_flow.py` and `template_service.py` decide WHAT to say.
# 2. They pass the message to `WhatsAppClient`, which formats it into the exact
#    JSON structure Meta's WhatsApp Business Cloud API requires.
# 3. `WhatsAppClient` sends that JSON over HTTPS to Meta's Graph API servers.
# 4. It saves a record of every outgoing message in the `MessageLog` database
#    table so admins can see message history and delivery status (sent/failed/simulated).
# 5. If WhatsApp API keys aren't set yet, it runs in "simulated" mode instead of crashing.
# ==============================================================================

# Converts Python dictionaries into JSON text so they can be saved in the database log.
import json
# Python's logging module to record helpful info and error messages in the server console.
import logging
# Async HTTP library used to send POST requests to Meta's WhatsApp Cloud API.
import httpx
# SQLAlchemy database session type (used to save outgoing message logs).
from sqlalchemy.orm import Session

# Loads WhatsApp API credentials (access token, phone number ID, API version) from settings/.env.
from app.core.config import get_settings
# Database model representing a single row in the `message_logs` table.
from app.models.conversation import MessageLog

# Creates a named logger so log lines clearly show they came from whatsapp_client.
logger = logging.getLogger("bakebridge.whatsapp_client")


# ==============================================================================
# CLASS: WhatsAppClient
# WHAT: A clean, reusable wrapper around Meta's WhatsApp Business Cloud API.
# WHY:  Meta's API requires specific nested JSON payloads for every message type.
#       Putting all of that formatting, sending, and logging inside one class
#       prevents code duplication and guarantees every outgoing message is logged.
# INPUTS:  `db` (optional SQLAlchemy Session) — if provided, outgoing messages are saved to DB.
# OUTPUTS: Methods that send WhatsApp messages and return Meta's message ID (or None).
# HOW:  Each helper (`send_text`, `send_buttons`, etc.) builds a Meta-formatted JSON
#       dictionary and passes it to `send_payload()`, which sends the HTTP POST and logs it.
# ==============================================================================
class WhatsAppClient:
    """Reusable client for sending messages via Meta's WhatsApp Business Cloud API."""

    # WHAT: Initializes the client with an optional database session and app settings.
    # WHY:  So all methods can access API credentials and optionally log to the database.
    # INPUTS:  `db` (Session | None): Database session for writing MessageLog rows.
    # OUTPUTS: None.
    # HOW:  Stores `db` and loads global settings via `get_settings()`.
    def __init__(self, db: Session | None = None):
        # Save the database session (may be None if caller doesn't want DB logging).
        self.db = db
        # Load WhatsApp token, phone number ID, and Graph API version from config.
        self.settings = get_settings()

    # WHAT: Saves a record of an outgoing WhatsApp message into the `MessageLog` table.
    # WHY:  For auditing, debugging, showing chat history, and matching later Meta delivery
    #       status webhooks (like "delivered" or "read") back to the exact message ID.
    # INPUTS:
    #   - `to` (str): Recipient's WhatsApp phone number.
    #   - `msg_type` (str): Type of message ("text", "interactive", "document", "template").
    #   - `payload` (dict): The exact JSON body sent to Meta.
    #   - `wa_message_id` (str | None): Meta's unique message ID (None if failed/simulated).
    #   - `status` (str): Outcome label ("sent", "failed", or "simulated").
    # OUTPUTS: None.
    # HOW:  Creates a MessageLog row, adds it to the session, and commits it to the database.
    def _log_outbound(self, to: str, msg_type: str, payload: dict, wa_message_id: str | None, status: str) -> None:
        # If no database session was supplied, skip logging quietly.
        if not self.db:
            return
        # Build a new MessageLog database object representing this outgoing message.
        log = MessageLog(
            # Meta's unique ID for tracking delivery/read receipts later.
            whatsapp_message_id=wa_message_id,
            # Customer's phone number.
            whatsapp_number=to,
            # Marks this message as sent BY BakeBridge (not received from customer).
            direction="outbound",
            # Category of message (text, interactive, template, document).
            message_type=msg_type,
            # Convert the Python dictionary payload into a JSON string for storage.
            payload_json=json.dumps(payload),
            # Status: "sent", "failed", or "simulated".
            status=status,
        )
        # Stage the row for saving.
        self.db.add(log)
        # Permanently save the row in the database.
        self.db.commit()

    # WHAT: The core sending function that actually transmits ANY JSON payload to Meta's API.
    # WHY:  Every specific message method (`send_text`, `send_buttons`, etc.) shares the exact
    #       same auth headers, URL, error checking, simulation fallback, and logging logic.
    # INPUTS:
    #   - `to` (str): Customer's WhatsApp number (with country code, e.g., "9198...").
    #   - `msg_type` (str): Message type label used for logging.
    #   - `payload` (dict): The complete Meta WhatsApp API JSON payload.
    # OUTPUTS:
    #   - (str | None): Meta's generated WhatsApp message ID if sent, or None if failed/simulated.
    # HOW:
    #   1. If credentials are missing, log as "simulated" and return None (safe dev mode).
    #   2. Build the Meta Graph API `/messages` URL and Bearer auth header.
    #   3. Send an async POST request with a 10-second timeout.
    #   4. If HTTP status >= 400 (error), log error + DB row as "failed", return None.
    #   5. Otherwise parse Meta's JSON reply, grab `messages[0].id`, log as "sent", and return it.
    async def send_payload(self, to: str, msg_type: str, payload: dict) -> str | None:
        # Check whether both the access token and phone number ID are configured in .env.
        if not self.settings.whatsapp_access_token or not self.settings.whatsapp_phone_number_id:
            # In dev/test without keys, log that we are simulating the send instead of crashing.
            logger.info("WhatsApp credentials not configured. Simulated outbound to %s: %s", to, msg_type)
            # Save the simulated message in MessageLog so developers can inspect what would have been sent.
            self._log_outbound(to, msg_type, payload, None, "simulated")
            # Return None because no real Meta message ID exists.
            return None

        # Construct Meta's Graph API endpoint URL using the configured API version and phone number ID.
        url = (
            f"https://graph.facebook.com/{self.settings.whatsapp_api_version}/"
            f"{self.settings.whatsapp_phone_number_id}/messages"
        )
        # Set HTTP headers required by Meta: Bearer token for login + JSON content type.
        headers = {
            "Authorization": f"Bearer {self.settings.whatsapp_access_token}",
            "Content-Type": "application/json",
        }
        # Open an async HTTP client with a 10-second timeout so a slow network won't freeze the bot.
        async with httpx.AsyncClient(timeout=10.0) as client:
            # Send the JSON payload to Meta's WhatsApp API via POST.
            resp = await client.post(url, json=payload, headers=headers)
            # HTTP status codes 400+ mean Meta rejected the message (bad token, invalid number, bad payload, etc.).
            if resp.status_code >= 400:
                # Print the status code and Meta's error explanation to server logs.
                logger.error("WhatsApp API error %s: %s", resp.status_code, resp.text)
                # Record the failure in MessageLog for visibility.
                self._log_outbound(to, msg_type, payload, None, "failed")
                # Return None to tell the caller sending did not succeed.
                return None

            # Parse Meta's successful JSON response into a Python dictionary.
            data = resp.json()
            # Safely extract the new message ID from `data["messages"][0]["id"]` (defaults to None if missing).
            wa_id = data.get("messages", [{}])[0].get("id")
            # Record the successful send along with Meta's message ID.
            self._log_outbound(to, msg_type, payload, wa_id, "sent")
            # Return Meta's message ID to the caller.
            return wa_id

    # WHAT: Sends a normal plain-text WhatsApp message (supports WhatsApp formatting like *bold*).
    # WHY:  Used for instructions, prompts, confirmations, errors, and replies.
    # INPUTS:  `to` (str): Phone number. `body` (str): Text content to send.
    # OUTPUTS: (str | None): Meta message ID or None.
    # HOW:  Wraps the text in Meta's standard `"type": "text"` JSON structure and calls `send_payload`.
    async def send_text(self, to: str, body: str) -> str | None:
        return await self.send_payload(to, "text", {
            # Required field telling Meta this is a WhatsApp product request.
            "messaging_product": "whatsapp",
            # Recipient phone number.
            "to": to,
            # Message type is plain text.
            "type": "text",
            # Actual message content inside `text.body`.
            "text": {"body": body},
        })

    # WHAT: Sends a message with up to 3 clickable reply buttons (e.g., "Pickup" / "Home Delivery").
    # WHY:  Buttons prevent typos and make ordering super fast on a phone screen.
    # INPUTS:
    #   - `to` (str): Recipient phone number.
    #   - `body` (str): Main message text above the buttons.
    #   - `buttons` (list[tuple[str, str]]): Pairs of `(button_id, visible_title)`.
    #   - `header` (str | None): Optional bold title at the top.
    # OUTPUTS: (str | None): Meta message ID or None.
    # HOW:  Slices to max 3 buttons and trims titles to 20 chars (and header to 60 chars) because
    #       Meta strictly rejects button messages that exceed those limits. Then calls `send_payload`.
    async def send_buttons(self, to: str, body: str, buttons: list[tuple[str, str]], header: str | None = None) -> str | None:
        # Build the interactive button payload required by Meta.
        interactive: dict = {
            # Tells Meta this interactive message shows reply buttons.
            "type": "button",
            # Main question/prompt shown above the buttons.
            "body": {"text": body},
            # Defines the buttons the customer can tap.
            "action": {
                # Meta allows at most 3 buttons (`buttons[:3]`), and each title max 20 chars (`title[:20]`).
                "buttons": [
                    {"type": "reply", "reply": {"id": btn_id, "title": title[:20]}}
                    for btn_id, title in buttons[:3]
                ]
            },
        }
        # If an optional header was provided, attach it trimmed to Meta's 60-character limit.
        if header:
            interactive["header"] = {"type": "text", "text": header[:60]}
        # Transmit the interactive button payload via the shared sender.
        return await self.send_payload(to, "interactive", {
            "messaging_product": "whatsapp",
            "to": to,
            "type": "interactive",
            "interactive": interactive,
        })

    # WHAT: Sends a popup menu list (used for main menu, products, weights, dates, time slots, flavours).
    # WHY:  When there are more than 3 choices, WhatsApp requires a list menu instead of buttons.
    # INPUTS:
    #   - `to` (str): Recipient phone number.
    #   - `body` (str): Prompt text shown above the list button.
    #   - `button_label` (str): Label on the button that opens the popup menu (max 20 chars).
    #   - `sections` (list[dict]): Grouped menu sections containing row dicts (id, title, description).
    #   - `header` (str | None): Optional header text (max 60 chars).
    # OUTPUTS: (str | None): Meta message ID or None.
    # HOW:  Builds Meta's `"type": "list"` interactive JSON, enforces label/header length limits,
    #       and sends it through `send_payload`.
    async def send_list(self, to: str, body: str, button_label: str, sections: list[dict], header: str | None = None) -> str | None:
        # Build the interactive list payload required by Meta.
        interactive: dict = {
            # Tells Meta this interactive message opens a scrollable list menu.
            "type": "list",
            # Prompt text explaining what the customer should pick.
            "body": {"text": body},
            # Button label (max 20 chars per Meta rules) plus the list sections/rows.
            "action": {"button": button_label[:20], "sections": sections},
        }
        # Add optional header text trimmed to Meta's 60-character limit.
        if header:
            interactive["header"] = {"type": "text", "text": header[:60]}
        # Transmit the interactive list payload via the shared sender.
        return await self.send_payload(to, "interactive", {
            "messaging_product": "whatsapp",
            "to": to,
            "type": "interactive",
            "interactive": interactive,
        })

    # WHAT: Sends a native WhatsApp "Send Location" button so the customer can drop their GPS pin.
    # WHY:  For home delivery, a GPS pin gives exact coordinates instead of confusing typed addresses.
    # INPUTS:  `to` (str): Phone number. `body` (str): Instruction message.
    # OUTPUTS: (str | None): Meta message ID or None.
    # HOW:  Uses Meta's special `"location_request_message"` interactive type with action `"send_location"`.
    async def send_location_request(self, to: str, body: str) -> str | None:
        return await self.send_payload(to, "interactive", {
            "messaging_product": "whatsapp",
            "to": to,
            "type": "interactive",
            "interactive": {
                # Special Meta interactive type that displays a built-in "Send Location" button.
                "type": "location_request_message",
                # Prompt asking the customer to share their delivery pin.
                "body": {"text": body},
                # Fixed action name required by Meta to open the phone's location picker.
                "action": {"name": "send_location"},
            },
        })

    # WHAT: Sends a document file (such as the BakeBridge PDF cake catalogue) from a public URL.
    # WHY:  So customers can browse cake designs and codes directly inside WhatsApp.
    # INPUTS:
    #   - `to` (str): Recipient phone number.
    #   - `document_url` (str): Public HTTPS link where Meta can download the PDF.
    #   - `filename` (str): Filename shown to the customer inside WhatsApp.
    #   - `caption` (str | None): Optional short text shown under the document.
    # OUTPUTS: (str | None): Meta message ID or None.
    # HOW:  Builds Meta's `"type": "document"` JSON object and sends it through `send_payload`.
    async def send_document(
        self,
        to: str,
        document_url: str,
        filename: str = "BakeBridge-Catalogue.pdf",
        caption: str | None = None,
    ) -> str | None:
        # Prepare the document details (link + display filename).
        doc_obj: dict = {
            "link": document_url,
            "filename": filename,
        }
        # Only include caption if one was supplied.
        if caption:
            doc_obj["caption"] = caption
        # Transmit the document payload via the shared sender.
        return await self.send_payload(to, "document", {
            "messaging_product": "whatsapp",
            "to": to,
            "type": "document",
            "document": doc_obj,
        })

    # WHAT: Sends a pre-approved Meta WhatsApp Template message (e.g., `order_received`, `order_ready`).
    # WHY:  Meta strictly forbids sending free-form text outside the 24-hour customer reply window.
    #       Pre-approved utility templates are allowed anytime for real order updates.
    # INPUTS:
    #   - `to` (str): Recipient phone number.
    #   - `template_name` (str): Exact approved template name in Meta Business Manager.
    #   - `language_code` (str): Language code (default "en").
    #   - `components` (list[dict] | None): Dynamic placeholder values ({{1}}, {{2}}, ...).
    # OUTPUTS: (str | None): Meta message ID or None.
    # HOW:  Builds Meta's `"type": "template"` JSON with name, language, and optional variable
    #       components, then passes it to `send_payload`.
    async def send_template(self, to: str, template_name: str, language_code: str = "en", components: list[dict] | None = None) -> str | None:
        # Basic template descriptor required by Meta (exact name + language code).
        template_obj: dict = {"name": template_name, "language": {"code": language_code}}
        # If dynamic values (like customer name, order ID, amount) were provided, attach them.
        if components:
            template_obj["components"] = components
        # Transmit the template payload via the shared sender.
        return await self.send_payload(to, "template", {
            "messaging_product": "whatsapp",
            "to": to,
            "type": "template",
            "template": template_obj,
        })
