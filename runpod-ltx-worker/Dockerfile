# Yoked In AI Movies - LTX-2.5 Distilled (INT8-ConvRot) Runpod Serverless Worker
#
# Base image: runpod/worker-comfyui:5.10.0-base
# Verified manifest digest: sha256:e9d18d3db15839ebb10c10c824109fc2956f31ef7bf21916220c008855b0d538
# Verified linux/amd64 digest: sha256:5e77b7d8ad559abcb02cca08165e400bef7372bdd9f599811c746019cb410de8
# Ships with: Ubuntu 24.04, CUDA 12.8.1, PyTorch 2.11.0+cu128 (RTX 5090 sm_120 compatible),
# ComfyUI 0.34.0 (native LTX-2.5, gemma4, comfy-kitchen 0.2.31 int8/convrot, SaveVideo), Python 3.12, ffmpeg.
#
# Model weights are NOT embedded in this image. They must reside on a mounted
# Runpod persistent Network Volume at /runpod-volume/models/...
#
# No custom nodes are installed: every node class in the LTX-2.5 workflow is
# built into ComfyUI 0.34.0. The build checks this with verify_workflow_nodes.py.
# ComfyUI is intentionally NOT upgraded: the base image is pinned, and
# ComfyUI-LTXVideo v1.1.1 would require ComfyUI >= 0.35.0 for nodes we do not use.

FROM runpod/worker-comfyui:5.10.0-base@sha256:e9d18d3db15839ebb10c10c824109fc2956f31ef7bf21916220c008855b0d538

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    PIP_NO_INPUT=1 \
    PYTHONPATH="/app" \
    COMFY_LOG_LEVEL="INFO"

# Install worker runtime dependencies (boto3 for R2, PyYAML, Pillow, runpod, etc.)
COPY requirements.txt /app/requirements.txt
RUN uv pip install -r /app/requirements.txt

# Replace stock extra_model_paths.yaml so ComfyUI discovers diffusion_models,
# text_encoders, latent_upscale_models, and vae on /runpod-volume.
COPY config/extra_model_paths.yaml /comfyui/extra_model_paths.yaml

# Copy Yoked In worker code, config, workflows, and startup scripts.
# No secrets and no model weights are copied; .dockerignore keeps .env and tests out.
WORKDIR /app
COPY worker_config.py \
     job_auth.py \
     model_manager.py \
     workflow_builder.py \
     video_processor.py \
     r2_storage.py \
     gpu_metrics.py \
     handler.py \
     /app/
COPY config/ /app/config/
COPY workflows/ /app/workflows/
COPY scripts/ /app/scripts/
RUN chmod +x /app/scripts/start.sh

# Build-time validation: CPU mode, ComfyUI import, built-in extra nodes, and all 21 workflow classes.
# This replaces the full --quick-test-for-ci server boot, which is slow and not needed for the image.
RUN cd /comfyui && python /app/scripts/verify_workflow_nodes.py \
      /app/workflows/ltx25_i2v_distilled_api.json /comfyui

CMD ["/app/scripts/start.sh"]
