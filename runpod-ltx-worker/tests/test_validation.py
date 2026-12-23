"""Input validation tests for LTX-2.5 handler requests."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from workflow_builder import InputValidationError, validate_generation_input


class TestInputValidation(unittest.TestCase):
    def _base_payload(self) -> dict:
        return {
            "job_id": "job-123",
            "prompt": "A cinematic close-up portrait smiling naturally in warm sunlight",
            "negative_prompt": "blurry, distorted",
            "input_image_r2_key": "uid_abc/characters/char_1/portrait.png",
            "width": 1280,
            "height": 704,
            "fps": 24,
            "frame_count": 121,
            "seed": 42,
            "output_format": "mp4",
        }

    def test_valid_default_test_configuration(self) -> None:
        req = validate_generation_input(self._base_payload(), "fallback")
        self.assertEqual(req.job_id, "job-123")
        self.assertEqual(req.width, 1280)
        self.assertEqual(req.height, 704)
        self.assertEqual(req.fps, 24.0)
        self.assertEqual(req.frame_count, 121)
        self.assertEqual(req.seed, 42)
        self.assertEqual(req.output_format, "mp4")

    def test_missing_prompt_rejected(self) -> None:
        payload = self._base_payload()
        payload["prompt"] = "   "
        with self.assertRaises(InputValidationError):
            validate_generation_input(payload, "fallback")

    def test_missing_character_image_rejected(self) -> None:
        payload = self._base_payload()
        del payload["input_image_r2_key"]
        with self.assertRaises(InputValidationError):
            validate_generation_input(payload, "fallback")

    def test_multiple_character_image_sources_rejected(self) -> None:
        payload = self._base_payload()
        payload["input_image_url"] = "https://example.com/img.png"
        with self.assertRaises(InputValidationError):
            validate_generation_input(payload, "fallback")

    def test_non_multiple_of_32_resolution_rejected_without_silent_resize(self) -> None:
        payload = self._base_payload()
        payload["width"] = 1281
        with self.assertRaises(InputValidationError):
            validate_generation_input(payload, "fallback")

    def test_invalid_frame_count_not_8k_plus_1_rejected(self) -> None:
        payload = self._base_payload()
        payload["frame_count"] = 120
        with self.assertRaises(InputValidationError):
            validate_generation_input(payload, "fallback")

    def test_duration_computes_valid_8k_plus_1_frame_count(self) -> None:
        payload = self._base_payload()
        del payload["frame_count"]
        payload["duration_seconds"] = 5.0
        req = validate_generation_input(payload, "fallback")
        self.assertEqual(req.frame_count, 121)

    def test_non_mp4_output_format_rejected(self) -> None:
        payload = self._base_payload()
        payload["output_format"] = "webm"
        with self.assertRaises(InputValidationError):
            validate_generation_input(payload, "fallback")

    def test_path_traversal_in_job_id_rejected(self) -> None:
        payload = self._base_payload()
        payload["job_id"] = "../etc/passwd"
        with self.assertRaises(InputValidationError):
            validate_generation_input(payload, "fallback")

    # --- GPU safety limits (5 s, 121 frames, 24 fps, 1280x704) -----------------

    def test_more_than_121_frames_rejected(self) -> None:
        for frames in (129, 145, 241, 481):
            payload = self._base_payload()
            payload["frame_count"] = frames
            with self.assertRaises(InputValidationError, msg=f"{frames} frames accepted"):
                validate_generation_input(payload, "fallback")

    def test_longer_than_5_seconds_rejected(self) -> None:
        payload = self._base_payload()
        del payload["frame_count"]
        payload["duration_seconds"] = 6.0
        with self.assertRaises(InputValidationError) as ctx:
            validate_generation_input(payload, "fallback")
        self.assertIn("too long", str(ctx.exception))

    def test_five_seconds_maps_to_121_frames(self) -> None:
        payload = self._base_payload()
        del payload["frame_count"]
        payload["duration_seconds"] = 5.0
        self.assertEqual(validate_generation_input(payload, "fallback").frame_count, 121)

    def test_resolution_above_1280x704_rejected_without_downscale(self) -> None:
        cases = ((1920, 704), (1280, 1088), (1344, 768))
        for width, height in cases:
            payload = self._base_payload()
            payload["width"] = width
            payload["height"] = height
            with self.assertRaises(InputValidationError, msg=f"{width}x{height} accepted"):
                validate_generation_input(payload, "fallback")

    def test_non_24_fps_rejected(self) -> None:
        payload = self._base_payload()
        payload["fps"] = 30
        with self.assertRaises(InputValidationError) as ctx:
            validate_generation_input(payload, "fallback")
        self.assertIn("fps", str(ctx.exception))

    def test_limits_can_be_configured(self) -> None:
        from workflow_builder import GenerationLimits

        payload = self._base_payload()
        payload["frame_count"] = 241
        payload["width"] = 1920
        payload["height"] = 1088
        wider = GenerationLimits(
            max_frames=241,
            max_duration_s=10.0,
            max_width=1920,
            max_height=1088,
            max_pixels=1920 * 1088,
        )
        req = validate_generation_input(payload, "fallback", limits=wider)
        self.assertEqual(req.frame_count, 241)
        self.assertEqual(req.width, 1920)

    def test_client_supplied_user_id_is_rejected(self) -> None:
        payload = self._base_payload()
        payload["user_id"] = "someone_else"
        with self.assertRaises(InputValidationError) as ctx:
            validate_generation_input(
                payload, "fallback", authenticated_user_id="verified_uid"
            )
        self.assertIn("user_id", str(ctx.exception))

    def test_owner_comes_from_authenticated_identity(self) -> None:
        payload = self._base_payload()
        req = validate_generation_input(
            payload, "fallback", authenticated_user_id="verified_uid"
        )
        self.assertEqual(req.user_id, "verified_uid")


if __name__ == "__main__":
    unittest.main()
