from dataclasses import dataclass
from typing import Any
from uuid import UUID

import jwt
from fastapi import HTTPException, status
from jwt import InvalidTokenError, PyJWKClient

from app.core.config import Settings

_jwks_clients: dict[str, PyJWKClient] = {}


@dataclass(frozen=True)
class AuthenticatedTokenPayload:
    user_id: UUID
    email: str
    jwt_role: str
    exp: int
    session_id: UUID | None
    amr_methods: tuple[str, ...]
    raw_claims: dict[str, Any]


def _get_jwks_client(jwks_url: str, cache_ttl: int) -> PyJWKClient:
    client = _jwks_clients.get(jwks_url)
    if client is None:
        client = PyJWKClient(
            jwks_url,
            cache_jwk_set=True,
            lifespan=cache_ttl,
            timeout=10,
        )
        _jwks_clients[jwks_url] = client
    return client


def _auth_exception(code: str, message: str) -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail={"code": code, "message": message},
        headers={"WWW-Authenticate": "Bearer"},
    )


def verify_supabase_jwt(token: str, settings: Settings) -> AuthenticatedTokenPayload:
    """Verify a Supabase Auth JWT using JWKS (ES256/RS256) or legacy HS256 secret."""
    if not token or not token.strip():
        raise _auth_exception("missing_token", "Authentication token is missing.")

    if not settings.supabase_url:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail={
                "code": "auth_not_configured",
                "message": "SUPABASE_URL is not configured on the backend.",
            },
        )

    try:
        unverified_header = jwt.get_unverified_header(token)
    except InvalidTokenError as exc:
        raise _auth_exception("invalid_token", "Malformed authentication token.") from exc

    alg = str(unverified_header.get("alg", "")).upper()
    issuer = settings.supabase_issuer
    audience = settings.supabase_jwt_audience

    try:
        if alg == "HS256":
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
                algorithms=["HS256"],
                audience=audience,
                issuer=issuer,
                options={"require": ["exp", "sub", "aud", "iss"]},
            )
        elif alg in {"ES256", "ES384", "RS256", "RS384", "EDDSA"}:
            jwks_client = _get_jwks_client(
                settings.supabase_jwks_url,
                settings.jwks_cache_ttl_seconds,
            )
            signing_key = jwks_client.get_signing_key_from_jwt(token)
            claims = jwt.decode(
                token,
                signing_key.key,
                algorithms=[alg],
                audience=audience,
                issuer=issuer,
                options={"require": ["exp", "sub", "aud", "iss"]},
            )
        else:
            raise _auth_exception("invalid_token", f"Unsupported token algorithm: {alg}.")
    except jwt.ExpiredSignatureError as exc:
        raise _auth_exception("token_expired", "Your session has expired. Please sign in again.") from exc
    except InvalidTokenError as exc:
        raise _auth_exception("invalid_token", "Invalid authentication token.") from exc
    except jwt.PyJWKClientError as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail={
                "code": "auth_provider_unavailable",
                "message": "Authentication verification service is temporarily unavailable. Please retry.",
            },
        ) from exc
    except HTTPException:
        raise
    except Exception as exc:
        raise _auth_exception("invalid_token", "Could not verify authentication token.") from exc

    jwt_role = str(claims.get("role", ""))
    if jwt_role != "authenticated":
        raise _auth_exception("invalid_token", "Token does not represent an authenticated user session.")

    sub = claims.get("sub")
    email = claims.get("email")
    if not sub or not email:
        raise _auth_exception("invalid_token", "Token is missing required user identity claims.")

    try:
        user_id = UUID(str(sub))
    except ValueError as exc:
        raise _auth_exception("invalid_token", "Token subject is not a valid UUID.") from exc

    session_id: UUID | None = None
    raw_session_id = claims.get("session_id")
    if raw_session_id:
        try:
            session_id = UUID(str(raw_session_id))
        except ValueError:
            session_id = None

    amr_methods: list[str] = []
    raw_amr = claims.get("amr")
    if isinstance(raw_amr, list):
        for entry in raw_amr:
            if isinstance(entry, dict) and entry.get("method"):
                amr_methods.append(str(entry["method"]).lower())
            elif isinstance(entry, str):
                amr_methods.append(entry.lower())

    return AuthenticatedTokenPayload(
        user_id=user_id,
        email=str(email).strip().lower(),
        jwt_role=jwt_role,
        exp=int(claims["exp"]),
        session_id=session_id,
        amr_methods=tuple(amr_methods),
        raw_claims=claims,
    )
