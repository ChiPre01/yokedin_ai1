"""End-to-end mocked Runpod handler tests (no GPU or paid cloud services)."""

from __future__ import annotations

import json
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

WORKER_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(WORKER_DIR))

import handler
from job_auth import sign_job
from video_processor import ProbedVideoMetadata
from worker_config import WorkerConfig

SECRET = "unit-test-secret-0123456789abcdefghij"
HISTORY = {
    "status": {"status_str": "success", "completed": True, "messages": []},
    "outputs": {
        "23": {
            "images": [
                {"filename": "ltx25_movie-job-001_00001_.mp4", "subfolder": "video", "type": "output"}
            ],
            "animated": [True],
        }
    },
}


def _write_fake_safetensors(path: Path, total_bytes: int = 256) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    header = json.dumps({"w": {"dtype": "I8", "shape": [1], "data_offsets": [0, 1]}}).encode("utf-8")
    prefix = struct.pack("<Q", len(header)) + header
    path.write_bytes(prefix + b"\x00" * max(0, total_bytes - len(prefix)))


class _FakeS3:
    def __init__(self, fail_put: bool = False) -> None:
        self.fail_put = fail_put
        self.uploaded_keys: list[str] = []

    def put_object(self, **kwargs) -> dict:
        if self.fail_put:
            raise OSError("R2 unreachable")
        kwargs["Body"].read()
        self.uploaded_keys.append(kwargs["Key"])
        return {"ETag": '"etag1"'}


class TestHandlerEndToEnd(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.vol = self.root / "runpod-volume"
        self.manifest = self.root / "models_manifest.json"
        self.manifest.write_text(
            json.dumps(
                {
                    "huggingface_repo": "Lightricks/LTX-2.5",
                    "required_models": [
                        {
                            "id": "transformer",
                            "role": "diffusion_model",
                            "comfy_folder": "diffusion_models",
                            "filename": "ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors",
                            "hf_path": "diffusion_models/ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors",
                            "expected_size_bytes": 256,
                            "min_size_bytes": 128,
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        _write_fake_safetensors(
            self.vol / "models" / "diffusion_models" / "ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors"
        )
        self.cfg = WorkerConfig(
            comfy_host="127.0.0.1:8188",
            comfy_output_dir=self.root / "out",
            comfy_input_dir=self.root / "in",
            volume_mount_path=self.vol,
            models_manifest_path=self.manifest,
            workflow_template_path=WORKER_DIR / "workflows" / "ltx25_i2v_distilled_api.json",
            comfy_startup_timeout_s=5,
            comfy_execution_timeout_s=10,
            websocket_reconnect_attempts=1,
            websocket_reconnect_delay_s=0,
            r2_account_id="acct",
            r2_endpoint_url="",
            r2_bucket_name="yokedin-media",
            r2_access_key_id="ak-secret",
            r2_secret_access_key="sk-secret",
            r2_key_prefix="ai-movies",
            r2_output_expiry_hours=24,
            enforce_faststart_remux=False,
            verify_safetensors_header=True,
            comfy_poll_interval_s=0.02,
            websocket_recv_timeout_s=0.02,
            job_signing_secret=SECRET,
        )

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _sample_job(self, *, signed: bool = True, user_id: str = "firebase_uid_1") -> dict:
        job_input = {
            "job_id": "movie-job-001",
            "prompt": "Character smiles and waves at the camera",
            "input_image_base64": "AQIDBA==",
            "width": 1280,
            "height": 704,
            "fps": 24,
            "frame_count": 121,
            "seed": 42,
        }
        if signed:
            job_input["auth"] = sign_job(
                SECRET, user_id=user_id, job_id="movie-job-001"
            )
        return {"id": "runpod-job-1", "input": job_input}

    def _probed(self, path: Path, **overrides) -> ProbedVideoMetadata:
        values = {
            "file_path": path,
            "file_size_bytes": path.stat().st_size,
            "duration_seconds": 5.042,
            "width": 1280,
            "height": 704,
            "fps": 24.0,
            "video_codec": "h264",
            "audio_codec": "aac",
            "has_audio": True,
        }
        values.update(overrides)
        return ProbedVideoMetadata(**values)

    def test_success_returns_metadata_and_r2_key_without_base64_or_secrets(self) -> None:
        s3 = _FakeS3()

        def fake_download(_cfg, *, filename, subfolder, folder_type, dest_path):
            dest_path.write_bytes(b"fake-mp4-content-12345")
            return dest_path

        def fake_ensure(input_path, _work_dir, *, enforce_faststart=True, keep_audio=True):
            return self._probed(input_path), False

        with patch("handler.wait_for_comfy_api"), patch(
            "handler.upload_input_image_to_comfy", return_value="movie-job-001_character.png"
        ), patch("handler.submit_workflow_to_comfy", return_value="prompt-abc"), patch(
            "handler.wait_for_prompt_completion", return_value=HISTORY
        ), patch(
            "handler.download_comfy_output_file", side_effect=fake_download
        ), patch(
            "handler.ensure_playable_mp4", side_effect=fake_ensure
        ):
            res = handler.process_job(self._sample_job(), config=self.cfg, s3_client=s3)

        self.assertTrue(res["success"])
        self.assertEqual(res["status"], "completed")
        self.assertEqual(res["job_id"], "movie-job-001")
        self.assertEqual(res["r2_key"], "ai-movies/firebase_uid_1/movie-job-001.mp4")
        self.assertEqual(res["content_type"], "video/mp4")
        self.assertEqual(res["duration_seconds"], 5.042)
        self.assertEqual(res["resolution"], {"width": 1280, "height": 704})
        self.assertEqual(res["fps"], 24.0)
        self.assertEqual(res["file_size_bytes"], 22)
        self.assertTrue(res["has_audio"])
        self.assertEqual(res["audio_mode"], "retain")
        self.assertNotIn("base64", json.dumps(res).lower())
        self.assertNotIn("sk-secret", json.dumps(res))
        self.assertNotIn("ak-secret", json.dumps(res))
        self.assertNotIn(SECRET, json.dumps(res))
        self.assertEqual(s3.uploaded_keys, ["ai-movies/firebase_uid_1/movie-job-001.mp4"])

    def test_unsigned_job_is_rejected_before_any_work(self) -> None:
        s3 = _FakeS3()
        with patch("handler.wait_for_comfy_api") as wait_api:
            res = handler.process_job(self._sample_job(signed=False), config=self.cfg, s3_client=s3)
        self.assertFalse(res["success"])
        self.assertEqual(res["error"]["code"], "JOB_AUTH_MISSING")
        wait_api.assert_not_called()
        self.assertEqual(s3.uploaded_keys, [])

    def test_client_supplied_user_id_is_rejected(self) -> None:
        s3 = _FakeS3()
        job = self._sample_job(signed=True, user_id="firebase_uid_1")
        job["input"]["user_id"] = "attacker_uid"
        res = handler.process_job(job, config=self.cfg, s3_client=s3)
        self.assertFalse(res["success"])
        self.assertEqual(res["error"]["code"], "INVALID_INPUT")
        self.assertEqual(s3.uploaded_keys, [])

    def test_signed_job_without_job_id_is_rejected(self) -> None:
        s3 = _FakeS3()
        job = self._sample_job(signed=True)
        del job["input"]["job_id"]
        res = handler.process_job(job, config=self.cfg, s3_client=s3)
        self.assertFalse(res["success"])
        self.assertEqual(res["error"]["code"], "JOB_ID_MISSING")
        self.assertEqual(s3.uploaded_keys, [])

    def test_job_with_tampered_signature_is_rejected(self) -> None:
        s3 = _FakeS3()
        job = self._sample_job(signed=True)
        job["input"]["auth"]["uid"] = "attacker_uid"
        job["input"]["auth"]["sig"] = "0" * 64
        res = handler.process_job(job, config=self.cfg, s3_client=s3)
        self.assertFalse(res["success"])
        self.assertEqual(res["error"]["code"], "JOB_AUTH_INVALID")

    def test_too_many_frames_rejected_before_comfy_submission(self) -> None:
        s3 = _FakeS3()
        job = self._sample_job(signed=True)
        job["input"]["frame_count"] = 145
        with patch("handler.submit_workflow_to_comfy") as submit:
            res = handler.process_job(job, config=self.cfg, s3_client=s3)
        self.assertFalse(res["success"])
        self.assertEqual(res["error"]["code"], "INVALID_INPUT")
        self.assertIn("frame_count", res["error"]["message"])
        submit.assert_not_called()

    def test_cuda_oom_is_reported_explicitly_without_silent_downscale(self) -> None:
        s3 = _FakeS3()
        with patch("handler.wait_for_comfy_api"), patch(
            "handler.upload_input_image_to_comfy", return_value="in.png"
        ), patch("handler.submit_workflow_to_comfy", return_value="prompt-oom"), patch(
            "handler.wait_for_prompt_completion",
            side_effect=handler.ComfyExecutionError(
                "CUDA_OUT_OF_MEMORY",
                "CUDA out of memory. Tried to allocate 2.00 GiB",
                {"node_id": "18", "node_type": "SamplerCustomAdvanced"},
            ),
        ):
            res = handler.process_job(self._sample_job(), config=self.cfg, s3_client=s3)

        self.assertFalse(res["success"])
        self.assertEqual(res["status"], "failed")
        self.assertEqual(res["error"]["code"], "CUDA_OUT_OF_MEMORY")
        self.assertEqual(s3.uploaded_keys, [])

    def test_single_prompt_submission_even_when_monitoring_fails(self) -> None:
        s3 = _FakeS3()
        submit = MagicMock(return_value="prompt-once")
        with patch("handler.wait_for_comfy_api"), patch(
            "handler.upload_input_image_to_comfy", return_value="in.png"
        ), patch("handler.submit_workflow_to_comfy", submit), patch(
            "handler.wait_for_prompt_completion",
            side_effect=handler.ComfyExecutionError(
                "COMFY_EXECUTION_TIMEOUT", "timed out"
            ),
        ):
            res = handler.process_job(self._sample_job(), config=self.cfg, s3_client=s3)

        self.assertFalse(res["success"])
        self.assertEqual(submit.call_count, 1)

    def test_r2_upload_failure_does_not_report_success(self) -> None:
        s3 = _FakeS3(fail_put=True)

        def fake_download(_cfg, *, filename, subfolder, folder_type, dest_path):
            dest_path.write_bytes(b"fake-mp4-content")
            return dest_path

        def fake_ensure(input_path, _work_dir, *, enforce_faststart=True, keep_audio=True):
            return self._probed(input_path, duration_seconds=5.0), False

        with patch("handler.wait_for_comfy_api"), patch(
            "handler.upload_input_image_to_comfy", return_value="in.png"
        ), patch("handler.submit_workflow_to_comfy", return_value="prompt-r2"), patch(
            "handler.wait_for_prompt_completion", return_value=HISTORY
        ), patch(
            "handler.download_comfy_output_file", side_effect=fake_download
        ), patch(
            "handler.ensure_playable_mp4", side_effect=fake_ensure
        ):
            res = handler.process_job(self._sample_job(), config=self.cfg, s3_client=s3)

        self.assertFalse(res["success"])
        self.assertEqual(res["status"], "failed")
        self.assertEqual(res["error"]["code"], "R2_UPLOAD_FAILED")

    def test_unexpected_resolution_is_not_reported_as_success(self) -> None:
        s3 = _FakeS3()

        def fake_download(_cfg, *, filename, subfolder, folder_type, dest_path):
            dest_path.write_bytes(b"fake-mp4-content")
            return dest_path

        def fake_ensure(input_path, _work_dir, *, enforce_faststart=True, keep_audio=True):
            return self._probed(input_path, width=704, height=1280), False

        with patch("handler.wait_for_comfy_api"), patch(
            "handler.upload_input_image_to_comfy", return_value="in.png"
        ), patch("handler.submit_workflow_to_comfy", return_value="prompt-geom"), patch(
            "handler.wait_for_prompt_completion", return_value=HISTORY
        ), patch(
            "handler.download_comfy_output_file", side_effect=fake_download
        ), patch(
            "handler.ensure_playable_mp4", side_effect=fake_ensure
        ):
            res = handler.process_job(self._sample_job(), config=self.cfg, s3_client=s3)

        self.assertFalse(res["success"])
        self.assertEqual(res["error"]["code"], "UNEXPECTED_VIDEO_RESOLUTION")
        self.assertEqual(s3.uploaded_keys, [])

    def test_audio_strip_mode_is_passed_to_processor(self) -> None:
        s3 = _FakeS3()
        cfg = WorkerConfig(**{**self.cfg.__dict__, "audio_mode": "strip"})

        def fake_download(_cfg, *, filename, subfolder, folder_type, dest_path):
            dest_path.write_bytes(b"fake-mp4-content")
            return dest_path

        with patch("handler.wait_for_comfy_api"), patch(
            "handler.upload_input_image_to_comfy", return_value="in.png"
        ), patch("handler.submit_workflow_to_comfy", return_value="prompt-audio"), patch(
            "handler.wait_for_prompt_completion", return_value=HISTORY
        ), patch(
            "handler.download_comfy_output_file", side_effect=fake_download
        ), patch(
            "handler.ensure_playable_mp4",
            side_effect=lambda p, d, *, enforce_faststart=True, keep_audio=True: (
                self._probed(p, audio_codec=None, has_audio=False),
                keep_audio,
            ),
        ) as ensure:
            res = handler.process_job(self._sample_job(), config=cfg, s3_client=s3)

        self.assertTrue(res["success"])
        self.assertEqual(ensure.call_args.kwargs["keep_audio"], False)
        self.assertFalse(res["has_audio"])
        self.assertEqual(res["audio_mode"], "strip")


if __name__ == "__main__":
    unittest.main()
