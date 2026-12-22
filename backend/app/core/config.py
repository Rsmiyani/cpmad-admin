import json
from functools import lru_cache
from typing import Annotated, Any

from pydantic import field_validator
from pydantic_settings import BaseSettings, NoDecode, SettingsConfigDict


class Settings(BaseSettings):
    """Application settings loaded from environment variables or .env."""

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        case_sensitive=False,
        extra="ignore",
    )

    app_name: str = "BakeBridge Admin API"
    environment: str = "development"
    api_v1_prefix: str = "/api/v1"

    database_url: str = ""
    supabase_url: str = ""
    supabase_anon_key: str = ""
    supabase_service_role_key: str = ""
    supabase_jwt_secret: str = ""
    supabase_jwt_audience: str = "authenticated"

    cors_origins: Annotated[list[str], NoDecode] = [
        "http://localhost:8080",
        "http://localhost:3000",
        "https://admin.bakebridge.shop",
    ]
    admin_app_url: str = "https://admin.bakebridge.shop"
    jwks_cache_ttl_seconds: int = 3600

    # WhatsApp Cloud API & Storage
    whatsapp_verify_token: str = "bakebridge_verify_token"
    whatsapp_access_token: str = ""
    whatsapp_phone_number_id: str = ""
    whatsapp_api_version: str = "v21.0"
    whatsapp_app_secret: str = ""
    whatsapp_business_account_id: str = ""
    supabase_storage_bucket: str = "custom-cake-images"
    catalogue_pdf_url: str = ""
    main_backend_base_url: str = "http://localhost:8000"
    internal_api_key: str = ""
    use_mock_main_backend: bool = True

    # Razorpay Payment Links
    razorpay_key_id: str = ""
    razorpay_key_secret: str = ""
    razorpay_webhook_secret: str = ""
    razorpay_callback_base_url: str = "https://api.bakebridge.shop"

    @field_validator("cors_origins", mode="before")
    @classmethod
    def parse_cors_origins(cls, value: Any) -> list[str]:
        if isinstance(value, str):
            stripped = value.strip()
            if not stripped:
                return []
            if stripped.startswith("["):
                parsed = json.loads(stripped)
                return [str(item).strip().rstrip("/") for item in parsed if str(item).strip()]
            return [item.strip().rstrip("/") for item in stripped.split(",") if item.strip()]
        if isinstance(value, list):
            return [str(item).strip().rstrip("/") for item in value if str(item).strip()]
        return []

    @field_validator("database_url", mode="before")
    @classmethod
    def normalize_database_url(cls, value: Any) -> str:
        if not value:
            return ""
        url = str(value).strip()
        if url.startswith("postgres://"):
            url = "postgresql+psycopg://" + url[len("postgres://"):]
        elif url.startswith("postgresql://"):
            url = "postgresql+psycopg://" + url[len("postgresql://"):]
        return url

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

    @property
    def supabase_issuer(self) -> str:
        return f"{self.supabase_url.rstrip('/')}/auth/v1"

    @property
    def supabase_jwks_url(self) -> str:
        return f"{self.supabase_issuer}/.well-known/jwks.json"


@lru_cache
def get_settings() -> Settings:
    return Settings()
