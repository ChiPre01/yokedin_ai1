# Moving the renderer to Cloudflare Containers

Nothing here has been deployed. **Cloudflare Containers require the Workers
Paid plan**, and this document is preparation only: no account was created, no
service enabled, no cost incurred.

## What is already portable

The service was written so the cloud port changes infrastructure, not rendering
logic:

| Concern | Local implementation | Cloud replacement |
| --- | --- | --- |
| Job state | `app/store.py` (one SQLite table, one class) | Cloudflare **D1**, same methods |
| Uploaded audio / stills | `/data/assets/<owner>/<id>` | **R2** prefix `render-inputs/<uid>/<id>` |
| Finished video | `/data/jobs/<id>.mp4` | **R2** prefix `render-outputs/<uid>/<id>.mp4` |
| Queue | `queue.Queue` + worker threads | Durable Object/queue + Containers autoscaling, or a single container with the same in-process queue |
| Auth | `none` / shared token / Firebase JWT | **Firebase ID token** verification only |
| Retention | cleanup thread | R2 lifecycle rule + D1 delete job |

`app/renderer.py`, `app/compositor.py`, `app/character.py`, `app/subtitles.py`
and `app/schemas.py` are deployment-agnostic and should not need changes.

## Target architecture

```
Flutter app
  │  Firebase ID token (Authorization: Bearer <idToken>)
  ▼
Cloudflare Worker  (yokedin-render-api)
  ├─ verifies the ID token against Google's certs, derives uid from `sub`
  ├─ POST /v1/renders  → inserts a row in D1 (queued), wakes a Container
  ├─ GET  /v1/renders/:id → reads D1, returns ownership-checked status
  ├─ GET  /v1/renders/:id/file → streams from R2 only if uid owns the job
  └─ DELETE /v1 renders/:id → marks cancelled, Container stops FFmpeg
          │
          ▼
Cloudflare Container (this Python image)
  ├─ downloads inputs from R2 (no public URLs needed)
  ├─ renders with the existing FFmpeg pipeline
  ├─ uploads the MP4 to R2 render-outputs/<uid>/
  └─ writes completed/failed back to D1
```

Why a Worker in front: Containers are addressed per instance and can sleep;
D1 gives durable job state that survives a container restart, and the Worker is
where Firebase token verification and ownership checks belong. The browser
never receives a container address.

## What must change in this code

1. **`app/store.py`** — add `D1JobStore` with the same method signatures
   (`create`, `get`, `owned`, `update`, `stale_finished`, `delete`, `counts`).
   D1 is SQLite, so the SQL is nearly identical; use the REST API or a
   binding-aware wrapper.
2. **`app/assets.py`** — add an `R2AssetStore` implementing `save_upload`,
   `find`, `metadata`. Inputs arrive as `r2://` keys in the manifest rather
   than `assetId`, or keep the same ids and map them to keys.
3. **`app/renderer.py`** — replace the local output path with an R2 put at the
   end of `render()`. `probe()` still runs on the container's temp disk.
4. **`app/auth.py`** — keep `firebase` mode; delete `none` and `token` from the
   deployed build.
5. **Cleanup** — do not rely on the container's cleanup thread. R2 lifecycle
   rules delete `render-outputs/` after 24 h and `render-inputs/` after 48 h;
   a scheduled Worker deletes finished D1 rows.
6. **Concurrency** — start with `RENDER_MAX_CONCURRENCY=1` per container and
   cap total containers; FFmpeg is CPU-bound and a container has limited vCPU.
7. **Timeouts** — Cloudflare request limits do not apply to container work, but
   the Worker's polling calls must stay short: the existing design (submit,
   poll, download) already does that.

## Rights and billing considerations

- Workers Paid is required for Containers; usage is billed per vCPU-second,
  memory and egress.
- Rendering a 60 s 720p movie on CPU takes roughly the same CPU-seconds as it
  does locally; measure before choosing instance size.
- R2 has a free tier for storage and Class A/B operations; egress to the app is
  free on R2.
- Do not enable any of this until the local service has been evaluated.

## Not implemented on purpose

- No Cloudflare credentials, account ids, container classes or D1 schemas were
  created.
- The production Worker `yokedin-media-api`, the `yokedin-media` R2 bucket and
  the `ogaizi70.workers.dev` subdomain were not modified.
- Firebase Authentication and Firestore were not touched.

## Implemented cloud service (separate Worker)

The Cloudflare-native implementation lives in `cloudflare/render-api` as a
separate Worker named `yokedin-render-api`. It uses D1 for authoritative job
state, a separate R2 bucket for render inputs/manifests/outputs, Durable Object
container slots and gateways, and the existing Python/FFmpeg image. The
existing Docker renderer and `yokedin-media-api` Worker are unchanged.

See `cloudflare/render-api/README.md` for resource creation commands, secrets,
migrations, deploy/rollback steps and the Flutter `RENDER_BACKEND=cloud` switch.
