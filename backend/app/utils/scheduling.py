# ==============================================================================
# FILE OVERVIEW: backend/app/utils/scheduling.py
# ==============================================================================
# Plain English: Handles ALL bakery timing, pickup/delivery slot generation, and
# natural-language date/time checking in Indian Standard Time (IST).
#
# How it fits into BakeBridge:
#   BakeBridge is an Indian bakery operating 9:00 AM to 10:00 PM IST and needs
#   at least 2 HOURS of preparation time for every order.
#   - Free-text mode: Understands customer WhatsApp replies like "Tomorrow 5 PM",
#     "in 3 hours", "25 Dec 6:30 pm", "ASAP" (rejected!).
#   - Menu/button mode: Generates up to 7 upcoming date options and 2-hour time
#     slots (automatically hiding past slots or slots under 2 hours away).
#
# Viva Keyword Explained:
#   - IST (Indian Standard Time): UTC + 5 hours 30 minutes. Cloud servers run
#     in UTC (London time), so without `IST`, "5 PM" checks would be off by
#     5.5 hours!
#   - Regex (`re.compile`): Pre-built search patterns that recognize dates/times
#     written in many human styles ("12/01", "2026-01-12", "5 Jan", "5:30 PM").
# ==============================================================================

# date = calendar date only; datetime = date + time; timedelta = duration; timezone = offset.
from datetime import date, datetime, timedelta, timezone
# Regular expressions for parsing human-typed dates and times.
import re

# IST = Indian Standard Time = UTC + 5 hours 30 minutes.
IST = timezone(timedelta(hours=5, minutes=30))
# Minimum preparation time required before ANY pickup or delivery order (2 hours).
MIN_PREP_LEAD_TIME = timedelta(hours=2)
OPEN_HOUR = 9    # 9:00 AM IST inclusive
CLOSE_HOUR = 22  # Before 10:00 PM IST (22:00 exclusive)

# Dictionary mapping short/full month names (lowercase) to month numbers (1-12).
_MONTHS = {
    "jan": 1, "january": 1,
    "feb": 2, "february": 2,
    "mar": 3, "march": 3,
    "apr": 4, "april": 4,
    "may": 5,
    "jun": 6, "june": 6,
    "jul": 7, "july": 7,
    "aug": 8, "august": 8,
    "sep": 9, "sept": 9, "september": 9,
    "oct": 10, "october": 10,
    "nov": 11, "november": 11,
    "dec": 12, "december": 12,
}

# --- Compiled Regex Patterns for Natural Language Date/Time Parsing ---
# Words asking for immediate delivery (always rejected due to 2-hour prep rule).
# "\b" = word boundary so "now" doesn't falsely match inside "tomorrow" or "know"!
_IMMEDIATE_RE = re.compile(
    r"\b(now|asap|immediately|immediate|right\s+now|urgent|instant|earliest)\b",
    re.IGNORECASE,
)
# Relative durations like "in 3 hours", "after 45 mins", "in 2.5 hrs".
_RELATIVE_RE = re.compile(
    r"\b(?:in|after)\s+(\d+(?:\.\d+)?)\s*(min|mins|minute|minutes|m|hr|hrs|hour|hours|h)\b",
    re.IGNORECASE,
)
# 12-hour clock times like "5 PM", "5:30 pm", "9:00 a.m.".
_TIME_12H_RE = re.compile(
    r"\b(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)\b",
    re.IGNORECASE,
)
# 24-hour clock times like "17:30", "09:00", "21:15" (hours 00-23, mins 00-59).
_TIME_24H_RE = re.compile(r"\b([01]?\d|2[0-3]):([0-5]\d)\b")
# ISO dates like "2026-12-25".
_ISO_DATE_RE = re.compile(r"\b(\d{4})-(\d{1,2})-(\d{1,2})\b")
# Day/Month(/Year) dates like "25/12", "25-12-2026", "5/1/26".
_DMY_DATE_RE = re.compile(r"\b(\d{1,2})[/-](\d{1,2})(?:[/-](\d{2,4}))?\b")
# Day-before-Month dates like "25 Dec", "5th January".
# "|".join(_MONTHS.keys()) dynamically builds "jan|january|feb|february|...".
_DAY_MONTH_RE = re.compile(
    r"\b(\d{1,2})(?:st|nd|rd|th)?\s+(" + "|".join(_MONTHS.keys()) + r")\b",
    re.IGNORECASE,
)
# Month-before-Day dates like "Dec 25", "January 5th".
_MONTH_DAY_RE = re.compile(
    r"\b(" + "|".join(_MONTHS.keys()) + r")\s+(\d{1,2})(?:st|nd|rd|th)?\b",
    re.IGNORECASE,
)


# ------------------------------------------------------------------------------
# FUNCTION: now_ist
# WHAT: Returns the current date and time in Indian Standard Time (IST).
# WHY:  Cloud servers default to UTC; calling now_ist() keeps bakery timing accurate.
# INPUTS:  None.
# OUTPUTS: timezone-aware datetime in IST.
# HOW:     Calls datetime.now(IST).
# ------------------------------------------------------------------------------
def now_ist() -> datetime:
    return datetime.now(IST)


# ------------------------------------------------------------------------------
# HELPER FUNCTION: _round_up_15
# WHAT: Rounds a datetime UP to the next clean 15-minute mark (e.g., 4:07 -> 4:15).
# WHY:  Suggested pickup times like "Today, 4:15 PM" look much cleaner than "4:07:23 PM".
# INPUTS:  dt (datetime).
# OUTPUTS: datetime with seconds/microseconds zeroed and minute a multiple of 15.
# HOW:     Uses modulo (`dt.minute % 15`) to find how many minutes past the quarter-hour
#          we are, and adds `(15 - remainder)` minutes if non-zero.
# ------------------------------------------------------------------------------
def _round_up_15(dt: datetime) -> datetime:
    dt = dt.replace(second=0, microsecond=0)
    remainder = dt.minute % 15
    if remainder:
        dt = dt + timedelta(minutes=(15 - remainder))
    return dt


# ------------------------------------------------------------------------------
# HELPER FUNCTION: _is_within_service_hours
# WHAT: Checks if a timestamp falls inside bakery hours (9:00 AM <= time < 10:00 PM IST).
# WHY:  Prevents customers from scheduling pickups at 3:00 AM or 11:00 PM!
# INPUTS:  dt (datetime).
# OUTPUTS: bool (True if open, False if closed).
# HOW:     Converts dt to IST and checks `9 <= hour < 22`.
# ------------------------------------------------------------------------------
def _is_within_service_hours(dt: datetime) -> bool:
    local_dt = dt.astimezone(IST)
    return OPEN_HOUR <= local_dt.hour < CLOSE_HOUR


# ------------------------------------------------------------------------------
# FUNCTION: get_earliest_order_time
# WHAT: Computes the earliest valid pickup/delivery time starting from `now`.
# WHY:  Used in helpful error messages like "Earliest available slot: Tomorrow, 9 AM".
# INPUTS:
#   - now (datetime | None): Optional reference time (useful for testing).
#   - min_lead (timedelta): Minimum prep time (default 2 hours).
# OUTPUTS:
#   - datetime (IST): Earliest rounded time that respects both lead time and open hours.
# HOW:
#   1. Add 2 hours to current time and round UP to nearest 15 minutes.
#   2. If before 9:00 AM -> bump to 9:00 AM today.
#   3. If 10:00 PM or later -> bump to 9:00 AM tomorrow.
# ------------------------------------------------------------------------------
def get_earliest_order_time(
    now: datetime | None = None,
    *,
    min_lead: timedelta = MIN_PREP_LEAD_TIME,
) -> datetime:
    base = (now.astimezone(IST) if now else now_ist())
    candidate = _round_up_15(base + min_lead)
    if candidate.hour < OPEN_HOUR:
        candidate = candidate.replace(hour=OPEN_HOUR, minute=0, second=0, microsecond=0)
    elif candidate.hour >= CLOSE_HOUR:
        next_day = candidate + timedelta(days=1)
        candidate = next_day.replace(hour=OPEN_HOUR, minute=0, second=0, microsecond=0)
    return candidate


# ------------------------------------------------------------------------------
# FUNCTION: format_slot_label
# WHAT: Formats a datetime nicely for WhatsApp/Admin (e.g., "Today, 5 PM", "Tomorrow, 3:30 PM").
# WHY:  Friendly labels are easier for both customers and bakery staff to scan quickly.
# INPUTS:
#   - dt (datetime): Target time to format.
#   - now (datetime | None): Reference "today" date (optional).
# OUTPUTS:
#   - str: Human-readable string like "Today, 5 PM" or "25 Dec, 6:30 PM".
# HOW:
#   1. Convert 24-hour clock to 12-hour clock (`hour % 12 or 12` turns 0->12, 13->1).
#   2. Hide ":00" when minute is zero ("5 PM" instead of "5:00 PM").
#   3. Prefix with "Today", "Tomorrow", or "<day> <Mon>".
# ------------------------------------------------------------------------------
def format_slot_label(dt: datetime, *, now: datetime | None = None) -> str:
    base = now.astimezone(IST) if now else now_ist()
    local_dt = dt.astimezone(IST)
    # 0 % 12 is 0 -> "or 12" turns midnight/noon into 12!
    hour12 = local_dt.hour % 12 or 12
    minute_part = f":{local_dt.minute:02d}" if local_dt.minute else ""
    ampm = "AM" if local_dt.hour < 12 else "PM"
    time_str = f"{hour12}{minute_part} {ampm}"

    if local_dt.date() == base.date():
        return f"Today, {time_str}"
    if local_dt.date() == (base + timedelta(days=1)).date():
        return f"Tomorrow, {time_str}"
    return f"{local_dt.day} {local_dt.strftime('%b')}, {time_str}"


# ------------------------------------------------------------------------------
# HELPER FUNCTION: _extract_time
# WHAT: Finds a clock time inside free-form text and returns (hour_24, minute).
# WHY:  Handles "midnight", "noon", 12-hour ("5:30 PM"), and 24-hour ("17:30") text.
# INPUTS:  text (str).
# OUTPUTS: tuple[int, int] (24-hour hour, minute) or None if no time found.
# HOW:
#   1. Check keywords "midnight" -> (0, 0) and "noon" -> (12, 0).
#   2. Try 12-hour regex; convert PM (except 12 PM) by +12, 12 AM -> 0.
#   3. Try 24-hour regex if 12-hour didn't match.
#   4. Return None if nothing matched.
# ------------------------------------------------------------------------------
def _extract_time(text: str) -> tuple[int, int] | None:
    lower = text.lower()
    if "midnight" in lower:
        return 0, 0
    if "noon" in lower:
        return 12, 0

    m12 = _TIME_12H_RE.search(text)
    if m12:
        hour = int(m12.group(1))
        minute = int(m12.group(2) or 0)
        ampm = m12.group(3).lower().replace(".", "")
        if not (1 <= hour <= 12 and 0 <= minute <= 59):
            return None
        # Convert 12-hour format to 24-hour format (e.g., 5 PM -> 17, 12 AM -> 0).
        if ampm == "pm" and hour != 12:
            hour += 12
        elif ampm == "am" and hour == 12:
            hour = 0
        return hour, minute

    m24 = _TIME_24H_RE.search(text)
    if m24:
        return int(m24.group(1)), int(m24.group(2))

    return None


# ------------------------------------------------------------------------------
# HELPER FUNCTION: _extract_date
# WHAT: Extracts a calendar date from free-form text (keywords or numeric/word dates).
# WHY:  Also returns a second flag telling the caller whether the user explicitly
#       typed a date (so invalid dates like "31 Feb" get rejected clearly!).
# INPUTS:  text (str), base (datetime representing current time in IST).
# OUTPUTS: tuple[date | None, bool] -> (parsed_date, has_explicit_date).
# HOW:
#   1. Check words: "day after tomorrow", "tomorrow" (incl. typos "tmrw"/"tommorow"), "today".
#   2. Check ISO format (YYYY-MM-DD) inside try/except ValueError (catches fake dates like Feb 30).
#   3. Check "25 Dec" and "Dec 25" using _resolve_month_day().
#   4. Check "25/12" or "25-12-2026" (2-digit year like 26 becomes 2026).
#   5. Return (None, False) if no date was mentioned at all.
# ------------------------------------------------------------------------------
def _extract_date(text: str, base: datetime) -> tuple[date | None, bool]:
    """Return (date, is_explicit_date_keyword_or_value)."""
    lower = text.lower()
    if "day after tomorrow" in lower:
        return (base + timedelta(days=2)).date(), True
    if "tomorrow" in lower or "tmrw" in lower or "tommorow" in lower:
        return (base + timedelta(days=1)).date(), True
    if "today" in lower:
        return base.date(), True

    m_iso = _ISO_DATE_RE.search(text)
    if m_iso:
        try:
            d = datetime(int(m_iso.group(1)), int(m_iso.group(2)), int(m_iso.group(3))).date()
            return d, True
        except ValueError:
            # Invalid calendar date (e.g., 2026-02-31), but user DID try to write a date.
            return None, True

    m_dm = _DAY_MONTH_RE.search(text)
    if m_dm:
        day = int(m_dm.group(1))
        month = _MONTHS[m_dm.group(2).lower()]
        return _resolve_month_day(base, month, day), True

    m_md = _MONTH_DAY_RE.search(text)
    if m_md:
        month = _MONTHS[m_md.group(1).lower()]
        day = int(m_md.group(2))
        return _resolve_month_day(base, month, day), True

    m_dmy = _DMY_DATE_RE.search(text)
    if m_dmy:
        day = int(m_dmy.group(1))
        month = int(m_dmy.group(2))
        raw_year = m_dmy.group(3)
        if raw_year:
            year = int(raw_year)
            if year < 100:
                year += 2000  # Turn "26" into "2026".
            try:
                return datetime(year, month, day).date(), True
            except ValueError:
                return None, True
        return _resolve_month_day(base, month, day), True

    return None, False


# ------------------------------------------------------------------------------
# HELPER FUNCTION: _resolve_month_day
# WHAT: Picks the right year for a date typed without a year (like "5 Jan").
# WHY:  If today is 28 Dec 2026 and a customer types "5 Jan", they obviously mean
#       5 Jan 2027 (next year), NOT 5 Jan 2026 (nearly a year ago)!
# INPUTS:  base (current IST datetime), month (1-12), day (1-31).
# OUTPUTS: date | None (None if date is impossible, e.g., 31 Feb).
# HOW:
#   1. Try building the date in the current year.
#   2. If that date is more than 180 days in the past, roll forward to `year + 1`.
# ------------------------------------------------------------------------------
def _resolve_month_day(base: datetime, month: int, day: int) -> date | None:
    try:
        candidate = datetime(base.year, month, day).date()
    except ValueError:
        return None
    if candidate < base.date() and (base.date() - candidate).days > 180:
        try:
            return datetime(base.year + 1, month, day).date()
        except ValueError:
            return None
    return candidate


# ------------------------------------------------------------------------------
# FUNCTION: validate_order_datetime
# WHAT: Validates a customer's free-text pickup/delivery time against our two core
#       business rules: (1) >= 2 hours from now (IST), (2) 9 AM – 10 PM IST.
# WHY:  Stops impossible orders ("ASAP", "10 mins", "3 AM") before checkout!
# INPUTS:
#   - raw_text (str): What the customer typed (e.g., "Tomorrow 5 PM", "in 3 hours").
#   - now (datetime | None): Optional reference time for tests.
#   - min_lead (timedelta): Minimum prep time (default 2 hours).
# OUTPUTS:
#   - tuple[bool, str]: (True, "Tomorrow, 5 PM") OR (False, "friendly error msg").
# HOW (step-by-step):
#   1. Reject blank input or immediate words ("now", "ASAP", "urgent").
#   2. Handle relative inputs ("in 3 hours", "after 90 mins") and check lead + hours.
#   3. Parse explicit date and time from the text.
#   4. Reject invalid explicit dates; allow future date-only text (e.g., "25 Dec").
#   5. Combine date + time (if no date given & time already passed today, assume tomorrow).
#   6. Enforce >= 2-hour prep time AND 9 AM–10 PM open hours.
#   7. Return (True, formatted_label).
# ------------------------------------------------------------------------------
def validate_order_datetime(
    raw_text: str,
    *,
    now: datetime | None = None,
    min_lead: timedelta = MIN_PREP_LEAD_TIME,
) -> tuple[bool, str]:
    """Validate that a customer-selected pickup/delivery slot is at least 2 hours from now (IST).

    Returns (True, formatted_label) on success or (False, user_facing_error) on rejection.
    """
    base = now.astimezone(IST) if now else now_ist()
    min_allowed = base + min_lead
    earliest_label = format_slot_label(get_earliest_order_time(base, min_lead=min_lead), now=base)
    text = (raw_text or "").strip()

    if not text:
        return False, f"Please enter a date and time after *{earliest_label}* (e.g., *Tomorrow 5 PM*)."

    # Reject words like "now", "asap", "urgent" immediately.
    if _IMMEDIATE_RE.search(text):
        return (
            False,
            f"We need at least *2 hours* to prepare your order.\n"
            f"Earliest available slot: *{earliest_label}*.\n"
            "Please reply with a later date and time (e.g., *Tomorrow 5 PM*).",
        )

    # Check relative phrases like "in 3 hours" or "after 90 minutes".
    rel_match = _RELATIVE_RE.search(text)
    if rel_match:
        amount = float(rel_match.group(1))
        unit = rel_match.group(2).lower()
        delta = timedelta(hours=amount) if unit.startswith("h") else timedelta(minutes=amount)
        target = base + delta
        if target < min_allowed:
            return (
                False,
                f"We need at least *2 hours* to prepare your order.\n"
                f"Earliest available slot: *{earliest_label}*.\n"
                "Please choose a time at least 2 hours from now (between *9:00 AM* and before *10:00 PM*).",
            )
        if not _is_within_service_hours(target):
            return (
                False,
                "Pickup & delivery are only available between *9:00 AM and 10:00 PM*.\n"
                f"Earliest available slot: *{earliest_label}*.\n"
                "Please choose a time between *9:00 AM* and before *10:00 PM* (e.g., *Tomorrow 5 PM*).",
            )
        return True, format_slot_label(target, now=base)

    # Extract calendar date and clock time independently.
    parsed_date, has_explicit_date = _extract_date(text, base)
    parsed_time = _extract_time(text)

    if has_explicit_date and parsed_date is None:
        return (
            False,
            f"That date doesn't look valid. Please enter a date and time after *{earliest_label}* (e.g., *Tomorrow 5 PM* or *25 Dec, 5 PM*).",
        )

    # Future date without an explicit clock time (e.g. "Tomorrow" or "25 Dec")
    if parsed_date is not None and parsed_time is None:
        if parsed_date > base.date():
            return True, text
        return (
            False,
            f"We need at least *2 hours* to prepare your order. Please include a time after *{earliest_label}* (e.g., *Today 6 PM* or *Tomorrow 5 PM*).",
        )

    if parsed_time is None:
        return (
            False,
            f"Please enter a valid date and time after *{earliest_label}* (for example, *Tomorrow 5 PM* or *in 3 hours*).",
        )

    hour, minute = parsed_time
    if parsed_date is not None:
        candidate = datetime(parsed_date.year, parsed_date.month, parsed_date.day, hour, minute, tzinfo=IST)
    else:
        candidate = datetime(base.year, base.month, base.day, hour, minute, tzinfo=IST)
        # Bare time already passed today (e.g., 10 PM -> "1 AM") means tomorrow
        if candidate < base:
            candidate += timedelta(days=1)

    if candidate < min_allowed:
        return (
            False,
            f"We need at least *2 hours* to prepare your order.\n"
            f"Earliest available slot: *{earliest_label}*.\n"
            "Please choose a later date and time (between *9:00 AM* and before *10:00 PM*).",
        )

    if not _is_within_service_hours(candidate):
        return (
            False,
            "Pickup & delivery are only available between *9:00 AM and 10:00 PM*.\n"
            f"Earliest available slot: *{earliest_label}*.\n"
            "Please choose a time between *9:00 AM* and before *10:00 PM* (e.g., *Tomorrow 5 PM*).",
        )

    return True, format_slot_label(candidate, now=base)


# Master tuple of fixed pickup/delivery time windows shown in WhatsApp list menus:
# Each entry = (slot_id, start_hour_24h, end_hour_24h, display_label).
TIME_SLOTS: tuple[tuple[str, int, int, str], ...] = (
    ("slot_09_11", 9, 11, "9 AM – 11 AM"),
    ("slot_11_13", 11, 13, "11 AM – 1 PM"),
    ("slot_13_15", 13, 15, "1 PM – 3 PM"),
    ("slot_15_17", 15, 17, "3 PM – 5 PM"),
    ("slot_17_19", 17, 19, "5 PM – 7 PM"),
    ("slot_19_21", 19, 21, "7 PM – 9 PM"),
    ("slot_21_22", 21, 22, "9 PM – 10 PM"),
)
# Dictionary comprehension for O(1) lookup from slot_id -> display label.
_TIME_SLOT_LABELS: dict[str, str] = {slot_id: label for slot_id, _, _, label in TIME_SLOTS}


# ------------------------------------------------------------------------------
# FUNCTION: get_available_time_slots
# WHAT: Lists valid time-slot menu buttons for a chosen date.
# WHY:  Hides past dates and hides today's slots that start less than 2 hours from now.
# INPUTS:  target_date (date), optional now, optional min_lead (default 2 hrs).
# OUTPUTS: list[tuple[str, str]] of (slot_id, label) pairs.
# HOW:
#   - Past date -> [].
#   - Future date -> ALL 7 time slots.
#   - Today -> only slots whose start hour is >= (now + 2 hours).
# ------------------------------------------------------------------------------
def get_available_time_slots(
    target_date: date,
    *,
    now: datetime | None = None,
    min_lead: timedelta = MIN_PREP_LEAD_TIME,
) -> list[tuple[str, str]]:
    """Return available (slot_id, label) pairs for target_date respecting 2-hr prep lead time."""
    base = now.astimezone(IST) if now else now_ist()
    if target_date < base.date():
        return []
    if target_date > base.date():
        return [(slot_id, label) for slot_id, _, _, label in TIME_SLOTS]

    min_allowed = base + min_lead
    available: list[tuple[str, str]] = []
    for slot_id, start_h, _, label in TIME_SLOTS:
        slot_start = datetime(
            target_date.year, target_date.month, target_date.day, start_h, 0, tzinfo=IST
        )
        if slot_start >= min_allowed:
            available.append((slot_id, label))
    return available


# ------------------------------------------------------------------------------
# FUNCTION: get_available_date_options
# WHAT: Builds up to `days` (default 7) selectable dates for the WhatsApp date menu.
# WHY:  Automatically skips "Today" if it's already too late in the day for any slot
#       to satisfy the 2-hour prep rule!
# INPUTS:  optional now, days (default 7), optional min_lead (default 2 hrs).
# OUTPUTS: list[tuple[str, str, str]] of (iso_id, title, description) for WhatsApp list UI.
# HOW:
#   1. Check if Today has any remaining slot; if yes start_offset=0, else start_offset=1.
#   2. Loop for `days` consecutive dates and format "Today", "Tomorrow", or "Mon, 05 Jan".
# ------------------------------------------------------------------------------
def get_available_date_options(
    *,
    now: datetime | None = None,
    days: int = 7,
    min_lead: timedelta = MIN_PREP_LEAD_TIME,
) -> list[tuple[str, str, str]]:
    """Return up to `days` selectable dates as (iso_id, title, description).

    Automatically skips Today if no time slot remains that satisfies `min_lead`.
    """
    base = now.astimezone(IST) if now else now_ist()
    today = base.date()
    start_offset = 0 if get_available_time_slots(today, now=base, min_lead=min_lead) else 1

    options: list[tuple[str, str, str]] = []
    for offset in range(start_offset, start_offset + days):
        d = today + timedelta(days=offset)
        iso_id = f"date_{d.isoformat()}"  # e.g., "date_2026-12-25" (used as WhatsApp button ID).
        if d == today:
            title = "Today"
            desc = d.strftime("%a, %d %b %Y")
        elif d == today + timedelta(days=1):
            title = "Tomorrow"
            desc = d.strftime("%a, %d %b %Y")
        else:
            title = d.strftime("%a, %d %b")
            desc = d.strftime("%d %B %Y")
        options.append((iso_id, title, desc))
    return options


# ------------------------------------------------------------------------------
# FUNCTION: get_slot_label
# WHAT: Looks up the readable time range (e.g., "5 PM – 7 PM") from a slot_id.
# WHY:  Avoids crashes if an unknown slot_id arrives (returns None via .get()).
# INPUTS:  slot_id (str, e.g., "slot_17_19").
# OUTPUTS: str | None.
# HOW:     Dictionary lookup inside _TIME_SLOT_LABELS.
# ------------------------------------------------------------------------------
def get_slot_label(slot_id: str) -> str | None:
    return _TIME_SLOT_LABELS.get(slot_id)


# ------------------------------------------------------------------------------
# FUNCTION: format_date_slot_label
# WHAT: Formats a chosen date + time slot into one consistent display string.
# WHY:  Ensures orders look identical on both WhatsApp receipts and Admin Dashboard.
# INPUTS:  target_date (date), slot_label (str, e.g., "5 PM – 7 PM").
# OUTPUTS: str like "25 Dec, 5 PM – 7 PM".
# HOW:     Simple Python f-string formatting.
# ------------------------------------------------------------------------------
def format_date_slot_label(target_date: date, slot_label: str) -> str:
    """Consistent order schedule format for Admin Dashboard & WhatsApp templates."""
    return f"{target_date.day} {target_date.strftime('%b')}, {slot_label}"


# ------------------------------------------------------------------------------
# FUNCTION: parse_date_only
# WHAT: Parses and validates a date typed when the customer picks "Other Date".
# WHY:  Blocks blank, invalid, past, or sold-out-for-today dates with clear guidance.
# INPUTS:  raw_text (str), optional now, optional min_lead.
# OUTPUTS: tuple[bool, date | str] -> (True, date_obj) OR (False, error_message).
# HOW:
#   1. Reject blank text or text without a valid explicit date.
#   2. Reject dates strictly before today.
#   3. Reject today if zero time slots remain that satisfy the 2-hour prep rule.
#   4. Return (True, parsed_date).
# ------------------------------------------------------------------------------
def parse_date_only(
    raw_text: str,
    *,
    now: datetime | None = None,
    min_lead: timedelta = MIN_PREP_LEAD_TIME,
) -> tuple[bool, date | str]:
    """Parse a date-only entry from the 'Other Date' prompt."""
    base = now.astimezone(IST) if now else now_ist()
    text = (raw_text or "").strip()
    if not text:
        return False, "Please enter a valid date (for example, *5 Jan* or *12/01*)."

    parsed_date, has_explicit = _extract_date(text, base)
    if not has_explicit or parsed_date is None:
        return False, "Please enter a valid date (for example, *5 Jan* or *12/01*)."

    if parsed_date < base.date():
        return False, "That date is in the past. Please enter today or a future date (e.g., *5 Jan*)."

    if not get_available_time_slots(parsed_date, now=base, min_lead=min_lead):
        tomorrow = base.date() + timedelta(days=1)
        return (
            False,
            f"No time slots remain today (we need *2 hours* prep time before *10:00 PM*).\n"
            f"Please enter *{tomorrow.day} {tomorrow.strftime('%b')}* or a later date.",
        )

    return True, parsed_date
