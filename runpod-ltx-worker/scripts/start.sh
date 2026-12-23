#!/usr/bin/env bash
set -euo pipefail

# Preserve libtcmalloc preloading from base runpod/worker-comfyui image
TCMALLOC="$(ldconfig -p | grep -Po "libtcmalloc.so.\d" | head -n 1 || true)"
if [ -n "${TCMALLOC}" ]; then
  export LD_PRELOAD="${TCMALLOC}"
fi

# Verify CUDA / GPU availability (including RTX 5090 sm_120 kernel execution)
echo "yokedin-ltx25-worker: Checking GPU availability..."
if ! GPU_CHECK=$(python3 -c "
import torch
try:
    torch.cuda.init()
    name = torch.cuda.get_device_name(0)
    cap = torch.cuda.get_device_capability(0)
    _ = (torch.zeros(8, device='cuda') + 1).sum().item()
    torch.cuda.synchronize()
    print(f'OK: {name} (sm_{cap[0]}{cap[1]}), torch {torch.__version__}, cuda {torch.version.cuda}')
except Exception as e:
    print(f'FAIL: {e}')
    exit(1)
" 2>&1); then
  echo "yokedin-ltx25-worker: GPU check failed: ${GPU_CHECK}" >&2
  exit 1
fi
echo "yokedin-ltx25-worker: GPU available — ${GPU_CHECK}"

# Log persistent storage status without failing container boot;
# per-job model verification produces structured JSON errors if models are absent.
VOLUME_PATH="${RUNPOD_VOLUME_PATH:-/runpod-volume}"
if [ -d "${VOLUME_PATH}" ]; then
  echo "yokedin-ltx25-worker: Persistent volume mounted at ${VOLUME_PATH}"
else
  echo "yokedin-ltx25-worker: WARNING - ${VOLUME_PATH} is not mounted" >&2
fi

if command -v comfy-manager-set-mode >/dev/null 2>&1; then
  comfy-manager-set-mode offline || true
fi

: "${COMFY_LOG_LEVEL:=INFO}"
COMFY_PID_FILE="/tmp/comfyui.pid"

COMFY_EXTRA_ARGS=()
if [ -n "${COMFY_RESERVE_VRAM_GB:-}" ]; then
  COMFY_EXTRA_ARGS+=(--reserve-vram "${COMFY_RESERVE_VRAM_GB}")
fi

echo "yokedin-ltx25-worker: Starting ComfyUI..."
if [ "${SERVE_API_LOCALLY:-false}" = "true" ]; then
  python -u /comfyui/main.py \
    --disable-auto-launch \
    --disable-metadata \
    --listen \
    --verbose "${COMFY_LOG_LEVEL}" \
    --log-stdout \
    "${COMFY_EXTRA_ARGS[@]}" &
  echo $! > "${COMFY_PID_FILE}"

  echo "yokedin-ltx25-worker: Starting Runpod handler (local API mode)..."
  exec python -u /app/handler.py --rp_serve_api --rp_api_host=0.0.0.0
else
  python -u /comfyui/main.py \
    --disable-auto-launch \
    --disable-metadata \
    --verbose "${COMFY_LOG_LEVEL}" \
    --log-stdout \
    "${COMFY_EXTRA_ARGS[@]}" &
  echo $! > "${COMFY_PID_FILE}"

  echo "yokedin-ltx25-worker: Starting Runpod serverless handler..."
  exec python -u /app/handler.py
fi
