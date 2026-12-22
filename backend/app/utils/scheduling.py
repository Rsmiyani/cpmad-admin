from datetime import date, datetime, timedelta, timezone
import re

IST = timezone(timedelta(hours=5, minutes=30))
MIN_PREP_LEAD_TIME = timedelta(hours=2)
OPEN_HOUR = 9    # 9:00 AM IST inclusive
CLOSE_HOUR = 22  # Before 10:00 PM IST (22:00 exclusive)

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

_IMMEDIATE_RE = re.compile(
    r"\b(now|asap|immediately|immediate|right\s+now|urgent|instant|earliest)\b",
    re.IGNORECASE,
)
_RELATIVE_RE = re.compile(
    r"\b(?:in|after)\s+(\d+(?:\.\d+)?)\s*(min|mins|minute|minutes|m|hr|hrs|hour|hours|h)\b",
    re.IGNORECASE,
)
_TIME_12H_RE = re.compile(
    r"\b(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)\b",
    re.IGNORECASE,
)
_TIME_24H_RE = re.compile(r"\b([01]?\d|2[0-3]):([0-5]\d)\b")
_ISO_DATE_RE = re.compile(r"\b(\d{4})-(\d{1,2})-(\d{1,2})\b")
_DMY_DATE_RE = re.compile(r"\b(\d{1,2})[/-](\d{1,2})(?:[/-](\d{2,4}))?\b")
_DAY_MONTH_RE = re.compile(
    r"\b(\d{1,2})(?:st|nd|rd|th)?\s+(" + "|".join(_MONTHS.keys()) + r")\b",
    re.IGNORECASE,
)
_MONTH_DAY_RE = re.compile(
    r"\b(" + "|".join(_MONTHS.keys()) + r")\s+(\d{1,2})(?:st|nd|rd|th)?\b",
    re.IGNORECASE,
)


def now_ist() -> datetime:
    return datetime.now(IST)


def _round_up_15(dt: datetime) -> datetime:
    dt = dt.replace(second=0, microsecond=0)
    remainder = dt.minute % 15
    if remainder:
        dt = dt + timedelta(minutes=(15 - remainder))
    return dt


def _is_within_service_hours(dt: datetime) -> bool:
    local_dt = dt.astimezone(IST)
    return OPEN_HOUR <= local_dt.hour < CLOSE_HOUR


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


def format_slot_label(dt: datetime, *, now: datetime | None = None) -> str:
    base = now.astimezone(IST) if now else now_ist()
    local_dt = dt.astimezone(IST)
    hour12 = local_dt.hour % 12 or 12
    minute_part = f":{local_dt.minute:02d}" if local_dt.minute else ""
    ampm = "AM" if local_dt.hour < 12 else "PM"
    time_str = f"{hour12}{minute_part} {ampm}"

    if local_dt.date() == base.date():
        return f"Today, {time_str}"
    if local_dt.date() == (base + timedelta(days=1)).date():
        return f"Tomorrow, {time_str}"
    return f"{local_dt.day} {local_dt.strftime('%b')}, {time_str}"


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
        if ampm == "pm" and hour != 12:
            hour += 12
        elif ampm == "am" and hour == 12:
            hour = 0
        return hour, minute

    m24 = _TIME_24H_RE.search(text)
    if m24:
        return int(m24.group(1)), int(m24.group(2))

    return None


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
                year += 2000
            try:
                return datetime(year, month, day).date(), True
            except ValueError:
                return None, True
        return _resolve_month_day(base, month, day), True

    return None, False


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

    if _IMMEDIATE_RE.search(text):
        return (
            False,
            f"We need at least *2 hours* to prepare your order.\n"
            f"Earliest available slot: *{earliest_label}*.\n"
            "Please reply with a later date and time (e.g., *Tomorrow 5 PM*).",
        )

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


TIME_SLOTS: tuple[tuple[str, int, int, str], ...] = (
    ("slot_09_11", 9, 11, "9 AM – 11 AM"),
    ("slot_11_13", 11, 13, "11 AM – 1 PM"),
    ("slot_13_15", 13, 15, "1 PM – 3 PM"),
    ("slot_15_17", 15, 17, "3 PM – 5 PM"),
    ("slot_17_19", 17, 19, "5 PM – 7 PM"),
    ("slot_19_21", 19, 21, "7 PM – 9 PM"),
    ("slot_21_22", 21, 22, "9 PM – 10 PM"),
)
_TIME_SLOT_LABELS: dict[str, str] = {slot_id: label for slot_id, _, _, label in TIME_SLOTS}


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
        iso_id = f"date_{d.isoformat()}"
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


def get_slot_label(slot_id: str) -> str | None:
    return _TIME_SLOT_LABELS.get(slot_id)


def format_date_slot_label(target_date: date, slot_label: str) -> str:
    """Consistent order schedule format for Admin Dashboard & WhatsApp templates."""
    return f"{target_date.day} {target_date.strftime('%b')}, {slot_label}"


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
