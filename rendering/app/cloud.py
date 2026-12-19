"""Cloudflare Container adapter for the existing renderer.

The local Docker service keeps its FastAPI routes, SQLite job store and local
filesystem queue. In cloud mode the Worker/Durable Object owns the job record
in D1. This module receives a job id from the Durable Object, fetches the job
and manifest through the authenticated D1 gateway, renders with the same
MovieRenderer/StudioRenderer, and uploads the finished MP4 to R2 in multipart
parts through the R2 gateway.

Nothing here is used when RENDER_CLOUD_MODE is not enabled, so the local Docker
fallback keeps working unchanged.
"""

from __future__ import annotations

import logging
import math
import re
import secrets
import shutil
import threading
import time
from pathlib import Path
from typing import Any

import httpx
from fastapi import APIRouter, Body, HTTPException, Request
from fastapi.responses import JSONResponse

from .assets import AssetError, AssetStore
from .config import settings
from .manifests import RenderRouter, load_manifest
from .renderer import MovieRenderer, RenderCancelled, RenderFailed
from .schemas import ManifestError
from .studio import StudioRenderer

log = logging.getLogger("render.cloud")

_JOB_ID = re.compile(r"^[a-f0-9]{32}$")
_ASSET_ID = re.compile(r"^[a-f0-9]{32}$")
_MB = 1024 * 1024


class GatewayError(RuntimeError):
    pass


class Gateway:
    """Small HTTP client for the Worker outbound intercepts."""

    def __init__(self, base_url: str, token: str, transport: httpx.BaseTransport | None = None):
        self.base_url = base_url.rstrip("/")
        self.token = token
        self.transport = transport

    def _headers(self, extra: dict[str, str] | None = None) -> dict[str, str]:
        headers = {"x-render-slot-token": self.token}
        if extra:
            headers.update(extra)
        return headers

    def json_request(
        self,
        method: str,
        path: str,
        *,
        payload: dict[str, Any] | None = None,
        timeout: float = 60.0,
        retries: int = 2,
    ) -> tuple[int, dict[str, Any]]:
        url = f"{self.base_url}{path}"
        last_error: Exception | None = None
        for attempt in range(retries + 1):
            try:
                with httpx.Client(timeout=timeout, follow_redirects=False, trust_env=False, transport=self.transport) as client:
                    response = client.request(
                        method,
                        url,
                        headers=self._headers({"Content-Type": "application/json"} if payload is not None else None),
                        json=payload,
                    )
                try:
                    body = response.json() if response.content else {}
                except ValueError:
                    body = {"detail": response.text[:300]}
                if not isinstance(body, dict):
                    body = {}
                if response.status_code >= 500 and attempt < retries:
                    time.sleep(0.4 * (attempt + 1))
                    continue
                return response.status_code, body
            except (httpx.HTTPError, OSError) as error:
                last_error = error
                if attempt < retries:
                    time.sleep(0.4 * (attempt + 1))
                    continue
        raise GatewayError(f"gateway {method} {path} failed: {last_error}")

    def upload_part(
        self,
        path: str,
        data: bytes,
        *,
        timeout: float = 120.0,
        retries: int = 3,
    ) -> tuple[int, dict[str, Any]]:
        url = f"{self.base_url}{path}"
        last_error: Exception | None = None
        for attempt in range(retries + 1):
            try:
                with httpx.Client(timeout=timeout, follow_redirects=False, trust_env=False, transport=self.transport) as client:
                    response = client.put(
                        url,
                        headers=self._headers(
                            {
                                "Content-Type": "application/octet-stream",
                                "Content-Length": str(len(data)),
                            }
                        ),
                        content=data,
                    )
                try:
                    body = response.json() if response.content else {}
                except ValueError:
                    body = {"detail": response.text[:300]}
                if not isinstance(body, dict):
                    body = {}
                if response.status_code >= 500 and attempt < retries:
                    time.sleep(0.5 * (attempt + 1))
                    continue
                return response.status_code, body
            except (httpx.HTTPError, OSError) as error:
                last_error = error
                if attempt < retries:
                    time.sleep(0.5 * (attempt + 1))
                    continue
        raise GatewayError(f"upload part failed: {last_error}")

    def download_asset(
        self,
        path: str,
        destination: Path,
        *,
        limit: int,
        timeout: float = 120.0,
        retries: int = 2,
    ) -> tuple[str, int]:
        url = f"{self.base_url}{path}"
        destination.parent.mkdir(parents=True, exist_ok=True)
        partial = destination.with_suffix(".part")
        last_error: Exception | None = None
        for attempt in range(retries + 1):
            partial.unlink(missing_ok=True)
            try:
                with httpx.Client(timeout=timeout, follow_redirects=False, trust_env=False, transport=self.transport) as client:
                    with client.stream("GET", url, headers=self._headers()) as response:
                        if response.status_code == 404:
                            raise AssetError("asset not found for this owner")
                        if response.status_code >= 500 and attempt < retries:
                            last_error = GatewayError(f"gateway answered {response.status_code}")
                            time.sleep(0.4 * (attempt + 1))
                            continue
                        if response.status_code != 200:
                            raise AssetError(f"the asset gateway answered {response.status_code}")
                        extension = response.headers.get("x-asset-extension", "")
                        if not re.match(r"^\.[A-Za-z0-9]{1,8}$", extension):
                            extension = ".bin"
                        written = 0
                        with partial.open("wb") as handle:
                            for chunk in response.iter_bytes(64 * 1024):
                                written += len(chunk)
                                if written > limit:
                                    raise AssetError("the uploaded asset is larger than the upload cap")
                                handle.write(chunk)
                        if written == 0:
                            raise AssetError("the uploaded asset is empty")
                        partial.replace(destination)
                        return extension, written
            except AssetError:
                partial.unlink(missing_ok=True)
                raise
            except (httpx.HTTPError, OSError) as error:
                partial.unlink(missing_ok=True)
                last_error = error
                if attempt < retries:
                    time.sleep(0.4 * (attempt + 1))
                    continue
        partial.unlink(missing_ok=True)
        raise AssetError(f"the asset could not be downloaded: {last_error}")


class CloudAssetStore:
    """AssetStore-compatible view backed by the authenticated R2 gateway."""

    allow_remote = False

    def __init__(
        self,
        gateway: Gateway,
        job_id: str,
        owner: str,
        cache_dir: Path,
        settings_obj: Any,
    ):
        self.gateway = gateway
        self.job_id = job_id
        self.owner = owner
        self.cache_dir = cache_dir
        self.settings = settings_obj
        self._lock = threading.Lock()

    def find(self, owner: str, asset_id: str) -> Path:
        if owner != self.owner:
            raise AssetError("asset not found for this owner")
        if not _ASSET_ID.match(asset_id or ""):
            raise AssetError("invalid asset id")
        with self._lock:
            self.cache_dir.mkdir(parents=True, exist_ok=True)
            for existing in self.cache_dir.glob(f"{asset_id}.*"):
                if existing.is_file() and existing.stat().st_size > 0:
                    return existing
            target = self.cache_dir / f"{asset_id}.asset"
            extension, _size = self.gateway.download_asset(
                f"/v1/jobs/{self.job_id}/assets/{asset_id}",
                target,
                limit=int(self.settings.max_upload_mb) * _MB,
            )
            final = self.cache_dir / f"{asset_id}{extension}"
            if final != target:
                if final.exists():
                    final.unlink(missing_ok=True)
                target.replace(final)
            return final

    def metadata(self, owner: str, asset_id: str) -> dict:
        return {}

    def delete_owner_assets_older_than(self, seconds: float) -> int:
        cutoff = time.time() - seconds
        removed = 0
        if not self.cache_dir.is_dir():
            return 0
        for path in self.cache_dir.iterdir():
            try:
                if path.is_file() and path.stat().st_mtime < cutoff:
                    path.unlink()
                    removed += 1
            except OSError:
                continue
        return removed


def _manifest_dimensions(manifest: Any) -> dict[str, int]:
    output = getattr(manifest, "output", None)
    width = int(getattr(output, "width", 0) or 0)
    height = int(getattr(output, "height", 0) or 0)
    fps = int(getattr(output, "fps", 0) or 0)
    try:
        duration_ms = int(manifest.total_duration_ms())
    except Exception:
        duration_ms = 0
    total_frames = math.ceil(duration_ms * fps / 1000) if duration_ms and fps else 0
    return {
        "width": width,
        "height": height,
        "fps": fps,
        "durationMs": duration_ms,
        "totalFrames": total_frames,
    }


def upload_output(
    gateway: Gateway,
    job_id: str,
    file_path: Path,
    cancel_event: threading.Event,
    heartbeat,
) -> dict[str, Any]:
    """Upload a finished MP4 through the R2 multipart gateway.

    Each part is at most 8 MiB, well below the 100 MiB outbound request limit.
    A failed part is retried with the same bytes; the R2 upload is aborted if
    the job is cancelled or any step fails.
    """
    size = file_path.stat().st_size
    if size <= 0:
        raise RenderFailed("the encoder produced an empty file")

    status, started = gateway.json_request(
        "POST",
        f"/v1/jobs/{job_id}/upload/start",
        payload={"sizeBytes": size},
        retries=2,
    )
    if status == 409:
        if started.get("cancelRequested"):
            raise RenderCancelled()
        raise RenderFailed(str(started.get("detail") or "the upload could not start"))
    if status != 200 or not started.get("uploadId"):
        raise RenderFailed(str(started.get("detail") or "the upload could not start"))

    upload_id = str(started["uploadId"])
    part_size = int(started.get("partSizeBytes") or 8 * _MB)
    part_size = max(5 * _MB, min(part_size, 32 * _MB))
    parts: list[dict[str, Any]] = []
    part_number = 1

    try:
        with file_path.open("rb") as handle:
            while True:
                if cancel_event.is_set():
                    raise RenderCancelled()
                heartbeat()
                chunk = handle.read(part_size)
                if not chunk:
                    break
                status, body = gateway.upload_part(
                    f"/v1/jobs/{job_id}/upload/part?uploadId={upload_id}&partNumber={part_number}",
                    chunk,
                )
                if status == 409 and body.get("cancelRequested"):
                    raise RenderCancelled()
                if status != 200 or not body.get("etag"):
                    raise RenderFailed(
                        f"upload part {part_number} failed: "
                        f"{body.get('detail') or status}"
                    )
                parts.append(
                    {
                        "partNumber": int(body.get("partNumber") or part_number),
                        "etag": str(body["etag"]),
                    }
                )
                part_number += 1

        if cancel_event.is_set():
            raise RenderCancelled()
        if not parts:
            raise RenderFailed("no video data was uploaded")

        heartbeat()
        status, completed = gateway.json_request(
            "POST",
            f"/v1/jobs/{job_id}/upload/complete",
            payload={"uploadId": upload_id, "parts": parts, "sizeBytes": size},
            timeout=120.0,
            retries=2,
        )
        if status == 409 and completed.get("cancelRequested"):
            raise RenderCancelled()
        if status != 200 or not completed.get("ok"):
            raise RenderFailed(
                f"the cloud upload could not be completed: "
                f"{completed.get('detail') or status}"
            )
        if int(completed.get("sizeBytes") or 0) != size:
            raise RenderFailed("the cloud upload size did not match the local file")
        return completed
    except BaseException:
        try:
            gateway.json_request(
                "POST",
                f"/v1/jobs/{job_id}/upload/abort",
                payload={"uploadId": upload_id},
                retries=0,
            )
        except Exception:  # pragma: no cover - best effort
            pass
        raise


class CloudJobRunner:
    """Runs assigned D1 jobs inside one Container slot."""

    def __init__(self, settings_obj: Any):
        self.settings = settings_obj
        self._lock = threading.Lock()
        self._active: dict[str, threading.Event] = {}

    def active_ids(self) -> list[str]:
        with self._lock:
            return list(self._active.keys())

    def start(self, job_id: str) -> bool:
        """Starts a job in the background. Returns True when already running."""
        with self._lock:
            if job_id in self._active:
                return True
            cancel = threading.Event()
            self._active[job_id] = cancel
        thread = threading.Thread(
            target=self._run_job,
            args=(job_id, cancel),
            name=f"cloud-render-{job_id[:8]}",
            daemon=True,
        )
        thread.start()
        return False

    def cancel(self, job_id: str) -> bool:
        with self._lock:
            event = self._active.get(job_id)
        if event is None:
            return False
        event.set()
        return True

    # -- job execution ------------------------------------------------------

    def _run_job(self, job_id: str, cancel: threading.Event) -> None:
        settings_obj = self.settings
        d1 = Gateway(settings_obj.d1_gateway_url, settings_obj.cloud_slot_token)
        r2 = Gateway(settings_obj.r2_gateway_url, settings_obj.cloud_slot_token)
        work_dir = self.settings.temp_dir / f"cloud-{job_id}"
        output_path = self.settings.jobs_dir / f"{job_id}.mp4"
        last_progress = [0.0]
        expected_slot = settings_obj.cloud_slot_name

        def notify_cancelled() -> None:
            try:
                d1.json_request("POST", f"/v1/jobs/{job_id}/cancelled", retries=2)
            except Exception:
                log.exception("could not report cancellation for %s", job_id)

        def notify_failed(message: str) -> None:
            try:
                d1.json_request(
                    "POST",
                    f"/v1/jobs/{job_id}/fail",
                    payload={"error": message[:1000]},
                    retries=2,
                )
            except Exception:
                log.exception("could not report failure for %s", job_id)

        def report(
            phase: str,
            fraction: float,
            *,
            status: str | None = None,
            force: bool = False,
            extra: dict[str, Any] | None = None,
        ) -> bool:
            now = time.time()
            if not force and fraction < 1 and now - last_progress[0] < 0.75:
                return cancel.is_set()
            last_progress[0] = now
            if status is None:
                status = (
                    "downloading"
                    if phase == "downloading"
                    else "finalizing"
                    if phase in ("finalizing", "uploading")
                    else "rendering"
                )
            payload: dict[str, Any] = {
                "phase": "uploading" if phase == "uploading" else phase,
                "progress": round(max(0.0, min(1.0, fraction)) * 100, 1),
                "status": status,
            }
            if extra:
                payload.update(extra)
            try:
                code, body = d1.json_request(
                    "POST",
                    f"/v1/jobs/{job_id}/progress",
                    payload=payload,
                    timeout=15.0,
                    retries=1,
                )
            except Exception as error:
                log.warning("progress update failed for %s: %s", job_id, error)
                return cancel.is_set()
            if code == 409 or body.get("cancelRequested"):
                cancel.set()
            return cancel.is_set()

        try:
            work_dir.mkdir(parents=True, exist_ok=True)
            output_path.parent.mkdir(parents=True, exist_ok=True)
            output_path.unlink(missing_ok=True)

            code, job = d1.json_request("GET", f"/v1/jobs/{job_id}", retries=2)
            if code in (403, 404):
                log.info("job %s is not assigned to this container anymore", job_id)
                return
            if code != 200:
                raise RenderFailed(
                    str(job.get("detail") or "the job could not be loaded")
                )
            if job.get("slot") and expected_slot and job.get("slot") != expected_slot:
                log.info("job %s belongs to another slot", job_id)
                return
            if job.get("cancelRequested") or job.get("status") in (
                "cancelled",
                "failed",
                "completed",
            ):
                return

            owner = str(job.get("ownerUid") or job.get("owner_uid") or "").strip()
            if not owner:
                raise RenderFailed("the job has no owner")
            manifest_data = job.get("manifest")
            if not isinstance(manifest_data, dict):
                raise RenderFailed("the stored manifest is missing")
            manifest = load_manifest(manifest_data)
            dimensions = _manifest_dimensions(manifest)

            asset_store = CloudAssetStore(
                r2,
                job_id,
                owner,
                work_dir / "assets",
                settings_obj,
            )
            renderer = RenderRouter(
                MovieRenderer(settings_obj, asset_store),
                StudioRenderer(settings_obj, asset_store),
            )

            report(
                "downloading",
                0.02,
                status="downloading",
                force=True,
                extra={**dimensions, "startedAt": True},
            )

            def on_progress(fraction: float, phase: str) -> None:
                report(
                    phase,
                    fraction,
                    status=(
                        "downloading"
                        if phase == "downloading"
                        else "finalizing"
                        if phase == "finalizing"
                        else "rendering"
                    ),
                    extra=dimensions,
                )

            result = renderer.render(
                job_id=job_id,
                manifest=manifest,
                owner=owner,
                work_dir=work_dir / "work",
                output_path=output_path,
                cancel=cancel,
                on_progress=on_progress,
            )
            if cancel.is_set():
                raise RenderCancelled()

            result_extra = {
                **dimensions,
                "width": result.width,
                "height": result.height,
                "fps": result.fps,
                "durationMs": result.duration_ms,
            }

            def heartbeat() -> None:
                if report(
                    "uploading",
                    0.97,
                    status="finalizing",
                    force=True,
                    extra=result_extra,
                ):
                    raise RenderCancelled()

            report(
                "finalizing",
                0.97,
                status="finalizing",
                force=True,
                extra=result_extra,
            )
            uploaded = upload_output(
                r2,
                job_id,
                output_path,
                cancel,
                heartbeat,
            )

            code, body = d1.json_request(
                "POST",
                f"/v1/jobs/{job_id}/complete",
                payload={
                    "width": result.width,
                    "height": result.height,
                    "fps": result.fps,
                    "durationMs": result.duration_ms,
                    "frames": result.frames,
                    "sizeBytes": int(uploaded.get("sizeBytes") or result.size_bytes),
                    "elapsedSeconds": round(result.elapsed_seconds, 2),
                    "hasAudio": result.has_audio,
                    "warnings": result.warnings,
                },
                timeout=60.0,
                retries=2,
            )
            if code == 200 and body.get("ok"):
                log.info(
                    "job %s completed in %.1fs (%s bytes)",
                    job_id,
                    result.elapsed_seconds,
                    uploaded.get("sizeBytes") or result.size_bytes,
                )
                return
            if body.get("status") == "cancelled" or body.get("cancelRequested"):
                log.info("job %s was cancelled before completion", job_id)
                return
            if body.get("status") == "completed":
                log.info("job %s was already marked completed", job_id)
                return
            raise RenderFailed(
                str(body.get("detail") or "the cloud job could not be completed")
            )

        except RenderCancelled:
            log.info("job %s cancelled", job_id)
            notify_cancelled()
        except (RenderFailed, AssetError, ManifestError) as error:
            if cancel.is_set():
                notify_cancelled()
            else:
                log.warning("job %s failed: %s", job_id, error)
                notify_failed(str(error))
        except Exception as error:
            if cancel.is_set():
                notify_cancelled()
            else:
                log.exception("job %s crashed", job_id)
                notify_failed(f"the renderer stopped unexpectedly: {error}")
        finally:
            with self._lock:
                if self._active.get(job_id) is cancel:
                    self._active.pop(job_id, None)
            shutil.rmtree(work_dir, ignore_errors=True)
            output_path.unlink(missing_ok=True)


runner = CloudJobRunner(settings)
router = APIRouter()


def _require_slot_token(request: Request) -> None:
    if not settings.cloud_mode:
        raise HTTPException(status_code=404, detail="not found")
    expected = settings.cloud_slot_token
    if not expected:
        raise HTTPException(status_code=503, detail="cloud slot token is not configured")
    provided = request.headers.get("x-render-slot-token", "")
    if not secrets.compare_digest(provided, expected):
        raise HTTPException(status_code=403, detail="forbidden")


@router.post("/internal/jobs", status_code=202)
async def start_cloud_job(request: Request, payload: dict = Body(...)) -> JSONResponse:
    _require_slot_token(request)
    job_id = str(payload.get("jobId") or "").strip()
    if not _JOB_ID.match(job_id):
        raise HTTPException(status_code=400, detail="jobId is invalid")
    already = runner.start(job_id)
    return JSONResponse(status_code=202, content={"accepted": True, "alreadyRunning": already})


@router.post("/internal/jobs/{job_id}/cancel")
async def cancel_cloud_job(job_id: str, request: Request) -> dict:
    _require_slot_token(request)
    if not _JOB_ID.match(job_id):
        raise HTTPException(status_code=400, detail="jobId is invalid")
    return {"cancelRequested": runner.cancel(job_id)}


__all__ = [
    "CloudAssetStore",
    "CloudJobRunner",
    "Gateway",
    "router",
    "runner",
    "upload_output",
]
