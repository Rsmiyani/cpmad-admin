# ==============================================================================
# FILE OVERVIEW: backend/app/api/v1/auth.py
# ==============================================================================
# Plain English: Implements the 5 authentication & 2FA endpoints for the
# BakeBridge Admin Dashboard:
#   1. POST /api/v1/auth/2fa/start      -> Creates a 10-min pending OTP challenge.
#   2. POST /api/v1/auth/2fa/complete   -> Confirms Email OTP ("otp" in JWT amr)
#                                          and marks this session_id as verified.
#   3. GET  /api/v1/auth/me             -> Returns currently logged-in admin profile.
#   4. POST /api/v1/auth/verify-session -> Checks session is valid & updates last login.
#   5. POST /api/v1/auth/logout         -> Revokes session & cancels pending challenges.
#
# How the 2-Step Login Works (Easy Viva Explanation!):
#   Step 1: Admin enters Email + Password on the frontend -> Supabase returns a JWT
#           containing amr=["password"].
#   Step 2: Frontend calls POST /2fa/start -> our backend saves a pending ticket
#           (valid 600s = 10 mins) in `admin_2fa_challenges`.
#   Step 3: Frontend asks Supabase to send a 6-digit OTP to the admin's email.
#           Admin enters the code -> Supabase issues a NEW JWT containing "otp" in amr!
#   Step 4: Frontend calls POST /2fa/complete -> our backend checks `"otp" in amr`,
#           marks the challenge "verified", and inserts session_id into
#           `admin_verified_sessions`. Now the admin can open the full dashboard!
# ==============================================================================

# datetime, timedelta (for +10 minutes), and timezone (UTC).
from datetime import datetime, timedelta, timezone

# APIRouter groups /auth endpoints; Depends runs security guards; HTTPException sends errors.
from fastapi import APIRouter, Depends, HTTPException, Request, status
# select builds modern SQLAlchemy 2.0 SELECT queries.
from sqlalchemy import select
# Session represents our per-request DB connection.
from sqlalchemy.orm import Session

# Reusable security helpers from deps.py.
from app.api.deps import (
    _record_audit_event,
    as_utc,
    get_authenticated_admin_record,
    get_current_admin,
)
# Type hint for the verified JWT data returned by Step 2 security check.
from app.core.security import AuthenticatedTokenPayload
# DB session generator dependency.
from app.db.session import get_db
# Database table models for 2FA challenges, admin users, and verified sessions.
from app.models.admin_user import Admin2faChallenge, AdminUser, AdminVerifiedSession
# Pydantic response/request JSON blueprints.
from app.schemas.auth import (
    AdminUserOut,
    LogoutResponse,
    TwoFactorCompleteRequest,
    TwoFactorStartResponse,
    VerifySessionResponse,
)

# All routes in this file start with "/auth" (combined with main.py prefix -> "/api/v1/auth/...").
# tags=["Authentication"] groups them together nicely inside Swagger /docs.
router = APIRouter(prefix="/auth", tags=["Authentication"])
# How long a 2FA challenge stays valid: 600 seconds = 10 minutes.
TWO_FACTOR_TTL_SECONDS = 600


# ------------------------------------------------------------------------------
# ENDPOINT: POST /api/v1/auth/2fa/start  ->  start_two_factor_challenge
# WHAT: Starts a new Email OTP 2FA challenge ticket after Step-1 password login.
# WHY:  Gives the backend a tracked, expiring 10-minute window for the admin to
#       verify their email OTP code. Also cancels any older pending tickets.
# INPUTS:
#   - request (Request): Used to record IP & User-Agent in audit log.
#   - auth_ctx (Depends(get_authenticated_admin_record)): Requires Step-1 password
#     JWT + active admin_users row (does NOT require completed 2FA yet!).
#   - db (Depends(get_db)): Database session.
# OUTPUTS:
#   - TwoFactorStartResponse: { challenge_id, email, expires_in_seconds: 600 }.
# HOW (step-by-step):
#   1. Find all old "pending" challenges for this admin and mark them "cancelled".
#   2. Compute expires_at = now (UTC) + 600 seconds.
#   3. Insert a fresh Admin2faChallenge row, commit, and refresh to load its generated ID.
#   4. Write an audit log entry ("2fa_challenge_started").
#   5. Return the new challenge_id and expiry info.
# ------------------------------------------------------------------------------
# response_model=TwoFactorStartResponse tells FastAPI to validate & shape the output JSON.
@router.post("/2fa/start", response_model=TwoFactorStartResponse)
def start_two_factor_challenge(
    request: Request,
    auth_ctx: tuple[AdminUser, AuthenticatedTokenPayload] = Depends(get_authenticated_admin_record),
    db: Session = Depends(get_db),
) -> TwoFactorStartResponse:
    """Create a pending 2FA challenge after Step-1 password login succeeds."""
    admin, token_payload = auth_ctx

    # Expire/cancel any older pending challenges for this admin
    # db.scalars(...).all() fetches a Python list of matching Admin2faChallenge objects.
    existing_pending = db.scalars(
        select(Admin2faChallenge).where(
            Admin2faChallenge.admin_user_id == admin.id,
            Admin2faChallenge.status == "pending",
        )
    ).all()
    # Mark every stale challenge as cancelled so only ONE ticket is active at a time.
    for ch in existing_pending:
        ch.status = "cancelled"
        db.add(ch)

    # Calculate expiry timestamp: 10 minutes from right now in UTC.
    expires_at = datetime.now(timezone.utc) + timedelta(seconds=TWO_FACTOR_TTL_SECONDS)
    challenge = Admin2faChallenge(
        admin_user_id=admin.id,
        step1_session_id=token_payload.session_id,
        status="pending",
        expires_at=expires_at,
    )
    # Save the new challenge (plus the cancelled old ones) in one database transaction.
    db.add(challenge)
    db.commit()
    # db.refresh() reloads server-generated defaults/UUID fields from the DB onto `challenge`.
    db.refresh(challenge)

    # Record this security event in `admin_audit_logs`.
    _record_audit_event(
        db,
        event_type="2fa_challenge_started",
        request=request,
        admin_user_id=admin.id,
        email=admin.email,
        details=f"2FA challenge {challenge.id} initiated.",
    )

    return TwoFactorStartResponse(
        challenge_id=challenge.id,
        email=admin.email,
        expires_in_seconds=TWO_FACTOR_TTL_SECONDS,
    )


# ------------------------------------------------------------------------------
# ENDPOINT: POST /api/v1/auth/2fa/complete  ->  complete_two_factor_challenge
# WHAT: Finishes Email OTP 2FA and registers the current session_id as verified.
# WHY:  Without this proof check, someone could skip the OTP screen and call
#       /2fa/complete with only a password token. Checking `"otp" in amr_methods`
#       proves Supabase actually verified the 6-digit email code!
# INPUTS:
#   - payload (TwoFactorCompleteRequest): JSON body with `{ "challenge_id": UUID }`.
#   - request (Request): Used for audit logging.
#   - auth_ctx (Depends(get_authenticated_admin_record)): Valid JWT + active admin.
#   - db (Depends(get_db)): Database session.
# OUTPUTS:
#   - VerifySessionResponse: { verified: True, admin: AdminUserOut }.
#   - Raises 401 if session_id missing; 403 if OTP not in amr; 400 if challenge bad/expired.
# HOW (step-by-step):
#   1. Confirm JWT contains a session_id.
#   2. Confirm "otp" appears in token_payload.amr_methods (proof of OTP verification).
#   3. Load challenge from DB and confirm it belongs to this admin.
#   4. Confirm challenge status is still "pending" and hasn't expired (as_utc check).
#   5. Mark challenge as "verified", create/update AdminVerifiedSession for session_id.
#   6. Update admin.last_login_at, commit, refresh, and write "login_verified" audit log.
#   7. Return { verified: True, admin: ... }.
# ------------------------------------------------------------------------------
@router.post("/2fa/complete", response_model=VerifySessionResponse)
def complete_two_factor_challenge(
    payload: TwoFactorCompleteRequest,
    request: Request,
    auth_ctx: tuple[AdminUser, AuthenticatedTokenPayload] = Depends(get_authenticated_admin_record),
    db: Session = Depends(get_db),
) -> VerifySessionResponse:
    """Complete Email OTP 2FA and mark the current Supabase session_id as verified."""
    admin, token_payload = auth_ctx

    # Guard 1: Need a session_id UUID to record this verified session.
    if token_payload.session_id is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail={
                "code": "invalid_session",
                "message": "Authentication session identifier is missing.",
            },
        )

    # Guard 2: CRITICAL 2FA CHECK — "amr" (Authentication Methods Reference) inside
    # the Supabase-signed JWT proves which login methods were completed.
    # If "otp" is missing, the admin only did Step 1 (password) and didn't verify the code!
    if "otp" not in token_payload.amr_methods:
        _record_audit_event(
            db,
            event_type="2fa_rejected",
            request=request,
            admin_user_id=admin.id,
            email=admin.email,
            details=f"Token amr={list(token_payload.amr_methods)} lacks otp verification.",
        )
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={
                "code": "otp_verification_required",
                "message": "Please verify the 6-digit email code before completing login.",
            },
        )

    # Guard 3: Challenge must exist AND belong to the exact same admin calling this endpoint.
    challenge = db.get(Admin2faChallenge, payload.challenge_id)
    if challenge is None or challenge.admin_user_id != admin.id:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail={
                "code": "invalid_2fa_challenge",
                "message": "Two-factor verification challenge not found. Please sign in again.",
            },
        )

    # Guard 4: Challenge must still be "pending" (cannot reuse an already-used or cancelled ticket!).
    now = datetime.now(timezone.utc)
    if challenge.status != "pending":
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail={
                "code": "invalid_2fa_challenge",
                "message": "This verification challenge is no longer active. Please sign in again.",
            },
        )

    # Guard 5: Reject if current time is past expires_at (as_utc prevents SQLite naive-time crash).
    if as_utc(challenge.expires_at) <= now:
        challenge.status = "expired"
        db.add(challenge)
        db.commit()
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail={
                "code": "two_factor_expired",
                "message": "Your verification session expired. Please sign in again.",
            },
        )

    # All guards passed! Mark this 2FA challenge ticket as completed.
    challenge.status = "verified"
    challenge.verified_at = now
    db.add(challenge)

    # Register (or reactivate) this Supabase session_id inside `admin_verified_sessions`.
    # From now on, get_current_admin() will allow this session through!
    verified_session = db.get(AdminVerifiedSession, token_payload.session_id)
    if verified_session is None:
        verified_session = AdminVerifiedSession(
            session_id=token_payload.session_id,
            admin_user_id=admin.id,
            challenge_id=challenge.id,
            verified_at=now,
        )
    else:
        verified_session.challenge_id = challenge.id
        verified_session.verified_at = now
        verified_session.revoked_at = None
    db.add(verified_session)

    # Update the admin's last login timestamp and save everything atomically.
    admin.last_login_at = now
    db.add(admin)
    db.commit()
    db.refresh(admin)

    _record_audit_event(
        db,
        event_type="login_verified",
        request=request,
        admin_user_id=admin.id,
        email=admin.email,
        details=f"2FA OTP verified for session {token_payload.session_id}.",
    )

    # Convert SQLAlchemy AdminUser -> Pydantic AdminUserOut schema for safe JSON output.
    return VerifySessionResponse(verified=True, admin=AdminUserOut.model_validate(admin))


# ------------------------------------------------------------------------------
# ENDPOINT: GET /api/v1/auth/me  ->  get_me
# WHAT: Returns the profile of the currently logged-in, 2FA-verified admin.
# WHY:  The frontend calls this when loading/refreshing the dashboard to display
#       the admin's name, email, and role.
# INPUTS:
#   - admin (Depends(get_current_admin)): Requires FULL Step-3 verification (JWT + DB + 2FA).
# OUTPUTS:
#   - AdminUserOut JSON (FastAPI automatically converts the returned AdminUser ORM object).
# HOW:     Simply returns `admin`; all security checks already happened inside Depends()!
# ------------------------------------------------------------------------------
@router.get("/me", response_model=AdminUserOut)
def get_me(admin: AdminUser = Depends(get_current_admin)) -> AdminUser:
    """Return the currently authenticated & 2FA-verified BakeBridge administrator."""
    return admin


# ------------------------------------------------------------------------------
# ENDPOINT: POST /api/v1/auth/verify-session  ->  verify_session
# WHAT: Confirms an existing browser session is still fully verified & refreshes last_login_at.
# WHY:  Used when reopening the Admin Dashboard tab to confirm the session hasn't
#       been revoked or expired before showing sensitive pages.
# INPUTS:
#   - request (Request), admin (Depends(get_current_admin)), db (Depends(get_db)).
# OUTPUTS:
#   - VerifySessionResponse: { verified: True, admin: AdminUserOut }.
# HOW:
#   1. Security already checked by get_current_admin.
#   2. Stamp current UTC time onto admin.last_login_at and commit.
#   3. Record "login_verified" in audit log and return response.
# ------------------------------------------------------------------------------
@router.post("/verify-session", response_model=VerifySessionResponse)
def verify_session(
    request: Request,
    admin: AdminUser = Depends(get_current_admin),
    db: Session = Depends(get_db),
) -> VerifySessionResponse:
    """Verify an already 2FA-verified Supabase session and refresh last login timestamp."""
    admin.last_login_at = datetime.now(timezone.utc)
    db.add(admin)
    db.commit()
    db.refresh(admin)

    _record_audit_event(
        db,
        event_type="login_verified",
        request=request,
        admin_user_id=admin.id,
        email=admin.email,
        details="Administrator session verified.",
    )
    return VerifySessionResponse(verified=True, admin=AdminUserOut.model_validate(admin))


# ------------------------------------------------------------------------------
# ENDPOINT: POST /api/v1/auth/logout  ->  logout
# WHAT: Signs the admin out on the server side by revoking their session_id and
#       cancelling any pending 2FA challenges created during that session.
# WHY:  Even if a stolen JWT hasn't expired yet, stamping `revoked_at` ensures
#       get_current_admin() immediately rejects it on every future request!
#       (Uses Step-2 dependency so admins stuck on the OTP screen can also log out.)
# INPUTS:
#   - request (Request), auth_ctx (Depends(get_authenticated_admin_record)), db (Depends(get_db)).
# OUTPUTS:
#   - LogoutResponse: { status: "logged_out" }.
# HOW (step-by-step):
#   1. If JWT has a session_id, look up AdminVerifiedSession and set revoked_at = now.
#   2. Cancel any pending Admin2faChallenge tied to this step1_session_id.
#   3. Commit changes, write a "logout" audit log entry, and return {"status": "logged_out"}.
# ------------------------------------------------------------------------------
@router.post("/logout", response_model=LogoutResponse)
def logout(
    request: Request,
    auth_ctx: tuple[AdminUser, AuthenticatedTokenPayload] = Depends(get_authenticated_admin_record),
    db: Session = Depends(get_db),
) -> LogoutResponse:
    """Revoke the verified session and cancel any pending 2FA challenges."""
    admin, token_payload = auth_ctx
    now = datetime.now(timezone.utc)

    if token_payload.session_id is not None:
        # Step 1: Stamp revoked_at so this JWT session can never access the dashboard again.
        verified_session = db.get(AdminVerifiedSession, token_payload.session_id)
        if verified_session is not None and verified_session.revoked_at is None:
            verified_session.revoked_at = now
            db.add(verified_session)

        # Step 2: Clean up any unfinished 2FA challenge linked to this login session.
        pending_for_session = db.scalars(
            select(Admin2faChallenge).where(
                Admin2faChallenge.admin_user_id == admin.id,
                Admin2faChallenge.step1_session_id == token_payload.session_id,
                Admin2faChallenge.status == "pending",
            )
        ).all()
        for ch in pending_for_session:
            ch.status = "cancelled"
            db.add(ch)

        db.commit()

    # Step 3: Record logout event in audit diary.
    _record_audit_event(
        db,
        event_type="logout",
        request=request,
        admin_user_id=admin.id,
        email=admin.email,
        details="Administrator signed out.",
    )
    return LogoutResponse(status="logged_out")
