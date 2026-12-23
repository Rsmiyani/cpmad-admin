# ==============================================================================
# FILE OVERVIEW: backend/app/api/deps.py
# ==============================================================================
# Plain English: This file contains the reusable "security guard" functions
# (FastAPI Dependencies) that protect our Admin Dashboard API endpoints.
#
# How it fits into BakeBridge — The 3-Step Security Chain:
#   Step 1: get_verified_token()
#           -> Extracts "Authorization: Bearer <JWT>" header and verifies it
#              using verify_supabase_jwt() in core/security.py.
#   Step 2: get_authenticated_admin_record()
#           -> Checks that this verified Supabase user is listed in OUR
#              `admin_users` table, email matches, is_active=True, role allowed.
#              (Used during the 2FA step before OTP is finished!)
#   Step 3: get_current_admin()
#           -> Checks Step 2 AND proves the user completed Email OTP 2FA and
#              hasn't logged out (checks `admin_verified_sessions` table).
#              (Used on ALL normal admin endpoints like /orders, /products, /me!)
#
# Viva Keywords Explained:
#   - Depends(...): FastAPI's "Dependency Injection" — instead of copy-pasting
#     security checks into 30 endpoints, you just write `admin = Depends(get_current_admin)`.
#     FastAPI runs the whole chain automatically BEFORE your endpoint code runs!
#   - HTTP 401 (Unauthorized): "I don't know who you are / your login expired."
#   - HTTP 403 (Forbidden): "I know who you are, but you don't have permission (or need 2FA)."
#   - HTTPBearer(auto_error=False): Reads the Bearer token header; auto_error=False
#     lets US return our own clean JSON error message if the header is missing.
#   - Session: Our open database connection lent by get_db().
# ==============================================================================

# datetime and timezone help compare expiry times safely in UTC.
from datetime import datetime, timezone
# UUID type hint for admin_user_id.
from uuid import UUID

# Depends = dependency injection; HTTPException = return error status; Request = incoming HTTP info.
from fastapi import Depends, HTTPException, Request, status
# HTTPBearer extracts the token from "Authorization: Bearer <token>".
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
# select builds SQL SELECT queries cleanly in SQLAlchemy 2.0 style.
from sqlalchemy import select
# Session type hint for our DB connection.
from sqlalchemy.orm import Session

# App config loader.
from app.core.config import Settings, get_settings
# Verified JWT payload container + signature verification function.
from app.core.security import AuthenticatedTokenPayload, verify_supabase_jwt
# DB session generator dependency.
from app.db.session import get_db
# Database tables for admins, 2FA challenges, verified sessions, and audit logs.
from app.models.admin_user import (
    Admin2faChallenge,
    AdminAuditLog,
    AdminUser,
    AdminVerifiedSession,
)

# Reads "Authorization: Bearer <JWT>". auto_error=False means FastAPI hands us None
# instead of its default error so we can return a consistent {"code": ..., "message": ...} JSON.
bearer_scheme = HTTPBearer(auto_error=False)
# Set (fast lookup collection) of roles permitted to use the BakeBridge Admin Dashboard.
ALLOWED_ADMIN_ROLES = {"admin", "super_admin"}


# ------------------------------------------------------------------------------
# HELPER FUNCTION: as_utc
# WHAT: Ensures any datetime object is timezone-aware in UTC.
# WHY:  SQLite (used in tests) strips timezone info when saving timestamps, which
#       causes Python to crash when comparing "naive" vs "aware" datetimes!
# INPUTS:
#   - dt (datetime): A datetime that may or may not have timezone info attached.
# OUTPUTS:
#   - datetime: The exact same moment, guaranteed to have tzinfo=UTC.
# HOW:
#   - If dt has no timezone (tzinfo is None), label it as UTC using .replace().
#   - Otherwise convert it to UTC using .astimezone().
# ------------------------------------------------------------------------------
def as_utc(dt: datetime) -> datetime:
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


# ------------------------------------------------------------------------------
# HELPER FUNCTION: _record_audit_event
# WHAT: Writes one security event row into the `admin_audit_logs` table.
# WHY:  Creates a permanent trail of logins, 2FA steps, logouts, and blocked attempts.
# INPUTS:
#   - db (Session): Open database session.
#   - event_type (str): Event label (e.g., "access_denied", "login_verified").
#   - request (Request): Incoming HTTP request (used to capture IP & browser User-Agent).
#   - admin_user_id / email / details (optional): Extra context for the log entry.
#   (Note: The lone `*` means every argument after `db` must be passed by keyword name
#    for readability, preventing mix-ups!)
# OUTPUTS: None (saves row directly to the database).
# HOW:
#   1. Grab client IP (checks X-Forwarded-For proxy header first, else direct socket IP).
#   2. Grab User-Agent (browser/device info).
#   3. Trim IP/User-Agent to max column lengths so DB insert never crashes.
#   4. Add AdminAuditLog row and commit it to the database.
# ------------------------------------------------------------------------------
def _record_audit_event(
    db: Session,
    *,
    event_type: str,
    request: Request,
    admin_user_id: UUID | None = None,
    email: str | None = None,
    details: str | None = None,
) -> None:
    # Behind cloud proxies/load balancers, the real user IP sits in "X-Forwarded-For"
    # as a comma-separated list (the FIRST entry is the original visitor).
    forwarded_for = request.headers.get("x-forwarded-for")
    ip_address = (
        forwarded_for.split(",")[0].strip()
        if forwarded_for
        else (request.client.host if request.client else None)
    )
    user_agent = request.headers.get("user-agent")
    log = AdminAuditLog(
        admin_user_id=admin_user_id,
        email=email,
        event_type=event_type,
        # [:64] and [:512] slice strings so they can't exceed DB column limits.
        ip_address=ip_address[:64] if ip_address else None,
        user_agent=user_agent[:512] if user_agent else None,
        details=details,
    )
    # Stage the new row, then commit (permanently save) it to the database.
    db.add(log)
    db.commit()


# ------------------------------------------------------------------------------
# DEPENDENCY (STEP 1): get_verified_token
# WHAT: Extracts and cryptographically verifies the Bearer JWT token from headers.
# WHY:  First gate of security — proves the request carries a genuine, unexpired
#       Supabase login token.
# INPUTS:
#   - credentials (auto-extracted by Depends(bearer_scheme)).
#   - settings (auto-injected by Depends(get_settings)).
# OUTPUTS:
#   - AuthenticatedTokenPayload (user_id, email, session_id, amr_methods).
#   - Raises HTTP 401 if header is missing or not "Bearer <token>".
# HOW:
#   1. Reject if credentials is None or scheme is not "bearer".
#   2. Pass the raw token string to verify_supabase_jwt().
# ------------------------------------------------------------------------------
def get_verified_token(
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_scheme),
    settings: Settings = Depends(get_settings),
) -> AuthenticatedTokenPayload:
    if credentials is None or credentials.scheme.lower() != "bearer":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail={"code": "not_authenticated", "message": "Authorization Bearer token is required."},
            headers={"WWW-Authenticate": "Bearer"},
        )
    return verify_supabase_jwt(credentials.credentials, settings)


# ------------------------------------------------------------------------------
# DEPENDENCY (STEP 2): get_authenticated_admin_record
# WHAT: Confirms the verified Supabase user is an active, authorized BakeBridge admin.
# WHY:  SupabaseAuth lets us prove *who* the user is, but our own `admin_users` table
#       proves they are *allowed* to be an admin (and haven't been disabled).
#       This allows Step 1 (password done) OR Step 2 (password + OTP done).
# INPUTS:
#   - request (Request): Used for audit logging if access is denied.
#   - token_payload (injected automatically by Step 1: Depends(get_verified_token)).
#   - db (injected automatically by Depends(get_db)).
# OUTPUTS:
#   - tuple[AdminUser, AuthenticatedTokenPayload]: The DB admin row + verified JWT info.
#   - Raises HTTP 403 Forbidden (and logs "access_denied") if any check fails.
# HOW (step-by-step):
#   1. Look up AdminUser row by token_payload.user_id (primary key lookup).
#   2. If missing -> log + 403 (user exists in Supabase, NOT provisioned as admin).
#   3. If email in DB != email in JWT -> log + 403 (identity mismatch protection).
#   4. If is_active is False -> log + 403 (account deactivated).
#   5. If role is not in {"admin", "super_admin"} -> log + 403 (insufficient permissions).
#   6. Otherwise return (admin, token_payload).
# ------------------------------------------------------------------------------
def get_authenticated_admin_record(
    request: Request,
    token_payload: AuthenticatedTokenPayload = Depends(get_verified_token),
    db: Session = Depends(get_db),
) -> tuple[AdminUser, AuthenticatedTokenPayload]:
    """Validate Supabase JWT user against active admin_users record (Step 1 or Step 2)."""
    # db.get(Model, primary_key) is the fastest way to fetch one row by its ID.
    admin = db.get(AdminUser, token_payload.user_id)
    # Check 1: Does this Supabase user even exist in our admin allow-list table?
    if admin is None:
        _record_audit_event(
            db,
            event_type="access_denied",
            request=request,
            email=token_payload.email,
            details="Authenticated Supabase user is not provisioned in admin_users.",
        )
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={
                "code": "admin_access_required",
                "message": "This account does not have BakeBridge administrator permissions.",
            },
        )

    # Check 2: Double-check email matches our DB record (defense in depth).
    if admin.email.strip().lower() != token_payload.email:
        _record_audit_event(
            db,
            event_type="access_denied",
            request=request,
            admin_user_id=admin.id,
            email=token_payload.email,
            details="Token email does not match provisioned admin record.",
        )
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={
                "code": "admin_identity_mismatch",
                "message": "Administrator identity verification failed.",
            },
        )

    # Check 3: Has this admin account been disabled / suspended?
    if not admin.is_active:
        _record_audit_event(
            db,
            event_type="access_denied",
            request=request,
            admin_user_id=admin.id,
            email=admin.email,
            details="Administrator account is inactive.",
        )
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={
                "code": "admin_account_disabled",
                "message": "Your administrator account has been deactivated.",
            },
        )

    # Check 4: Is the admin's role inside ALLOWED_ADMIN_ROLES?
    if admin.role not in ALLOWED_ADMIN_ROLES:
        _record_audit_event(
            db,
            event_type="access_denied",
            request=request,
            admin_user_id=admin.id,
            email=admin.email,
            details=f"Unauthorized role: {admin.role}",
        )
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={
                "code": "insufficient_role",
                "message": "Insufficient administrator role permissions.",
            },
        )

    # All Step-2 checks passed! Return both the DB record and verified JWT info.
    return admin, token_payload


# ------------------------------------------------------------------------------
# DEPENDENCY (STEP 3 — FULL ACCESS): get_current_admin
# WHAT: Enforces FULL login: active admin account + completed Email OTP 2FA + not logged out.
# WHY:  Even if a hacker steals the admin's password (Step 1), they STILL cannot
#       reach orders, customers, or settings because their session_id won't appear
#       in `admin_verified_sessions`!
# INPUTS:
#   - request (Request).
#   - auth_ctx (injected by Step 2: Depends(get_authenticated_admin_record)).
#   - db (injected by Depends(get_db)).
# OUTPUTS:
#   - AdminUser: The fully authenticated & 2FA-verified admin DB object.
#   - Raises HTTP 401 if session_id is missing, mismatched, or revoked (signed out).
#   - Raises HTTP 403 ("two_factor_required") if 2FA hasn't been completed yet.
# HOW (step-by-step):
#   1. Unpack (admin, token_payload) from Step 2.
#   2. Reject with 401 if the JWT has no session_id.
#   3. Look up session_id in `admin_verified_sessions`:
#      - If found: verify ownership matches admin.id and revoked_at is None -> ALLOW!
#   4. If NOT found: look for any unexpired "pending" 2FA challenge so the frontend
#      can resume the OTP screen seamlessly, then raise HTTP 403 "two_factor_required".
# ------------------------------------------------------------------------------
def get_current_admin(
    request: Request,
    auth_ctx: tuple[AdminUser, AuthenticatedTokenPayload] = Depends(get_authenticated_admin_record),
    db: Session = Depends(get_db),
) -> AdminUser:
    """Require both active admin_users record AND completed Email OTP 2FA session."""
    # Tuple unpacking: split the pair returned by Step 2 into two named variables.
    admin, token_payload = auth_ctx

    # Every Supabase login session has a UUID session_id; refuse tokens without one.
    if token_payload.session_id is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail={
                "code": "invalid_session",
                "message": "Authentication session identifier is missing. Please sign in again.",
            },
            headers={"WWW-Authenticate": "Bearer"},
        )

    # Check if this exact session_id completed Email OTP 2FA earlier.
    verified_session = db.get(AdminVerifiedSession, token_payload.session_id)
    if verified_session is not None:
        # Safety check: make sure one admin's session row can never be reused by another.
        if verified_session.admin_user_id != admin.id:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail={"code": "invalid_session", "message": "Session ownership mismatch."},
                headers={"WWW-Authenticate": "Bearer"},
            )
        # If the admin already clicked Logout, revoked_at is stamped -> reject with 401!
        if verified_session.revoked_at is not None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail={
                    "code": "session_revoked",
                    "message": "This session has been signed out. Please sign in again.",
                },
                headers={"WWW-Authenticate": "Bearer"},
            )
        # Success! This admin passed Step 1 (JWT), Step 2 (DB admin), and Step 3 (2FA session).
        return admin

    # Check if there is an active pending 2FA challenge for this admin/step-1 session
    now = datetime.now(timezone.utc)
    # db.scalar(...) fetches the single newest pending challenge (or None).
    pending_challenge = db.scalar(
        select(Admin2faChallenge)
        .where(
            Admin2faChallenge.admin_user_id == admin.id,
            Admin2faChallenge.status == "pending",
        )
        .order_by(Admin2faChallenge.created_at.desc())
    )

    # Tell the frontend to show the OTP verification screen.
    detail: dict[str, str] = {
        "code": "two_factor_required",
        "message": "Email two-factor verification is required before accessing the admin portal.",
        "email": admin.email,
    }
    # If an unexpired challenge exists, include its challenge_id so the UI can resume it.
    if pending_challenge is not None and as_utc(pending_challenge.expires_at) > now:
        detail["challenge_id"] = str(pending_challenge.id)

    raise HTTPException(
        status_code=status.HTTP_403_FORBIDDEN,
        detail=detail,
    )
