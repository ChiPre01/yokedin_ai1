"""Manifest contract tests: what is accepted, and what must be refused."""

from __future__ import annotations

import copy

import pytest
from pydantic import ValidationError

from app.schemas import Manifest, ManifestError, parse_manifest


def _base() -> dict:
    return {
        "schemaVersion": 1,
        "movieId": "movie-1",
        "title": "Test",
        "output": {"width": 640, "height": 360, "fps": 24},
        "scenes": [
            {
                "index": 0,
                "title": "One",
                "durationMs": 5000,
                "imageUrl": "https://example.com/one.png",
                "camera": "zoom_in",
                "transition": "fade",
                "characters": [],
                "dialogue": [],
            }
        ],
    }


def test_minimal_manifest_is_accepted():
    manifest = parse_manifest(_base())
    assert manifest.output.fps == 24
    assert manifest.total_duration_ms() == 5000


def test_unknown_fields_are_refused():
    payload = _base()
    payload["surprise"] = True
    with pytest.raises(ManifestError):
        parse_manifest(payload)


def test_empty_scene_list_is_refused():
    payload = _base()
    payload["scenes"] = []
    with pytest.raises(ManifestError):
        parse_manifest(payload)


def test_duplicate_scene_indexes_are_refused():
    payload = _base()
    second = copy.deepcopy(payload["scenes"][0])
    payload["scenes"].append(second)
    with pytest.raises(ManifestError):
        parse_manifest(payload)


@pytest.mark.parametrize("fps", [7, 23, 120])
def test_unsupported_frame_rates_are_refused(fps: int):
    payload = _base()
    payload["output"]["fps"] = fps
    with pytest.raises(ManifestError):
        parse_manifest(payload)


def test_odd_dimensions_are_refused():
    payload = _base()
    payload["output"]["width"] = 641
    with pytest.raises(ManifestError):
        parse_manifest(payload)


def test_scene_duration_bounds():
    payload = _base()
    payload["scenes"][0]["durationMs"] = 100
    with pytest.raises(ManifestError):
        parse_manifest(payload)


def test_dialogue_past_the_scene_end_is_refused():
    payload = _base()
    payload["scenes"][0]["dialogue"] = [
        {
            "characterId": "mia",
            "text": "Hello",
            "startMs": 4500,
            "durationMs": 3000,
        }
    ]
    with pytest.raises(ManifestError):
        parse_manifest(payload)


def test_plain_http_asset_urls_are_refused():
    payload = _base()
    payload["scenes"][0]["imageUrl"] = "http://example.com/one.png"
    with pytest.raises(ManifestError):
        parse_manifest(payload)


def test_local_file_urls_are_refused():
    payload = _base()
    payload["scenes"][0]["imageUrl"] = "file:///etc/passwd"
    with pytest.raises(ManifestError):
        parse_manifest(payload)


def test_unknown_emotion_and_action_degrade_to_neutral():
    payload = _base()
    payload["scenes"][0]["characters"] = [
        {
            "characterId": "mia",
            "portraitUrl": "https://example.com/mia.png",
            "expression": {"emotion": "ecstatic", "action": "backflip", "intensity": 4},
        }
    ]
    manifest = parse_manifest(payload)
    expression = manifest.scenes[0].characters[0].expression
    assert expression.emotion == "neutral"
    assert expression.action == "none"
    assert expression.intensity == 1.0


def test_missing_scene_image_is_allowed():
    payload = _base()
    payload["scenes"][0].pop("imageUrl")
    manifest = parse_manifest(payload)
    assert manifest.scenes[0].imageUrl == ""


def test_total_duration_is_capped():
    payload = _base()
    payload["scenes"] = [
        {
            "index": index,
            "durationMs": 120_000,
            "imageUrl": "https://example.com/x.png",
        }
        for index in range(8)
    ]
    with pytest.raises(ManifestError):
        parse_manifest(payload)


def test_scene_duration_includes_dialogue_like_the_timeline():
    payload = _base()
    payload["scenes"][0]["durationMs"] = 3500
    payload["scenes"][0]["dialogue"] = [
        {"characterId": "mia", "text": "A long-ish line", "startMs": 320, "durationMs": 3500}
    ]
    manifest = Manifest.model_validate(payload)
    assert manifest.scene_duration_ms(manifest.scenes[0]) == 3820


def test_missing_required_output_is_refused():
    payload = _base()
    payload.pop("output")
    with pytest.raises(ValidationError):
        Manifest.model_validate(payload)
