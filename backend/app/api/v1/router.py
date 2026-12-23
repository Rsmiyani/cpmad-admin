# ==============================================================================
# FILE OVERVIEW: backend/app/api/v1/router.py
# ==============================================================================
# Plain English: This is the "central switchboard" that gathers every feature's
# API routes (auth, dashboard, bakery, inquiries, payments, whatsapp) and plugs
# them into one combined `api_router`.
#
# How it fits into BakeBridge:
#   main.py attaches `api_router` under "/api/v1".
#   So every sub-router included here automatically becomes part of /api/v1/...
#   (for example: auth_router's "/auth/me" becomes "/api/v1/auth/me").
#
# Analogy: Think of it like a power strip (extension board) — each feature file
# is one appliance plugged in here, and then the power strip plugs into main.py.
# ==============================================================================

# APIRouter lets us group related endpoints across separate files instead of
# cramming thousands of lines into main.py.
from fastapi import APIRouter

# Import each feature module's router and rename it with "as ..." so names don't clash.
from app.api.v1.auth import router as auth_router           # Login, 2FA, /me, logout
from app.api.v1.bakery import router as bakery_router       # Categories, products, variants, orders
from app.api.v1.dashboard import router as dashboard_router # Admin dashboard overview/stats
from app.api.v1.inquiries import router as inquiries_router # Custom cakes & support tickets
from app.api.v1.payments import router as payments_router   # Razorpay payment links & webhooks
from app.api.v1.whatsapp import router as whatsapp_router   # Meta WhatsApp Cloud API webhook & bot

# Create the main empty v1 router container.
api_router = APIRouter()
# Plug in every feature router onto the v1 switchboard.
api_router.include_router(auth_router)
api_router.include_router(dashboard_router)
api_router.include_router(bakery_router)
api_router.include_router(inquiries_router)
api_router.include_router(payments_router)
api_router.include_router(whatsapp_router)
