"""ComfyUI MP4 output extraction, FFprobe validation, and faststart remuxing."""

from __future__ import annotations

import json
import shutil
import subprocess
from dataclasses import dataclass
from fractions import Fraction
from pathlib import Path
from typing import Any

VIDEO_EXTENSIONS = {".mp4", ".mov", ".webm", ".mkv"}
STILL_IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp", ".bmp"}


class VideoProcessingError(RuntimeError):
    """Raised when no valid playable MP4 output can be extracted or verified."""

    def __init__(self, code: str, message: str, details: dict | None = None) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.details = details or {}


@dataclass(frozen=True)
class ComfyOutputRef:
    """Reference to a ComfyUI output artifact reported in /history/{prompt_id}."""

    node_id: str
    output_key: str
    filename: str
    subfolder: str
    folder_type: str


@dataclass(frozen=True)
class ProbedVideoMetadata:
    """Verified media metadata extracted by FFprobe."""

    file_path: Path
    file_size_bytes: int
    duration_seconds: float
    width: int
    height: int
    fps: float
    video_codec: str
    audio_codec: str | None
    has_audio: bool


def extract_video_outputs(prompt_history: dict[str, Any]) -> list[ComfyOutputRef]:
    """Extract video output descriptors from ComfyUI prompt history.

    ComfyUI's SaveVideo / PreviewVideo nodes emit video files inside `images`
    (with `"animated": (True,)`), while custom nodes may emit under `videos` or
    `gifs`. This function inspects all three collections and filters to video
    extensions while skipping temp previews and static images.
    """
    outputs = prompt_history.get("outputs") or {}
    if not isinstance(outputs, dict):
        return []

    found: list[ComfyOutputRef] = []
    for node_id, node_output in outputs.items():
        if not isinstance(node_output, dict):
            continue
        for key in ("videos", "gifs", "images"):
            items = node_output.get(key)
            if not isinstance(items, list):
                continue
            for item in items:
                if not isinstance(item, dict):
                    continue
                filename = str(item.get("filename") or "").strip()
                folder_type = str(item.get("type") or "output").strip()
                subfolder = str(item.get("subfolder") or "").strip()
                if not filename or folder_type == "temp":
                    continue
                suffix = Path(filename).suffix.lower()
                if suffix in VIDEO_EXTENSIONS:
                    found.append(
                        ComfyOutputRef(
                            node_id=str(node_id),
                            output_key=key,
                            filename=filename,
                            subfolder=subfolder,
                            folder_type=folder_type,
                        )
                    )
                elif suffix in STILL_IMAGE_EXTENSIONS:
                    continue
    return found


def _parse_fps(rate_str: str | None) -> float:
    if not rate_str or rate_str == "0/0":
        return 0.0
    try:
        return round(float(Fraction(rate_str)), 3)
    except Exception:
        return 0.0


def probe_video_file(video_path: Path) -> ProbedVideoMetadata:
    """Validate a video file via ffprobe and extract verified stream metadata."""
    if not video_path.is_file():
        raise VideoProcessingError(
            "VIDEO_FILE_MISSING",
            f"Generated video file not found at {video_path}.",
        )
    file_size = video_path.stat().st_size
    if file_size <= 0:
        raise VideoProcessingError(
            "EMPTY_VIDEO_FILE",
            f"Generated video file {video_path.name} is empty (0 bytes).",
        )

    if shutil.which("ffprobe") is None:
        raise VideoProcessingError(
            "FFPROBE_MISSING",
            "ffprobe binary is not available on PATH to verify MP4 output.",
        )

    cmd = [
        "ffprobe",
        "-v",
        "error",
        "-print_format",
        "json",
        "-show_format",
        "-show_streams",
        str(video_path),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30, check=False)
    if proc.returncode != 0:
        raise VideoProcessingError(
            "INVALID_MP4_OUTPUT",
            f"ffprobe rejected generated video {video_path.name}.",
            {"stderr": proc.stderr.strip()[:500]},
        )

    try:
        probe_data = json.loads(proc.stdout or "{}")
    except json.JSONDecodeError as exc:
        raise VideoProcessingError(
            "FFPROBE_PARSE_ERROR",
            f"Could not parse ffprobe output for {video_path.name}: {exc}",
        ) from exc

    streams = probe_data.get("streams") or []
    fmt = probe_data.get("format") or {}

    video_stream = next((s for s in streams if s.get("codec_type") == "video"), None)
    if video_stream is None:
        raise VideoProcessingError(
            "NO_VIDEO_STREAM",
            f"Generated file {video_path.name} contains no video stream.",
        )

    width = int(video_stream.get("width") or 0)
    height = int(video_stream.get("height") or 0)
    if width <= 0 or height <= 0:
        raise VideoProcessingError(
            "INVALID_VIDEO_DIMENSIONS",
            f"Invalid video dimensions ({width}x{height}) in {video_path.name}.",
        )

    duration_raw = fmt.get("duration") or video_stream.get("duration") or 0
    try:
        duration_seconds = round(float(duration_raw), 3)
    except (TypeError, ValueError):
        duration_seconds = 0.0
    if duration_seconds <= 0.0:
        raise VideoProcessingError(
            "INVALID_VIDEO_DURATION",
            f"Generated MP4 {video_path.name} has non-positive duration ({duration_seconds}).",
        )

    fps = _parse_fps(
        video_stream.get("avg_frame_rate") or video_stream.get("r_frame_rate")
    )
    audio_stream = next((s for s in streams if s.get("codec_type") == "audio"), None)

    return ProbedVideoMetadata(
        file_path=video_path,
        file_size_bytes=file_size,
        duration_seconds=duration_seconds,
        width=width,
        height=height,
        fps=fps,
        video_codec=str(video_stream.get("codec_name") or "unknown"),
        audio_codec=str(audio_stream.get("codec_name")) if audio_stream else None,
        has_audio=audio_stream is not None,
    )


def check_output_matches_request(
    meta: ProbedVideoMetadata,
    *,
    width: int,
    height: int,
    fps: float,
    fps_tolerance: float = 0.5,
) -> None:
    """Fail when the generated MP4 does not match the requested geometry or frame rate."""
    if meta.width != width or meta.height != height:
        raise VideoProcessingError(
            "UNEXPECTED_VIDEO_RESOLUTION",
            f"Generated video is {meta.width}x{meta.height}, but the request was "
            f"{width}x{height}. The job is not reported as successful.",
            {"actual": f"{meta.width}x{meta.height}", "expected": f"{width}x{height}"},
        )
    if meta.fps and abs(meta.fps - fps) > fps_tolerance:
        raise VideoProcessingError(
            "UNEXPECTED_FRAME_RATE",
            f"Generated video is {meta.fps:g} fps, but the request was {fps:g} fps.",
            {"actual_fps": meta.fps, "expected_fps": fps},
        )


def ensure_playable_mp4(
    input_path: Path,
    work_dir: Path,
    *,
    enforce_faststart: bool = True,
    keep_audio: bool = True,
) -> tuple[ProbedVideoMetadata, bool]:
    """Verify the generated video is a playable MP4 and optionally remux with faststart.

    When `keep_audio` is False the generated audio stream is removed. Audio is
    retained by default. Returns (ProbedVideoMetadata, remuxed_bool).
    """
    initial_meta = probe_video_file(input_path)

    must_drop_audio = not keep_audio and initial_meta.has_audio
    needs_remux = (
        enforce_faststart or input_path.suffix.lower() != ".mp4" or must_drop_audio
    )
    if not needs_remux:
        return initial_meta, False

    if shutil.which("ffmpeg") is None:
        if input_path.suffix.lower() != ".mp4" or must_drop_audio:
            raise VideoProcessingError(
                "FFMPEG_MISSING",
                "ffmpeg binary is required to remux the output to MP4 or to strip audio.",
            )
        return initial_meta, False

    output_mp4 = work_dir / f"{input_path.stem}_faststart.mp4"
    cmd = [
        "ffmpeg",
        "-y",
        "-v",
        "error",
        "-i",
        str(input_path),
        "-c",
        "copy",
    ]
    if not keep_audio:
        cmd.append("-an")
    cmd.extend(["-movflags", "+faststart", str(output_mp4)])
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=60, check=False)
    if proc.returncode != 0:
        raise VideoProcessingError(
            "FFMPEG_REMUX_FAILED",
            f"ffmpeg faststart remux failed for {input_path.name}.",
            {"stderr": proc.stderr.strip()[:500]},
        )

    remuxed_meta = probe_video_file(output_mp4)
    if not keep_audio and remuxed_meta.has_audio:
        raise VideoProcessingError(
            "AUDIO_STRIP_FAILED",
            f"AUDIO_MODE=strip, but {output_mp4.name} still contains an audio stream.",
        )
    return remuxed_meta, True
