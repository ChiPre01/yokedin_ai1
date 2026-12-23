# Yoked In AI Movies — LTX-2.5 Runpod Serverless Worker (Milestone 1.2)

This directory contains the **preparation-only** custom Runpod Serverless worker for **Yoked In AI Movies** using **LTX-2.5 Distilled (INT8-ConvRot)** inside **ComfyUI** on **NVIDIA RTX 5090 (32 GB)**.

> **Milestone 1.2 scope:** Worker reliability, GPU safety and job security. Nothing has been pushed, deployed or run on a paid GPU. All tests here are offline mocks and do not prove real GPU generation.

---

## 1. What the worker does

Given a character reference image and text prompt, the worker:

1. Verifies the Cloudflare HMAC-SHA256 job signature, then validates job parameters against the GPU safety limits (maximum `1280×704`, `24 fps`, `121` frames ≈ `5.04s`, MP4 output). A request above any limit is rejected with a clear error; nothing is shrunk silently.
2. Verifies that the Runpod Network Volume is mounted and all required `Lightricks/LTX-2.5` model weights exist and pass `.safetensors` header sanity checks.
3. Fetches the character reference image (from R2 key, signed HTTPS URL, or test base64) and uploads it to the local ComfyUI server (`127.0.0.1:8188`).
4. Injects job parameters into `workflows/ltx25_i2v_distilled_api.json` and submits it to ComfyUI.
5. Monitors execution with ComfyUI `/history/{prompt_id}` as the source of truth and the WebSocket as a fast path. A dropped socket is reconnected with the same client ID, and history is read again before any failure is reported. GPU VRAM snapshots and phase timings are recorded, and CUDA OOM is surfaced as `CUDA_OUT_OF_MEMORY`.
6. Extracts the generated MP4 from ComfyUI's `SaveVideo` / `PreviewVideo` output (`images` or `videos`/`gifs` keys) without treating video as a still image or base64-encoding the MP4.
7. Validates the MP4 with `ffprobe` (and optionally remuxes with `ffmpeg -movflags +faststart`).
8. Uploads the verified MP4 directly to Cloudflare R2 (`yokedin-media`) with `Content-Type: video/mp4`.
9. Returns structured JSON metadata (`job_id`, `r2_key`, `duration_seconds`, `resolution`, `fps`, `file_size_bytes`, `processing_time_seconds`, GPU metrics).

---

## 2. Architecture & File Layout

```text
runpod-ltx-worker/
├── Dockerfile                      # Based on pinned runpod/worker-comfyui:5.10.0-base digest
├── requirements.txt                # Worker Python runtime dependencies
├── requirements-dev.txt            # Offline test dependencies (pytest)
├── handler.py                      # Runpod Serverless handler & ComfyUI orchestrator
├── job_auth.py                     # HMAC-SHA256 job signature sign/verify helpers
├── worker_config.py                # Environment variable configuration
├── model_manager.py                # Persistent volume & safetensors integrity checks
├── workflow_builder.py             # Input validation & LTX-2.5 API workflow injection
├── video_processor.py              # SaveVideo/PreviewVideo MP4 extraction & ffprobe/ffmpeg
├── r2_storage.py                   # Cloudflare R2 S3-compatible upload/download client
├── gpu_metrics.py                  # VRAM & phase-duration instrumentation
├── config/
│   ├── extra_model_paths.yaml      # Maps /runpod-volume/models/{diffusion_models,text_encoders,vae,...}
│   └── models_manifest.json        # Authoritative LTX-2.5 model filenames & min sizes
├── workflows/
│   └── ltx25_i2v_distilled_api.json # ComfyUI API-format LTX-2.5 I2V distilled workflow
├── scripts/
│   ├── start.sh                    # Container entrypoint (GPU preflight, ComfyUI, handler)
│   ├── download_models.py          # Resumable, verified helper to populate /runpod-volume from HF
│   ├── sign_test_job.py            # Prints a signed test job (secret from env only)
│   └── verify_workflow_nodes.py    # Build check: every workflow node exists in this ComfyUI
└── tests/                          # Offline unit & mock tests (no GPU / no Runpod required)
```

---

## 3. Required Model Files & Persistent Storage

Model weights are **never** baked into the Docker image. They must live on a Runpod **Network Volume** mounted at `/runpod-volume` (recommended **60–80 GB** minimum; required weights total **~38.7 GB**).

Source repository: **`Lightricks/LTX-2.5`** (Hugging Face — **`gated: auto`**, LTX-2.x Community License; free commercial use under $10M ARR; you must click **Agree and Access** on Hugging Face first).

| Role | Exact Filename | Hugging Face Source Path | Target Path on Volume | Approx. Size |
|---|---|---|---|---|
| Distilled Transformer (INT8-ConvRot) | `ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors` | `diffusion_models/ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors` | `/runpod-volume/models/diffusion_models/` | ~21.50 GB |
| Text Encoder (Gemma 4 12B INT8-ConvRot) | `gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors` | `text_encoders/gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors` | `/runpod-volume/models/text_encoders/` | ~15.37 GB |
| Video VAE (BF16) | `ltx-2.5-video-vae-bf16.safetensors` | `vae/ltx-2.5-video-vae-bf16.safetensors` | `/runpod-volume/models/vae/` | ~1.47 GB |
| Audio VAE (BF16) | `ltx-2.5-audio-vae-bf16.safetensors` | `vae/ltx-2.5-audio-vae-bf16.safetensors` | `/runpod-volume/models/vae/` | ~0.36 GB |

> **Why `config/extra_model_paths.yaml` is customized:** Stock `runpod/worker-comfyui:5.10.0-base` omits `diffusion_models`, `text_encoders`, `latent_upscale_models`, and `model_patches` from its `extra_model_paths.yaml`. Our override registers all of them under both `/runpod-volume/models/` and `/runpod-volume/ComfyUI/models/`.

---

## 4. Required Environment Variables

Set these as **Runpod Endpoint Secrets / Environment Variables** (never commit values or expose them to Flutter):

| Variable | Required | Default / Example | Description |
|---|---|---|---|
| `R2_ACCOUNT_ID` | Yes (or `R2_ENDPOINT_URL`) | `<cloudflare-account-id>` | Cloudflare account ID for S3 API endpoint |
| `R2_ENDPOINT_URL` | Optional | `https://<account_id>.r2.cloudflarestorage.com` | Explicit R2 S3 endpoint override |
| `R2_BUCKET_NAME` | Yes | `yokedin-media` | Existing Yoked In R2 bucket |
| `R2_ACCESS_KEY_ID` | Yes | *(Runpod Secret)* | Scoped R2 API token access key |
| `R2_SECRET_ACCESS_KEY` | Yes | *(Runpod Secret)* | Scoped R2 API token secret key |
| `R2_KEY_PREFIX` | Optional | `ai-movies` | Prefix for generated MP4 keys |
| `R2_OUTPUT_EXPIRY_HOURS` | Optional | `24` | Sets `expires-at-ms` metadata for R2 cleanup |
| `RUNPOD_VOLUME_PATH` | Optional | `/runpod-volume` | Persistent volume mount path |
| `COMFY_EXECUTION_TIMEOUT_S` | Optional | `900` | Per-job ComfyUI execution timeout |
| `JOB_SIGNING_SECRET` | **Yes** | *(Runpod Secret, ≥32 chars)* | HMAC-SHA256 key shared with the Cloudflare Worker |
| `JOB_SIGNING_SECRET_FILE` | Optional | unset | Mounted file that holds the signing secret, used when `JOB_SIGNING_SECRET` is unset |
| `JOB_SIGNATURE_TTL_S` | Optional | `300` | Maximum accepted age of a job signature |
| `JOB_SIGNATURE_MAX_SKEW_S` | Optional | `60` | Allowed clock skew for `iat`/`exp` |
| `MAX_VIDEO_FRAMES` | Optional | `121` | Hard frame ceiling (about 5s at 24 fps) |
| `MAX_VIDEO_DURATION_S` | Optional | `5.0` | Documented duration ceiling |
| `MAX_VIDEO_WIDTH` | Optional | `1280` | Hard width ceiling |
| `MAX_VIDEO_HEIGHT` | Optional | `704` | Hard height ceiling |
| `MAX_VIDEO_PIXELS` | Optional | `901120` | Hard `width × height` ceiling |
| `ALLOWED_FPS` | Optional | `24` | Comma-separated accepted frame rates |
| `COMFY_POLL_INTERVAL_S` | Optional | `2.0` | `/history/{prompt_id}` poll interval |
| `WEBSOCKET_RECV_TIMEOUT_S` | Optional | `5.0` | WebSocket read timeout per loop |
| `HISTORY_MISSING_GRACE_CHECKS` | Optional | `5` | Empty history+queue polls before `COMFY_PROMPT_LOST` |
| `AUDIO_MODE` | Optional | `retain` | `retain` keeps generated audio, `strip` removes it |
| `ENFORCE_FASTSTART_REMUX` | Optional | `true` | Remux MP4 with `-movflags +faststart` |
| `COMFY_RESERVE_VRAM_GB` | Optional | unset | Passes `--reserve-vram` to ComfyUI if needed |
| `HF_TOKEN` | Setup Pod only | *(Never in endpoint/image)* | Only needed when running `scripts/download_models.py` |

---

## 4a. Job signing contract (must be implemented by the Cloudflare Worker)

The worker rejects every unsigned job. Cloudflare signs each job with a secret that never leaves the two servers.

**Signed payload** — canonical JSON with sorted keys and no spaces:

```json
{"exp":1730000300,"iat":1730000000,"job_id":"job-123","uid":"firebase-uid","v":1}
```

**Signature** — lowercase hex HMAC-SHA256 over the ASCII prefix `yokedin-job-v1:` followed by those exact JSON bytes.

```
message = "yokedin-job-v1:" + JSON.stringify(payload)   // keys sorted, no spaces
sig     = hex( HMAC_SHA256( JOB_SIGNING_SECRET, message ) )
```

Node/Workers example (Web Crypto):

```js
const payload = { exp, iat, job_id, uid, v: 1 };
const canonical = JSON.stringify(payload, ["exp", "iat", "job_id", "uid", "v"]);
const key = await crypto.subtle.importKey(
  "raw", new TextEncoder().encode(env.JOB_SIGNING_SECRET),
  { name: "HMAC", hash: "SHA-256" }, false, ["sign"]
);
const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode("yokedin-job-v1:" + canonical));
const sig = [...new Uint8Array(mac)].map(b => b.toString(16).padStart(2, "0")).join("");
```

**Request body sent to Runpod:**

```json
{
  "input": {
    "job_id": "job-123",
    "prompt": "The character smiles warmly at the camera.",
    "negative_prompt": "blurry, distorted",
    "input_image_r2_key": "characters/uid/portrait.png",
    "width": 1280,
    "height": 704,
    "fps": 24,
    "frame_count": 121,
    "seed": 42,
    "auth": { "v": 1, "uid": "firebase-uid", "job_id": "job-123", "iat": 1730000000, "exp": 1730000300, "sig": "<64 hex chars>" }
  }
}
```

Rules the Worker must follow:

1. Take `uid` from the verified Firebase ID token. Never from the request body.
2. Use `iat = Math.floor(Date.now() / 1000)` and `exp = iat + 300` (the worker rejects anything longer than 900s and anything older than `exp`).
3. Sign `job_id` both in the payload and in `input.job_id`; they must be identical.
4. Do not send `input.user_id`. The worker takes the owner only from the signature and rejects a client `user_id` that differs from it.
5. Keep `JOB_SIGNING_SECRET` as a Worker secret and a Runpod secret. Never ship it to Flutter.

Local test utility (secret from the environment only):

```bash
export JOB_SIGNING_SECRET="<same 32+ char value as on Runpod>"
python scripts/sign_test_job.py --user-id uid_test --job-id job-local-1 \
  --input-image-r2-key characters/uid_test/portrait.png
```

---

## 5. How MP4 Output & R2 Uploads Work

### Solving the `worker-comfyui` MP4 bug
In ComfyUI `0.34.0`, `SaveVideo` wraps results in `ui.PreviewVideo`, which emits file entries inside the `"images"` history field alongside `"animated": [True]`. The stock `worker-comfyui` handler treats `"images"` entries as still images and base64-encodes them when no S3 endpoint is configured.

`video_processor.py` explicitly:
- Scans `videos`, `gifs`, and `images` in `/history/{prompt_id}` and selects only video extensions (`.mp4`, `.mov`, `.webm`, `.mkv`), skipping still `.png`/`.jpg` files and `type == "temp"` previews.
- Downloads the raw MP4 to a temp workspace (never base64-encoding it).
- Validates streams, dimensions, codec, and duration via `ffprobe`, then optionally remuxes with `ffmpeg -c copy -movflags +faststart`.

### R2 upload & proposed Milestone 2 Cloudflare Worker contract
`r2_storage.py` uploads directly to the existing `yokedin-media` R2 bucket (`ContentType: video/mp4`) under a deterministic job-scoped key:

`ai-movies/<firebase_uid_or_anonymous>/<job_id>.mp4`

No public URLs or R2 credentials are returned.

**Proposed Milestone 2 changes to `cloudflare/worker/src/index.js` (NOT modified in Milestone 1):**
1. Add authenticated AI Movies endpoints (`POST /ai/movies/ltx/generate`, `GET /ai/movies/ltx/status/:jobId`) that verify the Firebase ID token, enforce per-user quotas, create a short-lived signed URL (`signedMediaUrl()`) for the character portrait, and submit/poll the Runpod endpoint using a `RUNPOD_API_KEY` Worker secret.
2. Update `GET /media/<key>` in `cloudflare/worker/src/index.js` to authorize `purpose === "ai_movie"` (checking `key.startsWith("${user.sub}/")` or `metadata["owner-uid"] === user.sub`, noting that S3 API uploads store lowercase `x-amz-meta-owner-uid` -> `customMetadata["owner-uid"]` or `ownerUid` depending on R2 casing, so normalizing metadata keys in the Worker is recommended).
3. Verify `cleanupExpiredMedia()` compatibility: R2 S3 `put_object` stores `expires-at-ms` as custom metadata; update `cleanupExpiredMedia` and `mediaHasExpired` if needed to read `metadata.expiresAtMs || metadata["expires-at-ms"]`.

---

## 6. Local Offline Tests

Run all offline unit tests from `runpod-ltx-worker/` (no GPU, Docker, or Runpod account required):

```bash
python -m unittest discover -s tests -v
```

Milestone 1.2 state: **70 tests, 0 failures** in about 3.3 s. Covered: input limits, HMAC signatures (valid, tampered, expired, replayed, wrong secret), WebSocket disconnect plus `/history` recovery, job already complete before reconnect, genuine ComfyUI failure, job still running, timeout, no duplicate `/prompt`, audio retain/strip, geometry mismatch, R2 upload failure, and no base64 or secrets in responses. These mocks do not prove real GPU generation.

Syntax check all Python files:

```bash
python -m compileall -q .
```

---

## 7. Building & Deploying Later (Requires User Approval)

**Do not execute these steps until you approve building/pushing images and provisioning paid Runpod resources:**

1. Build image locally or via CI (Linux `amd64`). Start the Docker engine first; the CLI alone is not enough:
   ```bash
   docker build --platform linux/amd64 -t <your-dockerhub-user>/yokedin-ltx25-worker:0.1.0 .
   ```
   The build does not download model weights and does not need `HF_TOKEN`.
2. Push image to your container registry (`docker push ...`).
3. In Runpod:
   - Create a **60–80 GB Network Volume** in your target datacenter.
   - Launch a temporary GPU/CPU Pod attached to that Network Volume, export `HF_TOKEN`, and run `python scripts/download_models.py` after accepting the `Lightricks/LTX-2.5` license on Hugging Face.
   - Terminate the temporary Pod so you stop paying Pod hourly rates.
   - Create a **Runpod Serverless Endpoint** using RTX 5090 (32 GB), attach the Network Volume (mounted at `/runpod-volume`), set `min_workers = 0` (scales to zero when idle), and configure the R2 secrets above.
4. Run a single `1280×704`, `24 fps`, `121`-frame test job and inspect `metrics` in the response to confirm cold/warm latency and peak RTX 5090 VRAM usage.

---

## 8. Known Limitations

- **RTX 5090 VRAM & speed are unverified on live hardware:** Until tested on an actual Runpod RTX 5090 32 GB worker, peak VRAM and cold/warm latency remain to be measured empirically.
- **No custom nodes are installed (Milestone 1.2):** every node class in the workflow (`LoadImage`, `UNETLoader`, `CLIPLoader`, `VAELoader`, `CLIPTextEncode`, `LTXVConditioning`, `LTXVPreprocess`, `EmptyLTXVLatentVideo`, `LTXVEmptyLatentAudio`, `LTXVImgToVideoInplace`, `LTXVConcatAVLatent`, `RandomNoise`, `CFGGuider`, `SamplerCustomAdvanced`, `VAEDecodeTiled`, `CreateVideo`, `SaveVideo`) is built into ComfyUI 0.34.0. `ComfyUI-LTXVideo` v1.1.1 is therefore not installed, and ComfyUI is not upgraded. The image build runs `scripts/verify_workflow_nodes.py` to prove the claim against the pinned base image.
- **Frame ceiling is 121 frames (about 5s):** longer clips stay disabled until real GPU tests prove the VRAM headroom.
- **No multi-scene stitching or lip-sync yet:** Deferred to future milestones (no MuseTalk, LatentSync, Union Control, Wan 2.2, or Flutter UI changes in Milestone 1).
