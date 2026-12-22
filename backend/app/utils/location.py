import re

MAPS_URL_RE = re.compile(
    r"https?://(?:www\.|maps\.)?(?:google\.[a-z.]+/maps|goo\.gl/maps|maps\.app\.goo\.gl)\S*",
    re.IGNORECASE,
)
_DELIVERY_LINE_RE = re.compile(r"^\s*Delivery Location:\s*(.+?)\s*$", re.IGNORECASE | re.MULTILINE)
_TRAILING_URL_PUNCT = ".,;)>]"
_TRAILING_LABEL_SEPS = " \t—–-:,|"


def extract_maps_url(text: str | None) -> str | None:
    """Extract the first Google Maps URL from free-form text."""
    if not text:
        return None
    match = MAPS_URL_RE.search(text)
    if not match:
        return None
    return match.group(0).rstrip(_TRAILING_URL_PUNCT)


def extract_delivery_label(text: str | None) -> str | None:
    """Extract the human-readable place label accompanying a Maps URL, if present."""
    if not text:
        return None
    match = MAPS_URL_RE.search(text)
    if not match:
        cleaned = text.strip()
        return cleaned or None
    before = text[: match.start()].rstrip(_TRAILING_LABEL_SEPS)
    if before:
        return before.strip()
    after = text[match.end() :].lstrip(_TRAILING_LABEL_SEPS).strip()
    return after or None


def extract_delivery_line(notes: str | None) -> str | None:
    """Extract a 'Delivery Location: ...' line from custom cake special_instructions."""
    if not notes:
        return None
    match = _DELIVERY_LINE_RE.search(notes)
    return match.group(1).strip() if match else None
