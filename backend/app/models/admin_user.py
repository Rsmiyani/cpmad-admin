# ==============================================================================
# FILE OVERVIEW: backend/app/models/admin_user.py
# ==============================================================================
# Plain English: Defines the 4 database tables that power Admin Login, Email
# OTP 2FA (Two-Factor Authentication), Session Tracking, and Security Audit Logs.
#
# How it fits into BakeBridge:
#   - AdminUser: Who is allowed to log into the Admin Dashboard?
#   - Admin2faChallenge: Temporary ticket waiting for the admin to enter their 6-digit OTP.
#   - AdminVerifiedSession: List of login sessions that finished 2FA (and weren't logged out).
#   - AdminAuditLog: Permanent security diary ("who logged in / failed / logged out, when, from what IP").
#
# Viva Keywords Explained:
#   - ORM (Object-Relational Mapping): Lets us define SQL database tables as normal
#     Python classes instead of writing raw CREATE TABLE SQL everywhere.
#   - UUID: Universally Unique Identifier — a long random ID (like a fingerprint)
#     that cannot be guessed like 1, 2, 3. Great for security tables!
#   - ForeignKey: A column that links one table's row to another table's primary key
#     (like a student's roll number pointing to the master student table).
#   - ondelete="CASCADE": If the parent AdminUser is deleted, automatically delete
#     their child rows too so no "orphan" rows remain.
#   - ondelete="SET NULL": If the parent is deleted, keep the log/session row for
#     history, just blank out the link (set it to NULL).
#   - relationship(): A Python shortcut so you can write admin.audit_logs instead
#     of manually writing a SQL JOIN query.
#   - Mapped[...] / mapped_column(...): Modern SQLAlchemy 2.0 style for typing columns.
# ==============================================================================

# datetime represents date + time values (like when an admin logged in).
from datetime import datetime
# UUID = 128-bit unique ID type; uuid4 = function that generates a brand-new random UUID.
from uuid import UUID, uuid4

# SQLAlchemy column data types and helpers:
# Boolean (True/False), DateTime (timestamp), ForeignKey (link to another table),
# String (short text with max length), Text (long unlimited text),
# Uuid (UUID column), func (lets us use database functions like SQL NOW()).
from sqlalchemy import Boolean, DateTime, ForeignKey, String, Text, Uuid, func
# Mapped = type hint for a table column/relation; mapped_column = defines column rules;
# relationship = links Python model objects together.
from sqlalchemy.orm import Mapped, mapped_column, relationship

# Import our shared Base parent class from session.py so SQLAlchemy tracks these tables.
from app.db.session import Base


# ------------------------------------------------------------------------------
# CLASS (TABLE): AdminUser  ->  database table "admin_users"
# WHAT: Stores every authorized BakeBridge administrator account.
# WHY:  Even if someone has a valid Supabase account, they can ONLY access the
#       Admin Dashboard if their ID also exists in this table with is_active=True.
# INPUTS:  Columns populated when provisioning an admin (id matches Supabase auth.users.id).
# OUTPUTS: SQLAlchemy model representing one row in the "admin_users" table.
# HOW:     Each class attribute is one database column; relationships link to
#          the admin's audit logs, 2FA challenges, and verified sessions.
# ------------------------------------------------------------------------------
class AdminUser(Base):
    """Authorized BakeBridge administrator linked to Supabase auth.users.id."""

    # Actual table name inside PostgreSQL / SQLite.
    __tablename__ = "admin_users"

    # Primary key = unique ID for each admin row. Matches Supabase's user UUID.
    # as_uuid=True tells SQLAlchemy to give us Python UUID objects instead of raw strings.
    id: Mapped[UUID] = mapped_column(Uuid(as_uuid=True), primary_key=True)
    # unique=True prevents duplicate emails; index=True speeds up searches by email;
    # nullable=False means this column cannot be left empty (SQL NOT NULL).
    email: Mapped[str] = mapped_column(String(320), unique=True, index=True, nullable=False)
    full_name: Mapped[str] = mapped_column(String(120), nullable=False)
    # Role permission level (e.g., "admin" or "super_admin"). Defaults to "admin".
    role: Mapped[str] = mapped_column(String(32), nullable=False, default="admin")
    # Quick "kill switch": setting is_active=False immediately blocks this admin from logging in.
    is_active: Mapped[bool] = mapped_column(Boolean, nullable=False, default=True)
    # datetime | None + nullable=True means this can be empty (before their very first login).
    # timezone=True stores timezone-aware UTC timestamps (avoids AM/PM timezone bugs).
    last_login_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    # server_default=func.now() asks the DATABASE server itself to stamp the creation time.
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        nullable=False,
    )
    # onupdate=func.now() automatically refreshes updated_at whenever this row is modified.
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        onupdate=func.now(),
        nullable=False,
    )

    # Relationships (NOT real columns in SQL — convenient Python links to child tables).
    # back_populates keeps both sides synced; cascade="all, delete-orphan" deletes child
    # records automatically if the parent AdminUser is deleted or detached.
    audit_logs: Mapped[list["AdminAuditLog"]] = relationship(
        back_populates="admin_user",
        cascade="all, delete-orphan",
    )
    two_factor_challenges: Mapped[list["Admin2faChallenge"]] = relationship(
        back_populates="admin_user",
        cascade="all, delete-orphan",
    )
    verified_sessions: Mapped[list["AdminVerifiedSession"]] = relationship(
        back_populates="admin_user",
        cascade="all, delete-orphan",
    )


# ------------------------------------------------------------------------------
# CLASS (TABLE): Admin2faChallenge  ->  database table "admin_2fa_challenges"
# WHAT: Tracks a single Email OTP 2FA attempt started right after password login.
# WHY:  After entering the right password (Step 1), the admin is NOT fully logged
#       in yet. This table creates a short-lived "pending" ticket (valid 10 mins)
#       that gets marked "verified" only after the 6-digit email OTP succeeds.
# INPUTS:  admin_user_id, step1_session_id, status, expires_at.
# OUTPUTS: SQLAlchemy row representing one 2FA ticket.
# HOW:     default=uuid4 automatically creates a fresh random UUID for each challenge.
# ------------------------------------------------------------------------------
class Admin2faChallenge(Base):
    """Pending or completed 2FA challenge created after Step-1 password login."""

    __tablename__ = "admin_2fa_challenges"

    # Unique ticket ID generated automatically by Python calling uuid4() on insert.
    id: Mapped[UUID] = mapped_column(Uuid(as_uuid=True), primary_key=True, default=uuid4)
    # ForeignKey links to admin_users.id. ondelete="CASCADE" deletes challenges if admin is deleted.
    admin_user_id: Mapped[UUID] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("admin_users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    # Optional UUID of the Step-1 password session so logout can cancel its pending ticket.
    step1_session_id: Mapped[UUID | None] = mapped_column(Uuid(as_uuid=True), nullable=True)
    # Ticket lifecycle: "pending" -> "verified", "expired", or "cancelled".
    status: Mapped[str] = mapped_column(String(24), nullable=False, default="pending")
    # Exact UTC time when this 2FA ticket stops being valid.
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)
    # Timestamp when OTP succeeded (empty/None until verified).
    verified_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        nullable=False,
    )

    # Link back to the owning AdminUser object (matches AdminUser.two_factor_challenges).
    admin_user: Mapped[AdminUser] = relationship(back_populates="two_factor_challenges")


# ------------------------------------------------------------------------------
# CLASS (TABLE): AdminVerifiedSession  ->  database table "admin_verified_sessions"
# WHAT: Server-side allow-list of Supabase session IDs that completed Email OTP 2FA.
# WHY:  JWTs are stateless — once issued, a server normally forgets them. By storing
#       verified session_ids in our DB, we can (a) prove 2FA was completed and
#       (b) instantly revoke a session on logout by stamping revoked_at!
# INPUTS:  session_id (from Supabase JWT), admin_user_id, optional challenge_id.
# OUTPUTS: SQLAlchemy row proving a login session is 2FA-verified (or revoked).
# HOW:     Every protected route checks that the JWT's session_id exists here AND
#          has revoked_at == None.
# ------------------------------------------------------------------------------
class AdminVerifiedSession(Base):
    """Server-side registry of Supabase session_ids that completed Email OTP 2FA."""

    __tablename__ = "admin_verified_sessions"

    # Primary key is the Supabase JWT's own session_id UUID (one row per login session).
    session_id: Mapped[UUID] = mapped_column(Uuid(as_uuid=True), primary_key=True)
    # Which admin owns this session. If the admin is deleted, wipe their sessions too.
    admin_user_id: Mapped[UUID] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("admin_users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    # Optional link to the 2FA challenge that unlocked this session.
    # ondelete="SET NULL" keeps the session record even if old challenge rows are cleaned up.
    challenge_id: Mapped[UUID | None] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("admin_2fa_challenges.id", ondelete="SET NULL"),
        nullable=True,
    )
    verified_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        nullable=False,
    )
    # Empty (None) while logged in. Stamped with logout time when admin clicks Sign Out.
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)

    # Link back to the owning AdminUser object.
    admin_user: Mapped[AdminUser] = relationship(back_populates="verified_sessions")


# ------------------------------------------------------------------------------
# CLASS (TABLE): AdminAuditLog  ->  database table "admin_audit_logs"
# WHAT: Permanent security log of admin auth events (login, 2FA start, rejected, logout).
# WHY:  Essential for security debugging and accountability — if someone tries to
#       break in or an admin asks "when did I log in?", we have the exact record.
# INPUTS:  event_type, ip_address, user_agent, optional admin_user_id/email/details.
# OUTPUTS: Append-only SQLAlchemy row recording one security event.
# HOW:     Written by _record_audit_event() in deps.py whenever auth events happen.
# ------------------------------------------------------------------------------
class AdminAuditLog(Base):
    """Audit trail for administrator authentication and authorization events."""

    __tablename__ = "admin_audit_logs"

    id: Mapped[UUID] = mapped_column(Uuid(as_uuid=True), primary_key=True, default=uuid4)
    # Nullable because an unauthorized stranger (not in admin_users) might trigger "access_denied"!
    # ondelete="SET NULL" preserves history even if an admin account is later deleted.
    admin_user_id: Mapped[UUID | None] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("admin_users.id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )
    email: Mapped[str | None] = mapped_column(String(320), nullable=True, index=True)
    # Short label like "login_verified", "2fa_challenge_started", "access_denied", "logout".
    event_type: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    # Client's IP address (supports IPv4 & longer IPv6 strings up to 64 chars).
    ip_address: Mapped[str | None] = mapped_column(String(64), nullable=True)
    # Browser/device description sent by the HTTP User-Agent header.
    user_agent: Mapped[str | None] = mapped_column(String(512), nullable=True)
    # Extra human-readable explanation stored as unlimited-length Text.
    details: Mapped[str | None] = mapped_column(Text, nullable=True)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        nullable=False,
    )

    # Optional link back to the AdminUser (None if the event came from an unknown email).
    admin_user: Mapped[AdminUser | None] = relationship(back_populates="audit_logs")
