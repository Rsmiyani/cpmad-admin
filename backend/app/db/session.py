# ==============================================================================
# FILE OVERVIEW: backend/app/db/session.py
# ==============================================================================
# Plain English: This file manages the connection between our Python backend and
# the database (PostgreSQL on Supabase, or SQLite during local tests).
#
# How it fits into BakeBridge:
#   Every feature that reads or saves data (admins, cakes, orders, WhatsApp
#   messages, audit logs) borrows a temporary database "session" from get_db().
#
# Analogy:
#   - Engine (_engine): The main water pipe / highway to the database server.
#   - Session (_session_factory / db): A single customer's open desk/notepad
#     where they read and write changes, then close it when finished.
#   - Base: The master blueprint parent class that all database table models inherit from.
# ==============================================================================

# Generator is a type hint for a function that "yields" (temporarily lends) a value
# and later runs cleanup code after the caller is done using it.
from collections.abc import Generator

# create_engine builds the low-level connection pool to the database.
from sqlalchemy import create_engine
# DeclarativeBase = parent class for defining database tables as Python classes.
# Session = represents one database conversation (read/write/commit/rollback).
# sessionmaker = a factory function that produces new Session objects on demand.
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker

# Import get_settings so we can read DATABASE_URL from .env / environment variables.
from app.core.config import get_settings


# ------------------------------------------------------------------------------
# CLASS: Base
# WHAT: The common parent class for every SQLAlchemy database table model in BakeBridge.
# WHY:  When AdminUser, Product, Order, etc. inherit from Base, SQLAlchemy keeps
#       track of all tables and their columns in one central registry.
# INPUTS:  None (it is just an empty base blueprint).
# OUTPUTS: A base class used as `class Order(Base): ...` across app/models/.
# HOW:     Inherits SQLAlchemy's built-in DeclarativeBase behavior with no extra code.
# ------------------------------------------------------------------------------
class Base(DeclarativeBase):
    """Base SQLAlchemy declarative class."""


# Module-level cache variables (starting empty as None).
# Leading underscore "_" is a Python convention meaning "private/internal helper".
# We create the engine and session factory lazily (only when first needed), not at import time.
_engine = None
_session_factory = None


# ------------------------------------------------------------------------------
# FUNCTION: get_engine
# WHAT: Creates (once) and returns the shared SQLAlchemy database engine.
# WHY:  Creating a brand-new database connection pool on every request would be
#       very slow. Reusing one global engine is fast and efficient ("singleton" style).
# INPUTS:  None (reads DATABASE_URL from Settings).
# OUTPUTS: SQLAlchemy Engine object connected to PostgreSQL or SQLite.
# HOW (step-by-step):
#   1. Check if _engine was already created; if yes, skip setup and return it.
#   2. Load settings and crash loudly with RuntimeError if DATABASE_URL is missing.
#   3. If using SQLite (often in tests), add check_same_thread=False so FastAPI
#      threads can share the test DB safely.
#   4. Build the engine with pool_pre_ping=True (auto-checks dead connections).
#   5. Save it in _engine and return it.
# ------------------------------------------------------------------------------
def get_engine():
    # "global _engine" lets this function update the module-level _engine variable
    # instead of creating a temporary local variable inside the function.
    global _engine
    # Only build the engine the very first time (when _engine is still None).
    if _engine is None:
        settings = get_settings()
        # Fail fast with a clear error message if DATABASE_URL was forgotten in .env.
        if not settings.database_url:
            raise RuntimeError("DATABASE_URL is not configured.")
        # Extra driver-specific connection options (empty dict for PostgreSQL).
        connect_args = {}
        # SQLite normally blocks sharing one connection across multiple threads.
        # FastAPI handles requests on worker threads, so we disable that restriction for SQLite.
        if settings.database_url.startswith("sqlite"):
            connect_args = {"check_same_thread": False}
        # Build the engine (connection pool manager).
        _engine = create_engine(
            settings.database_url,
            # pool_pre_ping=True sends a quick "ping" before reusing an old connection.
            # If the cloud DB dropped an idle connection, SQLAlchemy reconnects automatically.
            pool_pre_ping=True,
            connect_args=connect_args,
        )
    return _engine


# ------------------------------------------------------------------------------
# FUNCTION: get_session_factory
# WHAT: Creates (once) and returns a sessionmaker ("Session factory").
# WHY:  Every API request needs its own isolated Session (notepad) so two users'
#       unfinished changes don't mix together. This factory stamps out fresh ones.
# INPUTS:  None.
# OUTPUTS: A callable sessionmaker (often named SessionLocal) bound to our engine.
# HOW:
#   1. If _session_factory is not built yet, create it bound to get_engine().
#   2. Set safe transaction flags (manual commit, manual flush, keep objects readable).
#   3. Return the cached factory.
# ------------------------------------------------------------------------------
def get_session_factory():
    global _session_factory
    if _session_factory is None:
        _session_factory = sessionmaker(
            # Connect every new session to our shared database engine.
            bind=get_engine(),
            # autocommit=False: Changes are NOT permanently saved until we call db.commit().
            # (Prevents half-finished updates if an error happens midway!)
            autocommit=False,
            # autoflush=False: Don't secretly send partial SQL queries before we ask.
            autoflush=False,
            # expire_on_commit=False: Keep Python object fields readable even after db.commit(),
            # so returning the object to FastAPI doesn't trigger extra DB queries or errors.
            expire_on_commit=False,
        )
    return _session_factory


# ------------------------------------------------------------------------------
# FUNCTION: reset_db_engine
# WHAT: Safely shuts down and clears the cached database engine and session factory.
# WHY:  During automated tests, we may switch DATABASE_URL from one test DB to
#       another. Without resetting, Python would keep using the old cached engine.
# INPUTS:  None.
# OUTPUTS: None (modifies global cache variables back to None).
# HOW:
#   1. If an engine exists, call .dispose() to cleanly close all pooled connections.
#   2. Set both global caches back to None so the next call rebuilds them fresh.
# ------------------------------------------------------------------------------
def reset_db_engine() -> None:
    """Reset cached engine/session factory (useful for tests)."""
    global _engine, _session_factory
    if _engine is not None:
        # Close all open TCP connections cleanly to avoid memory/connection leaks.
        _engine.dispose()
    _engine = None
    _session_factory = None


# ------------------------------------------------------------------------------
# FUNCTION: get_db
# WHAT: FastAPI dependency that lends one database Session to an endpoint and
#       guarantees it is closed when the request finishes.
# WHY:  If developers forget to close DB sessions, the database runs out of
#       connections and crashes. Using try / yield / finally makes closing automatic.
# INPUTS:  None (called automatically by FastAPI via `db: Session = Depends(get_db)`).
# OUTPUTS: Yields a live SQLAlchemy Session for the duration of one HTTP request.
# HOW (step-by-step):
#   1. Get the session factory and open a fresh Session named "db".
#   2. "yield db" pauses this function and hands "db" to the API endpoint.
#   3. After the endpoint returns (OR even if it crashes with an error!), the
#      "finally" block ALWAYS runs and calls db.close() to return the connection.
# ------------------------------------------------------------------------------
def get_db() -> Generator[Session, None, None]:
    # Get the factory that creates new sessions.
    SessionLocal = get_session_factory()
    # Open one fresh session for this specific HTTP request.
    db = SessionLocal()
    try:
        # Pause here and hand "db" to FastAPI so the endpoint can query/save data.
        yield db
    finally:
        # Guaranteed cleanup: runs whether the request succeeded or threw an error!
        # Analogy: Always hanging up the phone call after you finish talking.
        db.close()
