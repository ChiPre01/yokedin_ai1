"""HTTP API for the Yoked In render service.

Endpoints (all under /v1 except /health):

    POST   /v1/assets             upload audio / a portrait / a still
    GET    /v1/assets/{id}        fetch an owned upload (local debugging)
    POST   /v1/renders            submit a manifest, returns a queued job
    GET    /v1/renders            the caller's recent jobs
    GET    /v1/renders/{id}       status and progress
    DELETE /v1/renders/{id}       cancel
    GET    /v1/renders/{id}/file  download the finished MP4
    GET    /health                liveness, queue depth, disk

Renders never run inside a request: submission returns immediately with a
queued job and the client polls (or visits the file) afterwards.
"""

from __future__ import annotations

import logging
import subprocess
import time
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, File, Request, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse

from . import __version__
from .assets import AssetError, AssetStore
from .auth import resolve_owner
from .config import settings
from .jobs import JobManager, QueueFull
from .manifests import RenderRouter, load_manifest
from .renderer import MovieRenderer, disk_free_bytes
from .schemas import ManifestError
from .store import JobStore
from .studio import StudioRenderer

logging.basicConfig(
    level=getattr(logging, settings.log_level.upper(), logging.INFO),
    format="%(asctime)s %(levelname)s %(name)s: %(message)s",
)
log = logging.getLogger("render.api")

MAX_MANIFEST_BYTES = 4 * 1024 * 1024

if settings.cloud_mode:
    # Cloud mode has no local queue or SQLite authority: jobs live in D1 and are
    # delivered by the RenderSlot Durable Object to /internal/jobs below.
    store = None  # type: ignore[assignment]
    assets = None  # type: ignore[assignment]
    renderer = None  # type: ignore[assignment]
    manager = None  # type: ignore[assignment]
else:
    store = JobStore(settings.database_path)
    assets = AssetStore(settings)
    # One queue, two compositors: Movie Studio (scenes) and Yoked In Studio
    # (timeline). Neither renders on the user's device any more.
    renderer = RenderRouter(
        MovieRenderer(settings, assets),
        StudioRenderer(settings, assets),
    )
    manager = JobManager(settings, store, renderer)

_ffmpeg_version = "unknown"


def _read_ffmpeg_version() -> str:
    try:
        result = subprocess.run(
            ["ffmpeg", "-version"], capture_output=True, text=True, timeout=10
        )
        first = (result.stdout or "").splitlines()
        return first[0] if first else "unknown"
    except Exception:
        return "unavailable"


@asynccontextmanager
async def lifespan(_app: FastAPI):
    global _ffmpeg_version
    _ffmpeg_version = _read_ffmpeg_version()
    if not settings.cloud_mode and manager is not None:
        manager.start()
    log.info(
        "Yoked In renderer %s up%s; %s",
        __version__,
        " (cloud container mode)" if settings.cloud_mode else "",
        _ffmpeg_version,
    )
    yield
    if not settings.cloud_mode and manager is not None:
        manager.stop()


app = FastAPI(
    title="Yoked In render service",
    version=__version__,
    lifespan=lifespan,
    docs_url=None if settings.cloud_mode else "/docs",
    redoc_url=None,
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins,
    allow_credentials=False,
    allow_methods=["GET", "POST", "DELETE", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type", "X-Render-Owner"],
    expose_headers=["Content-Length", "Content-Disposition"],
    max_age=3600,
)


@app.middleware("http")
async def security_headers(request: Request, call_next):
    # In cloud mode only the Durable Object's /internal routes are exposed; the
    # public API is the Worker, which verifies Firebase tokens and ownership.
    if settings.cloud_mode and request.url.path.startswith("/v1/"):
        response = JSONResponse(status_code=404, content={"detail": "not found"})
    else:
        response = await call_next(request)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "no-referrer"
    if request.url.path.startswith("/v1/"):
        response.headers["Cache-Control"] = "no-store"
    return response


if settings.cloud_mode:
    from .cloud import router as cloud_router

    app.include_router(cloud_router)


# ---------------------------------------------------------------------------
# Health
# ---------------------------------------------------------------------------


@app.get("/health")
def health() -> dict:
    return {
        "status": "ok",
        "service": "yokedin-renderer",
        "version": __version__,
        "ffmpeg": _ffmpeg_version,
        "authMode": settings.auth_mode,
        "concurrency": settings.max_concurrency,
        "cloudMode": settings.cloud_mode,
        "running": 0 if manager is None else manager.running(),
        "queued": 0 if manager is None else manager.queue_depth(),
        "jobs": {} if store is None else store.counts(),
        "diskFreeBytes": disk_free_bytes(settings.data_dir),
        "retentionHours": settings.job_retention_hours,
        "time": int(time.time()),
    }


# ---------------------------------------------------------------------------
# Assets
# ---------------------------------------------------------------------------


@app.post("/v1/assets", status_code=201)
async def upload_asset(request: Request, file: UploadFile = File(...)) -> dict:
    owner = resolve_owner(request, settings)
    limit = settings.max_upload_mb * 1024 * 1024

    chunks: list[bytes] = []
    size = 0
    while True:
        chunk = await file.read(1024 * 1024)
        if not chunk:
            break
        size += len(chunk)
        if size > limit:
            return JSONResponse(
                status_code=413,
                content={
                    "detail": f"the upload is larger than "
                    f"{settings.max_upload_mb} MB"
                },
            )
        chunks.append(chunk)

    try:
        asset_id, extension, stored = assets.save_upload(
            owner,
            file.filename or "asset",
            file.content_type or "",
            b"".join(chunks),
        )
    except AssetError as error:
        return JSONResponse(status_code=415, content={"detail": str(error)})

    return {
        "assetId": asset_id,
        "extension": extension,
        "bytes": stored,
        "contentType": file.content_type or "",
    }


@app.get("/v1/assets/{asset_id}")
def download_asset(asset_id: str, request: Request) -> FileResponse:
    owner = resolve_owner(request, settings)
    try:
        path = assets.find(owner, asset_id)
    except AssetError as error:
        return JSONResponse(status_code=404, content={"detail": str(error)})
    return FileResponse(path, filename=path.name)


# ---------------------------------------------------------------------------
# Renders
# ---------------------------------------------------------------------------


def _view(job: dict) -> dict:
    manifest = job.get("manifest") or {}
    output = manifest.get("output") or {}
    completed = job.get("status") == "completed"

    return {
        "id": job["id"],
        "status": job["status"],
        "phase": job.get("phase", ""),
        "progress": job.get("progress", 0),
        "error": job.get("error", ""),
        "warnings": job.get("warnings") or [],
        "schemaVersion": manifest.get("schemaVersion"),
        "movieId": manifest.get("movieId", ""),
        "title": manifest.get("title", ""),
        "width": job.get("width") or output.get("width", 0),
        "height": job.get("height") or output.get("height", 0),
        "fps": job.get("fps") or output.get("fps", 0),
        "durationMs": job.get("duration_ms", 0),
        "framesDone": job.get("frames_done", 0),
        "totalFrames": job.get("total_frames", 0),
        "sizeBytes": job.get("size_bytes", 0),
        "elapsedSeconds": job.get("elapsed_seconds", 0),
        "hasAudio": bool(job.get("has_audio")),
        "createdAt": job.get("created_at"),
        "updatedAt": job.get("updated_at"),
        "startedAt": job.get("started_at"),
        "finishedAt": job.get("finished_at"),
        "fileUrl": f"/v1/renders/{job['id']}/file" if completed else None,
    }


@app.post("/v1/renders", status_code=202)
async def submit_render(request: Request) -> JSONResponse:
    owner = resolve_owner(request, settings)

    declared = request.headers.get("content-length")
    if declared and declared.isdigit() and int(declared) > MAX_MANIFEST_BYTES:
        return JSONResponse(
            status_code=413, content={"detail": "the manifest is too large"}
        )

    try:
        payload = await request.json()
    except Exception:
        return JSONResponse(
            status_code=400, content={"detail": "the body must be JSON"}
        )

    try:
        manifest = load_manifest(payload)
    except ManifestError as error:
        return JSONResponse(
            status_code=422,
            content={"detail": f"invalid manifest: {error}"},
        )

    # Every uploaded asset in the manifest must belong to the caller, otherwise
    # one user could render another user's private audio.
    for asset_id, purpose in manifest.asset_references():
        try:
            assets.find(owner, asset_id)
        except AssetError:
            return JSONResponse(
                status_code=422,
                content={
                    "detail": f"{purpose} refers to an asset this account "
                    "does not own"
                },
            )

    try:
        job = manager.submit(owner, manifest)
    except QueueFull as error:
        return JSONResponse(
            status_code=429,
            content={"detail": str(error)},
            headers={"Retry-After": "30"},
        )

    return JSONResponse(status_code=202, content=_view(job))


@app.get("/v1/renders")
def list_renders(request: Request, limit: int = 25) -> dict:
    owner = resolve_owner(request, settings)
    return {
        "jobs": [_view(job) for job in store.list_owned(owner, limit=limit)],
    }


@app.get("/v1/renders/{job_id}")
def get_render(job_id: str, request: Request) -> JSONResponse:
    owner = resolve_owner(request, settings)
    job = manager.get(job_id, owner)
    if job is None:
        return JSONResponse(status_code=404, content={"detail": "job not found"})
    return JSONResponse(content=_view(job))


@app.delete("/v1/renders/{job_id}")
def cancel_render(job_id: str, request: Request) -> JSONResponse:
    owner = resolve_owner(request, settings)
    job = manager.cancel(job_id, owner)
    if job is None:
        return JSONResponse(status_code=404, content={"detail": "job not found"})
    return JSONResponse(content=_view(job))


@app.get("/v1/renders/{job_id}/file")
def download_render(job_id: str, request: Request):
    owner = resolve_owner(request, settings)
    job = manager.get(job_id, owner)
    if job is None:
        return JSONResponse(status_code=404, content={"detail": "job not found"})

    path = manager.output_file(job)
    if path is None:
        return JSONResponse(
            status_code=409,
            content={
                "detail": f"the job is {job.get('status')}; no file is available"
            },
        )

    title = str(job.get("manifest", {}).get("title") or "yoked_in_movie")
    safe = "".join(character for character in title if character.isalnum() or character in " _-").strip()
    filename = f"{(safe or 'yoked_in_movie')[:60]}.mp4"

    response = FileResponse(path, media_type="video/mp4", filename=filename)
    response.headers["Content-Length"] = str(path.stat().st_size)
    response.headers["Cache-Control"] = "no-store"
    return response


# ---------------------------------------------------------------------------
# Errors
# ---------------------------------------------------------------------------


@app.exception_handler(ManifestError)
async def manifest_error(_request: Request, error: ManifestError):
    return JSONResponse(status_code=422, content={"detail": str(error)})


@app.get("/")
def root() -> dict:
    return {
        "service": "yokedin-renderer",
        "version": __version__,
        "docs": None if settings.cloud_mode else "/docs",
        "health": "/health",
    }
