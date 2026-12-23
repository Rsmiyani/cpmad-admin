# ==============================================================================
# FILE OVERVIEW: backend/app/core/whatsapp_security.py
# ==============================================================================
# Plain English: This file provides two security checks for machine-to-machine
# (server-to-server) communication — where no human browser is logging in:
#   1. verify_webhook_signature(): Checks that incoming WhatsApp webhook calls
#      genuinely came from Meta (Facebook/WhatsApp) and not from a hacker.
#   2. require_internal_api_key(): Checks that calls to internal endpoints carry
#      our secret X-Internal-API-Key password.
#
# How it fits into BakeBridge:
#   Meta WhatsApp Cloud API --> posts customer messages --> verify_webhook_signature()
#   Main backend / internal tool --> calls internal API --> require_internal_api_key()
#
# Viva Keywords Explained:
#   - HMAC (Hash-based Message Authentication Code): Like a tamper-evident wax
#     seal made by mixing the message body + a shared secret key through SHA-256.
#     Only someone who knows the secret key can create the exact same seal!
#   - compare_digest(): A special comparison function that always takes the same
#     amount of time whether strings match at character 1 or character 64. This
#     prevents "timing attacks" where hackers guess a secret one letter at a time
#     by measuring tiny differences in response speed.
#   - "Fail closed": If the secret key isn't configured on the server, BLOCK
#     requests instead of letting everyone in.
# ==============================================================================

# hashlib provides cryptographic hash functions like SHA-256 (creates a unique fingerprint).
import hashlib
# hmac computes HMAC signatures and provides constant-time compare_digest().
import hmac

# Depends = FastAPI auto-injection helper (runs get_settings automatically).
# Header = reads a specific HTTP header (like "X-Internal-API-Key") from the request.
# HTTPException / status = lets us return HTTP 401 or 503 error responses.
from fastapi import Depends, Header, HTTPException, status

# Import Settings blueprint and loader to read our secret keys from .env.
from app.core.config import Settings, get_settings


# ------------------------------------------------------------------------------
# FUNCTION: verify_webhook_signature
# WHAT: Verifies that an incoming Meta WhatsApp webhook payload is authentic.
# WHY:  Our webhook URL is public on the internet so Meta can send customer
#       messages to it. Without signature verification, ANYONE could send fake
#       WhatsApp orders to our server.
# INPUTS:
#   - raw_body (bytes): Exact untouched request body bytes sent by Meta.
#   - signature_header (str | None): The "X-Hub-Signature-256" header (looks like "sha256=abc123...").
#   - app_secret (str): Our Meta App Secret from .env (known only to Meta and us).
# OUTPUTS:
#   - bool: True if signature matches (or if app_secret is unset in dev), False otherwise.
# HOW (step-by-step):
#   1. If no app_secret is configured (local dev), return True to allow testing.
#   2. Reject if the header is missing or does not start with "sha256=".
#   3. Recompute the expected HMAC-SHA256 hex signature using app_secret + raw_body.
#   4. Strip the "sha256=" prefix from the received header.
#   5. Compare expected vs received using hmac.compare_digest() (constant-time safe compare).
# ------------------------------------------------------------------------------
def verify_webhook_signature(raw_body: bytes, signature_header: str | None, app_secret: str) -> bool:
    """Validate Meta X-Hub-Signature-256 against the raw request body using constant-time comparison."""
    # Convenience for local dev when WHATSAPP_APP_SECRET isn't set yet.
    if not app_secret:
        return True
    # Meta always formats this header as "sha256=<hex_fingerprint>".
    if not signature_header or not signature_header.startswith("sha256="):
        return False

    # Compute what the wax seal (HMAC-SHA256) SHOULD look like using our secret + raw bytes.
    expected_sig = hmac.new(
        key=app_secret.encode("utf-8"),  # Convert secret text to bytes.
        msg=raw_body,                    # Must be exact raw bytes (even 1 space changes the hash!).
        digestmod=hashlib.sha256,        # Use the SHA-256 hashing algorithm.
    ).hexdigest()                        # Turn binary hash into readable hexadecimal text.
    # Extract just the hex part after "sha256=".
    received_sig = signature_header.split("sha256=", 1)[1].strip()
    # Constant-time equality check (safer than "==" against timing attacks).
    return hmac.compare_digest(expected_sig, received_sig)


# ------------------------------------------------------------------------------
# FUNCTION: require_internal_api_key
# WHAT: FastAPI security dependency that demands a valid X-Internal-API-Key header.
# WHY:  Protects internal server-to-server endpoints so random internet visitors
#       cannot trigger admin/backend operations.
# INPUTS:
#   - x_internal_api_key (str | None): Automatically read by FastAPI from the
#     HTTP header named "X-Internal-API-Key".
#   - settings (Settings): Automatically injected by FastAPI via Depends(get_settings).
# OUTPUTS:
#   - None if authorized (lets the endpoint proceed).
#   - Raises HTTP 503 if INTERNAL_API_KEY is not configured ("fail closed").
#   - Raises HTTP 401 if the header is missing or doesn't match.
# HOW (step-by-step):
#   1. Read expected key from settings.internal_api_key (handle None safely with "or ''").
#   2. If blank, reject with 503 Service Unavailable (fail closed — never leave open!).
#   3. If caller's key is missing or fails compare_digest(), reject with 401 Unauthorized.
# ------------------------------------------------------------------------------
def require_internal_api_key(
    # Header(default=None, alias=...) maps HTTP header "X-Internal-API-Key" to this variable.
    x_internal_api_key: str | None = Header(default=None, alias="X-Internal-API-Key"),
    # Depends(get_settings) tells FastAPI: "Call get_settings() first and pass its result here."
    settings: Settings = Depends(get_settings),
) -> None:
    """Require a valid X-Internal-API-Key header for server-to-server internal endpoints.

    Fails closed when INTERNAL_API_KEY is not configured so internal endpoints
    cannot be accidentally exposed without authentication.
    """
    expected_key = (settings.internal_api_key or "").strip()
    # Fail closed: if someone forgot to set the key in production, lock the door (503).
    if not expected_key:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Internal API authentication is not configured.",
        )
    # Check both that a header was sent AND that it matches using constant-time comparison.
    if not x_internal_api_key or not hmac.compare_digest(x_internal_api_key, expected_key):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or missing internal API key.",
        )
