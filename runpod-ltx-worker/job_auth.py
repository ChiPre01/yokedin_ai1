"""HMAC-SHA256 job authorization for server-to-server Runpod submissions.

Cloudflare Worker (signer) -> Runpod Serverless (verifier).

The signing secret lives only in environment variables on both sides. It is
never written to source code, images, logs or job responses.

Signed payload (canonical JSON, sorted keys, no spaces):

    {"exp":<int>,"iat":<int>,"job_id":"<string>","uid":"<string>","v":1}

Signature = lowercase hex HMAC-SHA256 over:

    b"yokedin-job-v1:" + canonical_json_bytes

The same bytes are signed and verified, so the Cloudflare Worker can reproduce
it exactly with Web Crypto (`crypto.subtle.sign("HMAC", ...)`).
"""

from __future__ import annotations

import hashlib
import hmac
import json
import re
import time
from dataclasses import dataclass
from typing import Any

AUTH_VERSION = 1
SIGNATURE_DOMAIN = b"yokedin-job-v1:"
MIN_SECRET_LENGTH = 32
DEFAULT_SIGNATURE_TTL_S = 300
DEFAULT_MAX_SKEW_S = 60
MAX_SIGNATURE_TTL_S = 900

_HEX_SIGNATURE = re.compile(r"^[0-9a-f]{64}$")
_SAFE_ID = re.compile(r"^[A-Za-z0-9._:@+\-]{1,128}$")


class JobAuthError(RuntimeError):
    """Raised when a job payload cannot be authenticated."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


@dataclass(frozen=True)
class VerifiedJobIdentity:
    """Authenticated caller identity taken from a verified signature."""

    user_id: str
    job_id: str
    issued_at: int
    expires_at: int


def canonical_payload(*, user_id: str, job_id: str, issued_at: int, expires_at: int) -> bytes:
    """Return the exact canonical JSON bytes that are signed."""
    return json.dumps(
        {
            "exp": int(expires_at),
            "iat": int(issued_at),
            "job_id": job_id,
            "uid": user_id,
            "v": AUTH_VERSION,
        },
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=False,
    ).encode("utf-8")


def compute_signature(secret: str, payload_bytes: bytes) -> str:
    """Return the lowercase hex HMAC-SHA256 signature for canonical payload bytes."""
    return hmac.new(secret.encode("utf-8"), SIGNATURE_DOMAIN + payload_bytes, hashlib.sha256).hexdigest()


def sign_job(
    secret: str,
    *,
    user_id: str,
    job_id: str,
    issued_at: int | None = None,
    ttl_s: int = DEFAULT_SIGNATURE_TTL_S,
) -> dict[str, Any]:
    """Build a signed `auth` block. Used by the local test utility and tests."""
    if not secret:
        raise JobAuthError("JOB_AUTH_NOT_CONFIGURED", "No job signing secret is available.")
    now = int(time.time()) if issued_at is None else int(issued_at)
    expires_at = now + int(ttl_s)
    payload = canonical_payload(
        user_id=user_id,
        job_id=job_id,
        issued_at=now,
        expires_at=expires_at,
    )
    return {
        "v": AUTH_VERSION,
        "uid": user_id,
        "job_id": job_id,
        "iat": now,
        "exp": expires_at,
        "sig": compute_signature(secret, payload),
    }


def _require_int(value: Any, name: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise JobAuthError("JOB_AUTH_INVALID", f"Job signature field '{name}' must be an integer.")
    return value


def _require_id(value: Any, name: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise JobAuthError("JOB_AUTH_INVALID", f"Job signature field '{name}' is missing.")
    text = value.strip()
    if not _SAFE_ID.match(text):
        raise JobAuthError("JOB_AUTH_INVALID", f"Job signature field '{name}' has invalid characters.")
    return text


def verify_job_auth(
    auth_block: Any,
    *,
    secret: str,
    expected_job_id: str | None = None,
    now: int | None = None,
    max_skew_s: int = DEFAULT_MAX_SKEW_S,
    max_ttl_s: int = MAX_SIGNATURE_TTL_S,
) -> VerifiedJobIdentity:
    """Verify a signed `auth` block and return the authenticated identity.

    Raises JobAuthError on a missing, malformed, expired, replayed or
    tampered payload. Signature comparison is constant-time.
    """
    if not secret:
        raise JobAuthError(
            "JOB_AUTH_NOT_CONFIGURED",
            "This worker has no JOB_SIGNING_SECRET configured, so it cannot verify job signatures.",
        )
    if len(secret) < MIN_SECRET_LENGTH:
        raise JobAuthError(
            "JOB_AUTH_NOT_CONFIGURED",
            f"JOB_SIGNING_SECRET must be at least {MIN_SECRET_LENGTH} characters.",
        )
    if not isinstance(auth_block, dict):
        raise JobAuthError(
            "JOB_AUTH_MISSING",
            "Job is not signed. Cloudflare must send an 'auth' block with the job.",
        )

    version = _require_int(auth_block.get("v"), "v")
    if version != AUTH_VERSION:
        raise JobAuthError("JOB_AUTH_INVALID", f"Unsupported job signature version ({version}).")

    user_id = _require_id(auth_block.get("uid"), "uid")
    job_id = _require_id(auth_block.get("job_id"), "job_id")
    issued_at = _require_int(auth_block.get("iat"), "iat")
    expires_at = _require_int(auth_block.get("exp"), "exp")
    signature = auth_block.get("sig")

    if not isinstance(signature, str) or not _HEX_SIGNATURE.match(signature):
        raise JobAuthError("JOB_AUTH_INVALID", "Job signature is missing or malformed.")

    if expires_at <= issued_at:
        raise JobAuthError("JOB_AUTH_INVALID", "Job signature expiry is not after its issue time.")
    if expires_at - issued_at > max_ttl_s:
        raise JobAuthError(
            "JOB_AUTH_INVALID",
            f"Job signature lifetime exceeds the {max_ttl_s}s maximum.",
        )

    current = int(time.time()) if now is None else int(now)
    if issued_at > current + max_skew_s:
        raise JobAuthError("JOB_AUTH_INVALID", "Job signature issue time is in the future.")
    if current > expires_at + max_skew_s:
        raise JobAuthError("JOB_AUTH_EXPIRED", "Job signature has expired. Sign and submit the job again.")

    payload = canonical_payload(
        user_id=user_id,
        job_id=job_id,
        issued_at=issued_at,
        expires_at=expires_at,
    )
    expected = compute_signature(secret, payload).encode("utf-8")
    provided = signature.encode("utf-8")
    if not hmac.compare_digest(expected, provided):
        raise JobAuthError("JOB_AUTH_INVALID", "Job signature is not valid for this payload.")

    if expected_job_id is not None and expected_job_id != job_id:
        raise JobAuthError(
            "JOB_AUTH_JOB_ID_MISMATCH",
            "The signed job_id does not match the job_id in the request.",
        )

    return VerifiedJobIdentity(
        user_id=user_id,
        job_id=job_id,
        issued_at=issued_at,
        expires_at=expires_at,
    )
