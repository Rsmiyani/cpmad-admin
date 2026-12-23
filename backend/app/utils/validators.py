# ==============================================================================
# FILE OVERVIEW: backend/app/utils/validators.py
# ==============================================================================
# Plain English: Safety-check helpers that validate untrusted customer inputs
# sent over WhatsApp:
#   1. validate_positive_quantity(): Checks cake quantity is a whole number 1..50.
#   2. validate_image_bytes(): Checks uploaded custom cake photos are REALLY valid
#      JPEG/PNG/WEBP images and <= 5 MB (not viruses or fake renamed .exe files!).
#
# How it fits into BakeBridge:
#   Never trust raw user input or file extensions alone! These guards catch bad
#   numbers and corrupted/oversized/disguised uploads before saving to DB or Storage.
#
# Viva Keywords Explained:
#   - try / except: Python's "safety net" — if risky code (like turning "abc" into
#     an int) crashes, `except` catches the error cleanly instead of crashing the server!
#   - BytesIO: Wraps raw image bytes in memory so Pillow can open them like a file
#     without having to save untrusted data onto the server's hard drive first.
#   - img.verify(): Pillow checks the actual internal image structure/headers
#     (not just the ".jpg" filename!).
# ==============================================================================

# BytesIO turns raw in-memory bytes into a "virtual file" object for Pillow to read.
from io import BytesIO
# Pillow (PIL): Python's standard image library; UnidentifiedImageError fires for non-images.
from PIL import Image, UnidentifiedImageError

# Allow-list mapping Pillow image format names -> safe MIME content types.
ALLOWED_IMAGE_FORMATS = {"JPEG": "image/jpeg", "PNG": "image/png", "WEBP": "image/webp"}
# Max allowed upload size: 5 * 1024 * 1024 bytes = 5 Megabytes (5 MB).
MAX_IMAGE_SIZE_BYTES = 5 * 1024 * 1024  # 5 MB


# ------------------------------------------------------------------------------
# FUNCTION: validate_positive_quantity
# WHAT: Converts user text into a safe integer quantity between 1 and max_qty (50).
# WHY:  Stops bad inputs like "two", "-3", "0", or "999999" from breaking orders.
# INPUTS:
#   - text (str): Raw text typed by customer (e.g., "2", " 5 ").
#   - max_qty (int): Maximum allowed cakes per line item (default 50).
# OUTPUTS:
#   - int | None: Valid quantity (1..50), or None if invalid.
# HOW:
#   1. Inside try/except, strip spaces and convert text to int().
#   2. Return qty only if 1 <= qty <= max_qty.
#   3. If conversion fails (ValueError like "abc", or AttributeError if text is None),
#      ignore silently (`pass`) and return None.
# ------------------------------------------------------------------------------
def validate_positive_quantity(text: str, max_qty: int = 50) -> int | None:
    """Parse and validate a positive integer quantity."""
    try:
        qty = int(text.strip())
        if 1 <= qty <= max_qty:
            return qty
    except (ValueError, AttributeError):
        pass
    return None


# ------------------------------------------------------------------------------
# FUNCTION: validate_image_bytes
# WHAT: Verifies that uploaded bytes are a real, uncorrupted JPEG/PNG/WEBP <= 5 MB.
# WHY:  Prevents hackers from uploading malware renamed to "cake.jpg", protects
#       storage quota from huge files, and avoids broken thumbnails in the dashboard.
# INPUTS:
#   - data (bytes): Raw binary contents of the downloaded WhatsApp image.
# OUTPUTS:
#   - tuple[bool, str, str]:
#       * On success: (True, mime_type, file_extension) e.g. (True, "image/jpeg", "jpg").
#       * On failure: (False, user_facing_error_message, "").
# HOW (step-by-step):
#   1. Reject empty bytes or files larger than 5 MB.
#   2. Open bytes in memory with Pillow (`with Image.open(BytesIO(data)) as img:`).
#      ("with" guarantees the virtual image file is closed cleanly afterward.)
#   3. Run img.verify() to confirm internal image headers are valid, then read img.format.
#   4. Catch corrupted/fake image errors cleanly and return (False, ..., "").
#   5. Reject unsupported formats (e.g., GIF, BMP, TIFF, SVG).
#   6. Normalize extension ("JPEG" -> "jpg", "PNG" -> "png", "WEBP" -> "webp") and return True.
# ------------------------------------------------------------------------------
def validate_image_bytes(data: bytes) -> tuple[bool, str, str]:
    """Verify actual image content with Pillow and enforce size/type limits."""
    # Check 1: File must not be empty.
    if not data:
        return False, "Empty image file.", ""
    # Check 2: File must not exceed 5 MB.
    if len(data) > MAX_IMAGE_SIZE_BYTES:
        return False, "Image exceeds maximum allowed size of 5 MB.", ""

    # Check 3: Inspect the actual binary image structure in memory using Pillow.
    try:
        with Image.open(BytesIO(data)) as img:
            img.verify()
            fmt = (img.format or "").upper()
    except (UnidentifiedImageError, Exception):
        return False, "Invalid or corrupted image file.", ""

    # Check 4: Allow only safe web image formats (JPEG, PNG, WEBP).
    if fmt not in ALLOWED_IMAGE_FORMATS:
        return False, "Unsupported image format. Please send a JPEG, PNG, or WEBP image.", ""

    # Standardize extension name ("JPEG" becomes "jpg").
    ext = "jpg" if fmt == "JPEG" else fmt.lower()
    return True, ALLOWED_IMAGE_FORMATS[fmt], ext
