from datetime import date, datetime

from app.utils.scheduling import (
    IST,
    TIME_SLOTS,
    format_date_slot_label,
    format_slot_label,
    get_available_date_options,
    get_available_time_slots,
    get_earliest_order_time,
    parse_date_only,
    validate_order_datetime,
)


def test_earliest_order_time_rounds_up_15_min():
    now = datetime(2026, 12, 23, 14, 7, tzinfo=IST)
    earliest = get_earliest_order_time(now)
    assert earliest == datetime(2026, 12, 23, 16, 15, tzinfo=IST)
    assert format_slot_label(earliest, now=now) == "Today, 4:15 PM"


def test_rejects_immediate_and_under_two_hours():
    now = datetime(2026, 12, 23, 14, 0, tzinfo=IST)

    for text in [
        "now",
        "ASAP",
        "immediately",
        "in 30 min",
        "in 1 hour",
        "in 119 minutes",
        "today 3:30 PM",
        "today 3:59 PM",
        "3 PM",
        "today",
        "later",
        "31/02 5 PM",
    ]:
        ok, msg = validate_order_datetime(text, now=now)
        assert ok is False, f"Expected reject for {text!r}, got ok=True ({msg})"
        assert "2 hours" in msg.lower() or "valid" in msg.lower()


def test_accepts_two_hours_and_later():
    now = datetime(2026, 12, 23, 14, 0, tzinfo=IST)

    ok, label = validate_order_datetime("in 2 hours", now=now)
    assert ok is True and label == "Today, 4 PM"

    ok, label = validate_order_datetime("in 3 hours", now=now)
    assert ok is True and label == "Today, 5 PM"

    ok, label = validate_order_datetime("Today 4:00 PM", now=now)
    assert ok is True and label == "Today, 4 PM"

    ok, label = validate_order_datetime("Tomorrow 5 PM", now=now)
    assert ok is True and label == "Tomorrow, 5 PM"

    ok, label = validate_order_datetime("25 Dec, 6:30 PM", now=now)
    assert ok is True and label == "25 Dec, 6:30 PM"

    ok, label = validate_order_datetime("25/12 18:00", now=now)
    assert ok is True and label == "25 Dec, 6 PM"

    ok, label = validate_order_datetime("Tomorrow", now=now)
    assert ok is True and label == "Tomorrow"


def test_bare_time_midnight_rollover_and_service_hours():
    late_night = datetime(2026, 12, 23, 22, 30, tzinfo=IST)

    # Earliest slot snaps to Tomorrow, 9 AM
    assert format_slot_label(get_earliest_order_time(late_night), now=late_night) == "Tomorrow, 9 AM"

    # 11:30 PM is only 1 hour away and after 10 PM -> reject
    ok, _ = validate_order_datetime("11:30 PM", now=late_night)
    assert ok is False

    # 1:00 AM is 2.5 hours away, BUT outside 9 AM - 10 PM -> reject
    ok, msg = validate_order_datetime("1:00 AM", now=late_night)
    assert ok is False and "9:00 am and 10:00 pm" in msg.lower()

    # 9:00 AM tomorrow -> accept
    ok, label = validate_order_datetime("9:00 AM", now=late_night)
    assert ok is True and label == "Tomorrow, 9 AM"

    # Early morning snaps earliest slot to Today, 9 AM
    early_morning = datetime(2026, 12, 23, 1, 10, tzinfo=IST)
    assert format_slot_label(get_earliest_order_time(early_morning), now=early_morning) == "Today, 9 AM"

    # Reject before 9 AM and at/after 10 PM
    for bad in ["Today 8:59 AM", "Tomorrow 8:00 AM", "Today 10:00 PM", "Tomorrow 10:30 PM", "in 2 hours"]:
        ok, msg = validate_order_datetime(bad, now=early_morning)
        assert ok is False, f"Expected reject for {bad!r}, got ok=True ({msg})"
        assert "9:00 am and 10:00 pm" in msg.lower()

    # Accept 9:00 AM and 9:45 PM
    ok, label = validate_order_datetime("Today 9:00 AM", now=early_morning)
    assert ok is True and label == "Today, 9 AM"
    ok, label = validate_order_datetime("Today 9:45 PM", now=early_morning)
    assert ok is True and label == "Today, 9:45 PM"

    # Late afternoon 8:30 PM -> +2h is 10:30 PM -> earliest snaps to Tomorrow, 9 AM
    evening = datetime(2026, 12, 23, 20, 30, tzinfo=IST)
    assert format_slot_label(get_earliest_order_time(evening), now=evening) == "Tomorrow, 9 AM"


def test_available_time_slots_and_date_options():
    assert len(TIME_SLOTS) == 7

    # 1:08 AM -> all 7 slots valid today, Today is first in 7-day list
    early = datetime(2026, 12, 23, 1, 8, tzinfo=IST)
    today_slots = get_available_time_slots(date(2026, 12, 23), now=early)
    assert len(today_slots) == 7
    assert today_slots[0] == ("slot_09_11", "9 AM – 11 AM")
    assert today_slots[-1] == ("slot_21_22", "9 PM – 10 PM")

    dates_early = get_available_date_options(now=early, days=7)
    assert len(dates_early) == 7
    assert dates_early[0][0] == "date_2026-12-23"
    assert dates_early[0][1] == "Today"
    assert dates_early[1][1] == "Tomorrow"

    # 10:00 AM -> +2h is 12:00 PM -> earliest slot is 1 PM - 3 PM
    mid = datetime(2026, 12, 23, 10, 0, tzinfo=IST)
    mid_slots = get_available_time_slots(date(2026, 12, 23), now=mid)
    assert mid_slots[0] == ("slot_13_15", "1 PM – 3 PM")
    assert len(mid_slots) == 5

    # 7:00 PM -> +2h is 9:00 PM -> only 9 PM - 10 PM remains today
    cutoff = datetime(2026, 12, 23, 19, 0, tzinfo=IST)
    cutoff_slots = get_available_time_slots(date(2026, 12, 23), now=cutoff)
    assert cutoff_slots == [("slot_21_22", "9 PM – 10 PM")]

    # 7:05 PM -> +2h is 9:05 PM -> Today hidden automatically, starts at Tomorrow
    late = datetime(2026, 12, 23, 19, 5, tzinfo=IST)
    assert get_available_time_slots(date(2026, 12, 23), now=late) == []
    dates_late = get_available_date_options(now=late, days=7)
    assert len(dates_late) == 7
    assert dates_late[0][0] == "date_2026-12-24"
    assert dates_late[0][1] == "Tomorrow"

    # Future date always shows all 7 slots
    assert len(get_available_time_slots(date(2026, 12, 25), now=late)) == 7
    assert format_date_slot_label(date(2026, 12, 25), "3 PM – 5 PM") == "25 Dec, 3 PM – 5 PM"


def test_parse_date_only_for_other_date_prompt():
    late = datetime(2026, 12, 23, 19, 5, tzinfo=IST)

    ok, parsed = parse_date_only("5 Jan", now=late)
    assert ok is True and parsed == date(2027, 1, 5)

    ok, parsed = parse_date_only("28/12", now=late)
    assert ok is True and parsed == date(2026, 12, 28)

    ok, err = parse_date_only("22 Dec", now=late)
    assert ok is False and "past" in str(err).lower()

    ok, err = parse_date_only("today", now=late)
    assert ok is False and "no time slots" in str(err).lower()

    ok, err = parse_date_only("not a date", now=late)
    assert ok is False and "valid date" in str(err).lower()
