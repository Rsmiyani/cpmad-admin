# ==============================================================================
# FILE OVERVIEW: backend/app/core/config.py
# ==============================================================================
# Plain English: This is the "control panel" / settings file for BakeBridge.
# It reads secret keys, URLs, and options from the .env file (or server
# environment variables) and checks that they are in the right format.
#
# How it fits into BakeBridge:
#   Instead of hard-coding passwords or API keys inside Python files (which is
#   unsafe), every module asks get_settings() for values like DATABASE_URL,
#   SUPABASE_URL, WhatsApp tokens, and Razorpay keys.
#
# Analogy: Think of this file as a restaurant's binder of settings (Wi-Fi
# password, supplier phone numbers, store address) kept in one secure place
# rather than scribbled on every menu.
# ==============================================================================

# json lets us turn text like '["https://a.com","https://b.com"]' into a real Python list.
import json
# lru_cache remembers ("caches") the result of a function so we only read .env once.
from functools import lru_cache
# Annotated lets us attach extra rules to a type hint; Any means "any Python value".
from typing import Annotated, Any

# field_validator lets us run custom cleanup functions on specific settings before storing them.
from pydantic import field_validator
# BaseSettings automatically reads values from environment variables and .env files.
# NoDecode tells pydantic-settings NOT to crash trying to auto-JSON-decode cors_origins
# before our own parse_cors_origins validator handles comma-separated strings too.
# SettingsConfigDict configures where/how .env is read.
from pydantic_settings import BaseSettings, NoDecode, SettingsConfigDict


# ------------------------------------------------------------------------------
# CLASS: Settings
# WHAT: Blueprint holding every configuration setting and secret used by BakeBridge.
# WHY:  Gives us one typed, validated place for all config values so typos or
#       bad formats are caught early and editors give autocomplete.
# INPUTS:  Environment variables or key=value pairs from a local ".env" file.
# OUTPUTS: A Settings object with clean attributes like settings.database_url.
# HOW:     Inherits from Pydantic's BaseSettings, which automatically matches
#          env vars like DATABASE_URL -> database_url (case-insensitive).
# ------------------------------------------------------------------------------
class Settings(BaseSettings):
    """Application settings loaded from environment variables or .env."""

    # Tell BaseSettings how to read the .env file.
    model_config = SettingsConfigDict(
        env_file=".env",            # Load settings from a file named ".env" if present.
        env_file_encoding="utf-8",  # Read text using standard UTF-8 encoding.
        case_sensitive=False,       # DATABASE_URL and database_url both match.
        extra="ignore",             # Silently ignore unrelated extra lines in .env.
    )

    # --- General App Settings ---
    app_name: str = "BakeBridge Admin API"   # Display name shown in FastAPI docs.
    environment: str = "development"         # "development" or "production" (controls /docs visibility).
    api_v1_prefix: str = "/api/v1"           # Starting URL path for all version-1 endpoints.

    # --- Database & Supabase Auth Settings ---
    # Default "" means empty string if not yet configured in .env.
    database_url: str = ""                   # Connection string for PostgreSQL (or SQLite in tests).
    supabase_url: str = ""                   # Base URL of our Supabase project.
    supabase_anon_key: str = ""              # Public/browser-safe Supabase key.
    supabase_service_role_key: str = ""      # Secret admin Supabase key (backend only!).
    supabase_jwt_secret: str = ""            # Legacy secret used to verify HS256 login tokens.
    supabase_jwt_audience: str = "authenticated"  # Expected "aud" (audience) stamp inside login tokens.

    # --- CORS, Admin URL & Token Key Caching ---
    # Annotated[list[str], NoDecode] = list of allowed frontend URLs;
    # NoDecode lets our custom parse_cors_origins() accept either JSON or comma-separated text.
    cors_origins: Annotated[list[str], NoDecode] = [
        "http://localhost:8080",
        "http://localhost:3000",
        "https://admin.bakebridge.shop",
    ]
    admin_app_url: str = "https://admin.bakebridge.shop"  # Live URL of the Admin Dashboard website.
    jwks_cache_ttl_seconds: int = 3600       # Cache Supabase public keys for 3600s (1 hour).

    # WhatsApp Cloud API & Storage
    whatsapp_verify_token: str = "bakebridge_verify_token"  # Token Meta checks during webhook setup.
    whatsapp_access_token: str = ""          # Secret token to send WhatsApp replies via Meta Cloud API.
    whatsapp_phone_number_id: str = ""       # WhatsApp Business phone number ID from Meta.
    whatsapp_api_version: str = "v21.0"      # Meta Graph API version.
    whatsapp_app_secret: str = ""            # Secret used to verify webhook signatures (HMAC).
    whatsapp_business_account_id: str = ""   # WhatsApp Business Account ID (WABA).
    supabase_storage_bucket: str = "custom-cake-images"  # Bucket where custom cake photos are saved.
    catalogue_pdf_url: str = ""              # Optional custom URL for the bakery catalogue PDF.
    main_backend_base_url: str = "http://localhost:8000"  # URL of the main storefront backend (if separate).
    internal_api_key: str = ""               # Shared secret password for server-to-server calls.
    use_mock_main_backend: bool = True       # If True, skip real calls to main backend (dev/demo mode).

    # Razorpay Payment Links
    razorpay_key_id: str = ""                # Razorpay API public key ID.
    razorpay_key_secret: str = ""            # Razorpay API secret key.
    razorpay_webhook_secret: str = ""        # Secret used to verify Razorpay payment webhooks.
    razorpay_callback_base_url: str = "https://api.bakebridge.shop"  # URL Razorpay calls back after payment.

    # --------------------------------------------------------------------------
    # VALIDATOR: parse_cors_origins
    # WHAT: Converts CORS_ORIGINS from text (JSON list or comma-separated) into a clean list of URLs.
    # WHY:  .env files can only store plain text, not Python lists. Different hosting
    #       panels write lists differently (either "a,b" or '["a","b"]').
    # INPUTS:
    #   - cls: The Settings class itself (passed automatically because of @classmethod).
    #   - value (Any): Raw value read from .env or defaults.
    # OUTPUTS:
    #   - list[str]: Clean list of URLs with extra spaces and trailing "/" removed.
    # HOW:
    #   1. If value is a string: trim spaces; if empty return [].
    #   2. If it starts with "[", parse it as JSON list using json.loads().
    #   3. Otherwise split by commas ",".
    #   4. If it's already a list, clean each item (strip spaces & trailing "/").
    #   5. Return [] for any unexpected type.
    # --------------------------------------------------------------------------
    # mode="before" means "run this BEFORE Pydantic checks that the value is a list[str]".
    @field_validator("cors_origins", mode="before")
    @classmethod
    def parse_cors_origins(cls, value: Any) -> list[str]:
        if isinstance(value, str):
            stripped = value.strip()
            if not stripped:
                return []
            if stripped.startswith("["):
                # Parse JSON array text like '["https://a.com", "https://b.com"]'.
                parsed = json.loads(stripped)
                # List comprehension: clean every non-empty item and strip trailing slash.
                return [str(item).strip().rstrip("/") for item in parsed if str(item).strip()]
            # Split comma-separated text like "https://a.com, https://b.com".
            return [item.strip().rstrip("/") for item in stripped.split(",") if item.strip()]
        if isinstance(value, list):
            return [str(item).strip().rstrip("/") for item in value if str(item).strip()]
        return []

    # --------------------------------------------------------------------------
    # VALIDATOR: normalize_database_url
    # WHAT: Rewrites "postgres://" or "postgresql://" URLs to "postgresql+psycopg://".
    # WHY:  Cloud hosts often give URLs starting with "postgres://", but SQLAlchemy
    #       needs "+psycopg" to know which PostgreSQL driver package (psycopg v3) to use.
    # INPUTS:
    #   - cls: The Settings class itself.
    #   - value (Any): Raw DATABASE_URL text.
    # OUTPUTS:
    #   - str: Normalized connection URL ready for SQLAlchemy's create_engine().
    # HOW:
    #   1. If empty, return "".
    #   2. Trim whitespace and replace the old URL prefix with "postgresql+psycopg://".
    # --------------------------------------------------------------------------
    @field_validator("database_url", mode="before")
    @classmethod
    def normalize_database_url(cls, value: Any) -> str:
        if not value:
            return ""
        url = str(value).strip()
        if url.startswith("postgres://"):
            # Slice off "postgres://" and glue "postgresql+psycopg://" onto the front.
            url = "postgresql+psycopg://" + url[len("postgres://"):]
        elif url.startswith("postgresql://"):
            url = "postgresql+psycopg://" + url[len("postgresql://"):]
        return url

    # --------------------------------------------------------------------------
    # PROPERTY: resolved_catalogue_pdf_url
    # WHAT: Figures out which URL to use when sending the BakeBridge PDF catalogue.
    # WHY:  "@property" lets us use this method like a normal variable
    #       (settings.resolved_catalogue_pdf_url) while computing it dynamically.
    # INPUTS:  None (uses self.catalogue_pdf_url and self.supabase_url).
    # OUTPUTS: str — explicit URL if set, else default Supabase Storage public URL, else "".
    # HOW:     Prefers catalogue_pdf_url; falls back to Supabase's public bucket URL.
    # --------------------------------------------------------------------------
    @property
    def resolved_catalogue_pdf_url(self) -> str:
        if self.catalogue_pdf_url.strip():
            return self.catalogue_pdf_url.strip()
        if self.supabase_url.strip():
            return (
                f"{self.supabase_url.rstrip('/')}/storage/v1/object/public/"
                "catalogue-assets/BakeBridge-Catalogue.pdf"
            )
        return ""

    # --------------------------------------------------------------------------
    # PROPERTY: supabase_issuer
    # WHAT: Builds the expected "iss" (issuer) URL found inside Supabase login tokens.
    # WHY:  When verifying a JWT token, we check it really came from OUR Supabase
    #       project (not some attacker's fake Supabase project).
    # INPUTS:  None (uses self.supabase_url).
    # OUTPUTS: str like "https://<project>.supabase.co/auth/v1".
    # HOW:     Removes any trailing "/" from supabase_url and appends "/auth/v1".
    # --------------------------------------------------------------------------
    @property
    def supabase_issuer(self) -> str:
        return f"{self.supabase_url.rstrip('/')}/auth/v1"

    # --------------------------------------------------------------------------
    # PROPERTY: supabase_jwks_url
    # WHAT: Builds the URL where Supabase publishes its public keys (JWKS).
    # WHY:  JWKS = "JSON Web Key Set" — a public bulletin board of keys used to
    #       verify modern ES256/RS256 JWT signatures without sharing any secret.
    # INPUTS:  None (uses self.supabase_issuer).
    # OUTPUTS: str like "https://<project>.supabase.co/auth/v1/.well-known/jwks.json".
    # HOW:     Appends the standard "/.well-known/jwks.json" path to supabase_issuer.
    # --------------------------------------------------------------------------
    @property
    def supabase_jwks_url(self) -> str:
        return f"{self.supabase_issuer}/.well-known/jwks.json"


# ------------------------------------------------------------------------------
# FUNCTION: get_settings
# WHAT: Returns the single cached Settings object for the entire app.
# WHY:  Reading and parsing the .env file on every HTTP request would waste time.
#       @lru_cache creates Settings once and hands back the exact same copy forever.
# INPUTS:  None.
# OUTPUTS: Settings instance loaded from .env / environment variables.
# HOW:     "@lru_cache" (Least Recently Used cache) remembers the first return value.
# ------------------------------------------------------------------------------
@lru_cache
def get_settings() -> Settings:
    return Settings()
