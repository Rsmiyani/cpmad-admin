from datetime import datetime

from app.utils.scheduling import (
    IST,
    format_slot_label,
    get_earliest_order_time,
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
