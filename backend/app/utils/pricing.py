# ==============================================================================
# FILE OVERVIEW: backend/app/utils/pricing.py
# ==============================================================================
# Plain English: Handles ALL cake code cleanup, weight formatting/parsing, and
# trusted server-side price calculations.
#
# How it fits into BakeBridge:
#   Customers on WhatsApp type messy things like "gk 1" or "1.5 kg".
#   This file turns them into standard values ("GK-01", 1500 grams) and computes
#   the exact rupee price on the SERVER (so nobody can cheat or tamper with prices
#   from the browser or phone!).
#
# Viva Keyword Explained:
#   - Decimal (vs float): Regular Python floats have tiny binary rounding bugs
#     (e.g., 0.1 + 0.2 = 0.30000000000000004). Decimal does exact base-10 math
#     like a calculator, and ROUND_HALF_UP rounds ₹12.345 -> ₹12.35 cleanly!
#   - Keyword-only args (`*,`): Forces callers to pass names explicitly
#     (e.g., min_weight_g=500, base_price=400) so two numbers can't be swapped by mistake!
# ==============================================================================

# re = Regular Expressions for matching messy cake codes & weight labels.
import re
# Decimal = exact money math; ROUND_HALF_UP = standard school rounding (0.5 rounds UP).
from decimal import Decimal, ROUND_HALF_UP

# Default maximum cake weight allowed (5000 grams = 5 KG).
DEFAULT_MAX_WEIGHT_G = 5000
# Default step increment between allowed weights (500 grams = 0.5 KG).
DEFAULT_WEIGHT_STEP_G = 500

# Matches cake codes like "GK01", "gk 1", "GK-001", "gk_12".
# Captures the digits inside (\d+) so we can rebuild them cleanly as "GK-01".
_CAKE_CODE_RE = re.compile(r"^GK[\s\-_]*0*(\d+)$", re.IGNORECASE)
# Matches weights like "500 GM", "1.5 kg", "2000", "2 KGS".
# group(1) = number (integer or decimal), group(2) = optional unit (defaults to grams).
_WEIGHT_RE = re.compile(r"^\s*(\d+(?:\.\d+)?)\s*(kg|kgs|g|gm|gms|gram|grams)?\s*$", re.IGNORECASE)


# ------------------------------------------------------------------------------
# FUNCTION: normalize_cake_code
# WHAT: Cleans messy user-typed cake codes into standard format (e.g., "gk 1" -> "GK-01").
# WHY:  Database lookups require exact strings ("GK-01"). Normalizing lets customers
#       type naturally without getting "cake not found" errors!
# INPUTS:
#   - raw (str | None): Raw cake code typed by customer or admin.
# OUTPUTS:
#   - str | None: Standardized code like "GK-01" (or "GK-105"), or None if invalid.
# HOW:
#   1. If empty, return None. Trim spaces and convert to UPPERCASE.
#   2. Match against _CAKE_CODE_RE. If matched, turn digits into int (reject <= 0).
#   3. Zero-pad numbers under 100 to 2 digits (f"{num:02d}" -> "01", "09", "42").
#   4. Fallback: also allow non-GK test codes like "TST-01".
#   5. Otherwise return None.
# ------------------------------------------------------------------------------
def normalize_cake_code(raw: str | None) -> str | None:
    """Normalize inputs like 'gk01', 'GK 1', 'gk-01', 'GK-001' -> 'GK-01'."""
    if not raw:
        return None
    cleaned = raw.strip().upper()
    match = _CAKE_CODE_RE.match(cleaned)
    if match:
        num = int(match.group(1))
        if num <= 0:
            return None
        # :02d pads single digits with a leading zero (e.g., 1 -> "01", 12 -> "12").
        return f"GK-{num:02d}" if num < 100 else f"GK-{num}"
    # Fallback for non-GK test codes (e.g., TST-01)
    if re.match(r"^[A-Z]{2,6}-\d{1,5}$", cleaned):
        return cleaned
    return None


# ------------------------------------------------------------------------------
# FUNCTION: format_weight_label
# WHAT: Turns an integer weight in grams into a friendly display label.
# WHY:  Humans prefer reading "1 KG" or "1.5 KG" instead of "1000 g" or "1500 g".
# INPUTS:
#   - weight_g (int): Weight in grams (e.g., 500, 1000, 1500).
# OUTPUTS:
#   - str: Clean label ("500 GM", "1 KG", "1.5 KG").
# HOW:
#   1. Under 1000g -> show in GM.
#   2. Exact multiple of 1000g (`% 1000 == 0`) -> use integer division `//` + " KG".
#   3. Otherwise divide by 1000.0 and format with `:g` (drops extra trailing zeros).
# ------------------------------------------------------------------------------
def format_weight_label(weight_g: int) -> str:
    """Format grams cleanly: 500 -> '500 GM', 1000 -> '1 KG', 1500 -> '1.5 KG'."""
    if weight_g < 1000:
        return f"{weight_g} GM"
    if weight_g % 1000 == 0:
        return f"{weight_g // 1000} KG"
    kg_val = weight_g / 1000.0
    return f"{kg_val:g} KG"


# ------------------------------------------------------------------------------
# FUNCTION: parse_weight_to_grams
# WHAT: Converts a text/int weight label ("1.5 KG", "500 GM", "2000") into integer grams.
# WHY:  Doing all validation and price math in one common unit (grams) avoids
#       KG-vs-gram mix-up bugs!
# INPUTS:
#   - label (str | int | None): User or DB weight value.
# OUTPUTS:
#   - int | None: Positive integer weight in grams, or None if invalid.
# HOW:
#   1. If None -> return None. If already an int -> return it only if > 0.
#   2. Trim and match against _WEIGHT_RE.
#   3. Read numeric value and unit (default "g" if no unit written).
#   4. If unit starts with "k" (kg/kgs), multiply by 1000; round to whole integer gram.
#   5. Return grams if > 0, else None.
# ------------------------------------------------------------------------------
def parse_weight_to_grams(label: str | int | None) -> int | None:
    """Parse '500 GM', '1.5 KG', '2000', etc. into integer grams."""
    if label is None:
        return None
    if isinstance(label, int):
        return label if label > 0 else None
    text = str(label).strip()
    match = _WEIGHT_RE.match(text)
    if not match:
        return None
    value = float(match.group(1))
    unit = (match.group(2) or "g").lower()
    if unit.startswith("k"):
        grams = round(value * 1000)
    else:
        grams = round(value)
    return grams if grams > 0 else None


# ------------------------------------------------------------------------------
# FUNCTION: calculate_proportional_price
# WHAT: Validates chosen cake weight and computes the exact price proportionally
#       from the product's minimum weight and base price.
# WHY:  Enforces business rules (min/max weight, 500g steps) and keeps pricing
#       100% accurate and tamper-proof on the server using Decimal math.
#       Example: If 500g costs ₹400, then 1500g = (400 * 1500) / 500 = ₹1200.00.
# INPUTS (keyword-only because of `*`):
#   - min_weight_g (int): Minimum allowed cake weight (e.g., 500).
#   - base_price (Decimal | float | int): Price for min_weight_g.
#   - selected_weight_g (int): Weight the customer wants.
#   - max_weight_g (int): Maximum allowed weight (default 5000g = 5 KG).
#   - weight_step_g (int): Valid step size (default 500g).
# OUTPUTS:
#   - Decimal: Final price rounded to exactly 2 decimal places (e.g., Decimal("1200.00")).
#   - Raises ValueError with a friendly message if weight breaks any rule.
# HOW (step-by-step):
#   1. Validate min_weight_g > 0.
#   2. Reject if selected weight < min or > max.
#   3. Reject if (selected - min) is not evenly divisible by weight_step_g.
#   4. Convert base_price via Decimal(str(...)) to avoid float artifacts!
#   5. Compute (base * selected) / min and quantize to 2 decimals with ROUND_HALF_UP.
# ------------------------------------------------------------------------------
def calculate_proportional_price(
    *,
    min_weight_g: int,
    base_price: Decimal | float | int,
    selected_weight_g: int,
    max_weight_g: int = DEFAULT_MAX_WEIGHT_G,
    weight_step_g: int = DEFAULT_WEIGHT_STEP_G,
) -> Decimal:
    """Strictly validate weight bounds/step and compute proportional server-side price."""
    if min_weight_g <= 0:
        raise ValueError("Product minimum weight is not configured properly.")
    if selected_weight_g < min_weight_g:
        raise ValueError(
            f"Minimum weight for this cake is {format_weight_label(min_weight_g)}."
        )
    if selected_weight_g > max_weight_g:
        raise ValueError(
            f"Maximum weight for this cake is {format_weight_label(max_weight_g)}."
        )
    # Modulo (%) checks the remainder: e.g., (750 - 500) % 500 = 250 != 0 -> REJECT!
    if weight_step_g <= 0 or (selected_weight_g - min_weight_g) % weight_step_g != 0:
        raise ValueError(
            f"Weight must be in increments of {format_weight_label(weight_step_g)} starting from {format_weight_label(min_weight_g)}."
        )

    # Convert via str() first so Decimal(str(0.1)) is exact Decimal('0.1'), not float garbage!
    base = Decimal(str(base_price))
    price = (base * Decimal(selected_weight_g)) / Decimal(min_weight_g)
    # quantize(Decimal("0.01")) formats/rounds strictly to 2 decimal places (rupees.paise).
    return price.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)


# ------------------------------------------------------------------------------
# FUNCTION: generate_allowed_weights
# WHAT: Builds the ordered list of valid weight buttons/options + prices for a cake.
# WHY:  Used to populate WhatsApp weight menus and Admin Dashboard variant previews
#       automatically (e.g., 500 GM, 1 KG, 1.5 KG, ... up to 5 KG).
# INPUTS (keyword-only):
#   - min_weight_g, base_price (optional), max_weight_g (default 5000), weight_step_g (default 500).
# OUTPUTS:
#   - list[dict]: Each dict has {"weight_g": 500, "weight": "500 GM", "price": 400.0}.
#                 Returns [] if product pricing isn't configured yet.
# HOW:
#   1. Guard against missing/invalid config (return empty list []).
#   2. Loop using range(min, max + 1, step) — "+ 1" includes max_weight_g itself!
#   3. Compute each option's price using calculate_proportional_price() and append.
# ------------------------------------------------------------------------------
def generate_allowed_weights(
    *,
    min_weight_g: int,
    base_price: Decimal | float | int | None,
    max_weight_g: int = DEFAULT_MAX_WEIGHT_G,
    weight_step_g: int = DEFAULT_WEIGHT_STEP_G,
) -> list[dict]:
    """Generate ordered weight options from min_weight_g up to max_weight_g (default 5 KG)."""
    if min_weight_g <= 0 or base_price is None or weight_step_g <= 0:
        return []
    options: list[dict] = []
    # range(start, stop, step) stops BEFORE stop, so max_weight_g + 1 includes 5000g.
    for w_g in range(min_weight_g, max_weight_g + 1, weight_step_g):
        unit_price = calculate_proportional_price(
            min_weight_g=min_weight_g,
            base_price=base_price,
            selected_weight_g=w_g,
            max_weight_g=max_weight_g,
            weight_step_g=weight_step_g,
        )
        options.append({
            "weight_g": w_g,
            "weight": format_weight_label(w_g),
            "price": float(unit_price),  # Converted to float for JSON serialization.
        })
    return options
