# Calling on Android, iOS and the Web

Yoked In has one calling system. The phones run ZEGO's native Call Kit; the
browser runs ZEGO's **Web** Call Kit against the same ZEGO project, the same
user ids and the same invitation channel (ZIM). That is what makes these
combinations work in both directions:

| Caller | Callee | Path |
|---|---|---|
| Android / iOS | Android / iOS | Native Call Kit (unchanged) |
| Android / iOS | Web | ZIM invitation → browser accepts → same ZEGO room |
| Web | Android / iOS | ZIM invitation → phone rings natively, incl. offline push |
| Web | Web | ZIM invitation → both join the same ZEGO room |

Private and group calls, voice and video, all use the same room id the phones
already use, and the caller's `customData` still carries the chat or group id,
so recordings started on a phone continue to link to the right minutes.

## Why the browser could not call before

Three separate blockers, all fixed by this implementation:

1. **The Flutter Call Kit packages are native-only.** `zego_uikit_prebuilt_call`
   and `zego_uikit` have no web implementation, so
   `ZegoUIKitPrebuiltCallInvitationService().init(...)` could not work in a
   browser at all. `lib/main.dart` now skips it on web and signs the browser in
   through the web bridge instead.
2. **The web engine refuses AppSign.** `zego_express_engine` on web throws
   `zego_rtc_engine for web doesn't support appSign`. Web only accepts a
   short-lived token, so the server mints one.
3. **The web call page and invitation UI did not exist** in the app. The browser
   now uses ZEGO's prebuilt web Call Kit, mounted above the Flutter canvas.

## How it fits together

```
Flutter (web)                JavaScript                        Server
  WebCallController   →   yokedInCalls.signIn()   →   POST /zego/token
  (lib/calls/web)         (web/zego_call_bridge.js)     (Cloudflare Worker)
                                ↓                            ↓
                          ZegoUIKitPrebuilt            Token04 + ZIM auth
                          + ZIM invitations             (ServerSecret)
                                ↓
                          ZEGO room ←→ phones
```

- `lib/calls/web/web_call_controller.dart` keeps the browser signed in as the
  Firebase user, refreshes the ZEGO session every 45 minutes (never during a
  call), and starts calls.
- `lib/calls/web/web_call_bridge_web.dart` is the `dart:js_interop` layer. On
  Android/iOS the stub is compiled instead, so no JavaScript is involved there.
- `web/zego_call_bridge.js` wraps `ZegoUIKitPrebuilt` + `ZIM` and turns ZEGO
  callbacks into JSON replies for Dart.
- `cloudflare/worker/src/zego_token.js` mints Token04 with WebCrypto. The
  `ServerSecret` is read from `env.ZEGO_SERVER_SECRET`, used as the AES key, and
  never logged or returned.
- `web/index.html` loads ZIM and the Call Kit before the bridge. Without those
  scripts the bridge reports a clear "calling library could not be loaded"
  message instead of a dead button.

The token carries login and publish privileges but **no room id**, because the
browser uses one session both to receive invitations and to join whichever room
an accepted invitation names. Access is decided by the invitation, so tokens are
kept short-lived (one hour by default, `ZEGO_TOKEN_TTL_SECONDS` to change it,
capped at 24 hours).

## Required server configuration

Only one secret, and it must never be committed or pasted into chat:

```bash
cd cloudflare/worker
npx wrangler secret put ZEGO_SERVER_SECRET --name yokedin-media-api
```

`ZEGO_APP_ID` is public and already in `wrangler.jsonc` (`2026811334`, the same
AppID the phones use).

Until the secret is set, `/zego/token` returns
`503 ZEGO_NOT_CONFIGURED` and the browser shows "Browser calling is not
configured on the server yet." Phone calling is unaffected.

The Worker reads the Firebase ID token, so a browser can only mint a token for
the account that is signed in, and mints are rate limited per user (40/minute
per isolate, not fail-closed: a limiter problem must not stop calls).

## Requirements in the browser

- **HTTPS** (or `localhost`/`127.0.0.1`). ZEGO's web SDK and `getUserMedia`
  refuse plain HTTP on any other host.
- Microphone permission for voice calls, microphone + camera for video.
- Notification permission, asked the first time a call button is pressed.
- The tab must have loaded the app once. The page pulls ZIM and the Call Kit
  from `unpkg.com`, so a network that blocks that CDN breaks browser calling
  only (the app itself still works).

## Incoming calls: what each browser state can do

This is the part that differs from phones, and it is a browser platform
limit, not something the app can work around.

| Browser state | Invitation arrives? | User is alerted? | Can answer? |
|---|---|---|---|
| Tab visible | Yes | ZEGO's ring page fills the screen, plus the ringtone | Yes |
| Tab in background (still open) | Yes, ZIM stays connected | System notification with the caller's name (needs permission) and the ringtone | Yes: click the notification, then answer in the tab |
| Window minimised | Yes | System notification + ringtone | Yes |
| Tab closed | **No** | **No** | **No** |
| Browser closed | **No** | **No** | **No** |
| Phone asleep / locked | Yes, via ZPNs push | Native incoming-call screen | Yes |

What this means in practice:

- A browser can receive calls as long as the page is **open**, even when it is
  not the active tab. Background tabs are throttled for timers but the ZIM
  connection stays alive, so invitations still arrive.
- A closed tab or closed browser **cannot** receive a call. Browsers give a web
  page no way to keep a socket alive after it is closed. The only general
  solution is Web Push from a service worker, which ZEGO's web Call Kit does not
  provide for call invitations; a caller therefore sees the invitation time out
  after 60 seconds, and the callee sees the missed call in the chat's call
  history once they open the app.
- Rule of thumb for users: keep Yoked In open in a tab if you want to receive
  browser calls, or stay on the phone app.
- Voice/video in a **background** tab keeps working, but some browsers mute or
  throttle a backgrounded tab's rendering; audio continues.
- Mobile browsers (Chrome/Safari on a phone) suspend background tabs
  aggressively, often within a minute. Treat phone browsers as
  "call while the tab is in front" only.
- The browser renews its ZEGO session every 45 minutes, and skips a renewal
  while a call is running (renewing restarts the session, which would drop the
  call). A tab left open for many hours should be reloaded if invitations stop
  arriving.

## Recording, transcription and meeting minutes

The AI listener records each participant's **own** microphone through the native
ZEGO SDK on Android and iOS, rotates the audio into parts, uploads them, and
transcribes them into the shared meeting. That workflow is unchanged, and it
keeps working when the other participants are on the web.

On web the AI listener button reports that recording is not available on this
device, because there is no native captured-data recording path in a browser.
A browser participant can still:

- join any voice/video call,
- see "recording started / stopped" notices for the shared meeting,
- open the minutes and transcript afterwards.

If browser-side capture is required later, it needs a separate `MediaRecorder`
path (Opus/WebM) feeding the existing upload + transcription pipeline; it is not
part of this implementation.

## Testing a real call

1. Set the secret: `npx wrangler secret put ZEGO_SERVER_SECRET`.
2. Deploy the Worker (`npx wrangler deploy` from `cloudflare/worker`).
3. `flutter run -d chrome --web-port 5000` (or `flutter build web` and serve the
   build over `https`/localhost).
4. Sign in on the phone as user A and in the browser as user B.
5. Call each way, voice and video, private and group, including:
   - browser tab in the background while a phone calls it,
   - the phone app backgrounded while the browser calls it,
   - declining, cancelling, and letting an invitation time out.

Check the Worker logs for `ZEGO_NOT_CONFIGURED` or `ZEGO token generation
failed` when a call cannot start; neither is expected once the secret is set.
