# =============================================================================
# FILE OVERVIEW: backend/app/services/product_service.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file handles all database operations for bakery products (cakes,
#   pastries, etc.) and their weight/price variants (e.g., 500G = ₹600, 1KG = ₹1100).
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - `bakery.py` uses `ProductService` for admin CRUD endpoints (`/products`).
#   - `backend_client.py` uses it so the WhatsApp bot can show the live menu to
#     customers and look up cake details by ID or product code.
#
# KEY TERMS FOR VIVA:
#   - `Decimal`: Exact base-10 number type used for money (avoids rounding bugs
#     that normal `float` numbers can have, like `0.1 + 0.2 = 0.30000000000000004`).
#   - `joinedload`: Loads related `variants` and `category` in one SQL JOIN so
#     we don't trigger slow extra queries for every product.
#   - `db.flush()` vs `db.commit()`: `flush()` sends the INSERT temporarily so
#     we get `product.id` for child variants, while `commit()` saves everything
#     permanently at the end.
#   - Soft delete (`deactivate_product`): Marks `is_active = False` instead of
#     deleting the row, so past orders referencing that cake stay intact.
# =============================================================================

# `Decimal` keeps money values exact (no floating-point rounding glitches).
from decimal import Decimal
# `Session` = DB session; `joinedload` = eager-load related tables in one query.
from sqlalchemy.orm import Session, joinedload

# Import the parent `Product` model and child `ProductVariant` (weight/price) model.
from app.models.bakery import Product, ProductVariant


# -----------------------------------------------------------------------------
# CLASS: ProductService
# -----------------------------------------------------------------------------
# WHAT: Provides reusable methods to list, find, create, update, and deactivate products.
# WHY: Keeps product database rules (like uppercasing `product_code` and creating
#      variants atomically) in one single place.
class ProductService:
    # Store the active SQLAlchemy session for all methods.
    def __init__(self, db: Session):
        self.db = db

    # -------------------------------------------------------------------------
    # METHOD: list_products
    # -------------------------------------------------------------------------
    # WHAT: Fetches products from the DB with optional active-only and featured-only filters.
    # WHY: WhatsApp bot requests `active_only=True` so hidden drafts aren't sold;
    #      admin dashboard can request `active_only=False` to manage all cakes.
    # INPUTS:
    #   - active_only (bool): Only include products where `is_active` is True.
    #   - featured_only (bool): Only include products marked as featured.
    # OUTPUTS:
    #   - list[Product]: List of products with `.variants` and `.category` preloaded.
    # HOW: Builds a query with `joinedload`, conditionally adds `WHERE` filters,
    #      sorts by ID ascending, and calls `.all()`.
    def list_products(self, active_only: bool = True, featured_only: bool = False) -> list[Product]:
        # Eager-load variants and category so accessing them later needs zero extra SQL queries.
        q = self.db.query(Product).options(joinedload(Product.variants), joinedload(Product.category))
        # Filter out deactivated/draft products when `active_only` is True.
        if active_only:
            q = q.filter(Product.is_active.is_(True))
        # Filter to highlighted/featured cakes when requested.
        if featured_only:
            q = q.filter(Product.is_featured.is_(True))
        return q.order_by(Product.id.asc()).all()

    # -------------------------------------------------------------------------
    # METHOD: get_by_id
    # -------------------------------------------------------------------------
    # WHAT: Looks up one product by its numeric primary key `id`.
    # WHY: Used when viewing or updating a single product.
    # INPUTS: product_id (int) — database ID of the product.
    # OUTPUTS: Product | None — the matching product (with variants & category), or `None`.
    # HOW: Queries `Product` with eager loading and filters `Product.id == product_id`.
    def get_by_id(self, product_id: int) -> Product | None:
        return (
            self.db.query(Product)
            .options(joinedload(Product.variants), joinedload(Product.category))
            .filter(Product.id == product_id)
            .first()
        )

    # -------------------------------------------------------------------------
    # METHOD: get_by_code
    # -------------------------------------------------------------------------
    # WHAT: Looks up one product by its human-readable SKU/code (e.g., "CHOC-01").
    # WHY: Customers or catalogue references often use product codes instead of DB IDs.
    # INPUTS: product_code (str) — case-insensitive product code.
    # OUTPUTS: Product | None — the matching product, or `None`.
    # HOW: Trims spaces and uppercases the code first so `"choc-01 "` matches `"CHOC-01"`.
    def get_by_code(self, product_code: str) -> Product | None:
        code = product_code.strip().upper()
        return (
            self.db.query(Product)
            .options(joinedload(Product.variants), joinedload(Product.category))
            .filter(Product.product_code == code)
            .first()
        )

    # -------------------------------------------------------------------------
    # METHOD: create_product
    # -------------------------------------------------------------------------
    # WHAT: Creates a new product AND all of its weight/price variants in one transaction.
    # WHY: A product without its variants saved together could leave half-created data
    #      if something failed halfway through.
    # INPUTS:
    #   - product_code, name, description, category_id, image_url, catalogue_page: Product info.
    #   - is_active, is_featured, needs_review, review_notes: Status/review flags.
    #   - variants (list[dict] | None): Optional list of weight/price dicts.
    # OUTPUTS:
    #   - Product: The newly saved product row.
    # HOW:
    #   1. Create the `Product` object with uppercase `product_code`.
    #   2. `db.add(product)` + `db.flush()` assigns `product.id` inside the transaction
    #      without committing yet.
    #   3. Loop through each variant dict, convert price to `Decimal`, and attach `product_id`.
    #   4. `db.commit()` saves the product AND all variants atomically; `refresh()` reloads it.
    def create_product(
        self,
        product_code: str,
        name: str | None = None,
        description: str | None = None,
        category_id: int | None = None,
        image_url: str | None = None,
        catalogue_page: int | None = None,
        is_active: bool = False,
        is_featured: bool = False,
        needs_review: bool = True,
        review_notes: str | None = None,
        variants: list[dict] | None = None,
    ) -> Product:
        # Build the parent Product row.
        product = Product(
            product_code=product_code.strip().upper(),
            name=name,
            description=description,
            category_id=category_id,
            image_url=image_url,
            catalogue_page=catalogue_page,
            is_active=is_active,
            is_featured=is_featured,
            needs_review=needs_review,
            review_notes=review_notes,
        )
        # Stage the parent row.
        self.db.add(product)
        # `flush()` sends SQL temporarily so the database generates `product.id` for child rows below.
        self.db.flush()

        # Create every child weight/price variant linked to `product.id`.
        for v in variants or []:
            self.db.add(
                ProductVariant(
                    product_id=product.id,
                    weight=v["weight"].strip().upper(),
                    # Convert via `str()` first so floats like 499.95 become exact Decimals.
                    price=Decimal(str(v["price"])) if v.get("price") is not None else None,
                    is_available=v.get("is_available", True),
                    stock_quantity=v.get("stock_quantity"),
                    is_made_to_order=v.get("is_made_to_order", True),
                    daily_capacity=v.get("daily_capacity"),
                )
            )
        # Save the product and all its variants together in one permanent transaction.
        self.db.commit()
        self.db.refresh(product)
        return product

    # -------------------------------------------------------------------------
    # METHOD: update_product
    # -------------------------------------------------------------------------
    # WHAT: Updates allowed fields on an existing product.
    # WHY: Lets admins edit name, price metadata, active status, etc. safely.
    # INPUTS:
    #   - product_id (int): ID of the product to update.
    #   - **fields: Any keyword arguments containing field names and new values.
    # OUTPUTS:
    #   - Product | None: Updated product, or `None` if ID doesn't exist.
    # HOW:
    #   1. Fetch the product; return `None` if missing.
    #   2. Loop over an explicit ALLOWLIST of safe field names (prevents accidental
    #      or malicious modification of fields like `id`).
    #   3. Use `setattr(product, key, value)` to update each allowed field that was passed.
    #   4. Commit and refresh the row.
    def update_product(self, product_id: int, **fields) -> Product | None:
        product = self.get_by_id(product_id)
        if not product:
            return None
        # Security/safety allowlist: only these exact columns may be updated here.
        for key in ("name", "description", "category_id", "image_url", "is_active", "is_featured", "needs_review", "review_notes"):
            if key in fields and fields[key] is not None:
                # `setattr(obj, "name", "Cake")` is the same as writing `obj.name = "Cake"`.
                setattr(product, key, fields[key])
        self.db.commit()
        self.db.refresh(product)
        return product

    # -------------------------------------------------------------------------
    # METHOD: deactivate_product
    # -------------------------------------------------------------------------
    # WHAT: Hides a product from customers by setting `is_active = False` ("soft delete").
    # WHY: We never permanently DELETE a cake that might appear in past orders,
    #      because that would break order history and reports.
    # INPUTS: product_id (int) — ID of the product to hide.
    # OUTPUTS: Product | None — the deactivated product, or `None` if not found.
    # HOW: Simply delegates to `update_product(product_id, is_active=False)`.
    def deactivate_product(self, product_id: int) -> Product | None:
        return self.update_product(product_id, is_active=False)
