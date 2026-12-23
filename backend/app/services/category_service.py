# =============================================================================
# FILE OVERVIEW: backend/app/services/category_service.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file manages cake/product "categories" (like "Chocolate Cakes",
#   "Birthday Cakes", "Eggless Treats") inside the BakeBridge database.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - The admin dashboard calls endpoints in `bakery.py` (e.g., GET/POST/PUT
#     `/categories`).
#   - Those endpoints pass the work to `CategoryService` in this file.
#   - Think of this file as the "librarian for category folders": it lists
#     categories, creates new ones, and edits existing ones.
#
# KEY TERMS FOR VIVA:
#   - Service class: A helper class that holds database logic so API files
#     stay clean and easy to read.
#   - SQLAlchemy Session (`db`): A temporary "connection window" to the
#     database that lets us read, add, and save rows safely.
#   - Slug: A URL-friendly version of a name (e.g., "Birthday Cakes" ->
#     "birthday-cakes").
# =============================================================================

# `re` is Python's built-in "regular expressions" tool for finding and
# replacing patterns in text (used below to create clean URL slugs).
import re
# `Session` is the database session type from SQLAlchemy (Python's database library).
from sqlalchemy.orm import Session

# Import the `Category` database table model (each object = one row in the table).
from app.models.bakery import Category


# -----------------------------------------------------------------------------
# FUNCTION: _slugify
# -----------------------------------------------------------------------------
# WHAT: Converts a normal category name into a clean, lowercase, hyphen-separated slug.
# WHY: Slugs avoid spaces/special symbols in URLs and make category IDs neat
#      (example: "  Red Velvet & Cream! " -> "red-velvet-cream").
# INPUTS:
#   - name (str): The raw category name typed by the admin.
# OUTPUTS:
#   - (str): A lowercase string containing only letters, digits, and single hyphens.
# HOW (step-by-step):
#   1. `name.strip().lower()` removes extra outer spaces and turns all letters lowercase.
#   2. `re.sub(r"[^a-z0-9]+", "-", ...)` replaces any run of characters that are NOT
#      letters (a-z) or numbers (0-9) with a single hyphen `-`.
#   3. `.strip("-")` removes any leftover hyphen at the very start or end.
def _slugify(name: str) -> str:
    # Leading underscore `_` is a Python convention meaning "private helper for this file".
    return re.sub(r"[^a-z0-9]+", "-", name.strip().lower()).strip("-")


# -----------------------------------------------------------------------------
# CLASS: CategoryService
# -----------------------------------------------------------------------------
# WHAT: Groups all database operations for product categories in one place.
# WHY: Keeps API route files simple and makes category logic reusable anywhere
#      in the backend.
# INPUTS (when creating an instance):
#   - db (Session): An active database session.
# OUTPUTS:
#   - A `CategoryService` object whose methods read/write the `categories` table.
class CategoryService:
    # `__init__` runs automatically when someone writes `CategoryService(db)`.
    # It stores the database session on `self.db` so every method below can use it.
    def __init__(self, db: Session):
        self.db = db

    # -------------------------------------------------------------------------
    # METHOD: list_categories
    # -------------------------------------------------------------------------
    # WHAT: Fetches categories from the database sorted alphabetically by name.
    # WHY: Used by the admin panel and customer storefront to show available groups.
    # INPUTS:
    #   - include_inactive (bool): If False (default), hides deactivated categories.
    #                              If True, returns both active and inactive ones.
    # OUTPUTS:
    #   - list[Category]: A list of Category database rows.
    # HOW:
    #   1. Start a query asking SQLAlchemy for all rows in the `Category` table.
    #   2. Unless `include_inactive` is True, filter to rows where `is_active` is True.
    #   3. Sort alphabetically (A -> Z) and execute `.all()` to get the full list.
    def list_categories(self, include_inactive: bool = False) -> list[Category]:
        # Build the SQL SELECT query (it doesn't hit the database until `.all()` runs).
        q = self.db.query(Category)
        # If caller only wants active categories, add a SQL `WHERE is_active IS TRUE` filter.
        if not include_inactive:
            # `.is_(True)` is the SQLAlchemy way to write SQL's `IS TRUE`.
            q = q.filter(Category.is_active.is_(True))
        # Sort A-to-Z with `ORDER BY name ASC` and fetch all matching rows as a Python list.
        return q.order_by(Category.name.asc()).all()

    # -------------------------------------------------------------------------
    # METHOD: create_category
    # -------------------------------------------------------------------------
    # WHAT: Creates a new active category and saves it to the database.
    # WHY: Lets the bakery admin organize new cake types (e.g., "Cupcakes").
    # INPUTS:
    #   - name (str): Display name of the new category.
    #   - description (str | None): Optional longer description.
    # OUTPUTS:
    #   - Category: The newly created database row (now including its auto-generated `id`).
    # HOW:
    #   1. Build a `Category` Python object with trimmed name, slug, and `is_active=True`.
    #   2. `db.add(cat)` stages the row for insertion (like putting it in a shopping cart).
    #   3. `db.commit()` permanently saves it to the database (like checking out).
    #   4. `db.refresh(cat)` reloads the row so Python gets DB-generated fields like `id`.
    def create_category(self, name: str, description: str | None = None) -> Category:
        cat = Category(name=name.strip(), slug=_slugify(name), description=description, is_active=True)
        # Stage the new category row to be saved.
        self.db.add(cat)
        # Permanently save (INSERT) the new row in the database.
        self.db.commit()
        # Reload `cat` from the database so fields like `cat.id` are filled in.
        self.db.refresh(cat)
        return cat

    # -------------------------------------------------------------------------
    # METHOD: update_category
    # -------------------------------------------------------------------------
    # WHAT: Updates one or more fields (name, description, active status) of a category.
    # WHY: Lets admins rename a category, edit its description, or hide/show it
    #      without deleting historical data.
    # INPUTS:
    #   - category_id (int): The database ID of the category to change.
    #   - name (str | None): New name (only updated if not None).
    #   - description (str | None): New description (only updated if not None).
    #   - is_active (bool | None): Toggle visibility (only updated if not None).
    # OUTPUTS:
    #   - Category | None: The updated category row, or `None` if that ID doesn't exist.
    # HOW:
    #   1. Look up the category by its ID; return `None` if missing.
    #   2. Only overwrite fields that were actually provided (`is not None`).
    #   3. If the name changed, also regenerate the slug so they stay in sync.
    #   4. Commit the change and refresh the object before returning it.
    def update_category(
        self, category_id: int, name: str | None = None, description: str | None = None, is_active: bool | None = None
    ) -> Category | None:
        # Query `WHERE id = category_id` and return the first match (or `None`).
        cat = self.db.query(Category).filter(Category.id == category_id).first()
        # If no category has that ID, return `None` so the API can respond with 404.
        if not cat:
            return None
        # Only update `name` (and its slug) if the caller actually sent a new name.
        if name is not None:
            cat.name = name.strip()
            cat.slug = _slugify(name)
        # Only update `description` if provided.
        if description is not None:
            cat.description = description
        # Only update `is_active` if provided (using `is not None` so `False` is still applied!).
        if is_active is not None:
            cat.is_active = is_active
        # Save (UPDATE) the modified fields permanently.
        self.db.commit()
        # Reload latest state from the database.
        self.db.refresh(cat)
        return cat
