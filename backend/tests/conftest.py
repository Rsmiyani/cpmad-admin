import pytest

from app.core.config import get_settings


@pytest.fixture(autouse=True)
def _isolate_razorpay_defaults(monkeypatch):
    """Prevent unrelated tests from reading real Razorpay keys out of local .env."""
    monkeypatch.setenv("RAZORPAY_KEY_ID", "")
    monkeypatch.setenv("RAZORPAY_KEY_SECRET", "")
    monkeypatch.setenv("RAZORPAY_WEBHOOK_SECRET", "")
    get_settings.cache_clear()
    yield
    get_settings.cache_clear()
