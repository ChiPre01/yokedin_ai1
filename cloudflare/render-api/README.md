# yokedin-render-api

Separate Cloudflare rendering service for Yoked In. Storyteller Studio and Creator Editor both use it. The existing `yokedin-media-api` Worker, its R2 bucket (`yokedin-media`), and the RunPod LTX worker are **not** part of this service and must not be changed by these steps.

Nothing here has been deployed yet. All account-specific values below are placeholders. Do not paste secret values into source files or commit them.

## Architecture

| Part | Binding / name | Role |
| --- | --- | --- |
| Worker | `yokedin-render-api` | Public API, Firebase ID-token check, ownership checks, validation, signed browser download URLs, CORS, cron |
| D1 | binding `RENDER_DB`, database `yokedin-render-db` | Authoritative job, asset, ownership, expiry, download/delete state |
| R2 | binding `RENDER_BUCKET`, bucket `yokedin-render-media` (separate from the media bucket) | Inputs `render-inputs/<uid>/...`, manifests `render-manifests/<uid>/...`, outputs `render-outputs/<uid>/<jobId>.mp4` |
| Durable Object | `RenderCoordinator`, binding `RENDER_COORDINATOR` | Claims queued jobs for the fixed slot pool, watchdog for interrupted renders, calls cleanup |
| Durable Object + Container | `RenderSlot`, binding `RENDER_SLOT` | One container per slot; starts the existing Python/FastAPI/FFmpeg image from `../../rendering/Dockerfile`, health-checks port 8080, sends `/internal/jobs`, cancels on request |
| WorkerEntrypoint | `RenderD1Gateway`, `RenderR2Gateway` | Container reaches D1/R2 only through outbound HTTP intercepts (`http://render-d1.internal`, `http://render-r2.internal`) with a per-slot random token |

The container has no D1 or R2 bindings. It does not run a job queue or keep authoritative state. D1 holds the job; the Container only renders an assigned job and uploads the result in 8 MiB R2 multipart parts. Container startup/restart is recovered by the slot alarm (every 20 s) and the watchdog (lease expiry, max 2 attempts, then a clear failed state).

### Rendering limits

- Maximum render duration: **30 minutes** (`RENDER_MAX_RENDER_SECONDS=1800`), matching the Studio manifest cap. Movie manifests keep their existing 10-minute cap.
- Flutter wait deadline for both editors: **35 minutes** (30 minutes + 5 minutes for queue/startup/upload/download).
- Cloud MP4 retention: **2 hours** after completion (`RENDER_MP4_RETENTION_SECONDS=7200`).
- Download lease: **15 minutes**, capped at `expires_at + 15 minutes` so it cannot extend expiry forever.
- Signed browser download URL lifetime: **5 minutes**.

### Cleanup and save confirmation

- `POST /v1/renders/{id}/confirm-save` verifies the Firebase ID token, derives the owner from `sub`, checks job ownership and `completed`, checks the R2 key is expected for that owner/job, deletes the object, and marks `download_state=saved`, `deleted_at`, `deletion_reason=saved`. Repeated calls are idempotent.
- A cron trigger (`* * * * *`) calls the Coordinator every minute. Its alarm also runs every minute as a backup. Cleanup selects completed jobs with `expires_at <= now` whose download lease is not active, deletes the object, and records success. If R2 delete fails, `deletion_attempts` and `last_delete_error` are saved and the next run retries; the job record is never dropped. A key that does not match `render-outputs/<owner_uid>/<job_id>.mp4` is refused.
- Opening a download sets a bounded lease and never deletes the object. Failed or cancelled downloads never call confirm.

## Required Cloudflare resources

Replace placeholders before deploying:

- `REPLACE_WITH_D1_DATABASE_ID` in `wrangler.jsonc`
- `REPLACE_WITH_SEPARATE_RENDER_BUCKET` in `wrangler.jsonc` (must be a new bucket, not the existing media bucket)
- `RENDER_ALLOWED_ORIGINS` in `wrangler.jsonc` (real Flutter Web origins, comma separated; no wildcard)
- `FIREBASE_PROJECT_ID` is `yokedin-806c2` (change only if the Firebase project differs)

Cloudflare account requirements:

- Workers Paid plan with Containers access
- `wrangler` logged in to the correct account (`npx wrangler whoami`)

### 1. Create the separate R2 bucket

```bash
cd cloudflare/render-api
npx wrangler r2 bucket create yokedin-render-media
```

Put the chosen bucket name in `wrangler.jsonc` under `r2_buckets[0].bucket_name`.

### 2. Create the D1 database and apply migrations

```bash
cd cloudflare/render-api
npx wrangler d1 create yokedin-render-db
```

Copy the printed `database_id` into `wrangler.jsonc` under `d1_databases[0].database_id`.

```bash
npx wrangler d1 migrations apply yokedin-render-db --remote
```

The migration is `migrations/0001_init.sql`. For local development use `--local` instead of `--remote`.

### 3. Worker secrets

Generate a random signing key locally (for example `openssl rand -hex 32`) and set it as a Worker secret. Never put it in `wrangler.jsonc` or Flutter.

```bash
npx wrangler secret put RENDER_DOWNLOAD_SIGNING_KEY
```

The Worker reads Firebase signing keys directly from Google's public JWK endpoint using `FIREBASE_PROJECT_ID`; no Firebase private key or service-account JSON is needed or stored.

### Rate limiting

`wrangler.jsonc` configures five Cloudflare Rate Limiting bindings:

| Binding | Limit | Used for |
| --- | --- | --- |
| `RENDER_UPLOAD_RATE_LIMITER` | 20 requests per 60 seconds | Asset uploads (`POST /v1/assets`) |
| `RENDER_RENDER_RATE_LIMITER` | 10 requests per 60 seconds | Render submission (`POST /v1/renders`) |
| `RENDER_FILE_RATE_LIMITER` | 120 requests per 60 seconds | Download URL requests (`POST /v1/renders/{id}/download-url`) |
| `RENDER_CONFIRM_RATE_LIMITER` | 30 requests per 60 seconds | Save confirmation (`POST /v1/renders/{id}/confirm-save`) |
| `RENDER_GENERAL_RATE_LIMITER` | 240 requests per 60 seconds | Job status (`GET /v1/renders/{id}`) and unknown action fallback |

Limits apply per user ID (`<action>:<uid>`) in a 60-second window. Any action without its own binding uses `RENDER_GENERAL_RATE_LIMITER`.

- Deployed production: set `RENDER_RATE_LIMIT_MODE=production` (already set in `wrangler.jsonc`). If a binding is missing, invalid or fails, the Worker returns HTTP 503 with code `RATE_LIMITER_UNAVAILABLE`. It does not use an in-memory fallback.
- Local development: set `RENDER_RATE_LIMIT_MODE=local` (tests use `test`). These modes allow a per-isolate in-memory fallback when bindings are absent.

The five namespace IDs are `8062101` to `8062105`. They do not reuse `8062001` from `yokedin-media-api` in this repository. Local inspection cannot prove account-wide uniqueness; confirm in the Cloudflare dashboard before deploy.

### 4. Check before deploy

`wrangler.jsonc` already defines:

- Durable Objects `RenderSlot` and `RenderCoordinator` with SQLite storage
- Container class `RenderSlot` with `scheduling_policy: "durable_object"` and image `renderer` built from `../../rendering/Dockerfile`
- `RENDER_SLOT_COUNT=2`, `RENDER_INSTANCE_TYPE=standard-2`, `enableInternet: false` (set in `index.js`)
- D1 binding `RENDER_DB`, R2 binding `RENDER_BUCKET`, cron `* * * * *`

`standard-2` is an initial prototype choice for the existing FFmpeg/Python renderer (2 vCPU, 6 GiB memory class). Review it after real benchmarks; two slots bound container concurrency and cost. Container compute is paid and not free.

### 5. Deploy later (not done in this task)

```bash
cd cloudflare/render-api
npx wrangler deploy --dry-run
npx wrangler deploy
```

After deploy, note the `https://yokedin-render-api.<subdomain>.workers.dev` URL. Do not add routes for the existing `yokedin-media-api`.

## Local development

Run worker tests without deploying (uses in-memory D1/R2 fakes):

```bash
cd cloudflare/render-api
node --test test/*.test.mjs
```

Run local Wrangler dev (requires placeholders replaced with local values; Worker and container build may require Docker):

```bash
cd cloudflare/render-api
npx wrangler dev
```

The existing local Docker renderer stays unchanged:

```bash
cd rendering
docker compose up -d
```

Container-side tests:

```bash
cd rendering
.venv/Scripts/python.exe -m pytest tests/test_cloud.py -q
```

## Flutter build switch

The default remains local Docker. Cloud is opt-in at build time; no secret is needed in Flutter.

Local Docker (default):

```bash
flutter run
# optional local address: --dart-define=RENDER_SERVICE_URL=http://192.168.0.5:8080
```

Cloud rendering:

```bash
flutter run \
  --dart-define=RENDER_BACKEND=cloud \
  --dart-define=RENDER_CLOUD_URL=https://yokedin-render-api.<subdomain>.workers.dev
```

Cloud mode obtains the signed-in user's Firebase ID token, sends `Authorization: Bearer <ID-token>`, refreshes on 401, and ignores any client UID for ownership. Local mode keeps `X-Render-Owner` and the optional compile-time local token.

### Save/delete flows in Flutter

- **Android/iOS:** stream the MP4 to a temp file, save through the existing gallery/file delivery, then call `POST /v1/renders/{id}/confirm-save`. If download or save fails, confirm is not called and the R2 object remains until expiry.
- **Web cloud:** request a 5-minute signed URL, trigger a browser download, show "wait for the download to finish" and an explicit `I've saved my video` button. Confirm is sent only after the user taps it. The app states that it cannot independently verify the browser save.
- **Local Docker on Web:** keeps the existing in-memory `FileSaver` fallback.

## Test commands

```bash
# Worker
cd cloudflare/render-api && node --test test/*.test.mjs

# Container adapter (cloud mode mocked gateways)
cd rendering && .venv/Scripts/python.exe -m pytest tests/test_cloud.py -q

# Existing renderer regression suite (some tests need ffmpeg)
cd rendering && .venv/Scripts/python.exe -m pytest tests/test_api.py tests/test_schema.py tests/test_assets.py -q

# Flutter lifecycle and local fallback tests
flutter test test/render_cloud_lifecycle_test.dart
```

These tests use mocks/local fakes. They do not prove real Cloudflare Container, D1, R2, Android/iOS device, or browser behaviour.

## Rollback

- The existing local Docker renderer and `yokedin-media-api` Worker are untouched.
- Flutter builds without `RENDER_BACKEND=cloud` use local Docker, so rollback is a rebuild with the default defines and no traffic switch.
- If the cloud Worker was deployed, stop new traffic by switching Flutter builds back to local, then remove the Worker/cron (`npx wrangler delete`) and optionally delete the separate D1/R2 resources after their data is no longer needed. Never delete or repurpose the existing media bucket.
- Do not alter or delete existing `yokedin-media-api` routes, bindings, or secrets during rollback.

## Known limitations before production

- Not deployed or benchmarked on real Cloudflare Containers; container class, disk size and actual FFmpeg duration must be measured.
- Real Firebase ID-token verification against Google's JWKS endpoint was tested with a generated RSA key in unit tests, not against a live Firebase project.
- Real R2 multipart completion, Worker intercepts and Durable Object alarm/alarm-restart behavior need a staging deploy test.
- Signed browser download uses a JS anchor bridge in `web/render_download_bridge.js`; real browser and mobile device saves were not run in this environment.
- Local Docker Web still downloads into memory for the legacy fallback; cloud Web uses the signed streaming browser download.
