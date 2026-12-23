# ==============================================================================
# FILE OVERVIEW: backend/app/schemas/auth.py
# ==============================================================================
# Plain English: Defines the "data shapes" (blueprints / forms) for the JSON
# data sent INTO and returned FROM our authentication and dashboard endpoints.
#
# How it fits into BakeBridge:
#   - Models (app/models/) describe DATABASE tables.
#   - Schemas (app/schemas/) describe API REQUEST & RESPONSE JSON shapes.
#   FastAPI uses these Pydantic classes to automatically check incoming JSON
#   (rejecting missing/wrong-typed fields with HTTP 422) AND to control which
#   fields are sent back to the browser (so secret DB columns never leak!).
#
# Analogy: Think of a Pydantic BaseModel like a printed paper form with labeled
# boxes — "Email must be an email", "ID must be a UUID" — if someone writes
# garbage in a box, the receptionist (FastAPI) politely hands it back!
# ==============================================================================

# datetime = date/time type; UUID = unique ID type (e.g., "550e8400-...").
from datetime import datetime
from uuid import UUID

# BaseModel = parent class for Pydantic request/response schemas.
# ConfigDict = lets us configure extra Pydantic behavior (like reading SQLAlchemy objects).
# EmailStr = strict string type that checks the text looks like a valid email address.
from pydantic import BaseModel, ConfigDict, EmailStr


# ------------------------------------------------------------------------------
# SCHEMA: AdminUserOut
# WHAT: JSON shape returned when sending an admin's profile to the frontend.
# WHY:  Explicitly lists ONLY safe fields to expose (id, email, full_name, role, etc.).
# INPUTS:  Can be built directly from a SQLAlchemy AdminUser database object.
# OUTPUTS: Clean JSON object representing the administrator.
# HOW:     from_attributes=True tells Pydantic: "Read fields from object attributes
#          like admin.email (ORM mode), not just Python dict['email']."
# ------------------------------------------------------------------------------
class AdminUserOut(BaseModel):
    # Allows `AdminUserOut.model_validate(admin_db_object)` to work seamlessly.
    model_config = ConfigDict(from_attributes=True)

    id: UUID
    email: EmailStr
    full_name: str
    role: str
    is_active: bool
    # Optional timestamp (None if admin hasn't finished a verified login yet).
    last_login_at: datetime | None = None
    created_at: datetime


# ------------------------------------------------------------------------------
# SCHEMA: TwoFactorStartResponse
# WHAT: JSON reply sent by POST /api/v1/auth/2fa/start.
# WHY:  Gives the frontend the new challenge_id ticket, the admin's email, and
#       how many seconds remain before the OTP challenge expires.
# INPUTS:  Constructed by start_two_factor_challenge() in auth.py.
# OUTPUTS: JSON `{ "challenge_id": "...", "email": "...", "expires_in_seconds": 600 }`.
# HOW:     Pydantic automatically converts UUID -> string in JSON.
# ------------------------------------------------------------------------------
class TwoFactorStartResponse(BaseModel):
    challenge_id: UUID
    email: EmailStr
    expires_in_seconds: int


# ------------------------------------------------------------------------------
# SCHEMA: TwoFactorCompleteRequest
# WHAT: JSON request body the frontend sends to POST /api/v1/auth/2fa/complete.
# WHY:  Forces the client to provide a valid UUID `challenge_id`; rejects bad
#       requests automatically before our endpoint function even runs.
# INPUTS:  JSON `{ "challenge_id": "<uuid>" }` from the frontend.
# OUTPUTS: Validated Python object with `payload.challenge_id` as a real UUID.
# HOW:     FastAPI parses and validates the request body automatically.
# ------------------------------------------------------------------------------
class TwoFactorCompleteRequest(BaseModel):
    challenge_id: UUID


# ------------------------------------------------------------------------------
# SCHEMA: VerifySessionResponse
# WHAT: JSON reply for /auth/2fa/complete and /auth/verify-session.
# WHY:  Tells the frontend login is fully verified and includes the admin profile.
# INPUTS:  `verified` boolean + nested `AdminUserOut` object.
# OUTPUTS: JSON `{ "verified": true, "admin": { ... } }`.
# HOW:     Nested Pydantic model — FastAPI validates & serializes both layers.
# ------------------------------------------------------------------------------
class VerifySessionResponse(BaseModel):
    verified: bool
    admin: AdminUserOut


# ------------------------------------------------------------------------------
# SCHEMA: LogoutResponse
# WHAT: Tiny JSON confirmation returned by POST /api/v1/auth/logout.
# WHY:  Gives the frontend a predictable `{ "status": "logged_out" }` confirmation.
# INPUTS:  `status` string.
# OUTPUTS: JSON `{ "status": "logged_out" }`.
# HOW:     Simple single-field BaseModel.
# ------------------------------------------------------------------------------
class LogoutResponse(BaseModel):
    status: str


# ------------------------------------------------------------------------------
# SCHEMA: DashboardModulePlaceholder
# WHAT: Describes one feature card/module shown on the dashboard summary endpoint.
# WHY:  Keeps the structure of each module entry consistent (key, title, description, status).
# INPUTS:  String fields describing a dashboard section.
# OUTPUTS: JSON object representing one dashboard module card.
# HOW:     Nested inside DashboardSummaryResponse.modules list.
# ------------------------------------------------------------------------------
class DashboardModulePlaceholder(BaseModel):
    key: str
    title: str
    description: str
    status: str


# ------------------------------------------------------------------------------
# SCHEMA: DashboardSummaryResponse
# WHAT: Full JSON reply returned by the dashboard summary API.
# WHY:  Bundles the logged-in admin profile, current environment, welcome message,
#       and list of dashboard modules in one tidy response.
# INPUTS:  admin (AdminUserOut), environment, message, modules list.
# OUTPUTS: Validated JSON summary payload.
# HOW:     Combines nested AdminUserOut and list[DashboardModulePlaceholder].
# ------------------------------------------------------------------------------
class DashboardSummaryResponse(BaseModel):
    admin: AdminUserOut
    environment: str
    message: str
    modules: list[DashboardModulePlaceholder]
