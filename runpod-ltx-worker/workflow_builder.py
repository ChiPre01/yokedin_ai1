"""Request validation and ComfyUI API workflow preparation for LTX-2.5."""

from __future__ import annotations

import copy
import json
import random
from dataclasses import dataclass
from pathlib import Path
from typing import Any


class InputValidationError(ValueError):
    """Raised when a job payload violates LTX-2.5 generation constraints."""


DEFAULT_WIDTH = 1280
DEFAULT_HEIGHT = 704
DEFAULT_FPS = 24
DEFAULT_FRAMES = 121
DEFAULT_OUTPUT_FORMAT = "mp4"
DEFAULT_IMG_STRENGTH = 0.7

# Hard ceilings for the first paid RTX 5090 (32 GB) test. Never shrink silently.
MIN_DIMENSION = 256
DIMENSION_STEP = 32
MAX_DIMENSION = 1920


@dataclass(frozen=True)
class GenerationLimits:
    """Configurable GPU-safety ceilings for one worker deployment."""

    max_frames: int = 121
    max_duration_s: float = 5.0
    max_width: int = 1280
    max_height: int = 704
    max_pixels: int = 1280 * 704
    allowed_fps: tuple[float, ...] = (24.0,)
    min_dimension: int = MIN_DIMENSION
    dimension_step: int = DIMENSION_STEP

    def describe(self) -> str:
        """Return a short human-readable summary used in validation errors."""
        fps_text = ", ".join(f"{fps:g}" for fps in self.allowed_fps)
        return (
            f"max {self.max_frames} frames (~{self.max_duration_s:g}s at {fps_text} fps), "
            f"max {self.max_width}x{self.max_height}, "
            f"{self.min_dimension}-{MAX_DIMENSION} px per side in steps of {self.dimension_step}"
        )


DEFAULT_LIMITS = GenerationLimits()


@dataclass(frozen=True)
class GenerationRequest:
    """Normalized and validated generation parameters for one Runpod job."""

    job_id: str
    prompt: str
    negative_prompt: str
    width: int
    height: int
    fps: float
    frame_count: int
    duration_seconds: float
    seed: int
    output_format: str
    user_id: str | None
    output_r2_key: str | None
    input_image_r2_key: str | None
    input_image_url: str | None
    input_image_base64: str | None
    input_image_filename: str
    image_strength: float


def _parse_int(value: Any, name: str) -> int:
    if isinstance(value, bool):
        raise InputValidationError(f"'{name}' must be an integer, not a boolean.")
    try:
        parsed = int(value)
    except (TypeError, ValueError) as exc:
        raise InputValidationError(f"'{name}' must be an integer.") from exc
    if isinstance(value, float) and not value.is_integer():
        raise InputValidationError(f"'{name}' must be a whole integer.")
    return parsed


def _parse_float(value: Any, name: str) -> float:
    if isinstance(value, bool):
        raise InputValidationError(f"'{name}' must be a number, not a boolean.")
    try:
        parsed = float(value)
    except (TypeError, ValueError) as exc:
        raise InputValidationError(f"'{name}' must be a number.") from exc
    if parsed != parsed:  # NaN
        raise InputValidationError(f"'{name}' must be a finite number.")
    return parsed


def validate_generation_input(
    job_input: dict[str, Any],
    fallback_job_id: str,
    *,
    limits: GenerationLimits | None = None,
    authenticated_user_id: str | None = None,
) -> GenerationRequest:
    """Validate and normalize job['input'] without mutating or downscaling constraints.

    `authenticated_user_id` must come from a verified job signature. A `user_id`
    field inside the job input is never trusted: it must match the verified
    identity or it is rejected.
    """
    if not isinstance(job_input, dict):
        raise InputValidationError("Job input must be a JSON object.")
    lim = limits or DEFAULT_LIMITS

    job_id = str(job_input.get("job_id") or fallback_job_id or "").strip()
    if not job_id:
        raise InputValidationError("'job_id' is required.")
    if len(job_id) > 128 or any(ch in job_id for ch in ("/", "\\", "..", "\x00")):
        raise InputValidationError("'job_id' contains invalid path characters.")

    prompt = str(job_input.get("prompt") or "").strip()
    if not prompt:
        raise InputValidationError("'prompt' is required and cannot be empty.")
    if len(prompt) > 4000:
        raise InputValidationError("'prompt' exceeds maximum length of 4000 characters.")

    negative_prompt = str(job_input.get("negative_prompt") or "").strip()
    if len(negative_prompt) > 2000:
        raise InputValidationError("'negative_prompt' exceeds maximum length of 2000 characters.")

    # Exactly one character image input mechanism must be supplied.
    input_image_r2_key = (
        str(job_input["input_image_r2_key"]).strip()
        if job_input.get("input_image_r2_key") is not None
        else None
    )
    input_image_url = (
        str(job_input["input_image_url"]).strip()
        if job_input.get("input_image_url") is not None
        else None
    )
    input_image_base64 = (
        str(job_input["input_image_base64"]).strip()
        if job_input.get("input_image_base64") is not None
        else None
    )
    provided_sources = [
        bool(input_image_r2_key),
        bool(input_image_url),
        bool(input_image_base64),
    ]
    if sum(provided_sources) == 0:
        raise InputValidationError(
            "An input character image is required via 'input_image_r2_key', "
            "'input_image_url', or 'input_image_base64'."
        )
    if sum(provided_sources) > 1:
        raise InputValidationError(
            "Provide only one of 'input_image_r2_key', 'input_image_url', or 'input_image_base64'."
        )
    if input_image_url and not (
        input_image_url.startswith("https://") or input_image_url.startswith("http://")
    ):
        raise InputValidationError("'input_image_url' must be an http(s) URL.")
    if input_image_r2_key and (".." in input_image_r2_key or input_image_r2_key.startswith("/")):
        raise InputValidationError("'input_image_r2_key' is invalid.")

    width = _parse_int(job_input.get("width", DEFAULT_WIDTH), "width")
    height = _parse_int(job_input.get("height", DEFAULT_HEIGHT), "height")
    if width < lim.min_dimension or width % lim.dimension_step != 0:
        raise InputValidationError(
            f"'width' must be at least {lim.min_dimension} and divisible by "
            f"{lim.dimension_step} (got {width}). Limits: {lim.describe()}."
        )
    if height < lim.min_dimension or height % lim.dimension_step != 0:
        raise InputValidationError(
            f"'height' must be at least {lim.min_dimension} and divisible by "
            f"{lim.dimension_step} (got {height}). Limits: {lim.describe()}."
        )
    if width > lim.max_width or height > lim.max_height or width * height > lim.max_pixels:
        raise InputValidationError(
            f"Requested resolution {width}x{height} exceeds this worker's limit. "
            f"Limits: {lim.describe()}. Reduce the resolution and try again."
        )

    fps = _parse_float(job_input.get("fps", DEFAULT_FPS), "fps")
    if not any(abs(fps - allowed) < 1e-6 for allowed in lim.allowed_fps):
        allowed_text = ", ".join(f"{value:g}" for value in lim.allowed_fps)
        raise InputValidationError(
            f"'fps' must be one of [{allowed_text}] on this worker (got {fps})."
        )

    # Determine frame_count from explicit frame_count or duration_seconds.
    # The frame count drives VRAM use, so it is the primary safety limit.
    if job_input.get("frame_count") is not None:
        frame_count = _parse_int(job_input["frame_count"], "frame_count")
        if frame_count < 9 or (frame_count - 1) % 8 != 0:
            raise InputValidationError(
                f"'frame_count' must be 1 + 8*k (for example 97, 121, 145); got {frame_count}."
            )
        if frame_count > lim.max_frames:
            raise InputValidationError(
                f"'frame_count' {frame_count} exceeds this worker's limit of {lim.max_frames}. "
                f"Limits: {lim.describe()}. Shorten the clip and try again."
            )
        duration_seconds = (
            _parse_float(job_input["duration_seconds"], "duration_seconds")
            if job_input.get("duration_seconds") is not None
            else round(frame_count / fps, 3)
        )
        clip_seconds = frame_count / fps
        if duration_seconds > clip_seconds + (1.0 / fps) + 1e-6:
            raise InputValidationError(
                f"'duration_seconds' ({duration_seconds:g}s) does not match 'frame_count' "
                f"({frame_count} frames = {clip_seconds:.2f}s at {fps:g} fps). "
                f"Limits: {lim.describe()}."
            )
    elif job_input.get("duration_seconds") is not None:
        duration_seconds = _parse_float(job_input["duration_seconds"], "duration_seconds")
        if duration_seconds <= 0:
            raise InputValidationError(
                f"'duration_seconds' must be greater than 0 (got {duration_seconds})."
            )
        # LTX requires 1 + 8*k frames; round to nearest valid count >= 9.
        approx_frames = max(9, round(duration_seconds * fps))
        frame_count = 1 + round((approx_frames - 1) / 8) * 8
        if frame_count > lim.max_frames:
            raise InputValidationError(
                f"Requested duration of {duration_seconds:g}s needs {frame_count} frames, "
                f"which is too long for this worker. Limits: {lim.describe()}. "
                f"Shorten the duration and try again."
            )
    else:
        frame_count = DEFAULT_FRAMES
        duration_seconds = round(frame_count / fps, 3)

    # The frame count is the hard safety limit: 121 frames at 24 fps is the 5s maximum.
    if frame_count > lim.max_frames:
        raise InputValidationError(
            f"This worker allows at most {lim.max_frames} frames. Limits: {lim.describe()}."
        )

    raw_seed = job_input.get("seed")
    if raw_seed is None or raw_seed == -1:
        seed = random.SystemRandom().randint(0, 2**32 - 1)
    else:
        seed = _parse_int(raw_seed, "seed")
        if seed < 0 or seed > 0xFFFFFFFFFFFFFFFF:
            raise InputValidationError("'seed' must be non-negative and fit in 64-bit unsigned integer.")

    output_format = str(job_input.get("output_format") or DEFAULT_OUTPUT_FORMAT).strip().lower()
    if output_format != "mp4":
        raise InputValidationError(f"Unsupported 'output_format' ({output_format!r}); only 'mp4' is supported.")

    image_strength = _parse_float(job_input.get("image_strength", DEFAULT_IMG_STRENGTH), "image_strength")
    if image_strength < 0.0 or image_strength > 1.0:
        raise InputValidationError(f"'image_strength' must be between 0.0 and 1.0 (got {image_strength}).")

    # The owner identity comes only from the verified signature.
    claimed_user_id = (
        str(job_input["user_id"]).strip() if job_input.get("user_id") else None
    )
    if claimed_user_id and claimed_user_id != authenticated_user_id:
        raise InputValidationError(
            "'user_id' must not be sent by the client; the worker uses the signed identity only."
        )
    user_id = authenticated_user_id
    if user_id and (len(user_id) > 128 or "/" in user_id or "\\" in user_id or ".." in user_id):
        raise InputValidationError("Authenticated 'user_id' contains invalid characters.")

    output_r2_key = str(job_input["output_r2_key"]).strip() if job_input.get("output_r2_key") else None
    if output_r2_key and (
        output_r2_key.startswith("/")
        or "\\" in output_r2_key
        or ".." in output_r2_key
        or len(output_r2_key) > 300
    ):
        raise InputValidationError("'output_r2_key' is invalid.")

    raw_filename = str(job_input.get("input_image_filename") or f"{job_id}_character.png").strip()
    safe_filename = Path(raw_filename.replace("\\", "/")).name or f"{job_id}_character.png"

    return GenerationRequest(
        job_id=job_id,
        prompt=prompt,
        negative_prompt=negative_prompt,
        width=width,
        height=height,
        fps=fps,
        frame_count=frame_count,
        duration_seconds=duration_seconds,
        seed=seed,
        output_format=output_format,
        user_id=user_id,
        output_r2_key=output_r2_key,
        input_image_r2_key=input_image_r2_key,
        input_image_url=input_image_url,
        input_image_base64=input_image_base64,
        input_image_filename=safe_filename,
        image_strength=image_strength,
    )


def load_workflow_template(template_path: Path) -> dict[str, Any]:
    """Load the ComfyUI API workflow JSON template."""
    with template_path.open("r", encoding="utf-8") as handle:
        workflow = json.load(handle)
    if not isinstance(workflow, dict) or not workflow:
        raise ValueError(f"Workflow template at {template_path} is empty or invalid.")
    return workflow


def build_ltx25_workflow(
    template: dict[str, Any],
    request: GenerationRequest,
    *,
    comfy_image_filename: str,
    filename_prefix: str | None = None,
) -> dict[str, Any]:
    """Inject validated job parameters into a deep copy of the LTX-2.5 API workflow."""
    workflow = copy.deepcopy(template)

    # Node IDs match workflows/ltx25_i2v_distilled_api.json
    workflow["1"]["inputs"]["image"] = comfy_image_filename
    workflow["6"]["inputs"]["text"] = request.prompt
    workflow["7"]["inputs"]["text"] = request.negative_prompt
    workflow["8"]["inputs"]["frame_rate"] = float(request.fps)

    workflow["10"]["inputs"]["width"] = request.width
    workflow["10"]["inputs"]["height"] = request.height
    workflow["10"]["inputs"]["length"] = request.frame_count

    workflow["11"]["inputs"]["frames_number"] = request.frame_count
    workflow["11"]["inputs"]["frame_rate"] = float(request.fps)

    workflow["12"]["inputs"]["strength"] = request.image_strength
    workflow["14"]["inputs"]["noise_seed"] = request.seed

    workflow["22"]["inputs"]["fps"] = float(request.fps)

    prefix = filename_prefix or f"video/ltx25_{request.job_id}"
    workflow["23"]["inputs"]["filename_prefix"] = prefix
    workflow["23"]["inputs"]["format"] = "mp4"
    workflow["23"]["inputs"]["format.codec"] = "auto"

    return workflow
