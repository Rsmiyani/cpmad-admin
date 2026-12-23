# ==============================================================================
# FILE OVERVIEW:
# This file is BakeBridge's "photo locker helper" for Supabase Storage.
# When a customer sends a reference photo of a custom cake they want on WhatsApp,
# BakeBridge needs a safe, private place in the cloud to save that photo — not on
# someone's laptop. Supabase Storage is that private cloud locker.
#
# How it fits into BakeBridge:
# 1. A customer sends a cake design image on WhatsApp.
# 2. `conversation_flow.py` downloads the image and calls this file's
#    `upload_custom_cake_image()` to store it privately in Supabase.
# 3. Later, when the bakery admin opens the admin dashboard to review the custom
#    cake request, the backend calls `create_signed_url()` to create a temporary,
#    password-like link so the admin can view the private photo safely.
# 4. If Supabase credentials are not set up (for example during local testing),
#    this file safely simulates the upload instead of crashing the whole app.
# ==============================================================================

# Brings in Python's built-in logging tool so we can print helpful status/warning messages.
import logging
# Brings in Python's UUID generator to create unique random filenames (so photos never overwrite each other).
import uuid
# Brings in httpx, a tool that lets Python send web requests (like POST) to Supabase's servers.
import httpx

# Loads BakeBridge's settings (Supabase URL, secret key, and bucket name) from config/.env.
from app.core.config import get_settings

# Creates a named logger for this file so server logs clearly show messages came from supabase_storage.
logger = logging.getLogger("bakebridge.supabase_storage")


# ==============================================================================
# CLASS: SupabaseStorageService
# WHAT: A reusable service class that uploads images to a private Supabase bucket
#       and generates temporary viewing links ("signed URLs").
# WHY:  Private files cannot be viewed with a normal public link. Keeping all
#       Supabase web-request logic in one class keeps the rest of BakeBridge clean
#       and makes it easy to test or change storage settings in one place.
# INPUTS:  None when created (it reads settings automatically).
# OUTPUTS: An object with two async methods: `upload_custom_cake_image` and `create_signed_url`.
# HOW:  On creation (`__init__`), it reads the Supabase URL, secret key, and bucket name.
#       Its methods then send HTTP POST requests to Supabase's Storage REST API.
# ==============================================================================
class SupabaseStorageService:
    """Handles private Supabase Storage uploads and signed URL generation."""

    # WHAT: Sets up the Supabase connection details when this service object is created.
    # WHY:  So every upload or signed-URL call reuses the same URL, key, and bucket name.
    # INPUTS:  `self` (the service object being created).
    # OUTPUTS: None.
    # HOW:  Reads app settings, strips any trailing slash from the URL, and stores them on `self`.
    def __init__(self):
        # Load project configuration (from environment variables / .env file).
        settings = get_settings()
        # Save the Supabase project base URL and remove any trailing "/" so URLs don't end up with "//".
        self.base_url = settings.supabase_url.rstrip("/")
        # Save the secret service-role key (gives backend full permission to upload/sign private files).
        self.service_key = settings.supabase_service_role_key
        # Save the name of the Supabase Storage bucket (like a top-level folder in the cloud).
        self.bucket = settings.supabase_storage_bucket

    # WHAT: Uploads raw image bytes (a custom cake reference photo) into Supabase Storage.
    # WHY:  So the bakery team can view the customer's design image later without losing it
    #       (WhatsApp media links expire quickly, so we store our own copy).
    # INPUTS:
    #   - `data` (bytes): The raw binary file data of the image.
    #   - `mime_type` (str): The file format label (e.g., "image/jpeg" or "image/png").
    #   - `extension` (str): The file extension (e.g., "jpg" or "png").
    # OUTPUTS:
    #   - (str): The saved path inside the bucket, like "requests/a1b2c3...jpg".
    # HOW:
    #   1. Generate a random unique path under `requests/`.
    #   2. If Supabase credentials are missing, log a message and return the fake path (simulation mode).
    #   3. Build the Supabase upload API URL and authorization headers.
    #   4. Send an async HTTP POST request with the raw image bytes.
    #   5. Raise an error if Supabase rejects the upload; otherwise return the saved path.
    async def upload_custom_cake_image(self, data: bytes, mime_type: str, extension: str) -> str:
        # Build a unique path like "requests/<random-hex>.jpg" so two photos never share a name.
        object_path = f"requests/{uuid.uuid4().hex}.{extension}"

        # If either the Supabase URL or key is missing, skip the real upload (safe local/demo fallback).
        if not self.base_url or not self.service_key:
            # Record in logs that we simulated the upload instead of sending anything to the cloud.
            logger.info("Supabase credentials not configured. Simulated upload path: %s", object_path)
            # Return the generated path so the rest of the flow can still continue during testing.
            return object_path

        # Build the exact Supabase Storage REST API endpoint for uploading a file into our bucket.
        url = f"{self.base_url}/storage/v1/object/{self.bucket}/{object_path}"
        # Prepare HTTP headers telling Supabase who we are (service key) and what file type we are sending.
        headers = {
            # Standard Bearer token header for backend authentication.
            "Authorization": f"Bearer {self.service_key}",
            # Supabase also expects the API key inside the "apikey" header.
            "apikey": self.service_key,
            # Tell Supabase the image type (e.g., "image/jpeg") so it serves it properly later.
            "Content-Type": mime_type,
        }
        # Open a temporary async HTTP client with a 15-second timeout so we don't hang forever if slow.
        async with httpx.AsyncClient(timeout=15.0) as client:
            # Upload the raw image bytes directly as the POST request body.
            resp = await client.post(url, content=data, headers=headers)
            # If Supabase returned an HTTP error (4xx or 5xx), immediately raise an exception.
            resp.raise_for_status()
        # Upload succeeded — return the storage path so the database can remember where the image lives.
        return object_path

    # WHAT: Generates a temporary, secure web link ("signed URL") for a private image in Supabase.
    # WHY:  Our bucket is private, so a normal URL won't open in a browser. A signed URL
    #       contains a temporary secret token that lets the admin dashboard view the image
    #       for a limited time (default: 1 hour = 3600 seconds) and then expires automatically.
    # INPUTS:
    #   - `object_path` (str): The stored file path inside the bucket (e.g., "requests/abc.jpg").
    #   - `expires_in` (int): How many seconds the link stays valid (defaults to 3600 = 1 hour).
    # OUTPUTS:
    #   - (str | None): The full clickable HTTPS signed URL, or None if missing config/path or if it fails.
    # HOW:
    #   1. Clean any leading "/" off the path and verify path, URL, and key are all present.
    #   2. Build the Supabase `/sign/` endpoint and choose headers based on key format (`sb_secret_` vs JWT).
    #   3. POST `{"expiresIn": seconds}` to Supabase and parse the JSON reply.
    #   4. Handle different signed URL formats Supabase may return (full URL vs relative path).
    #   5. Catch any error, log a warning, and return None instead of crashing the dashboard.
    async def create_signed_url(self, object_path: str, expires_in: int = 3600) -> str | None:
        # Handle None/empty safely and strip any leading "/" so the final URL has no double slash.
        cleaned_path = (object_path or "").lstrip("/")
        # If the path is empty or Supabase credentials are missing, we cannot sign a URL.
        if not cleaned_path or not self.base_url or not self.service_key:
            return None

        # Build Supabase's special API endpoint that creates a temporary signed link for the file.
        url = f"{self.base_url}/storage/v1/object/sign/{self.bucket}/{cleaned_path}"
        # New-style Supabase secret keys start with "sb_secret_" and should be sent only in "apikey".
        if self.service_key.startswith("sb_secret_"):
            headers = {
                # Authenticate using only the apikey header for sb_secret_ keys.
                "apikey": self.service_key,
                # Tell Supabase our request body is JSON.
                "Content-Type": "application/json",
            }
        else:
            # Older JWT-style service_role keys need both Bearer Authorization and apikey headers.
            headers = {
                "Authorization": f"Bearer {self.service_key}",
                "apikey": self.service_key,
                "Content-Type": "application/json",
            }

        # Wrap the network request in try/except so a storage hiccup never crashes the whole API response.
        try:
            # Open a temporary async HTTP client with a 15-second timeout.
            async with httpx.AsyncClient(timeout=15.0) as client:
                # Ask Supabase to sign the path for `expires_in` seconds (sent as JSON).
                resp = await client.post(url, json={"expiresIn": int(expires_in)}, headers=headers)
                # Raise an error if Supabase responded with a 4xx or 5xx failure code.
                resp.raise_for_status()
                # Convert Supabase's JSON response text into a Python dictionary.
                data = resp.json()
            # Supabase responses may use either "signedURL" or "signedUrl" — check both safely.
            signed = data.get("signedURL") or data.get("signedUrl")
            # If Supabase didn't include a signed path in the response, return None.
            if not signed:
                return None
            # If Supabase already gave back a full http/https URL, return it directly.
            if signed.startswith("http"):
                return signed
            # If it returned a relative path starting with "/storage/v1/", just attach the base URL.
            if signed.startswith("/storage/v1/"):
                return f"{self.base_url}{signed}"
            # If it started with "/object/", insert "/storage/v1" in front before returning.
            if signed.startswith("/object/"):
                return f"{self.base_url}/storage/v1{signed}"
            # Fallback: strip any leading "/" and build the full "/storage/v1/..." URL.
            return f"{self.base_url}/storage/v1/{signed.lstrip('/')}"
        # If anything went wrong (timeout, bad key, network error, missing file), log a warning and return None.
        except Exception as exc:
            logger.warning("Failed to create signed URL for %s: %s", cleaned_path, exc)
            return None
