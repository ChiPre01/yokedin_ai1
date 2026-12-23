"""Runpod Serverless handler for Yoked In LTX-2.5 video generation."""

from __future__ import annotations

import json
import logging
import shutil
import tempfile
import time
import urllib.parse
import uuid
from pathlib import Path
from typing import Any

try:
    import requests  # type: ignore
    _REQUEST_EXC: tuple[type[BaseException], ...] = (requests.RequestException,)
except ImportError:  # pragma: no cover
    requests = None
    _REQUEST_EXC = (OSError,)

try:
    import websocket  # type: ignore
    _WS_TIMEOUT_EXC: tuple[type[BaseException], ...] = (websocket.WebSocketTimeoutException,)
except ImportError:  # pragma: no cover
    websocket = None
    _WS_TIMEOUT_EXC = (TimeoutError,)

from gpu_metrics import JobMetrics, is_cuda_oom_message
from job_auth import JobAuthError, VerifiedJobIdentity, verify_job_auth
from model_manager import ModelStorageError, verify_required_models
from r2_storage import (
    R2StorageError,
    build_output_r2_key,
    fetch_input_image_bytes,
    upload_mp4_to_r2,
)
from video_processor import (
    VideoProcessingError,
    check_output_matches_request,
    ensure_playable_mp4,
    extract_video_outputs,
)
from worker_config import WorkerConfig, load_config
from workflow_builder import (
    GenerationLimits,
    GenerationRequest,
    InputValidationError,
    build_ltx25_workflow,
    load_workflow_template,
    validate_generation_input,
)

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
logger = logging.getLogger("yokedin-ltx25-worker")

COMFY_PID_FILE = Path("/tmp/comfyui.pid")
LOADER_NODE_IDS = {"2", "3", "4", "5"}


class ComfyExecutionError(RuntimeError):
    """Raised when ComfyUI fails to accept, execute, or return a workflow output."""

    def __init__(self, code: str, message: str, details: dict | None = None) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.details = details or {}


def _limits_from_config(config: WorkerConfig) -> GenerationLimits:
    """Build GPU-safety limits from the worker configuration."""
    return GenerationLimits(
        max_frames=config.max_video_frames,
        max_duration_s=config.max_video_duration_s,
        max_width=config.max_video_width,
        max_height=config.max_video_height,
        max_pixels=config.max_video_pixels,
        allowed_fps=tuple(config.allowed_fps),
    )


def authenticate_job(job_input: Any, config: WorkerConfig) -> VerifiedJobIdentity:
    """Verify the Cloudflare HMAC-SHA256 job signature and return the caller identity.

    The worker never trusts `user_id` from the job input; it only trusts the
    signed identity. Raises JobAuthError when the job is not authentic.
    """
    if not isinstance(job_input, dict):
        raise JobAuthError("JOB_AUTH_MISSING", "Job input is missing, so the job cannot be authenticated.")
    claimed_job_id = job_input.get("job_id")
    expected_job_id = str(claimed_job_id).strip() if claimed_job_id else None
    if not expected_job_id:
        raise JobAuthError(
            "JOB_ID_MISSING",
            "'job_id' is required in the job input so the signature can be bound to this job.",
        )
    return verify_job_auth(
        job_input.get("auth"),
        secret=config.job_signing_secret,
        expected_job_id=expected_job_id,
        max_skew_s=config.job_signature_max_skew_s,
        max_ttl_s=max(60, min(config.job_signature_ttl_s, 900)),
    )


def _is_comfy_process_alive() -> bool | None:
    if not COMFY_PID_FILE.is_file():
        return None
    try:
        pid = int(COMFY_PID_FILE.read_text(encoding="utf-8").strip())
        import os

        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except Exception:
        return None


def wait_for_comfy_api(config: WorkerConfig) -> None:
    """Wait until the local ComfyUI HTTP server is ready."""
    url = f"http://{config.comfy_host}/"
    deadline = time.monotonic() + config.comfy_startup_timeout_s
    while time.monotonic() < deadline:
        if _is_comfy_process_alive() is False:
            raise ComfyExecutionError(
                "COMFYUI_CRASHED",
                "Local ComfyUI process exited before becoming ready.",
            )
        try:
            resp = requests.get(url, timeout=5)
            if resp.status_code == 200:
                return
        except _REQUEST_EXC:
            pass
        time.sleep(0.25)

    raise ComfyExecutionError(
        "COMFYUI_UNREACHABLE",
        f"ComfyUI server at {config.comfy_host} did not become ready within "
        f"{config.comfy_startup_timeout_s}s.",
    )


def upload_input_image_to_comfy(
    config: WorkerConfig,
    filename: str,
    image_bytes: bytes,
) -> str:
    """Upload the character image to ComfyUI's /upload/image endpoint."""
    files = {
        "image": (filename, image_bytes, "image/png"),
        "overwrite": (None, "true"),
    }
    try:
        resp = requests.post(
            f"http://{config.comfy_host}/upload/image",
            files=files,
            timeout=30,
        )
        resp.raise_for_status()
        payload = resp.json() if resp.content else {}
        return str(payload.get("name") or filename)
    except _REQUEST_EXC as exc:
        raise ComfyExecutionError(
            "COMFY_IMAGE_UPLOAD_FAILED",
            f"Failed to upload character image to ComfyUI: {exc.__class__.__name__}.",
        ) from exc


def submit_workflow_to_comfy(
    config: WorkerConfig,
    workflow: dict[str, Any],
    client_id: str,
) -> str:
    """POST workflow JSON to ComfyUI /prompt exactly once and return prompt_id."""
    try:
        resp = requests.post(
            f"http://{config.comfy_host}/prompt",
            json={"prompt": workflow, "client_id": client_id},
            timeout=30,
        )
    except _REQUEST_EXC as exc:
        raise ComfyExecutionError(
            "COMFY_PROMPT_REQUEST_FAILED",
            f"Could not submit workflow to ComfyUI: {exc.__class__.__name__}.",
        ) from exc

    if resp.status_code == 400:
        raise ComfyExecutionError(
            "COMFY_WORKFLOW_INVALID",
            "ComfyUI rejected the workflow during validation.",
            {"response": resp.text[:1000]},
        )

    try:
        resp.raise_for_status()
        body = resp.json()
    except Exception as exc:
        raise ComfyExecutionError(
            "COMFY_PROMPT_BAD_RESPONSE",
            f"Invalid response from ComfyUI /prompt: {exc.__class__.__name__}.",
        ) from exc

    prompt_id = body.get("prompt_id")
    if not prompt_id:
        raise ComfyExecutionError(
            "COMFY_MISSING_PROMPT_ID",
            "ComfyUI /prompt response did not include a prompt_id.",
        )
    return str(prompt_id)


def fetch_comfy_history_entry(
    config: WorkerConfig,
    prompt_id: str,
) -> tuple[dict[str, Any] | None, bool]:
    """Return (history_entry_or_None, request_succeeded) for one prompt.

    A missing entry with `request_succeeded=True` means the job is still running
    (or the worker restarted). A failed request is transient and never proves
    that generation failed.
    """
    try:
        resp = requests.get(f"http://{config.comfy_host}/history/{prompt_id}", timeout=30)
        resp.raise_for_status()
        history = resp.json()
    except Exception:
        return None, False

    entry = history.get(prompt_id) if isinstance(history, dict) else None
    if isinstance(entry, dict):
        return entry, True
    return None, True


def prompt_in_comfy_queue(config: WorkerConfig, prompt_id: str) -> bool | None:
    """Return True/False if the prompt is running or pending, or None if unknown."""
    try:
        resp = requests.get(f"http://{config.comfy_host}/queue", timeout=10)
        resp.raise_for_status()
        body = resp.json()
    except Exception:
        return None
    for key in ("queue_running", "queue_pending"):
        for item in body.get(key) or []:
            if isinstance(item, (list, tuple)) and len(item) > 1 and str(item[1]) == prompt_id:
                return True
    return False


def _history_status(entry: dict[str, Any]) -> str:
    """Classify a ComfyUI history entry as 'completed', 'error' or 'pending'."""
    status = entry.get("status")
    if isinstance(status, dict):
        if status.get("status_str") == "error":
            return "error"
        if status.get("completed") is True:
            return "completed"
    if entry.get("outputs"):
        return "completed"
    return "pending"


def _history_error(entry: dict[str, Any]) -> tuple[str, dict[str, Any]]:
    """Extract the real ComfyUI error message from a failed history entry."""
    status = entry.get("status") if isinstance(entry.get("status"), dict) else {}
    for item in status.get("messages") or []:
        if not isinstance(item, (list, tuple)) or len(item) != 2:
            continue
        event, data = item[0], item[1] if isinstance(item[1], dict) else {}
        if event == "execution_error":
            message = str(data.get("exception_message") or "").strip()
            details = {
                "node_id": data.get("node_id"),
                "node_type": data.get("node_type"),
            }
            if message:
                return message, details
            return "ComfyUI reported an execution error without a message.", details
    return "ComfyUI reported a failed execution without details.", {}


def _connect_comfy_ws(config: WorkerConfig, client_id: str) -> Any:
    """Open a fresh ComfyUI WebSocket, or return None if it cannot connect."""
    ws_url = f"ws://{config.comfy_host}/ws?clientId={client_id}"
    try:
        sock = websocket.WebSocket()
        sock.settimeout(max(0.1, config.websocket_recv_timeout_s))
        sock.connect(ws_url, timeout=10)
        return sock
    except Exception:
        return None


def _safe_close(sock: Any) -> None:
    if sock is None:
        return
    try:
        sock.close()
    except Exception:
        pass


def wait_for_prompt_completion(
    config: WorkerConfig,
    prompt_id: str,
    client_id: str,
    metrics: JobMetrics | None = None,
) -> dict[str, Any]:
    """Wait for one ComfyUI prompt and return its history entry.

    ComfyUI `/history/{prompt_id}` is the source of truth. The WebSocket is only
    a fast path. If the socket drops, the worker reconnects with the same client
    ID and polls history again, so a missed completion event is never reported as
    a failed job. The workflow is never submitted twice.
    """
    deadline = time.monotonic() + config.comfy_execution_timeout_s
    poll_interval = max(0.1, config.comfy_poll_interval_s)
    recv_timeout = max(0.1, config.websocket_recv_timeout_s)
    grace = max(1, config.history_missing_grace_checks)

    state = {"next_history_check": 0.0, "missing_checks": 0, "ws_completed": False}

    def check_history() -> dict[str, Any] | None:
        entry, request_ok = fetch_comfy_history_entry(config, prompt_id)
        if not request_ok:
            return None
        if entry is not None:
            kind = _history_status(entry)
            if kind == "completed":
                return entry
            if kind == "error":
                message, details = _history_error(entry)
                code = (
                    "CUDA_OUT_OF_MEMORY"
                    if is_cuda_oom_message(message)
                    else "COMFY_EXECUTION_ERROR"
                )
                raise ComfyExecutionError(code, message, details)
            state["missing_checks"] = 0
            return None

        if state["ws_completed"]:
            state["missing_checks"] += 1
            if state["missing_checks"] >= grace:
                raise ComfyExecutionError(
                    "COMFY_HISTORY_UNAVAILABLE",
                    "ComfyUI reported completion over the WebSocket, but the prompt "
                    f"never appeared in /history/{prompt_id}.",
                )
            return None

        in_queue = prompt_in_comfy_queue(config, prompt_id)
        if in_queue is None or in_queue:
            state["missing_checks"] = 0
            return None

        state["missing_checks"] += 1
        if state["missing_checks"] >= grace:
            raise ComfyExecutionError(
                "COMFY_PROMPT_LOST",
                f"Prompt {prompt_id} is not in ComfyUI history and not in its queue. "
                "ComfyUI may have restarted, so the generation was lost.",
                {"prompt_id": prompt_id},
            )
        return None

    sock = _connect_comfy_ws(config, client_id)

    try:
        while time.monotonic() < deadline:
            if time.monotonic() >= state["next_history_check"]:
                entry = check_history()
                if entry is not None:
                    if metrics is not None:
                        metrics.record_vram("after_generation")
                    return entry
                state["next_history_check"] = time.monotonic() + poll_interval

            if sock is None:
                # No socket: keep polling history, and retry the socket gently.
                time.sleep(min(poll_interval, 0.5))
                sock = _connect_comfy_ws(config, client_id)
                if sock is not None:
                    state["next_history_check"] = 0.0
                continue

            try:
                sock.settimeout(recv_timeout)
                raw = sock.recv()
            except _WS_TIMEOUT_EXC:
                if metrics is not None:
                    metrics.record_vram("during_execution")
                continue
            except Exception:
                _safe_close(sock)
                sock = None
                for _ in range(max(1, config.websocket_reconnect_attempts)):
                    if time.monotonic() >= deadline:
                        break
                    time.sleep(max(0.0, float(config.websocket_reconnect_delay_s)))
                    sock = _connect_comfy_ws(config, client_id)
                    if sock is not None:
                        break
                # Always re-read history immediately after a dropped socket.
                state["next_history_check"] = 0.0
                if metrics is not None:
                    metrics.record_vram("during_execution")
                continue

            if not isinstance(raw, str):
                continue
            try:
                message = json.loads(raw)
            except json.JSONDecodeError:
                continue

            msg_type = message.get("type")
            data = message.get("data") or {}
            if msg_type == "executing" and data.get("prompt_id") == prompt_id:
                node_id = data.get("node")
                if node_id is None:
                    state["ws_completed"] = True
                    state["next_history_check"] = 0.0
                    continue
                if metrics is not None:
                    metrics.record_vram("during_execution")
            elif msg_type == "execution_error" and data.get("prompt_id") == prompt_id:
                exc_msg = str(data.get("exception_message") or "").strip()
                if not exc_msg:
                    entry, _ok = fetch_comfy_history_entry(config, prompt_id)
                    if entry is not None:
                        exc_msg, history_details = _history_error(entry)
                        details = history_details
                    else:
                        exc_msg = "Unknown ComfyUI execution error"
                        details = {}
                else:
                    details = {
                        "node_id": data.get("node_id"),
                        "node_type": data.get("node_type"),
                    }
                code = (
                    "CUDA_OUT_OF_MEMORY"
                    if is_cuda_oom_message(exc_msg)
                    else "COMFY_EXECUTION_ERROR"
                )
                raise ComfyExecutionError(code, exc_msg, details)
    finally:
        _safe_close(sock)

    # Final check at the deadline: a late completion still counts as success.
    entry, request_ok = fetch_comfy_history_entry(config, prompt_id)
    if request_ok and entry is not None:
        kind = _history_status(entry)
        if kind == "completed":
            return entry
        if kind == "error":
            message, details = _history_error(entry)
            code = "CUDA_OUT_OF_MEMORY" if is_cuda_oom_message(message) else "COMFY_EXECUTION_ERROR"
            raise ComfyExecutionError(code, message, details)

    raise ComfyExecutionError(
        "COMFY_EXECUTION_TIMEOUT",
        f"LTX-2.5 workflow timed out after {config.comfy_execution_timeout_s}s; "
        f"prompt {prompt_id} never reported completion.",
        {"prompt_id": prompt_id},
    )


def fetch_comfy_history(config: WorkerConfig, prompt_id: str) -> dict[str, Any]:
    """Fetch /history/{prompt_id} from ComfyUI (single attempt, raises on absence)."""
    entry, request_ok = fetch_comfy_history_entry(config, prompt_id)
    if not request_ok:
        raise ComfyExecutionError(
            "COMFY_HISTORY_ERROR",
            f"Failed to retrieve ComfyUI history for prompt {prompt_id}.",
        )
    if entry is None:
        raise ComfyExecutionError(
            "COMFY_PROMPT_MISSING_FROM_HISTORY",
            f"Prompt {prompt_id} was not found in ComfyUI history.",
        )
    return entry


def download_comfy_output_file(
    config: WorkerConfig,
    *,
    filename: str,
    subfolder: str,
    folder_type: str,
    dest_path: Path,
) -> Path:
    """Fetch generated video bytes from ComfyUI /view endpoint (or local output dir)."""
    params = urllib.parse.urlencode(
        {"filename": filename, "subfolder": subfolder, "type": folder_type}
    )
    try:
        with requests.get(
            f"http://{config.comfy_host}/view?{params}",
            timeout=120,
            stream=True,
        ) as resp:
            resp.raise_for_status()
            with dest_path.open("wb") as out_file:
                for chunk in resp.iter_content(chunk_size=1024 * 1024):
                    if chunk:
                        out_file.write(chunk)
        return dest_path
    except _REQUEST_EXC as exc:
        local_candidate = config.comfy_output_dir / subfolder / filename
        if local_candidate.is_file():
            shutil.copyfile(local_candidate, dest_path)
            return dest_path
        raise ComfyExecutionError(
            "COMFY_OUTPUT_FETCH_FAILED",
            f"Failed to retrieve generated video '{filename}' from ComfyUI /view.",
        ) from exc


def _failure_response(
    *,
    job_id: str,
    code: str,
    message: str,
    metrics: JobMetrics,
    details: dict | None = None,
) -> dict[str, Any]:
    payload: dict[str, Any] = {
        "job_id": job_id,
        "status": "failed",
        "success": False,
        "error": {
            "code": code,
            "message": message,
        },
        "metrics": metrics.to_dict(),
    }
    if details:
        payload["error"]["details"] = details
    return payload


def process_job(
    job: dict[str, Any],
    *,
    config: WorkerConfig | None = None,
    s3_client: Any = None,
) -> dict[str, Any]:
    """Execute one LTX-2.5 video generation job and upload MP4 output to R2."""
    cfg = config or load_config()
    metrics = JobMetrics()
    fallback_job_id = str((job or {}).get("id") or f"job-{uuid.uuid4().hex[:12]}")
    job_input = (job or {}).get("input")

    # 1. Authenticate the Cloudflare-signed job before using any identity field
    try:
        identity = authenticate_job(job_input, cfg)
    except JobAuthError as exc:
        logger.warning("Rejected unauthenticated job: %s", exc.code)
        return _failure_response(
            job_id=fallback_job_id,
            code=exc.code,
            message=exc.message,
            metrics=metrics,
        )

    # 2. Validate request input against the GPU safety limits
    try:
        req: GenerationRequest = validate_generation_input(
            job_input,
            fallback_job_id,
            limits=_limits_from_config(cfg),
            authenticated_user_id=identity.user_id,
        )
    except InputValidationError as exc:
        return _failure_response(
            job_id=fallback_job_id,
            code="INVALID_INPUT",
            message=str(exc),
            metrics=metrics,
        )

    logger.info(
        "Starting LTX-2.5 job=%s res=%dx%d fps=%s frames=%d audio=%s",
        req.job_id,
        req.width,
        req.height,
        req.fps,
        req.frame_count,
        cfg.audio_mode,
    )
    metrics.record_vram("before_model_verification")

    # 3. Verify required models exist on persistent storage
    t0 = time.perf_counter()
    try:
        resolved_models = verify_required_models(
            volume_mount_path=cfg.volume_mount_path,
            manifest_path=cfg.models_manifest_path,
            verify_header=cfg.verify_safetensors_header,
        )
    except ModelStorageError as exc:
        metrics.record_phase("model_verification", time.perf_counter() - t0)
        return _failure_response(
            job_id=req.job_id,
            code=exc.code,
            message=exc.message,
            metrics=metrics,
            details=exc.details,
        )
    metrics.record_phase("model_verification", time.perf_counter() - t0)

    # Check R2 credentials upfront before spending GPU execution time
    if not cfg.has_r2_credentials and s3_client is None:
        return _failure_response(
            job_id=req.job_id,
            code="R2_NOT_CONFIGURED",
            message="Cloudflare R2 credentials are not configured on this worker.",
            metrics=metrics,
        )

    temp_dir = Path(tempfile.mkdtemp(prefix=f"ltx25_{req.job_id}_"))
    try:
        # 4. Prepare character image and ComfyUI workflow
        t0 = time.perf_counter()
        try:
            wait_for_comfy_api(cfg)
            image_bytes = fetch_input_image_bytes(
                config=cfg,
                r2_key=req.input_image_r2_key,
                image_url=req.input_image_url,
                image_base64=req.input_image_base64,
                s3_client=s3_client,
            )
            uploaded_image_name = upload_input_image_to_comfy(
                cfg,
                req.input_image_filename,
                image_bytes,
            )
            template = load_workflow_template(cfg.workflow_template_path)
            workflow = build_ltx25_workflow(
                template,
                req,
                comfy_image_filename=uploaded_image_name,
                filename_prefix=f"video/ltx25_{req.job_id}",
            )
        except (R2StorageError, ComfyExecutionError, Exception) as exc:
            metrics.record_phase("workflow_preparation", time.perf_counter() - t0)
            code = getattr(exc, "code", "WORKFLOW_PREP_FAILED")
            return _failure_response(
                job_id=req.job_id,
                code=code,
                message=str(exc),
                metrics=metrics,
                details=getattr(exc, "details", None),
            )
        metrics.record_phase("workflow_preparation", time.perf_counter() - t0)

        # 5. Submit once, then wait via history (WebSocket is only a fast path)
        client_id = str(uuid.uuid4())
        t0 = time.perf_counter()
        try:
            metrics.record_vram("before_generation")
            prompt_id = submit_workflow_to_comfy(cfg, workflow, client_id)
            prompt_history = wait_for_prompt_completion(
                cfg, prompt_id, client_id, metrics=metrics
            )
            metrics.record_vram("after_generation")
        except ComfyExecutionError as exc:
            metrics.record_phase("generation", time.perf_counter() - t0)
            metrics.record_vram("on_generation_error")
            return _failure_response(
                job_id=req.job_id,
                code=exc.code,
                message=exc.message,
                metrics=metrics,
                details=exc.details,
            )
        metrics.record_phase("generation", time.perf_counter() - t0)

        # 6. Retrieve the generated video from the completed history entry
        try:
            video_refs = extract_video_outputs(prompt_history)
            if not video_refs:
                return _failure_response(
                    job_id=req.job_id,
                    code="NO_VIDEO_OUTPUT",
                    message="ComfyUI completed without producing any MP4 video output.",
                    metrics=metrics,
                )
            selected_ref = video_refs[0]
            raw_video_path = temp_dir / Path(selected_ref.filename).name
            download_comfy_output_file(
                cfg,
                filename=selected_ref.filename,
                subfolder=selected_ref.subfolder,
                folder_type=selected_ref.folder_type,
                dest_path=raw_video_path,
            )
        except ComfyExecutionError as exc:
            return _failure_response(
                job_id=req.job_id,
                code=exc.code,
                message=exc.message,
                metrics=metrics,
            )

        # 7. Validate the MP4 (dimensions, fps, audio policy) and apply faststart
        t0 = time.perf_counter()
        try:
            probed_meta, _remuxed = ensure_playable_mp4(
                raw_video_path,
                temp_dir,
                enforce_faststart=cfg.enforce_faststart_remux,
                keep_audio=cfg.keep_audio,
            )
            check_output_matches_request(
                probed_meta,
                width=req.width,
                height=req.height,
                fps=req.fps,
            )
        except VideoProcessingError as exc:
            metrics.record_phase("ffmpeg_validation", time.perf_counter() - t0)
            return _failure_response(
                job_id=req.job_id,
                code=exc.code,
                message=exc.message,
                metrics=metrics,
                details=exc.details,
            )
        metrics.record_phase("ffmpeg_validation", time.perf_counter() - t0)

        # 8. Upload verified MP4 to Cloudflare R2 (a failure never reports success)
        target_r2_key = build_output_r2_key(
            prefix=cfg.r2_key_prefix,
            job_id=req.job_id,
            user_id=req.user_id,
            explicit_key=req.output_r2_key,
        )
        t0 = time.perf_counter()
        try:
            upload_res = upload_mp4_to_r2(
                config=cfg,
                file_path=probed_meta.file_path,
                object_key=target_r2_key,
                job_id=req.job_id,
                duration_seconds=probed_meta.duration_seconds,
                width=probed_meta.width,
                height=probed_meta.height,
                fps=probed_meta.fps or req.fps,
                user_id=req.user_id,
                s3_client=s3_client,
            )
        except R2StorageError as exc:
            metrics.record_phase("r2_upload", time.perf_counter() - t0)
            return _failure_response(
                job_id=req.job_id,
                code=exc.code,
                message=exc.message,
                metrics=metrics,
            )
        metrics.record_phase("r2_upload", time.perf_counter() - t0)

        # 9. Return structured metadata (never base64 MP4, never credentials/public URLs)
        total_ms = metrics.total_duration_ms()
        logger.info(
            "Completed LTX-2.5 job=%s r2_key=%s size=%d duration=%.2fs audio=%s total_ms=%.1f",
            req.job_id,
            upload_res.object_key,
            upload_res.file_size_bytes,
            probed_meta.duration_seconds,
            probed_meta.has_audio,
            total_ms,
        )
        return {
            "job_id": req.job_id,
            "status": "completed",
            "success": True,
            "model": "ltx-2.5-distilled-int8-convrot",
            "r2_bucket": upload_res.bucket,
            "r2_key": upload_res.object_key,
            "content_type": "video/mp4",
            "duration_seconds": probed_meta.duration_seconds,
            "resolution": {
                "width": probed_meta.width,
                "height": probed_meta.height,
            },
            "fps": probed_meta.fps or req.fps,
            "frame_count": req.frame_count,
            "seed": req.seed,
            "file_size_bytes": upload_res.file_size_bytes,
            "video_codec": probed_meta.video_codec,
            "audio_codec": probed_meta.audio_codec,
            "has_audio": probed_meta.has_audio,
            "audio_mode": cfg.audio_mode,
            "processing_time_seconds": round(total_ms / 1000.0, 3),
            "models_verified": sorted(resolved_models.keys()),
            "metrics": metrics.to_dict(),
        }
    finally:
        shutil.rmtree(temp_dir, ignore_errors=True)


def handler(job: dict[str, Any]) -> dict[str, Any]:
    """Runpod Serverless entrypoint."""
    return process_job(job)


if __name__ == "__main__":
    import runpod  # type: ignore

    logger.info("Starting Yoked In LTX-2.5 Runpod Serverless handler...")
    runpod.serverless.start({"handler": handler})
