"""Builds a complete, self-contained test movie.

Used by the test suite and available as a command:

    python -m tools.make_test_movie --out /data/output/demo

It writes five scene pictures, two transparent character portraits, a
speech-like dialogue mix, narration, a music bed, subtitles, and a
`schemaVersion: 1` manifest that exercises every feature the renderer claims:
different scene lengths and transitions, all camera moves, foreground and
background character slots, gestures, expressions, dialogue, narration and
music.

Everything is synthesised locally: no network, no model calls, no assets from
the repository.
"""

from __future__ import annotations

import argparse
import json
import math
import random
import struct
import wave
from dataclasses import dataclass
from pathlib import Path

from PIL import Image, ImageDraw

from app.assets import AssetStore
from app.config import settings

SAMPLE_RATE = 44100

SCENES = [
    {
        "title": "Rooftop at dusk",
        "duration_ms": 5000,
        "camera": "zoom_in",
        "transition": "fade",
        "colours": ((32, 44, 96), (232, 132, 96)),
    },
    {
        "title": "The long walk",
        "duration_ms": 4200,
        "camera": "pan_left",
        "transition": "dissolve",
        "colours": ((24, 72, 84), (126, 206, 176)),
    },
    {
        "title": "Market lights",
        "duration_ms": 6000,
        "camera": "drift",
        "transition": "cut",
        "colours": ((88, 30, 62), (250, 196, 92)),
    },
    {
        "title": "Quiet turn",
        "duration_ms": 3800,
        "camera": "zoom_out",
        "transition": "slide",
        "colours": ((22, 26, 44), (92, 108, 196)),
    },
    {
        "title": "Morning after",
        "duration_ms": 5200,
        "camera": "pan_right",
        "transition": "fade",
        "colours": ((40, 60, 74), (246, 214, 180)),
    },
]


@dataclass
class GeneratedMovie:
    manifest: dict
    manifest_path: Path
    owner: str
    dialogue_path: Path
    duration_ms: int
    scene_durations: list[int]


# ---------------------------------------------------------------------------
# Drawing helpers
# ---------------------------------------------------------------------------


def _gradient(width: int, height: int, top: tuple[int, int, int], bottom: tuple[int, int, int]) -> Image.Image:
    image = Image.new("RGB", (width, height))
    draw = ImageDraw.Draw(image)
    for y in range(height):
        mix = y / max(1, height - 1)
        draw.line(
            [(0, y), (width, y)],
            fill=(
                int(top[0] + (bottom[0] - top[0]) * mix),
                int(top[1] + (bottom[1] - top[1]) * mix),
                int(top[2] + (bottom[2] - top[2]) * mix),
            ),
        )
    return image


def _scene_image(index: int, title: str, colours, width: int, height: int) -> Image.Image:
    image = _gradient(width, height, colours[0], colours[1])
    draw = ImageDraw.Draw(image)

    # A sun, a horizon and a few blocks: enough detail to see camera motion
    # and transitions in the encoded result.
    sun_radius = int(height * 0.08)
    draw.ellipse(
        (
            int(width * 0.72) - sun_radius,
            int(height * 0.22) - sun_radius,
            int(width * 0.72) + sun_radius,
            int(height * 0.22) + sun_radius,
        ),
        fill=(255, 244, 214),
    )

    horizon = int(height * 0.68)
    for step in range(9):
        left = int(width * (step / 9))
        block_width = int(width / 9) + 2
        block_height = int(height * (0.08 + 0.05 * ((step * 7 + index) % 4)))
        draw.rectangle(
            [left, horizon - block_height, left + block_width, horizon + 4],
            fill=(18, 20, 32),
        )

    draw.line([(0, horizon), (width, horizon)], fill=(10, 12, 20), width=3)
    draw.text((24, 22), f"SCENE {index + 1}", fill=(255, 255, 255))
    draw.text((24, 44), title, fill=(255, 255, 255))
    return image


def _portrait(name: str, skin: tuple[int, int, int], accent: tuple[int, int, int]) -> Image.Image:
    width, height = 720, 960
    image = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)

    # Shoulders / body
    draw.rounded_rectangle(
        [width * 0.18, height * 0.52, width * 0.82, height * 0.98],
        radius=int(width * 0.16),
        fill=accent + (255,),
    )
    # Neck
    draw.rectangle(
        [width * 0.43, height * 0.42, width * 0.57, height * 0.56],
        fill=skin + (255,),
    )
    # Head
    draw.ellipse(
        [width * 0.28, height * 0.12, width * 0.72, height * 0.50],
        fill=skin + (255,),
    )
    # Hair
    draw.chord(
        [width * 0.26, height * 0.08, width * 0.74, height * 0.40],
        180,
        360,
        fill=(38, 30, 34, 255),
    )
    # Eyes
    for offset in (0.40, 0.60):
        draw.ellipse(
            [
                width * offset - 12,
                height * 0.27 - 12,
                width * offset + 12,
                height * 0.27 + 12,
            ],
            fill=(250, 250, 255, 255),
        )
        draw.ellipse(
            [
                width * offset - 5,
                height * 0.27 - 5,
                width * offset + 5,
                height * 0.27 + 5,
            ],
            fill=(24, 24, 32, 255),
        )

    draw.text((width * 0.36, height * 0.86), name, fill=(255, 255, 255))
    return image


# ---------------------------------------------------------------------------
# Audio synthesis
# ---------------------------------------------------------------------------


def _speech_like(text: str, sample_rate: int, seed: int, pitch: float) -> list[float]:
    """A syllabic buzz with a speech-ish envelope, so sync is audible."""
    rng = random.Random(seed)
    words = text.split()
    samples: list[float] = []

    for word in words:
        syllables = max(1, sum(1 for character in word.lower() if character in "aeiouy"))
        for index in range(syllables):
            length = int(sample_rate * rng.uniform(0.09, 0.16))
            base = pitch * rng.uniform(0.82, 1.24)
            for step in range(length):
                t = step / sample_rate
                envelope = math.sin(math.pi * step / length) ** 1.4
                value = (
                    math.sin(2 * math.pi * base * t)
                    + 0.5 * math.sin(2 * math.pi * base * 2 * t)
                    + 0.22 * math.sin(2 * math.pi * base * 3 * t)
                    + rng.uniform(-0.06, 0.06)
                )
                samples.append(0.28 * envelope * value)
            samples.extend([0.0] * int(sample_rate * 0.035))
        samples.extend([0.0] * int(sample_rate * rng.uniform(0.08, 0.16)))

    return samples


def _write_wav(path: Path, samples: list[float], sample_rate: int, channels: int = 1) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as handle:
        handle.setnchannels(channels)
        handle.setsampwidth(2)
        handle.setframerate(sample_rate)
        if channels == 1:
            data = b"".join(
                struct.pack("<h", max(-32767, min(32767, int(sample * 32767))))
                for sample in samples
            )
        else:
            frames = bytearray()
            for sample in samples:
                value = struct.pack("<h", max(-32767, min(32767, int(sample * 32767))))
                frames += value + value
            data = bytes(frames)
        handle.writeframes(data)


def _music(sample_rate: int, seconds: float) -> list[float]:
    """A slow four-chord pad, stereo-able and loop-friendly."""
    chords = [
        (220.0, 277.18, 329.63),
        (196.0, 246.94, 293.66),
        (174.61, 220.0, 261.63),
        (196.0, 246.94, 311.13),
    ]
    total = int(sample_rate * seconds)
    samples = [0.0] * total
    for index, chord in enumerate(chords):
        start = int(total * index / len(chords))
        end = int(total * (index + 1) / len(chords))
        for frame in range(start, min(end, total)):
            t = frame / sample_rate
            local = (frame - start) / max(1, end - start)
            envelope = math.sin(math.pi * local) ** 0.8 * 0.12
            value = sum(math.sin(2 * math.pi * frequency * t) for frequency in chord)
            samples[frame] += envelope * value / 3
    return samples


def _mix_dialogue(
    lines: list[dict],
    total_ms: int,
    sample_rate: int,
) -> list[float]:
    total_frames = int(total_ms * sample_rate / 1000) + sample_rate
    buffer = [0.0] * total_frames

    for line in lines:
        start = int(line["absoluteStartMs"] * sample_rate / 1000)
        for frame, sample in enumerate(line["samples"]):
            index = start + frame
            if 0 <= index < total_frames:
                buffer[index] += sample
    return buffer


# ---------------------------------------------------------------------------
# Movie builder
# ---------------------------------------------------------------------------


def build_test_movie(
    store: AssetStore,
    owner: str = "test-owner",
    *,
    width: int = 640,
    height: int = 360,
    fps: int = 24,
    output_dir: Path | None = None,
) -> GeneratedMovie:
    output_dir = output_dir or (settings.data_dir / "output" / "test-movie")
    output_dir.mkdir(parents=True, exist_ok=True)
    owner = owner or "test-owner"

    def upload(name: str, path: Path, content_type: str) -> str:
        asset_id, _extension, _size = store.save_upload(
            owner, name, content_type, path.read_bytes()
        )
        return asset_id

    # ---- scene pictures ----
    scene_images: list[str] = []
    for index, scene in enumerate(SCENES):
        path = output_dir / f"scene_{index}.png"
        image = _scene_image(index, scene["title"], scene["colours"], 1280, 720)
        image.save(path)
        scene_images.append(upload(path.name, path, "image/png"))

    # ---- portraits ----
    portraits = {
        "mia": _portrait("Mia", (238, 198, 172), (92, 76, 190)),
        "rex": _portrait("Rex", (206, 168, 132), (58, 138, 112)),
    }
    portrait_assets: dict[str, str] = {}
    for key, image in portraits.items():
        path = output_dir / f"portrait_{key}.png"
        image.save(path)
        portrait_assets[key] = upload(path.name, path, "image/png")

    # ---- dialogue ----
    script = [
        # scene, character, name, text, start, camera/pose info
        (0, "mia", "Mia", "Every city looks softer from up here.", 320, "happy", "lean_in"),
        (0, "rex", "Rex", "That is because you never pay the rent.", 2600, "amused", "laugh"),
        (1, "mia", "Mia", "Walk with me. The market stays open late.", 320, "affectionate", "nod"),
        (2, "rex", "Rex", "I can smell the peppers from the corner.", 300, "excited", "gasp"),
        (2, "mia", "Mia", "Then hurry up, before the lights go out.", 3800, "playful", "wave"),
        (3, "mia", "Mia", "Do you ever think about leaving?", 320, "thoughtful", "tilt_head"),
        (4, "rex", "Rex", "Every morning. Then the bread arrives.", 320, "happy", "smile"),
        (4, "mia", "Mia", "Good answer. Let us go home.", 2900, "affectionate", "nod"),
    ]

    dialogue_files: list[dict] = []

    for index, (scene_index, character_id, name, text, start_ms, emotion, action) in enumerate(script):
        samples = _speech_like(
            text,
            SAMPLE_RATE,
            seed=index + 7,
            pitch=196.0 if character_id == "mia" else 146.0,
        )
        path = output_dir / f"line_{index}.wav"
        _write_wav(path, samples, SAMPLE_RATE, channels=1)
        duration_ms = int(len(samples) / SAMPLE_RATE * 1000)

        dialogue_files.append(
            {
                "scene": scene_index,
                "characterId": character_id,
                "name": name,
                "text": text,
                "startMs": start_ms,
                "durationMs": duration_ms,
                "emotion": emotion,
                "action": action,
                "path": path,
                "samples": samples,
            }
        )

    # Scene lengths follow the same rule as `MovieTimeline`: never shorter than
    # the planned beat, never shorter than its dialogue plus a tail, and never
    # shorter than the 2.5 s minimum. Doing this here keeps the generated
    # manifest self-consistent (dialogue never runs past its scene).
    scene_durations: list[int] = []
    for index, scene in enumerate(SCENES):
        planned = scene["duration_ms"]
        last_line_end = max(
            (
                entry["startMs"] + entry["durationMs"]
                for entry in dialogue_files
                if entry["scene"] == index
            ),
            default=0,
        )
        scene_durations.append(max(2500, planned, last_line_end + 480))

    # Absolute line positions use the final scene lengths.
    for entry in dialogue_files:
        entry["absoluteStartMs"] = (
            sum(scene_durations[: entry["scene"]]) + entry["startMs"]
        )

    total_ms = sum(scene_durations)
    dialogue_mix = _mix_dialogue(dialogue_files, total_ms, SAMPLE_RATE)
    dialogue_mix_path = output_dir / "dialogue_mix.wav"
    _write_wav(dialogue_mix_path, dialogue_mix, SAMPLE_RATE, channels=2)
    dialogue_asset = upload(dialogue_mix_path.name, dialogue_mix_path, "audio/wav")

    # ---- narration ----
    narration_samples = _speech_like(
        "Yoked In studios presents a small test movie about two friends.",
        SAMPLE_RATE,
        seed=99,
        pitch=120.0,
    )
    narration_path = output_dir / "narration.wav"
    _write_wav(narration_path, narration_samples, SAMPLE_RATE, channels=1)
    narration_asset = upload(narration_path.name, narration_path, "audio/wav")

    # ---- music ----
    music_path = output_dir / "music.wav"
    _write_wav(music_path, _music(SAMPLE_RATE, 12.0), SAMPLE_RATE, channels=2)
    music_asset = upload(music_path.name, music_path, "audio/wav")

    # ---- manifest ----
    cast = {
        "mia": {
            "characterId": "mia",
            "name": "Mia",
            "category": "human",
            "portraitAssetId": portrait_assets["mia"],
        },
        "rex": {
            "characterId": "rex",
            "name": "Rex",
            "category": "animal",
            "portraitAssetId": portrait_assets["rex"],
        },
    }

    placements = {
        0: [
            ("mia", "left", 1.0),
            ("rex", "back_right", 0.96),
        ],
        1: [("mia", "centre", 1.02)],
        2: [
            ("rex", "right", 1.0),
            ("mia", "back_left", 0.94),
        ],
        3: [("mia", "centre", 0.98)],
        4: [
            ("mia", "left", 1.0),
            ("rex", "right", 1.0),
        ],
    }

    scenes: list[dict] = []
    for index, scene in enumerate(SCENES):
        lines = []
        for entry in dialogue_files:
            if entry["scene"] != index:
                continue
            lines.append(
                {
                    "characterId": entry["characterId"],
                    "characterName": entry["name"],
                    "text": entry["text"],
                    "startMs": entry["startMs"],
                    "durationMs": entry["durationMs"],
                    "expression": {
                        "emotion": entry["emotion"],
                        "action": entry["action"],
                        "intensity": 0.75,
                    },
                }
            )

        characters = []
        for character_id, slot, scale in placements[index]:
            base = cast[character_id]
            match = next(
                (line for line in lines if line["characterId"] == character_id),
                None,
            )
            characters.append(
                {
                    **base,
                    "slot": slot,
                    "scale": scale,
                    "expression": (
                        match["expression"]
                        if match
                        else {"emotion": "neutral", "action": "none", "intensity": 0.5}
                    ),
                }
            )

        scenes.append(
            {
                "index": index,
                "title": scene["title"],
                "description": f"Generated scene {index + 1} for renderer tests.",
                "durationMs": scene_durations[index],
                "imageAssetId": scene_images[index],
                "camera": scene["camera"],
                "transition": scene["transition"],
                "characters": characters,
                "dialogue": lines,
            }
        )

    manifest = {
        "schemaVersion": 1,
        "movieId": "test-movie-five-scenes",
        "title": "Rooftop Test Movie",
        "output": {
            "width": width,
            "height": height,
            "fps": fps,
            "videoBitrateKbps": 2400,
        },
        "scenes": scenes,
        "subtitles": {
            "enabled": True,
            "fontScale": 1.0,
            "safeArea": 0.085,
            "speakerNames": True,
        },
        "audio": {
            "dialogueAssetId": dialogue_asset,
            "dialogueVolume": 1.0,
            "musicAssetId": music_asset,
            "musicVolume": 0.3,
            "duckMusicUnderDialogue": True,
            "narration": [
                {
                    "text": "A small test movie.",
                    "startMs": 1500,
                    "durationMs": 3000,
                    "volume": 0.9,
                    "audioAssetId": narration_asset,
                }
            ],
        },
    }

    manifest_path = output_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")

    return GeneratedMovie(
        manifest=manifest,
        manifest_path=manifest_path,
        owner=owner,
        dialogue_path=dialogue_mix_path,
        duration_ms=total_ms,
        scene_durations=scene_durations,
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=None)
    parser.add_argument("--width", type=int, default=640)
    parser.add_argument("--height", type=int, default=360)
    parser.add_argument("--fps", type=int, default=24)
    parser.add_argument("--owner", default="test-owner")
    args = parser.parse_args()

    store = AssetStore(settings)
    movie = build_test_movie(
        store,
        args.owner,
        width=args.width,
        height=args.height,
        fps=args.fps,
        output_dir=args.out,
    )
    print(f"manifest: {movie.manifest_path}")
    print(f"owner:    {movie.owner}")
    print(f"duration: {movie.duration_ms} ms")


if __name__ == "__main__":
    main()
