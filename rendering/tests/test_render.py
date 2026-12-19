"""End-to-end rendering of the generated five-scene movie.

Everything here inspects the actual MP4 with FFprobe and by extracting frames,
because a successful API call proves nothing about the picture.
"""

from __future__ import annotations

import math
import subprocess
from pathlib import Path
from threading import Event

import pytest
from PIL import Image

from app.assets import AssetStore
from app.config import settings
from app.renderer import MovieRenderer, RenderCancelled, probe
from app.schemas import parse_manifest

pytestmark = pytest.mark.slow


def _extract(video: Path, seconds: float, destination: Path) -> Image.Image:
    subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-ss",
            f"{seconds:.3f}",
            "-i",
            str(video),
            "-frames:v",
            "1",
            str(destination),
        ],
        check=True,
        timeout=60,
    )
    return Image.open(destination).convert("RGB")


def _mean_colour(image: Image.Image) -> tuple[float, float, float]:
    small = image.resize((24, 24))
    pixels = list(small.getdata())
    count = len(pixels)
    return (
        sum(pixel[0] for pixel in pixels) / count,
        sum(pixel[1] for pixel in pixels) / count,
        sum(pixel[2] for pixel in pixels) / count,
    )


@pytest.fixture(scope="module")
def rendered(movie, assets: AssetStore):
    manifest = parse_manifest(movie.manifest)
    renderer = MovieRenderer(settings, assets)
    work_dir = settings.temp_dir / "test-five-scene"
    output = settings.data_dir / "output" / "five-scene.mp4"
    phases: list[str] = []
    fractions: list[float] = []

    result = renderer.render(
        job_id="test-five-scene",
        manifest=manifest,
        owner=movie.owner,
        work_dir=work_dir,
        output_path=output,
        cancel=Event(),
        on_progress=lambda fraction, phase: (
            fractions.append(fraction),
            phases.append(phase),
        ),
    )
    return result, phases, fractions


def test_output_is_a_real_mp4(rendered):
    result, phases, fractions = rendered

    assert result.output_path.is_file()
    assert result.size_bytes > 100_000
    assert result.video_codec == "h264"
    assert result.audio_codec == "aac"
    assert "downloading" in phases
    assert "rendering" in phases
    assert "finalizing" in phases
    assert max(fractions) <= 1.0

    info = probe(result.output_path)
    video = next(stream for stream in info["streams"] if stream["codec_type"] == "video")
    audio = next(stream for stream in info["streams"] if stream["codec_type"] == "audio")

    assert video["width"] == 480
    assert video["height"] == 270
    assert video["avg_frame_rate"] == "24/1"
    assert video["codec_name"] == "h264"
    assert audio["codec_name"] == "aac"
    assert int(audio["sample_rate"]) == 44100

    duration = float(info["format"]["duration"])
    assert duration == pytest.approx(result.duration_ms / 1000, abs=0.25)


def test_frame_count_matches_the_timeline(movie, rendered):
    result, _phases, _fractions = rendered
    expected = math.ceil(movie.duration_ms * 24 / 1000)
    assert result.frames == expected
    assert result.duration_ms == movie.duration_ms


def test_every_scene_is_present_and_distinct(movie, rendered, tmp_path: Path):
    result, _phases, _fractions = rendered

    mids = []
    cursor = 0
    for duration in movie.scene_durations:
        mids.append((cursor + duration / 2) / 1000)
        cursor += duration

    colours = []
    for index, seconds in enumerate(mids):
        frame = _extract(result.output_path, seconds, tmp_path / f"frame_{index}.png")
        colours.append(_mean_colour(frame))

    # No scene is a black frame.
    for colour in colours:
        assert sum(colour) / 3 > 18

    # Consecutive scenes differ visibly: the colours were chosen to be distinct.
    for first, second in zip(colours, colours[1:]):
        distance = sum(abs(a - b) for a, b in zip(first, second))
        assert distance > 12, f"scenes look identical: {first} vs {second}"


def test_fade_starts_from_black(rendered, tmp_path: Path):
    result, _phases, _fractions = rendered

    start = _extract(result.output_path, 0.05, tmp_path / "fade_start.png")
    settled = _extract(result.output_path, 1.2, tmp_path / "fade_settled.png")

    start_brightness = sum(_mean_colour(start)) / 3
    settled_brightness = sum(_mean_colour(settled)) / 3

    assert start_brightness < settled_brightness * 0.35


def test_slide_leaves_the_left_edge_black(movie, rendered, tmp_path: Path):
    result, _phases, _fractions = rendered

    # Scene 4 (index 3) starts with a slide.
    start = sum(movie.scene_durations[:3])
    frame = _extract(
        result.output_path, (start + 20) / 1000, tmp_path / "slide.png"
    )
    strip = frame.crop((0, 0, max(1, frame.width // 20), frame.height))
    assert sum(_mean_colour(strip)) / 3 < 8


def test_subtitles_are_burned_in(movie, rendered, tmp_path: Path):
    result, _phases, _fractions = rendered

    manifest = parse_manifest(movie.manifest)
    first = manifest.ordered_scenes()[0]
    line = first.dialogue[0]
    with_text_at = (line.startMs + line.durationMs / 2) / 1000
    quiet_at = (manifest.scene_duration_ms(first) - 250) / 1000

    with_text = _extract(
        result.output_path, with_text_at, tmp_path / "sub_on.png"
    )
    without_text = _extract(
        result.output_path, quiet_at, tmp_path / "sub_off.png"
    )

    band = (0.08, 0.80, 0.92, 0.97)
    def band_mean(image: Image.Image) -> float:
        crop = image.crop(
            (
                int(image.width * band[0]),
                int(image.height * band[1]),
                int(image.width * band[2]),
                int(image.height * band[3]),
            )
        )
        return sum(_mean_colour(crop)) / 3

    # The subtitle band is a 0x99 black box, so it darkens the bright bottom of
    # the scene and adds white text on top.
    assert band_mean(without_text) - band_mean(with_text) > 4


def test_missing_asset_falls_back_with_a_warning(assets: AssetStore, tmp_path: Path):
    manifest = parse_manifest(
        {
            "schemaVersion": 1,
            "title": "Missing picture",
            "output": {"width": 240, "height": 240, "fps": 12},
            "scenes": [
                {
                    "index": 0,
                    "title": "Placeholder scene",
                    "durationMs": 2500,
                    "imageAssetId": "0" * 32,
                }
            ],
        }
    )

    renderer = MovieRenderer(settings, assets)
    result = renderer.render(
        job_id="missing-asset",
        manifest=manifest,
        owner="test-owner",
        work_dir=tmp_path / "work",
        output_path=tmp_path / "missing.mp4",
        cancel=Event(),
    )

    assert result.output_path.is_file()
    assert any("could not be used" in warning for warning in result.warnings)


def test_cancellation_stops_the_render(assets: AssetStore, tmp_path: Path):
    manifest = parse_manifest(
        {
            "schemaVersion": 1,
            "title": "Cancel me",
            "output": {"width": 240, "height": 240, "fps": 12},
            "scenes": [
                {
                    "index": 0,
                    "durationMs": 12000,
                    "imageAssetId": "0" * 32,
                }
            ],
        }
    )

    cancel = Event()
    renderer = MovieRenderer(settings, assets)
    output = tmp_path / "cancelled.mp4"

    def on_progress(fraction: float, phase: str) -> None:
        if phase == "rendering" and fraction > 0.2:
            cancel.set()

    with pytest.raises(RenderCancelled):
        renderer.render(
            job_id="cancel-me",
            manifest=manifest,
            owner="test-owner",
            work_dir=tmp_path / "work-cancel",
            output_path=output,
            cancel=cancel,
            on_progress=on_progress,
        )

    assert not output.exists()


def test_portrait_aspect_ratio_and_other_frame_rates(assets: AssetStore, tmp_path: Path):
    manifest = parse_manifest(
        {
            "schemaVersion": 1,
            "title": "Vertical",
            "output": {"width": 240, "height": 480, "fps": 30},
            "scenes": [
                {"index": 0, "durationMs": 2500, "imageAssetId": "0" * 32},
                {"index": 1, "durationMs": 2500, "transition": "fade"},
            ],
            "subtitles": {"enabled": False},
        }
    )

    renderer = MovieRenderer(settings, assets)
    output = tmp_path / "vertical.mp4"
    result = renderer.render(
        job_id="vertical",
        manifest=manifest,
        owner="test-owner",
        work_dir=tmp_path / "work-vertical",
        output_path=output,
        cancel=Event(),
    )

    info = probe(output)
    video = next(stream for stream in info["streams"] if stream["codec_type"] == "video")
    assert (video["width"], video["height"]) == (240, 480)
    assert video["avg_frame_rate"] == "30/1"
    assert result.frames == 150
