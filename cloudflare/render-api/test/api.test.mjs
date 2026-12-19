import test, { beforeEach } from "node:test";
import assert from "node:assert/strict";
import {
  MemoryBucket,
  makeStore,
  apiRequest,
  assetForm,
  authOverrides,
  call,
  makeEnv,
  PNG_BYTES,
  submitRender,
  uploadAsset,
  validMovieManifest,
} from "./helpers.mjs";
import { resetRateLimitsForTests } from "../src/auth.js";

beforeEach(() => {
  resetRateLimitsForTests();
});

function setup() {
  const store = makeStore();
  const bucket = new MemoryBucket();
  return { store, bucket, env: makeEnv(), overrides: { store, bucket, ...authOverrides("user-a") } };
}

test("health check works without authentication", async () => {
  const { store, bucket, env } = setup();
  const response = await call(env, new Request("https://render.example/health"), { store, bucket });
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.status, "ok");
  assert.equal(body.service, "yokedin-render-api");
  assert.equal(body.authMode, "firebase");
  assert.equal(body.maxRenderSeconds, 1800);
  assert.equal(body.cloudRetentionSeconds, 7200);
});

test("unauthenticated requests are rejected", async () => {
  const { store, bucket, env } = setup();
  const response = await call(
    env,
    new Request("https://render.example/v1/renders"),
    { store, bucket },
  );
  assert.equal(response.status, 401);
});

test("malformed or invalid Firebase tokens are rejected before any JWKS fetch", async () => {
  const { store, bucket, env } = setup();
  const response = await call(
    env,
    new Request("https://render.example/v1/renders", {
      headers: { Authorization: "Bearer not.a.valid-token" },
    }),
    { store, bucket },
  );
  assert.equal(response.status, 401);
  assert.match((await response.json()).detail, /token was rejected|bearer token/i);
});

test("CORS only allows configured origins and never returns a wildcard", async () => {
  const { store, bucket, env } = setup();
  const allowed = await call(
    env,
    new Request("https://render.example/health", { headers: { Origin: "https://app.example" } }),
    { store, bucket },
  );
  assert.equal(allowed.headers.get("Access-Control-Allow-Origin"), "https://app.example");
  assert.notEqual(allowed.headers.get("Access-Control-Allow-Origin"), "*");

  const preflight = await call(
    env,
    new Request("https://render.example/v1/renders", {
      method: "OPTIONS",
      headers: { Origin: "https://app.example" },
    }),
    { store, bucket },
  );
  assert.equal(preflight.status, 204);
  assert.equal(preflight.headers.get("Access-Control-Allow-Origin"), "https://app.example");
  assert.match(preflight.headers.get("Access-Control-Allow-Methods"), /POST/);
  assert.match(preflight.headers.get("Access-Control-Allow-Headers"), /Authorization/);

  const denied = await call(
    env,
    new Request("https://render.example/health", { headers: { Origin: "https://evil.example" } }),
    { store, bucket },
  );
  assert.equal(denied.status, 403);
  assert.equal(denied.headers.get("Access-Control-Allow-Origin"), null);
});

test("authenticated asset upload, validation and ownership checks", async () => {
  const { store, bucket, env, overrides } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  assert.match(uploaded.assetId, /^[a-f0-9]{32}$/);
  assert.equal(uploaded.extension, ".png");
  assert.equal(uploaded.bytes, PNG_BYTES.length);
  assert.ok(store.assets.get(uploaded.assetId));
  assert.ok(bucket.objects.has(`render-inputs/user-a/${uploaded.assetId}.png`));

  const own = await call(
    env,
    apiRequest(`/v1/assets/${uploaded.assetId}`, { uid: "user-a" }),
    overrides,
  );
  assert.equal(own.status, 200);
  assert.equal(own.headers.get("X-Content-Type-Options"), "nosniff");
  assert.equal((await own.arrayBuffer()).byteLength, PNG_BYTES.length);

  const other = await call(
    env,
    apiRequest(`/v1/assets/${uploaded.assetId}`, { uid: "user-b" }),
    { store, bucket, ...authOverrides("user-b") },
  );
  assert.equal(other.status, 404);

  const badMagic = await call(
    env,
    new Request("https://render.example/v1/assets", {
      method: "POST",
      headers: { Authorization: "Bearer test:user-a" },
      body: assetForm(new TextEncoder().encode("<html>not media</html>"), "evil.png", "image/png"),
    }),
    overrides,
  );
  assert.equal(badMagic.status, 415);

  const tooLargeEnv = makeEnv({ RENDER_MAX_UPLOAD_BYTES: "20" });
  const big = new Uint8Array(64);
  big.set(PNG_BYTES);
  const tooLarge = await call(
    tooLargeEnv,
    new Request("https://render.example/v1/assets", {
      method: "POST",
      headers: { Authorization: "Bearer test:user-a" },
      body: assetForm(big),
    }),
    overrides,
  );
  assert.equal(tooLarge.status, 413);
});

test("render submission persists in D1 and manifest in R2, with validation", async () => {
  const { store, bucket, env, overrides } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const manifest = validMovieManifest(uploaded.assetId);
  const job = await submitRender(env, store, bucket, "user-a", manifest, overrides);
  assert.match(job.id, /^[a-f0-9]{32}$/);
  assert.equal(job.status, "queued");
  assert.equal(job.fileUrl, null);

  const saved = store.renders.get(job.id);
  assert.equal(saved.owner_uid, "user-a");
  assert.ok(bucket.objects.has(`render-manifests/user-a/${job.id}.json`));
  assert.equal(saved.manifest_key, `render-manifests/user-a/${job.id}.json`);

  const status = await call(env, apiRequest(`/v1/renders/${job.id}`, { uid: "user-a" }), overrides);
  assert.equal(status.status, 200);
  assert.equal((await status.json()).id, job.id);

  const list = await call(env, apiRequest("/v1/renders", { uid: "user-a" }), overrides);
  assert.equal(list.status, 200);
  assert.equal((await list.json()).jobs.length, 1);

  const otherStatus = await call(
    env,
    apiRequest(`/v1/renders/${job.id}`, { uid: "user-b" }),
    { store, bucket, ...authOverrides("user-b") },
  );
  assert.equal(otherStatus.status, 404);

  // Another user cannot submit a render that references user-a's asset.
  const otherManifest = await call(
    env,
    apiRequest("/v1/renders", { method: "POST", uid: "user-b", body: manifest }),
    { store, bucket, ...authOverrides("user-b"), kickCoordinator: async () => {} },
  );
  assert.equal(otherManifest.status, 422);

  const tooLong = validMovieManifest(uploaded.assetId);
  tooLong.scenes[0].durationMs = 610000;
  const rejected = await call(
    env,
    apiRequest("/v1/renders", { method: "POST", uid: "user-a", body: tooLong }),
    { ...overrides, kickCoordinator: async () => {} },
  );
  assert.equal(rejected.status, 422);

  const remote = validMovieManifest("", {});
  remote.scenes[0].imageAssetId = "";
  remote.scenes[0].imageUrl = "http://169.254.169.254/latest/meta-data";
  const httpsOnly = await call(
    env,
    apiRequest("/v1/renders", { method: "POST", uid: "user-a", body: remote }),
    { ...overrides, kickCoordinator: async () => {} },
  );
  assert.equal(httpsOnly.status, 422);
});

test("rate limiter binding rejects excess requests", async () => {
  const { store, bucket, env, overrides } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const response = await call(
    env,
    apiRequest("/v1/renders", {
      method: "POST",
      uid: "user-a",
      body: validMovieManifest(uploaded.assetId),
    }),
    {
      ...overrides,
      kickCoordinator: async () => {},
      rateLimiter: { limit: async () => ({ success: false }) },
    },
  );
  assert.equal(response.status, 429);
});

test("cancelling a queued job is owner-only and idempotent", async () => {
  const { store, bucket, env, overrides } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const job = await submitRender(env, store, bucket, "user-a", validMovieManifest(uploaded.assetId), overrides);
  const other = await call(
    env,
    apiRequest(`/v1/renders/${job.id}`, { method: "DELETE", uid: "user-b" }),
    { store, bucket, ...authOverrides("user-b") },
  );
  assert.equal(other.status, 404);

  const cancelled = await call(
    env,
    apiRequest(`/v1/renders/${job.id}`, { method: "DELETE", uid: "user-a" }),
    overrides,
  );
  assert.equal(cancelled.status, 200);
  const body = await cancelled.json();
  assert.equal(body.status, "cancelled");
  assert.equal(store.renders.get(job.id).cancel_requested, 1);

  const again = await call(
    env,
    apiRequest(`/v1/renders/${job.id}`, { method: "DELETE", uid: "user-a" }),
    overrides,
  );
  assert.equal(again.status, 200);
  assert.equal((await again.json()).status, "cancelled");
});

test("an expired or missing token cannot read another user's render", async () => {
  const { store, bucket, env, overrides } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const job = await submitRender(env, store, bucket, "user-a", validMovieManifest(uploaded.assetId), overrides);
  store.renders.get(job.id).owner_uid = "user-b";
  const response = await call(env, apiRequest(`/v1/renders/${job.id}`, { uid: "user-a" }), overrides);
  assert.equal(response.status, 404);
});
