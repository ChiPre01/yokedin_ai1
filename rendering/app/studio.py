"""Yoked In Studio (the timeline editor) rendered in the container.

Movie Studio exports by sending a scene manifest; a Studio project is a
different model - tracks, clips, trims, transitions, effects, masks, text,
keyframes and colour grades. This module is a port of
``lib/studio/engine/studio_frame_renderer.dart`` so a Studio export never has
to render or encode on the user's device, which is what overheated phones and
crashed the app.

The pipeline is the same shape as the movie renderer:

    project JSON + uploaded media  ->  PIL frame  ->  rawvideo stdin  ->  MP4

Audio is *not* re-mixed here: the app already mixes the timeline with
``StudioAudioEngine`` (cheap, and it uses the same ducking/fades as the
preview). The mixed WAV is uploaded like any other asset, so this module only
has to keep it in sync with the picture length.

Geometry, easing, colour matrices and the LUT definitions are copied from the
Dart source on purpose. If the preview and the export ever disagree, the
finished file is the thing the user keeps, so the export is the one pinned
here and the test suite checks the numbers.
"""

from __future__ import annotations

import math
import random
import re
import subprocess
import time
from dataclasses import dataclass, field
from pathlib import Path
from threading import Event
from typing import Callable

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

from .assets import AssetError, AssetStore
from .config import Settings
from .renderer import (
    RenderCancelled,
    RenderFailed,
    RenderResult,
    _first_stream,
    _tail,
    _terminate,
    probe,
)
from .schemas import ManifestError

ProgressCallback = Callable[[float, str], None]

# ---------------------------------------------------------------------------
# Limits
# ---------------------------------------------------------------------------

MIN_DURATION_MS = 200
MAX_DURATION_MS = 30 * 60 * 1000
MAX_FRAMES = 108_000
MAX_TRACKS = 24
MAX_CLIPS = 2_000
MAX_VIDEO_FRAMES = 12_000
MAX_VIDEO_EDGE = 1920

_SAFE_ASSET_ID = re.compile(r"^[A-Za-z0-9_-]{1,128}$")

FONT_DIR = Path("/usr/share/fonts/truetype/dejavu")
EMOJI_FONT = Path("/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf")


# ---------------------------------------------------------------------------
# Manifest
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class StudioOutput:
    width: int
    height: int
    fps: int
    videoBitrateKbps: int
    audioBitrateKbps: int
    includeAudio: bool


@dataclass
class StudioManifest:
    """``kind: "studio"`` - a serialised StudioProject plus its uploads."""

    title: str
    output: StudioOutput
    duration_ms: int
    background: int
    tracks: list[dict]
    assets: dict[str, str]
    audio_asset_id: str = ""
    warnings: list[str] = field(default_factory=list)

    kind = "studio"

    # -- helpers (the job manager treats every manifest the same) -----------

    def total_duration_ms(self) -> int:
        return self.duration_ms

    def model_dump(self) -> dict:
        """The stored form, mirroring pydantic's ``model_dump``.

        The job store keeps the original manifest so a failed job can be
        re-submitted, so this must stay JSON-serialisable.
        """
        return {
            "kind": "studio",
            "schemaVersion": 1,
            "title": self.title,
            "output": {
                "width": self.output.width,
                "height": self.output.height,
                "fps": self.output.fps,
                "videoKbps": self.output.videoBitrateKbps,
                "audioKbps": self.output.audioBitrateKbps,
                "includeAudio": self.output.includeAudio,
            },
            "durationMs": self.duration_ms,
            "backgroundColor": self.background,
            "assets": dict(self.assets),
            "audioAssetId": self.audio_asset_id,
            "tracks": self.tracks,
        }

    def asset_references(self) -> list[tuple[str, str]]:
        found: list[tuple[str, str]] = []
        for local_id, asset_id in self.assets.items():
            found.append((asset_id, f"media {local_id}"))
        if self.audio_asset_id:
            found.append((self.audio_asset_id, "studio audio mix"))
        return found

    # -- parsing ------------------------------------------------------------

    @classmethod
    def from_dict(cls, data: object) -> "StudioManifest":
        if not isinstance(data, dict):
            raise ManifestError("the studio manifest must be a JSON object")

        output = data.get("output") if isinstance(data.get("output"), dict) else data
        width = _bounded_int(output.get("width"), 1080, 64, 3840, "width")
        height = _bounded_int(output.get("height"), 1920, 64, 3840, "height")
        if width % 2 or height % 2:
            raise ManifestError(
                "width and height must be even: H.264 4:2:0 cannot store an "
                "odd size"
            )
        fps = _bounded_int(output.get("fps"), 30, 6, 60, "fps")

        duration = _bounded_int(
            data.get("durationMs"), 0, MIN_DURATION_MS, MAX_DURATION_MS, "durationMs"
        )
        if duration <= 0:
            raise ManifestError("the project has no length yet")

        frames = math.ceil(duration * fps / 1000)
        if frames > MAX_FRAMES:
            raise ManifestError(
                f"the project is {frames} frames; the limit is {MAX_FRAMES}"
            )

        tracks = data.get("tracks")
        if not isinstance(tracks, list) or not tracks:
            raise ManifestError("the project has no tracks")
        if len(tracks) > MAX_TRACKS:
            raise ManifestError(f"a project may have at most {MAX_TRACKS} tracks")

        clip_total = 0
        clean_tracks: list[dict] = []
        for index, track in enumerate(tracks):
            if not isinstance(track, dict):
                raise ManifestError(f"track {index} is not an object")
            raw_clips = track.get("clips")
            clips = [clip for clip in raw_clips if isinstance(clip, dict)] \
                if isinstance(raw_clips, list) else []
            clip_total += len(clips)
            clean_tracks.append(
                {
                    "kind": str(track.get("kind") or "video"),
                    "visible": track.get("visible") is not False,
                    "clips": clips,
                }
            )
        if clip_total > MAX_CLIPS:
            raise ManifestError(f"the project has more than {MAX_CLIPS} clips")

        assets_raw = data.get("assets")
        assets: dict[str, str] = {}
        if isinstance(assets_raw, dict):
            for local_id, asset_id in assets_raw.items():
                key = str(local_id)
                value = str(asset_id or "")
                if not _SAFE_ASSET_ID.match(key):
                    continue
                if value:
                    assets[key] = value

        audio_id = str(data.get("audioAssetId") or "").strip()

        title = _clean_title(str(data.get("title") or "Yoked In Studio"))

        return cls(
            title=title,
            output=StudioOutput(
                width=width,
                height=height,
                fps=fps,
                videoBitrateKbps=_bounded_int(
                    output.get("videoKbps"), 8000, 500, 40_000, "videoKbps"
                ),
                audioBitrateKbps=_bounded_int(
                    output.get("audioKbps"), 160, 32, 512, "audioKbps"
                ),
                includeAudio=output.get("includeAudio") is not False
                and bool(audio_id),
            ),
            duration_ms=duration,
            background=_bounded_int(
                data.get("backgroundColor"), 0xFF000000, 0, 0xFFFFFFFF, "color"
            ),
            tracks=clean_tracks,
            assets=assets,
            audio_asset_id=audio_id,
        )


def _bounded_int(value: object, default: int, low: int, high: int, name: str) -> int:
    if value is None or value == "":
        return default
    try:
        number = int(float(value))  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return default
    if number < low or number > high:
        raise ManifestError(f"{name} must be between {low} and {high}")
    return number


def _clean_title(value: str) -> str:
    cleaned = "".join(character for character in value if character.isprintable())
    return (cleaned.strip() or "Yoked In Studio")[:120]


# ---------------------------------------------------------------------------
# Easing / keyframes (mirrors StudioEasing + StudioKeyframes)
# ---------------------------------------------------------------------------


def _ease(kind: str, t: float) -> float:
    x = _clamp(t, 0.0, 1.0)
    if kind == "linear":
        return x
    if kind == "ease_in":
        return x * x
    if kind == "ease_out":
        return 1 - (1 - x) * (1 - x)
    if kind == "hold":
        return 1.0 if x >= 1 else 0.0
    if kind == "bounce_out":
        n1, d1 = 7.5625, 2.75
        if x < 1 / d1:
            return n1 * x * x
        if x < 2 / d1:
            y = x - 1.5 / d1
            return n1 * y * y + 0.75
        if x < 2.5 / d1:
            y = x - 2.25 / d1
            return n1 * y * y + 0.9375
        y = x - 2.625 / d1
        return n1 * y * y + 0.984375
    if kind == "elastic_out":
        if x == 0 or x == 1:
            return x
        return (
            math.pow(2, -10 * x) * math.sin((x * 10 - 0.75) * (2 * math.pi / 3)) + 1
        )
    # ease_in_out
    return 2 * x * x if x < 0.5 else 1 - math.pow(-2 * x + 2, 2) / 2


def _keyframe_value(clip: dict, prop: str, fallback: float, local_ms: int) -> float:
    frames = (clip.get("keyframes") or {}).get(prop)
    if not isinstance(frames, list) or not frames:
        return fallback
    points = [
        frame
        for frame in frames
        if isinstance(frame, dict) and frame.get("t") is not None
    ]
    if not points:
        return fallback
    points.sort(key=lambda frame: float(frame.get("t") or 0))
    if len(points) == 1:
        return (
            float(points[0].get("v") or 0)
            if local_ms >= float(points[0].get("t") or 0)
            else fallback
        )

    first, last = points[0], points[-1]
    if local_ms <= float(first.get("t") or 0):
        return float(first.get("v") or 0)
    if local_ms >= float(last.get("t") or 0):
        return float(last.get("v") or 0)

    for index in range(len(points) - 1):
        start, end = points[index], points[index + 1]
        start_t = float(start.get("t") or 0)
        end_t = float(end.get("t") or 0)
        if start_t <= local_ms <= end_t:
            span = end_t - start_t
            if span <= 0:
                return float(end.get("v") or 0)
            progress = (local_ms - start_t) / span
            start_v = float(start.get("v") or 0)
            end_v = float(end.get("v") or 0)
            return start_v + (end_v - start_v) * _ease(
                str(end.get("e") or "ease_in_out"), progress
            )
    return float(last.get("v") or 0)


def _clip_at(track: dict, time_ms: int) -> dict | None:
    for clip in track.get("clips") or []:
        start = _int(clip.get("startMs"))
        duration = _int(clip.get("durationMs"), 3000)
        if start <= time_ms < start + duration:
            return clip
    return None


def _previous_clip(track: dict, clip: dict) -> dict | None:
    start = _int(clip.get("startMs"))
    best: dict | None = None
    best_end = -1
    for other in track.get("clips") or []:
        if other is clip:
            continue
        end = _int(other.get("startMs")) + _int(other.get("durationMs"))
        if end > start:
            continue
        if end > best_end:
            best, best_end = other, end
    return best


def _int(value: object, default: int = 0) -> int:
    try:
        return int(round(float(value)))  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return default


def _float(value: object, default: float = 0.0) -> float:
    try:
        number = float(value)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return default
    return number if math.isfinite(number) else default


def _clamp(value: float, low: float, high: float) -> float:
    return low if value < low else high if value > high else value


# ---------------------------------------------------------------------------
# Colour
# ---------------------------------------------------------------------------


def _argb(value: object) -> tuple[int, int, int, int]:
    raw = _int(value) & 0xFFFFFFFF
    return ((raw >> 16) & 255, (raw >> 8) & 255, raw & 255, (raw >> 24) & 255)


IDENTITY_MATRIX = [
    1, 0, 0, 0, 0,
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0,
]

LUT_MATRICES: dict[str, list[float]] = {
    "cinematic": [
        1.04, 0.0, 0.0, 0.0, -4,
        0.0, 1.01, 0.0, 0.0, -2,
        0.0, 0.0, 0.98, 0.0, 6,
        0, 0, 0, 1, 0,
    ],
    "warm": [
        1.06, 0.02, 0.0, 0.0, 6,
        0.01, 1.02, 0.0, 0.0, 2,
        0.0, 0.0, 0.92, 0.0, -4,
        0, 0, 0, 1, 0,
    ],
    "cool": [
        0.94, 0.0, 0.02, 0.0, -6,
        0.0, 1.0, 0.03, 0.0, 0,
        0.0, 0.02, 1.07, 0.0, 8,
        0, 0, 0, 1, 0,
    ],
    "vintage": [
        0.95, 0.08, 0.05, 0.0, 6,
        0.05, 0.92, 0.05, 0.0, 4,
        0.04, 0.08, 0.82, 0.0, 0,
        0, 0, 0, 1, 0,
    ],
    "noir": [
        0.35, 0.5, 0.12, 0.0, -6,
        0.35, 0.5, 0.12, 0.0, -6,
        0.35, 0.5, 0.12, 0.0, -6,
        0, 0, 0, 1, 0,
    ],
    "vivid": [
        1.16, -0.06, -0.04, 0.0, -4,
        -0.04, 1.14, -0.04, 0.0, -4,
        -0.04, -0.06, 1.16, 0.0, -4,
        0, 0, 0, 1, 0,
    ],
    "faded": [
        0.86, 0.04, 0.04, 0.0, 16,
        0.04, 0.86, 0.04, 0.0, 16,
        0.04, 0.04, 0.86, 0.0, 16,
        0, 0, 0, 1, 0,
    ],
    "teal_orange": [
        1.08, 0.04, -0.04, 0.0, 2,
        0.0, 1.0, 0.02, 0.0, 0,
        -0.04, 0.06, 1.06, 0.0, 2,
        0, 0, 0, 1, 0,
    ],
    "cyberpunk": [
        0.98, 0.0, 0.14, 0.0, 4,
        0.0, 0.92, 0.08, 0.0, -2,
        0.14, 0.02, 1.12, 0.0, 8,
        0, 0, 0, 1, 0,
    ],
}


def _multiply(a: list[float], b: list[float]) -> list[float]:
    out = [0.0] * 20
    for row in range(4):
        for column in range(4):
            total = 0.0
            for k in range(4):
                total += a[row * 5 + k] * b[k * 5 + column]
            out[row * 5 + column] = total
        offset = a[row * 5 + 4]
        for k in range(4):
            offset += a[row * 5 + k] * b[k * 5 + 4]
        out[row * 5 + 4] = offset
    return out


def _scale_matrix(factor: float) -> list[float]:
    return [
        factor, 0, 0, 0, 0,
        0, factor, 0, 0, 0,
        0, 0, factor, 0, 0,
        0, 0, 0, 1, 0,
    ]


def _offset_matrix(amount: float) -> list[float]:
    return [
        1, 0, 0, 0, amount,
        0, 1, 0, 0, amount,
        0, 0, 1, 0, amount,
        0, 0, 0, 1, 0,
    ]


def _contrast_matrix(factor: float) -> list[float]:
    lift = 128 * (1 - factor)
    return [
        factor, 0, 0, 0, lift,
        0, factor, 0, 0, lift,
        0, 0, factor, 0, lift,
        0, 0, 0, 1, 0,
    ]


def _saturation_matrix(factor: float) -> list[float]:
    lr, lg, lb = 0.2126, 0.7152, 0.0722
    inverse = 1 - factor
    return [
        lr * inverse + factor, lg * inverse, lb * inverse, 0, 0,
        lr * inverse, lg * inverse + factor, lb * inverse, 0, 0,
        lr * inverse, lg * inverse, lb * inverse + factor, 0, 0,
        0, 0, 0, 1, 0,
    ]


def _channel_matrix(r: float, g: float, b: float) -> list[float]:
    return [
        r, 0, 0, 0, 0,
        0, g, 0, 0, 0,
        0, 0, b, 0, 0,
        0, 0, 0, 1, 0,
    ]


def color_matrix(grade: dict) -> list[float]:
    """The single 4x5 matrix that carries a clip's colour grade."""
    exposure = _float(grade.get("exposure"))
    brightness = _float(grade.get("brightness"))
    contrast = _float(grade.get("contrast"))
    saturation = _float(grade.get("saturation"))
    temperature = _float(grade.get("temperature"))
    tint = _float(grade.get("tint"))
    shadows = _float(grade.get("shadows"))
    highlights = _float(grade.get("highlights"))
    fade = _float(grade.get("fade"))
    lut = str(grade.get("lut") or "none")

    matrix = list(IDENTITY_MATRIX)

    if exposure != 0:
        matrix = _multiply(_scale_matrix(1 + exposure * 0.8), matrix)
    if brightness != 0:
        matrix = _multiply(_offset_matrix(brightness * 90), matrix)
    if contrast != 0:
        matrix = _multiply(_contrast_matrix(1 + contrast * 0.9), matrix)
    if saturation != 0:
        matrix = _multiply(_saturation_matrix(1 + saturation), matrix)
    if temperature != 0:
        matrix = _multiply(
            _channel_matrix(1 + temperature * 0.22, 1, 1 - temperature * 0.22),
            matrix,
        )
    if tint != 0:
        matrix = _multiply(
            _channel_matrix(1 - tint * 0.1, 1 + tint * 0.2, 1 - tint * 0.1), matrix
        )
    if shadows != 0:
        matrix = _multiply(_offset_matrix(shadows * 45), matrix)
    if highlights != 0:
        matrix = _multiply(
            _multiply(
                _scale_matrix(1 + highlights * 0.18),
                _offset_matrix(-highlights * 12),
            ),
            matrix,
        )
    if fade > 0:
        matrix = _multiply(
            _multiply(_offset_matrix(fade * 34), _contrast_matrix(1 - fade * 0.3)),
            matrix,
        )

    lut_matrix = LUT_MATRICES.get(lut, IDENTITY_MATRIX)
    return _multiply(lut_matrix, matrix)


def _is_neutral_grade(grade: dict) -> bool:
    return all(
        _float(grade.get(key)) == 0
        for key in (
            "brightness",
            "contrast",
            "saturation",
            "exposure",
            "temperature",
            "tint",
            "highlights",
            "shadows",
            "fade",
        )
    ) and str(grade.get("lut") or "none") in ("", "none")


def _apply_matrix(image: Image.Image, matrix: list[float]) -> Image.Image:
    """Applies a 4x5 colour matrix to an RGBA image, alpha untouched."""
    data = np.asarray(image, dtype=np.float32)
    rgb = data[:, :, :3]
    out = np.empty_like(rgb)
    for row in range(3):
        out[:, :, row] = (
            rgb[:, :, 0] * matrix[row * 5]
            + rgb[:, :, 1] * matrix[row * 5 + 1]
            + rgb[:, :, 2] * matrix[row * 5 + 2]
            + matrix[row * 5 + 4]
        )
    np.clip(out, 0, 255, out=out)
    data[:, :, :3] = out
    return Image.fromarray(data.astype(np.uint8), "RGBA")


# ---------------------------------------------------------------------------
# Geometry helpers
# ---------------------------------------------------------------------------


def _star_points(
    cx: float, cy: float, width: float, height: float, points: int, inner: float
) -> list[tuple[float, float]]:
    outer = min(width, height) / 2
    inner_radius = outer * inner
    path: list[tuple[float, float]] = []
    for index in range(points * 2):
        radius = outer if index % 2 == 0 else inner_radius
        angle = -math.pi / 2 + index * math.pi / points
        path.append((cx + math.cos(angle) * radius, cy + math.sin(angle) * radius))
    return path


def _heart_points(cx: float, cy: float, width: float, height: float) -> list[tuple[float, float]]:
    def cubic(p0, p1, p2, p3, steps: int = 18):
        for step in range(1, steps + 1):
            t = step / steps
            mt = 1 - t
            x = (
                mt ** 3 * p0[0]
                + 3 * mt * mt * t * p1[0]
                + 3 * mt * t * t * p2[0]
                + t ** 3 * p3[0]
            )
            y = (
                mt ** 3 * p0[1]
                + 3 * mt * mt * t * p1[1]
                + 3 * mt * t * t * p2[1]
                + t ** 3 * p3[1]
            )
            yield (x, y)

    start = (cx, cy + height * 0.34)
    points = [start]
    points.extend(
        cubic(
            start,
            (cx - width * 0.52, cy - height * 0.02),
            (cx - width * 0.28, cy - height * 0.5),
            (cx, cy - height * 0.18),
        )
    )
    points.extend(
        cubic(
            (cx, cy - height * 0.18),
            (cx + width * 0.28, cy - height * 0.5),
            (cx + width * 0.52, cy - height * 0.02),
            start,
        )
    )
    return points


def _mask_alpha(frame: tuple[float, float, float, float], mask: dict) -> Image.Image:
    """An L image the size of the frame, white where the clip shows."""
    left, top, width, height = frame
    pixel_w = max(1, int(round(width)))
    pixel_h = max(1, int(round(height)))
    mask_type = str(mask.get("type") or "none")
    roundness = _float(mask.get("roundness"), 0.12)

    image = Image.new("L", (pixel_w, pixel_h), 255 if mask_type in ("none", "rectangle") else 0)
    draw = ImageDraw.Draw(image)
    if mask_type in ("none", "rectangle"):
        return image

    if mask_type == "rounded":
        radius = min(pixel_w, pixel_h) * roundness
        draw.rounded_rectangle((0, 0, pixel_w - 1, pixel_h - 1), radius=radius, fill=255)
    elif mask_type == "circle":
        side = min(pixel_w, pixel_h)
        cx, cy = pixel_w / 2, pixel_h / 2
        draw.ellipse(
            (cx - side / 2, cy - side / 2, cx + side / 2, cy + side / 2), fill=255
        )
    elif mask_type == "ellipse":
        draw.ellipse((0, 0, pixel_w - 1, pixel_h - 1), fill=255)
    elif mask_type == "star":
        draw.polygon(
            _star_points(pixel_w / 2, pixel_h / 2, pixel_w, pixel_h, 5, 0.46), fill=255
        )
    elif mask_type == "heart":
        draw.polygon(_heart_points(pixel_w / 2, pixel_h / 2, pixel_w, pixel_h), fill=255)
    elif mask_type == "triangle":
        draw.polygon(
            [(pixel_w / 2, 0), (pixel_w - 1, pixel_h - 1), (0, pixel_h - 1)], fill=255
        )
    return image


def _blend(dest: Image.Image, sprite: Image.Image, x: float, y: float) -> None:
    """Alpha-composites a sprite at a possibly negative position."""
    if sprite.mode != "RGBA":
        sprite = sprite.convert("RGBA")
    left = int(round(x))
    top = int(round(y))
    source_x = max(0, -left)
    source_y = max(0, -top)
    dest_x = max(0, left)
    dest_y = max(0, top)
    width = min(sprite.width - source_x, dest.width - dest_x)
    height = min(sprite.height - source_y, dest.height - dest_y)
    if width <= 0 or height <= 0:
        return
    piece = sprite.crop((source_x, source_y, source_x + width, source_y + height))
    dest.alpha_composite(piece, dest=(dest_x, dest_y))


# ---------------------------------------------------------------------------
# Media
# ---------------------------------------------------------------------------


@dataclass
class VideoSequence:
    """One pre-extracted source range, sampled at a fixed rate."""

    frames: list[Path]
    source_fps: float
    trim_ms: int
    speed: float
    reversed: bool

    @property
    def count(self) -> int:
        return len(self.frames)

    def frame_for(self, clip: dict, local_ms: int) -> Image.Image | None:
        duration = _int(clip.get("durationMs"), 3000)
        local = max(0, min(duration, local_ms))
        offset = duration - local if self.reversed else local
        source_ms = self.trim_ms + offset * self.speed
        if not self.frames:
            return None
        index = int(round((source_ms - self.trim_ms) / 1000 * self.source_fps))
        index = max(0, min(self.count - 1, index))
        try:
            with Image.open(self.frames[index]) as handle:
                return handle.convert("RGBA")
        except OSError:
            return None


class StudioMedia:
    """Resolves a project's local asset ids to uploaded files."""

    def __init__(
        self,
        manifest: StudioManifest,
        assets: AssetStore,
        owner: str,
        videos: dict[str, VideoSequence],
        warnings: list[str],
    ):
        self.manifest = manifest
        self.assets = assets
        self.owner = owner
        self.videos = videos
        self.warnings = warnings
        self._stills: dict[str, Image.Image | None] = {}

    def _path(self, local_id: str) -> Path | None:
        asset_id = self.manifest.assets.get(local_id or "")
        if not asset_id:
            return None
        try:
            return self.assets.find(self.owner, asset_id)
        except AssetError:
            return None

    def still(self, local_id: str, max_width: int) -> Image.Image | None:
        key = f"{local_id}:{max_width}"
        if key in self._stills:
            return self._stills[key]

        path = self._path(local_id)
        image: Image.Image | None = None
        if path is not None:
            try:
                with Image.open(path) as handle:
                    handle.load()
                    image = handle.convert("RGBA")
                    if image.width > max_width:
                        height = int(round(image.height * max_width / image.width))
                        image = image.resize(
                            (max_width, max(1, height)), Image.LANCZOS
                        )
            except OSError as error:
                self.warnings.append(f"picture {local_id} could not be read: {error}")
                image = None
        else:
            self.warnings.append(f"picture {local_id} was not uploaded")

        self._stills[key] = image
        return image

    def video_frame(self, clip_id: str, clip: dict, local_ms: int) -> Image.Image | None:
        sequence = self.videos.get(clip_id)
        if sequence is None:
            return None
        return sequence.frame_for(clip, local_ms)


# ---------------------------------------------------------------------------
# Compositor
# ---------------------------------------------------------------------------


class StudioCompositor:
    """Paints one Studio frame at an exact timeline position."""

    def __init__(self, manifest: StudioManifest, media: StudioMedia):
        self.manifest = manifest
        self.media = media
        self.width = manifest.output.width
        self.height = manifest.output.height
        self.fps = manifest.output.fps
        self.duration_ms = manifest.duration_ms
        self.frames = max(1, math.ceil(self.duration_ms * self.fps / 1000))
        self._random = random.Random(7)
        self._grain: Image.Image | None = None
        self._fonts: dict[tuple[int, bool, bool], ImageFont.FreeTypeFont] = {}
        self._warnings: list[str] = []

    # -- timeline -----------------------------------------------------------

    @property
    def frame_count(self) -> int:
        return self.frames

    def frame_time_ms(self, index: int) -> int:
        return max(
            0, min(self.duration_ms, int(round(index * 1000 / self.fps)))
        )

    def frame_at(self, time_ms: int) -> Image.Image:
        background = _argb(self.manifest.background)[:3]
        canvas = Image.new("RGBA", (self.width, self.height), (*background, 255))

        for track in self.manifest.tracks:
            if track.get("kind") == "audio" or track.get("visible") is False:
                continue
            clip = _clip_at(track, time_ms)
            if clip is None:
                continue

            local = time_ms - _int(clip.get("startMs"))
            transition = clip.get("transition") or {}
            kind = str(transition.get("type") or "cut")
            duration = min(
                _int(transition.get("durationMs"), 0),
                max(0, _int(clip.get("durationMs"), 3000) // 3),
            )
            previous = _previous_clip(track, clip)

            if kind != "cut" and duration > 60 and local < duration and previous is not None:
                previous_layer = self._clip_layer(
                    previous, max(0, _int(previous.get("durationMs"), 3000) - 1)
                )
                if previous_layer is not None:
                    canvas.alpha_composite(previous_layer)
                self._paint_transition(canvas, clip, local, duration, kind)
            elif kind != "cut" and duration > 60 and local < duration:
                self._paint_transition(canvas, clip, local, duration, kind)
            else:
                layer = self._clip_layer(clip, local)
                if layer is not None:
                    canvas.alpha_composite(layer)

        return canvas.convert("RGB")

    # -- transitions --------------------------------------------------------

    def _paint_transition(
        self,
        canvas: Image.Image,
        clip: dict,
        local_ms: int,
        duration_ms: int,
        kind: str,
    ) -> None:
        p = _clamp(local_ms / duration_ms, 0.0, 1.0)
        layer = self._clip_layer(clip, local_ms)
        if layer is None:
            return

        if kind in ("dissolve", "fade"):
            _blend(canvas, _with_alpha(layer, p), 0, 0)
        elif kind in ("slide", "push"):
            _blend(canvas, layer, self.width * (1 - p), 0)
        elif kind == "wipe":
            _blend(canvas, _crop_x(layer, max(0.0, self.width * p)), 0, 0)
        elif kind == "zoom":
            centre = _mean_centre(self._frame_rect(clip))
            _blend(canvas, _with_alpha(_scale_about(layer, 1.28 - 0.28 * p, centre), p), 0, 0)
        elif kind == "spin":
            centre = (self.width / 2, self.height / 2)
            scaled = _scale_about(layer, 1.18 - 0.18 * p, centre)
            rotated = _rotate_about(scaled, -(1 - p) * math.degrees(1.0), centre)
            _blend(canvas, _with_alpha(rotated, p), 0, 0)
        elif kind == "blur":
            blurred = layer.filter(ImageFilter.GaussianBlur(radius=(1 - p) * 24))
            _blend(canvas, _with_alpha(blurred, p), 0, 0)
        elif kind == "flash":
            _blend(canvas, layer, 0, 0)
            flash = Image.new("RGBA", (self.width, self.height), (255, 255, 255, 0))
            alpha = int(255 * _clamp(math.sin(p * math.pi) * 0.9, 0.0, 1.0))
            ImageDraw.Draw(flash).rectangle(
                (0, 0, self.width, self.height), fill=(255, 255, 255, alpha)
            )
            _blend(canvas, flash, 0, 0)
        elif kind == "glitch":
            shifted = _with_alpha(layer, p)
            _blend(canvas, shifted, math.sin(p * 38) * 14 * (1 - p), 0)
            bars = Image.new("RGBA", (self.width, self.height), (0, 0, 0, 0))
            draw = ImageDraw.Draw(bars)
            for index in range(9):
                y = self._random.random() * self.height
                height = 2 + self._random.random() * 10
                alpha = int(255 * 0.22 * (1 - p))
                colour = (255, 255, 255, alpha) if index % 2 == 0 else (0, 0, 0, alpha)
                draw.rectangle((0, y, self.width, y + height), fill=colour)
            _blend(canvas, bars, 0, 0)
        elif kind == "mask_circle":
            mask = Image.new("L", (self.width, self.height), 0)
            radius = p * max(self.width, self.height) * 0.78
            ImageDraw.Draw(mask).ellipse(
                (
                    self.width / 2 - radius,
                    self.height / 2 - radius,
                    self.width / 2 + radius,
                    self.height / 2 + radius,
                ),
                fill=255,
            )
            _blend(canvas, _apply_alpha_mask(layer, mask), 0, 0)
        elif kind == "mask_star":
            mask = Image.new("L", (self.width, self.height), 0)
            size = p * max(self.width, self.height) * 1.5
            ImageDraw.Draw(mask).polygon(
                _star_points(self.width / 2, self.height / 2, size, size, 6, 0.52),
                fill=255,
            )
            _blend(canvas, _apply_alpha_mask(layer, mask), 0, 0)
        else:
            _blend(canvas, layer, 0, 0)

    # -- clips --------------------------------------------------------------

    def _frame_rect(self, clip: dict) -> tuple[float, float, float, float]:
        frame = (clip.get("transform") or {}).get("frame") or {}
        left = _float(frame.get("l")) * self.width
        top = _float(frame.get("t")) * self.height
        width = _float(frame.get("w"), 1) * self.width
        height = _float(frame.get("h"), 1) * self.height
        return (left, top, max(1.0, width), max(1.0, height))

    def _clip_layer(self, clip: dict, local_ms: int) -> Image.Image | None:
        transform = clip.get("transform") or {}
        base_opacity = _keyframe_value(
            clip, "opacity", _float(transform.get("opacity"), 1), local_ms
        )
        opacity = _clamp(base_opacity, 0.0, 1.0)
        if opacity <= 0.002:
            return None

        kind = str(clip.get("kind") or "video")
        if kind == "text":
            return self._text_layer(clip, local_ms, opacity)
        if kind == "shape":
            return self._shape_layer(clip, local_ms, opacity)

        source = self._source_image(clip, local_ms)
        if source is None:
            return None

        layer = Image.new("RGBA", (self.width, self.height), (0, 0, 0, 0))
        frame = self._frame_rect(clip)
        sigma = self._blur_sigma(clip, 0.0)

        self._draw_cover(layer, source, frame, clip, local_ms)

        glow = _effect(clip, "glow")
        if glow is not None:
            amount = _clamp(_float(glow.get("amount"), 0.5), 0.0, 1.0)
            glow_layer = Image.new("RGBA", (self.width, self.height), (0, 0, 0, 0))
            self._draw_cover(glow_layer, source, frame, clip, local_ms)
            blurred = glow_layer.filter(
                ImageFilter.GaussianBlur(radius=6 + amount * 26)
            )
            layer = ImageChops.add(layer, _with_alpha(blurred, amount * 0.65))

        chromatic = _effect(clip, "chromatic")
        if chromatic is not None:
            shift = 1 + _float(chromatic.get("amount"), 0.5) * 12
            red = Image.new("RGBA", (self.width, self.height), (0, 0, 0, 0))
            self._draw_cover(red, source, frame, clip, local_ms, dx=shift)
            blue = Image.new("RGBA", (self.width, self.height), (0, 0, 0, 0))
            self._draw_cover(blue, source, frame, clip, local_ms, dx=-shift)
            layer = ImageChops.add(layer, _only_channels(red, red=True))
            layer = ImageChops.add(layer, _only_channels(blue, red=False))

        self._draw_overlays(layer, frame, clip, local_ms)

        mask = clip.get("mask") or {}
        if str(mask.get("type") or "none") != "none":
            alpha = Image.new("L", (self.width, self.height), 0)
            shape = _mask_alpha(frame, mask)
            alpha.paste(shape, (int(round(frame[0])), int(round(frame[1]))))
            layer = _apply_alpha_mask(layer, alpha)

        grade = clip.get("grade") or {}
        if not _is_neutral_grade(grade):
            layer = _apply_matrix(layer, color_matrix(grade))

        if sigma > 0.05:
            layer = layer.filter(ImageFilter.GaussianBlur(radius=sigma))

        if opacity < 0.999:
            layer = _with_alpha(layer, opacity)

        return layer

    def _source_image(self, clip: dict, local_ms: int) -> Image.Image | None:
        kind = str(clip.get("kind") or "video")
        asset_id = str(clip.get("assetId") or "")
        if kind == "image":
            return self.media.still(asset_id, max(640, self.width))
        if kind == "video":
            clip_id = str(clip.get("id") or "")
            return self.media.video_frame(clip_id, clip, local_ms)
        return None

    def _blur_sigma(self, clip: dict, extra: float) -> float:
        sigma = extra
        blur = _effect(clip, "blur")
        if blur is not None:
            sigma += _float(blur.get("amount"), 0.5) * 18
        motion = _effect(clip, "motion_blur")
        if motion is not None:
            sigma += _float(motion.get("amount"), 0.5) * 8
        return sigma

    def _draw_cover(
        self,
        layer: Image.Image,
        source: Image.Image,
        frame: tuple[float, float, float, float],
        clip: dict,
        local_ms: int,
        dx: float = 0.0,
    ) -> None:
        transform = clip.get("transform") or {}
        crop = transform.get("crop") or {}
        width_fraction = max(0.05, min(1.0, 1 - _float(crop.get("l")) - _float(crop.get("r"))))
        height_fraction = max(0.05, min(1.0, 1 - _float(crop.get("t")) - _float(crop.get("b"))))
        source_left = source.width * _float(crop.get("l"))
        source_top = source.height * _float(crop.get("t"))
        source_width = max(1.0, source.width * width_fraction)
        source_height = max(1.0, source.height * height_fraction)

        sprite = source.crop(
            (
                int(source_left),
                int(source_top),
                int(source_left + source_width),
                int(source_top + source_height),
            )
        )
        distortion = _effect(clip, "distortion")
        grid = _clamp(_float(distortion.get("amount") if distortion else 0), 0.0, 1.0)

        ratio = sprite.width / sprite.height
        box_ratio = frame[2] / frame[3]
        if ratio > box_ratio:
            draw_height = frame[3]
            draw_width = draw_height * ratio
        else:
            draw_width = frame[2]
            draw_height = draw_width / ratio

        scale = _keyframe_value(clip, "scale", _float(transform.get("scale"), 1), local_ms)
        draw_width = max(1, int(round(draw_width * max(0.02, scale))))
        draw_height = max(1, int(round(draw_height * max(0.02, scale))))
        sprite = sprite.resize((draw_width, draw_height), Image.LANCZOS)

        if transform.get("flipH") is True:
            sprite = sprite.transpose(Image.FLIP_LEFT_RIGHT)
        if transform.get("flipV") is True:
            sprite = sprite.transpose(Image.FLIP_TOP_BOTTOM)

        if grid > 0:
            sprite = _distort(sprite, grid, local_ms)

        rotation = _keyframe_value(
            clip, "rotation", _float(transform.get("rotation")), local_ms
        )
        if abs(rotation) > 0.05:
            sprite = sprite.rotate(-rotation, expand=True, resample=Image.BICUBIC)

        centre_x = frame[0] + frame[2] / 2 + (
            _keyframe_value(clip, "x", _float(transform.get("x"), 0.5), local_ms) - 0.5
        ) * frame[2]
        centre_y = frame[1] + frame[3] / 2 + (
            _keyframe_value(clip, "y", _float(transform.get("y"), 0.5), local_ms) - 0.5
        ) * frame[3]

        _blend(layer, sprite, centre_x + dx * scale - sprite.width / 2, centre_y - sprite.height / 2)

    def _draw_overlays(
        self,
        layer: Image.Image,
        frame: tuple[float, float, float, float],
        clip: dict,
        local_ms: int,
    ) -> None:
        left, top, width, height = frame
        box = (
            int(round(left)),
            int(round(top)),
            int(round(left + width)),
            int(round(top + height)),
        )
        if box[2] <= box[0] or box[3] <= box[1]:
            return

        vignette = _effect(clip, "vignette")
        if vignette is not None:
            amount = _clamp(_float(vignette.get("amount"), 0.5), 0.0, 1.0)
            _blend(
                layer,
                _radial_mask(
                    box, (left + width / 2, top + height / 2),
                    max(width, height) * 0.62, amount * 0.85, 0.42,
                ),
                box[0],
                box[1],
            )

        grain = _effect(clip, "grain")
        if grain is not None:
            amount = _clamp(_float(grain.get("amount"), 0.5), 0.0, 1.0)
            texture = self._grain_texture().resize(
                (max(1, box[2] - box[0]), max(1, box[3] - box[1])), Image.BILINEAR
            ).convert("RGBA")
            region = layer.crop(box)
            region = ImageChops.overlay(region, texture)
            region = Image.blend(layer.crop(box), region, amount * 0.5)
            _blend(layer, region, box[0], box[1])

        relight = _effect(clip, "relight")
        if relight is not None:
            amount = _clamp(_float(relight.get("amount"), 0.5), 0.0, 1.0)
            flicker = 0.85 + 0.15 * math.sin((local_ms % 4000) / 4000 * math.pi * 2)
            _blend(
                layer,
                _radial_light(
                    box,
                    (left + width * 0.28, top + height * 0.2),
                    max(width, height) * 0.9,
                    amount * flicker,
                ),
                box[0],
                box[1],
            )

    def _grain_texture(self) -> Image.Image:
        if self._grain is not None:
            return self._grain
        edge = 192
        pixels = [
            90 + self._random.randrange(140) for _ in range(edge * edge * 3)
        ]
        texture = Image.new("RGB", (edge, edge))
        texture.putdata(
            [
                (pixels[index * 3], pixels[index * 3 + 1], pixels[index * 3 + 2])
                for index in range(edge * edge)
            ]
        )
        self._grain = texture
        return texture

    # -- text ---------------------------------------------------------------

    def _font(self, size: int, bold: bool, italic: bool) -> ImageFont.FreeTypeFont:
        key = (size, bold, italic)
        cached = self._fonts.get(key)
        if cached is not None:
            return cached

        name = "DejaVuSans"
        if bold and italic:
            name = "DejaVuSans-BoldOblique"
        elif bold:
            name = "DejaVuSans-Bold"
        elif italic:
            name = "DejaVuSans-Oblique"
        path = FONT_DIR / f"{name}.ttf"
        try:
            font = ImageFont.truetype(str(path), max(4, size))
        except OSError:
            try:
                font = ImageFont.truetype("DejaVuSans.ttf", max(4, size))
            except OSError:
                font = ImageFont.load_default()
        self._fonts[key] = font
        return font

    def _text_layer(self, clip: dict, local_ms: int, opacity: float) -> Image.Image | None:
        spec = clip.get("text") or {}
        frame = self._frame_rect(clip)
        scale = self.height / 1080
        raw = str(spec.get("text") or "Your text")
        text = raw.upper() if spec.get("uppercase") is True else raw

        alpha = opacity
        offset_x = 0.0
        offset_y = 0.0
        animation_scale = 1.0

        animation = str(spec.get("animation") or "none")
        anim_ms = min(700, max(120, _int(clip.get("durationMs"), 3000) // 3))
        p = _clamp(local_ms / anim_ms, 0.0, 1.0)

        if animation == "fade_in":
            alpha *= p
        elif animation == "slide_up":
            alpha *= p
            offset_y += (1 - p) * 60 * scale
        elif animation == "slide_left":
            alpha *= p
            offset_x += (1 - p) * 140 * scale
        elif animation == "pop":
            alpha *= min(1.0, p * 1.6)
            animation_scale = 0.72 + 0.28 * _ease("bounce_out", p)
        elif animation == "typewriter":
            count = max(0, min(len(text), int(len(text) * p)))
            text = text[:count]
        elif animation == "bounce":
            alpha *= min(1.0, p * 2)
            offset_y += -math.sin(p * math.pi * 2) * 22 * scale * (1 - p)
        elif animation == "zoom_in":
            alpha *= p
            animation_scale = 0.7 + 0.3 * _ease("ease_out", p)

        if not text.strip() or alpha <= 0.002:
            return None

        font_size = int(round(_clamp(_float(spec.get("size"), 42) * scale, 4, 400)))
        colour = _argb(spec.get("color"))
        align = str(spec.get("align") or "center")
        line_height = max(0.7, _float(spec.get("lineHeight"), 1.2))
        spacing = _float(spec.get("letterSpacing")) * scale
        font = self._font(font_size, spec.get("bold") is not False, spec.get("italic") is True)
        max_width = max(1.0, frame[2] * _clamp(_float(spec.get("maxWidth"), 0.9), 0.2, 1.0))

        lines = _wrap(text, font, max_width, spacing)
        widths = [
            sum(font.getlength(character) + spacing for character in line) - spacing
            if spacing
            else font.getlength(line)
            for line in lines
        ]
        block_width = max(1.0, max(widths))
        line_height_px = font_size * line_height
        block_height = max(1.0, line_height_px * len(lines))

        padding = int(16 * scale)
        background = _argb(spec.get("background"))
        canvas_w = int(math.ceil(block_width)) + padding * 2
        canvas_h = int(math.ceil(block_height)) + padding * 2
        sprite = Image.new("RGBA", (max(1, canvas_w), max(1, canvas_h)), (0, 0, 0, 0))
        draw = ImageDraw.Draw(sprite)

        if background[3] > 0:
            draw.rounded_rectangle(
                (0, 0, canvas_w - 1, canvas_h - 1),
                radius=int(10 * scale),
                fill=background,
            )

        def line_x(width: float) -> float:
            if align == "left":
                return padding
            if align == "right":
                return canvas_w - padding - width
            return (canvas_w - width) / 2

        outline_width = _float(spec.get("outlineWidth"))
        outline = _argb(spec.get("outlineColor"))
        for index, line in enumerate(lines):
            y = padding + index * line_height_px + (line_height_px - font_size) / 2
            x = line_x(widths[index])
            _draw_text_line(
                draw,
                line,
                font,
                x,
                y,
                colour=colour,
                spacing=spacing,
                outline=outline if outline_width > 0 else None,
                outline_width=int(round(outline_width * scale)),
            )

        if spec.get("shadow") is not False:
            shadow = Image.new("RGBA", sprite.size, (0, 0, 0, 0))
            shadow_draw = ImageDraw.Draw(shadow)
            for index, line in enumerate(lines):
                y = padding + index * line_height_px + (line_height_px - font_size) / 2
                _draw_text_line(
                    shadow_draw,
                    line,
                    font,
                    line_x(widths[index]),
                    y,
                    colour=(0, 0, 0, 115),
                    spacing=spacing,
                )
            shadow = shadow.filter(ImageFilter.GaussianBlur(radius=12 * scale))
            sprite = Image.alpha_composite(
                _shift(shadow, 0, int(round(3 * scale))), sprite
            )

        clip_scale = _keyframe_value(
            clip, "scale", _float((clip.get("transform") or {}).get("scale"), 1), local_ms
        ) * animation_scale
        rotation = _keyframe_value(
            clip,
            "rotation",
            _float((clip.get("transform") or {}).get("rotation")),
            local_ms,
        )

        if abs(clip_scale - 1) > 0.001:
            sprite = sprite.resize(
                (
                    max(1, int(round(sprite.width * clip_scale))),
                    max(1, int(round(sprite.height * clip_scale))),
                ),
                Image.LANCZOS,
            )
        if abs(rotation) > 0.05:
            sprite = sprite.rotate(-rotation, expand=True, resample=Image.BICUBIC)

        centre_x = frame[0] + frame[2] / 2 + (
            _keyframe_value(clip, "x", _float((clip.get("transform") or {}).get("x"), 0.5), local_ms) - 0.5
        ) * frame[2]
        centre_y = frame[1] + frame[3] / 2 + (
            _keyframe_value(clip, "y", _float((clip.get("transform") or {}).get("y"), 0.5), local_ms) - 0.5
        ) * frame[3]

        layer = Image.new("RGBA", (self.width, self.height), (0, 0, 0, 0))
        _blend(
            layer,
            sprite,
            centre_x + offset_x - sprite.width / 2,
            centre_y + offset_y - sprite.height / 2,
        )
        if alpha < 0.999:
            layer = _with_alpha(layer, alpha)
        return layer

    # -- shapes -------------------------------------------------------------

    def _shape_layer(self, clip: dict, local_ms: int, opacity: float) -> Image.Image | None:
        spec = clip.get("shape") or {}
        frame = self._frame_rect(clip)
        transform = clip.get("transform") or {}
        centre_x = frame[0] + frame[2] / 2 + (
            _keyframe_value(clip, "x", _float(transform.get("x"), 0.5), local_ms) - 0.5
        ) * frame[2]
        centre_y = frame[1] + frame[3] / 2 + (
            _keyframe_value(clip, "y", _float(transform.get("y"), 0.5), local_ms) - 0.5
        ) * frame[3]

        base = min(frame[2], frame[3]) * 0.45
        side = base * _keyframe_value(clip, "scale", _float(transform.get("scale"), 1), local_ms)
        side = max(2.0, side)
        rotation = _keyframe_value(
            clip, "rotation", _float(transform.get("rotation")), local_ms
        )
        colour = _argb(spec.get("color"))
        colour = (*colour[:3], int(round(colour[3] * opacity)))

        shape_type = str(spec.get("type") or "rectangle")
        if shape_type == "emoji":
            sprite = _emoji_sprite(str(spec.get("emoji") or "⭐"), side, opacity)
        else:
            sprite = _shape_sprite(
                shape_type,
                side,
                colour,
                stroke_only=spec.get("strokeOnly") is True,
                stroke_width=_float(spec.get("strokeWidth"), 3),
            )

        if sprite is None:
            return None
        if abs(rotation) > 0.05:
            sprite = sprite.rotate(-rotation, expand=True, resample=Image.BICUBIC)

        layer = Image.new("RGBA", (self.width, self.height), (0, 0, 0, 0))
        _blend(layer, sprite, centre_x - sprite.width / 2, centre_y - sprite.height / 2)
        return layer


# ---------------------------------------------------------------------------
# Frame helpers
# ---------------------------------------------------------------------------


def _effect(clip: dict, kind: str) -> dict | None:
    for effect in clip.get("effects") or []:
        if not isinstance(effect, dict):
            continue
        if str(effect.get("type")) == kind and effect.get("enabled") is not False:
            return effect
    return None


def _mean_centre(frame: tuple[float, float, float, float]) -> tuple[float, float]:
    return (frame[0] + frame[2] / 2, frame[1] + frame[3] / 2)


def _with_alpha(image: Image.Image, factor: float) -> Image.Image:
    if factor >= 0.999:
        return image
    result = image.copy()
    alpha = result.getchannel("A").point(lambda value: int(value * factor))
    result.putalpha(alpha)
    return result


def _apply_alpha_mask(image: Image.Image, mask: Image.Image) -> Image.Image:
    result = image.copy()
    result.putalpha(ImageChops.multiply(result.getchannel("A"), mask))
    return result


def _crop_x(image: Image.Image, width: float) -> Image.Image:
    width = max(1, int(round(width)))
    if width >= image.width:
        return image
    result = Image.new("RGBA", image.size, (0, 0, 0, 0))
    result.paste(image.crop((0, 0, width, image.height)), (0, 0))
    return result


def _scale_about(
    image: Image.Image, factor: float, centre: tuple[float, float]
) -> Image.Image:
    factor = max(0.05, factor)
    if abs(factor - 1) < 0.001:
        return image
    resized = image.resize(
        (max(1, int(round(image.width * factor))), max(1, int(round(image.height * factor)))),
        Image.BILINEAR,
    )
    result = Image.new("RGBA", image.size, (0, 0, 0, 0))
    _blend(result, resized, centre[0] - resized.width / 2, centre[1] - resized.height / 2)
    return result


def _rotate_about(
    image: Image.Image, degrees: float, centre: tuple[float, float]
) -> Image.Image:
    if abs(degrees) < 0.05:
        return image
    return image.rotate(degrees, center=centre, resample=Image.BILINEAR)


def _only_channels(image: Image.Image, *, red: bool) -> Image.Image:
    data = np.asarray(image, dtype=np.uint8).copy()
    if red:
        data[:, :, 1] = 0
        data[:, :, 2] = 0
    else:
        data[:, :, 0] = 0
        data[:, :, 1] = 0
    return Image.fromarray(data, "RGBA")


def _shift(image: Image.Image, dx: int, dy: int) -> Image.Image:
    result = Image.new("RGBA", image.size, (0, 0, 0, 0))
    _blend(result, image, dx, dy)
    return result


def _distort(sprite: Image.Image, amount: float, local_ms: int) -> Image.Image:
    strips = 90
    strip_height = max(1, sprite.height // strips)
    source_strip = sprite.height / strips
    phase = local_ms / 420.0
    strength = amount * 26
    result = Image.new("RGBA", sprite.size, (0, 0, 0, 0))
    for index in range(strips):
        top = index * source_strip
        piece = sprite.crop(
            (
                0,
                int(top),
                sprite.width,
                min(sprite.height, int(top + source_strip + 1)),
            )
        )
        _blend(
            result,
            piece,
            math.sin(phase + index * 0.18) * strength,
            index * strip_height,
        )
    return result


def _radial_mask(
    box: tuple[int, int, int, int],
    centre: tuple[float, float],
    radius: float,
    strength: float,
    start: float,
) -> Image.Image:
    width = max(1, box[2] - box[0])
    height = max(1, box[3] - box[1])
    ys, xs = np.mgrid[0:height, 0:width]
    distance = np.sqrt(
        (xs + box[0] - centre[0]) ** 2 + (ys + box[1] - centre[1]) ** 2
    ) / max(1.0, radius)
    ramp = np.clip((distance - start) / max(0.001, 1 - start), 0, 1)
    alpha = (ramp * 255 * strength).astype(np.uint8)
    layer = np.zeros((height, width, 4), dtype=np.uint8)
    layer[:, :, 3] = alpha
    return Image.fromarray(layer, "RGBA")


def _radial_light(
    box: tuple[int, int, int, int],
    centre: tuple[float, float],
    radius: float,
    strength: float,
) -> Image.Image:
    width = max(1, box[2] - box[0])
    height = max(1, box[3] - box[1])
    ys, xs = np.mgrid[0:height, 0:width]
    distance = np.sqrt(
        (xs + box[0] - centre[0]) ** 2 + (ys + box[1] - centre[1]) ** 2
    ) / max(1.0, radius)
    alpha = (np.clip(1 - distance, 0, 1) * 255 * strength).astype(np.uint8)
    layer = np.zeros((height, width, 4), dtype=np.uint8)
    layer[:, :, :3] = 255
    layer[:, :, 3] = alpha
    return Image.fromarray(layer, "RGBA")


def _wrap(text: str, font: ImageFont.FreeTypeFont, max_width: float, spacing: float) -> list[str]:
    lines: list[str] = []
    for paragraph in text.splitlines() or [""]:
        words = paragraph.split(" ")
        current = ""
        for word in words:
            candidate = word if not current else f"{current} {word}"
            if _measure(font, candidate, spacing) <= max_width or not current:
                current = candidate
            else:
                lines.append(current)
                current = word
        lines.append(current)
    return lines or [""]


def _measure(font: ImageFont.FreeTypeFont, text: str, spacing: float) -> float:
    if not text:
        return 0.0
    if spacing:
        return sum(font.getlength(character) + spacing for character in text) - spacing
    return font.getlength(text)


def _draw_text_line(
    draw: ImageDraw.ImageDraw,
    text: str,
    font: ImageFont.FreeTypeFont,
    x: float,
    y: float,
    *,
    colour: tuple[int, int, int, int],
    spacing: float,
    outline: tuple[int, int, int, int] | None = None,
    outline_width: int = 0,
) -> None:
    if not text:
        return
    if not spacing:
        draw.text(
            (x, y),
            text,
            font=font,
            fill=colour,
            stroke_width=outline_width,
            stroke_fill=outline,
        )
        return

    cursor = x
    for character in text:
        draw.text(
            (cursor, y),
            character,
            font=font,
            fill=colour,
            stroke_width=outline_width,
            stroke_fill=outline,
        )
        cursor += font.getlength(character) + spacing


def _shape_sprite(
    shape_type: str,
    side: float,
    colour: tuple[int, int, int, int],
    *,
    stroke_only: bool,
    stroke_width: float,
) -> Image.Image | None:
    size = max(4, int(round(side * 1.3)))
    sprite = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(sprite)
    cx = cy = size / 2
    half = side / 2
    width = max(1, int(round(stroke_width))) if stroke_only else 0
    outline = colour if stroke_only else None
    fill = None if stroke_only else colour

    if shape_type == "circle":
        draw.ellipse((cx - half, cy - half, cx + half, cy + half), fill=fill, outline=outline, width=width)
    elif shape_type == "rounded":
        draw.rounded_rectangle(
            (cx - half, cy - half, cx + half, cy + half),
            radius=side * 0.18,
            fill=fill,
            outline=outline,
            width=width,
        )
    elif shape_type == "triangle":
        draw.polygon(
            [(cx, cy - half), (cx + half, cy + half), (cx - half, cy + half)],
            fill=fill,
            outline=outline,
            width=width,
        )
    elif shape_type == "star":
        draw.polygon(
            _star_points(cx, cy, side, side, 5, 0.45), fill=fill, outline=outline, width=width
        )
    elif shape_type == "heart":
        draw.polygon(
            _heart_points(cx, cy, side, side), fill=fill, outline=outline, width=width
        )
    elif shape_type == "arrow":
        points = [
            (cx - half, cy - side * 0.12),
            (cx + side * 0.1, cy - side * 0.12),
            (cx + side * 0.1, cy - side * 0.32),
            (cx + half, cy),
            (cx + side * 0.1, cy + side * 0.32),
            (cx + side * 0.1, cy + side * 0.12),
            (cx - half, cy + side * 0.12),
        ]
        draw.polygon(points, fill=fill, outline=outline, width=width)
    elif shape_type == "line":
        thickness = max(4, side * 0.045)
        draw.rectangle(
            (cx - half, cy - thickness / 2, cx + half, cy + thickness / 2),
            fill=fill,
            outline=outline,
            width=width,
        )
    elif shape_type == "speech":
        draw.rounded_rectangle(
            (cx - half, cy - side * 0.4, cx + half, cy + side * 0.26),
            radius=side * 0.16,
            fill=fill,
            outline=outline,
            width=width,
        )
        draw.polygon(
            [
                (cx - side * 0.1, cy + side * 0.26),
                (cx, cy + side * 0.5),
                (cx + side * 0.12, cy + side * 0.26),
            ],
            fill=fill,
        )
    else:  # rectangle
        draw.rectangle((cx - half, cy - half, cx + half, cy + half), fill=fill, outline=outline, width=width)

    return sprite


def _emoji_sprite(emoji: str, side: float, opacity: float) -> Image.Image:
    size = max(8, int(round(side)))
    sprite = Image.new("RGBA", (size * 3, size * 3), (0, 0, 0, 0))
    draw = ImageDraw.Draw(sprite)
    try:
        # Noto Color Emoji is a bitmap strike fixed at 109px: FreeType refuses
        # any other size, so it is drawn at its native size and scaled after.
        font = ImageFont.truetype(str(EMOJI_FONT), 109)
        draw.text((8, 8), emoji, font=font, embedded_color=True)
        box = sprite.getbbox()
        if box is None:
            raise ValueError("the emoji did not draw")
        glyph = sprite.crop(box)
        return glyph.resize((size, size), Image.LANCZOS)
    except (OSError, ValueError, TypeError):
        # No colour emoji font in this image: a star keeps the position and
        # colour meaningful instead of drawing a missing-glyph box.
        fallback = Image.new("RGBA", (size * 2, size * 2), (0, 0, 0, 0))
        ImageDraw.Draw(fallback).polygon(
            _star_points(size, size, size * 1.4, size * 1.4, 5, 0.45),
            fill=(255, 214, 64, int(round(255 * opacity))),
        )
        return fallback


# ---------------------------------------------------------------------------
# Renderer
# ---------------------------------------------------------------------------


class StudioRenderer:
    """Renders one Studio project to an MP4, entirely in the container."""

    def __init__(self, settings: Settings, assets: AssetStore):
        self.settings = settings
        self.assets = assets

    def render(
        self,
        *,
        job_id: str,
        manifest: StudioManifest,
        owner: str,
        work_dir: Path,
        output_path: Path,
        cancel: Event,
        on_progress: ProgressCallback | None = None,
    ) -> RenderResult:
        started = time.monotonic()
        work_dir.mkdir(parents=True, exist_ok=True)
        output_path.parent.mkdir(parents=True, exist_ok=True)
        warnings: list[str] = []

        def report(fraction: float, phase: str) -> None:
            if on_progress:
                on_progress(max(0.0, min(1.0, fraction)), phase)

        if cancel.is_set():
            raise RenderCancelled()

        # ---- 1. source media ----------------------------------------------
        report(0.02, "downloading")
        videos = self._prepare_videos(
            manifest, owner, work_dir, cancel, warnings, report
        )
        if cancel.is_set():
            raise RenderCancelled()

        audio_path: Path | None = None
        if manifest.output.includeAudio and manifest.audio_asset_id:
            try:
                audio_path = self.assets.find(owner, manifest.audio_asset_id)
            except AssetError:
                warnings.append("the audio mix was not uploaded; rendering silent")

        # ---- 2. frames ----------------------------------------------------
        media = StudioMedia(manifest, self.assets, owner, videos, warnings)
        compositor = StudioCompositor(manifest, media)
        total_frames = compositor.frame_count
        if total_frames <= 0:
            raise RenderFailed("this project is too short to render")

        report(0.10, "rendering")
        self._encode(
            manifest=manifest,
            compositor=compositor,
            audio_path=audio_path,
            work_dir=work_dir,
            output_path=output_path,
            total_frames=total_frames,
            cancel=cancel,
            report=report,
        )

        # ---- 3. verify ----------------------------------------------------
        report(0.97, "finalizing")
        if cancel.is_set():
            raise RenderCancelled()

        if not output_path.exists() or output_path.stat().st_size < 1024:
            raise RenderFailed("the encoder did not produce a video file")

        info = probe(output_path)
        video = _first_stream(info, "video")
        audio_stream = _first_stream(info, "audio")
        if video is None:
            output_path.unlink(missing_ok=True)
            raise RenderFailed("the finished file has no video stream")

        return RenderResult(
            output_path=output_path,
            width=manifest.output.width,
            height=manifest.output.height,
            fps=manifest.output.fps,
            duration_ms=manifest.duration_ms,
            size_bytes=output_path.stat().st_size,
            has_audio=audio_stream is not None,
            frames=total_frames,
            elapsed_seconds=time.monotonic() - started,
            video_codec=str(video.get("codec_name", "")),
            audio_codec=str((audio_stream or {}).get("codec_name", "")),
            warnings=warnings + media.warnings,
        )

    # -- video frames -------------------------------------------------------

    def _prepare_videos(
        self,
        manifest: StudioManifest,
        owner: str,
        work_dir: Path,
        cancel: Event,
        warnings: list[str],
        report: ProgressCallback,
    ) -> dict[str, VideoSequence]:
        """Extracts the source range each video clip needs, once per range.

        Seeking FFmpeg for every output frame is far slower than decoding the
        used range sequentially once, and a clip's range is bounded by its
        timeline length.
        """
        jobs: list[tuple[str, dict]] = []
        for track in manifest.tracks:
            for clip in track.get("clips") or []:
                if str(clip.get("kind")) != "video":
                    continue
                if str(clip.get("assetId") or "") not in manifest.assets:
                    continue
                jobs.append((str(clip.get("id") or ""), clip))

        sequences: dict[str, VideoSequence] = {}
        shared: dict[tuple[str, int, int, int], VideoSequence] = {}
        total = max(1, len(jobs))

        for index, (clip_id, clip) in enumerate(jobs):
            if cancel.is_set():
                raise RenderCancelled()

            local_id = str(clip.get("assetId") or "")
            asset_id = manifest.assets.get(local_id, "")
            try:
                source = self.assets.find(owner, asset_id)
            except AssetError:
                warnings.append(f"video {local_id} was not uploaded")
                continue

            duration = max(1, _int(clip.get("durationMs"), 3000))
            speed = _clamp(_float(clip.get("speed"), 1), 0.1, 8.0)
            trim = max(0, _int(clip.get("trimStartMs")))
            consumed = max(1, int(round(duration * speed)))
            source_fps = max(5, min(60, int(round(manifest.output.fps * speed))))

            wanted = math.ceil(consumed / 1000 * source_fps)
            if wanted > MAX_VIDEO_FRAMES:
                source_fps = max(5, int(source_fps * MAX_VIDEO_FRAMES / wanted))
                wanted = MAX_VIDEO_FRAMES

            key = (asset_id, trim // 50 * 50, consumed // 50 * 50, source_fps)
            sequence = shared.get(key)
            if sequence is None:
                out_dir = work_dir / "video" / f"v{len(shared)}"
                count = self._extract(
                    source, out_dir, trim, consumed, source_fps, cancel, warnings
                )
                if count <= 0:
                    warnings.append(f"video {local_id} could not be decoded")
                    continue
                sequence = VideoSequence(
                    frames=sorted(out_dir.glob("*.jpg")),
                    source_fps=float(source_fps),
                    trim_ms=trim,
                    speed=speed,
                    reversed=clip.get("reversed") is True,
                )
                shared[key] = sequence

            sequences[clip_id] = sequence
            report(0.02 + 0.07 * (index + 1) / total, "downloading")

        return sequences

    def _extract(
        self,
        source: Path,
        out_dir: Path,
        start_ms: int,
        consumed_ms: int,
        source_fps: int,
        cancel: Event,
        warnings: list[str],
    ) -> int:
        out_dir.mkdir(parents=True, exist_ok=True)
        command = [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-nostdin",
            "-y",
            "-ss",
            f"{start_ms / 1000:.3f}",
            "-t",
            f"{consumed_ms / 1000:.3f}",
            "-i",
            str(source),
            "-vf",
            f"fps={max(1, source_fps)},"
            f"scale='min({MAX_VIDEO_EDGE},iw)':-2",
            "-q:v",
            "3",
            str(out_dir / "%06d.jpg"),
        ]
        try:
            result = subprocess.run(
                command, capture_output=True, text=True, timeout=300
            )
        except (OSError, subprocess.SubprocessError) as error:
            warnings.append(f"video could not be read: {error}")
            return 0
        if cancel.is_set():
            raise RenderCancelled()
        if result.returncode != 0:
            warnings.append(
                f"video could not be read: {(result.stderr or '').strip()[:200]}"
            )
            return 0
        return len(list(out_dir.glob("*.jpg")))

    # -- encoding -----------------------------------------------------------

    def _encode(
        self,
        *,
        manifest: StudioManifest,
        compositor: StudioCompositor,
        audio_path: Path | None,
        work_dir: Path,
        output_path: Path,
        total_frames: int,
        cancel: Event,
        report: ProgressCallback,
    ) -> None:
        output = manifest.output
        duration_seconds = manifest.duration_ms / 1000
        command = [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "warning",
            "-nostdin",
            "-y",
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgb24",
            "-s",
            f"{output.width}x{output.height}",
            "-r",
            str(output.fps),
            "-i",
            "pipe:0",
        ]

        has_audio = audio_path is not None
        if has_audio:
            command += ["-i", str(audio_path)]
            command += [
                "-filter_complex",
                # `-ac 2` below upmixes a mono mix; an `aformat` channel
                # constraint would fail instead of converting it.
                "[1:a]aresample=48000,"
                f"atrim=0:{duration_seconds:.3f},"
                "asetpts=N/SR/TB[aout]",
                "-map",
                "0:v",
                "-map",
                "[aout]",
                "-c:a",
                "aac",
                "-b:a",
                f"{output.audioBitrateKbps}k",
                "-ar",
                "48000",
                "-ac",
                "2",
            ]
        else:
            command += ["-map", "0:v", "-an"]

        bitrate = output.videoBitrateKbps
        command += [
            "-c:v",
            "libx264",
            "-preset",
            "veryfast",
            "-b:v",
            f"{bitrate}k",
            "-maxrate",
            f"{int(bitrate * 1.2)}k",
            "-bufsize",
            f"{bitrate * 2}k",
            "-pix_fmt",
            "yuv420p",
            "-r",
            str(output.fps),
            "-t",
            f"{duration_seconds:.3f}",
            "-movflags",
            "+faststart",
            str(output_path),
        ]

        log_path = work_dir / "ffmpeg.log"
        deadline = time.monotonic() + self.settings.max_render_seconds

        with log_path.open("wb") as log:
            process = subprocess.Popen(
                command,
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=log,
            )

            written = 0
            last_report = 0.0
            try:
                assert process.stdin is not None
                for index in range(total_frames):
                    if cancel.is_set():
                        raise RenderCancelled()
                    if time.monotonic() > deadline:
                        raise RenderFailed(
                            "the render exceeded RENDER_MAX_SECONDS "
                            f"({int(self.settings.max_render_seconds)}s)"
                        )

                    frame = compositor.frame_at(compositor.frame_time_ms(index))
                    process.stdin.write(frame.tobytes())
                    written += 1

                    now = time.monotonic()
                    if now - last_report > 0.25:
                        last_report = now
                        report(0.10 + 0.85 * (written / max(1, total_frames)), "rendering")

                process.stdin.close()
                return_code = process.wait(timeout=120)

            except RenderCancelled:
                _terminate(process)
                output_path.unlink(missing_ok=True)
                raise
            except BrokenPipeError as error:
                _terminate(process)
                output_path.unlink(missing_ok=True)
                raise RenderFailed("the encoder stopped early: " + _tail(log_path)) from error
            except Exception:
                _terminate(process)
                output_path.unlink(missing_ok=True)
                raise

        if return_code != 0:
            raise RenderFailed(f"FFmpeg failed: {_tail(log_path)}")
