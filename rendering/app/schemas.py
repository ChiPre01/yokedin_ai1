"""The versioned rendering manifest.

This is the contract between the Flutter editor and the renderer. It is
deliberately a superset of what the on-device renderer reads, so switching
between "This device" and "Render service" never changes the movie: the same
`MovieModel`, characters and timeline produce both.

Validation is strict (unknown fields are rejected, sizes and counts are
bounded) because the service accepts input from a client. Anything that cannot
be rendered faithfully is rejected with a message a user can act on rather than
silently degraded.
"""

from __future__ import annotations

import math
import re
from typing import Annotated, Literal
from urllib.parse import urlparse

from pydantic import (
    BaseModel,
    ConfigDict,
    Field,
    StringConstraints,
    field_validator,
    model_validator,
)

from . import SCHEMA_VERSION

# ---------------------------------------------------------------------------
# Vocabularies (mirrors of the Dart enums)
# ---------------------------------------------------------------------------

CAMERA_MOVES = ("still", "zoom_in", "zoom_out", "pan_left", "pan_right", "drift")
TRANSITIONS = ("cut", "fade", "slide", "dissolve")
SLOTS = ("left", "centre", "right", "back_left", "back_right")
EMOTIONS = (
    "neutral",
    "happy",
    "amused",
    "excited",
    "affectionate",
    "playful",
    "thoughtful",
    "proud",
    "shy",
    "surprised",
    "concerned",
    "sad",
    "angry",
    "fearful",
    "tired",
)
GESTURES = (
    "none",
    "smile",
    "laugh",
    "wave",
    "nod",
    "shake_head",
    "shrug",
    "look_away",
    "lean_in",
    "tilt_head",
    "sigh",
    "wink",
    "frown",
    "gasp",
)
CATEGORIES = ("human", "animal", "mythical", "legendary", "object", "fantasy")

SUPPORTED_FPS = (12, 15, 24, 25, 30, 50, 60)
MIN_DURATION_MS = 500
MAX_TOTAL_DURATION_MS = 600_000
MIN_SCENE_MS = 2_500
MAX_SCENE_MS = 120_000

_SAFE_ID = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
_ASSET_ID = re.compile(r"^[A-Za-z0-9]{8,64}$")
_CONTROL_CHARS = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f]")


class ManifestError(ValueError):
    """Raised when a manifest cannot be rendered as written."""


def _clean_text(value: str) -> str:
    return _CONTROL_CHARS.sub("", value).strip()


def validate_media_url(value: str) -> str:
    """Only https URLs, of a sane length, are fetchable.

    Local file URLs, data URLs and other schemes are rejected: the renderer is
    a server and must never read its own disk because a manifest asked it to.
    """
    url = value.strip()
    if not url:
        return ""
    if len(url) > 2048:
        raise ValueError("asset URL is too long")
    parsed = urlparse(url)
    if parsed.scheme != "https":
        raise ValueError("asset URL must use https")
    if not parsed.hostname:
        raise ValueError("asset URL has no host")
    return url


class _Asset(BaseModel):
    """Either a remote https URL or an asset uploaded to this service."""

    model_config = ConfigDict(extra="forbid")

    url: str = ""
    assetId: str = ""

    @field_validator("url")
    @classmethod
    def _url(cls, value: str) -> str:
        return validate_media_url(value)

    @field_validator("assetId")
    @classmethod
    def _asset_id(cls, value: str) -> str:
        raw = value.strip()
        if raw and not _ASSET_ID.match(raw):
            raise ValueError("assetId is not a valid asset identifier")
        return raw

    @model_validator(mode="after")
    def _one_source(self) -> "_Asset":
        if bool(self.url) == bool(self.assetId):
            raise ValueError("exactly one of url or assetId is required")
        return self


class Expression(BaseModel):
    model_config = ConfigDict(extra="forbid")

    emotion: str = "neutral"
    action: str = "none"
    intensity: float = 0.5

    @field_validator("emotion")
    @classmethod
    def _emotion(cls, value: str) -> str:
        raw = value.strip().lower().replace(" ", "_").replace("-", "_")
        return raw if raw in EMOTIONS else "neutral"

    @field_validator("action")
    @classmethod
    def _action(cls, value: str) -> str:
        raw = value.strip().lower().replace(" ", "_").replace("-", "_")
        return raw if raw in GESTURES else "none"

    @field_validator("intensity")
    @classmethod
    def _intensity(cls, value: float) -> float:
        if not math.isfinite(value):
            return 0.5
        return min(1.0, max(0.0, float(value)))


class CharacterPlacement(BaseModel):
    model_config = ConfigDict(extra="forbid")

    characterId: str
    name: str = ""
    category: str = "human"
    portraitUrl: str = ""
    portraitAssetId: str = ""
    slot: str = "centre"
    scale: float = 1.0
    expression: Expression = Field(default_factory=Expression)

    @field_validator("characterId")
    @classmethod
    def _id(cls, value: str) -> str:
        raw = value.strip()
        if not _SAFE_ID.match(raw):
            raise ValueError("characterId must be 1-128 letters, digits, - or _")
        return raw

    @field_validator("name")
    @classmethod
    def _name(cls, value: str) -> str:
        return _clean_text(value)[:120]

    @field_validator("category")
    @classmethod
    def _category(cls, value: str) -> str:
        raw = value.strip().lower()
        return raw if raw in CATEGORIES else "human"

    @field_validator("portraitUrl")
    @classmethod
    def _portrait(cls, value: str) -> str:
        return validate_media_url(value)

    @field_validator("portraitAssetId")
    @classmethod
    def _portrait_asset(cls, value: str) -> str:
        raw = value.strip()
        if raw and not _ASSET_ID.match(raw):
            raise ValueError("portraitAssetId is not a valid asset identifier")
        return raw

    @field_validator("slot")
    @classmethod
    def _slot(cls, value: str) -> str:
        raw = value.strip().lower().replace(" ", "_")
        return raw if raw in SLOTS else "centre"

    @field_validator("scale")
    @classmethod
    def _scale(cls, value: float) -> float:
        if not math.isfinite(value):
            return 1.0
        return min(1.35, max(0.75, float(value)))

    @model_validator(mode="after")
    def _portrait_optional(self) -> "CharacterPlacement":
        # A character without a portrait is allowed: the scene still renders,
        # and the validator only guarantees the two sources are not both set.
        if self.portraitUrl and self.portraitAssetId:
            raise ValueError("a character may have either portraitUrl or portraitAssetId")
        return self


class DialogueLine(BaseModel):
    model_config = ConfigDict(extra="forbid")

    characterId: str = ""
    characterName: str = ""
    text: str
    startMs: int = 0
    durationMs: int = 0
    expression: Expression = Field(default_factory=Expression)
    audioUrl: str = ""
    audioAssetId: str = ""

    @field_validator("characterId")
    @classmethod
    def _character(cls, value: str) -> str:
        raw = value.strip()
        if raw and not _SAFE_ID.match(raw):
            raise ValueError("dialogue characterId is invalid")
        return raw

    @field_validator("characterName")
    @classmethod
    def _name(cls, value: str) -> str:
        return _clean_text(value)[:120]

    @field_validator("text")
    @classmethod
    def _text(cls, value: str) -> str:
        cleaned = _clean_text(value)
        if not cleaned:
            raise ValueError("a dialogue line needs text")
        if len(cleaned) > 2000:
            raise ValueError("a dialogue line is limited to 2000 characters")
        return cleaned

    @field_validator("startMs")
    @classmethod
    def _start(cls, value: int) -> int:
        if value < 0 or value > MAX_SCENE_MS:
            raise ValueError("dialogue startMs is out of range")
        return int(value)

    @field_validator("durationMs")
    @classmethod
    def _duration(cls, value: int) -> int:
        if value < 0 or value > MAX_SCENE_MS:
            raise ValueError("dialogue durationMs is out of range")
        return int(value)

    @field_validator("audioUrl")
    @classmethod
    def _audio_url(cls, value: str) -> str:
        return validate_media_url(value)

    @field_validator("audioAssetId")
    @classmethod
    def _audio_asset(cls, value: str) -> str:
        raw = value.strip()
        if raw and not _ASSET_ID.match(raw):
            raise ValueError("audioAssetId is not a valid asset identifier")
        return raw

    @model_validator(mode="after")
    def _one_audio(self) -> "DialogueLine":
        if self.audioUrl and self.audioAssetId:
            raise ValueError("a line may have either audioUrl or audioAssetId")
        return self


class SceneSpec(BaseModel):
    model_config = ConfigDict(extra="forbid")

    index: int
    title: str = ""
    description: str = ""
    durationMs: int
    imageUrl: str = ""
    imageAssetId: str = ""
    camera: str = "still"
    transition: str = "fade"
    characters: list[CharacterPlacement] = Field(default_factory=list, max_length=6)
    dialogue: list[DialogueLine] = Field(default_factory=list, max_length=16)

    @field_validator("index")
    @classmethod
    def _index(cls, value: int) -> int:
        if value < 0 or value > 255:
            raise ValueError("scene index must be 0-255")
        return int(value)

    @field_validator("title")
    @classmethod
    def _title(cls, value: str) -> str:
        return _clean_text(value)[:200]

    @field_validator("description")
    @classmethod
    def _description(cls, value: str) -> str:
        return _clean_text(value)[:4000]

    @field_validator("durationMs")
    @classmethod
    def _duration(cls, value: int) -> int:
        if value < MIN_DURATION_MS or value > MAX_SCENE_MS:
            raise ValueError(
                f"scene duration must be {MIN_DURATION_MS}-{MAX_SCENE_MS} ms"
            )
        return int(value)

    @field_validator("imageUrl")
    @classmethod
    def _image(cls, value: str) -> str:
        return validate_media_url(value)

    @field_validator("imageAssetId")
    @classmethod
    def _image_asset(cls, value: str) -> str:
        raw = value.strip()
        if raw and not _ASSET_ID.match(raw):
            raise ValueError("imageAssetId is not a valid asset identifier")
        return raw

    @field_validator("camera")
    @classmethod
    def _camera(cls, value: str) -> str:
        raw = value.strip().lower()
        if raw not in CAMERA_MOVES:
            raise ValueError(f"camera must be one of {', '.join(CAMERA_MOVES)}")
        return raw

    @field_validator("transition")
    @classmethod
    def _transition(cls, value: str) -> str:
        raw = value.strip().lower()
        if raw not in TRANSITIONS:
            raise ValueError(f"transition must be one of {', '.join(TRANSITIONS)}")
        return raw

    @model_validator(mode="after")
    def _media(self) -> "SceneSpec":
        if self.imageUrl and self.imageAssetId:
            raise ValueError("a scene may have either imageUrl or imageAssetId")
        if self.dialogue:
            last = max(line.startMs + line.durationMs for line in self.dialogue)
            if last > self.durationMs + 1_000:
                raise ValueError(
                    "scene dialogue runs past the end of the scene "
                    f"(dialogue ends at {last} ms, scene is {self.durationMs} ms)"
                )
        return self


class OutputSpec(BaseModel):
    model_config = ConfigDict(extra="forbid")

    width: int
    height: int
    fps: int = 24
    videoBitrateKbps: int = 4200

    @field_validator("width", "height")
    @classmethod
    def _dimension(cls, value: int) -> int:
        if value < 240 or value > 3840:
            raise ValueError("width and height must be 240-3840")
        if value % 2:
            raise ValueError("width and height must be even for H.264")
        return int(value)

    @field_validator("fps")
    @classmethod
    def _fps(cls, value: int) -> int:
        if value not in SUPPORTED_FPS:
            raise ValueError(f"fps must be one of {SUPPORTED_FPS}")
        return int(value)

    @field_validator("videoBitrateKbps")
    @classmethod
    def _bitrate(cls, value: int) -> int:
        if value < 400 or value > 20_000:
            raise ValueError("videoBitrateKbps must be 400-20000")
        return int(value)

    @model_validator(mode="after")
    def _size(self) -> "OutputSpec":
        if self.width * self.height > 3840 * 2160:
            raise ValueError("output is larger than 4K")
        return self


class NarrationCue(BaseModel):
    model_config = ConfigDict(extra="forbid")

    text: str = ""
    startMs: int = 0
    durationMs: int = 0
    volume: float = 1.0
    audioUrl: str = ""
    audioAssetId: str = ""

    @field_validator("text")
    @classmethod
    def _text(cls, value: str) -> str:
        return _clean_text(value)[:2000]

    @field_validator("startMs")
    @classmethod
    def _start(cls, value: int) -> int:
        if value < 0 or value > MAX_TOTAL_DURATION_MS:
            raise ValueError("narration startMs is out of range")
        return int(value)

    @field_validator("durationMs")
    @classmethod
    def _duration(cls, value: int) -> int:
        if value < 0 or value > MAX_TOTAL_DURATION_MS:
            raise ValueError("narration durationMs is out of range")
        return int(value)

    @field_validator("volume")
    @classmethod
    def _volume(cls, value: float) -> float:
        if not math.isfinite(value):
            return 1.0
        return min(2.0, max(0.0, float(value)))

    @field_validator("audioUrl")
    @classmethod
    def _audio_url(cls, value: str) -> str:
        return validate_media_url(value)

    @field_validator("audioAssetId")
    @classmethod
    def _audio_asset(cls, value: str) -> str:
        raw = value.strip()
        if raw and not _ASSET_ID.match(raw):
            raise ValueError("audioAssetId is not a valid asset identifier")
        return raw

    @model_validator(mode="after")
    def _one_audio(self) -> "NarrationCue":
        if self.audioUrl and self.audioAssetId:
            raise ValueError("narration may have either audioUrl or audioAssetId")
        return self


class AudioSpec(BaseModel):
    """The movie's audio bed.

    ``dialogueAssetId`` is the pre-mixed, full-length dialogue track that the
    Flutter app already builds with `MovieVoiceBuilder`. Using it is what keeps
    speech, subtitles and scene changes on one clock: the renderer never has to
    guess line timings. Per-line ``audioAssetId`` values are still supported for
    clients that upload individual lines instead.
    """

    model_config = ConfigDict(extra="forbid")

    dialogueUrl: str = ""
    dialogueAssetId: str = ""
    dialogueVolume: float = 1.0

    musicUrl: str = ""
    musicAssetId: str = ""
    musicVolume: float = 0.28
    duckMusicUnderDialogue: bool = True

    narration: list[NarrationCue] = Field(default_factory=list, max_length=64)
    normalize: bool = True

    @field_validator("dialogueUrl", "musicUrl")
    @classmethod
    def _url(cls, value: str) -> str:
        return validate_media_url(value)

    @field_validator("dialogueAssetId", "musicAssetId")
    @classmethod
    def _asset(cls, value: str) -> str:
        raw = value.strip()
        if raw and not _ASSET_ID.match(raw):
            raise ValueError("not a valid asset identifier")
        return raw

    @field_validator("dialogueVolume", "musicVolume")
    @classmethod
    def _volume(cls, value: float) -> float:
        if not math.isfinite(value):
            return 1.0
        return min(2.0, max(0.0, float(value)))

    @model_validator(mode="after")
    def _one_source(self) -> "AudioSpec":
        if self.dialogueUrl and self.dialogueAssetId:
            raise ValueError("audio may use either dialogueUrl or dialogueAssetId")
        if self.musicUrl and self.musicAssetId:
            raise ValueError("music may use either musicUrl or musicAssetId")
        return self


class SubtitleSpec(BaseModel):
    model_config = ConfigDict(extra="forbid")

    enabled: bool = True
    fontScale: float = 1.0
    safeArea: float = 0.085
    speakerNames: bool = True

    @field_validator("fontScale")
    @classmethod
    def _scale(cls, value: float) -> float:
        if not math.isfinite(value):
            return 1.0
        return min(2.0, max(0.5, float(value)))

    @field_validator("safeArea")
    @classmethod
    def _safe(cls, value: float) -> float:
        if not math.isfinite(value):
            return 0.085
        return min(0.3, max(0.0, float(value)))


class Manifest(BaseModel):
    """`schemaVersion: 1` — the whole render request."""

    model_config = ConfigDict(extra="forbid")

    schemaVersion: Literal[1] = SCHEMA_VERSION
    movieId: Annotated[str, StringConstraints(max_length=128)] = ""
    title: Annotated[str, StringConstraints(max_length=200)] = "Yoked In movie"
    output: OutputSpec
    scenes: list[SceneSpec] = Field(min_length=1, max_length=48)
    subtitles: SubtitleSpec = Field(default_factory=SubtitleSpec)
    audio: AudioSpec = Field(default_factory=AudioSpec)

    @field_validator("movieId")
    @classmethod
    def _movie(cls, value: str) -> str:
        raw = value.strip()
        if not raw:
            return ""
        if not _SAFE_ID.match(raw):
            raise ValueError("movieId must be 1-128 letters, digits, - or _")
        return raw

    @field_validator("title")
    @classmethod
    def _title(cls, value: str) -> str:
        cleaned = _clean_text(value)
        return cleaned or "Yoked In movie"

    @model_validator(mode="after")
    def _coherent(self) -> "Manifest":
        indexes = [scene.index for scene in self.scenes]
        if len(set(indexes)) != len(indexes):
            raise ValueError("two scenes share the same index")

        total = 0
        for scene in self.scenes:
            total += max(
                MIN_SCENE_MS,
                scene.durationMs,
                max(
                    (line.startMs + line.durationMs for line in scene.dialogue),
                    default=0,
                ),
            )
        if total > MAX_TOTAL_DURATION_MS:
            raise ValueError(
                f"movie is {total} ms long; the limit is {MAX_TOTAL_DURATION_MS} ms"
            )
        if total < MIN_DURATION_MS:
            raise ValueError("movie is too short to render")
        return self

    # -- helpers ------------------------------------------------------------

    def ordered_scenes(self) -> list[SceneSpec]:
        return sorted(self.scenes, key=lambda scene: scene.index)

    def scene_duration_ms(self, scene: SceneSpec) -> int:
        """The scene's length, resolved exactly as `MovieTimeline` does."""
        longest_line = max(
            (line.startMs + line.durationMs for line in scene.dialogue),
            default=0,
        )
        return max(MIN_SCENE_MS, scene.durationMs, longest_line)

    def total_duration_ms(self) -> int:
        return sum(self.scene_duration_ms(scene) for scene in self.ordered_scenes())

    def asset_references(self) -> list[tuple[str, str]]:
        """Every uploaded asset id in the manifest, with what it is for."""
        found: list[tuple[str, str]] = []
        for scene in self.scenes:
            if scene.imageAssetId:
                found.append((scene.imageAssetId, f"scene {scene.index} image"))
            for character in scene.characters:
                if character.portraitAssetId:
                    found.append(
                        (
                            character.portraitAssetId,
                            f"scene {scene.index} portrait {character.name}",
                        )
                    )
            for line in scene.dialogue:
                if line.audioAssetId:
                    found.append((line.audioAssetId, f"scene {scene.index} line"))
        if self.audio.dialogueAssetId:
            found.append((self.audio.dialogueAssetId, "dialogue mix"))
        if self.audio.musicAssetId:
            found.append((self.audio.musicAssetId, "music"))
        for index, cue in enumerate(self.audio.narration):
            if cue.audioAssetId:
                found.append((cue.audioAssetId, f"narration {index}"))
        return found


def parse_manifest(payload: object) -> Manifest:
    """Validates a manifest and turns pydantic's error into a short message."""
    try:
        return Manifest.model_validate(payload)
    except Exception as error:  # pydantic.ValidationError
        raise ManifestError(_describe(error)) from error


def _describe(error: Exception) -> str:
    errors = getattr(error, "errors", None)
    if callable(errors):
        details = errors()
        if details:
            first = details[0]
            location = ".".join(str(part) for part in first.get("loc", ()))
            message = first.get("msg", "is invalid")
            return f"{location}: {message}" if location else str(message)
    return str(error)
