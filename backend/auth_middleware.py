"""Entra ID JWT authentication middleware for aiohttp.

Validates Bearer tokens issued by Microsoft Entra ID (Azure AD v2.0).
Attaches decoded claims to `request["user"]` for downstream handlers.
"""

from __future__ import annotations

import logging
import time
from typing import Any

import aiohttp
import jwt
from aiohttp import web

from config import Config

logger = logging.getLogger(__name__)

# ── OIDC / JWKS caching ────────────────────────────────────────────────────

_jwks_cache: dict[str, Any] = {"keys": [], "fetched_at": 0.0}
_JWKS_TTL_SECONDS = 3600  # Re-fetch signing keys every hour


async def _get_signing_keys(tenant_id: str) -> dict[str, Any]:
    """Fetch (or return cached) JWKS signing keys from Entra ID."""
    now = time.time()
    if _jwks_cache["keys"] and (now - _jwks_cache["fetched_at"]) < _JWKS_TTL_SECONDS:
        return _jwks_cache

    oidc_url = f"https://login.microsoftonline.com/{tenant_id}/v2.0/.well-known/openid-configuration"

    async with aiohttp.ClientSession() as session:
        async with session.get(oidc_url) as resp:
            oidc_config = await resp.json()
        jwks_uri = oidc_config["jwks_uri"]
        async with session.get(jwks_uri) as resp:
            jwks = await resp.json()

    _jwks_cache["keys"] = jwks.get("keys", [])
    _jwks_cache["fetched_at"] = now
    logger.info("Fetched %d JWKS signing keys from Entra ID", len(_jwks_cache["keys"]))
    return _jwks_cache


def _find_rsa_key(jwks_keys: list[dict], kid: str) -> dict | None:
    """Find the signing key matching the token's key ID."""
    for key in jwks_keys:
        if key.get("kid") == kid:
            return key
    return None


async def validate_entra_jwt(token: str) -> dict[str, Any]:
    """Validate an Entra ID v2.0 JWT and return its claims.

    Raises jwt.PyJWTError subclasses on any validation failure.
    """
    tenant_id = Config.ENTRA_TENANT_ID
    client_id = Config.ENTRA_CLIENT_ID

    if not tenant_id or not client_id:
        raise ValueError("ENTRA_TENANT_ID and ENTRA_CLIENT_ID must be configured")

    # Decode header to find the signing key
    unverified_header = jwt.get_unverified_header(token)
    kid = unverified_header.get("kid")
    if not kid:
        raise jwt.InvalidTokenError("Token header missing 'kid'")

    # Get signing keys
    jwks_data = await _get_signing_keys(tenant_id)
    rsa_key_data = _find_rsa_key(jwks_data["keys"], kid)
    if not rsa_key_data:
        # Key not found — force refresh in case keys were rotated
        _jwks_cache["fetched_at"] = 0
        jwks_data = await _get_signing_keys(tenant_id)
        rsa_key_data = _find_rsa_key(jwks_data["keys"], kid)
        if not rsa_key_data:
            raise jwt.InvalidTokenError(f"Signing key '{kid}' not found in JWKS")

    # Build the public key
    public_key = jwt.algorithms.RSAAlgorithm.from_jwk(rsa_key_data)

    # Validate the token
    claims = jwt.decode(
        token,
        public_key,
        algorithms=["RS256"],
        audience=client_id,
        issuer=f"https://login.microsoftonline.com/{tenant_id}/v2.0",
        options={
            "verify_exp": True,
            "verify_nbf": True,
            "verify_iat": True,
            "verify_aud": True,
            "verify_iss": True,
        },
    )
    return claims


# ── Paths that skip authentication ──────────────────────────────────────────

# These paths use their own auth mechanisms or don't need auth
_SKIP_AUTH_PATHS = frozenset({
    "/api/health",
    "/api/pipeline/vi-callback",
    "/api/pipeline/blob-created",
})

_SKIP_AUTH_PREFIXES = (
    "/clips/",   # Clips don't require additional auth per design decision
)


def _should_skip_auth(path: str) -> bool:
    """Check whether the given path should bypass JWT auth."""
    if path in _SKIP_AUTH_PATHS:
        return True
    for prefix in _SKIP_AUTH_PREFIXES:
        if path.startswith(prefix):
            return True
    return False


# ── Middleware ──────────────────────────────────────────────────────────────

@web.middleware
async def auth_middleware(request: web.Request, handler):
    """Validate Entra ID Bearer tokens on protected API routes.

    On success, sets request["user"] with the decoded JWT claims including:
      - oid: user's object ID
      - name: display name
      - preferred_username: email / UPN
      - roles: list of app role values (e.g. ["Admin"] or ["Reader"])
    """
    # Skip auth for non-API routes, health checks, bot messages, and clips
    if _should_skip_auth(request.path):
        return await handler(request)

    # Only protect /api/* routes (let other routes through for now)
    if not request.path.startswith("/api/"):
        return await handler(request)

    # Check for auth being disabled (local dev without Entra)
    if not Config.ENTRA_CLIENT_ID:
        # No auth configured — pass through with a mock user for local dev
        request["user"] = {
            "oid": "local-dev",
            "name": "Local Developer",
            "preferred_username": "dev@localhost",
            "roles": ["Admin"],
            "groups": [],
            "_hasgroups": False,
        }
        return await handler(request)

    # Extract Bearer token
    auth_header = request.headers.get("Authorization", "")
    if not auth_header.startswith("Bearer "):
        return web.json_response(
            {"error": "unauthorized", "message": "Missing or invalid Authorization header"},
            status=401,
        )

    token = auth_header.split(" ", 1)[1].strip()
    if not token:
        return web.json_response(
            {"error": "unauthorized", "message": "Empty Bearer token"},
            status=401,
        )

    try:
        claims = await validate_entra_jwt(token)
    except jwt.ExpiredSignatureError:
        return web.json_response(
            {"error": "unauthorized", "message": "Token has expired"},
            status=401,
        )
    except jwt.InvalidTokenError as exc:
        logger.warning("JWT validation failed: %s", exc)
        return web.json_response(
            {"error": "unauthorized", "message": "Invalid token"},
            status=401,
        )
    except Exception:
        logger.exception("Unexpected error during JWT validation")
        return web.json_response(
            {"error": "unauthorized", "message": "Authentication error"},
            status=401,
        )

    # Attach user info to the request
    request["user"] = {
        "oid": claims.get("oid") or claims.get("sub", ""),
        "name": claims.get("name", ""),
        "preferred_username": claims.get("preferred_username", ""),
        "roles": claims.get("roles", []),
        "groups": claims.get("groups", []),
        "_hasgroups": claims.get("_claim_names", {}).get("groups") is not None,
    }

    return await handler(request)


def is_admin(request: web.Request) -> bool:
    """Check if the current user has admin access.

    Uses a dual check (Option C): the user is considered an admin if they
    have the 'Admin' app role OR are a member of the ADMIN_GROUP_ID Entra
    security group.  This allows admin access to work even when Enterprise
    Application role assignment is unavailable.
    """
    user = request.get("user", {})
    # Check 1: App role
    if "Admin" in user.get("roles", []):
        return True
    # Check 2: Entra group membership
    admin_group_id = Config.ADMIN_GROUP_ID
    if admin_group_id and admin_group_id in user.get("groups", []):
        return True
    return False


def get_user_oid(request: web.Request) -> str:
    """Get the current user's Entra object ID."""
    user = request.get("user", {})
    return user.get("oid", "")


def get_user_groups(request: web.Request) -> list[str]:
    """Get the current user's Entra group IDs from the JWT groups claim.

    If the user is in >200 groups, the JWT won't contain the groups claim
    and _hasgroups will be True — the caller should fall back to Graph API.
    """
    user = request.get("user", {})
    return user.get("groups", [])


def has_groups_overage(request: web.Request) -> bool:
    """Check if the user has too many groups for the JWT (>200 groups).

    When True, the caller should use Microsoft Graph /me/memberOf to
    retrieve group memberships instead of relying on the JWT claim.
    """
    user = request.get("user", {})
    return user.get("_hasgroups", False)
