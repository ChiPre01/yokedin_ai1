"""Mocked Cloudflare R2 upload and download tests."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from r2_storage import (
    R2StorageError,
    build_output_r2_key,
    fetch_input_image_bytes,
    upload_mp4_to_r2,
)
from worker_config import WorkerConfig


def _test_config() -> WorkerConfig:
    return WorkerConfig(
        comfy_host="127.0.0.1:8188",
        comfy_output_dir=Path("/tmp/out"),
        comfy_input_dir=Path("/tmp/in"),
        volume_mount_path=Path("/tmp/vol"),
        models_manifest_path=Path("/tmp/manifest.json"),
        workflow_template_path=Path("/tmp/wf.json"),
        comfy_startup_timeout_s=10,
        comfy_execution_timeout_s=60,
        websocket_reconnect_attempts=1,
        websocket_reconnect_delay_s=0,
        r2_account_id="acct123",
        r2_endpoint_url="",
        r2_bucket_name="yokedin-media",
        r2_access_key_id="test-key",
        r2_secret_access_key="test-secret-should-never-leak",
        r2_key_prefix="ai-movies",
        r2_output_expiry_hours=24,
        enforce_faststart_remux=False,
        verify_safetensors_header=False,
    )


class _FakeBody:
    def __init__(self, data: bytes) -> None:
        self._data = data

    def read(self, _amt: int = -1) -> bytes:
        return self._data


class _FakeS3Client:
    def __init__(self, fail_upload: bool = False) -> None:
        self.fail_upload = fail_upload
        self.put_calls: list[dict] = []
        self.objects: dict[str, bytes] = {"uid1/characters/char1/p.png": b"\x89PNG\r\n\x1a\nDATA"}

    def get_object(self, Bucket: str, Key: str) -> dict:
        if Key not in self.objects:
            raise OSError("NoSuchKey")
        return {"Body": _FakeBody(self.objects[Key])}

    def put_object(self, **kwargs) -> dict:
        if self.fail_upload:
            raise OSError("Simulated R2 network failure")
        body = kwargs.pop("Body")
        data = body.read()
        kwargs["BodyBytesLen"] = len(data)
        self.put_calls.append(kwargs)
        return {"ETag": '"abc123etag"'}


class TestR2Storage(unittest.TestCase):
    def test_deterministic_object_key_generation(self) -> None:
        key = build_output_r2_key(prefix="ai-movies", job_id="job-99", user_id="uid_abc")
        self.assertEqual(key, "ai-movies/uid_abc/job-99.mp4")

    def test_upload_mp4_sets_content_type_and_metadata(self) -> None:
        cfg = _test_config()
        s3 = _FakeS3Client()
        with tempfile.TemporaryDirectory() as tmp:
            mp4 = Path(tmp) / "out.mp4"
            mp4.write_bytes(b"mp4-binary-payload")
            res = upload_mp4_to_r2(
                config=cfg,
                file_path=mp4,
                object_key="ai-movies/uid1/job-1.mp4",
                job_id="job-1",
                duration_seconds=5.04,
                width=1280,
                height=704,
                fps=24.0,
                user_id="uid1",
                s3_client=s3,
            )
        self.assertEqual(res.bucket, "yokedin-media")
        self.assertEqual(res.object_key, "ai-movies/uid1/job-1.mp4")
        self.assertEqual(res.file_size_bytes, 18)
        self.assertEqual(res.etag, "abc123etag")
        self.assertEqual(len(s3.put_calls), 1)
        call = s3.put_calls[0]
        self.assertEqual(call["ContentType"], "video/mp4")
        self.assertEqual(call["Metadata"]["purpose"], "ai_movie")
        self.assertEqual(call["Metadata"]["owner-uid"], "uid1")
        self.assertEqual(call["Metadata"]["resolution"], "1280x704")

    def test_upload_failure_raises_and_does_not_leak_secret(self) -> None:
        cfg = _test_config()
        s3 = _FakeS3Client(fail_upload=True)
        with tempfile.TemporaryDirectory() as tmp:
            mp4 = Path(tmp) / "out.mp4"
            mp4.write_bytes(b"mp4-binary-payload")
            with self.assertRaises(R2StorageError) as ctx:
                upload_mp4_to_r2(
                    config=cfg,
                    file_path=mp4,
                    object_key="ai-movies/uid1/job-1.mp4",
                    job_id="job-1",
                    duration_seconds=5.0,
                    width=1280,
                    height=704,
                    fps=24.0,
                    s3_client=s3,
                )
        self.assertEqual(ctx.exception.code, "R2_UPLOAD_FAILED")
        self.assertNotIn("test-secret-should-never-leak", ctx.exception.message)

    def test_fetch_input_image_from_r2(self) -> None:
        cfg = _test_config()
        s3 = _FakeS3Client()
        data = fetch_input_image_bytes(
            config=cfg,
            r2_key="uid1/characters/char1/p.png",
            s3_client=s3,
        )
        self.assertTrue(data.startswith(b"\x89PNG"))


if __name__ == "__main__":
    unittest.main()
