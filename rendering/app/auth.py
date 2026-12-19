"""Who is calling, and which jobs may they touch.

Three modes, chosen with ``RENDER_AUTH_MODE``:

``none``
    No credentials. The owner is an opaque client id (``X-Render-Owner``) or
    ``local-dev``. Safe *only* because docker-compose publishes the port on
    127.0.0.1.

``token``
    A shared bearer token (``RENDER_API_TOKEN``). Still uses the client-supplied
    owner id, so it is a local-development mode, not multi-tenant security.

``firebase``
    A Firebase ID token is verified against Google's signing certificates, and
    the owner is the token's ``sub`` claim. This is the mode a deployed service
    uses: the header is ignored, so one user cannot address another's jobs.

Secrets are compared in constant time and never logged.
"""

from __future__ import annotations

import re
import secrets
import threading

from fastapi import HTTPException, Request

from .config import Settings

_OWNER = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
_FIREBASE_CERTS = (
    "https://www.googleapis.com/robot/v1/metadata/x509/"
    "securetoken@system.gserviceaccount.com"
)

_jwk_client = None
_jwk_lock = threading.Lock()


class AuthError(HTTPException):
    def __init__(self, detail: str, status_code: int = 401):
        super().__init__(status_code=status_code, detail=detail)


def resolve_owner(request: Request, settings: Settings) -> str:
    """Returns the owner id for this request or raises a 401."""
    mode = settings.auth_mode

    if mode == "none":
        return _header_owner(request)

    authorization = request.headers.get("authorization", "")
    scheme, _, token = authorization.partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise AuthError("a bearer token is required")
    token = token.strip()

    if mode == "token":
        if not settings.api_token:
            raise AuthError(
                "RENDER_AUTH_MODE=token but RENDER_API_TOKEN is not set",
                status_code=503,
            )
        if not secrets.compare_digest(token, settings.api_token):
            raise AuthError("invalid token")
        return _header_owner(request)

    if mode == "firebase":
        return _verify_firebase(token, settings)

    raise AuthError("unsupported authentication mode", status_code=500)


def _header_owner(request: Request) -> str:
    raw = request.headers.get("x-render-owner", "local-dev").strip()
    if not _OWNER.match(raw):
        raise AuthError("X-Render-Owner is not a valid identifier", status_code=400)
    return raw


def _verify_firebase(token: str, settings: Settings) -> str:
    project = settings.firebase_project_id
    if not project:
        raise AuthError(
            "RENDER_AUTH_MODE=firebase but RENDER_FIREBASE_PROJECT_ID is not set",
            status_code=503,
        )

    try:
        import jwt
    except ImportError:  # pragma: no cover - PyJWT is a declared dependency
        raise AuthError("Firebase token verification is unavailable", status_code=503)

    global _jwk_client
    try:
        with _jwk_lock:
            if _jwk_client is None:
                _jwk_client = jwt.PyJWKClient(_FIREBASE_CERTS, cache_keys=True)

        signing_key = _jwk_client.get_signing_key_from_jwt(token)
        payload = jwt.decode(
            token,
            signing_key.key,
            algorithms=["RS256"],
            audience=project,
            issuer=f"https://securetoken.google.com/{project}",
            options={"require": ["exp", "iat", "sub", "aud", "iss"]},
            leeway=30,
        )
    except Exception as error:
        message = str(error)
        # Never echo the token; the reason is enough to debug a client.
        raise AuthError(f"the Firebase token was rejected: {message[:160]}")

    owner = str(payload.get("sub") or "").strip()
    if not _OWNER.match(owner):
        raise AuthError("the Firebase token has no usable subject")

    return owner
