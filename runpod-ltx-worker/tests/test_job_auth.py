"""HMAC-SHA256 job signature tests (no network, no real secret)."""

from __future__ import annotations

import sys
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from job_auth import (
    JobAuthError,
    canonical_payload,
    compute_signature,
    sign_job,
    verify_job_auth,
)

SECRET = "unit-test-secret-0123456789abcdefghij"
OTHER_SECRET = "unit-test-secret-zzzzzzzzzzzzzzzzzzzz"


class TestJobAuth(unittest.TestCase):
    def _auth(self, **kwargs):
        now = int(time.time())
        params = {"user_id": "uid_firebase_123", "job_id": "job-abc", "issued_at": now}
        params.update(kwargs)
        return sign_job(SECRET, **params)

    def test_valid_signature_returns_identity(self) -> None:
        auth = self._auth()
        identity = verify_job_auth(auth, secret=SECRET, expected_job_id="job-abc")
        self.assertEqual(identity.user_id, "uid_firebase_123")
        self.assertEqual(identity.job_id, "job-abc")
        self.assertEqual(identity.issued_at, auth["iat"])
        self.assertEqual(identity.expires_at, auth["exp"])

    def test_canonical_payload_is_stable(self) -> None:
        first = canonical_payload(user_id="u1", job_id="j1", issued_at=100, expires_at=200)
        second = canonical_payload(user_id="u1", job_id="j1", issued_at=100, expires_at=200)
        self.assertEqual(first, second)
        self.assertEqual(
            first,
            b'{"exp":200,"iat":100,"job_id":"j1","uid":"u1","v":1}',
        )
        self.assertEqual(compute_signature(SECRET, first), compute_signature(SECRET, second))

    def test_missing_auth_block_rejected(self) -> None:
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(None, secret=SECRET)
        self.assertEqual(ctx.exception.code, "JOB_AUTH_MISSING")

    def test_tampered_user_id_rejected(self) -> None:
        auth = self._auth()
        auth["uid"] = "uid_someone_else"
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(auth, secret=SECRET)
        self.assertEqual(ctx.exception.code, "JOB_AUTH_INVALID")

    def test_tampered_expiry_rejected(self) -> None:
        auth = self._auth()
        auth["exp"] = auth["exp"] + 60
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(auth, secret=SECRET)
        self.assertEqual(ctx.exception.code, "JOB_AUTH_INVALID")

    def test_tampered_job_id_rejected(self) -> None:
        auth = self._auth()
        auth["job_id"] = "job-other"
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(auth, secret=SECRET)
        self.assertEqual(ctx.exception.code, "JOB_AUTH_INVALID")

    def test_signature_from_another_secret_rejected(self) -> None:
        auth = sign_job(OTHER_SECRET, user_id="uid_firebase_123", job_id="job-abc")
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(auth, secret=SECRET)
        self.assertEqual(ctx.exception.code, "JOB_AUTH_INVALID")

    def test_expired_signature_rejected(self) -> None:
        auth = self._auth(issued_at=int(time.time()) - 1000, ttl_s=300)
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(auth, secret=SECRET)
        self.assertEqual(ctx.exception.code, "JOB_AUTH_EXPIRED")

    def test_future_issue_time_rejected(self) -> None:
        auth = self._auth(issued_at=int(time.time()) + 600)
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(auth, secret=SECRET, max_skew_s=60)
        self.assertEqual(ctx.exception.code, "JOB_AUTH_INVALID")

    def test_signed_job_id_must_match_request_job_id(self) -> None:
        auth = self._auth()
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(auth, secret=SECRET, expected_job_id="job-different")
        self.assertEqual(ctx.exception.code, "JOB_AUTH_JOB_ID_MISMATCH")

    def test_malformed_signature_and_fields_rejected(self) -> None:
        auth = self._auth()
        auth["sig"] = "not-hex"
        with self.assertRaises(JobAuthError):
            verify_job_auth(auth, secret=SECRET)

        for field in ("uid", "job_id", "iat", "exp", "v"):
            broken = dict(self._auth())
            broken.pop(field)
            with self.assertRaises(JobAuthError, msg=f"missing {field} accepted"):
                verify_job_auth(broken, secret=SECRET)

    def test_missing_secret_is_configuration_error(self) -> None:
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(self._auth(), secret="")
        self.assertEqual(ctx.exception.code, "JOB_AUTH_NOT_CONFIGURED")

    def test_short_secret_rejected(self) -> None:
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(self._auth(), secret="too-short")
        self.assertEqual(ctx.exception.code, "JOB_AUTH_NOT_CONFIGURED")

    def test_secret_never_appears_in_error_message(self) -> None:
        auth = self._auth()
        auth["uid"] = "uid_someone_else"
        with self.assertRaises(JobAuthError) as ctx:
            verify_job_auth(auth, secret=SECRET)
        self.assertNotIn(SECRET, ctx.exception.message)
        self.assertNotIn(auth["sig"], ctx.exception.message)


if __name__ == "__main__":
    unittest.main()
