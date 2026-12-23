# =============================================================================
# FILE OVERVIEW: backend/app/services/media_service.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file downloads photos/media that customers send on WhatsApp (for
#   example, reference images for custom cakes) from Meta's servers.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - When a customer sends a cake photo on WhatsApp, Meta does NOT give us the
#     image file directly in the webhook — it only sends a short `media_id`.
#   - This service uses `media_id` to perform a 2-step download from Meta's
#     Graph API and returns the raw image bytes so BakeBridge can upload them
#     to Supabase Storage for the admin to view.
#
# KEY TERMS FOR VIVA:
#   - `httpx.AsyncClient`: An asynchronous HTTP client (like a fast, non-blocking
#     web browser inside Python) used to call external APIs like Meta.
#   - `async` / `await`: Lets Python handle other requests while waiting for
#     Meta's servers to respond over the internet, instead of freezing the server.
#   - Bearer Token: A secret password sent in the HTTP `Authorization` header
#     proving to Meta that our backend is allowed to download the file.
# =============================================================================

# `httpx` is a modern Python library for making HTTP requests (supports async/await).
import httpx

# Loads environment variables/settings like the WhatsApp access token and API version.
from app.core.config import get_settings


# -----------------------------------------------------------------------------
# CLASS: MediaService
# -----------------------------------------------------------------------------
# WHAT: Wraps the logic to fetch WhatsApp media files from Meta's Graph API.
# WHY: Separates external Meta API networking code from conversation/order logic.
class MediaService:
    """Downloads media files from Meta's WhatsApp Cloud API."""

    # -------------------------------------------------------------------------
    # METHOD: download_whatsapp_media
    # -------------------------------------------------------------------------
    # WHAT: Downloads the raw binary bytes of a WhatsApp image/file given its `media_id`.
    # WHY: Meta's webhook only sends an ID, not the photo itself. We need the actual
    #      bytes to store the custom cake reference photo permanently.
    # INPUTS:
    #   - media_id (str): The unique file ID provided by Meta inside the webhook JSON.
    # OUTPUTS:
    #   - bytes: The raw binary content of the downloaded file (e.g., JPEG/PNG bytes).
    # HOW (Meta's required 2-step download):
    #   Step 1: Call Meta's Graph API URL with `media_id` -> Meta replies with JSON
    #           containing a temporary private `url`.
    #   Step 2: Download the actual file bytes from that temporary `url` using the
    #           same Bearer token header.
    async def download_whatsapp_media(self, media_id: str) -> bytes:
        # Read app configuration (from `.env` / environment variables).
        settings = get_settings()
        # Fail fast with a clear error if the secret WhatsApp token isn't set.
        if not settings.whatsapp_access_token:
            raise RuntimeError("WHATSAPP_ACCESS_TOKEN is not configured.")

        # Attach our secret token using the standard OAuth2 "Bearer" header format.
        headers = {"Authorization": f"Bearer {settings.whatsapp_access_token}"}
        # Build the Meta Graph API endpoint that returns metadata (including download URL).
        meta_url = f"https://graph.facebook.com/{settings.whatsapp_api_version}/{media_id}"

        # Open a temporary async HTTP client with a 15-second timeout so we never hang forever.
        # `async with` automatically closes the network connection when this block finishes.
        async with httpx.AsyncClient(timeout=15.0) as client:
            # Step 1: Ask Meta for the file's temporary download URL.
            info_resp = await client.get(meta_url, headers=headers)
            # Raise an exception automatically if Meta returned an error code (4xx / 5xx).
            info_resp.raise_for_status()
            # Parse the JSON response body and safely grab the `"url"` field.
            download_url = info_resp.json().get("url")
            # Stop with a clear error if Meta didn't include a download URL.
            if not download_url:
                raise ValueError("Meta media response did not include a download URL.")

            # Step 2: Download the actual image bytes from Meta's temporary URL.
            file_resp = await client.get(download_url, headers=headers)
            # Check again that the download succeeded (HTTP 200).
            file_resp.raise_for_status()
            # Return the raw bytes (`.content`) instead of text (`.text`) because images are binary.
            return file_resp.content
