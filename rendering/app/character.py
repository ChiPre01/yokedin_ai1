"""Procedural portrait animation, ported from the Flutter renderer.

The Dart source of truth is:

* ``lib/ai/characters/calls/character_animation_math.dart``
* ``lib/ai/characters/expression/character_motion_profile.dart``
* ``lib/ai/characters/calls/speech_energy_tracker.dart``

The numbers are copied deliberately rather than re-invented: the server render
is supposed to look like the in-app preview, so breathing, sway, gestures,
emotion posture and mouth shading all use the same coefficients and the same
envelopes. If the Dart side is tuned, these constants must move with it; the
test suite pins them so a silent drift shows up as a failure.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, replace

# ---------------------------------------------------------------------------
# Motion profiles (one per character category)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class MotionProfile:
    breath_amplitude: float = 0.012
    breath_period_ms: float = 4400
    sway_amplitude: float = 0.009
    sway_period_ms: float = 7800
    head_tilt: float = 0.010
    gesture_scale: float = 1.0
    mouth_center_y: float = 0.62
    mouth_width: float = 0.26
    mouth_height: float = 0.085
    mouth_opacity: float = 0.42


PROFILES: dict[str, MotionProfile] = {
    "human": MotionProfile(),
    "mythical": MotionProfile(
        breath_amplitude=0.017,
        breath_period_ms=5600,
        sway_amplitude=0.011,
        sway_period_ms=9200,
        head_tilt=0.012,
        gesture_scale=1.2,
        mouth_center_y=0.63,
        mouth_opacity=0.38,
    ),
    "legendary": MotionProfile(
        breath_amplitude=0.020,
        breath_period_ms=6400,
        sway_amplitude=0.013,
        sway_period_ms=10400,
        head_tilt=0.014,
        gesture_scale=1.4,
        mouth_center_y=0.60,
        mouth_width=0.30,
        mouth_height=0.095,
        mouth_opacity=0.40,
    ),
    "animal": MotionProfile(
        breath_amplitude=0.016,
        breath_period_ms=2600,
        sway_amplitude=0.014,
        sway_period_ms=4200,
        head_tilt=0.022,
        gesture_scale=1.3,
        mouth_center_y=0.68,
        mouth_width=0.22,
        mouth_height=0.075,
        mouth_opacity=0.46,
    ),
    "fantasy": MotionProfile(
        breath_amplitude=0.014,
        breath_period_ms=4800,
        sway_amplitude=0.012,
        sway_period_ms=8400,
        head_tilt=0.016,
        gesture_scale=1.15,
        mouth_center_y=0.62,
        mouth_opacity=0.40,
    ),
    "object": MotionProfile(
        breath_amplitude=0.008,
        breath_period_ms=5200,
        sway_amplitude=0.016,
        sway_period_ms=6600,
        head_tilt=0.030,
        gesture_scale=0.9,
        mouth_center_y=0.52,
        mouth_width=0.18,
        mouth_height=0.06,
        mouth_opacity=0.18,
    ),
}


def profile_for(category: str) -> MotionProfile:
    return PROFILES.get((category or "").strip().lower(), PROFILES["human"])


# ---------------------------------------------------------------------------
# Poses
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Pose:
    dx: float = 0.0
    dy: float = 0.0
    rotation: float = 0.0
    scale_x: float = 1.0
    scale_y: float = 1.0

    def __add__(self, other: "Pose") -> "Pose":
        return Pose(
            dx=self.dx + other.dx,
            dy=self.dy + other.dy,
            rotation=self.rotation + other.rotation,
            scale_x=self.scale_x * other.scale_x,
            scale_y=self.scale_y * other.scale_y,
        )

    @staticmethod
    def lerp(a: "Pose", b: "Pose", t: float) -> "Pose":
        clamped = min(1.0, max(0.0, t))
        return Pose(
            dx=a.dx + (b.dx - a.dx) * clamped,
            dy=a.dy + (b.dy - a.dy) * clamped,
            rotation=a.rotation + (b.rotation - a.rotation) * clamped,
            scale_x=a.scale_x + (b.scale_x - a.scale_x) * clamped,
            scale_y=a.scale_y + (b.scale_y - a.scale_y) * clamped,
        )


REST = Pose()


@dataclass(frozen=True)
class EmotionOffsets:
    dy: float = 0.0
    rotation: float = 0.0
    scale: float = 1.0
    breath: float = 1.0

    def scaled(self, intensity: float) -> "EmotionOffsets":
        weight = min(1.0, max(0.0, intensity))
        return EmotionOffsets(
            dy=self.dy * weight,
            rotation=self.rotation * weight,
            scale=1 + (self.scale - 1) * weight,
            breath=1 + (self.breath - 1) * weight,
        )


#: emotion id -> (dy, rotation, scale, breath)
_EMOTIONS: dict[str, EmotionOffsets] = {
    "neutral": EmotionOffsets(),
    "happy": EmotionOffsets(dy=-0.004, rotation=0.006, scale=1.006, breath=1.1),
    "amused": EmotionOffsets(dy=-0.006, rotation=0.012, scale=1.008, breath=1.25),
    "excited": EmotionOffsets(dy=-0.010, rotation=0.004, scale=1.012, breath=1.5),
    "affectionate": EmotionOffsets(rotation=0.010, scale=1.006, breath=1.05),
    "playful": EmotionOffsets(dy=-0.006, rotation=0.016, scale=1.008, breath=1.3),
    "thoughtful": EmotionOffsets(dy=0.002, rotation=-0.016, scale=0.998, breath=0.9),
    "proud": EmotionOffsets(dy=-0.006, rotation=-0.004, scale=1.008, breath=1.05),
    "shy": EmotionOffsets(dy=0.004, rotation=0.020, scale=0.994, breath=0.95),
    "surprised": EmotionOffsets(dy=-0.008, scale=1.018, breath=1.35),
    "concerned": EmotionOffsets(dy=0.004, rotation=-0.010, scale=0.996, breath=0.9),
    "sad": EmotionOffsets(dy=0.010, rotation=-0.018, scale=0.992, breath=0.72),
    "angry": EmotionOffsets(dy=-0.004, scale=1.010, breath=1.35),
    "fearful": EmotionOffsets(dy=0.006, rotation=0.008, scale=0.996, breath=1.2),
    "tired": EmotionOffsets(dy=0.012, rotation=-0.012, scale=0.994, breath=0.62),
}


def emotion_offsets(emotion: str) -> EmotionOffsets:
    return _EMOTIONS.get((emotion or "neutral").strip().lower(), EmotionOffsets())


def _rate(period_ms: float) -> float:
    if period_ms <= 0:
        return 0.0
    return 2 * math.pi / (period_ms / 1000.0)


def pose(
    *,
    time_seconds: float,
    profile: MotionProfile,
    speaking: bool,
    emotion: EmotionOffsets,
    mouth_energy: float = 0.0,
) -> Pose:
    """Idle performance + status beat + emotion posture.

    Matches `CharacterAnimationMath.pose` for the two statuses the movie
    renderer uses: a character is either speaking or listening.
    """
    energy = min(1.0, max(0.0, mouth_energy))

    breath_rate = _rate(profile.breath_period_ms)
    sway_rate = _rate(profile.sway_period_ms)

    breath = (
        math.sin(time_seconds * breath_rate)
        * profile.breath_amplitude
        * emotion.breath
    )
    sway = math.sin(time_seconds * sway_rate) * profile.sway_amplitude
    bob = (
        math.sin(time_seconds * sway_rate * 0.7 + 1.2)
        * profile.sway_amplitude
        * 0.5
    )
    tilt = math.sin(time_seconds * sway_rate * 0.5) * profile.head_tilt

    result = Pose(
        dx=sway,
        dy=bob,
        rotation=tilt,
        scale_x=1 - breath * 0.45,
        scale_y=1 + breath,
    )

    if speaking:
        result = result + Pose(
            dy=-energy * 0.012,
            rotation=math.sin(time_seconds * 6.5) * 0.004 * energy,
            scale_y=1 + energy * 0.004,
        )
    else:
        # listening
        result = result + Pose(dy=-0.004, rotation=0.006, scale_x=1.008, scale_y=1.008)

    return result + Pose(
        dy=emotion.dy,
        rotation=emotion.rotation,
        scale_x=emotion.scale,
        scale_y=emotion.scale,
    )


def gesture_pose(gesture: str, progress: float, profile: MotionProfile) -> Pose:
    """One-shot gesture, returning to rest at both ends."""
    if gesture in ("", "none"):
        return REST

    t = min(1.0, max(0.0, progress))
    weight = math.sin(math.pi * t)
    scale = profile.gesture_scale * weight

    if gesture == "smile":
        return Pose(scale_x=1 + 0.006 * scale, scale_y=1 + 0.006 * scale)
    if gesture == "laugh":
        return Pose(dy=-0.018 * scale, scale_x=1 + 0.010 * scale, scale_y=1 + 0.014 * scale)
    if gesture == "wave":
        return Pose(rotation=math.sin(t * math.pi * 4) * 0.045 * scale)
    if gesture == "nod":
        return Pose(dy=math.sin(t * math.pi * 2) * 0.008 * scale)
    if gesture == "shake_head":
        return Pose(rotation=math.sin(t * math.pi * 4) * 0.028 * scale)
    if gesture == "shrug":
        return Pose(dy=-0.010 * scale, rotation=0.008 * scale)
    if gesture == "look_away":
        return Pose(dx=0.020 * scale, rotation=-0.020 * scale)
    if gesture == "lean_in":
        return Pose(dy=-0.014 * scale, scale_x=1 + 0.014 * scale, scale_y=1 + 0.014 * scale)
    if gesture == "tilt_head":
        return Pose(rotation=0.040 * scale)
    if gesture == "sigh":
        return Pose(dy=0.012 * scale, scale_y=1 - 0.012 * scale)
    if gesture == "wink":
        return Pose(scale_x=1 - 0.008 * scale)
    if gesture == "frown":
        return Pose(dy=0.005 * scale, rotation=-0.008 * scale)
    if gesture == "gasp":
        return Pose(dy=-0.006 * scale, scale_x=1 + 0.020 * scale, scale_y=1 + 0.020 * scale)
    return REST


def sampled_pose(
    *,
    time_ms: float,
    profile: MotionProfile,
    speaking: bool,
    emotion: EmotionOffsets,
    mouth_energy: float,
    scene_index: int,
    samples_per_second: int = 12,
) -> Pose:
    """Pose sampled at a low rate and interpolated, exactly as the app does.

    The scene index offsets the breathing phase so the animation does not reset
    on a scene cut (the Dart renderer does the same with `sceneIndex * 3.7`).
    """
    rate = samples_per_second if samples_per_second > 0 else 12
    period_ms = 1000.0 / rate

    position = time_ms / period_ms
    index = math.floor(position)
    fraction = position - index

    def at(sample_index: int) -> Pose:
        sample_ms = sample_index * period_ms
        return pose(
            time_seconds=sample_ms / 1000.0 + scene_index * 3.7,
            profile=profile,
            speaking=speaking,
            emotion=emotion,
            mouth_energy=mouth_energy,
        )

    if fraction == 0:
        return at(index)
    return Pose.lerp(at(index), at(index + 1), fraction)


# ---------------------------------------------------------------------------
# Speech energy (mouth cue)
# ---------------------------------------------------------------------------


def syllable_count(text: str) -> int:
    groups = 0
    in_group = False
    for character in text.lower():
        vowel = character in "aeiouy"
        if vowel and not in_group:
            groups += 1
        in_group = vowel
    return min(90, max(1, groups))


def envelope(progress: float, syllables: int) -> float:
    p = min(1.0, max(0.0, progress))
    if p <= 0 or p >= 1:
        return 0.0

    fade_in = min(1.0, p / 0.06)
    fade_out = min(1.0, (1 - p) / 0.08)
    fade = min(fade_in, fade_out)

    groups = min(90, max(1, syllables))
    pulse = math.sin(math.pi * p * groups) ** 2
    return min(1.0, max(0.0, fade * (0.28 + 0.72 * pulse)))


def mouth_shade(energy: float, intensity: float, profile: MotionProfile) -> float:
    open_amount = min(1.0, max(0.0, energy))
    weight = 0.55 + 0.45 * min(1.0, max(0.0, intensity))
    base = 0.18 * weight
    return (
        min(1.0, base + open_amount * 0.82 * weight)
        * profile.mouth_opacity
        / 0.42
    )


# ---------------------------------------------------------------------------
# Camera
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Camera:
    zoom: float
    pan_x: float
    pan_y: float


def camera_at(move: str, progress: float) -> Camera:
    """Camera state for a scene at `progress` (0..1). Ported from
    `MovieScenePainter._paintBackground`."""
    p = min(1.0, max(0.0, progress))

    if move == "zoom_in":
        return Camera(zoom=1.0 + 0.10 * p, pan_x=0.0, pan_y=0.0)
    if move == "zoom_out":
        return Camera(zoom=1.10 - 0.10 * p, pan_x=0.0, pan_y=0.0)
    if move == "pan_left":
        return Camera(zoom=1.08, pan_x=0.035 - 0.07 * p, pan_y=0.0)
    if move == "pan_right":
        return Camera(zoom=1.08, pan_x=-0.035 + 0.07 * p, pan_y=0.0)
    if move == "drift":
        return Camera(
            zoom=1.05 + 0.02 * math.sin(p * math.pi),
            pan_x=0.02 * math.sin(p * math.pi * 1.4),
            pan_y=0.012 * math.cos(p * math.pi),
        )
    return Camera(zoom=1.03, pan_x=0.0, pan_y=0.0)


def slot_x(slot: str) -> float:
    return {
        "left": 0.26,
        "centre": 0.5,
        "right": 0.74,
        "back_left": 0.34,
        "back_right": 0.66,
    }.get(slot, 0.5)


def slot_depth(slot: str) -> float:
    return 1.0 if slot in ("back_left", "back_right") else 0.0


def slot_draw_order(slot: str) -> int:
    """Back to front, matching `SceneSlot.drawOrder`."""
    return 0 if slot_depth(slot) > 0 else 1


def scaled_profile(category: str) -> MotionProfile:
    return profile_for(category)


def with_overrides(profile: MotionProfile, **overrides: float) -> MotionProfile:
    return replace(profile, **overrides)
