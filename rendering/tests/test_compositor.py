"""Frame compositing: characters animate, backgrounds cache, scenes differ."""

from __future__ import annotations

import copy
import math

from PIL import Image, ImageChops

from app.assets import AssetStore
from app.compositor import MovieCompositor
from app.schemas import Manifest


def _backgrounds(manifest, store: AssetStore, owner: str):
    found = {}
    for scene in manifest.scenes:
        if not scene.imageAssetId:
            continue
        with Image.open(store.find(owner, scene.imageAssetId)) as image:
            found[scene.index] = image.convert("RGB")
    return found


def _portraits(manifest, store: AssetStore, owner: str):
    found = {}
    for scene in manifest.scenes:
        for placement in scene.characters:
            if not placement.portraitAssetId:
                continue
            key = placement.portraitAssetId
            if key in found:
                continue
            with Image.open(store.find(owner, key)) as image:
                found[key] = image.convert("RGBA")
    return found


def _difference(a: Image.Image, b: Image.Image) -> float:
    diff = ImageChops.difference(a.convert("RGB"), b.convert("RGB"))
    histogram = diff.convert("L").histogram()
    total = sum(histogram)
    if not total:
        return 0.0
    return sum(index * count for index, count in enumerate(histogram)) / total


def test_characters_are_drawn_and_move(movie, assets: AssetStore):
    manifest = Manifest.model_validate(movie.manifest)
    compositor = MovieCompositor(
        manifest,
        backgrounds=_backgrounds(manifest, assets, movie.owner),
        portraits=_portraits(manifest, assets, movie.owner),
    )

    first = compositor.frame_at(1200)
    later = compositor.frame_at(2400)

    assert _difference(first, later) > 1.0, "characters did not move at all"

    # Same manifest without the cast: the picture must be materially different.
    stripped = copy.deepcopy(movie.manifest)
    for scene in stripped["scenes"]:
        scene["characters"] = []
    plain = MovieCompositor(
        Manifest.model_validate(stripped),
        backgrounds=_backgrounds(manifest, assets, movie.owner),
        portraits={},
    )
    assert _difference(first, plain.frame_at(1200)) > 2.0


def test_speaking_changes_the_mouth_cue(movie, assets: AssetStore):
    manifest = Manifest.model_validate(movie.manifest)
    compositor = MovieCompositor(
        manifest,
        backgrounds=_backgrounds(manifest, assets, movie.owner),
        portraits=_portraits(manifest, assets, movie.owner),
    )

    # Scene 0's first line runs from 320 ms and is spoken by Mia on the left.
    both = [
        compositor.frame_at(1500),
        compositor.frame_at(1600),
        compositor.frame_at(1800),
    ]
    changes = max(_difference(both[0], frame) for frame in both[1:])
    assert changes > 0.02

    # Frame sizes are exactly the output size.
    assert compositor.frame_at(500).size == (
        manifest.output.width,
        manifest.output.height,
    )


def test_still_camera_background_is_cached_but_not_shared(movie, assets: AssetStore):
    payload = copy.deepcopy(movie.manifest)
    payload["scenes"] = payload["scenes"][:1]
    payload["output"].update({"width": 320, "height": 240})

    manifest = Manifest.model_validate(payload)
    compositor = MovieCompositor(
        manifest,
        backgrounds=_backgrounds(manifest, assets, movie.owner),
        portraits=_portraits(manifest, assets, movie.owner),
    )

    first = compositor.frame_at(600)
    first.paste((0, 0, 0), (0, 0, first.width, first.height))

    second = compositor.frame_at(700)
    extrema = second.convert("L").getextrema()
    assert extrema[1] > 20, "the cached background was mutated by a caller"


def test_dissolve_uses_the_previous_scene(movie, assets: AssetStore):
    manifest = Manifest.model_validate(movie.manifest)
    compositor = MovieCompositor(
        manifest,
        backgrounds=_backgrounds(manifest, assets, movie.owner),
        portraits=_portraits(manifest, assets, movie.owner),
    )

    # Scene 1 starts at 5000 ms and dissolves in over 550 ms.
    before = compositor.frame_at(4990)
    early = compositor.frame_at(5100)
    assert _difference(before, early) > 1.0


def test_frame_and_time_accounting(movie):
    manifest = Manifest.model_validate(movie.manifest)
    compositor = MovieCompositor(manifest, backgrounds={}, portraits={})

    assert compositor.total_duration_ms == movie.duration_ms
    assert compositor.frame_count == math.ceil(movie.duration_ms * 24 / 1000)
    assert compositor.frame_time_ms(0) == 0
    assert compositor.frame_time_ms(24) == 1000
    assert compositor.frame_time_ms(movie.duration_ms) == movie.duration_ms
    assert compositor.frame_time_ms(movie.duration_ms + 5000) == movie.duration_ms


def test_scene_timings_are_contiguous(movie):
    manifest = Manifest.model_validate(movie.manifest)
    compositor = MovieCompositor(manifest, backgrounds={}, portraits={})

    cursor = 0
    for timing in compositor.timings:
        assert timing.start_ms == cursor
        cursor += timing.duration_ms
    assert cursor == compositor.total_duration_ms
