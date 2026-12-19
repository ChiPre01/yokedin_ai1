import test, { beforeEach } from "node:test";
import assert from "node:assert/strict";
import {
  MemoryBucket,
  makeStore,
  apiRequest,
  authOverrides,
  call,
  completeRenderThroughGateways,
  makeEnv,
  mp4Bytes,
  slotEnv,
  submitRender,
  uploadAsset,
  validMovieManifest,
} from "./helpers.mjs";
import {
  handleD1Gateway,
  handleR2Gateway,
  runMaintenance,
  runTick,
  watchdogStaleJobs,
} from "../src/core.js";
import { resetRateLimitsForTests } from "../src/auth.js";

beforeEach(() => {
  resetRateLimitsForTests();
});

const SLOT = "slot-0";
const TOKEN = "slot-token-1234567890";

function setup() {
  const store = makeStore();
  const bucket = new MemoryBucket();
  const env = makeEnv();
  const overrides = { store, bucket, ...authOverrides("user-a"), kickCoordinator: async () => {} };
  const nowRef = { value: 1_800_000_000_000 };
  return { store, bucket, env, overrides, nowRef };
}

function depsFor(store, bucket, nowRef) {
  return { store, bucket, now: () => nowRef.value };
}

function d1Gateway(store, bucket, nowRef, path, init = {}, props = { slotId: SLOT, token: TOKEN }) {
  return handleD1Gateway(
    new Request(`https://render-d1.internal${path}`, {
      ...init,
      headers: { "x-render-slot-token": TOKEN, "Content-Type": "application/json", ...(init.headers || {}) },
    }),
    makeEnv(),
    props,
    depsFor(store, bucket, nowRef),
  );
}

function r2Gateway(store, bucket, nowRef, path, init = {}, props = { slotId: SLOT, token: TOKEN }) {
  return handleR2Gateway(
    new Request(`https://render-r2.internal${path}`, {
      ...init,
      headers: { "x-render-slot-token": TOKEN, ...(init.headers || {}) },
    }),
    makeEnv(),
    props,
    depsFor(store, bucket, nowRef),
  );
}

async function preparedCompleted(overrides = {}) {
  const context = setup();
  const { store, bucket, env, overrides: auth, nowRef } = context;
  const uploaded = await uploadAsset(env, store, bucket, "user-a", auth);
  const manifest = validMovieManifest(uploaded.assetId);
  const videoBytes = overrides.videoBytes || mp4Bytes();
  const result = await completeRenderThroughGateways({
    env, store, bucket, owner: "user-a", slotId: SLOT, token: TOKEN, manifest, videoBytes, nowRef,
  });
  return { ...context, ...result, uploaded, manifest, videoBytes };
}

test("successful render completion uploads to R2 and sets expiry exactly two hours later", async () => {
  const { store, bucket, env, overrides, nowRef, uploaded, manifest, jobId, videoBytes } = await preparedCompleted();
  const job = store.renders.get(jobId);
  assert.equal(job.status, "completed");
  assert.equal(job.owner_uid, "user-a");
  assert.equal(job.output_key, `render-outputs/user-a/${jobId}.mp4`);
  assert.equal(job.output_content_type, "video/mp4");
  assert.equal(job.output_size_bytes, videoBytes.length);
  assert.equal(job.completed_at, nowRef.value);
  assert.equal(job.expires_at, job.completed_at + 7200 * 1000);
  assert.equal(job.download_state, "pending");
  assert.equal(job.deleted_at, null);
  assert.ok(bucket.objects.has(job.output_key));

  const status = await call(env, apiRequest(`/v1/renders/${jobId}`, { uid: "user-a" }), { store, bucket, ...authOverrides("user-a"), now: () => nowRef.value });
  const view = await status.json();
  assert.equal(view.status, "completed");
  assert.equal(view.videoState, "available");
  assert.equal(view.fileUrl, `/v1/renders/${jobId}/file`);
  assert.equal(view.expiresAt, job.expires_at);

  const file = await call(
    env,
    apiRequest(`/v1/renders/${jobId}/file`, { uid: "user-a" }),
    { store, bucket, ...authOverrides("user-a"), now: () => nowRef.value },
  );
  assert.equal(file.status, 200);
  assert.equal(file.headers.get("Content-Type"), "video/mp4");
  assert.match(file.headers.get("Content-Disposition"), /attachment; filename="Test_Movie\.mp4"/);
  assert.equal(file.headers.get("Cache-Control"), "no-store");
  assert.equal((await file.arrayBuffer()).byteLength, videoBytes.length);
  // Opening the download must not delete the object.
  assert.ok(bucket.objects.has(job.output_key));
  assert.equal(store.renders.get(jobId).deleted_at, null);
  assert.equal(store.renders.get(jobId).download_state, "downloading");
});

test("save confirmation deletes the R2 object and is idempotent", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const key = `render-outputs/user-a/${jobId}.mp4`;
  const confirm = () => call(
    env,
    apiRequest(`/v1/renders/${jobId}/confirm-save`, { method: "POST", uid: "user-a" }),
    { store, bucket, ...authOverrides("user-a"), now: () => nowRef.value },
  );
  const first = await confirm();
  assert.equal(first.status, 200);
  const firstBody = await first.json();
  assert.equal(firstBody.saved, true);
  assert.equal(firstBody.deleted, true);
  assert.equal(bucket.objects.has(key), false);
  const saved = store.renders.get(jobId);
  assert.equal(saved.download_state, "saved");
  assert.ok(saved.download_confirmed_at);
  assert.equal(saved.deleted_at, nowRef.value);
  assert.equal(saved.deletion_reason, "saved");

  const second = await confirm();
  assert.equal(second.status, 200);
  const secondBody = await second.json();
  assert.equal(secondBody.saved, true);
  assert.equal(secondBody.deleted, true);
  assert.equal(secondBody.alreadyDeleted, true);
  assert.equal(secondBody.job.downloadState, "saved");
  assert.equal(store.renders.size, 1);
});

test("cross-user confirm, file download and signed download URL are rejected", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const key = `render-outputs/user-a/${jobId}.mp4`;
  const otherAuth = { store, bucket, ...authOverrides("user-b"), now: () => nowRef.value };

  const confirm = await call(env, apiRequest(`/v1/renders/${jobId}/confirm-save`, { method: "POST", uid: "user-b" }), otherAuth);
  assert.equal(confirm.status, 404);
  assert.ok(bucket.objects.has(key));

  const file = await call(env, apiRequest(`/v1/renders/${jobId}/file`, { uid: "user-b" }), otherAuth);
  assert.equal(file.status, 404);

  const url = await call(env, apiRequest(`/v1/renders/${jobId}/download-url`, { method: "POST", uid: "user-b" }), otherAuth);
  assert.equal(url.status, 404);
  assert.ok(bucket.objects.has(key));
});

test("confirm-save is rejected for a job that is not complete", async () => {
  const { store, bucket, env, overrides } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const job = await submitRender(env, store, bucket, "user-a", validMovieManifest(uploaded.assetId), overrides);
  const response = await call(
    env,
    apiRequest(`/v1/renders/${job.id}/confirm-save`, { method: "POST", uid: "user-a" }),
    overrides,
  );
  assert.equal(response.status, 409);
});

test("multipart upload supports an MP4 larger than 64 MB and verifies it before completion", async () => {
  const { store, bucket, env, overrides, nowRef } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  // 9 x 8 MiB parts = 72 MiB, beyond the old 64 MB client limit and the old
  // single-request Worker limit.
  const big = new Uint8Array(9 * 8 * 1024 * 1024);
  big[0] = 0; big[1] = 0; big[2] = 0; big[3] = 0x18;
  big.set([0x66, 0x74, 0x79, 0x70], 4);
  big.set([0x69, 0x73, 0x6f, 0x6d], 8);
  const result = await completeRenderThroughGateways({
    env,
    store,
    bucket,
    owner: "user-a",
    slotId: SLOT,
    token: TOKEN,
    manifest: validMovieManifest(uploaded.assetId),
    videoBytes: big,
    nowRef,
  });
  const job = store.renders.get(result.jobId);
  assert.equal(job.status, "completed");
  assert.equal(job.output_size_bytes, big.length);
  assert.equal(bucket.objects.get(job.output_key).bytes.length, big.length);
  assert.equal(store.renders.get(result.jobId).output_key, `render-outputs/user-a/${result.jobId}.mp4`);
});

test("incomplete or non-MP4 uploads are rejected and never marked complete", async () => {
  const { store, bucket, env, overrides, nowRef } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const job = await submitRender(env, store, bucket, "user-a", validMovieManifest(uploaded.assetId), overrides);
  const row = store.renders.get(job.id);
  row.slot = SLOT;
  row.status = "rendering";
  row.attempt = 1;
  row.lease_expires_at = nowRef.value + 120000;
  const start = await r2Gateway(store, bucket, nowRef, `/v1/jobs/${job.id}/upload/start`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ sizeBytes: 2048 }),
  });
  const started = await start.json();
  const bad = new Uint8Array(2048).fill(1); // more than 1 KB but no ftyp header
  const part = await r2Gateway(
    store,
    bucket,
    nowRef,
    `/v1/jobs/${job.id}/upload/part?uploadId=${encodeURIComponent(started.uploadId)}&partNumber=1`,
    { method: "PUT", body: bad },
  );
  const partBody = await part.json();
  const complete = await r2Gateway(store, bucket, nowRef, `/v1/jobs/${job.id}/upload/complete`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      uploadId: started.uploadId,
      parts: [{ partNumber: 1, etag: partBody.etag }],
      sizeBytes: bad.length,
    }),
  });
  assert.equal(complete.status, 422);
  assert.equal(bucket.objects.has(`render-outputs/user-a/${job.id}.mp4`), false);

  // D1 complete also refuses because the object is absent.
  const completeJob = await d1Gateway(store, bucket, nowRef, `/v1/jobs/${job.id}/complete`, {
    method: "POST",
    body: JSON.stringify({ sizeBytes: 2048, durationMs: 3000, frames: 72 }),
  });
  assert.equal(completeJob.status, 409);
  assert.equal(store.renders.get(job.id).status, "rendering");
});

test("gateway access requires the slot token and the assigned slot", async () => {
  const { store, bucket, env, overrides, nowRef } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const job = await submitRender(env, store, bucket, "user-a", validMovieManifest(uploaded.assetId), overrides);
  const wrongToken = await d1Gateway(store, bucket, nowRef, `/v1/jobs/${job.id}`, {}, { slotId: SLOT, token: "wrong-token" });
  assert.equal(wrongToken.status, 403);
  const wrongSlot = await d1Gateway(store, bucket, nowRef, `/v1/jobs/${job.id}`, {}, { slotId: "slot-1", token: TOKEN });
  assert.equal(wrongSlot.status, 403);
});

test("interrupted render is requeued after lease expiry and fails clearly after the second attempt", async () => {
  const { store, bucket, env, overrides, nowRef } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const job = await submitRender(env, store, bucket, "user-a", validMovieManifest(uploaded.assetId), overrides);
  const { env: tickEnv, slotId } = slotEnv(store, bucket);
  const mergedEnv = { ...env, ...tickEnv };

  // First dispatch claims the job for slot-0.
  let tick = await runTick(mergedEnv, store, bucket, nowRef.value);
  assert.equal(tick.dispatch.claimed, 1);
  let row = store.renders.get(job.id);
  assert.equal(row.status, "starting");
  assert.equal(row.slot, slotId);
  assert.equal(row.attempt, 1);
  assert.ok(row.lease_expires_at > nowRef.value);

  // Container dies silently: no progress before the 180-second start lease.
  nowRef.value = row.lease_expires_at + 1;
  // Watchdog aborts/cleans and requeues, then dispatch claims attempt 2.
  tick = await runTick(mergedEnv, store, bucket, nowRef.value);
  assert.equal(tick.watchdog.requeued, 1);
  assert.equal(tick.dispatch.claimed, 1);
  row = store.renders.get(job.id);
  assert.equal(row.status, "starting");
  assert.equal(row.attempt, 2);

  // Second interruption fails instead of polling forever.
  nowRef.value = row.lease_expires_at + 1;
  tick = await runTick(mergedEnv, store, bucket, nowRef.value);
  assert.equal(tick.watchdog.failed, 1);
  row = store.renders.get(job.id);
  assert.equal(row.status, "failed");
  assert.equal(row.deleted_at, null);
  assert.match(row.error, /interrupted before it could finish/i);

  const status = await call(
    env,
    apiRequest(`/v1/renders/${job.id}`, { uid: "user-a" }),
    { store, bucket, ...authOverrides("user-a"), now: () => nowRef.value },
  );
  const view = await status.json();
  assert.equal(view.status, "failed");
  assert.match(view.error, /interrupted/i);
});

test("cancelling an active job makes the container gateway report cancellation and aborts multipart uploads", async () => {
  const { store, bucket, env, overrides, nowRef } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const job = await submitRender(env, store, bucket, "user-a", validMovieManifest(uploaded.assetId), overrides);
  const row = store.renders.get(job.id);
  row.slot = SLOT;
  row.status = "rendering";
  row.attempt = 1;
  row.lease_expires_at = nowRef.value + 120000;

  const start = await r2Gateway(store, bucket, nowRef, `/v1/jobs/${job.id}/upload/start`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ sizeBytes: 2048 }),
  });
  const { uploadId } = await start.json();
  assert.ok(bucket.uploads.has(uploadId));

  const cancelled = await call(
    env,
    apiRequest(`/v1/renders/${job.id}`, { method: "DELETE", uid: "user-a" }),
    { store, bucket, ...authOverrides("user-a"), now: () => nowRef.value },
  );
  assert.equal(cancelled.status, 200);
  assert.equal(store.renders.get(job.id).status, "cancelled");

  const progress = await d1Gateway(store, bucket, nowRef, `/v1/jobs/${job.id}/progress`, {
    method: "POST",
    body: JSON.stringify({ phase: "rendering", progress: 50, status: "rendering" }),
  });
  assert.equal(progress.status, 409);
  assert.equal((await progress.json()).cancelRequested, true);

  const part = await r2Gateway(
    store,
    bucket,
    nowRef,
    `/v1/jobs/${job.id}/upload/part?uploadId=${encodeURIComponent(uploadId)}&partNumber=1`,
    { method: "PUT", body: mp4Bytes() },
  );
  assert.equal(part.status, 409);

  const finish = await d1Gateway(store, bucket, nowRef, `/v1/jobs/${job.id}/cancelled`, { method: "POST" });
  assert.equal(finish.status, 200);
  assert.equal(bucket.uploads.has(uploadId), false);
  assert.equal(store.renders.get(job.id).multipart_upload_id, "");
});

test("expired unconfirmed video is skipped while a download lease is active, then deleted", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const key = `render-outputs/user-a/${jobId}.mp4`;
  const row = store.renders.get(jobId);
  const expiresAt = row.expires_at;
  const leaseSeconds = 900;

  // Start a download one second before expiry. The lease is capped at expiry + 15 min.
  nowRef.value = expiresAt - 1000;
  const file = await call(
    env,
    apiRequest(`/v1/renders/${jobId}/file`, { uid: "user-a" }),
    { store, bucket, ...authOverrides("user-a"), now: () => nowRef.value },
  );
  assert.equal(file.status, 200);
  const leased = store.renders.get(jobId);
  assert.ok(leased.download_lease_expires_at > expiresAt);
  assert.ok(leased.download_lease_expires_at <= expiresAt + leaseSeconds * 1000);

  // At expiry the maintenance pass must keep the object for the active lease.
  nowRef.value = expiresAt + 1;
  let maintenance = await runMaintenance(env, store, bucket, nowRef.value);
  assert.equal(maintenance.expiredDeleted, 0);
  assert.ok(bucket.objects.has(key));
  assert.equal(store.renders.get(jobId).deleted_at, null);

  // Once the bounded lease ends, cleaner deletes the object and records the job.
  nowRef.value = leased.download_lease_expires_at + 1;
  maintenance = await runMaintenance(env, store, bucket, nowRef.value);
  assert.equal(maintenance.expiredDeleted, 1);
  assert.equal(bucket.objects.has(key), false);
  const cleaned = store.renders.get(jobId);
  assert.equal(cleaned.deleted_at, nowRef.value);
  assert.equal(cleaned.deletion_reason, "expired");
  assert.equal(cleaned.download_lease_expires_at, null);

  const status = await call(
    env,
    apiRequest(`/v1/renders/${jobId}`, { uid: "user-a" }),
    { store, bucket, ...authOverrides("user-a"), now: () => nowRef.value },
  );
  const view = await status.json();
  assert.equal(view.videoState, "expired");
  assert.equal(view.fileUrl, null);
  const fileAfter = await call(
    env,
    apiRequest(`/v1/renders/${jobId}/file`, { uid: "user-a" }),
    { store, bucket, ...authOverrides("user-a"), now: () => nowRef.value },
  );
  assert.equal(fileAfter.status, 410);
});

test("cleanup retries after a temporary R2 delete failure without losing the record", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const key = `render-outputs/user-a/${jobId}.mp4`;
  const expiresAt = store.renders.get(jobId).expires_at;
  nowRef.value = expiresAt + 1;
  bucket.failNextDelete = 1;

  const first = await runMaintenance(env, store, bucket, nowRef.value);
  assert.equal(first.expiredDeleted, 0);
  assert.equal(first.deleteFailures, 1);
  assert.ok(bucket.objects.has(key));
  let row = store.renders.get(jobId);
  assert.equal(row.deleted_at, null);
  assert.equal(row.deletion_attempts, 1);
  assert.match(row.last_delete_error, /temporary R2 delete failure/);

  const second = await runMaintenance(env, store, bucket, nowRef.value + 60_000);
  assert.equal(second.expiredDeleted, 1);
  assert.equal(second.deleteFailures, 0);
  assert.equal(bucket.objects.has(key), false);
  row = store.renders.get(jobId);
  assert.equal(row.deletion_reason, "expired");
  assert.equal(row.deletion_attempts, 2);
  assert.equal(row.last_delete_error, "");

  // Repeated cleanup is safe.
  const third = await runMaintenance(env, store, bucket, nowRef.value + 120_000);
  assert.equal(third.expiredDeleted, 0);
});

test("cleanup never deletes an object whose key does not match the job owner and id", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const row = store.renders.get(jobId);
  const otherKey = "render-outputs/user-b/someone-else.mp4";
  await bucket.put(otherKey, mp4Bytes());
  row.output_key = otherKey;
  row.expires_at = nowRef.value - 1;
  const maintenance = await runMaintenance(env, store, bucket, nowRef.value);
  assert.equal(maintenance.expiredDeleted, 0);
  assert.equal(maintenance.deleteFailures, 1);
  assert.ok(bucket.objects.has(otherKey));
  assert.equal(store.renders.get(jobId).deleted_at, null);
  assert.match(store.renders.get(jobId).last_delete_error, /did not match/i);
});

test("signed Web download URL is scoped, short-lived and works without an Authorization header", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const issued = await call(
    env,
    apiRequest(`/v1/renders/${jobId}/download-url`, { method: "POST", uid: "user-a" }),
    { store, bucket, ...authOverrides("user-a"), now: () => nowRef.value },
  );
  assert.equal(issued.status, 200);
  const body = await issued.json();
  assert.equal(body.expiresInSeconds, 300);
  assert.match(body.url, new RegExp(`/v1/renders/${jobId}/file\\?downloadToken=`));

  const url = new URL(body.url);
  const noAuth = await call(
    env,
    new Request(url.toString(), { method: "GET" }),
    { store, bucket, now: () => nowRef.value + 1000 },
  );
  assert.equal(noAuth.status, 200);
  assert.equal((await noAuth.arrayBuffer()).byteLength, mp4Bytes().length);

  const tampered = `${url.origin}${url.pathname}?downloadToken=${encodeURIComponent(url.searchParams.get("downloadToken").slice(0, -2) + "xx")}`;
  const bad = await call(env, new Request(tampered), { store, bucket, now: () => nowRef.value + 1000 });
  assert.equal(bad.status, 401);

  const expired = await call(env, new Request(url.toString()), {
    store,
    bucket,
    now: () => nowRef.value + 400_000,
  });
  assert.equal(expired.status, 401);
  assert.equal(store.renders.get(jobId).deleted_at, null);
});

test("signed token for one user cannot be used against another user's job", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  // Issue a signed URL for a job that belongs to user-a while authenticated as user-b:
  // the API itself refuses to mint it.
  const denied = await call(
    env,
    apiRequest(`/v1/renders/${jobId}/download-url`, { method: "POST", uid: "user-b" }),
    { store, bucket, ...authOverrides("user-b"), now: () => nowRef.value },
  );
  assert.equal(denied.status, 404);

  // A token minted for jobId with uid user-b must fail ownership in the file handler.
  const { createDownloadToken } = await import("../src/auth.js");
  const { token } = await createDownloadToken(jobId, "user-b", env.RENDER_DOWNLOAD_SIGNING_KEY, 300, nowRef.value);
  const file = await call(
    env,
    new Request(`https://render.example/v1/renders/${jobId}/file?downloadToken=${encodeURIComponent(token)}`),
    { store, bucket, now: () => nowRef.value },
  );
  assert.equal(file.status, 404);
  assert.ok(bucket.objects.has(`render-outputs/user-a/${jobId}.mp4`));
});

test("watchdog handles a stale job that was cancelled before expiry", async () => {
  const { store, bucket, env, overrides, nowRef } = setup();
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const job = await submitRender(env, store, bucket, "user-a", validMovieManifest(uploaded.assetId), overrides);
  const row = store.renders.get(job.id);
  row.slot = SLOT;
  row.status = "rendering";
  row.attempt = 1;
  row.cancel_requested = 1;
  row.lease_expires_at = nowRef.value - 1;
  const result = await watchdogStaleJobs(store, bucket, nowRef.value);
  assert.equal(result.requeued, 0);
  assert.equal(store.renders.get(job.id).status, "cancelled");
});
