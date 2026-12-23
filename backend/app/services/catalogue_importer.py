# ==============================================================================
# FILE OVERVIEW:
# This file is BakeBridge's "cake catalogue importer".
# The bakery originally had a 13-page scanned PDF catalogue of design cakes
# (with codes like GK-01, GK-02, ..., GK-151). Instead of typing 150 cakes by
# hand into the admin dashboard, this file imports them into the database in bulk.
#
# There are TWO importers inside this file:
# 1. `import_catalogue(db)` — older/legacy importer that loads hardcoded
#    `CATALOGUE_ENTRIES` extracted from the scanned PDF (without prices, so
#    every cake starts inactive and marked `needs_review=True`).
# 2. `import_catalogue_from_json(db, json_path)` — newer importer that reads
#    `BakeBridge_Cakes.json` using Option A "proportional pricing" (each cake
#    stores 1 minimum weight + 1 base price, and the backend automatically
#    calculates prices for bigger weights up to 5 KG).
#
# Both functions are "idempotent": you can safely run them multiple times
# without creating duplicate product rows in the database!
# ==============================================================================

# Exact decimal type for money prices (avoids floating-point rounding bugs like 0.1 + 0.2 = 0.30000000000000004).
from decimal import Decimal
# Parses the JSON catalogue file into Python lists/dictionaries.
import json
# Modern helper for reading files from disk cleanly across Windows/Mac/Linux.
from pathlib import Path

# SQLAlchemy database session type.
from sqlalchemy.orm import Session

# Database models for Categories, Products, and ProductVariants (weights/prices).
from app.models.bakery import Category, Product, ProductVariant
# Shared weight constants (max 5000g = 5 KG, step 500g) and label formatter ("500 GM", "1.5 KG").
from app.utils.pricing import (
    DEFAULT_MAX_WEIGHT_G,
    DEFAULT_WEIGHT_STEP_G,
    format_weight_label,
)

# Extracted from the 13-page scanned BakeBridge cake catalogue PDF.
# Handwritten prices are intentionally omitted (price=None, is_active=False, needs_review=True).
# Each tuple is: (cake_code, weight_label, pdf_page_number).
CATALOGUE_ENTRIES: list[tuple[str, str, int]] = [
    # Page 2: GK-01 to GK-15
    ("GK-01", "500 GM", 2), ("GK-02", "500 GM", 2), ("GK-03", "500 GM", 2),
    ("GK-04", "500 GM", 2), ("GK-05", "500 GM", 2), ("GK-06", "500 GM", 2),
    ("GK-07", "500 GM", 2), ("GK-08", "500 GM", 2), ("GK-09", "500 GM", 2),
    ("GK-10", "500 GM", 2), ("GK-11", "500 GM", 2), ("GK-12", "500 GM", 2),
    ("GK-13", "500 GM", 2), ("GK-14", "500 GM", 2), ("GK-15", "500 GM", 2),
    # Page 3: GK-31 to GK-45
    ("GK-31", "1 KG", 3), ("GK-32", "1 KG", 3), ("GK-33", "1 KG", 3),
    ("GK-34", "1 KG", 3), ("GK-35", "1 KG", 3), ("GK-36", "1 KG", 3),
    ("GK-37", "1 KG", 3), ("GK-38", "1 KG", 3), ("GK-39", "2 KG", 3),
    ("GK-40", "1 KG", 3), ("GK-41", "1 KG", 3), ("GK-42", "1 KG", 3),
    ("GK-43", "1 KG", 3), ("GK-44", "1 KG", 3), ("GK-45", "1 KG", 3),
    # Page 4: GK-16 to GK-30
    ("GK-16", "1 KG", 4), ("GK-17", "1 KG", 4), ("GK-18", "1 KG", 4),
    ("GK-19", "1 KG", 4), ("GK-20", "1 KG", 4), ("GK-21", "1.5 KG", 4),
    ("GK-22", "1 KG", 4), ("GK-23", "1.5 KG", 4), ("GK-24", "1 KG", 4),
    ("GK-25", "1 KG", 4), ("GK-26", "1 KG", 4), ("GK-27", "1 KG", 4),
    ("GK-28", "1 KG", 4), ("GK-29", "1 KG", 4), ("GK-30", "1.5 KG", 4),
    # Page 5: GK-61 to GK-75
    ("GK-61", "1.5 KG", 5), ("GK-62", "1 KG", 5), ("GK-63", "1 KG", 5),
    ("GK-64", "1.5 KG", 5), ("GK-65", "1 KG", 5), ("GK-66", "1 KG", 5),
    ("GK-67", "1 KG", 5), ("GK-68", "1 KG", 5), ("GK-69", "1 KG", 5),
    ("GK-70", "1 KG", 5), ("GK-71", "1.5 KG", 5), ("GK-72", "1 KG", 5),
    ("GK-73", "1 KG", 5), ("GK-74", "1 KG", 5), ("GK-75", "1 KG", 5),
    # Page 6: GK-76 to GK-90 (GK-88 absent; GK-89 appears twice)
    ("GK-76", "1.5 KG", 6), ("GK-77", "1.5 KG", 6), ("GK-78", "1 KG", 6),
    ("GK-79", "1 KG", 6), ("GK-80", "1 KG", 6), ("GK-81", "1 KG", 6),
    ("GK-82", "1 KG", 6), ("GK-83", "1.5 KG", 6), ("GK-84", "1 KG", 6),
    ("GK-85", "1 KG", 6), ("GK-86", "1 KG", 6), ("GK-87", "1 KG", 6),
    ("GK-89", "2 KG", 6), ("GK-89", "3 KG", 6), ("GK-90", "2 KG", 6),
    # Page 7: GK-46 to GK-60
    ("GK-46", "1 KG", 7), ("GK-47", "1.5 KG", 7), ("GK-48", "1 KG", 7),
    ("GK-49", "2 KG", 7), ("GK-50", "1 KG", 7), ("GK-51", "1.5 KG", 7),
    ("GK-52", "1 KG", 7), ("GK-53", "1 KG", 7), ("GK-54", "1 KG", 7),
    ("GK-55", "2 KG", 7), ("GK-56", "1 KG", 7), ("GK-57", "1 KG", 7),
    ("GK-58", "1 KG", 7), ("GK-59", "1 KG", 7), ("GK-60", "1 KG", 7),
    # Page 8: GK-103 to GK-113
    ("GK-103", "1.5 KG", 8), ("GK-104", "2 KG", 8), ("GK-105", "1.5 KG", 8),
    ("GK-106", "1 KG", 8), ("GK-107", "1.5 KG", 8), ("GK-108", "1 KG", 8),
    ("GK-109", "2 KG", 8), ("GK-110", "1 KG", 8), ("GK-111", "1 KG", 8),
    ("GK-112", "3 KG", 8), ("GK-113", "3 KG", 8),
    # Page 9: GK-114 to GK-124 (GK-124 appears twice)
    ("GK-114", "1 KG", 9), ("GK-115", "1 KG", 9), ("GK-116", "1.5 KG", 9),
    ("GK-117", "1 KG", 9), ("GK-118", "1 KG", 9), ("GK-119", "2 KG", 9),
    ("GK-120", "3 KG", 9), ("GK-121", "3 KG", 9), ("GK-122", "3 KG", 9),
    ("GK-123", "3 KG", 9), ("GK-124", "3 KG", 9), ("GK-124", "5 KG", 9),
    # Page 10: GK-91 to GK-102
    ("GK-91", "1.5 KG", 10), ("GK-92", "2 KG", 10), ("GK-93", "2 KG", 10),
    ("GK-94", "1 KG", 10), ("GK-95", "2 KG", 10), ("GK-96", "1 KG", 10),
    ("GK-97", "2 KG", 10), ("GK-98", "1 KG", 10), ("GK-99", "1 KG", 10),
    ("GK-100", "1.5 KG", 10), ("GK-101", "1 KG", 10), ("GK-102", "1 KG", 10),
    # Page 11: GK-134 to GK-145
    ("GK-134", "1 KG", 11), ("GK-135", "1 KG", 11), ("GK-136", "1.5 KG", 11),
    ("GK-137", "1 KG", 11), ("GK-138", "1 KG", 11), ("GK-139", "1 KG", 11),
    ("GK-140", "1 KG", 11), ("GK-141", "1 KG", 11), ("GK-142", "1 KG", 11),
    ("GK-143", "1 KG", 11), ("GK-144", "2 KG", 11), ("GK-145", "2 KG", 11),
    # Page 12: GK-125 to GK-133
    ("GK-125", "5 KG", 12), ("GK-126", "5 KG", 12), ("GK-127", "5 KG", 12),
    ("GK-128", "5 KG", 12), ("GK-129", "5 KG", 12), ("GK-130", "5 KG", 12),
    ("GK-131", "5 KG", 12), ("GK-132", "5 KG", 12), ("GK-133", "5 KG", 12),
    # Page 13: GK-146 to GK-151
    ("GK-146", "2 KG", 13), ("GK-147", "2 KG", 13), ("GK-148", "2 KG", 13),
    ("GK-149", "2 KG", 13), ("GK-150", "2 KG", 13), ("GK-151", "2 KG", 13),
]


# ==============================================================================
# FUNCTION: import_catalogue
# WHAT: Imports the hardcoded scanned PDF entries (`CATALOGUE_ENTRIES`) into the database.
# WHY:  Useful for creating placeholder cake records safely WITHOUT guessing handwritten prices.
#       Every imported product starts inactive (`is_active=False`) and flagged for admin review.
# INPUTS:  `db` (Session): Active SQLAlchemy database session.
# OUTPUTS: (dict): Summary report (total scanned, created, skipped, duplicates flagged, missing codes).
# HOW:
#   1. Group tuples by cake code so duplicates (like GK-89, GK-124) are detected.
#   2. Skip any cake code that already exists in the database (idempotent!).
#   3. Create a Product row marked `needs_review=True` and add its weight variant(s) with `price=None`.
#   4. Commit everything once at the end and return the summary dictionary.
# ==============================================================================
def import_catalogue(db: Session) -> dict:
    """Idempotently import scanned catalogue entries, flagging duplicates and unverified prices."""
    # Counters used in the returned summary report.
    created_products = 0
    skipped_existing = 0
    duplicates_flagged: list[str] = []

    # Group all rows by cake code: e.g., {"GK-89": [("2 KG", 6), ("3 KG", 6)]}.
    seen_codes: dict[str, list[tuple[str, int]]] = {}
    for code, weight, page in CATALOGUE_ENTRIES:
        # `setdefault` creates an empty list the first time a code is seen, then appends to it.
        seen_codes.setdefault(code, []).append((weight, page))

    # Loop through each unique cake code and all its weight/page entries.
    for code, variants_info in seen_codes.items():
        # If the same code appeared more than once in the PDF, mark it as a duplicate.
        is_duplicate = len(variants_info) > 1
        if is_duplicate:
            duplicates_flagged.append(code)

        # Check if this cake code is already in the database so re-running never creates duplicates.
        existing = db.query(Product).filter(Product.product_code == code).first()
        if existing:
            skipped_existing += 1
            continue

        # Write a clear note telling the bakery admin what needs manual checking.
        notes = (
            f"Duplicate code in catalogue on page {variants_info[0][1]} with weights {[v[0] for v in variants_info]}. Manual review required."
            if is_duplicate
            else "Imported from scanned catalogue; name, category, image, and confirmed price require admin review."
        )
        # Create the Product row — kept inactive with no name/price until admin reviews it.
        product = Product(
            product_code=code,
            name=None,
            catalogue_page=variants_info[0][1],
            is_active=False,
            is_featured=False,
            needs_review=True,
            review_notes=notes,
        )
        db.add(product)
        # `flush()` sends the INSERT so `product.id` is assigned immediately without finishing the transaction.
        db.flush()

        # Create one ProductVariant row per weight listed for this code (price intentionally left blank).
        for weight, _page in variants_info:
            db.add(
                ProductVariant(
                    product_id=product.id,
                    weight=weight,
                    price=None,
                    is_available=True,
                    is_made_to_order=True,
                )
            )
        created_products += 1

    # Save all newly created products and variants in one database commit.
    db.commit()
    # Return a summary report showing what happened during the import.
    return {
        "total_entries_scanned": len(CATALOGUE_ENTRIES),
        "created_products": created_products,
        "skipped_existing": skipped_existing,
        "duplicates_flagged": duplicates_flagged,
        "missing_codes": ["GK-88"],
    }


# ==============================================================================
# FUNCTION: import_catalogue_from_json
# WHAT: Imports cakes from `BakeBridge_Cakes.json` into the DB using proportional pricing.
# WHY:  Unlike the raw PDF import, the JSON file has transcribed prices and minimum weights,
#       so BakeBridge can sell catalogue cakes directly on WhatsApp (scaling prices up to 5 KG).
# INPUTS:
#   - `db` (Session): Active SQLAlchemy database session.
#   - `json_path` (str | Path): File path to `BakeBridge_Cakes.json`.
#   - `activate_priced` (bool): If True (default), cakes with a valid price go live automatically.
# OUTPUTS: (dict): Import report (total rows, unique codes, created, updated, activated,
#                  missing price codes, duplicates deduped).
# HOW:
#   1. Read and parse the JSON file from disk.
#   2. Ensure a "Catalogue Cakes" category exists in the DB (create it if missing).
#   3. Deduplicate repeated cake codes by keeping the LOWEST minimum weight row
#      (and preferring a non-null price if weights tie).
#   4. For each cake code (sorted): create OR update its Product record and set pricing fields.
#   5. Create OR update 1 base ProductVariant representing its minimum weight.
#   6. Commit once and return a full summary dictionary.
# ==============================================================================
def import_catalogue_from_json(
    db: Session,
    json_path: str | Path,
    *,
    activate_priced: bool = True,
) -> dict:
    """Import BakeBridge_Cakes.json using Option A proportional pricing (1 base row per cake).

    Keeps only: cake_code, listed_weight_g (min_weight_g), listed_price_inr (base_price),
    price_status, and pdf_page. Discards derived/layout fields.
    Deduplicates repeated cake_code entries by keeping the lowest minimum weight row.
    """
    # Read the UTF-8 JSON file and convert it into Python dicts/lists.
    raw = json.loads(Path(json_path).read_text(encoding="utf-8"))
    # Support both {"cakes": [...]} format and a plain top-level JSON list [...].
    entries = raw.get("cakes", []) if isinstance(raw, dict) else raw

    # Ensure Catalogue Cakes category exists
    cat = db.query(Category).filter(Category.slug == "catalogue-cakes").first()
    if not cat:
        # First import: create the parent category so all catalogue cakes are grouped neatly.
        cat = Category(
            name="Catalogue Cakes",
            slug="catalogue-cakes",
            description="Design cakes from the BakeBridge PDF catalogue (code-based proportional pricing).",
            is_active=True,
        )
        db.add(cat)
        # Flush so `cat.id` is available right away for linking products.
        db.flush()

    # Deduplicate by cake_code keeping the lowest listed_weight_g
    deduped: dict[str, dict] = {}
    duplicates: list[str] = []
    for entry in entries:
        # Normalize code (trim spaces + uppercase) e.g. " gk-01 " -> "GK-01".
        code = str(entry["cake_code"]).strip().upper()
        # Convert listed weight to integer grams (e.g., 500, 1000, 1500).
        weight_g = int(entry["listed_weight_g"])
        # Price may be a number or None if unreadable in the scan.
        price = entry.get("listed_price_inr")
        # Status tag such as "transcribed" or "check".
        status = str(entry.get("price_status") or "check")
        # PDF page number where this cake appears.
        page = entry.get("pdf_page")

        # Keep only the 5 core fields we actually need (discard extra layout/derived fields).
        cleaned = {
            "cake_code": code,
            "min_weight_g": weight_g,
            # Store money as exact Decimal via string conversion to avoid floating-point glitches.
            "base_price": Decimal(str(price)) if price is not None else None,
            "price_status": status,
            "pdf_page": int(page) if page is not None else None,
        }
        # Check if we already saw this same cake code earlier in the JSON file.
        if code in deduped:
            duplicates.append(code)
            existing_entry = deduped[code]
            # Prefer lower min weight (with a non-null price if tie/missing)
            if cleaned["min_weight_g"] < existing_entry["min_weight_g"]:
                # New entry allows ordering a smaller cake — keep it instead.
                deduped[code] = cleaned
            elif (
                cleaned["min_weight_g"] == existing_entry["min_weight_g"]
                and existing_entry["base_price"] is None
                and cleaned["base_price"] is not None
            ):
                # Same minimum weight, but the new entry actually has a price — prefer the priced one.
                deduped[code] = cleaned
        else:
            # First time seeing this cake code — save it.
            deduped[code] = cleaned

    # Summary counters for the returned report.
    created = 0
    updated = 0
    activated = 0
    missing_price_codes: list[str] = []

    # Process cakes in sorted alphabetical order for clean, predictable DB inserts.
    for code in sorted(deduped.keys()):
        item = deduped[code]
        # Track whether this cake has a usable price.
        has_price = item["base_price"] is not None
        if not has_price:
            missing_price_codes.append(code)

        # Activate only if caller asked to activate priced items AND this cake actually has a price.
        is_active = bool(activate_priced and has_price)
        # Flag for admin review if price is missing OR wasn't cleanly transcribed.
        needs_review = (not has_price) or item["price_status"] != "transcribed"
        if is_active:
            activated += 1

        # Build helpful human-readable review notes explaining how this row was imported.
        notes_parts = [f"Imported from BakeBridge_Cakes.json (price_status={item['price_status']})."]
        if code in duplicates:
            notes_parts.append("Deduplicated using lowest listed minimum weight.")
        if not has_price:
            notes_parts.append("Missing price — kept inactive until price is confirmed.")

        # Check if this cake already exists in the `products` table (so updates are idempotent).
        product = db.query(Product).filter(Product.product_code == code).first()
        if not product:
            # Brand new cake: create a Product row with proportional-pricing columns filled in.
            product = Product(
                product_code=code,
                name=f"Catalogue Cake {code}",
                description=f"Custom design cake from page {item['pdf_page']} of the BakeBridge catalogue.",
                category_id=cat.id,
                catalogue_page=item["pdf_page"],
                min_weight_g=item["min_weight_g"],
                max_weight_g=DEFAULT_MAX_WEIGHT_G,
                weight_step_g=DEFAULT_WEIGHT_STEP_G,
                base_price=item["base_price"],
                is_catalogue_item=True,
                is_active=is_active,
                is_featured=False,
                needs_review=needs_review,
                review_notes=" ".join(notes_parts),
            )
            db.add(product)
            # Flush so `product.id` is available when adding the base variant below.
            db.flush()
            created += 1
        else:
            # Existing cake: preserve any custom admin-edited name/description/category if already set,
            # and refresh the catalogue pricing/status fields.
            product.name = product.name or f"Catalogue Cake {code}"
            product.description = product.description or f"Custom design cake from page {item['pdf_page']} of the BakeBridge catalogue."
            product.category_id = product.category_id or cat.id
            product.catalogue_page = item["pdf_page"]
            product.min_weight_g = item["min_weight_g"]
            product.max_weight_g = DEFAULT_MAX_WEIGHT_G
            product.weight_step_g = DEFAULT_WEIGHT_STEP_G
            product.base_price = item["base_price"]
            product.is_catalogue_item = True
            product.is_active = is_active
            product.needs_review = needs_review
            product.review_notes = " ".join(notes_parts)
            updated += 1

        # Maintain 1 base variant representing the minimum weight
        min_label = format_weight_label(item["min_weight_g"])
        # Look up whether that base weight variant already exists for this product.
        var = (
            db.query(ProductVariant)
            .filter(ProductVariant.product_id == product.id, ProductVariant.weight == min_label)
            .first()
        )
        if not var:
            # Create the base variant (available only if a price exists).
            db.add(
                ProductVariant(
                    product_id=product.id,
                    weight=min_label,
                    price=item["base_price"],
                    is_available=has_price,
                    is_made_to_order=True,
                )
            )
        else:
            # Update the existing base variant to stay in sync with the imported JSON.
            var.price = item["base_price"]
            var.is_available = has_price
            var.is_made_to_order = True

    # Commit all created/updated products and variants together as one atomic transaction.
    db.commit()
    # Return a detailed summary report for logging or API responses.
    return {
        "total_json_rows": len(entries),
        "unique_codes": len(deduped),
        "created": created,
        "updated": updated,
        "activated": activated,
        "missing_price_codes": missing_price_codes,
        "duplicates_deduped": sorted(set(duplicates)),
    }
