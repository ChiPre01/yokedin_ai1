# yokedin-media-api Worker

Cloudflare Worker for Yoked In's media API (R2) and Phase 2 AI endpoints
(Groq). Firebase Authentication remains the identity provider and Firestore
remains the database. The Worker verifies Firebase ID tokens and reads
`chats` / `groups` membership using the caller's token; it does not write to
Firestore.

The AI routes are additive. The existing media routes, R2 metadata, expiry
rules, and scheduled cleanup remain in `src/index.js`.

## Routes

| Route | Method | Authentication | Notes |
|---|---|---|---|
| `/health` | GET | None | Liveness probe |
| `/upload` | POST | Firebase ID token | R2 media upload |
| `/media/<key>` | GET / DELETE | Firebase ID token (`?authToken=` is allowed for GET only) | R2 media access |
| `/ai/summarize-chat` | POST | Firebase ID token | Caller must belong to the private chat or group |
| `/ai/generate-meeting-minutes` | POST | Firebase ID token | Caller must belong to the private chat or group |
| `/ai/smart-replies` | POST | Firebase ID token | Caller must belong to the private chat or group |
| `/ai/transcribe` | POST | Firebase ID token | Reads the caller's own recording from R2 and returns its transcript |
| `/zego/token` | POST | Firebase ID token | Short-lived ZEGO call token for browser (web) calling |

AI endpoints accept JSON only. Request bodies are limited to 64 KB. AI
endpoints do not write to Firestore. `/ai/transcribe` is the one AI route that
reads from `MEDIA_BUCKET`; it never writes to it and never deletes anything.

## Browser calling token

`POST /zego/token` returns a ZEGO Token04 for the verified Firebase UID, so the
web build can sign into ZEGO and join calls. The native app keeps using AppSign;
the Web SDK refuses AppSign and only accepts a token. See
`docs/WEB_CALLING.md` for the whole design.

```json
{
  "appId": 2026811334,
  "userId": "<verified Firebase UID>",
  "token": "04...",
  "expiresAt": 1764700000
}
```

`ZEGO_SERVER_SECRET` (32 characters) is a Worker **secret** and must never be
committed, logged or sent to a client:

```bash
npx wrangler secret put ZEGO_SERVER_SECRET --name yokedin-media-api
```

`ZEGO_APP_ID` is public and lives in `wrangler.jsonc`. Without the secret the
route returns `503 ZEGO_NOT_CONFIGURED` with an empty error code block:

```json
{ "error": { "code": "ZEGO_NOT_CONFIGURED", "message": "..." } }
```

The token is minted for the authenticated user only, carries login and publish
privileges but no room id (one browser session both receives invitations and
joins whichever room an invitation names), and expires after one hour by
default. `ZEGO_TOKEN_TTL_SECONDS` overrides the lifetime, clamped to 60 seconds
through 24 hours. Token minting is limited to 40 requests per minute per user
per isolate; unlike the AI limiter it never fails closed, because a broken
limiter must not stop calls.

## Call recording transcription

```json
{
  "mediaKey": "<uid>/<uuid>.mp4",
  "chunkIndex": 0,
  "conversationId": "...",
  "conversationType": "private",
  "language": "en"
}
```

`POST /ai/transcribe` requires a `mediaKey` that starts with the caller's own
UID, an existing object no larger than 25 MB with an `audio/*` content type,
and membership of the conversation. It sends the audio to Groq's
`/openai/v1/audio/transcriptions` endpoint with `whisper-large-v3` and
`verbose_json` (segment timestamps) and returns `text`, `segments` and
`durationSeconds`.

Groq accepts flac, mp3, mp4, mpeg, mpga, m4a, ogg, wav and webm. Raw ADTS
`.aac` is **not** accepted, which is why call recordings are captured as
audio-only MP4.

The Worker never deletes the audio. The Flutter client deletes each object
through the existing owner-checked `DELETE /media/<key>` route, and only after
every part is transcribed and the assembled transcript has been read back from
Firestore. The existing 72-hour `audio`/`voice` expiry and the */5 cleanup cron
remain the backstop for anything left behind.

`POST /ai/generate-meeting-minutes` also accepts `transcript` instead of
`rawContent`. A transcript may be up to 120,000 characters: above the 16,000
character prompt budget it is condensed section by section (max 10 sections,
3 at a time) before the minutes prompt runs, so long calls are summarised
instead of rejected or truncated.

## AI request bodies

```json
{
  "conversationId": "...",
  "conversationType": "private",
  "conversationTitle": "...",
  "messages": ["Alice: ..."]
}
```

`POST /ai/summarize-chat` accepts `conversationType` as `private` or `group`,
and `messages` must contain 1–30 message strings.

```json
{
  "conversationId": "...",
  "conversationType": "group",
  "conversationTitle": "...",
  "rawContent": "...",
  "participantNames": {"firebase-uid": "Name"},
  "durationSeconds": 300
}
```

`POST /ai/generate-meeting-minutes` requires either non-empty `rawContent` of
at most 16,000 characters, or a saved call `transcript` of at most 120,000
characters. `participantNames` and `durationSeconds` are optional.

```json
{
  "conversationId": "...",
  "conversationType": "private",
  "recentMessages": ["..."]
}
```

`POST /ai/smart-replies` accepts up to 10 recent message strings. An empty
`recentMessages` array returns an empty replies array without calling Groq.

## Authentication and authorization order

For each AI route, the Worker:

1. Verifies the Firebase ID token.
2. Reads and validates the JSON request body.
3. Validates the conversation ID and type.
4. Checks that the authenticated UID belongs to the specified chat or group.
5. Validates endpoint-specific message/notes fields.
6. Applies the per-user rate limit.
7. Calls Groq.

Invalid requests and users who are not members do not consume the AI request
limit. The rate-limit key is the verified Firebase UID (`user.sub`), never a
client-supplied UID.

## Responses and errors

Successful responses have HTTP `200` and contain `provider: "groq"`, the
model name, and the endpoint result (`summary`, `minute`, or `replies`).

AI errors use this shape:

```json
{
  "error": {
    "code": "RATE_LIMITED",
    "message": "...",
    "retryAfterSeconds": 60
  }
}
```

Expected error codes include `INVALID_REQUEST`, `FORBIDDEN`, `RATE_LIMITED`,
`AI_RATE_LIMITER_UNAVAILABLE`, `AI_NOT_CONFIGURED`, `BAD_AI_RESPONSE`,
`AI_SERVICE_UNAVAILABLE`, `AI_TIMEOUT`, `NOT_FOUND`, and `INTERNAL`.
Media routes retain their existing media error response format.

## Groq secret

`GROQ_API_KEY` is the only new provider secret. Configure it in the Cloudflare
Worker settings as a **Secret**:

- Cloudflare dashboard -> Workers & Pages -> `yokedin-media-api` ->
  Settings -> Variables and Secrets -> Add -> Secret.
- Or use `npx wrangler secret put GROQ_API_KEY --name yokedin-media-api`.

The Worker reads the secret from `env.GROQ_API_KEY`, sends it only in the
Groq request authorization header, and does not log or return it. If it is
missing, authorized AI requests return `503 AI_NOT_CONFIGURED`.

For local development, create `cloudflare/worker/.dev.vars` with:

```dotenv
GROQ_API_KEY=your_local_test_key
```

`.dev.vars` must remain local and must never be committed. Do not paste the key
into source code, `wrangler.jsonc`, README files, or chat messages.

## Per-user rate limiting

The policy in this source is **10 AI requests per minute per Firebase UID**.

- If `AI_RATE_LIMITER` is configured, the Cloudflare binding is authoritative.
  It must return an object with a boolean `success` field. `success: false`
  means the user reached the limit and receives `429 RATE_LIMITED`.
- If the binding is configured but missing its `limit` function, throws, or
  returns a malformed result, the Worker fails closed with
  `503 AI_RATE_LIMITER_UNAVAILABLE`. It does not silently switch to a weaker
  counter.
- If the binding is not configured, local/in-isolate fallback counting is used.
  This counter is separate in each Worker isolate, so it is **not a globally
  authoritative production quota**. Multiple isolates can allow more than
  10 requests per minute for the same UID.
- The `ratelimits` example in `wrangler.jsonc` is intentionally commented out.
  The example namespace value is a placeholder. Do not enable it until the
  account's plan support and a real namespace ID are confirmed.

Do not describe the in-isolate fallback as a global per-user limit. Before
relying on a strict production quota, configure and verify an authoritative
Cloudflare rate limiter or another shared counter.

## Cron and R2 deployment settings

The confirmed production cron schedule is `*/5 * * * *`. It is present in
`wrangler.jsonc` under `triggers.crons` and runs `cleanupExpiredMedia()` every
five minutes.

The R2 binding in `wrangler.jsonc` is `MEDIA_BUCKET` -> `yokedin-media`.
Before deploying, compare both settings with the live Cloudflare Worker
configuration. A deployment can replace live Worker configuration, so do not
remove the cron trigger or R2 binding.

The configuration does not declare a custom domain or route. Keep the existing
`workers.dev` hostname unless a custom domain is separately confirmed.

## Portrait image provider

`POST /ai/characters/image` has two interchangeable backends, chosen by the
`IMAGE_PROVIDER` Worker variable:

| `IMAGE_PROVIDER` | Backend | Needs |
|---|---|---|
| unset or `wavespeed` | WaveSpeedAI (paid, existing) | `IMAGE_API_KEY` (or `WAVESPEED_API_KEY`), `IMAGE_MODEL`, optional `IMAGE_EDIT_MODEL` / `IMAGE_API_BASE` / `MEDIA_SIGNING_KEY` |
| `flux` | Cloudflare Workers AI, `@cf/black-forest-labs/flux-2-klein-4b` | the `AI` binding only |

The request and response bodies are identical for both, so the Flutter app is
unaware of which one runs. Responses include a `provider` field.

The WaveSpeed code, secrets and settings are deliberately retained. Rolling
back is a single change: set `IMAGE_PROVIDER` back to `wavespeed` (or delete
the variable) and the previous path runs again, with no code change and no
redeploy of the app.

### Enabling FLUX

1. Cloudflare dashboard -> Workers & Pages -> `yokedin-media-api` ->
   Settings -> Bindings -> add a **Workers AI** binding named `AI`.
2. Settings -> Variables -> add `IMAGE_PROVIDER` with the value `flux`.
3. Deploy `src/index.js`. `GET /health` reports the build and the
   `flux-portraits` feature, so the live version is identifiable.

Do not delete `IMAGE_API_KEY`, `IMAGE_MODEL`, `IMAGE_EDIT_MODEL`,
`IMAGE_API_BASE` or `MEDIA_SIGNING_KEY` while FLUX is being evaluated: the
rollback path above still reads them.

### Reference pictures

The FLUX model rejects a reference image at or above 512 px on either side. The
app downscales new and previously uploaded references to 480 px; the stored
original is never modified, and the downscaled copy is uploaded next to it and
recorded in the character's `portraitReferenceKeys` field. The Worker also
checks the header of every reference it sends and returns
`REFERENCE_TOO_LARGE` with the picture's size when one is too big.

### Daily portrait cap

FLUX portraits consume the account's shared Workers AI allowance (10,000 free
neurons per day, roughly 100 neurons per 768x1024 portrait), so the FLUX path
enforces **10 portraits per user per day**. The counter is stored in
`ai_usage/{uid}` in the `imageDay` / `imagesToday` fields, separately from the
chat counter's `day` / `messagesToday` fields. Reaching the cap returns
`429 DAILY_LIMIT`, which the app already handles.

The cap is applied by the FLUX path only. The WaveSpeed rollback path keeps its
previous behaviour, so reverting the variable restores exactly the old quota
behaviour.

Firestore must allow the signed-in owner to read and write their own
`ai_usage/{uid}` document. If those rules are missing, the Worker logs the
failure and allows the request rather than blocking portraits, so the cap is
not enforced until the rules are deployed.

## Local development and checks

Run these commands from `cloudflare/worker/`:

```bash
node --check src/index.js
npx wrangler dev
```

Use plain `wrangler dev` for local testing. Do not use `--remote` for these
tests: local R2 objects should be stored in Wrangler's local state rather than
accessing the production bucket.

Important local-testing boundaries:

- R2 operations use local Wrangler storage.
- Firebase token verification and Firestore membership reads still contact
  the real Firebase project over HTTPS.
- Use test accounts and test conversations. The Worker does not write to
  Firestore.
- Add a local `.dev.vars` file as shown above for successful Groq requests.
- Do not use `wrangler dev --remote` unless you intentionally want requests to
  run against live Cloudflare resources.

## Manual test checklist

Use a valid Firebase ID token and the appropriate request bodies.

1. `GET /health` -> `200`.
2. Upload an image using `POST /upload` -> `201`; then retrieve and delete the
   returned key using the expected media API headers.
3. For a key that does not exist in the local R2 bucket, `GET /media/<key>`
   -> `404`. To test ownership protection, upload as user A, then try to
   `GET` or `DELETE` as user B; the expected result is `403` where the route's
   ownership/membership checks apply.
4. Call an AI endpoint without a Firebase token -> `401`.
5. Call an AI endpoint with a valid token but a conversation the user does not
   belong to -> `403 FORBIDDEN`.
6. Call `/ai/summarize-chat` as a member with a valid body and local Groq key
   -> `200`.
7. Call `/ai/generate-meeting-minutes` and `/ai/smart-replies` as a member with
   valid bodies and local Groq key -> `200`.
8. Call an authorized AI endpoint without `GROQ_API_KEY` -> `503
   AI_NOT_CONFIGURED`.
9. With the local in-isolate fallback active, send 11 valid AI requests for
   the same UID within one minute. The first 10 reach the provider stage; the
   11th should return `429 RATE_LIMITED`. Restart the local Worker before this
   test so earlier requests have not already consumed the counter.
9a. With `IMAGE_PROVIDER=flux` and the `AI` binding, generate a text-only
   portrait and then one from a reference photo. Both should return `200` with
   `provider: "flux"`. Send the same request 11 times in one day: the 11th
   returns `429 DAILY_LIMIT`. A reference of 512 px or larger returns
   `400 REFERENCE_TOO_LARGE` naming its size.
10. Test expired media by uploading an object with an expiry in the past in a
    controlled local test, then verify the GET response is `410`. Triggering
    scheduled cleanup can be tested separately; cleanup deletes expired
    objects from the local R2 state when running locally.
11. Upload media as user A, then attempt to delete that user's key using user
    B's token. Verify the expected ownership error response.

The rate-limit test requires a real member token and a real existing
conversation because authorization occurs before the limit is checked.
Successful AI tests also require a local Groq key. Tests that exercise
Firebase authorization require internet access to the Firebase project, even
when the Worker itself is running locally.

## Test coverage limitations

There is no automated Worker unit-test suite in this folder. The checklist
above is a manual smoke-test plan, not a claim that those tests have already
passed. The source has not been verified byte-for-byte against the currently
deployed dashboard Worker. Do not deploy until the local review and the live
Cloudflare configuration have both been checked.