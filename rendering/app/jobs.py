"""Job queue, worker pool, cancellation and cleanup.

The shape is deliberately boring and portable:

* jobs are rows in the store;
* a bounded in-memory queue feeds a fixed number of worker threads;
* each running job owns a `threading.Event` used for cancellation.

A thousand submitted jobs therefore become a thousand queued rows and at most
`RENDER_MAX_CONCURRENCY` FFmpeg processes. Queued jobs are cheap; only running
ones use CPU and disk.
"""

from __future__ import annotations

import logging
import queue
import shutil
import threading
import time
import uuid
from pathlib import Path

from .config import Settings
from .manifests import RenderRouter, load_manifest
from .renderer import RenderCancelled, RenderFailed
from .store import JobStore

log = logging.getLogger("render.jobs")


class QueueFull(Exception):
    pass


class JobManager:
    """Runs movie and studio jobs from one queue.

    The renderer is a router (see :mod:`app.manifests`), so a job's manifest
    decides whether the movie compositor or the Studio compositor draws it.
    """

    def __init__(self, settings: Settings, store: JobStore, renderer: RenderRouter):
        self.settings = settings
        self.store = store
        self.renderer = renderer

        self._queue: queue.Queue[str] = queue.Queue()
        self._events: dict[str, threading.Event] = {}
        self._events_lock = threading.Lock()
        self._workers: list[threading.Thread] = []
        self._stopping = threading.Event()
        self._cleanup_thread: threading.Thread | None = None

    # -- lifecycle ----------------------------------------------------------

    def start(self) -> None:
        if self._workers:
            return
        self._stopping.clear()

        for index in range(self.settings.max_concurrency):
            worker = threading.Thread(
                target=self._worker_loop,
                name=f"render-worker-{index + 1}",
                daemon=True,
            )
            worker.start()
            self._workers.append(worker)

        self._cleanup_thread = threading.Thread(
            target=self._cleanup_loop, name="render-cleanup", daemon=True
        )
        self._cleanup_thread.start()

        # Rows left 'queued' by a restart are still valid work.
        for job_id in self.store.queued_ids():
            self._queue.put(job_id)

        log.info(
            "renderer ready: %s worker(s), queue %s",
            self.settings.max_concurrency,
            self._queue.qsize(),
        )

    def stop(self) -> None:
        self._stopping.set()
        for _ in self._workers:
            self._queue.put("")
        for worker in self._workers:
            worker.join(timeout=5)
        self._workers.clear()

    # -- API ----------------------------------------------------------------

    def submit(self, owner: str, manifest: Manifest) -> dict:
        if self._queue.qsize() >= self.settings.max_queue:
            raise QueueFull("the render queue is full; try again shortly")

        job_id = uuid.uuid4().hex
        job = self.store.create(job_id, owner, manifest.model_dump())
        self._queue.put(job_id)
        log.info("job %s queued for %s", job_id, owner[:8])
        return job

    def get(self, job_id: str, owner: str) -> dict | None:
        return self.store.owned(job_id, owner)

    def cancel(self, job_id: str, owner: str) -> dict | None:
        job = self.store.owned(job_id, owner)
        if job is None:
            return None

        if job["status"] in ("completed", "failed", "cancelled"):
            return job

        self.store.request_cancel(job_id)
        with self._events_lock:
            event = self._events.get(job_id)
        if event is not None:
            event.set()
        else:
            # Still queued: it will be skipped when a worker picks it up.
            self.store.update(job_id, status="cancelled", phase="cancelled", progress=0)

        return self.store.get(job_id)

    def output_file(self, job: dict) -> Path | None:
        if job.get("status") != "completed":
            return None
        path = Path(str(job.get("output_path") or ""))
        if not path.is_file() or path.stat().st_size == 0:
            return None
        return path

    def queue_depth(self) -> int:
        return self._queue.qsize()

    def running(self) -> int:
        with self._events_lock:
            return len(self._events)

    # -- worker -------------------------------------------------------------

    def _worker_loop(self) -> None:
        while not self._stopping.is_set():
            try:
                job_id = self._queue.get(timeout=1.0)
            except queue.Empty:
                continue

            try:
                if not job_id:
                    continue
                self._run(job_id)
            except Exception:  # never let a worker die
                log.exception("worker crashed on %s", job_id)
            finally:
                self._queue.task_done()

    def _run(self, job_id: str) -> None:
        job = self.store.get(job_id)
        if job is None:
            return
        if job["status"] != "queued" or job["cancel_requested"]:
            self.store.update(
                job_id, status="cancelled", phase="cancelled", finished_at=time.time()
            )
            return

        manifest_data = job.get("manifest") or {}
        try:
            manifest = load_manifest(manifest_data)
        except Exception as error:
            self.store.update(
                job_id,
                status="failed",
                phase="failed",
                error=f"the stored manifest is invalid: {error}",
                finished_at=time.time(),
            )
            return

        owner = str(job["owner"])
        work_dir = self.settings.temp_dir / job_id
        output_path = self.settings.jobs_dir / f"{job_id}.mp4"

        cancel = threading.Event()
        with self._events_lock:
            self._events[job_id] = cancel

        self.store.update(
            job_id,
            status="downloading",
            phase="downloading",
            progress=0.0,
            started_at=time.time(),
            output_path=str(output_path),
            width=manifest.output.width,
            height=manifest.output.height,
            fps=manifest.output.fps,
            duration_ms=manifest.total_duration_ms(),
        )

        log.info("job %s starting", job_id)
        last_write = 0.0
        cancelled = False

        def on_progress(fraction: float, phase: str) -> None:
            nonlocal last_write
            now = time.time()
            if now - last_write < 0.8 and fraction < 1:
                return
            last_write = now

            status = "rendering"
            if phase == "downloading":
                status = "downloading"
            elif phase == "finalizing":
                status = "finalizing"

            self.store.update(
                job_id,
                status=status,
                phase=phase,
                progress=round(fraction * 100, 1),
            )

        try:
            result = self.renderer.render(
                job_id=job_id,
                manifest=manifest,
                owner=owner,
                work_dir=work_dir,
                output_path=output_path,
                cancel=cancel,
                on_progress=on_progress,
            )

            self.store.update(
                job_id,
                status="completed",
                phase="completed",
                progress=100.0,
                size_bytes=result.size_bytes,
                duration_ms=result.duration_ms,
                total_frames=result.frames,
                frames_done=result.frames,
                elapsed_seconds=round(result.elapsed_seconds, 2),
                has_audio=1 if result.has_audio else 0,
                warnings=result.warnings,
                error="",
                finished_at=time.time(),
            )
            log.info(
                "job %s completed in %.1fs (%s bytes)",
                job_id,
                result.elapsed_seconds,
                result.size_bytes,
            )

        except RenderCancelled:
            cancelled = True
            output_path.unlink(missing_ok=True)
            self.store.update(
                job_id,
                status="cancelled",
                phase="cancelled",
                error="",
                finished_at=time.time(),
            )
            log.info("job %s cancelled", job_id)

        except RenderFailed as error:
            output_path.unlink(missing_ok=True)
            self.store.update(
                job_id,
                status="failed",
                phase="failed",
                error=str(error)[:1000],
                finished_at=time.time(),
            )
            log.warning("job %s failed: %s", job_id, error)

        except Exception as error:  # unexpected
            output_path.unlink(missing_ok=True)
            self.store.update(
                job_id,
                status="failed",
                phase="failed",
                error=f"the renderer stopped unexpectedly: {error}"[:1000],
                finished_at=time.time(),
            )
            log.exception("job %s crashed", job_id)

        finally:
            with self._events_lock:
                self._events.pop(job_id, None)
            shutil.rmtree(work_dir, ignore_errors=True)
            if cancelled:
                log.debug("job %s work tree removed", job_id)

    # -- cleanup ------------------------------------------------------------

    def _cleanup_loop(self) -> None:
        while not self._stopping.wait(timeout=600):
            try:
                self.cleanup()
            except Exception:
                log.exception("cleanup failed")

    def cleanup(self) -> None:
        """Deletes finished jobs (and their files) past the retention window."""
        retention = self.settings.job_retention_hours * 3600
        removed = 0
        for job in self.store.stale_finished(retention):
            path = Path(str(job.get("output_path") or ""))
            if path.is_file():
                try:
                    path.unlink()
                except OSError:
                    pass
            shutil.rmtree(self.settings.temp_dir / str(job["id"]), ignore_errors=True)
            self.store.delete(str(job["id"]))
            removed += 1

        if removed:
            log.info("cleanup removed %s expired job(s)", removed)

        self.renderer.assets.delete_owner_assets_older_than(
            self.settings.asset_retention_hours * 3600
        )
