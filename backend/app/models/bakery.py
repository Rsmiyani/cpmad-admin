# ==============================================================================
# FILE OVERVIEW: backend/app/models/bakery.py
# ==============================================================================
# Plain English: Defines the 6 core bakery database tables for the menu/catalogue,
# stock history, and customer orders.
#
# How it fits into BakeBridge:
#   Category (e.g., "Birthday Cakes")
#       --> has many Products (e.g., "GK-01 Chocolate Truffle")
#           --> has many ProductVariants (e.g., "500 GM @ ₹450", "1 KG @ ₹900")
#               --> has many InventoryTransactions (stock +10 / -2 audit entries)
#   Customer (from conversation.py)
#       --> places many Orders (order number, totals, Razorpay payment link, status)
#           --> has many OrderItems (frozen snapshot of each cake bought + price!)
#
# Viva Keywords Explained:
#   - Numeric(10, 2): Exact decimal number for MONEY (up to 10 digits, 2 after decimal).
#     We NEVER use Float for money because floating-point math causes tiny rounding
#     bugs like 0.1 + 0.2 = 0.30000000000000004!
#   - "Snapshot" columns (product_name_snapshot, unit_price_snapshot): We copy the
#     cake's name & price onto the order receipt at purchase time. That way, if the
#     bakery raises prices next month, old customer receipts stay accurate!
#   - ondelete="RESTRICT": Blocks deleting a customer who already has orders.
#   - ondelete="CASCADE": Deleting a parent (e.g., Order) deletes its children (OrderItems).
#   - ondelete="SET NULL": Deleting a Category keeps the Product (just sets category_id = NULL).
#   - UniqueConstraint: Prevents two rows from having the same combo (e.g., two "1 KG" rows for the same cake).
# ==============================================================================

# datetime and timezone help us record exact UTC timestamps.
from datetime import datetime, timezone
# SQLAlchemy classic Column-style table definitions and constraint types.
from sqlalchemy import Boolean, Column, DateTime, ForeignKey, Integer, Numeric, String, Text, UniqueConstraint
# relationship creates convenient Python links between related tables (avoids manual JOINs).
from sqlalchemy.orm import relationship

# Base parent class so SQLAlchemy tracks all 6 bakery tables.
from app.db.session import Base


# ------------------------------------------------------------------------------
# HELPER FUNCTION: _utcnow
# WHAT: Returns the current date and time in UTC timezone.
# WHY:  Storing all timestamps in UTC prevents confusion across time zones and
#       daylight-saving changes. Passed as `default=_utcnow` (no parentheses!)
#       so Python calls it fresh for EVERY new row instead of once at startup.
# INPUTS:  None.
# OUTPUTS: timezone-aware datetime in UTC.
# HOW:     Calls Python's built-in datetime.now(timezone.utc).
# ------------------------------------------------------------------------------
def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


# ------------------------------------------------------------------------------
# CLASS (TABLE): Category  ->  "categories"
# WHAT: Groups bakery products into categories (e.g., Chocolate Cakes, Pastries).
# WHY:  Makes browsing/filtering the menu clean in both WhatsApp and Admin Dashboard.
# INPUTS:  name, slug (URL-friendly text like "chocolate-cakes"), optional description.
# OUTPUTS: One category row with a .products relationship list.
# HOW:     Standard SQLAlchemy table inheriting from Base.
# ------------------------------------------------------------------------------
class Category(Base):
    __tablename__ = "categories"

    id = Column(Integer, primary_key=True, index=True)
    name = Column(String(100), unique=True, nullable=False)
    # slug = lowercase URL-safe version of the name (e.g., "birthday-cakes").
    slug = Column(String(100), unique=True, nullable=False, index=True)
    description = Column(Text, nullable=True)
    is_active = Column(Boolean, nullable=False, default=True)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)
    updated_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow, onupdate=_utcnow)

    # One Category -> many Products. back_populates="category" links both directions.
    products = relationship("Product", back_populates="category")


# ------------------------------------------------------------------------------
# CLASS (TABLE): Product  ->  "products"
# WHAT: Represents one cake or bakery item in the BakeBridge catalogue (e.g., GK-01).
# WHY:  Stores shared info like cake code, photo, weight rules, base price, and
#       admin review flags in one place.
# INPUTS:  product_code, optional name/description/category_id/image_url/weight rules/base_price.
# OUTPUTS: One product row linked to its Category and list of ProductVariants.
# HOW:     Uses ForeignKey to Category (SET NULL if category is deleted) and
#          one-to-many relationship to ProductVariant (CASCADE delete).
# ------------------------------------------------------------------------------
class Product(Base):
    __tablename__ = "products"

    id = Column(Integer, primary_key=True, index=True)
    # Short code customers type on WhatsApp (e.g., "GK-01"). Must be unique!
    product_code = Column(String(32), unique=True, nullable=False, index=True)
    name = Column(String(150), nullable=True)
    description = Column(Text, nullable=True)
    # ForeignKey links to categories.id. SET NULL keeps the cake if its category is removed.
    category_id = Column(Integer, ForeignKey("categories.id", ondelete="SET NULL"), nullable=True, index=True)
    image_url = Column(String(500), nullable=True)
    # Which page of the PDF catalogue this cake appears on (for easy reference).
    catalogue_page = Column(Integer, nullable=True)
    # Weight rules in grams (e.g., min=500g, max=5000g, step=500g -> 500g, 1kg, 1.5kg...).
    min_weight_g = Column(Integer, nullable=True)
    max_weight_g = Column(Integer, nullable=True)
    weight_step_g = Column(Integer, nullable=True)
    # Exact decimal price for the minimum weight (Numeric(10, 2) avoids float rounding bugs!).
    base_price = Column(Numeric(10, 2), nullable=True)
    is_catalogue_item = Column(Boolean, nullable=False, default=False)
    is_active = Column(Boolean, nullable=False, default=False)
    is_featured = Column(Boolean, nullable=False, default=False)
    # Flag for newly imported items waiting for an admin to verify details before going live.
    needs_review = Column(Boolean, nullable=False, default=True)
    review_notes = Column(Text, nullable=True)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)
    updated_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow, onupdate=_utcnow)

    # Link back to parent Category.
    category = relationship("Category", back_populates="products")
    # One Product -> many ProductVariants. If a Product is deleted, delete its variants too.
    variants = relationship("ProductVariant", back_populates="product", cascade="all, delete-orphan")


# ------------------------------------------------------------------------------
# CLASS (TABLE): ProductVariant  ->  "product_variants"
# WHAT: Represents one specific size/weight option of a cake (e.g., "1 KG" of GK-01).
# WHY:  One cake can be sold in multiple weights with different prices, stock
#       counts, and daily baking capacity.
# INPUTS:  product_id, weight label, price, availability, stock/capacity settings.
# OUTPUTS: One sellable variant row linked to Product and InventoryTransaction history.
# HOW:     UniqueConstraint ensures the same product cannot have duplicate "1 KG" rows.
# ------------------------------------------------------------------------------
class ProductVariant(Base):
    __tablename__ = "product_variants"
    # Composite unique rule: (product_id, weight) must be unique as a pair.
    # (Two DIFFERENT cakes can both have "1 KG", but the SAME cake cannot have two "1 KG" rows.)
    __table_args__ = (UniqueConstraint("product_id", "weight", name="uq_product_variant_weight"),)

    id = Column(Integer, primary_key=True, index=True)
    # ForeignKey to products.id. CASCADE removes variants if the parent product is deleted.
    product_id = Column(Integer, ForeignKey("products.id", ondelete="CASCADE"), nullable=False, index=True)
    weight = Column(String(40), nullable=False)
    price = Column(Numeric(10, 2), nullable=True)
    is_available = Column(Boolean, nullable=False, default=True)
    stock_quantity = Column(Integer, nullable=True)
    # True = baked fresh after order (no shelf stock needed); False = track stock_quantity.
    is_made_to_order = Column(Boolean, nullable=False, default=True)
    daily_capacity = Column(Integer, nullable=True)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)
    updated_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow, onupdate=_utcnow)

    # Link back to parent Product.
    product = relationship("Product", back_populates="variants")
    # One variant -> many stock change log entries.
    transactions = relationship("InventoryTransaction", back_populates="variant", cascade="all, delete-orphan")


# ------------------------------------------------------------------------------
# CLASS (TABLE): InventoryTransaction  ->  "inventory_transactions"
# WHAT: Audit log recording every stock increase (+10) or decrease (-2) for a variant.
# WHY:  Instead of just overwriting stock_quantity silently, this ledger tells
#       the bakery owner WHY stock changed (e.g., "Restocked", "Order BB-104").
# INPUTS:  variant_id, change_amount (positive or negative integer), reason.
# OUTPUTS: One immutable stock-movement history row.
# HOW:     Linked via ForeignKey to product_variants.id.
# ------------------------------------------------------------------------------
class InventoryTransaction(Base):
    __tablename__ = "inventory_transactions"

    id = Column(Integer, primary_key=True, index=True)
    variant_id = Column(Integer, ForeignKey("product_variants.id", ondelete="CASCADE"), nullable=False, index=True)
    # Positive = stock added, negative = stock sold/removed.
    change_amount = Column(Integer, nullable=False)
    reason = Column(String(200), nullable=False)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)

    variant = relationship("ProductVariant", back_populates="transactions")


# ------------------------------------------------------------------------------
# CLASS (TABLE): Order  ->  "orders"
# WHAT: Stores one customer order header (order number, money totals, pickup/delivery,
#       Razorpay payment status/links, and order status).
# WHY:  Central record connecting the customer, payment gateway (Razorpay), and
#       bakery fulfilment workflow (Admin Dashboard).
# INPUTS:  order_number, customer_id, totals, fulfilment_type, payment/order status, etc.
# OUTPUTS: One order row with a .items list of OrderItem rows.
# HOW:     Uses idempotency_key to prevent duplicate orders if WhatsApp retries a
#          webhook message, and ForeignKey to customers.id with ondelete="RESTRICT".
# ------------------------------------------------------------------------------
class Order(Base):
    __tablename__ = "orders"

    id = Column(Integer, primary_key=True, index=True)
    # Friendly unique code shown to customers & admins (e.g., "BB-2026-0001").
    order_number = Column(String(32), unique=True, nullable=False, index=True)
    # RESTRICT = database refuses to delete a customer while they still have orders (protects billing records!).
    customer_id = Column(Integer, ForeignKey("customers.id", ondelete="RESTRICT"), nullable=False, index=True)
    total_quantity = Column(Integer, nullable=False, default=0)
    # All money columns use Numeric(10, 2) for exact paise/rupee arithmetic.
    subtotal = Column(Numeric(10, 2), nullable=False, default=0)
    additional_charges = Column(Numeric(10, 2), nullable=False, default=0)
    discount = Column(Numeric(10, 2), nullable=False, default=0)
    final_total = Column(Numeric(10, 2), nullable=False, default=0)
    fulfilment_type = Column(String(20), nullable=False, default="pickup")  # pickup | delivery
    delivery_address = Column(Text, nullable=True)
    requested_datetime = Column(String(100), nullable=True)
    payment_status = Column(String(32), nullable=False, default="PAYMENT_PENDING")
    order_status = Column(String(32), nullable=False, default="PENDING")
    order_source = Column(String(20), nullable=False, default="whatsapp")  # whatsapp | admin | pwa
    # Idempotency key = unique tag per checkout attempt. Prevents double-charging/double-creating
    # the same order if a network request is accidentally sent twice!
    idempotency_key = Column(String(128), unique=True, nullable=True, index=True)
    # Razorpay Payment Link tracking fields for matching webhook payment confirmations.
    razorpay_payment_link_id = Column(String(64), nullable=True, index=True)
    razorpay_payment_link_url = Column(String(500), nullable=True)
    razorpay_payment_id = Column(String(64), nullable=True, index=True)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)
    updated_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow, onupdate=_utcnow)

    # One Order -> many OrderItems. Deleting an Order deletes its line items automatically.
    items = relationship("OrderItem", back_populates="order", cascade="all, delete-orphan")


# ------------------------------------------------------------------------------
# CLASS (TABLE): OrderItem  ->  "order_items"
# WHAT: One line item inside an Order (like one row on a printed shop receipt).
# WHY:  Stores SNAPSHOT copies of product name and unit price at the moment of
#       order so future menu edits or price hikes never corrupt old invoices.
# INPUTS:  order_id, optional product_id, snapshots of code/name/weight/price, qty, line_total.
# OUTPUTS: One receipt line row linked to its parent Order.
# HOW:     product_id uses SET NULL so old receipts survive even if a cake is discontinued.
# ------------------------------------------------------------------------------
class OrderItem(Base):
    __tablename__ = "order_items"

    id = Column(Integer, primary_key=True, index=True)
    # If parent Order is deleted, delete its line items too (CASCADE).
    order_id = Column(Integer, ForeignKey("orders.id", ondelete="CASCADE"), nullable=False, index=True)
    # SET NULL keeps historical order line even if the cake is later removed from the catalogue.
    product_id = Column(Integer, ForeignKey("products.id", ondelete="SET NULL"), nullable=True, index=True)
    product_code = Column(String(32), nullable=False)
    # "Snapshot" = frozen copy of the name & price at checkout time.
    product_name_snapshot = Column(String(150), nullable=False)
    selected_weight = Column(String(40), nullable=False)
    quantity = Column(Integer, nullable=False)
    unit_price_snapshot = Column(Numeric(10, 2), nullable=False)
    line_total = Column(Numeric(10, 2), nullable=False)

    # Link back to the parent Order object.
    order = relationship("Order", back_populates="items")
