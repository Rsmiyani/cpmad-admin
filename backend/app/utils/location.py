# ==============================================================================
# FILE OVERVIEW: backend/app/utils/location.py
# ==============================================================================
# Plain English: Small text-parsing helpers that pull Google Maps links and
# human-readable place names out of free-form WhatsApp delivery messages and
# custom cake notes.
#
# How it fits into BakeBridge:
#   When a customer shares their delivery address on WhatsApp, they often send
#   something like: "Home — https://maps.app.goo.gl/xyz123, near City Mall".
#   These helpers cleanly split the clickable map link from the label text so
#   the Admin Dashboard can show a clean address AND a clickable "Open Map" button!
#
# Viva Keyword Explained:
#   - Regex (Regular Expression, Python's `re` module): A smart search pattern
#     that finds text matching a shape (like "starts with https:// and contains
#     google/maps or maps.app.goo.gl"). Analogy: Like Ctrl+F on steroids!
# ==============================================================================

# Python's built-in regular expression module for pattern matching in text.
import re

# Compiled regex pattern matching Google Maps URLs such as:
#   https://maps.google.com/...   https://www.google.co.in/maps/...
#   https://goo.gl/maps/...       https://maps.app.goo.gl/...
# re.compile() pre-builds the pattern once for speed; re.IGNORECASE matches upper/lower case.
# Breakdown:
#   https?://          -> "http://" or "https://" ("?" means optional 's')
#   (?:www\.|maps\.)?  -> optional "www." or "maps."
#   (?:...)            -> google.<domain>/maps OR goo.gl/maps OR maps.app.goo.gl
#   \S*                -> zero or more non-space characters (the rest of the URL)
MAPS_URL_RE = re.compile(
    r"https?://(?:www\.|maps\.)?(?:google\.[a-z.]+/maps|goo\.gl/maps|maps\.app\.goo\.gl)\S*",
    re.IGNORECASE,
)
# Matches a line starting with "Delivery Location:" (ignoring extra spaces & case)
# and captures whatever comes after the colon in group(1).
# re.MULTILINE makes "^" and "$" match the start/end of EACH line, not just the whole text.
_DELIVERY_LINE_RE = re.compile(r"^\s*Delivery Location:\s*(.+?)\s*$", re.IGNORECASE | re.MULTILINE)
# Punctuation characters accidentally stuck onto the end of a URL in sentences (e.g., "(https://...).").
_TRAILING_URL_PUNCT = ".,;)>]"
# Separator characters sitting between a place name and its URL (e.g., "Home - https://...").
_TRAILING_LABEL_SEPS = " \t—–-:,|"


# ------------------------------------------------------------------------------
# FUNCTION: extract_maps_url
# WHAT: Finds and returns the first Google Maps link inside any text string.
# WHY:  So the Admin Dashboard can render a clickable map link for delivery riders.
# INPUTS:
#   - text (str | None): Raw delivery address or message text.
# OUTPUTS:
#   - str | None: Clean Maps URL without trailing punctuation, or None if not found.
# HOW:
#   1. If text is empty/None, return None.
#   2. Search with MAPS_URL_RE.search(text).
#   3. If found, take match.group(0) (whole matched URL) and trim trailing ".,;)>]".
# ------------------------------------------------------------------------------
def extract_maps_url(text: str | None) -> str | None:
    """Extract the first Google Maps URL from free-form text."""
    if not text:
        return None
    match = MAPS_URL_RE.search(text)
    if not match:
        return None
    # rstrip() removes any trailing characters listed in _TRAILING_URL_PUNCT.
    return match.group(0).rstrip(_TRAILING_URL_PUNCT)


# ------------------------------------------------------------------------------
# FUNCTION: extract_delivery_label
# WHAT: Extracts the readable place name/address next to a Google Maps URL.
# WHY:  Showing "Home, MG Road" looks much friendlier than showing a raw long URL.
# INPUTS:
#   - text (str | None): Raw text containing an address and/or a Maps URL.
# OUTPUTS:
#   - str | None: Place label text, or None if nothing readable remains.
# HOW (step-by-step):
#   1. If text is empty, return None.
#   2. If no Maps URL exists, return the trimmed text itself (or None if blank).
#   3. Otherwise slice the text BEFORE the URL (e.g., "Home — <url>" -> "Home").
#   4. If nothing was before the URL, slice the text AFTER the URL instead.
#   5. Strip leftover separator symbols like "-", ":", ",", "|", spaces.
# ------------------------------------------------------------------------------
def extract_delivery_label(text: str | None) -> str | None:
    """Extract the human-readable place label accompanying a Maps URL, if present."""
    if not text:
        return None
    match = MAPS_URL_RE.search(text)
    if not match:
        cleaned = text.strip()
        return cleaned or None
    # Text before the start index of the URL match.
    before = text[: match.start()].rstrip(_TRAILING_LABEL_SEPS)
    if before:
        return before.strip()
    # Fallback: text after the end index of the URL match.
    after = text[match.end() :].lstrip(_TRAILING_LABEL_SEPS).strip()
    return after or None


# ------------------------------------------------------------------------------
# FUNCTION: extract_delivery_line
# WHAT: Pulls the value from a "Delivery Location: ..." line in multi-line notes.
# WHY:  Custom cake requests save delivery details inside `special_instructions`
#       text; this helper extracts just that line cleanly.
# INPUTS:
#   - notes (str | None): Multi-line special_instructions text.
# OUTPUTS:
#   - str | None: The text after "Delivery Location:", or None if absent.
# HOW:
#   1. If notes is empty, return None.
#   2. Search line-by-line using _DELIVERY_LINE_RE.
#   3. Return match.group(1) (the captured part inside parentheses) trimmed.
# ------------------------------------------------------------------------------
def extract_delivery_line(notes: str | None) -> str | None:
    """Extract a 'Delivery Location: ...' line from custom cake special_instructions."""
    if not notes:
        return None
    match = _DELIVERY_LINE_RE.search(notes)
    return match.group(1).strip() if match else None
