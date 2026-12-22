import re
from decimal import Decimal, ROUND_HALF_UP

DEFAULT_MAX_WEIGHT_G = 5000
DEFAULT_WEIGHT_STEP_G = 500

_CAKE_CODE_RE = re.compile(r"^GK[\s\-_]*0*(\d+)$", re.IGNORECASE)
_WEIGHT_RE = re.compile(r"^\s*(\d+(?:\.\d+)?)\s*(kg|kgs|g|gm|gms|gram|grams)?\s*$", re.IGNORECASE)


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
        return f"GK-{num:02d}" if num < 100 else f"GK-{num}"
    # Fallback for non-GK test codes (e.g., TST-01)
    if re.match(r"^[A-Z]{2,6}-\d{1,5}$", cleaned):
        return cleaned
    return None


def format_weight_label(weight_g: int) -> str:
    """Format grams cleanly: 500 -> '500 GM', 1000 -> '1 KG', 1500 -> '1.5 KG'."""
    if weight_g < 1000:
        return f"{weight_g} GM"
    if weight_g % 1000 == 0:
        return f"{weight_g // 1000} KG"
    kg_val = weight_g / 1000.0
    return f"{kg_val:g} KG"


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
    if weight_step_g <= 0 or (selected_weight_g - min_weight_g) % weight_step_g != 0:
        raise ValueError(
            f"Weight must be in increments of {format_weight_label(weight_step_g)} starting from {format_weight_label(min_weight_g)}."
        )

    base = Decimal(str(base_price))
    price = (base * Decimal(selected_weight_g)) / Decimal(min_weight_g)
    return price.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)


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
            "price": float(unit_price),
        })
    return options
