"""Runtime configuration, read once from the environment.

Every knob has a safe local default, so `docker compose up` works with no
configuration at all. Nothing here reads a secret from disk or logs one.
"""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path


def _int(name: str, default: int, minimum: int, maximum: int) -> int:
    raw = os.environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    try:
        value = int(raw)
    except ValueError:
        return default
    return max(minimum, min(maximum, value))


def _float(name: str, default: float, minimum: float, maximum: float) -> float:
    raw = os.environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    try:
        value = float(raw)
    except ValueError:
        return default
    return max(minimum, min(maximum, value))


def _csv(name: str) -> list[str]:
    raw = os.environ.get(name, "")
    return [part.strip() for part in raw.split(",") if part.strip()]


@dataclass(frozen=True)
class Settings:
    """Everything the service needs to know about its host."""

    data_dir: Path
    auth_mode: str
    api_token: str
    firebase_project_id: str
    max_concurrency: int
    max_queue: int
    job_retention_hours: float
    asset_retention_hours: float
    max_upload_mb: int
    max_download_mb: int
    max_render_seconds: float
    cors_origins: list[str] = field(default_factory=list)
    log_level: str = "info"

    #: Hosts an https asset download is allowed to use. Empty means "any public
    #: host", which is still protected by the private-address checks in
    #: :mod:`app.assets`.
    allowed_asset_hosts: tuple[str, ...] = ()

    #: Cloudflare Container mode. When true the local SQLite queue is unused and
    #: the service only accepts authenticated /internal/jobs calls from its
    #: Durable Object, using the D1/R2 gateways for state and media.
    cloud_mode: bool = False
    cloud_slot_name: str = ""
    cloud_slot_token: str = ""
    d1_gateway_url: str = "http://render-d1.internal"
    r2_gateway_url: str = "http://render-r2.internal"

    @property
    def assets_dir(self) -> Path:
        return self.data_dir / "assets"

    @property
    def jobs_dir(self) -> Path:
        return self.data_dir / "jobs"

    @property
    def temp_dir(self) -> Path:
        return self.data_dir / "tmp"

    @property
    def database_path(self) -> Path:
        return self.data_dir / "renders.sqlite3"

    def ensure_directories(self) -> None:
        for directory in (
            self.data_dir,
            self.assets_dir,
            self.jobs_dir,
            self.temp_dir,
        ):
            directory.mkdir(parents=True, exist_ok=True)


def load_settings() -> Settings:
    mode = os.environ.get("RENDER_AUTH_MODE", "none").strip().lower()
    if mode not in {"none", "token", "firebase"}:
        mode = "none"

    settings = Settings(
        data_dir=Path(os.environ.get("RENDER_DATA_DIR", "/data")).resolve(),
        auth_mode=mode,
        api_token=os.environ.get("RENDER_API_TOKEN", "").strip(),
        firebase_project_id=os.environ.get("RENDER_FIREBASE_PROJECT_ID", "").strip(),
        max_concurrency=_int("RENDER_MAX_CONCURRENCY", 2, 1, 8),
        max_queue=_int("RENDER_MAX_QUEUE", 50, 1, 1000),
        job_retention_hours=_float("RENDER_JOB_RETENTION_HOURS", 24.0, 0.1, 720),
        asset_retention_hours=_float("RENDER_ASSET_RETENTION_HOURS", 24.0, 0.1, 720),
        max_upload_mb=_int("RENDER_MAX_UPLOAD_MB", 64, 1, 512),
        max_download_mb=_int("RENDER_MAX_DOWNLOAD_MB", 32, 1, 512),
        max_render_seconds=_float("RENDER_MAX_SECONDS", 1800.0, 30, 21600),
        cors_origins=_csv("RENDER_CORS_ORIGINS") or ["*"],
        log_level=os.environ.get("RENDER_LOG_LEVEL", "info").strip().lower(),
        allowed_asset_hosts=tuple(_csv("RENDER_ALLOWED_ASSET_HOSTS")),
        cloud_mode=os.environ.get("RENDER_CLOUD_MODE", "").strip().lower()
        in {"1", "true", "yes", "cloud"},
        cloud_slot_name=os.environ.get("RENDER_SLOT_NAME", "").strip(),
        cloud_slot_token=os.environ.get("RENDER_SLOT_TOKEN", "").strip(),
        d1_gateway_url=os.environ.get(
            "RENDER_D1_GATEWAY", "http://render-d1.internal"
        ).strip(),
        r2_gateway_url=os.environ.get(
            "RENDER_R2_GATEWAY", "http://render-r2.internal"
        ).strip(),
    )
    settings.ensure_directories()
    return settings


settings = load_settings()
