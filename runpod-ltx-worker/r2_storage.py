"""Cloudflare R2 S3-compatible media download and MP4 upload helpers."""

from __future__ import annotations

import base64
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

try:
    import boto3  # type: ignore
    from botocore.config import Config  # type: ignore
    from botocore.exceptions import BotoCoreError, ClientError  # type: ignore
except ImportError:  # pragma: no cover - allows offline unit tests with mocked clients
    boto3 = None
    Config = None
    BotoCoreError = Exception
    ClientError = Exception

try:
    import requests  # type: ignore
except ImportError:  # pragma: no cover
    requests = None

from worker_config import WorkerConfig

MAX_INPUT_IMAGE_BYTES = 25 * 1024 * 1024


class R2StorageError(RuntimeError):
    """Raised on Cloudflare R2 configuration, download, or upload failures."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


@dataclass(frozen=True)
class UploadedVideoResult:
    """Result returned after an MP4 upload to R2 has succeeded."""

    bucket: str
    object_key: str
    file_size_bytes: int
    etag: str | None


def build_output_r2_key(
    *,
    prefix: str,
    job_id: str,
    user_id: str | None = None,
    explicit_key: str | None = None,
) -> str:
    """Build a deterministic, job-scoped R2 object key for generated MP4 files."""
    if explicit_key:
        return explicit_key.lstrip("/")
    owner_segment = user_id or "anonymous"
    clean_prefix = prefix.strip("/") or "ai-movies"
    return f"{clean_prefix}/{owner_segment}/{job_id}.mp4"


def create_r2_client(config: WorkerConfig) -> Any:
    """Instantiate a boto3 S3 client configured for Cloudflare R2."""
    if boto3 is None or Config is None:
        raise R2StorageError(
            "R2_CLIENT_MISSING",
            "boto3 is required to connect to Cloudflare R2.",
        )
    if not config.has_r2_credentials:
        raise R2StorageError(
            "R2_NOT_CONFIGURED",
            "Cloudflare R2 credentials (R2_ENDPOINT_URL or R2_ACCOUNT_ID, "
            "R2_BUCKET_NAME, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY) are required.",
        )

    return boto3.client(
        "s3",
        endpoint_url=config.resolved_r2_endpoint,
        aws_access_key_id=config.r2_access_key_id,
        aws_secret_access_key=config.r2_secret_access_key,
        region_name="auto",
        config=Config(
            signature_version="s3v4",
            retries={"max_attempts": 3, "mode": "standard"},
        ),
    )


def fetch_input_image_bytes(
    *,
    config: WorkerConfig,
    r2_key: str | None = None,
    image_url: str | None = None,
    image_base64: str | None = None,
    s3_client: Any = None,
) -> bytes:
    """Retrieve input character image bytes from R2, signed URL, or base64 payload."""
    if r2_key:
        client = s3_client or create_r2_client(config)
        try:
            obj = client.get_object(Bucket=config.r2_bucket_name, Key=r2_key)
            data = obj["Body"].read(MAX_INPUT_IMAGE_BYTES + 1)
        except (BotoCoreError, ClientError) as exc:
            raise R2StorageError(
                "INPUT_IMAGE_R2_DOWNLOAD_FAILED",
                f"Failed to download input character image from R2 key '{r2_key}'.",
            ) from exc
        if not data or len(data) > MAX_INPUT_IMAGE_BYTES:
            raise R2StorageError(
                "INVALID_INPUT_IMAGE",
                "Input character image from R2 is empty or exceeds 25 MB.",
            )
        return data

    if image_url:
        if requests is None:
            raise R2StorageError(
                "HTTP_CLIENT_MISSING",
                "requests package is required to download input_image_url.",
            )
        try:
            resp = requests.get(image_url, timeout=30, stream=True)
            resp.raise_for_status()
            chunks: list[bytes] = []
            total = 0
            for chunk in resp.iter_content(chunk_size=65536):
                if not chunk:
                    continue
                total += len(chunk)
                if total > MAX_INPUT_IMAGE_BYTES:
                    raise R2StorageError(
                        "INPUT_IMAGE_TOO_LARGE",
                        "Input character image URL exceeds 25 MB limit.",
                    )
                chunks.append(chunk)
            data = b"".join(chunks)
        except R2StorageError:
            raise
        except requests.RequestException as exc:
            raise R2StorageError(
                "INPUT_IMAGE_URL_FAILED",
                f"Failed to fetch input character image URL: {exc.__class__.__name__}.",
            ) from exc
        if not data:
            raise R2StorageError(
                "INVALID_INPUT_IMAGE",
                "Downloaded input character image is empty.",
            )
        return data

    if image_base64:
        payload = image_base64.split(",", 1)[1] if "," in image_base64 else image_base64
        try:
            data = base64.b64decode(payload, validate=True)
        except Exception as exc:
            raise R2StorageError(
                "INVALID_INPUT_IMAGE",
                "Input character image base64 payload is malformed.",
            ) from exc
        if not data or len(data) > MAX_INPUT_IMAGE_BYTES:
            raise R2StorageError(
                "INVALID_INPUT_IMAGE",
                "Decoded input character image is empty or exceeds 25 MB.",
            )
        return data

    raise R2StorageError(
        "MISSING_INPUT_IMAGE",
        "No input character image source was provided.",
    )


def upload_mp4_to_r2(
    *,
    config: WorkerConfig,
    file_path: Path,
    object_key: str,
    job_id: str,
    duration_seconds: float,
    width: int,
    height: int,
    fps: float,
    user_id: str | None = None,
    s3_client: Any = None,
) -> UploadedVideoResult:
    """Upload a verified MP4 file to Cloudflare R2 and return upload metadata."""
    if not file_path.is_file():
        raise R2StorageError(
            "UPLOAD_FILE_MISSING",
            f"MP4 file to upload does not exist: {file_path}",
        )

    file_size = file_path.stat().st_size
    if file_size <= 0:
        raise R2StorageError("EMPTY_UPLOAD_FILE", "Cannot upload a 0-byte MP4 file.")

    client = s3_client or create_r2_client(config)
    now_ms = int(time.time() * 1000)
    metadata = {
        "purpose": "ai_movie",
        "category": "video",
        "job-id": job_id,
        "model": "ltx-2.5-distilled-int8-convrot",
        "duration-seconds": str(duration_seconds),
        "resolution": f"{width}x{height}",
        "fps": str(fps),
        "created-at-ms": str(now_ms),
    }
    if user_id:
        metadata["owner-uid"] = user_id
    if config.r2_output_expiry_hours > 0:
        expires_ms = now_ms + config.r2_output_expiry_hours * 3600 * 1000
        metadata["expires-at-ms"] = str(expires_ms)

    try:
        with file_path.open("rb") as handle:
            response = client.put_object(
                Bucket=config.r2_bucket_name,
                Key=object_key,
                Body=handle,
                ContentType="video/mp4",
                ContentLength=file_size,
                CacheControl="private, no-store",
                Metadata=metadata,
            )
    except (BotoCoreError, ClientError, OSError) as exc:
        raise R2StorageError(
            "R2_UPLOAD_FAILED",
            f"Failed to upload MP4 to Cloudflare R2 ({exc.__class__.__name__}).",
        ) from exc

    etag = response.get("ETag") if isinstance(response, dict) else None
    if isinstance(etag, str):
        etag = etag.strip('"')

    return UploadedVideoResult(
        bucket=config.r2_bucket_name,
        object_key=object_key,
        file_size_bytes=file_size,
        etag=etag,
    )
