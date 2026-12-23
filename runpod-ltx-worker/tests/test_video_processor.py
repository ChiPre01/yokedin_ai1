"""Tests for ComfyUI SaveVideo/PreviewVideo MP4 extraction and FFprobe validation."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from video_processor import (
    VideoProcessingError,
    check_output_matches_request,
    ensure_playable_mp4,
    extract_video_outputs,
    probe_video_file,
)


class _FakeCompletedProcess:
    def __init__(self, returncode: int = 0, stdout: str = "", stderr: str = "") -> None:
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = stderr


class TestVideoProcessor(unittest.TestCase):
    def test_extracts_mp4_from_preview_video_images_and_skips_png_and_temp(self) -> None:
        history = {
            "outputs": {
                "1": {
                    "images": [
                        {"filename": "preview.png", "subfolder": "", "type": "output"},
                        {"filename": "temp_clip.mp4", "subfolder": "", "type": "temp"},
                    ]
                },
                "23": {
                    "images": [
                        {"filename": "ltx25_00001_.mp4", "subfolder": "video", "type": "output"}
                    ],
                    "animated": [True],
                },
            }
        }
        refs = extract_video_outputs(history)
        self.assertEqual(len(refs), 1)
        self.assertEqual(refs[0].filename, "ltx25_00001_.mp4")
        self.assertEqual(refs[0].subfolder, "video")
        self.assertEqual(refs[0].node_id, "23")

    def test_extracts_from_videos_or_gifs_keys(self) -> None:
        history = {
            "outputs": {
                "99": {
                    "videos": [
                        {"filename": "custom_out.mp4", "subfolder": "", "type": "output"}
                    ]
                }
            }
        }
        refs = extract_video_outputs(history)
        self.assertEqual(len(refs), 1)
        self.assertEqual(refs[0].output_key, "videos")

    def test_probe_video_file_parses_ffprobe_json(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            mp4 = Path(tmp) / "clip.mp4"
            mp4.write_bytes(b"\x00\x00\x00\x18ftypmp42" + b"\x00" * 1024)

            ffprobe_json = json.dumps(
                {
                    "streams": [
                        {
                            "codec_type": "video",
                            "codec_name": "h264",
                            "width": 1280,
                            "height": 704,
                            "avg_frame_rate": "24/1",
                        },
                        {
                            "codec_type": "audio",
                            "codec_name": "aac",
                        },
                    ],
                    "format": {"duration": "5.042"},
                }
            )
            with patch("video_processor.shutil.which", return_value="/usr/bin/ffprobe"), patch(
                "video_processor.subprocess.run",
                return_value=_FakeCompletedProcess(0, stdout=ffprobe_json),
            ):
                meta = probe_video_file(mp4)

            self.assertEqual(meta.width, 1280)
            self.assertEqual(meta.height, 704)
            self.assertEqual(meta.fps, 24.0)
            self.assertEqual(meta.duration_seconds, 5.042)
            self.assertEqual(meta.video_codec, "h264")
            self.assertEqual(meta.audio_codec, "aac")
            self.assertTrue(meta.has_audio)

    def test_probe_rejects_corrupt_mp4(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp) / "corrupt.mp4"
            bad.write_bytes(b"not a real mp4")
            with patch("video_processor.shutil.which", return_value="/usr/bin/ffprobe"), patch(
                "video_processor.subprocess.run",
                return_value=_FakeCompletedProcess(1, stderr="Invalid data found"),
            ):
                with self.assertRaises(VideoProcessingError) as ctx:
                    probe_video_file(bad)
            self.assertEqual(ctx.exception.code, "INVALID_MP4_OUTPUT")

    def test_ensure_playable_mp4_without_ffmpeg_keeps_valid_mp4(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            mp4 = tmp_path / "clip.mp4"
            mp4.write_bytes(b"fake-mp4-bytes")
            ffprobe_json = json.dumps(
                {
                    "streams": [{"codec_type": "video", "codec_name": "h264", "width": 1280, "height": 704, "avg_frame_rate": "24/1"}],
                    "format": {"duration": "5.0"},
                }
            )
            with patch("video_processor.shutil.which", side_effect=lambda b: "/usr/bin/ffprobe" if b == "ffprobe" else None), patch(
                "video_processor.subprocess.run",
                return_value=_FakeCompletedProcess(0, stdout=ffprobe_json),
            ):
                meta, remuxed = ensure_playable_mp4(mp4, tmp_path, enforce_faststart=True)
            self.assertFalse(remuxed)
            self.assertEqual(meta.file_path, mp4)

    def _probe_json(self, *, with_audio: bool) -> str:
        streams = [
            {
                "codec_type": "video",
                "codec_name": "h264",
                "width": 1280,
                "height": 704,
                "avg_frame_rate": "24/1",
            }
        ]
        if with_audio:
            streams.append({"codec_type": "audio", "codec_name": "aac"})
        return json.dumps({"streams": streams, "format": {"duration": "5.042"}})

    def test_audio_is_retained_by_default(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            mp4 = tmp_path / "clip.mp4"
            mp4.write_bytes(b"fake-mp4-bytes")
            calls: list[list[str]] = []

            def fake_run(cmd, **_kwargs):
                calls.append(list(cmd))
                if cmd[0] == "ffmpeg":
                    Path(cmd[-1]).write_bytes(b"remuxed-mp4")
                    return _FakeCompletedProcess(0)
                return _FakeCompletedProcess(0, stdout=self._probe_json(with_audio=True))

            with patch("video_processor.shutil.which", return_value="/usr/bin/ffmpeg"), patch(
                "video_processor.subprocess.run", side_effect=fake_run
            ):
                meta, remuxed = ensure_playable_mp4(mp4, tmp_path, enforce_faststart=True)

            self.assertTrue(remuxed)
            self.assertTrue(meta.has_audio)
            ffmpeg_cmd = next(c for c in calls if c[0] == "ffmpeg")
            self.assertNotIn("-an", ffmpeg_cmd)
            self.assertIn("+faststart", ffmpeg_cmd)

    def test_audio_strip_mode_removes_audio_stream(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            mp4 = tmp_path / "clip.mp4"
            mp4.write_bytes(b"fake-mp4-bytes")
            calls: list[list[str]] = []
            responses = [
                _FakeCompletedProcess(0, stdout=self._probe_json(with_audio=True)),
                _FakeCompletedProcess(0),
                _FakeCompletedProcess(0, stdout=self._probe_json(with_audio=False)),
            ]

            def fake_run(cmd, **_kwargs):
                calls.append(list(cmd))
                if cmd[0] == "ffmpeg":
                    Path(cmd[-1]).write_bytes(b"remuxed-mp4-no-audio")
                return responses.pop(0)

            with patch("video_processor.shutil.which", return_value="/usr/bin/ffmpeg"), patch(
                "video_processor.subprocess.run", side_effect=fake_run
            ):
                meta, remuxed = ensure_playable_mp4(
                    mp4, tmp_path, enforce_faststart=False, keep_audio=False
                )

            self.assertTrue(remuxed)
            self.assertFalse(meta.has_audio)
            self.assertIsNone(meta.audio_codec)
            ffmpeg_cmd = next(c for c in calls if c[0] == "ffmpeg")
            self.assertIn("-an", ffmpeg_cmd)

    def test_audio_strip_without_ffmpeg_fails_instead_of_keeping_audio(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            mp4 = tmp_path / "clip.mp4"
            mp4.write_bytes(b"fake-mp4-bytes")
            with patch(
                "video_processor.shutil.which",
                side_effect=lambda b: "/usr/bin/ffprobe" if b == "ffprobe" else None,
            ), patch(
                "video_processor.subprocess.run",
                return_value=_FakeCompletedProcess(0, stdout=self._probe_json(with_audio=True)),
            ):
                with self.assertRaises(VideoProcessingError) as ctx:
                    ensure_playable_mp4(mp4, tmp_path, enforce_faststart=False, keep_audio=False)
            self.assertEqual(ctx.exception.code, "FFMPEG_MISSING")

    def test_geometry_check_accepts_expected_dimensions(self) -> None:
        meta = probe_video_file_result = None  # noqa: F841 - clarity for readers
        with tempfile.TemporaryDirectory() as tmp:
            mp4 = Path(tmp) / "clip.mp4"
            mp4.write_bytes(b"fake-mp4-bytes")
            with patch("video_processor.shutil.which", return_value="/usr/bin/ffprobe"), patch(
                "video_processor.subprocess.run",
                return_value=_FakeCompletedProcess(0, stdout=self._probe_json(with_audio=True)),
            ):
                meta = probe_video_file(mp4)
        check_output_matches_request(meta, width=1280, height=704, fps=24.0)

    def test_geometry_check_rejects_wrong_resolution_and_fps(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            mp4 = Path(tmp) / "clip.mp4"
            mp4.write_bytes(b"fake-mp4-bytes")
            with patch("video_processor.shutil.which", return_value="/usr/bin/ffprobe"), patch(
                "video_processor.subprocess.run",
                return_value=_FakeCompletedProcess(0, stdout=self._probe_json(with_audio=True)),
            ):
                meta = probe_video_file(mp4)
        with self.assertRaises(VideoProcessingError) as ctx:
            check_output_matches_request(meta, width=704, height=1280, fps=24.0)
        self.assertEqual(ctx.exception.code, "UNEXPECTED_VIDEO_RESOLUTION")
        with self.assertRaises(VideoProcessingError) as ctx:
            check_output_matches_request(meta, width=1280, height=704, fps=30.0)
        self.assertEqual(ctx.exception.code, "UNEXPECTED_FRAME_RATE")


if __name__ == "__main__":
    unittest.main()
