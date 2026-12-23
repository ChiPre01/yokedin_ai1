"""GPU memory and stage-timing instrumentation for LTX-2.5 worker jobs."""

from __future__ import annotations

import subprocess
import time
from dataclasses import dataclass, field


def read_gpu_memory_mb() -> dict[str, float | str] | None:
    """Return GPU memory stats in MiB via torch.cuda or nvidia-smi, or None on CPU-only."""
    try:
        import torch  # type: ignore

        if torch.cuda.is_available():
            free_bytes, total_bytes = torch.cuda.mem_get_info(0)
            used_bytes = total_bytes - free_bytes
            return {
                "source": "torch.cuda",
                "device_name": torch.cuda.get_device_name(0),
                "used_mb": round(used_bytes / (1024 * 1024), 2),
                "free_mb": round(free_bytes / (1024 * 1024), 2),
                "total_mb": round(total_bytes / (1024 * 1024), 2),
                "allocated_mb": round(torch.cuda.memory_allocated(0) / (1024 * 1024), 2),
                "max_allocated_mb": round(torch.cuda.max_memory_allocated(0) / (1024 * 1024), 2),
            }
    except Exception:
        pass

    try:
        proc = subprocess.run(
            [
                "nvidia-smi",
                "--query-gpu=name,memory.used,memory.free,memory.total",
                "--format=csv,noheader,nounits",
            ],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            first_line = proc.stdout.strip().splitlines()[0]
            parts = [p.strip() for p in first_line.split(",")]
            if len(parts) == 4:
                return {
                    "source": "nvidia-smi",
                    "device_name": parts[0],
                    "used_mb": float(parts[1]),
                    "free_mb": float(parts[2]),
                    "total_mb": float(parts[3]),
                }
    except Exception:
        pass

    return None


def is_cuda_oom_message(message: str) -> bool:
    """Detect CUDA out-of-memory signatures in ComfyUI or PyTorch error messages."""
    lower = (message or "").lower()
    return (
        "cuda out of memory" in lower
        or "outofmemoryerror" in lower
        or "cublas_status_alloc_failed" in lower
        or "hip out of memory" in lower
    )


@dataclass
class JobMetrics:
    """Collects wall-clock phase durations and GPU VRAM snapshots for a job."""

    started_at: float = field(default_factory=time.perf_counter)
    phase_durations_ms: dict[str, float] = field(default_factory=dict)
    vram_snapshots: dict[str, dict | None] = field(default_factory=dict)
    peak_gpu_memory_mb: float | None = None

    def record_vram(self, stage: str) -> dict | None:
        """Capture and return a VRAM snapshot for a named lifecycle stage."""
        snap = read_gpu_memory_mb()
        self.vram_snapshots[stage] = snap
        if snap and isinstance(snap.get("used_mb"), (int, float)):
            used = float(snap["used_mb"])
            if self.peak_gpu_memory_mb is None or used > self.peak_gpu_memory_mb:
                self.peak_gpu_memory_mb = used
        return snap

    def record_phase(self, phase: str, elapsed_s: float) -> None:
        """Record elapsed duration in milliseconds for a named job phase."""
        self.phase_durations_ms[phase] = round(elapsed_s * 1000.0, 2)

    def total_duration_ms(self) -> float:
        """Return total elapsed job time in milliseconds."""
        return round((time.perf_counter() - self.started_at) * 1000.0, 2)

    def to_dict(self) -> dict:
        """Serialize collected metrics for structured worker responses."""
        return {
            "total_duration_ms": self.total_duration_ms(),
            "phase_durations_ms": dict(self.phase_durations_ms),
            "peak_gpu_memory_mb": self.peak_gpu_memory_mb,
            "vram_snapshots": dict(self.vram_snapshots),
        }
