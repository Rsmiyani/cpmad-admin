# ==============================================================================
# FILE OVERVIEW: backend/app/core/security.py
# ==============================================================================
# Plain English: This file is the "passport/ID-card checker" for BakeBridge's
# Admin Dashboard. When an admin logs in via Supabase Auth, they receive a JWT
# (JSON Web Token — a digitally signed digital ID pass). Every time they call
# a protected backend endpoint, this file checks that the ID pass is real,
# hasn't expired, and was genuinely issued by our Supabase project.
#
# How it fits into BakeBridge:
#   Browser sends "Authorization: Bearer <JWT>"
#       --> deps.py calls verify_supabase_jwt() here
#       --> Checks signature (via HS256 secret OR JWKS ES256/RS256 public key)
#       --> Returns a clean AuthenticatedTokenPayload with user_id, email,
#           session_id, and amr_methods (proof of whether OTP 2FA was done).
#
# Viva Keywords Explained:
#   - JWT (JSON Web Token): A signed string with 3 parts: header.payload.signature.
#   - HS256: "Symmetric" signing — ONE shared secret key both signs & verifies.
#   - ES256 / RS256 / EdDSA: "Asymmetric" signing — Supabase signs with a private
#     key, and our backend verifies using the matching public key (safer!).
#   - JWKS (JSON Web Key Set): A public web page where Supabase posts its public keys.
#   - amr (Authentication Methods Reference): A list inside the JWT showing HOW
#     the user logged in (e.g., ["password"] vs ["password", "otp"]).
# ==============================================================================

# @dataclass auto-generates __init__, comparisons, etc. for simple data-holder classes.
from dataclasses import dataclass
# Any means "any data type".
from typing import Any
# UUID = Universally Unique Identifier (a 128-bit ID like "550e8400-e29b-41d4-a716-446655440000").
from uuid import UUID

# PyJWT library: decodes and cryptographically verifies JWT tokens.
import jwt
# HTTPException lets us stop a request and send back an HTTP error code (like 401 or 503).
from fastapi import HTTPException, status
# InvalidTokenError = base error for bad/tampered JWTs.
# PyJWKClient = helper that downloads & caches public keys from a JWKS URL.
from jwt import InvalidTokenError, PyJWKClient

# Import Settings type so we know which Supabase URL / secrets to verify against.
from app.core.config import Settings

# Cache dictionary mapping each JWKS URL -> its PyJWKClient instance.
# Avoids re-downloading Supabase's public keys on every single API request!
_jwks_clients: dict[str, PyJWKClient] = {}


# ------------------------------------------------------------------------------
# CLASS: AuthenticatedTokenPayload
# WHAT: A clean, locked ("frozen") container holding verified facts from a JWT.
# WHY:  Instead of passing around raw, messy dictionaries everywhere, this gives
#       the rest of our code strongly-typed, unchangeable fields after verification.
# INPUTS:  Created by verify_supabase_jwt() once the token passes all checks.
# OUTPUTS: Read-only object with user_id, email, jwt_role, exp, session_id,
#          amr_methods, and raw_claims.
# HOW:     @dataclass(frozen=True) means once created, nobody can accidentally
#          overwrite fields (like changing user_id).
# ------------------------------------------------------------------------------
@dataclass(frozen=True)
class AuthenticatedTokenPayload:
    user_id: UUID                  # Unique ID of the Supabase user (from JWT "sub" claim).
    email: str                     # Cleaned lowercase email address of the user.
    jwt_role: str                  # Role inside Supabase token (must be "authenticated").
    exp: int                       # Expiry timestamp (Unix seconds when token dies).
    session_id: UUID | None        # Unique ID of this login session (used to track 2FA & logout).
    amr_methods: tuple[str, ...]   # Login proofs used, e.g. ("password", "otp") — tuple is immutable.
    raw_claims: dict[str, Any]     # Full original decoded JWT payload dictionary.


# ------------------------------------------------------------------------------
# FUNCTION: _get_jwks_client
# WHAT: Returns a cached PyJWKClient that fetches Supabase's public signing keys.
# WHY:  Downloading keys over the internet on every request would be slow and
#       could hit rate limits. Caching keeps the keys in memory for cache_ttl seconds.
# INPUTS:
#   - jwks_url (str): The Supabase JWKS endpoint URL.
#   - cache_ttl (int): How many seconds to keep cached keys (e.g., 3600 = 1 hour).
# OUTPUTS:
#   - PyJWKClient: Reusable key-fetching client.
# HOW:
#   1. Look up jwks_url in the _jwks_clients cache dict.
#   2. If not found, create a new PyJWKClient with caching + 10s network timeout.
#   3. Store it in _jwks_clients and return it.
# ------------------------------------------------------------------------------
def _get_jwks_client(jwks_url: str, cache_ttl: int) -> PyJWKClient:
    client = _jwks_clients.get(jwks_url)
    if client is None:
        client = PyJWKClient(
            jwks_url,
            cache_jwk_set=True,   # Remember downloaded public keys in memory.
            lifespan=cache_ttl,   # Refresh keys after this many seconds.
            timeout=10,           # Give up if Supabase takes longer than 10 seconds to respond.
        )
        _jwks_clients[jwks_url] = client
    return client


# ------------------------------------------------------------------------------
# FUNCTION: _auth_exception
# WHAT: Builds a standard HTTP 401 Unauthorized error response.
# WHY:  Avoids copy-pasting the same HTTPException setup everywhere in this file
#       and keeps all auth errors in one consistent JSON format.
# INPUTS:
#   - code (str): Short machine-readable error code (e.g., "token_expired").
#   - message (str): Friendly human-readable message shown to the user.
# OUTPUTS:
#   - HTTPException: Ready to `raise` to stop the request with HTTP 401.
# HOW:     Attaches status 401, JSON detail dict, and the standard WWW-Authenticate header.
# ------------------------------------------------------------------------------
def _auth_exception(code: str, message: str) -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail={"code": code, "message": message},
        # Standard HTTP header telling browsers/clients that a Bearer token is expected.
        headers={"WWW-Authenticate": "Bearer"},
    )


# ------------------------------------------------------------------------------
# FUNCTION: verify_supabase_jwt
# WHAT: Cryptographically checks a Supabase JWT token and extracts user identity.
# WHY:  NEVER trust a user's claimed email/ID blindly! Anyone could fake a JSON
#       string. This function proves mathematically that Supabase signed it and
#       that it has not expired or been tampered with.
# INPUTS:
#   - token (str): The raw JWT string extracted from the "Authorization: Bearer ..." header.
#   - settings (Settings): App settings containing Supabase URL, audience, and secrets.
# OUTPUTS:
#   - AuthenticatedTokenPayload: Verified user ID, email, session ID, and amr methods.
#   - Raises HTTPException (401 / 500 / 503) if anything is missing, fake, or expired.
# HOW (step-by-step):
#   1. Reject blank tokens and make sure SUPABASE_URL is configured.
#   2. Peek at the token's unverified header ONLY to read which algorithm ("alg") was used.
#   3. If alg == HS256 -> verify using our shared secret (SUPABASE_JWT_SECRET).
#      If alg is ES256/ES384/RS256/RS384/EDDSA -> fetch public key via JWKS and verify.
#      Otherwise -> reject unsupported algorithm.
#   4. Catch errors specifically (expired -> 401, tampered -> 401, Supabase down -> 503).
#   5. Verify the token says role == "authenticated" and contains "sub" and "email".
#   6. Convert sub and session_id to UUID objects safely (try/except ValueError).
#   7. Parse "amr" claim to extract login methods (like "password", "otp").
#   8. Return the frozen AuthenticatedTokenPayload object.
# ------------------------------------------------------------------------------
def verify_supabase_jwt(token: str, settings: Settings) -> AuthenticatedTokenPayload:
    """Verify a Supabase Auth JWT using JWKS (ES256/RS256) or legacy HS256 secret."""
    # Step 1: Reject empty or whitespace-only tokens immediately.
    if not token or not token.strip():
        raise _auth_exception("missing_token", "Authentication token is missing.")

    # Server misconfiguration check: we can't verify the token's issuer without SUPABASE_URL.
    if not settings.supabase_url:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail={
                "code": "auth_not_configured",
                "message": "SUPABASE_URL is not configured on the backend.",
            },
        )

    # Step 2: Try reading the JWT header (NOT yet verified — never trust it for login!).
    # We only peek here to learn whether the token says it uses HS256 or ES256/RS256.
    try:
        unverified_header = jwt.get_unverified_header(token)
    except InvalidTokenError as exc:
        # "from exc" keeps the original error linked for debugging logs.
        raise _auth_exception("invalid_token", "Malformed authentication token.") from exc

    # Read algorithm name (e.g., "ES256" or "HS256") and normalize to UPPERCASE.
    alg = str(unverified_header.get("alg", "")).upper()
    # Expected issuer URL ("iss") — proves token came from OUR Supabase project.
    issuer = settings.supabase_issuer
    # Expected audience ("aud") — proves token was meant for authenticated app users.
    audience = settings.supabase_jwt_audience

    # Step 3: Verify the signature and required claims inside a try/except block.
    try:
        if alg == "HS256":
            # HS256 (symmetric): same secret string signs AND checks the token.
            # Requires SUPABASE_JWT_SECRET to be set on the backend.
            if not settings.supabase_jwt_secret:
                raise HTTPException(
                    status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                    detail={
                        "code": "auth_not_configured",
                        "message": "SUPABASE_JWT_SECRET is required to verify HS256 tokens.",
                    },
                )
            claims = jwt.decode(
                token,
                settings.supabase_jwt_secret,
                algorithms=["HS256"],  # Strictly allow ONLY HS256 (prevents algorithm-swap attacks).
                audience=audience,
                issuer=issuer,
                # Require that expiry, subject (user ID), audience, and issuer all exist.
                options={"require": ["exp", "sub", "aud", "iss"]},
            )
        elif alg in {"ES256", "ES384", "RS256", "RS384", "EDDSA"}:
            # Asymmetric algorithms (modern Supabase default: ES256/RS256/EdDSA).
            # Fetch Supabase's public key matching the token's "kid" (key ID) header.
            jwks_client = _get_jwks_client(
                settings.supabase_jwks_url,
                settings.jwks_cache_ttl_seconds,
            )
            signing_key = jwks_client.get_signing_key_from_jwt(token)
            claims = jwt.decode(
                token,
                signing_key.key,       # Verify using the public key (cannot forge tokens with it!).
                algorithms=[alg],
                audience=audience,
                issuer=issuer,
                options={"require": ["exp", "sub", "aud", "iss"]},
            )
        else:
            # Reject unknown/weak algorithms (like "none" which skips signing!).
            raise _auth_exception("invalid_token", f"Unsupported token algorithm: {alg}.")
    # Step 4: Turn technical library errors into clear HTTP responses.
    except jwt.ExpiredSignatureError as exc:
        # Token signature was real, but its "exp" time has already passed.
        raise _auth_exception("token_expired", "Your session has expired. Please sign in again.") from exc
    except InvalidTokenError as exc:
        # Catch-all for bad signature, wrong issuer, wrong audience, or missing required claim.
        raise _auth_exception("invalid_token", "Invalid authentication token.") from exc
    except jwt.PyJWKClientError as exc:
        # Could not reach Supabase's JWKS URL (temporary network outage -> HTTP 503).
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail={
                "code": "auth_provider_unavailable",
                "message": "Authentication verification service is temporarily unavailable. Please retry.",
            },
        ) from exc
    except HTTPException:
        # Re-raise our own HTTPExceptions (401/500) unchanged instead of masking them below.
        raise
    except Exception as exc:
        # Safety net for any other unexpected failure during token verification.
        raise _auth_exception("invalid_token", "Could not verify authentication token.") from exc

    # Step 5: Confirm the token actually belongs to a logged-in user (not an anonymous key).
    jwt_role = str(claims.get("role", ""))
    if jwt_role != "authenticated":
        raise _auth_exception("invalid_token", "Token does not represent an authenticated user session.")

    # "sub" (subject) is the user's ID; "email" is their email address.
    sub = claims.get("sub")
    email = claims.get("email")
    if not sub or not email:
        raise _auth_exception("invalid_token", "Token is missing required user identity claims.")

    # Step 6: Convert "sub" text into a real UUID object; reject if malformed.
    try:
        user_id = UUID(str(sub))
    except ValueError as exc:
        raise _auth_exception("invalid_token", "Token subject is not a valid UUID.") from exc

    # Parse optional "session_id" claim into a UUID (if missing or bad, leave it as None).
    session_id: UUID | None = None
    raw_session_id = claims.get("session_id")
    if raw_session_id:
        try:
            session_id = UUID(str(raw_session_id))
        except ValueError:
            session_id = None

    # Step 7: Extract "amr" (Authentication Methods Reference) list from the JWT.
    # Supabase stores entries either as dicts like {"method": "otp", "timestamp": ...}
    # or simple strings like "otp". We normalize everything to lowercase strings.
    # auth.py later checks `"otp" in token_payload.amr_methods` to confirm 2FA happened!
    amr_methods: list[str] = []
    raw_amr = claims.get("amr")
    if isinstance(raw_amr, list):
        for entry in raw_amr:
            if isinstance(entry, dict) and entry.get("method"):
                amr_methods.append(str(entry["method"]).lower())
            elif isinstance(entry, str):
                amr_methods.append(entry.lower())

    # Step 8: Return the verified, immutable payload object.
    return AuthenticatedTokenPayload(
        user_id=user_id,
        email=str(email).strip().lower(),  # Normalize email casing so comparisons always match.
        jwt_role=jwt_role,
        exp=int(claims["exp"]),
        session_id=session_id,
        amr_methods=tuple(amr_methods),    # tuple = unchangeable list.
        raw_claims=claims,
    )
