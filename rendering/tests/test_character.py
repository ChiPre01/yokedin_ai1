"""The animation maths must match the Dart renderer, not merely be plausible.

These numbers are copied from `character_animation_math.dart`; the test pins
them so a future edit cannot silently change how characters move on the server.
"""

from __future__ import annotations

import pytest

from app import character


def test_camera_moves_match_the_dart_renderer():
    assert character.camera_at("still", 0.0).zoom == pytest.approx(1.03)
    assert character.camera_at("still", 1.0).zoom == pytest.approx(1.03)
    assert character.camera_at("zoom_in", 0.0).zoom == pytest.approx(1.0)
    assert character.camera_at("zoom_in", 1.0).zoom == pytest.approx(1.10)
    assert character.camera_at("zoom_out", 0.0).zoom == pytest.approx(1.10)
    assert character.camera_at("zoom_out", 1.0).zoom == pytest.approx(1.00)
    assert character.camera_at("pan_left", 0.0).pan_x == pytest.approx(0.035)
    assert character.camera_at("pan_left", 1.0).pan_x == pytest.approx(-0.035)
    assert character.camera_at("pan_right", 0.0).pan_x == pytest.approx(-0.035)
    assert character.camera_at("pan_right", 1.0).pan_x == pytest.approx(0.035)
    drift = character.camera_at("drift", 0.0)
    assert drift.pan_x == pytest.approx(0.0)
    assert drift.pan_y == pytest.approx(0.012)


def test_profiles_match_the_dart_presets():
    human = character.profile_for("human")
    assert human.breath_amplitude == pytest.approx(0.012)
    assert human.sway_period_ms == pytest.approx(7800)
    assert human.mouth_center_y == pytest.approx(0.62)

    animal = character.profile_for("animal")
    assert animal.breath_period_ms == pytest.approx(2600)
    assert animal.mouth_center_y == pytest.approx(0.68)

    legendary = character.profile_for("legendary")
    assert legendary.gesture_scale == pytest.approx(1.4)

    # Unknown categories animate as a person, never crash.
    assert character.profile_for("spaceship") == human


def test_emotion_offsets_scale_with_intensity():
    happy = character.emotion_offsets("happy")
    scaled = happy.scaled(0.5)
    assert scaled.dy == pytest.approx(happy.dy * 0.5)
    assert scaled.scale == pytest.approx(1 + (happy.scale - 1) * 0.5)
    assert scaled.breath == pytest.approx(1 + (happy.breath - 1) * 0.5)


def test_syllables_and_envelope():
    assert character.syllable_count("hello world") == 3
    assert character.syllable_count("!!!") == 1
    assert character.envelope(0.0, 4) == 0.0
    assert character.envelope(1.0, 4) == 0.0
    assert character.envelope(0.5, 1) == pytest.approx(1.0)
    assert 0.0 < character.envelope(0.5, 7) <= 1.0


def test_mouth_shading_closes_at_silence():
    human = character.profile_for("human")
    assert character.mouth_shade(0.0, 0.5, human) == pytest.approx(
        0.18 * 0.775
    )
    assert character.mouth_shade(1.0, 1.0, human) > character.mouth_shade(
        0.2, 1.0, human
    )


def test_sampled_pose_is_continuous_and_scene_offset():
    human = character.profile_for("human")
    emotion = character.emotion_offsets("neutral")

    first = character.sampled_pose(
        time_ms=0,
        profile=human,
        speaking=False,
        emotion=emotion,
        mouth_energy=0,
        scene_index=0,
    )
    # A sample boundary must be exact, not nearly equal.
    at_zero = character.pose(
        time_seconds=0.0,
        profile=human,
        speaking=False,
        emotion=emotion,
        mouth_energy=0,
    )
    assert first == at_zero

    a = character.sampled_pose(
        time_ms=1000,
        profile=human,
        speaking=True,
        emotion=emotion,
        mouth_energy=0.5,
        scene_index=1,
    )
    b = character.sampled_pose(
        time_ms=1042,
        profile=human,
        speaking=True,
        emotion=emotion,
        mouth_energy=0.5,
        scene_index=1,
    )
    assert a != b
    assert abs(a.dx - b.dx) < 0.01

    # The same instant in a different scene has a different breathing phase.
    shifted = character.sampled_pose(
        time_ms=1000,
        profile=human,
        speaking=True,
        emotion=emotion,
        mouth_energy=0.5,
        scene_index=2,
    )
    assert shifted != a


def test_gestures_return_to_rest_at_both_ends():
    human = character.profile_for("human")
    for gesture in ("wave", "nod", "laugh", "gasp", "sigh", "wink"):
        for ends in (0.0, 1.0):
            pose = character.gesture_pose(gesture, ends, human)
            # sin(pi) is not exactly zero in floating point.
            assert pose.dx == pytest.approx(0.0, abs=1e-9)
            assert pose.dy == pytest.approx(0.0, abs=1e-9)
            assert pose.rotation == pytest.approx(0.0, abs=1e-9)
            assert pose.scale_x == pytest.approx(1.0, abs=1e-9)
            assert pose.scale_y == pytest.approx(1.0, abs=1e-9)


def test_slot_geometry_matches_the_dart_enum():
    assert character.slot_x("left") == pytest.approx(0.26)
    assert character.slot_x("centre") == pytest.approx(0.5)
    assert character.slot_x("right") == pytest.approx(0.74)
    assert character.slot_x("back_left") == pytest.approx(0.34)
    assert character.slot_x("back_right") == pytest.approx(0.66)
    assert character.slot_depth("back_left") == 1.0
    assert character.slot_draw_order("left") == 1
    assert character.slot_draw_order("back_left") == 0
