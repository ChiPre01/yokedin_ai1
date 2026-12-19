import test, { beforeEach } from "node:test";
import assert from "node:assert/strict";
import {
  MemoryBucket,
  apiRequest,
  authOverrides,
  call,
  completeRenderThroughGateways,
  makeEnv,
  makeStore,
  mp4Bytes,
  uploadAsset,
  validMovieManifest,
} from "./helpers.mjs";
import {
  enforceRateLimit,
  rateLimiterBindingName,
  resetRateLimitsForTests,
} from "../src/auth.js";
import { runMaintenance } from "../src/core.js";

beforeEach(() => {
  resetRateLimitsForTests();
});

const SLOT = "slot-0";
const TOKEN = "slot-token-1234567890";

const BINDING_NAMES = [
  "RENDER_UPLOAD_RATE_LIMITER",
  "RENDER_RENDER_RATE_LIMITER",
  "RENDER_FILE_RATE_LIMITER",
  "RENDER_CONFIRM_RATE_LIMITER",
  "RENDER_GENERAL_RATE_LIMITER",
];

function limiterSpy() {
  const calls = [];
  return {
    calls,
    async limit(input) {
      calls.push(input);
      return { success: true };
    },
  };
}

function allBindings() {
  const bindings = {};
  for (const name of BINDING_NAMES) bindings[name] = limiterSpy();
  return bindings;
}

function setup(extraEnv = {}) {
  const store = makeStore();
  const bucket = new MemoryBucket();
  const env = makeEnv(extraEnv);
  const overrides = {
    store,
    bucket,
    ...authOverrides("user-a"),
    kickCoordinator: async () => {},
  };
  const nowRef = { value: 1_800_000_000_000 };
  return { store, bucket, env, overrides, nowRef };
}

async function preparedCompleted(extraEnv = {}) {
  const context = setup(extraEnv);
  const { store, bucket, env, overrides, nowRef } = context;
  const uploaded = await uploadAsset(env, store, bucket, "user-a", overrides);
  const manifest = validMovieManifest(uploaded.assetId);
  const result = await completeRenderThroughGateways({
    env,
    store,
    bucket,
    owner: "user-a",
    slotId: SLOT,
    token: TOKEN,
    manifest,
    videoBytes: mp4Bytes(),
    nowRef,
  });
  return { ...context, ...result };
}

function confirm(env, store, bucket, jobId, nowRef, uid = "user-a") {
  return call(
    env,
    apiRequest(`/v1/renders/${jobId}/confirm-save`, { method: "POST", uid }),
    {
      store,
      bucket,
      ...authOverrides(uid),
      now: () => nowRef.value,
    },
  );
}

// ---------------------------------------------------------------------------
// Cloudflare rate limiting
// ---------------------------------------------------------------------------

test("each action selects its own Cloudflare rate-limiter binding", async () => {
  const actions = {
    upload: "RENDER_UPLOAD_RATE_LIMITER",
    render: "RENDER_RENDER_RATE_LIMITER",
    file: "RENDER_FILE_RATE_LIMITER",
    confirm: "RENDER_CONFIRM_RATE_LIMITER",
    general: "RENDER_GENERAL_RATE_LIMITER",
  };
  for (const [action, bindingName] of Object.entries(actions)) {
    const bindings = allBindings();
    const env = makeEnv({ RENDER_RATE_LIMIT_MODE: "production", ...bindings });
    assert.equal(rateLimiterBindingName(action), bindingName);
    await enforceRateLimit(env, "user-a", action);
    assert.equal(bindings[bindingName].calls.length, 1, `${action} must use ${bindingName}`);
    assert.deepEqual(bindings[bindingName].calls[0], { key: `${action}:user-a` });
    for (const otherName of BINDING_NAMES) {
      if (otherName === bindingName) continue;
      assert.equal(bindings[otherName].calls.length, 0, `${otherName} must not be used for ${action}`);
    }
  }
  // Unknown actions fall back to the general binding.
  const bindings = allBindings();
  const env = makeEnv({ RENDER_RATE_LIMIT_MODE: "production", ...bindings });
  await enforceRateLimit(env, "user-a", "unknown");
  assert.equal(bindings.RENDER_GENERAL_RATE_LIMITER.calls.length, 1);
  assert.deepEqual(bindings.RENDER_GENERAL_RATE_LIMITER.calls[0], { key: "general:user-a" });
});

test("rate-limit rejection returns 429 RATE_LIMITED", async () => {
  const env = makeEnv({
    RENDER_RATE_LIMIT_MODE: "production",
    RENDER_UPLOAD_RATE_LIMITER: { limit: async () => ({ success: false }) },
  });
  const error = await enforceRateLimit(env, "user-a", "upload").catch((caught) => caught);
  assert.equal(error.status, 429);
  assert.equal(error.code, "RATE_LIMITED");
});

test("a failing or malformed Cloudflare rate-limiter returns 503 RATE_LIMITER_UNAVAILABLE", async () => {
  const throwing = makeEnv({
    RENDER_RATE_LIMIT_MODE: "production",
    RENDER_RENDER_RATE_LIMITER: {
      limit: async () => {
        throw new Error("binding outage");
      },
    },
  });
  const failed = await enforceRateLimit(throwing, "user-a", "render").catch((caught) => caught);
  assert.equal(failed.status, 503);
  assert.equal(failed.code, "RATE_LIMITER_UNAVAILABLE");

  const malformed = makeEnv({
    RENDER_RATE_LIMIT_MODE: "production",
    RENDER_FILE_RATE_LIMITER: { limit: async () => ({ success: "yes" }) },
  });
  const bad = await enforceRateLimit(malformed, "user-a", "file").catch((caught) => caught);
  assert.equal(bad.status, 503);
  assert.equal(bad.code, "RATE_LIMITER_UNAVAILABLE");

  const invalid = makeEnv({
    RENDER_RATE_LIMIT_MODE: "production",
    RENDER_CONFIRM_RATE_LIMITER: {},
  });
  const missingMethod = await enforceRateLimit(invalid, "user-a", "confirm").catch((caught) => caught);
  assert.equal(missingMethod.status, 503);
  assert.equal(missingMethod.code, "RATE_LIMITER_UNAVAILABLE");
});

test("missing production rate-limiter bindings fail closed", async () => {
  const production = makeEnv({ RENDER_RATE_LIMIT_MODE: "production" });
  const direct = await enforceRateLimit(production, "user-a", "upload").catch((caught) => caught);
  assert.equal(direct.status, 503);
  assert.equal(direct.code, "RATE_LIMITER_UNAVAILABLE");

  // No mode is treated as production, not local.
  const unset = makeEnv({ RENDER_RATE_LIMIT_MODE: "" });
  const unsetError = await enforceRateLimit(unset, "user-a", "render").catch((caught) => caught);
  assert.equal(unsetError.status, 503);
  assert.equal(unsetError.code, "RATE_LIMITER_UNAVAILABLE");

  // Route-level check: upload returns the service-unavailable response.
  const { store, bucket, env, overrides } = setup({ RENDER_RATE_LIMIT_MODE: "production" });
  const response = await uploadAsset(env, store, bucket, "user-a", overrides).catch(async () => {
    const upload = await call(
      env,
      apiRequest("/v1/assets", { method: "POST", uid: "user-a" }),
      overrides,
    );
    return upload;
  });
  assert.equal(response.status, 503);
  const body = await response.json();
  assert.equal(body.code, "RATE_LIMITER_UNAVAILABLE");
  assert.match(body.detail, /rate limiter is unavailable/i);
});

test("local and test modes keep the in-isolate fallback with existing per-action limits", async () => {
  for (const mode of ["local", "test"]) {
    resetRateLimitsForTests();
    const env = makeEnv({ RENDER_RATE_LIMIT_MODE: mode });
    const now = 1_800_000_000_000;
    for (let i = 0; i < 20; i += 1) {
      await enforceRateLimit(env, "user-a", "upload", { nowMs: now });
    }
    const limited = await enforceRateLimit(env, "user-a", "upload", { nowMs: now }).catch(
      (caught) => caught,
    );
    assert.equal(limited.status, 429, `${mode} must enforce the 20/60s upload limit`);
    // A different action has its own counter and binding allowance.
    await enforceRateLimit(env, "user-b", "render", { nowMs: now });
  }
});

// ---------------------------------------------------------------------------
// Save confirmation, expiry and missing R2 objects
// ---------------------------------------------------------------------------

test("late confirmation after expiry deletion is rejected and keeps expired state", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const key = `render-outputs/user-a/${jobId}.mp4`;
  const row = store.renders.get(jobId);
  const expiredAt = row.expires_at + 1;
  nowRef.value = expiredAt;
  const maintenance = await runMaintenance(env, store, bucket, nowRef.value);
  assert.equal(maintenance.expiredDeleted, 1);
  assert.equal(bucket.objects.has(key), false);
  const deleted = store.renders.get(jobId);
  assert.equal(deleted.deletion_reason, "expired");
  assert.equal(deleted.deleted_at, expiredAt);
  assert.notEqual(deleted.download_state, "saved");
  assert.equal(deleted.download_confirmed_at, null);

  const lateAt = expiredAt + 30_000;
  nowRef.value = lateAt;
  const response = await confirm(env, store, bucket, jobId, nowRef);
  assert.equal(response.status, 410);
  const body = await response.json();
  assert.equal(body.saved, false);
  assert.notEqual(body.saved, true);
  assert.equal(body.code, "CLOUD_VIDEO_EXPIRED");
  assert.equal(body.deletionReason, "expired");
  assert.equal(body.deletedAt, expiredAt);

  const after = store.renders.get(jobId);
  assert.equal(after.deletion_reason, "expired");
  assert.equal(after.deleted_at, expiredAt);
  assert.notEqual(after.download_state, "saved");
  assert.equal(after.download_confirmed_at, null);
});

test("repeated confirmation after a successful save stays idempotent and preserves original timestamps", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const key = `render-outputs/user-a/${jobId}.mp4`;
  const firstAt = nowRef.value;
  const first = await confirm(env, store, bucket, jobId, nowRef);
  assert.equal(first.status, 200);
  const firstBody = await first.json();
  assert.equal(firstBody.saved, true);
  assert.equal(firstBody.alreadyDeleted, false);
  assert.equal(bucket.objects.has(key), false);
  const saved = store.renders.get(jobId);
  assert.equal(saved.deletion_reason, "saved");
  assert.equal(saved.deleted_at, firstAt);
  assert.equal(saved.download_confirmed_at, firstAt);
  assert.equal(saved.download_state, "saved");

  nowRef.value = firstAt + 120_000;
  const second = await confirm(env, store, bucket, jobId, nowRef);
  assert.equal(second.status, 200);
  const secondBody = await second.json();
  assert.equal(secondBody.saved, true);
  assert.equal(secondBody.deleted, true);
  assert.equal(secondBody.alreadyDeleted, true);
  assert.equal(secondBody.deletionReason, "saved");
  assert.equal(secondBody.deletedAt, firstAt);
  assert.equal(secondBody.job.downloadState, "saved");
  const after = store.renders.get(jobId);
  assert.equal(after.deletion_reason, "saved");
  assert.equal(after.deleted_at, firstAt);
  assert.equal(after.download_confirmed_at, firstAt);
});

test("expiry maintenance racing with confirmation cannot reclassify the row as saved", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const originalConfirmSaved = store.confirmSaved.bind(store);
  const originalRecordDeletionSuccess = store.recordDeletionSuccess.bind(store);
  const maintenanceAt = nowRef.value + 7;
  store.confirmSaved = async (...args) => {
    await originalRecordDeletionSuccess(jobId, maintenanceAt, "expired");
    return originalConfirmSaved(...args);
  };

  nowRef.value += 1000;
  const response = await confirm(env, store, bucket, jobId, nowRef);
  assert.equal(response.status, 410);
  const body = await response.json();
  assert.equal(body.saved, false);
  assert.equal(body.deletionReason, "expired");
  assert.equal(body.deletedAt, maintenanceAt);
  const row = store.renders.get(jobId);
  assert.equal(row.deletion_reason, "expired");
  assert.equal(row.deleted_at, maintenanceAt);
  assert.notEqual(row.download_state, "saved");
  assert.equal(row.download_confirmed_at, null);
});

test("expiry cleanup racing after confirmation keeps the original saved reason and timestamp", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const savedAt = nowRef.value;
  const response = await confirm(env, store, bucket, jobId, nowRef);
  assert.equal(response.status, 200);
  const row = store.renders.get(jobId);
  assert.equal(row.deletion_reason, "saved");
  assert.equal(row.deleted_at, savedAt);

  // Simulate an expiry cleanup that read the row before confirmation wrote it.
  const later = savedAt + 60_000;
  const updated = await store.recordDeletionSuccess(jobId, later, "expired");
  assert.equal(updated.deletion_reason, "saved");
  assert.equal(updated.deleted_at, savedAt);
  assert.equal(updated.download_state, "saved");
  const after = store.renders.get(jobId);
  assert.equal(after.deletion_reason, "saved");
  assert.equal(after.deleted_at, savedAt);
});

test("a missing R2 object is not treated as proof that the user saved the video", async () => {
  const { store, bucket, env, nowRef, jobId } = await preparedCompleted();
  const key = `render-outputs/user-a/${jobId}.mp4`;
  bucket.objects.delete(key);
  nowRef.value += 5000;
  const response = await confirm(env, store, bucket, jobId, nowRef);
  assert.equal(response.status, 410);
  const body = await response.json();
  assert.equal(body.saved, false);
  assert.equal(body.deletionReason, "missing");
  assert.equal(body.code, "CLOUD_VIDEO_DELETED");
  const row = store.renders.get(jobId);
  assert.equal(row.deletion_reason, "missing");
  assert.equal(row.deleted_at, nowRef.value);
  assert.notEqual(row.download_state, "saved");
  assert.equal(row.download_confirmed_at, null);

  // A later confirmation stays rejected and cannot turn the record into saved.
  nowRef.value += 1000;
  const again = await confirm(env, store, bucket, jobId, nowRef);
  assert.equal(again.status, 410);
  assert.equal((await again.json()).saved, false);
  assert.equal(store.renders.get(jobId).deletion_reason, "missing");
  assert.equal(store.renders.get(jobId).deleted_at, nowRef.value - 1000);
});
