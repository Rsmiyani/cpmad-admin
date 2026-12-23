# ==============================================================================
# FILE OVERVIEW: backend/app/models/__init__.py
# ==============================================================================
# Plain English: This is the "table of contents" / central index for all
# database table models in BakeBridge.
#
# How it fits into BakeBridge:
#   Python treats any folder with an __init__.py file as a package. By importing
#   every model here, other files can do:
#       from app.models import Order, Product, AdminUser
#   instead of remembering which specific file each model lives in.
#   It also guarantees SQLAlchemy discovers ALL tables when creating/migrating
#   the database schema (Base.metadata).
#
# Analogy: Think of it as the index page at the front of a textbook listing
# every chapter and making sure no page gets left out when printing.
# ==============================================================================

# Admin authentication, 2FA challenges, verified sessions, and audit log tables.
from app.models.admin_user import (
    Admin2faChallenge,
    AdminAuditLog,
    AdminUser,
    AdminVerifiedSession,
)
# Bakery catalogue, stock tracking, and customer order tables.
from app.models.bakery import Category, InventoryTransaction, Order, OrderItem, Product, ProductVariant
# WhatsApp customer profile, chat state machine, message history, and webhook dedup tables.
from app.models.conversation import Conversation, Customer, MessageLog, WebhookEvent
# Custom cake requests, uploaded reference photos, and customer support ticket tables.
from app.models.custom_cake import CustomCakeImage, CustomCakeRequest, SupportTicket

# __all__ is a special Python list defining the "official public exports" of this package.
# It tells tools, linters, and `from app.models import *` exactly which names are exposed.
__all__ = [
    "AdminUser",
    "Admin2faChallenge",
    "AdminVerifiedSession",
    "AdminAuditLog",
    "Category",
    "Product",
    "ProductVariant",
    "InventoryTransaction",
    "Order",
    "OrderItem",
    "Customer",
    "Conversation",
    "MessageLog",
    "WebhookEvent",
    "CustomCakeRequest",
    "CustomCakeImage",
    "SupportTicket",
]
