# ==============================================================================
# FILE OVERVIEW: backend/app/models/custom_cake.py
# ==============================================================================
# Plain English: Defines the 3 database tables for non-standard requests that
# need human bakery review:
#   1. CustomCakeRequest: Customer's custom cake specs (flavour, shape, date, quote).
#   2. CustomCakeImage: Metadata for reference photos uploaded by the customer.
#   3. SupportTicket: Customer complaints or help requests raised via WhatsApp.
#
# How it fits into BakeBridge:
#   Standard catalogue cakes go into `orders`. Custom-design cakes (where the
#   customer sends a Pinterest/Instagram photo and wants a price quote) start
#   here so admins can review the photo and quote a custom price!
# ==============================================================================

# datetime and timezone let us stamp UTC creation/update times.
from datetime import datetime, timezone
# SQLAlchemy column types and ForeignKey link helper.
from sqlalchemy import Column, DateTime, ForeignKey, Integer, Numeric, String, Text
# relationship creates easy Python navigation between request <-> images.
from sqlalchemy.orm import relationship

# Base parent class from session.py so SQLAlchemy tracks these tables.
from app.db.session import Base


# ------------------------------------------------------------------------------
# HELPER FUNCTION: _utcnow
# WHAT: Returns the current timestamp in UTC.
# WHY:  Passed as default=_utcnow so SQLAlchemy calls it fresh per row inserted.
# INPUTS:  None.
# OUTPUTS: timezone-aware UTC datetime.
# HOW:     Calls datetime.now(timezone.utc).
# ------------------------------------------------------------------------------
def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


# ------------------------------------------------------------------------------
# CLASS (TABLE): CustomCakeRequest  ->  "custom_cake_requests"
# WHAT: Stores all details of a bespoke/custom cake inquiry from WhatsApp.
# WHY:  Custom cakes don't have a fixed price until the baker reviews the design
#       photo and sets quoted_price from the Admin Dashboard.
# INPUTS:  request_code, whatsapp_number, cake preferences, optional quoted_price/status.
# OUTPUTS: One inquiry row with an .images list of attached CustomCakeImage rows.
# HOW:     Starts in status="IMAGE_PENDING", then moves through review/quoted/paid.
# ------------------------------------------------------------------------------
class CustomCakeRequest(Base):
    __tablename__ = "custom_cake_requests"

    id = Column(Integer, primary_key=True, index=True)
    # Human-friendly unique tracking code (e.g., "CCR-001").
    request_code = Column(String(32), unique=True, nullable=False, index=True)
    whatsapp_number = Column(String(20), nullable=False, index=True)
    customer_name = Column(String(120), nullable=True)
    weight = Column(String(40), nullable=True)
    flavour = Column(String(80), nullable=True)
    shape = Column(String(60), nullable=True)
    occasion = Column(String(80), nullable=True)
    special_instructions = Column(Text, nullable=True)
    required_date = Column(String(60), nullable=True)
    fulfilment_type = Column(String(20), nullable=True)
    # Exact decimal quote set by the baker (Numeric avoids floating-point rounding errors).
    quoted_price = Column(Numeric(10, 2), nullable=True)
    status = Column(String(40), nullable=False, default="IMAGE_PENDING")
    # Optional order ID if forwarded to the main backend after approval.
    main_backend_order_id = Column(String(64), nullable=True)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)
    updated_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow, onupdate=_utcnow)

    # One CustomCakeRequest -> many reference photos. Deleting the request deletes its image rows too.
    images = relationship("CustomCakeImage", back_populates="request", cascade="all, delete-orphan")


# ------------------------------------------------------------------------------
# CLASS (TABLE): CustomCakeImage  ->  "custom_cake_images"
# WHAT: Stores file metadata (path, MIME type, size) for each custom cake photo.
# WHY:  Actual image bytes are stored in Supabase Storage (NOT inside the SQL DB,
#       which would make the DB huge and slow). This table remembers WHERE each file lives.
# INPUTS:  request_id, storage_path, mime_type (e.g., "image/jpeg"), file_size_bytes.
# OUTPUTS: One metadata row linked back to its parent CustomCakeRequest.
# HOW:     ForeignKey points to custom_cake_requests.id.
# ------------------------------------------------------------------------------
class CustomCakeImage(Base):
    __tablename__ = "custom_cake_images"

    id = Column(Integer, primary_key=True, index=True)
    # Links this image to the custom cake request it belongs to.
    request_id = Column(Integer, ForeignKey("custom_cake_requests.id"), nullable=False, index=True)
    # Path inside Supabase Storage bucket (e.g., "custom-cakes/CCR-001/photo1.jpg").
    storage_path = Column(String(255), nullable=False)
    # File type verified by Pillow in validators.py (e.g., "image/jpeg", "image/png").
    mime_type = Column(String(64), nullable=False)
    # Size in bytes (enforced <= 5 MB before uploading).
    file_size_bytes = Column(Integer, nullable=False)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)

    # Link back to parent CustomCakeRequest object.
    request = relationship("CustomCakeRequest", back_populates="images")


# ------------------------------------------------------------------------------
# CLASS (TABLE): SupportTicket  ->  "support_tickets"
# WHAT: Stores customer help requests or complaints submitted via WhatsApp.
# WHY:  Gives admins an organized inbox of open issues ("OPEN" -> resolved) instead
#       of losing messages inside chat history.
# INPUTS:  whatsapp_number, description text, status (defaults to "OPEN").
# OUTPUTS: One support ticket row.
# HOW:     Simple standalone table indexed by whatsapp_number.
# ------------------------------------------------------------------------------
class SupportTicket(Base):
    __tablename__ = "support_tickets"

    id = Column(Integer, primary_key=True, index=True)
    whatsapp_number = Column(String(20), nullable=False, index=True)
    description = Column(Text, nullable=False)
    status = Column(String(32), nullable=False, default="OPEN")
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)
