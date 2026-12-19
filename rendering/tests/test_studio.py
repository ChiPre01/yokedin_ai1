"""Studio manifest + compositor tests.

The fast tests paint frames in-process (no FFmpeg, so they run anywhere). The
slow test encodes a real one-second project, which is what pins the pipeline
end to end.
"""

from __future__ import annotations

import json

import pytest
from PIL import Image

from app.manifests import load_manifest
from app.schemas import ManifestError
from app.studio import (
    StudioCompositor,
    StudioManifest,
    StudioMedia,
    color_matrix,
    _is_neutral_grade,
)


def _clip(**overrides) -> dict:
    clip = {
        "id": "clip-1",
        "kind": "text",
        "assetId": "",
        "startMs": 0,
        "durationMs": 2000,
        "trimStartMs": 0,
        "speed": 1,
        "reversed": False,
        "transform": {"x": 0.5, "y": 0.5, "scale": 1, "rotation": 0, "opacity": 1},
        "keyframes": {},
        "grade": {},
        "effects": [],
        "transition": {"type": "cut", "durationMs": 500},
        "text": {"text": "HELLO", "size": 90, "color": 0xFFFFFFFF, "bold": True},
        "shape": {"type": "rectangle", "color": 0xFFFF0000},
        "mask": {"type": "none"},
    }
    clip.update(overrides)
    return clip


def _manifest(**overrides) -> dict:
    data = {
        "kind": "studio",
        "schemaVersion": 1,
        "title": "Studio test",
        "width": 320,
        "height": 180,
        "fps": 24,
        "durationMs": 2000,
        "videoKbps": 2000,
        "audioKbps": 160,
        "includeAudio": False,
        "backgroundColor": 0xFF000000,
        "assets": {},
        "audioAssetId": "",
        "tracks": [
            {"kind": "text", "visible": True, "clips": [_clip()]},
        ],
    }
    data.update(overrides)
    return data


def _compositor(data: dict) -> StudioCompositor:
    manifest = StudioManifest.from_dict(data)
    media = StudioMedia(manifest, assets=None, owner="test", videos={}, warnings=[])  # type: ignore[arg-type]
    return StudioCompositor(manifest, media)


# ---------------------------------------------------------------------------
# Manifest
# ---------------------------------------------------------------------------


def test_studio_manifest_is_recognised_and_parsed():
    manifest = load_manifest(_manifest())
    assert isinstance(manifest, StudioManifest)
    assert manifest.output.width == 320
    assert manifest.total_duration_ms() == 2000


def test_studio_manifest_round_trips_through_the_store_form():
    manifest = StudioManifest.from_dict(_manifest())
    stored = json.loads(json.dumps(manifest.model_dump()))
    again = StudioManifest.from_dict(stored)
    assert again.output.fps == manifest.output.fps
    assert again.duration_ms == manifest.duration_ms


def test_odd_frame_size_is_refused():
    with pytest.raises(ManifestError):
        StudioManifest.from_dict(_manifest(width=321))


def test_project_without_tracks_is_refused():
    with pytest.raises(ManifestError):
        StudioManifest.from_dict(_manifest(tracks=[]))


def test_absurd_length_is_refused():
    with pytest.raises(ManifestError):
        StudioManifest.from_dict(_manifest(durationMs=10 * 60 * 60 * 1000))


def test_asset_references_cover_media_and_audio():
    manifest = StudioManifest.from_dict(
        _manifest(assets={"a1": "0123456789abcdef"}, audioAssetId="fedcba9876543210")
    )
    purposes = [purpose for _asset, purpose in manifest.asset_references()]
    assert any("media" in purpose for purpose in purposes)
    assert any("audio" in purpose for purpose in purposes)


# ---------------------------------------------------------------------------
# Colour
# ---------------------------------------------------------------------------


def test_neutral_grade_is_detected():
    assert _is_neutral_grade({})
    assert _is_neutral_grade({"lut": "none"})
    assert not _is_neutral_grade({"contrast": 0.3})
    assert not _is_neutral_grade({"lut": "warm"})


def test_grade_matrix_is_identity_when_neutral():
    assert color_matrix({}) == pytest.approx(
        [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0]
    )


def test_grade_matrix_changes_with_saturation():
    neutral = color_matrix({})
    saturated = color_matrix({"saturation": 0.5})
    assert saturated != neutral


# ---------------------------------------------------------------------------
# Compositing
# ---------------------------------------------------------------------------


def test_text_clip_paints_pixels():
    compositor = _compositor(_manifest())
    frame = compositor.frame_at(500)
    assert frame.size == (320, 180)
    assert frame.mode == "RGB"
    assert frame.getbbox() is not None
    # Some pixel in the middle band must differ from the black background.
    assert max(frame.crop((0, 40, 320, 140)).getdata()) != (0, 0, 0)


def test_empty_timeline_paints_the_background():
    data = _manifest(backgroundColor=0xFF112233)
    data["tracks"] = [{"kind": "video", "visible": True, "clips": []}]
    frame = _compositor(data).frame_at(0)
    assert frame.getpixel((10, 10)) == (0x11, 0x22, 0x33)


def test_hidden_track_paints_nothing():
    data = _manifest(backgroundColor=0xFF000000)
    data["tracks"][0]["visible"] = False
    frame = _compositor(data).frame_at(500)
    assert frame.getpixel((160, 90)) == (0, 0, 0)


def test_opacity_keyframes_fade_a_clip_out():
    clip = _clip(
        keyframes={"opacity": [{"t": 0, "v": 1, "e": "linear"}, {"t": 1900, "v": 0, "e": "linear"}]}
    )
    data = _manifest()
    data["tracks"][0]["clips"] = [clip]
    compositor = _compositor(data)
    bright = max(compositor.frame_at(0).crop((0, 40, 320, 140)).getdata())[0]
    faded = max(compositor.frame_at(1950).crop((0, 40, 320, 140)).getdata())[0]
    assert bright > faded
    assert faded < 40


def test_fade_transition_starts_transparent():
    clip = _clip(transition={"type": "fade", "durationMs": 600})
    data = _manifest()
    data["tracks"][0]["clips"] = [clip]
    compositor = _compositor(data)
    # At the very start of a 600 ms fade the frame is almost the background.
    first = compositor.frame_at(1).crop((0, 40, 320, 140))
    assert max(first.getdata())[0] < 40
    later = compositor.frame_at(900).crop((0, 40, 320, 140))
    assert max(later.getdata())[0] > 60


def test_circle_mask_keeps_the_centre_and_clears_the_corners():
    from app.studio import _mask_alpha

    alpha = _mask_alpha((0.0, 0.0, 100.0, 100.0), {"type": "circle"})
    assert alpha.getpixel((1, 1)) == 0
    assert alpha.getpixel((50, 50)) == 255


def test_rectangle_mask_covers_the_whole_frame():
    from app.studio import _mask_alpha

    alpha = _mask_alpha((0.0, 0.0, 40.0, 40.0), {"type": "rectangle"})
    assert alpha.getpixel((1, 1)) == 255
    assert alpha.getpixel((38, 38)) == 255


def test_frame_count_matches_the_duration_and_rate():
    compositor = _compositor(_manifest(durationMs=1500, fps=30))
    assert compositor.frame_count == 45
    assert compositor.frame_time_ms(30) == 1000


@pytest.mark.slow
def test_studio_project_renders_a_real_mp4(tmp_path):
    from threading import Event

    from app.assets import AssetStore
    from app.config import settings
    from app.renderer import probe
    from app.studio import StudioRenderer

    data = _manifest(durationMs=1000, fps=24)
    data["tracks"] = [
        {
            "kind": "text",
            "visible": True,
            "clips": [_clip(durationMs=1000, text={"text": "YOKED IN", "size": 60})],
        }
    ]
    manifest = StudioManifest.from_dict(data)

    renderer = StudioRenderer(settings, AssetStore(settings))
    output = tmp_path / "studio.mp4"
    result = renderer.render(
        job_id="studio-test",
        manifest=manifest,
        owner="test-owner",
        work_dir=tmp_path / "work",
        output_path=output,
        cancel=Event(),
    )

    assert output.is_file()
    assert result.size_bytes > 1024
    info = probe(output)
    video = [s for s in info.get("streams", []) if s.get("codec_type") == "video"][0]
    assert (video["width"], video["height"]) == (320, 180)
    assert video["codec_name"] == "h264"
