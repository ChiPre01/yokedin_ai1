"""Runtime configuration for the Yoked In LTX-2.5 Runpod Serverless worker."""

from __future__ import annotations

import logging
import os
from dataclasses import dataclass, field
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
logger = logging.getLogger("yokedin-ltx25-worker")

# Safe initial GPU limits for a 32 GB RTX 5090. Raise only after real GPU testing.
SAFE_DEFAULT_MAX_FRAMES = 121
SAFE_DEFAULT_MAX_DURATION_S = 5.0
SAFE_DEFAULT_MAX_WIDTH = 1280
SAFE_DEFAULT_MAX_HEIGHT = 704
SAFE_DEFAULT_MAX_PIXELS = 1280 * 704
SAFE_DEFAULT_FPS = 24.0

VALID_AUDIO_MODES = {"retain", "strip"}


def _env_int(name: str, default: int) -> int:
    raw = os.environ.get(name)
    if raw is None or not raw.strip():
        return default
    return int(raw.strip())


def _env_float(name: str, default: float) -> float:
    raw = os.environ.get(name)
    if raw is None or not raw.strip():
        return default
    return float(raw.strip())


def _env_bool(name: str, default: bool) -> bool:
    raw = os.environ.get(name)
    if raw is None or not raw.strip():
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


def _env_float_list(name: str, default: tuple[float, ...]) -> tuple[float, ...]:
    raw = os.environ.get(name)
    if raw is None or not raw.strip():
        return default
    values = tuple(float(part.strip()) for part in raw.split(",") if part.strip())
    return values or default


def _load_job_signing_secret() -> str:
    """Read the job signing secret from the environment or a mounted secret file."""
    direct = os.environ.get("JOB_SIGNING_SECRET", "").strip()
    if direct:
        return direct
    secret_file = os.environ.get("JOB_SIGNING_SECRET_FILE", "").strip()
    if secret_file:
        path = Path(secret_file)
        try:
            return path.read_text(encoding="utf-8").strip()
        except OSError:
            logger.error("Could not read JOB_SIGNING_SECRET_FILE; job signatures will be rejected.")
            return ""
    return ""


def _env_audio_mode() -> str:
    raw = os.environ.get("AUDIO_MODE", "retain").strip().lower()
    if raw not in VALID_AUDIO_MODES:
        logger.warning("AUDIO_MODE=%r is invalid; falling back to 'retain'.", raw)
        return "retain"
    return raw


@dataclass(frozen=True)
class WorkerConfig:
    """Configuration loaded from environment variables at runtime."""

    comfy_host: str
    comfy_output_dir: Path
    comfy_input_dir: Path
    volume_mount_path: Path
    models_manifest_path: Path
    workflow_template_path: Path

    comfy_startup_timeout_s: int
    comfy_execution_timeout_s: int
    websocket_reconnect_attempts: int
    websocket_reconnect_delay_s: int

    r2_account_id: str
    r2_endpoint_url: str
    r2_bucket_name: str
    r2_access_key_id: str
    r2_secret_access_key: str
    r2_key_prefix: str
    r2_output_expiry_hours: int

    enforce_faststart_remux: bool
    verify_safetensors_header: bool

    # GPU safety limits (overridable by environment variables).
    max_video_frames: int = SAFE_DEFAULT_MAX_FRAMES
    max_video_duration_s: float = SAFE_DEFAULT_MAX_DURATION_S
    max_video_width: int = SAFE_DEFAULT_MAX_WIDTH
    max_video_height: int = SAFE_DEFAULT_MAX_HEIGHT
    max_video_pixels: int = SAFE_DEFAULT_MAX_PIXELS
    allowed_fps: tuple[float, ...] = (SAFE_DEFAULT_FPS,)

    # ComfyUI monitoring / recovery.
    comfy_poll_interval_s: float = 2.0
    websocket_recv_timeout_s: float = 5.0
    history_missing_grace_checks: int = 5

    # Server-to-server job authorization (HMAC-SHA256).
    job_signing_secret: str = field(default="", repr=False)
    job_signature_ttl_s: int = 300
    job_signature_max_skew_s: int = 60

    # Generated audio handling.
    audio_mode: str = "retain"

    @property
    def resolved_r2_endpoint(self) -> str:
        """Return explicit R2 endpoint URL or derive it from account ID."""
        if self.r2_endpoint_url:
            return self.r2_endpoint_url.rstrip("/")
        if self.r2_account_id:
            return f"https://{self.r2_account_id}.r2.cloudflarestorage.com"
        return ""

    @property
    def has_r2_credentials(self) -> bool:
        """Return True if all settings needed for R2 S3 API upload are present."""
        return bool(
            self.resolved_r2_endpoint
            and self.r2_bucket_name
            and self.r2_access_key_id
            and self.r2_secret_access_key
        )

    @property
    def keep_audio(self) -> bool:
        """Return True when generated audio must be retained in the MP4."""
        return self.audio_mode != "strip"


def load_config() -> WorkerConfig:
    """Build WorkerConfig from environment variables with safe defaults."""
    return WorkerConfig(
        comfy_host=os.environ.get("COMFY_HOST", "127.0.0.1:8188").strip(),
        comfy_output_dir=Path(
            os.environ.get("COMFY_OUTPUT_DIR", "/comfyui/output").strip()
        ),
        comfy_input_dir=Path(
            os.environ.get("COMFY_INPUT_DIR", "/comfyui/input").strip()
        ),
        volume_mount_path=Path(
            os.environ.get("RUNPOD_VOLUME_PATH", "/runpod-volume").strip()
        ),
        models_manifest_path=Path(
            os.environ.get(
                "MODELS_MANIFEST_PATH",
                str(BASE_DIR / "config" / "models_manifest.json"),
            ).strip()
        ),
        workflow_template_path=Path(
            os.environ.get(
                "WORKFLOW_TEMPLATE_PATH",
                str(BASE_DIR / "workflows" / "ltx25_i2v_distilled_api.json"),
            ).strip()
        ),
        comfy_startup_timeout_s=_env_int("COMFY_STARTUP_TIMEOUT_S", 180),
        comfy_execution_timeout_s=_env_int("COMFY_EXECUTION_TIMEOUT_S", 900),
        websocket_reconnect_attempts=_env_int("WEBSOCKET_RECONNECT_ATTEMPTS", 5),
        websocket_reconnect_delay_s=_env_int("WEBSOCKET_RECONNECT_DELAY_S", 3),
        r2_account_id=os.environ.get("R2_ACCOUNT_ID", "").strip(),
        r2_endpoint_url=os.environ.get("R2_ENDPOINT_URL", "").strip(),
        r2_bucket_name=os.environ.get("R2_BUCKET_NAME", "yokedin-media").strip(),
        r2_access_key_id=os.environ.get("R2_ACCESS_KEY_ID", "").strip(),
        r2_secret_access_key=os.environ.get("R2_SECRET_ACCESS_KEY", "").strip(),
        r2_key_prefix=os.environ.get("R2_KEY_PREFIX", "ai-movies").strip("/"),
        r2_output_expiry_hours=_env_int("R2_OUTPUT_EXPIRY_HOURS", 24),
        enforce_faststart_remux=_env_bool("ENFORCE_FASTSTART_REMUX", True),
        verify_safetensors_header=_env_bool("VERIFY_SAFETENSORS_HEADER", True),
        max_video_frames=_env_int("MAX_VIDEO_FRAMES", SAFE_DEFAULT_MAX_FRAMES),
        max_video_duration_s=_env_float("MAX_VIDEO_DURATION_S", SAFE_DEFAULT_MAX_DURATION_S),
        max_video_width=_env_int("MAX_VIDEO_WIDTH", SAFE_DEFAULT_MAX_WIDTH),
        max_video_height=_env_int("MAX_VIDEO_HEIGHT", SAFE_DEFAULT_MAX_HEIGHT),
        max_video_pixels=_env_int("MAX_VIDEO_PIXELS", SAFE_DEFAULT_MAX_PIXELS),
        allowed_fps=_env_float_list("ALLOWED_FPS", (SAFE_DEFAULT_FPS,)),
        comfy_poll_interval_s=_env_float("COMFY_POLL_INTERVAL_S", 2.0),
        websocket_recv_timeout_s=_env_float("WEBSOCKET_RECV_TIMEOUT_S", 5.0),
        history_missing_grace_checks=_env_int("HISTORY_MISSING_GRACE_CHECKS", 5),
        job_signing_secret=_load_job_signing_secret(),
        job_signature_ttl_s=_env_int("JOB_SIGNATURE_TTL_S", 300),
        job_signature_max_skew_s=_env_int("JOB_SIGNATURE_MAX_SKEW_S", 60),
        audio_mode=_env_audio_mode(),
    )
