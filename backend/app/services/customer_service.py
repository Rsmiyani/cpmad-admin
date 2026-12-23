# =============================================================================
# FILE OVERVIEW: backend/app/services/customer_service.py
# =============================================================================
# WHAT THIS FILE DOES (in plain English):
#   This file manages customer records and phone-number cleanup in BakeBridge.
#   Every customer is uniquely identified by their WhatsApp phone number.
#
# HOW IT FITS INTO BAKEBRIDGE:
#   - When someone messages the WhatsApp bot, places an order, or is added by
#     the admin, other services (`order_service.py`, `backend_client.py`,
#     `bakery.py`) call `CustomerService`.
#   - It prevents duplicate customer accounts caused by phone formatting
#     differences (like "+91 98765-43210" vs "9876543210" vs "919876543210").
#
# KEY TERMS FOR VIVA:
#   - Normalization: Converting messy input into one standard format before saving
#     or searching, so duplicates don't happen.
#   - Idempotent "get or create": If the customer already exists, return them;
#     otherwise create a new row and return it.
# =============================================================================

# `re` is Python's regular expression module (used to strip non-digit characters).
import re
# `Session` is SQLAlchemy's database session object.
from sqlalchemy.orm import Session

# Import the `Customer` database model (represents the `customers` table).
from app.models.conversation import Customer


# -----------------------------------------------------------------------------
# FUNCTION: normalize_phone
# -----------------------------------------------------------------------------
# WHAT: Cleans a phone number into digits only and adds India's `91` country code
#       if it is a 10-digit mobile number.
# WHY: WhatsApp sends numbers as "919876543210", while humans type "+91 98765 43210"
#      or "9876543210". Without normalizing, one person could get 2–3 accounts.
# INPUTS:
#   - phone (str): Any phone number string (may contain spaces, +, dashes, etc.).
# OUTPUTS:
#   - (str): Cleaned digits-only phone string (e.g., "919876543210").
# HOW:
#   1. `re.sub(r"\D+", "", phone or "")` removes everything that is NOT a digit (0-9).
#   2. If the result has exactly 10 digits, prepend `"91"` (India's country code).
#   3. Otherwise return the digits as-is.
def normalize_phone(phone: str) -> str:
    # `\D+` means "one or more non-digit characters"; replace them with empty string `""`.
    digits = re.sub(r"\D+", "", phone or "")
    # Standard Indian mobile numbers have 10 digits without country code.
    if len(digits) == 10:
        return f"91{digits}"
    return digits


# -----------------------------------------------------------------------------
# CLASS: CustomerService
# -----------------------------------------------------------------------------
# WHAT: Handles listing, finding, and creating customer records in the database.
# WHY: Centralizes customer lookup and prevents duplicate phone numbers across
#      both the admin dashboard and WhatsApp bot.
# INPUTS:
#   - db (Session): An active SQLAlchemy database session.
# OUTPUTS:
#   - A `CustomerService` instance with helper methods for the `customers` table.
class CustomerService:
    # Save the database session so all methods in this class can run queries.
    def __init__(self, db: Session):
        self.db = db

    # -------------------------------------------------------------------------
    # METHOD: list_customers
    # -------------------------------------------------------------------------
    # WHAT: Returns all customers, newest first.
    # WHY: Used by the Admin Portal's Customers page.
    # INPUTS: None (uses `self.db`).
    # OUTPUTS: list[Customer] — every customer row sorted by highest ID first.
    # HOW: Queries `Customer` ordered by `id` descending and fetches all rows.
    def list_customers(self) -> list[Customer]:
        # `.desc()` = descending order (newest created IDs appear at the top).
        return self.db.query(Customer).order_by(Customer.id.desc()).all()

    # -------------------------------------------------------------------------
    # METHOD: get_by_id
    # -------------------------------------------------------------------------
    # WHAT: Looks up a single customer by their numeric database ID.
    # WHY: Used when viewing a single customer's details via `/customers/{customer_id}`.
    # INPUTS:
    #   - customer_id (int): The primary key ID of the customer.
    # OUTPUTS:
    #   - Customer | None: The matching customer row, or `None` if not found.
    # HOW: Filters the `Customer` table where `id == customer_id` and returns `.first()`.
    def get_by_id(self, customer_id: int) -> Customer | None:
        return self.db.query(Customer).filter(Customer.id == customer_id).first()

    # -------------------------------------------------------------------------
    # METHOD: get_or_create_by_phone
    # -------------------------------------------------------------------------
    # WHAT: Finds an existing customer by phone number, or creates a brand-new
    #       customer row if they haven't interacted before. If they exist but
    #       were missing name/address/email, it gently fills in those blanks.
    # WHY: Ensures every order or chat links to exactly one customer record without
    #      overwriting previously saved customer details.
    # INPUTS:
    #   - whatsapp_number (str): Customer's phone number (any format).
    #   - name (str | None): Optional customer name.
    #   - address (str | None): Optional address.
    #   - email (str | None): Optional email address.
    # OUTPUTS:
    #   - Customer: The existing (possibly updated) or newly created Customer row.
    # HOW:
    #   1. Normalize the phone number so matching is consistent.
    #   2. Search the database for a customer with that normalized WhatsApp number.
    #   3. If none exists, create a new row, commit, refresh, and return it.
    #   4. If they already exist, fill in only fields that are currently empty.
    #   5. Commit only if at least one blank field was filled in (saves a DB write).
    def get_or_create_by_phone(
        self,
        whatsapp_number: str,
        name: str | None = None,
        address: str | None = None,
        email: str | None = None,
    ) -> Customer:
        # Clean the phone number into a standard digits-only format first.
        norm = normalize_phone(whatsapp_number)
        # Look for an existing customer with this exact normalized number.
        customer = self.db.query(Customer).filter(Customer.whatsapp_number == norm).first()
        # Case 1: New customer — insert them into the database.
        if not customer:
            customer = Customer(whatsapp_number=norm, name=name, address=address, email=email)
            self.db.add(customer)
            self.db.commit()
            # Refresh reloads auto-generated columns such as `customer.id`.
            self.db.refresh(customer)
            return customer

        # Case 2: Returning customer — only fill in empty fields (never overwrite existing data).
        # Track whether anything changed so we avoid unnecessary database commits.
        updated = False
        if name and not customer.name:
            customer.name = name
            updated = True
        if address and not customer.address:
            customer.address = address
            updated = True
        if email and not customer.email:
            customer.email = email
            updated = True
        # Save changes only if we actually filled in at least one missing field.
        if updated:
            self.db.commit()
            self.db.refresh(customer)
        return customer
