# Yoked In render service

A separate, local video renderer for AI Movie Studio. It takes a versioned JSON
**render manifest** from the Flutter app, draws every frame of the movie
(backgrounds, camera moves, transitions, animated character portraits,
subtitles) and encodes an H.264/AAC MP4 with FFmpeg, then hands the file back.

It exists because rendering on a phone is slow, hot and battery-hungry. Both
studios use it:

* **Movie Studio** - the scenes/characters/dialogue manifest (`schemaVersion:
  1`). The on-device renderer crashed or overheated too many phones, so the
  option was removed from the export screen.
* **Yoked In Studio** (the timeline editor) - a `kind: "studio"` manifest: the
  project's tracks and clips plus the uploaded media. The container paints the
  frames with the same geometry as `StudioFrameRenderer` and encodes the MP4.
  The phone only mixes the audio (cheap) and saves the finished file.

There is **no Node.js** anywhere in this image. It is Python 3.12 + FastAPI +
FFmpeg + Pillow.

---

## 1. Requirements

- Docker Desktop for Windows, installed and **running**.
- Nothing else. FFmpeg and the fonts are inside the image.

Check Docker is running:

```powershell
docker info --format "{{.ServerVersion}}"
```

If that prints a version, you are ready. If it prints a connection error, open
Docker Desktop from the Start menu and wait for "Engine running".

---

## 2. Start, stop and restart

All commands run from the project folder. In PowerShell:

```powershell
cd C:\Users\USER\Desktop\yoked_in\rendering
```

**First start (or after changing Python code):**

```powershell
docker compose up -d --build
```

**Everyday start:**

```powershell
docker compose up -d
```

**Check it is alive:**

```powershell
curl.exe http://127.0.0.1:8080/health
```

You should see JSON with `"status":"ok"`, the FFmpeg version, queue depth and
free disk space.

**Watch the logs while rendering:**

```powershell
docker compose logs -f
```

Press `Ctrl+C` to stop watching (the container keeps running).

**Stop the service:**

```powershell
docker compose down
```

Rendered videos and uploaded audio live in a Docker volume (`render-data`), so
stopping and restarting does not lose data. `docker compose down -v` **does**
delete that volume - use it only when you want to wipe everything.

**Restart after pulling changes:**

```powershell
docker compose up -d --build --force-recreate
```

**Open a shell inside the container:**

```powershell
docker compose exec renderer bash
```

---

## 3. How the app uses it

In Movie Studio, open a movie's **Export** screen. The render service is the
only target; there is no on-device option any more. Then:

1. The app builds the voices on the device, exactly as the device renderer does.
2. It downloads every scene picture and character portrait with the signed-in
   user's Firebase token and uploads them as assets (`POST /v1/assets`). The
   media Worker only answers an authenticated owner, so the service could never
   fetch those R2 URLs itself - it received `401` for every picture.
3. It uploads the mixed dialogue WAV the same way (also `POST /v1/assets`).
4. It submits the manifest (`POST /v1/renders`), which references the uploaded
   pictures and audio by asset id, and polls the job.
5. Progress, the current phase and the frame count appear on the export screen.
   **Cancel export** deletes the job on the server too.
6. When the job finishes, the MP4 is downloaded, checked (size, MP4 header) and
   saved through the normal Movie Studio delivery path: `Movies/Yoked In` on
   Android, Photos on iOS, a browser download on the web.

On Android the file lands in the `Movies/Yoked In` album, which Google Photos
lists under **Library -> On this device -> Movies**, not on the main timeline.

If the service is not running, the export fails with a clear message naming the
address it tried and the two usual causes: the container is down, or a phone is
pointing at `127.0.0.1`.

### Yoked In Studio

In the Studio editor open **Export**. *Render in Docker* is on by default; the
address field underneath is the same setting Movie Studio uses.

1. The app mixes the timeline's audio on the device with `StudioAudioEngine`
   (the same mixer the preview uses) and uploads the WAV.
2. It uploads every picture and video clip a visible track references
   (`POST /v1/assets`). Audio clips are not uploaded: they are already inside
   the mix.
3. It submits the project (`POST /v1/renders`, `kind: "studio"`) and polls.
4. On completion the MP4 is downloaded and saved through the normal Studio
   delivery path: the gallery album on phones, a download in a browser.

Turning *Render in Docker* off exports on the device again. That mode is kept
as an explicit opt-out; it is the one that can crash or overheat a phone.

### Address to use

| Client | Address |
| --- | --- |
| Chrome on the same computer | `http://127.0.0.1:8080` |
| Android emulator | `http://10.0.2.2:8080` |
| Android phone / iPhone on the same Wi-Fi | `http://<your-computer-LAN-IP>:8080` |

Find the computer's address:

```powershell
ipconfig
```

Read **IPv4 Address** under your Wi-Fi adapter, for example `192.168.0.5`. Enter
`http://192.168.0.5:8080` in the export screen; the app remembers it on that
device.

### Why the phone cannot use 127.0.0.1

`127.0.0.1` always means "this device". On a phone that is the phone itself,
where no service is running. The phone must use the computer's LAN address.

### Letting the phone reach the service

The container is published on **every** interface (`8080:8080`), because a phone
cannot reach `127.0.0.1` on another machine. Three things must all be true:

1. The container is running:

   ```powershell
   docker compose up -d
   ```

2. Windows Firewall allows the port (PowerShell **as Administrator**, once):

   ```powershell
   New-NetFirewallRule -DisplayName "Yoked In renderer" -Direction Inbound `
     -Protocol TCP -LocalPort 8080 -Action Allow -Profile Private
   ```

3. The phone and the computer are on the same Wi-Fi, and the export screen uses
   the computer's address, not `127.0.0.1`.

> Publishing on all interfaces exposes the renderer to your local network. Only
> do it on a trusted home network, and set `RENDER_AUTH_MODE=token` (see section
> 7) if other people share it. To go back to loopback only, change the port line
> to `"127.0.0.1:8080:8080"`.

### Android cleartext HTTP

Android 9+ blocks plain HTTP by default. This project enables
`android:usesCleartextTraffic="true"` in the **debug** manifest only, so a debug
build can talk to `http://192.168.x.x:8080`. Release builds keep the platform
default and require HTTPS.

### iOS

`Info.plist` sets `NSAppTransportSecurity → NSAllowsLocalNetworking = true`,
which permits local-network HTTP without weakening HTTPS enforcement for the
internet. iOS builds and runtime testing cannot be done on Windows; this is a
configuration-only change.

---

## 4. HTTP API

| Method | Path | Purpose |
| --- | --- | --- |
| `GET` | `/health` | Liveness, FFmpeg version, queue, disk |
| `POST` | `/v1/assets` | Upload audio (multipart `file`) → `assetId` |
| `GET` | `/v1/assets/{id}` | Fetch an owned upload |
| `POST` | `/v1/renders` | Submit a manifest → `202` with a queued job |
| `GET` | `/v1/renders` | The caller's recent jobs |
| `GET` | `/v1/renders/{id}` | Status, phase, progress, frames, errors |
| `DELETE` | `/v1/renders/{id}` | Cancel (queued or running) |
| `GET` | `/v1/renders/{id}/file` | Download the finished MP4 |

Interactive API docs: <http://127.0.0.1:8080/docs>

Job states: `queued → downloading → rendering → finalizing → completed`, plus
`failed` and `cancelled`. Rendering never happens inside a request.

`POST /v1/renders` accepts two manifest kinds and one queue serves both:

| Kind | Body | Compositor |
| --- | --- | --- |
| Movie Studio | `schemaVersion: 1`, `scenes[]` | `app/compositor.py` |
| Yoked In Studio | `kind: "studio"`, `tracks[]` | `app/studio.py` |

See section 9 for how closely the Studio port tracks the Dart renderer.

Try a render from PowerShell without the app:

```powershell
cd C:\Users\USER\Desktop\yoked_in\rendering
docker compose exec renderer python -m tools.make_test_movie --out /data/output/demo
docker compose cp renderer:/data/output/demo/manifest.json .\manifest.json
curl.exe -X POST http://127.0.0.1:8080/v1/renders `
  -H "Content-Type: application/json" -H "X-Render-Owner: test-owner" `
  --data-binary "@manifest.json"
```

The response is the queued job JSON. Poll it with
`curl.exe http://127.0.0.1:8080/v1/renders/<id> -H "X-Render-Owner: test-owner"`,
and download with `-o movie.mp4` when `status` is `completed`.

---

## 5. Tests

```powershell
cd C:\Users\USER\Desktop\yoked_in\rendering
docker compose exec renderer python -m pytest -q
```

What the suite covers:

- **Schema** - unknown fields, sizes, frame rates, durations, dialogue past the
  end of a scene, http/file URLs, duplicate scene indexes, 10-minute cap.
- **SSRF** - loopback, private, link-local and metadata addresses are refused;
  only https on 443/8443 is fetched.
- **Uploads** - content sniffing, owner isolation, refused file types.
- **Animation maths** - camera, profiles, emotions, gestures, mouth envelope and
  pose sampling pinned to the Dart values.
- **Compositing** - characters move, are present, still backgrounds cache
  without sharing mutable images, dissolve uses the previous scene.
- **End to end** - the five-scene test movie is rendered, then inspected with
  FFprobe (480x270, 24 fps, 24.2 s, H.264 + AAC) and by extracting frames
  (every scene present and distinct, fade from black, slide offset, subtitles
  burned in, missing asset fallback, cancellation, vertical 30 fps output).
- **API** - round trip, ownership, 409 before completion, cancellation, three
  queued jobs completing, cleanup.

Run only the fast unit tests:

```powershell
docker compose exec renderer python -m pytest -q -m "not slow"
```

---

## 6. Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| "could not be reached at ..." | Container not running, or wrong address | `docker compose ps`, then `docker compose up -d` |
| Works in Chrome, fails on phone | Phone used 127.0.0.1 | Enter the computer's LAN IP |
| Phone still fails after that | Firewall, or a different Wi-Fi network | Section 3: add the firewall rule and check both devices are on the same network |
| `Bind for 0.0.0.0:8080 failed` | Another program uses 8080 | Change the host port, e.g. `"127.0.0.1:8081:8080"`, and enter :8081 |
| Render fails with "manifest ... invalid" | An unsupported value (e.g. odd width) | Report the message; the app should send a supported profile |
| Render fails with "picture could not be used" | R2 URL not public / expired | Check the scene has a picture and the URL opens in Chrome |
| Job stuck in `queued` | Both worker slots busy | Wait, or raise `RENDER_MAX_CONCURRENCY` (2 is sensible) |
| Slow renders | Normal on CPU-only Docker | Use a smaller quality profile; 2 concurrent jobs share the CPU |
| Container exits after `apt` error | No internet during build | Reconnect and `docker compose build --no-cache` |

Logs for a specific failed job are kept only while it runs. The failure message
in the job (`GET /v1/renders/{id}`) contains the tail of FFmpeg's output.

---

## 7. Configuration

`docker-compose.yml` reads these Windows environment variables (all optional):

| Variable | Default | Meaning |
| --- | --- | --- |
| `RENDER_AUTH_MODE` | `none` | `none`, `token` or `firebase` |
| `RENDER_API_TOKEN` | empty | Shared bearer token for `token` mode |
| `RENDER_FIREBASE_PROJECT_ID` | empty | Project id for `firebase` mode |
| `RENDER_MAX_CONCURRENCY` | `2` | Simultaneous FFmpeg processes |
| `RENDER_MAX_QUEUE` | `50` | Queued jobs before `429` |
| `RENDER_JOB_RETENTION_HOURS` | `24` | How long finished jobs and files stay |
| `RENDER_ASSET_RETENTION_HOURS` | `24` | How long uploads stay |
| `RENDER_MAX_UPLOAD_MB` | `64` | Upload cap |
| `RENDER_MAX_DOWNLOAD_MB` | `32` | Remote asset cap |
| `RENDER_MAX_SECONDS` | `1800` | Hard limit per render |
| `RENDER_CORS_ORIGINS` | `*` | Comma-separated browser origins |
| `RENDER_ALLOWED_ASSET_HOSTS` | empty | Optional host allowlist for asset URLs |

To use token auth locally, set it before starting:

```powershell
$env:RENDER_AUTH_MODE = "token"
$env:RENDER_API_TOKEN = "a-long-random-local-token"
docker compose up -d
```

and launch the app with the same token:

```powershell
flutter run -d chrome --dart-define=RENDER_API_TOKEN=a-long-random-local-token
```

Token mode still trusts the `X-Render-Owner` header, so it is a
local-development mode, not multi-tenant security. `firebase` mode takes the
owner from a verified ID token and ignores the header.

---

## 8. Architecture

```
Flutter export screen
  ├─ MovieVoiceBuilder        (existing) → one mixed dialogue WAV
  ├─ MovieRenderManifest      → schemaVersion 1 JSON
  ├─ RenderServiceClient      → upload, submit, poll, cancel, download
  └─ MovieDelivery            (existing) → gallery / Photos / download

Docker container
  app/main.py       FastAPI routes, CORS, size limits
  app/auth.py       none | shared token | Firebase ID token (RS256)
  app/schemas.py    strict pydantic manifest v1
  app/assets.py     sniffing uploads + https-only, SSRF-guarded downloads
  app/store.py      SQLite job table (swap for D1)
  app/jobs.py       bounded queue + worker pool + cancel + cleanup
  app/renderer.py   asset prep, FFmpeg args, audio graph, progress, ffprobe
  app/compositor.py background + camera + transitions + character painting
  app/character.py  procedural animation ported from the Dart renderer
  app/subtitles.py  ASS subtitles (libass burn-in)
```

### Why the picture matches the phone

The compositor is a port of `MovieScenePainter` / `MovieFrameRenderer`:
same cover fit, same six camera moves, same 550 ms blend inside the incoming
scene (so the movie's duration never changes), same slots, depth, scale,
emotion posture, gesture envelopes, breathing/sway phases, mouth shading and
vignette. `app/character.py` holds the coefficients and the test suite pins them.

### What the server does differently

| Feature | Server behaviour |
| --- | --- |
| Text/subtitles | Drawn by libass from an ASS file with the same font size, margins, dark band and speaker name. Rounded corners on the band are not possible in ASS. |
| Slide transition | New scene slides in over black, like the app, but the outgoing scene is not re-drawn (the app also shows black there). |
| Fade | The incoming scene fades up from black, matching the app's black overlay. |
| Music / narration | Fully mixed and ducked on the server. The current editor has no music/narration tracks, so the app sends empty values; the API supports them and the five-scene test uses them. |
| Dialogue audio | One pre-mixed track from `MovieVoiceBuilder`, so timings are the app's own. Per-line audio is also supported by the API. |
| Encoding | H.264 (libx264) + AAC 192 kb/s, `+faststart`, yuv420p. |

### Security

- Uploads are size-capped, content-sniffed and stored per owner.
- A job may only reference assets its owner uploaded (checked at submit).
- Jobs and files are owner-scoped; there is no public download route.
- Remote assets must be https on 443/8443 and must not resolve to a private,
  loopback, link-local or metadata address. Redirects are re-validated.
- Secrets are never logged. The API never echoes a token.
- The service binds to loopback by default.

### Data and cleanup

A background thread deletes finished jobs, their MP4s and old uploads after the
retention window (24 h by default). Job state is one SQLite table
(`/data/renders.sqlite3`) with the original manifest kept for retries.

---

## 9. What is not done

- **Yoked In Studio renders here now, ported rather than compiled.**
  `app/studio.py` is a Python port of `StudioFrameRenderer`: tracks and clips,
  frame rectangles, cover-fit with crop, position/scale/rotation/flip
  keyframes, all 13 transitions, masks, text with its eight animations, shapes
  and emoji, the 15 effects, and the same colour-grade/LUT matrices. The Dart
  renderer still exists for the preview and for the explicit on-device opt-out.
- **Differences that come from the port itself.** Text wrapping and
  letter-spacing use Pillow's metrics, not Flutter's, so a line can break a few
  pixels earlier; the ASS-style rounded subtitle band and Flutter's
  `softLight` blend for relight are approximated. Everything geometric
  (`studioColorMatrix`, easing, star/heart paths) is copied value for value and
  pinned by `tests/test_studio.py`.
- **Audio is still mixed on the device.** That is deliberate: it needs the
  project's source files, it is cheap PCM work, and it keeps ducking/fades
  identical to the preview. Only the expensive part (canvas frames + H.264/AAC
  encoding) moved into the container.
- **Video clips are decoded once per used range.** `ffmpeg` extracts the
  trimmed range of each video clip to JPEG frames at `fps * speed`, which the
  compositor then samples. A very long, fast-speed clip is capped at 12,000
  extracted frames, which slightly reduces its sampling rate rather than
  filling the disk.
- Nothing was deployed to Cloudflare and no paid service was enabled.
- Cloudflare Containers require the Workers **Paid** plan; see `CLOUDFLARE.md`
  for the exact architecture, what is already modular, and what remains.
- iOS builds and runtime testing need macOS/Xcode and were not performed.
- A physical Android device was not attached, so the new-project crash fix was
  verified by an automated widget test and analysis, not by hand on the phone.
