import {
  ACTIVE_STATUSES,
  ALARM_INTERVAL_MS,
  DEFAULT_INSTANCE_TYPE,
  DEFAULT_DOWNLOAD_LEASE_SECONDS,
  DEFAULT_MAX_UPLOAD_BYTES,
  DEFAULT_MP4_RETENTION_SECONDS,
  DEFAULT_SLOT_COUNT,
  LEASE_MS_PROGRESS,
  LEASE_MS_START,
  MAX_JOB_ATTEMPTS,
  SERVICE_NAME,
  SIGNED_DOWNLOAD_TTL_SECONDS,
  UPLOAD_PART_BYTES,
  inputKeyFor,
  manifestKeyFor,
  num,
  outputKeyFor,
} from "./constants.js";
import {
  HttpError,
  constantTimeEqual,
  errorResponse,
  isOriginAllowed,
  jsonResponse,
  withCors,
} from "./http.js";
import {
  createDownloadToken,
  enforceRateLimit,
  signedDownloadTtl,
  verifyDownloadToken,
  verifyFirebaseRequest,
} from "./auth.js";
import {
  maxManifestBytes,
  maxUploadBytes,
  safeDownloadFilename,
  sniffMediaExtension,
  validateManifest,
} from "./validation.js";
import { D1Store } from "./store.js";

const JOB_ID = /^[a-f0-9]{32}$/;
const ASSET_ID = /^[A-Za-z0-9]{8,64}$/;
const MP4_MAGIC = [0x66, 0x74, 0x79, 0x70]; // "ftyp" at byte offset 4

function getStore(env, overrides = {}) {
  return overrides.store || env._renderStore || new D1Store(env.RENDER_DB);
}

function getBucket(env, overrides = {}) {
  return overrides.bucket || env.RENDER_BUCKET;
}

function nowMs(overrides = {}) {
  return overrides.now ? overrides.now() : Date.now();
}

function parseWarnings(value) {
  if (Array.isArray(value)) return value;
  try {
    const parsed = JSON.parse(value || "[]");
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
}

function isAvailable(job, now) {
  if (!job || job.status !== "completed" || job.deleted_at) return false;
  if (job.expires_at && now >= job.expires_at) {
    return Boolean(
      job.download_lease_expires_at && job.download_lease_expires_at > now,
    );
  }
  return true;
}

function deletedJobResponse(job, now) {
  const reason = job.deletion_reason || "";
  if (reason === "saved") {
    return jsonResponse({
      saved: true,
      deleted: true,
      alreadyDeleted: true,
      deletedAt: job.deleted_at || null,
      deletionReason: "saved",
      job: jobView(job, now),
    });
  }
  const expired = reason === "expired";
  return jsonResponse(
    {
      saved: false,
      deleted: true,
      alreadyDeleted: true,
      deletedAt: job.deleted_at || null,
      deletionReason: reason,
      detail: expired
        ? "This video expired and was deleted from the cloud after two hours. It cannot be marked as saved."
        : "This video was already removed from the cloud and cannot be marked as saved.",
      code: expired ? "CLOUD_VIDEO_EXPIRED" : "CLOUD_VIDEO_DELETED",
      job: jobView(job, now),
    },
    410,
  );
}

export function jobView(job, now = Date.now()) {
  if (!job) return null;
  const completed = job.status === "completed";
  const available = isAvailable(job, now);
  let videoState = "pending";
  if (completed) {
    if (job.deleted_at) {
      videoState = job.deletion_reason === "expired" ? "expired" : "deleted";
    } else if (available) {
      videoState = "available";
    } else {
      videoState = "expired";
    }
  }
  return {
    id: job.id,
    status: job.status,
    phase: job.phase || "",
    progress: Number(job.progress || 0),
    error: job.error || "",
    warnings: parseWarnings(job.warnings),
    schemaVersion: 1,
    movieId: job.movie_id || "",
    title: job.title || "",
    width: Number(job.width || 0),
    height: Number(job.height || 0),
    fps: Number(job.fps || 0),
    durationMs: Number(job.duration_ms || 0),
    framesDone: Number(job.frames_done || 0),
    totalFrames: Number(job.total_frames || 0),
    sizeBytes: Number(job.size_bytes || job.output_size_bytes || 0),
    elapsedSeconds: Number(job.elapsed_seconds || 0),
    hasAudio: Boolean(job.has_audio),
    createdAt: job.created_at || null,
    updatedAt: job.updated_at || null,
    startedAt: job.started_at || null,
    finishedAt: job.finished_at || null,
    completedAt: job.completed_at || null,
    expiresAt: job.expires_at || null,
    fileUrl: available ? `/v1/renders/${job.id}/file` : null,
    kind: job.kind || "movie",
    downloadState: job.download_state || "none",
    downloadConfirmedAt: job.download_confirmed_at || null,
    deletedAt: job.deleted_at || null,
    deletionReason: job.deletion_reason || "",
    videoState,
  };
}

async function kickCoordinator(env, ctx, overrides = {}) {
  if (overrides.kickCoordinator) return overrides.kickCoordinator(env);
  if (!env?.RENDER_COORDINATOR) return;
  const stub = env.RENDER_COORDINATOR.get(
    env.RENDER_COORDINATOR.idFromName("coordinator"),
  );
  const request = new Request("https://coordinator/kick", { method: "POST" });
  const promise = stub.fetch(request).catch((error) => {
    console.error("coordinator kick failed", error);
  });
  if (ctx && typeof ctx.waitUntil === "function") ctx.waitUntil(promise);
  else await promise;
}

async function cancelSlot(env, slotId, jobId, ctx) {
  if (!env?.RENDER_SLOT || !slotId) return;
  try {
    const id = env.RENDER_SLOT.idFromString(slotId);
    const stub = env.RENDER_SLOT.get(id);
    const promise = stub
      .fetch(
        new Request("https://render-slot/cancel", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ jobId }),
        }),
      )
      .catch((error) => console.error("slot cancel failed", error));
    if (ctx && typeof ctx.waitUntil === "function") ctx.waitUntil(promise);
  } catch (error) {
    console.error("slot cancel dispatch failed", error);
  }
}

async function handleUploadAsset(request, env, uid, store, bucket, overrides) {
  await enforceRateLimit(env, uid, "upload", {
    nowMs: nowMs(overrides),
    rateLimiter: overrides.rateLimiter,
  });
  const limit = maxUploadBytes(env);
  const declared = request.headers.get("Content-Length");
  if (declared && Number(declared) > limit * 2 + 1024 * 1024) {
    throw new HttpError(413, "the upload is larger than the allowed size");
  }
  let form;
  try {
    form = await request.formData();
  } catch {
    throw new HttpError(400, "the upload must be multipart/form-data with a file field");
  }
  const file = form.get("file");
  if (!file || typeof file === "string" || typeof file.arrayBuffer !== "function") {
    throw new HttpError(400, "a file field is required");
  }
  if (Number(file.size || 0) <= 0) throw new HttpError(400, "the uploaded file is empty");
  if (Number(file.size) > limit) {
    throw new HttpError(413, `the upload is larger than ${Math.floor(limit / 1048576)} MB`);
  }
  const bytes = new Uint8Array(await file.arrayBuffer());
  if (bytes.length > limit) {
    throw new HttpError(413, `the upload is larger than ${Math.floor(limit / 1048576)} MB`);
  }
  const extension = sniffMediaExtension(file.name || "asset", file.type || "", bytes);
  const assetId = crypto.randomUUID().replace(/-/g, "");
  const key = inputKeyFor(uid, assetId, extension);
  const contentType = file.type || "application/octet-stream";
  const now = nowMs(overrides);
  await bucket.put(key, bytes, {
    httpMetadata: { contentType },
    customMetadata: { ownerUid: uid, assetId },
  });
  try {
    await store.createAsset({
      id: assetId,
      ownerUid: uid,
      r2Key: key,
      extension,
      contentType,
      originalName: String(file.name || "asset").slice(0, 200),
      sizeBytes: bytes.length,
      createdAt: now,
    });
  } catch (error) {
    try {
      await bucket.delete(key);
    } catch {
      // The D1 failure is the primary error.
    }
    throw error;
  }
  return jsonResponse(
    {
      assetId,
      extension,
      bytes: bytes.length,
      contentType,
    },
    201,
  );
}

async function handleGetAsset(assetId, uid, store, bucket) {
  if (!ASSET_ID.test(assetId)) throw new HttpError(404, "asset not found for this owner");
  const asset = await store.getOwnedAsset(assetId, uid);
  if (!asset) throw new HttpError(404, "asset not found for this owner");
  const object = await bucket.get(asset.r2_key);
  if (!object) throw new HttpError(404, "asset not found for this owner");
  return new Response(object.body, {
    status: 200,
    headers: {
      "Content-Type": asset.content_type || object.httpMetadata?.contentType || "application/octet-stream",
      "Content-Length": String(object.size),
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

async function handleSubmitRender(request, env, uid, store, bucket, ctx, overrides) {
  const now = nowMs(overrides);
  await enforceRateLimit(env, uid, "render", {
    nowMs: now,
    rateLimiter: overrides.rateLimiter,
  });
  const limit = maxManifestBytes(env);
  const declared = request.headers.get("Content-Length");
  if (declared && Number(declared) > limit) {
    throw new HttpError(413, "the manifest is too large");
  }
  const raw = await request.text();
  if (new TextEncoder().encode(raw).length > limit) {
    throw new HttpError(413, "the manifest is too large");
  }
  let payload;
  try {
    payload = JSON.parse(raw);
  } catch {
    throw new HttpError(400, "the body must be JSON");
  }
  const meta = validateManifest(payload);
  const checked = new Set();
  for (const ref of meta.refs) {
    if (checked.has(ref.id)) continue;
    checked.add(ref.id);
    const asset = await store.getOwnedAsset(ref.id, uid);
    if (!asset) {
      throw new HttpError(
        422,
        `${ref.purpose} refers to an asset this account does not own`,
      );
    }
  }

  const jobId = crypto.randomUUID().replace(/-/g, "");
  const manifestKey = manifestKeyFor(uid, jobId);
  await bucket.put(manifestKey, raw, {
    httpMetadata: { contentType: "application/json" },
    customMetadata: { ownerUid: uid, jobId },
  });
  let job;
  try {
    job = await store.createJob({
      id: jobId,
      owner_uid: uid,
      status: "queued",
      phase: "queued",
      progress: 0,
      error: "",
      warnings: "[]",
      kind: meta.kind,
      title: meta.title,
      movie_id: meta.movieId,
      width: meta.width,
      height: meta.height,
      fps: meta.fps,
      duration_ms: meta.durationMs,
      manifest_key: manifestKey,
      created_at: now,
      updated_at: now,
    });
  } catch (error) {
    try {
      await bucket.delete(manifestKey);
    } catch {
      // Keep the original database error.
    }
    throw error;
  }
  await kickCoordinator(env, ctx, overrides);
  return jsonResponse(jobView(job, now), 202);
}

async function handleCancelRender(env, uid, jobId, store, ctx, overrides) {
  if (!JOB_ID.test(jobId)) throw new HttpError(404, "job not found");
  const now = nowMs(overrides);
  const job = await store.getOwnedJob(jobId, uid);
  if (!job) throw new HttpError(404, "job not found");
  if (["completed", "failed", "cancelled"].includes(job.status)) {
    return jsonResponse(jobView(job, now));
  }
  const updated = await store.cancelJob(jobId, now);
  if (job.slot) await cancelSlot(env, job.slot, jobId, ctx);
  return jsonResponse(jobView(updated || job, now));
}

async function handleConfirmSaved(request, env, uid, jobId, store, bucket, overrides) {
  if (!JOB_ID.test(jobId)) throw new HttpError(404, "job not found");
  const now = nowMs(overrides);
  await enforceRateLimit(env, uid, "confirm", {
    nowMs: now,
    rateLimiter: overrides.rateLimiter,
  });
  const job = await store.getOwnedJob(jobId, uid);
  if (!job) throw new HttpError(404, "job not found");
  if (job.status !== "completed") {
    throw new HttpError(409, "the render is not complete");
  }
  if (job.deleted_at) {
    // A saved job stays idempotent. An expired (or otherwise deleted) job is
    // never reclassified as saved and keeps its original reason and timestamp.
    return deletedJobResponse(job, now);
  }
  const expectedKey = outputKeyFor(uid, jobId);
  if (!job.output_key || job.output_key !== expectedKey) {
    throw new HttpError(409, "this render has no eligible cloud video");
  }
  let head;
  try {
    head = await bucket.head(expectedKey);
  } catch (error) {
    console.error("confirm-save R2 head failed", error);
    await store.recordDeletionFailure(jobId, String(error), now);
    throw new HttpError(502, "The cloud video could not be deleted. Please try again.");
  }
  if (!head) {
    // A missing R2 object is not proof that the user saved the video on the
    // device. Record the removal without marking the download as saved.
    const recorded = await store.recordDeletionSuccess(jobId, now, "missing");
    const fresh = recorded || (await store.getOwnedJob(jobId, uid)) || job;
    return deletedJobResponse(fresh, now);
  }
  try {
    await bucket.delete(expectedKey);
  } catch (error) {
    console.error("confirm-save R2 delete failed", error);
    await store.recordDeletionFailure(jobId, String(error), now);
    throw new HttpError(502, "The cloud video could not be deleted. Please try again.");
  }
  const updated = await store.confirmSaved(jobId, uid, now, "saved");
  if (!updated) {
    const fresh = await store.getOwnedJob(jobId, uid);
    if (fresh?.deleted_at) return deletedJobResponse(fresh, now);
    throw new HttpError(409, "this render is no longer eligible for deletion");
  }
  return jsonResponse({
    saved: true,
    deleted: true,
    alreadyDeleted: false,
    deletedAt: updated.deleted_at,
    deletionReason: updated.deletion_reason,
    job: jobView(updated, now),
  });
}

async function handleDownloadFile(env, uid, jobId, store, bucket, now = Date.now()) {
  if (!JOB_ID.test(jobId)) throw new HttpError(404, "job not found");
  const job = await store.getOwnedJob(jobId, uid);
  if (!job) throw new HttpError(404, "job not found");
  if (job.status !== "completed") {
    throw new HttpError(409, `the job is ${job.status}; no file is available`);
  }
  if (job.deleted_at) {
    const detail = job.deletion_reason === "saved"
      ? "This video was deleted from the cloud after it was saved to your device."
      : "This video expired and was deleted from the cloud after two hours. Render it again to make a new copy.";
    throw new HttpError(410, detail, "CLOUD_VIDEO_DELETED");
  }
  const leaseSeconds = num(env, "RENDER_DOWNLOAD_LEASE_SECONDS", DEFAULT_DOWNLOAD_LEASE_SECONDS);
  const leaseMs = leaseSeconds * 1000;
  const leaseActive = Boolean(
    job.download_lease_expires_at && job.download_lease_expires_at > now,
  );
  if (job.expires_at && now >= job.expires_at && !leaseActive) {
    throw new HttpError(
      410,
      "This video expired and was deleted from the cloud after two hours. Render it again to make a new copy.",
      "CLOUD_VIDEO_EXPIRED",
    );
  }
  const expectedKey = outputKeyFor(uid, jobId);
  if (!job.output_key || job.output_key !== expectedKey) {
    throw new HttpError(409, "the cloud video is not available");
  }
  const cap = job.expires_at ? job.expires_at + leaseMs : now + leaseMs;
  const leaseExpiresAt = Math.min(now + leaseMs, cap);
  const leased = await store.setDownloadLease(jobId, uid, leaseExpiresAt, now);
  if (!leased) {
    const fresh = await store.getOwnedJob(jobId, uid);
    throw new HttpError(
      410,
      fresh?.deleted_at
        ? "This video was already removed from the cloud."
        : "This video is no longer available.",
      "CLOUD_VIDEO_DELETED",
    );
  }
  const object = await bucket.get(expectedKey);
  if (!object) {
    await store.recordDeletionSuccess(jobId, now, "missing");
    throw new HttpError(
      410,
      "The video is no longer available in the cloud. It may have expired or been deleted. Render it again to make a new copy.",
      "CLOUD_VIDEO_DELETED",
    );
  }
  const filename = safeDownloadFilename(job.title);
  const headers = {
    "Content-Type": object.httpMetadata?.contentType || "video/mp4",
    "Content-Length": String(object.size),
    "Content-Disposition": `attachment; filename="${filename}"`,
    "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff",
  };
  return new Response(object.body, { status: 200, headers });
}

async function handleDownloadUrl(request, env, uid, jobId, store, overrides) {
  if (!JOB_ID.test(jobId)) throw new HttpError(404, "job not found");
  const now = nowMs(overrides);
  await enforceRateLimit(env, uid, "file", {
    nowMs: now,
    rateLimiter: overrides.rateLimiter,
  });
  const job = await store.getOwnedJob(jobId, uid);
  if (!job) throw new HttpError(404, "job not found");
  if (job.status !== "completed") throw new HttpError(409, "the render is not complete");
  if (job.deleted_at) {
    throw new HttpError(410, "This video was already removed from the cloud.", "CLOUD_VIDEO_DELETED");
  }
  if (job.expires_at && now >= job.expires_at) {
    throw new HttpError(
      410,
      "This video expired and was removed from the cloud after two hours. Render it again to make a new copy.",
      "CLOUD_VIDEO_EXPIRED",
    );
  }
  const secret = String(env.RENDER_DOWNLOAD_SIGNING_KEY || "");
  if (!secret) {
    throw new HttpError(503, "Signed downloads are not configured.");
  }
  const ttl = signedDownloadTtl(env);
  const { token, expiresAt } = await createDownloadToken(jobId, uid, secret, ttl, now);
  const url = new URL(request.url);
  const downloadUrl = `${url.origin}/v1/renders/${jobId}/file?downloadToken=${encodeURIComponent(token)}`;
  return jsonResponse({
    url: downloadUrl,
    expiresAt,
    expiresInSeconds: ttl,
    filename: safeDownloadFilename(job.title),
  });
}

export async function handleRequest(request, env, ctx, overrides = {}) {
  const url = new URL(request.url);
  const origin = request.headers.get("Origin");
  try {
    if (origin && !isOriginAllowed(origin, env)) {
      throw new HttpError(403, "This origin is not allowed to use the render service.");
    }
    if (request.method === "OPTIONS") {
      return withCors(
        new Response(null, { status: 204 }),
        request,
        env,
      );
    }

    let response;
    const store = getStore(env, overrides);
    const bucket = getBucket(env, overrides);

    if (url.pathname === "/health" && request.method === "GET") {
      const now = nowMs(overrides);
      response = jsonResponse({
        status: "ok",
        service: SERVICE_NAME,
        version: "1.0.0",
        authMode: "firebase",
        ffmpeg: "Cloudflare Container",
        maxRenderSeconds: num(env, "RENDER_MAX_RENDER_SECONDS", 1800),
        cloudRetentionSeconds: num(env, "RENDER_MP4_RETENTION_SECONDS", DEFAULT_MP4_RETENTION_SECONDS),
        downloadLeaseSeconds: num(env, "RENDER_DOWNLOAD_LEASE_SECONDS", DEFAULT_DOWNLOAD_LEASE_SECONDS),
        time: now,
      });
      return withCors(response, request, env);
    }

    const fileMatch = /^\/v1\/renders\/([^/]+)\/file$/.exec(url.pathname);
    const signedFile =
      request.method === "GET" &&
      fileMatch &&
      url.searchParams.has("downloadToken") &&
      !request.headers.get("Authorization");

    let uid = "";
    if (signedFile) {
      const jobId = fileMatch[1];
      const payload = await verifyDownloadToken(
        url.searchParams.get("downloadToken"),
        env.RENDER_DOWNLOAD_SIGNING_KEY,
        jobId,
        nowMs(overrides),
      );
      if (!payload) {
        throw new HttpError(401, "This download link is invalid or has expired.", "INVALID_DOWNLOAD_TOKEN");
      }
      uid = payload.u;
    } else if (url.pathname.startsWith("/v1/")) {
      const verifier = overrides.verifyToken || ((req) => verifyFirebaseRequest(req, env));
      const verified = await verifier(request);
      uid = typeof verified === "string" ? verified : verified?.uid;
      if (!uid) throw new HttpError(401, "a bearer token is required");
    }

    if (url.pathname === "/v1/assets" && request.method === "POST") {
      response = await handleUploadAsset(request, env, uid, store, bucket, overrides);
    } else if (/^\/v1\/assets\/[^/]+$/.test(url.pathname) && request.method === "GET") {
      const assetId = decodeURIComponent(url.pathname.split("/")[3]);
      response = await handleGetAsset(assetId, uid, store, bucket);
    } else if (url.pathname === "/v1/renders" && request.method === "POST") {
      response = await handleSubmitRender(request, env, uid, store, bucket, ctx, overrides);
    } else if (url.pathname === "/v1/renders" && request.method === "GET") {
      const limit = Number(url.searchParams.get("limit") || 25);
      const jobs = await store.listOwnedJobs(uid, limit);
      const now = nowMs(overrides);
      response = jsonResponse({ jobs: jobs.map((job) => jobView(job, now)) });
    } else if (fileMatch && request.method === "GET") {
      response = await handleDownloadFile(env, uid, fileMatch[1], store, bucket, nowMs(overrides));
    } else if (/^\/v1\/renders\/[^/]+\/(confirm-save|saved)$/.test(url.pathname) && request.method === "POST") {
      const jobId = url.pathname.split("/")[3];
      response = await handleConfirmSaved(request, env, uid, jobId, store, bucket, overrides);
    } else if (/^\/v1\/renders\/[^/]+\/download-url$/.test(url.pathname) && request.method === "POST") {
      const jobId = url.pathname.split("/")[3];
      response = await handleDownloadUrl(request, env, uid, jobId, store, overrides);
    } else if (/^\/v1\/renders\/[^/]+$/.test(url.pathname) && request.method === "GET") {
      const jobId = url.pathname.split("/")[3];
      if (!JOB_ID.test(jobId)) throw new HttpError(404, "job not found");
      const now = nowMs(overrides);
      const job = await store.getOwnedJob(jobId, uid);
      if (!job) throw new HttpError(404, "job not found");
      await enforceRateLimit(env, uid, "general", {
        nowMs: now,
        rateLimiter: overrides.rateLimiter,
      });
      response = jsonResponse(jobView(job, now));
    } else if (/^\/v1\/renders\/[^/]+$/.test(url.pathname) && request.method === "DELETE") {
      const jobId = url.pathname.split("/")[3];
      response = await handleCancelRender(env, uid, jobId, store, ctx, overrides);
    } else {
      throw new HttpError(404, "not found");
    }
    return withCors(response, request, env);
  } catch (error) {
    return withCors(errorResponse(error), request, env);
  }
}

function jobForSlot(job, slotId) {
  return job && job.slot === slotId ? job : null;
}

function isActiveStatus(status) {
  return ACTIVE_STATUSES.includes(status);
}

function publicGatewayJob(job) {
  return {
    ...job,
    owner: job.owner_uid,
    ownerUid: job.owner_uid,
    cancelRequested: Boolean(job.cancel_requested),
    manifest: undefined,
  };
}

export async function handleD1Gateway(request, env, props, deps = {}) {
  try {
    if (!props?.slotId || !props?.token ||
        !constantTimeEqual(request.headers.get("x-render-slot-token") || "", props.token)) {
      throw new HttpError(403, "gateway access denied");
    }
    const store = deps.store || new D1Store(env.RENDER_DB);
    const bucket = deps.bucket || env.RENDER_BUCKET;
    const now = deps.now ? deps.now() : Date.now();
    const url = new URL(request.url);
    const jobMatch = /^\/v1\/jobs\/([^/]+)(?:\/([^/]+))?$/.exec(url.pathname);
    if (!jobMatch) throw new HttpError(404, "not found");
    const jobId = jobMatch[1];
    const action = jobMatch[2] || "get";
    if (!JOB_ID.test(jobId)) throw new HttpError(404, "job not found");
    const job = await store.getJob(jobId);
    if (!job) throw new HttpError(404, "job not found");
    if (job.slot !== props.slotId && !(action === "cancelled" && job.status === "cancelled")) {
      throw new HttpError(403, "job is not assigned to this slot");
    }

    if (request.method === "GET" && action === "get") {
      if (!job.manifest_key) throw new HttpError(409, "job has no manifest");
      const manifestObject = await bucket.get(job.manifest_key);
      if (!manifestObject) throw new HttpError(409, "job manifest is missing from R2");
      let manifest;
      try {
        manifest = JSON.parse(await manifestObject.text());
      } catch {
        throw new HttpError(409, "job manifest is not valid JSON");
      }
      return jsonResponse({ ...publicGatewayJob(job), manifest });
    }

    if (request.method === "POST" && action === "progress") {
      if (!isActiveStatus(job.status) || job.cancel_requested) {
        return jsonResponse(
          {
            ok: false,
            cancelRequested: Boolean(job.cancel_requested) || job.status === "cancelled",
            status: job.status,
          },
          409,
        );
      }
      let body;
      try {
        body = await request.json();
      } catch {
        throw new HttpError(400, "invalid JSON");
      }
      const patch = {};
      if (typeof body.phase === "string") patch.phase = body.phase.slice(0, 64);
      if (typeof body.status === "string" && ["starting", "downloading", "rendering", "finalizing"].includes(body.status)) {
        patch.status = body.status;
      }
      if (Number.isFinite(Number(body.progress))) {
        patch.progress = Math.max(0, Math.min(100, Number(body.progress)));
      }
      for (const [incoming, column] of [
        ["width", "width"], ["height", "height"], ["fps", "fps"],
        ["durationMs", "duration_ms"], ["framesDone", "frames_done"],
        ["totalFrames", "total_frames"],
      ]) {
        if (body[incoming] !== undefined && Number.isFinite(Number(body[incoming]))) {
          patch[column] = Math.max(0, Math.round(Number(body[incoming])));
        }
      }
      if (body.hasAudio !== undefined) patch.has_audio = body.hasAudio ? 1 : 0;
      if (body.startedAt !== undefined) patch.started_at = now;
      const updated = await store.progress(jobId, props.slotId, patch, now, LEASE_MS_PROGRESS);
      if (!updated) {
        const latest = await store.getJob(jobId);
        return jsonResponse(
          {
            ok: false,
            cancelRequested: Boolean(latest?.cancel_requested) || latest?.status === "cancelled",
            status: latest?.status || "missing",
          },
          409,
        );
      }
      return jsonResponse({
        ok: true,
        cancelRequested: Boolean(updated.cancel_requested),
        status: updated.status,
      });
    }

    if (request.method === "POST" && action === "complete") {
      if (!isActiveStatus(job.status) || job.cancel_requested) {
        if (job.status === "completed" && !job.cancel_requested) {
          return jsonResponse({ ok: true, alreadyCompleted: true, job: jobView(job, now) });
        }
        const expected = outputKeyFor(job.owner_uid, job.id);
        if (job.cancel_requested || job.status === "cancelled") {
          try {
            await bucket.delete(expected);
          } catch {
            // Cleanup will retry.
          }
        }
        return jsonResponse(
          { ok: false, cancelRequested: true, status: job.status },
          409,
        );
      }
      let body;
      try {
        body = await request.json();
      } catch {
        throw new HttpError(400, "invalid JSON");
      }
      const expectedKey = outputKeyFor(job.owner_uid, jobId);
      if (job.output_key && job.output_key !== expectedKey) {
        throw new HttpError(409, "job output key mismatch");
      }
      const head = await bucket.head(expectedKey);
      const reportedSize = Number(body.sizeBytes || 0);
      if (!head || head.size < 1024 || (reportedSize > 0 && reportedSize !== head.size)) {
        return jsonResponse({ ok: false, detail: "the uploaded video is missing or incomplete" }, 409);
      }
      const patch = {
        output_key: expectedKey,
        output_content_type: "video/mp4",
        output_size_bytes: head.size,
        size_bytes: head.size,
        duration_ms: Number.isFinite(Number(body.durationMs)) ? Math.round(Number(body.durationMs)) : job.duration_ms,
        total_frames: Number.isFinite(Number(body.frames)) ? Math.round(Number(body.frames)) : job.total_frames,
        frames_done: Number.isFinite(Number(body.frames)) ? Math.round(Number(body.frames)) : job.frames_done,
        elapsed_seconds: Number.isFinite(Number(body.elapsedSeconds)) ? Number(body.elapsedSeconds) : 0,
        has_audio: body.hasAudio ? 1 : 0,
        warnings: JSON.stringify(Array.isArray(body.warnings) ? body.warnings.slice(0, 50) : []),
        width: Number.isFinite(Number(body.width)) ? Math.round(Number(body.width)) : job.width,
        height: Number.isFinite(Number(body.height)) ? Math.round(Number(body.height)) : job.height,
        fps: Number.isFinite(Number(body.fps)) ? Math.round(Number(body.fps)) : job.fps,
        error: "",
      };
      const retentionSeconds = num(env, "RENDER_MP4_RETENTION_SECONDS", DEFAULT_MP4_RETENTION_SECONDS);
      const expiresAt = now + retentionSeconds * 1000;
      const completed = await store.completeJob(jobId, props.slotId, patch, now, expiresAt);
      if (!completed) {
        try {
          await bucket.delete(expectedKey);
        } catch {
          // Cleanup will retry if the object remains.
        }
        const latest = await store.getJob(jobId);
        return jsonResponse({ ok: false, status: latest?.status || "cancelled" }, 409);
      }
      return jsonResponse({ ok: true, job: jobView(completed, now) });
    }

    if (request.method === "POST" && action === "fail") {
      let body = {};
      try {
        body = await request.json();
      } catch {
        // The error text is optional.
      }
      if (!isActiveStatus(job.status)) {
        return jsonResponse({ ok: true, job: jobView(job, now) });
      }
      const error = String(body.error || "the renderer failed").slice(0, 1000);
      const failed = await store.failJob(jobId, props.slotId, error, now);
      if (job.multipart_upload_id) {
        try {
          const upload = bucket.resumeMultipartUpload(outputKeyFor(job.owner_uid, jobId), job.multipart_upload_id);
          await upload.abort();
        } catch {
          // Auto-abort after 7 days is the backstop.
        }
        await store.clearMultipart(jobId, now);
      }
      return jsonResponse({ ok: true, job: jobView(failed || (await store.getJob(jobId)), now) });
    }

    if (request.method === "POST" && action === "cancelled") {
      const updated = await store.finishCancelled(jobId, props.slotId, now);
      if (job.multipart_upload_id) {
        try {
          const upload = bucket.resumeMultipartUpload(outputKeyFor(job.owner_uid, jobId), job.multipart_upload_id);
          await upload.abort();
        } catch {
          // Auto-abort after 7 days is the backstop.
        }
        await store.clearMultipart(jobId, now);
      }
      return jsonResponse({ ok: true, job: jobView(updated, now) });
    }

    throw new HttpError(404, "not found");
  } catch (error) {
    return errorResponse(error);
  }
}

export async function handleR2Gateway(request, env, props, deps = {}) {
  try {
    if (!props?.slotId || !props?.token ||
        !constantTimeEqual(request.headers.get("x-render-slot-token") || "", props.token)) {
      throw new HttpError(403, "gateway access denied");
    }
    const store = deps.store || new D1Store(env.RENDER_DB);
    const bucket = deps.bucket || env.RENDER_BUCKET;
    const now = deps.now ? deps.now() : Date.now();
    const url = new URL(request.url);
    const assetMatch = /^\/v1\/jobs\/([^/]+)\/assets\/([^/]+)$/.exec(url.pathname);
    const uploadMatch = /^\/v1\/jobs\/([^/]+)\/upload\/(start|part|complete|abort)$/.exec(url.pathname);
    if (!assetMatch && !uploadMatch) throw new HttpError(404, "not found");
    const jobId = (assetMatch || uploadMatch)[1];
    if (!JOB_ID.test(jobId)) throw new HttpError(404, "job not found");
    const job = await store.getJob(jobId);
    if (!job) throw new HttpError(404, "job not found");
    if (job.slot !== props.slotId) throw new HttpError(403, "job is not assigned to this slot");

    if (assetMatch && request.method === "GET") {
      const assetId = decodeURIComponent(assetMatch[2]);
      if (!ASSET_ID.test(assetId)) throw new HttpError(404, "asset not found");
      const asset = await store.getOwnedAsset(assetId, job.owner_uid);
      if (!asset) throw new HttpError(404, "asset not found");
      const object = await bucket.get(asset.r2_key);
      if (!object) throw new HttpError(404, "asset not found");
      return new Response(object.body, {
        status: 200,
        headers: {
          "Content-Type": asset.content_type || object.httpMetadata?.contentType || "application/octet-stream",
          "Content-Length": String(object.size),
          "x-asset-extension": asset.extension,
          "Cache-Control": "no-store",
        },
      });
    }

    if (!uploadMatch) throw new HttpError(404, "not found");
    const action = uploadMatch[2];
    const expectedKey = outputKeyFor(job.owner_uid, job.id);

    if (action === "start" && request.method === "POST") {
      if (!isActiveStatus(job.status) || job.cancel_requested) {
        return jsonResponse({ ok: false, cancelRequested: true, status: job.status }, 409);
      }
      if (job.multipart_upload_id) {
        try {
          const old = bucket.resumeMultipartUpload(expectedKey, job.multipart_upload_id);
          await old.abort();
        } catch {
          // A stale upload will be auto-aborted by R2 after seven days.
        }
      }
      const upload = await bucket.createMultipartUpload(expectedKey, {
        httpMetadata: { contentType: "video/mp4" },
        customMetadata: { ownerUid: job.owner_uid, jobId: job.id },
      });
      const updated = await store.setMultipart(jobId, props.slotId, upload.uploadId, now);
      if (!updated) {
        try {
          await upload.abort();
        } catch {
          // Best effort.
        }
        return jsonResponse({ ok: false, cancelRequested: true, status: "cancelled" }, 409);
      }
      return jsonResponse({
        ok: true,
        uploadId: upload.uploadId,
        key: upload.key || expectedKey,
        partSizeBytes: UPLOAD_PART_BYTES,
        contentType: "video/mp4",
      });
    }

    if (action === "part" && request.method === "PUT") {
      if (!isActiveStatus(job.status) || job.cancel_requested) {
        return jsonResponse({ ok: false, cancelRequested: true, status: job.status }, 409);
      }
      const uploadId = url.searchParams.get("uploadId") || "";
      const partNumber = Number(url.searchParams.get("partNumber"));
      if (!uploadId || uploadId !== job.multipart_upload_id) {
        throw new HttpError(409, "multipart upload id does not match");
      }
      if (!Number.isInteger(partNumber) || partNumber < 1 || partNumber > 10000) {
        throw new HttpError(400, "partNumber must be 1-10000");
      }
      const declared = Number(request.headers.get("Content-Length") || 0);
      if (declared > UPLOAD_PART_BYTES) {
        throw new HttpError(413, "upload part is too large");
      }
      const bytes = await request.arrayBuffer();
      if (bytes.byteLength <= 0 || bytes.byteLength > UPLOAD_PART_BYTES) {
        throw new HttpError(413, "upload part has an invalid size");
      }
      const upload = bucket.resumeMultipartUpload(expectedKey, uploadId);
      const part = await upload.uploadPart(partNumber, bytes);
      return jsonResponse({ partNumber: part.partNumber, etag: part.etag });
    }

    if (action === "complete" && request.method === "POST") {
      if (!isActiveStatus(job.status) || job.cancel_requested) {
        try {
          await bucket.delete(expectedKey);
        } catch {
          // Cleanup will retry.
        }
        return jsonResponse({ ok: false, cancelRequested: true, status: job.status }, 409);
      }
      let body;
      try {
        body = await request.json();
      } catch {
        throw new HttpError(400, "invalid JSON");
      }
      if (!body.uploadId || body.uploadId !== job.multipart_upload_id) {
        // A retried complete (for example after a dropped response) can arrive
        // after multipart_upload_id was cleared. Treat it as success only when
        // the verified object for this exact job/owner is already present.
        if (job.output_key === expectedKey) {
          const existing = await bucket.head(expectedKey);
          const wanted = Number(body.sizeBytes || 0);
          if (existing && existing.size >= 1024 && (wanted <= 0 || existing.size === wanted)) {
            return jsonResponse({
              ok: true,
              alreadyCompleted: true,
              key: expectedKey,
              sizeBytes: existing.size,
              etag: existing.etag || "",
            });
          }
        }
        throw new HttpError(409, "multipart upload id does not match");
      }
      if (!Array.isArray(body.parts) || body.parts.length < 1 || body.parts.length > 10000) {
        throw new HttpError(400, "parts are required");
      }
      const parts = body.parts.map((part) => ({
        partNumber: Number(part.partNumber),
        etag: String(part.etag || ""),
      }));
      if (parts.some((part) => !Number.isInteger(part.partNumber) || part.partNumber < 1 || !part.etag)) {
        throw new HttpError(400, "a part is missing its number or etag");
      }
      const upload = bucket.resumeMultipartUpload(expectedKey, body.uploadId);
      const completed = await upload.complete(parts);
      const head = await bucket.head(expectedKey);
      const expectedSize = Number(body.sizeBytes || 0);
      if (!head || head.size < 1024 || (expectedSize > 0 && expectedSize !== head.size)) {
        try {
          await bucket.delete(expectedKey);
        } catch {
          // Best effort.
        }
        throw new HttpError(409, "the completed upload did not match the expected size");
      }
      const prefixObject = await bucket.get(expectedKey, { range: { offset: 0, length: 12 } });
      if (!prefixObject) throw new HttpError(409, "the completed upload could not be verified");
      const prefix = new Uint8Array(await prefixObject.arrayBuffer());
      if (prefix.length < 12 || !MP4_MAGIC.every((byte, index) => prefix[index + 4] === byte)) {
        try {
          await bucket.delete(expectedKey);
        } catch {
          // Best effort.
        }
        throw new HttpError(422, "the completed upload is not a playable MP4");
      }
      const updated = await store.setOutputUploaded(
        jobId,
        props.slotId,
        expectedKey,
        head.size,
        "video/mp4",
        now,
      );
      if (!updated) {
        try {
          await bucket.delete(expectedKey);
        } catch {
          // Cleanup will retry.
        }
        return jsonResponse({ ok: false, cancelRequested: true, status: "cancelled" }, 409);
      }
      return jsonResponse({
        ok: true,
        key: expectedKey,
        sizeBytes: head.size,
        etag: completed?.etag || head.etag || "",
      });
    }

    if (action === "abort" && request.method === "POST") {
      let body = {};
      try {
        body = await request.json();
      } catch {
        // Optional.
      }
      const uploadId = String(body.uploadId || job.multipart_upload_id || "");
      if (!uploadId || uploadId !== job.multipart_upload_id) {
        return jsonResponse({ ok: true, alreadyAborted: true });
      }
      try {
        const upload = bucket.resumeMultipartUpload(expectedKey, uploadId);
        await upload.abort();
      } catch (error) {
        console.error("multipart abort failed", error);
      }
      await store.clearMultipart(jobId, now);
      return jsonResponse({ ok: true });
    }

    throw new HttpError(404, "not found");
  } catch (error) {
    return errorResponse(error);
  }
}

export async function runMaintenance(env, store, bucket, now = Date.now()) {
  let expiredDeleted = 0;
  let deleteFailures = 0;
  const expired = await store.listExpiredOutputs(now);
  for (const job of expired) {
    const expected = outputKeyFor(job.owner_uid, job.id);
    if (!job.output_key || job.output_key !== expected) {
      deleteFailures += 1;
      await store.recordDeletionFailure(job.id, "output key did not match the job owner and id", now);
      continue;
    }
    try {
      await bucket.delete(expected);
      await store.recordDeletionSuccess(job.id, now, "expired");
      expiredDeleted += 1;
    } catch (error) {
      deleteFailures += 1;
      console.error("expired output delete failed", job.id, error);
      await store.recordDeletionFailure(job.id, String(error), now);
    }
  }

  let multipartAborted = 0;
  const pending = await store.listPendingMultipart(20);
  for (const job of pending) {
    const expected = outputKeyFor(job.owner_uid, job.id);
    try {
      const upload = bucket.resumeMultipartUpload(expected, job.multipart_upload_id);
      await upload.abort();
      multipartAborted += 1;
    } catch (error) {
      console.error("abandoned multipart abort failed", job.id, error);
    }
    await store.clearMultipart(job.id, now);
  }
  return { expiredDeleted, deleteFailures, multipartAborted };
}

export async function watchdogStaleJobs(store, bucket, now, maxAttempts = MAX_JOB_ATTEMPTS) {
  const stale = await store.listStaleActive(now);
  let requeued = 0;
  let failed = 0;
  for (const job of stale) {
    const expected = outputKeyFor(job.owner_uid, job.id);
    if (job.multipart_upload_id) {
      try {
        await bucket.resumeMultipartUpload(expected, job.multipart_upload_id).abort();
      } catch {
        // Backstop is R2's seven-day auto-abort.
      }
      await store.clearMultipart(job.id, now);
    }
    // A job that has not completed must not leave an unclaimed object behind.
    if (job.output_key === expected) {
      try {
        await bucket.delete(expected);
      } catch {
        // Expiry cleanup will retry if the job is later completed; this path is
        // for an interrupted render, so a leftover object is not served.
      }
    }
    if (job.cancel_requested) {
      await store.cancelJob(job.id, now);
      continue;
    }
    if (Number(job.attempt || 0) >= maxAttempts) {
      await store.failStale(
        job.id,
        "The render was interrupted before it could finish. Start a new export to try again.",
        now,
      );
      failed += 1;
    } else {
      await store.requeueStale(job.id, now);
      requeued += 1;
    }
  }
  return { stale: stale.length, requeued, failed };
}

export async function dispatchQueued(env, store, now = Date.now()) {
  if (!env?.RENDER_SLOT) return { claimed: 0 };
  const count = Math.max(1, Math.min(4, Math.floor(num(env, "RENDER_SLOT_COUNT", DEFAULT_SLOT_COUNT))));
  let claimed = 0;
  for (let index = 0; index < count; index += 1) {
    const id = env.RENDER_SLOT.idFromName(`render-slot-${index}`);
    const slotId = id.toString();
    const active = await store.getActiveJobForSlot(slotId);
    if (active) continue;
    const job = await store.claimNextQueued(slotId, now, LEASE_MS_START);
    if (!job) continue;
    claimed += 1;
    try {
      const stub = env.RENDER_SLOT.get(id);
      const response = await stub.fetch(
        new Request("https://render-slot/kick", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ jobId: job.id }),
        }),
      );
      if (!response.ok) console.error("slot kick returned", response.status);
    } catch (error) {
      // The lease expires and the watchdog requeues the job.
      console.error("slot kick failed", error);
    }
  }
  return { claimed };
}

export async function runTick(env, store, bucket, now = Date.now()) {
  const maintenance = await runMaintenance(env, store, bucket, now);
  const watchdog = await watchdogStaleJobs(store, bucket, now);
  const dispatch = await dispatchQueued(env, store, now);
  return { maintenance, watchdog, dispatch };
}

export {
  ACTIVE_STATUSES,
  ALARM_INTERVAL_MS,
  DEFAULT_INSTANCE_TYPE,
  SIGNED_DOWNLOAD_TTL_SECONDS,
};
