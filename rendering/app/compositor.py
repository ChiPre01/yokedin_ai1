"""Frame-by-frame scene painting.

This is a direct port of `MovieScenePainter` and `MovieFrameRenderer`, minus
the Flutter canvas:

* background: cover fit, the six camera moves, cinematic vignette;
* transitions: fade from black, dissolve over the previous scene's last frame,
  and slide, all inside the incoming scene's first 550 ms so the movie's
  duration never changes;
* characters: slots, depth, scale, emotion posture, gestures, breathing, sway,
  grounding shadow and the speech-energy mouth shading;
* placeholders: a titled gradient when a scene has no picture.

Subtitles are *not* painted here: they are burned in by FFmpeg from an ASS file
so text stays crisp at every resolution and lines can wrap correctly.
"""

from __future__ import annotations

import math
import os
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

from . import character
from .schemas import Manifest, SceneSpec

BLEND_MS = 550
SLIDE_FRACTION = 0.12

_FONT_CANDIDATES = (
    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "C:/Windows/Fonts/segoeuib.ttf",
)


@lru_cache(maxsize=8)
def _font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    for path in _FONT_CANDIDATES:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size=max(8, int(size)))
            except OSError:
                continue
    try:
        return ImageFont.load_default(size=max(8, int(size)))
    except TypeError:  # Pillow < 10.1
        return ImageFont.load_default()


@dataclass(frozen=True)
class SceneTiming:
    spec: SceneSpec
    start_ms: int
    duration_ms: int

    @property
    def end_ms(self) -> int:
        return self.start_ms + self.duration_ms


def media_key(url: str, asset_id: str) -> str:
    return asset_id or url


class MovieCompositor:
    """Renders the whole movie, one RGB frame at a time."""

    def __init__(
        self,
        manifest: Manifest,
        *,
        backgrounds: dict[int, Image.Image],
        portraits: dict[str, Image.Image],
        pose_samples_per_second: int = 12,
    ):
        self.manifest = manifest
        self.width = manifest.output.width
        self.height = manifest.output.height
        self.backgrounds = backgrounds
        self.portraits = portraits
        self.pose_samples_per_second = pose_samples_per_second

        ordered = manifest.ordered_scenes()
        timings: list[SceneTiming] = []
        cursor = 0
        for scene in ordered:
            duration = manifest.scene_duration_ms(scene)
            timings.append(SceneTiming(scene, cursor, duration))
            cursor += duration
        self.timings = timings
        self.total_duration_ms = cursor

        self._still_cache: dict[int, Image.Image] = {}
        self._last_frame_cache: dict[int, Image.Image] = {}
        self._shadow_cache: dict[tuple[int, int], Image.Image] = {}
        self._vignette = self._build_vignette()
        self._black = Image.new("RGB", (self.width, self.height), (0, 0, 0))
        self._placeholder = Image.new("RGB", (self.width, self.height), (18, 18, 26))

    # ------------------------------------------------------------------
    # Public API
    # ------------------------------------------------------------------

    @property
    def frame_count(self) -> int:
        return max(
            1,
            math.ceil(self.total_duration_ms * self.manifest.output.fps / 1000),
        )

    def frame_time_ms(self, index: int) -> int:
        fps = self.manifest.output.fps
        return min(self.total_duration_ms, round(index * 1000 / fps))

    def scene_at(self, time_ms: int) -> SceneTiming:
        for timing in self.timings:
            if timing.start_ms <= time_ms < timing.end_ms:
                return timing
        return self.timings[-1]

    def frame_at(self, time_ms: int) -> Image.Image:
        timing = self.scene_at(time_ms)
        local_ms = max(0, min(timing.duration_ms, time_ms - timing.start_ms))
        index = self.timings.index(timing)
        progress = local_ms / timing.duration_ms if timing.duration_ms else 0.0

        if local_ms < BLEND_MS and timing.spec.transition != "cut":
            current = self._render_scene(timing, local_ms, progress)
            fraction = min(1.0, max(0.0, local_ms / BLEND_MS))

            # A fade needs no previous scene: the opening scene fades up from
            # black exactly like every later one.
            if timing.spec.transition == "fade":
                return Image.blend(self._black, current, fraction)

            if index > 0:
                if timing.spec.transition == "dissolve":
                    previous = self._last_frame(index - 1)
                    if previous is not None:
                        return Image.blend(previous, current, fraction)
                    return current

                if timing.spec.transition == "slide":
                    canvas = Image.new("RGB", (self.width, self.height), (0, 0, 0))
                    offset = int((1 - fraction) * self.width * SLIDE_FRACTION)
                    canvas.paste(current, (offset, 0))
                    return canvas

            return current

        # A still camera cannot change between frames, so its background is
        # painted once. This is the common case and it is most of the cost.
        if timing.spec.camera == "still" and timing.spec.index in self._still_cache:
            background = self._still_cache[timing.spec.index]
            frame = background.copy()
            self._draw_characters(frame, timing, local_ms, progress)
            return frame

        return self._render_scene(timing, local_ms, progress)

    # ------------------------------------------------------------------
    # Scene painting
    # ------------------------------------------------------------------

    def _render_scene(
        self,
        timing: SceneTiming,
        local_ms: int,
        progress: float,
    ) -> Image.Image:
        frame = self._paint_background(timing, progress)
        self._draw_characters(frame, timing, local_ms, progress)
        return frame

    def _paint_background(self, timing: SceneTiming, progress: float) -> Image.Image:
        scene = timing.spec
        image = self.backgrounds.get(scene.index)

        if image is None:
            frame = self._placeholder_background(scene)
        else:
            camera = character.camera_at(scene.camera, progress)

            cover = max(self.width / image.width, self.height / image.height)
            draw_width = max(1, round(image.width * cover * camera.zoom))
            draw_height = max(1, round(image.height * cover * camera.zoom))

            left = round((self.width - draw_width) / 2 + camera.pan_x * self.width)
            top = round((self.height - draw_height) / 2 + camera.pan_y * self.height)

            resized = image.resize((draw_width, draw_height), Image.BILINEAR)
            frame = Image.new("RGB", (self.width, self.height), (18, 18, 26))
            # Paste handles negative coordinates by cropping, which is what a
            # larger-than-frame image needs.
            frame.paste(resized, (left, top))

            if scene.camera == "still":
                self._still_cache[scene.index] = frame.copy()

        frame.paste(self._vignette, (0, 0), self._vignette)
        return frame

    def _placeholder_background(self, scene: SceneSpec) -> Image.Image:
        frame = self._placeholder.copy()

        # A linear gradient, built small and scaled up.
        gradient = Image.linear_gradient("L").transpose(Image.ROTATE_270)
        gradient = gradient.resize((self.width, self.height), Image.BILINEAR)
        top = Image.new("RGB", (self.width, self.height), (42, 35, 64))
        frame.paste(top, (0, 0), gradient)

        if scene.title:
            draw = ImageDraw.Draw(frame)
            font = _font(max(12, self.height * 0.05))
            text = scene.title
            box = draw.textbbox((0, 0), text, font=font)
            draw.text(
                (
                    (self.width - (box[2] - box[0])) / 2,
                    (self.height - (box[3] - box[1])) / 2,
                ),
                text,
                font=font,
                fill=(255, 255, 255, 178),
            )
        return frame

    def _build_vignette(self) -> Image.Image:
        size = 256
        gradient = Image.new("L", (size, size), 0)
        pixels = gradient.load()
        center = size / 2
        for y in range(size):
            for x in range(size):
                distance = math.hypot(x - center, y - center) / center
                if distance <= 0.55:
                    continue
                span = (distance - 0.55) / 0.45
                pixels[x, y] = int(min(1.0, span) * 0x55)

        diameter = max(2, int(self.width * 0.72 * 2))
        scaled = gradient.resize((diameter, diameter), Image.BILINEAR)

        layer = Image.new("RGBA", (self.width, self.height), (0, 0, 0, 0))
        left = int(self.width / 2 - diameter / 2)
        top = int(self.height * 0.45 - diameter / 2)
        layer.paste(
            Image.merge("RGBA", (Image.new("L", scaled.size, 0),) * 3 + (scaled,)),
            (left, top),
        )
        return layer

    # ------------------------------------------------------------------
    # Characters
    # ------------------------------------------------------------------

    def _draw_characters(
        self,
        frame: Image.Image,
        timing: SceneTiming,
        local_ms: int,
        progress: float,
    ) -> None:
        scene = timing.spec
        if not scene.characters:
            return

        active = _active_line(scene, local_ms)

        for placement in sorted(
            scene.characters, key=lambda item: character.slot_draw_order(item.slot)
        ):
            portrait = self.portraits.get(media_key(placement.portraitUrl, placement.portraitAssetId))
            if portrait is None:
                continue

            speaking = active is not None and active.characterId == placement.characterId
            expression = active.expression if speaking and active else placement.expression
            profile = character.profile_for(placement.category)

            mouth_energy = (
                _line_energy(active, local_ms) if speaking and active else 0.0
            )

            pose = character.sampled_pose(
                time_ms=timing.start_ms + local_ms,
                profile=profile,
                speaking=bool(speaking),
                emotion=character.emotion_offsets(expression.emotion).scaled(
                    expression.intensity
                ),
                mouth_energy=mouth_energy,
                scene_index=scene.index,
                samples_per_second=self.pose_samples_per_second,
            )

            # A gesture plays across the first two thirds of the scene, so it
            # is visible but settles; this matches the app's `progress * 1.5`.
            gesture = character.gesture_pose(
                expression.action,
                min(1.0, progress * 1.5),
                profile,
            )
            combined = pose + gesture

            depth_scale = 1 - character.slot_depth(placement.slot) * 0.22
            height = self.height * 0.78 * placement.scale * depth_scale
            width = height * portrait.width / portrait.height

            anchor_x = self.width * character.slot_x(placement.slot) + combined.dx * self.width
            anchor_y = self.height * 1.06 + combined.dy * self.height

            self._draw_shadow(frame, anchor_x, anchor_y, width, height)
            self._draw_portrait(
                frame,
                portrait,
                anchor_x,
                anchor_y,
                width,
                height,
                combined.rotation,
                combined.scale_x,
                combined.scale_y,
            )

            shade = character.mouth_shade(
                energy=mouth_energy,
                intensity=expression.intensity,
                profile=profile,
            )
            if shade > 0.01:
                self._draw_mouth(
                    frame,
                    anchor_x,
                    anchor_y,
                    width,
                    height,
                    profile,
                    mouth_energy,
                    shade,
                )

    def _draw_shadow(
        self,
        frame: Image.Image,
        anchor_x: float,
        anchor_y: float,
        width: float,
        height: float,
    ) -> None:
        shadow_width = max(4, int(width * 0.55))
        shadow_height = max(2, int(self.height * 0.035))
        key = (shadow_width, shadow_height)

        sprite = self._shadow_cache.get(key)
        if sprite is None:
            small = Image.new("L", (128, 64), 0)
            draw = ImageDraw.Draw(small)
            for step in range(14, 0, -1):
                alpha = int(68 * (1 - step / 14) ** 1.6)
                inset_x = 64 * step / 14
                inset_y = 32 * step / 14
                draw.ellipse(
                    (
                        inset_x,
                        inset_y,
                        128 - inset_x,
                        64 - inset_y,
                    ),
                    fill=alpha,
                )
            mask = small.resize((shadow_width, shadow_height), Image.BILINEAR)
            sprite = Image.new("RGBA", (shadow_width, shadow_height), (0, 0, 0, 0))
            sprite.putalpha(mask)
            self._shadow_cache[key] = sprite

        frame.paste(
            sprite,
            (
                int(anchor_x - shadow_width / 2),
                int(anchor_y - height * 0.02 - shadow_height / 2),
            ),
            sprite,
        )

    def _draw_portrait(
        self,
        frame: Image.Image,
        portrait: Image.Image,
        anchor_x: float,
        anchor_y: float,
        width: float,
        height: float,
        rotation: float,
        scale_x: float,
        scale_y: float,
    ) -> None:
        draw_width = max(2.0, width * scale_x)
        draw_height = max(2.0, height * scale_y)

        cosine = math.cos(rotation)
        sine = math.sin(rotation)

        # Bounding box of the rotated rectangle whose bottom-centre is the
        # anchor, exactly like translate/rotate/drawImageRect on a canvas.
        corners = (
            (-draw_width / 2, -draw_height),
            (draw_width / 2, -draw_height),
            (draw_width / 2, 0),
            (-draw_width / 2, 0),
        )
        rotated = [
            (
                x * cosine - y * sine,
                x * sine + y * cosine,
            )
            for x, y in corners
        ]
        min_x = min(point[0] for point in rotated)
        max_x = max(point[0] for point in rotated)
        min_y = min(point[1] for point in rotated)
        max_y = max(point[1] for point in rotated)

        box_width = max(2, int(math.ceil(max_x - min_x)) + 2)
        box_height = max(2, int(math.ceil(max_y - min_y)) + 2)
        anchor_in_box_x = -min_x + 1
        anchor_in_box_y = -min_y + 1

        # One resample straight from the source portrait: scale then rotate
        # about the bottom centre. `transform` maps output pixels back to
        # source pixels, hence the inverse.
        source_width, source_height = portrait.size
        ratio_x = source_width / draw_width
        ratio_y = source_height / draw_height

        a = cosine * ratio_x
        b = sine * ratio_x
        c = (-cosine * anchor_in_box_x - sine * anchor_in_box_y) * ratio_x + source_width / 2
        d = -sine * ratio_y
        e = cosine * ratio_y
        f = (sine * anchor_in_box_x - cosine * anchor_in_box_y) * ratio_y + source_height / 2

        sprite = portrait.transform(
            (box_width, box_height),
            Image.AFFINE,
            (a, b, c, d, e, f),
            resample=Image.BICUBIC,
        )

        frame.paste(
            sprite,
            (
                int(round(anchor_x - anchor_in_box_x)),
                int(round(anchor_y - anchor_in_box_y)),
            ),
            sprite,
        )

    def _draw_mouth(
        self,
        frame: Image.Image,
        anchor_x: float,
        anchor_y: float,
        width: float,
        height: float,
        profile: character.MotionProfile,
        energy: float,
        shade: float,
    ) -> None:
        top = anchor_y - height
        center_x = anchor_x + width * 0.02
        center_y = top + height * profile.mouth_center_y

        mouth_width = max(2, int(width * profile.mouth_width))
        mouth_height = max(
            2, int(height * profile.mouth_height * (0.6 + energy * 0.9))
        )

        # Shade is quantised so the sprite cache hits: the difference between
        # adjacent 1/40 steps is invisible, and rebuilding a blurred ellipse for
        # every frame was measurable work.
        sprite = _mouth_sprite(
            mouth_width, mouth_height, int(round(shade * 40))
        )
        frame.paste(
            sprite,
            (int(center_x - mouth_width / 2), int(center_y - mouth_height / 2)),
            sprite,
        )

    # ------------------------------------------------------------------
    # Dissolve support
    # ------------------------------------------------------------------

    def _last_frame(self, scene_position: int) -> Image.Image | None:
        if scene_position < 0 or scene_position >= len(self.timings):
            return None

        cached = self._last_frame_cache.get(scene_position)
        if cached is not None:
            return cached

        timing = self.timings[scene_position]
        local = max(0, timing.duration_ms - 1)
        frame = self._render_scene(
            timing,
            local,
            local / timing.duration_ms if timing.duration_ms else 0.0,
        )
        self._last_frame_cache[scene_position] = frame
        return frame


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def _active_line(scene: SceneSpec, local_ms: int):
    for line in scene.dialogue:
        end = line.startMs + line.durationMs
        if line.startMs <= local_ms < end:
            return line
    return None


def _line_energy(line, local_ms: int) -> float:
    if line is None or line.durationMs <= 0:
        return 0.0
    progress = (local_ms - line.startMs) / line.durationMs
    return character.envelope(
        progress=min(1.0, max(0.0, progress)),
        syllables=character.syllable_count(line.text),
    )


@lru_cache(maxsize=1)
def _mouth_mask() -> Image.Image:
    """The radial falloff, built once at a fixed size."""
    base = 96
    mask = Image.new("L", (base, base), 0)
    pixels = mask.load()
    for y in range(base):
        for x in range(base):
            distance = math.hypot(x - base / 2, y - base / 2) / (base / 2)
            if distance >= 1:
                continue
            pixels[x, y] = int((1 - distance) ** 1.5 * 255)
    return mask


@lru_cache(maxsize=256)
def _mouth_sprite(width: int, height: int, shade_step: int) -> Image.Image:
    """A blurred dark ellipse, the same cue the call screen draws."""
    width = max(2, width)
    height = max(2, height)

    compiled = _mouth_mask().resize((width, height), Image.BILINEAR)

    alpha = min(1.0, max(0.0, shade_step / 40)) * 0.72
    sprite = Image.new("RGBA", (width, height), (42, 20, 20, 0))
    sprite.putalpha(compiled.point(lambda value: int(value * alpha)))
    return sprite
