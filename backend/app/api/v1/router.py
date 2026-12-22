from fastapi import APIRouter

from app.api.v1.auth import router as auth_router
from app.api.v1.bakery import router as bakery_router
from app.api.v1.dashboard import router as dashboard_router
from app.api.v1.inquiries import router as inquiries_router
from app.api.v1.payments import router as payments_router
from app.api.v1.whatsapp import router as whatsapp_router

api_router = APIRouter()
api_router.include_router(auth_router)
api_router.include_router(dashboard_router)
api_router.include_router(bakery_router)
api_router.include_router(inquiries_router)
api_router.include_router(payments_router)
api_router.include_router(whatsapp_router)
