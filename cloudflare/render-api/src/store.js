import { ACTIVE_STATUSES, TERMINAL_STATUSES } from "./constants.js";

const JOB_COLUMNS = new Set([
  "id", "owner_uid", "status", "phase", "progress", "error", "warnings", "kind", "title", "movie_id",
  "width", "height", "fps", "duration_ms", "frames_done", "total_frames",
  "size_bytes", "elapsed_seconds", "has_audio", "manifest_key", "slot", "attempt",
  "lease_expires_at", "cancel_requested", "output_key", "output_content_type", "output_size_bytes",
  "multipart_upload_id", "upload_started_at", "created_at", "updated_at",
  "started_at", "finished_at", "completed_at", "expires_at", "download_state",
  "download_lease_expires_at", "download_confirmed_at", "deleted_at",
  "deletion_reason", "deletion_attempts", "last_delete_error",
]);

const ACTIVE_SQL = ACTIVE_STATUSES.map((status) => `'${status}'`).join(", ");
const TERMINAL_SQL = TERMINAL_STATUSES.map((status) => `'${status}'`).join(", ");

function firstRow(result) {
  if (!result) return null;
  if (Array.isArray(result.results)) return result.results[0] || null;
  if (Array.isArray(result)) return result[0] || null;
  return result;
}

export function allowedPatch(patch) {
  const columns = [];
  const values = [];
  for (const [key, value] of Object.entries(patch || {})) {
    if (!JOB_COLUMNS.has(key)) continue;
    columns.push(key);
    values.push(value === undefined ? null : value);
  }
  return { columns, values };
}

/**
 * D1-backed store. All persistent job state, ownership and download state live
 * here. The container never talks to D1 directly; it uses the signed gateway.
 */
export class D1Store {
  constructor(db) {
    this.db = db;
  }

  async createAsset(asset) {
    await this.db
      .prepare(
        `INSERT INTO assets (id, owner_uid, r2_key, extension, content_type,
                             original_name, size_bytes, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(
        asset.id,
        asset.ownerUid,
        asset.r2Key,
        asset.extension,
        asset.contentType || "",
        asset.originalName || "",
        asset.sizeBytes || 0,
        asset.createdAt,
      )
      .run();
    return this.getOwnedAsset(asset.id, asset.ownerUid);
  }

  async getOwnedAsset(id, ownerUid) {
    const row = await this.db
      .prepare("SELECT * FROM assets WHERE id = ? AND owner_uid = ?")
      .bind(id, ownerUid)
      .first();
    return row || null;
  }

  async createJob(job) {
    const assigned = {
      status: "queued",
      phase: "queued",
      progress: 0,
      error: "",
      warnings: "[]",
      slot: "",
      attempt: 0,
      cancel_requested: 0,
      output_key: "",
      output_content_type: "video/mp4",
      output_size_bytes: 0,
      multipart_upload_id: "",
      download_state: "none",
      deleted_at: null,
      deletion_reason: "",
      deletion_attempts: 0,
      last_delete_error: "",
      ...job,
    };
    const columns = Object.keys(assigned).filter((key) => JOB_COLUMNS.has(key));
    const placeholders = columns.map(() => "?").join(", ");
    await this.db
      .prepare(
        `INSERT INTO renders (${columns.join(", ")}) VALUES (${placeholders})`,
      )
      .bind(...columns.map((key) => assigned[key]))
      .run();
    return this.getJob(assigned.id);
  }

  async getJob(id) {
    const row = await this.db
      .prepare("SELECT * FROM renders WHERE id = ?")
      .bind(id)
      .first();
    return row || null;
  }

  async getOwnedJob(id, ownerUid) {
    const row = await this.db
      .prepare("SELECT * FROM renders WHERE id = ? AND owner_uid = ?")
      .bind(id, ownerUid)
      .first();
    return row || null;
  }

  async listOwnedJobs(ownerUid, limit = 25) {
    const capped = Math.max(1, Math.min(200, Number(limit) || 25));
    const result = await this.db
      .prepare(
        `SELECT * FROM renders WHERE owner_uid = ?
         ORDER BY created_at DESC LIMIT ?`,
      )
      .bind(ownerUid, capped)
      .all();
    return result?.results || [];
  }

  async updateJob(id, patch) {
    const { columns, values } = allowedPatch(patch);
    if (!columns.length) return this.getJob(id);
    const assignments = columns.map((column) => `${column} = ?`).join(", ");
    await this.db
      .prepare(`UPDATE renders SET ${assignments} WHERE id = ?`)
      .bind(...values, id)
      .run();
    return this.getJob(id);
  }

  async claimNextQueued(slotId, now, leaseMs) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET status = 'starting', phase = 'starting', slot = ?, attempt = attempt + 1,
             updated_at = ?, lease_expires_at = ?, error = ''
         WHERE id = (
           SELECT id FROM renders
           WHERE status = 'queued' AND cancel_requested = 0
           ORDER BY created_at ASC LIMIT 1
         )
         RETURNING *`,
      )
      .bind(slotId, now, now + leaseMs)
      .all();
    return firstRow(result);
  }

  async getActiveJobForSlot(slotId) {
    const row = await this.db
      .prepare(
        `SELECT * FROM renders
         WHERE slot = ? AND status IN (${ACTIVE_SQL})
         ORDER BY created_at ASC LIMIT 1`,
      )
      .bind(slotId)
      .first();
    return row || null;
  }

  async progress(jobId, slotId, patch, now, leaseMs) {
    const clean = { ...patch };
    delete clean.id;
    delete clean.owner_uid;
    delete clean.slot;
    const { columns, values } = allowedPatch(clean);
    const assignments = [
      ...columns.map((column) => `${column} = ?`),
      "lease_expires_at = ?",
      "updated_at = ?",
    ];
    const result = await this.db
      .prepare(
        `UPDATE renders SET ${assignments.join(", ")}
         WHERE id = ? AND slot = ? AND status IN (${ACTIVE_SQL})
         RETURNING *`,
      )
      .bind(...values, now + leaseMs, now, jobId, slotId)
      .all();
    return firstRow(result);
  }

  async completeJob(jobId, slotId, patch, now, expiresAt) {
    const clean = { ...patch };
    delete clean.id;
    delete clean.owner_uid;
    delete clean.slot;
    const { columns, values } = allowedPatch(clean);
    const assignments = [
      ...columns.map((column) => `${column} = ?`),
      "status = 'completed'",
      "phase = 'completed'",
      "progress = 100",
      "cancel_requested = 0",
      "finished_at = ?",
      "completed_at = ?",
      "expires_at = ?",
      "download_state = 'pending'",
      "download_lease_expires_at = NULL",
      "updated_at = ?",
    ];
    const result = await this.db
      .prepare(
        `UPDATE renders SET ${assignments.join(", ")}
         WHERE id = ? AND slot = ? AND status IN (${ACTIVE_SQL})
           AND cancel_requested = 0
         RETURNING *`,
      )
      .bind(...values, now, now, expiresAt, now, jobId, slotId)
      .all();
    return firstRow(result);
  }

  async failJob(jobId, slotId, error, now) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET status = CASE WHEN cancel_requested = 1 THEN 'cancelled' ELSE 'failed' END,
             phase = CASE WHEN cancel_requested = 1 THEN 'cancelled' ELSE 'failed' END,
             error = CASE WHEN cancel_requested = 1 THEN '' ELSE ? END,
             finished_at = ?, updated_at = ?
         WHERE id = ? AND slot = ? AND status IN (${ACTIVE_SQL})
         RETURNING *`,
      )
      .bind(error, now, now, jobId, slotId)
      .all();
    return firstRow(result);
  }

  async finishCancelled(jobId, slotId, now) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET status = 'cancelled', phase = 'cancelled', cancel_requested = 1,
             finished_at = COALESCE(finished_at, ?), updated_at = ?,
             multipart_upload_id = ''
         WHERE id = ? AND (slot = ? OR slot = '') AND status NOT IN (${TERMINAL_SQL})
         RETURNING *`,
      )
      .bind(now, now, jobId, slotId)
      .all();
    return firstRow(result) || this.getJob(jobId);
  }

  async cancelJob(jobId, now) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET status = 'cancelled', phase = 'cancelled', cancel_requested = 1,
             finished_at = COALESCE(finished_at, ?), updated_at = ?
         WHERE id = ? AND status NOT IN (${TERMINAL_SQL})
         RETURNING *`,
      )
      .bind(now, now, jobId)
      .all();
    return firstRow(result) || this.getJob(jobId);
  }

  async listStaleActive(now, limit = 20) {
    const result = await this.db
      .prepare(
        `SELECT * FROM renders
         WHERE status IN (${ACTIVE_SQL})
           AND (lease_expires_at IS NULL OR lease_expires_at < ?)
         ORDER BY created_at ASC LIMIT ?`,
      )
      .bind(now, Math.max(1, Math.min(100, limit)))
      .all();
    return result?.results || [];
  }

  async requeueStale(jobId, now) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET status = 'queued', phase = 'queued', slot = '', lease_expires_at = NULL,
             multipart_upload_id = '', updated_at = ?, error = ''
         WHERE id = ? AND status IN (${ACTIVE_SQL}) AND cancel_requested = 0
         RETURNING *`,
      )
      .bind(now, jobId)
      .all();
    return firstRow(result);
  }

  async failStale(jobId, error, now) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET status = CASE WHEN cancel_requested = 1 THEN 'cancelled' ELSE 'failed' END,
             phase = CASE WHEN cancel_requested = 1 THEN 'cancelled' ELSE 'failed' END,
             error = CASE WHEN cancel_requested = 1 THEN '' ELSE ? END,
             finished_at = ?, updated_at = ?,
             lease_expires_at = NULL
         WHERE id = ? AND status IN (${ACTIVE_SQL})
         RETURNING *`,
      )
      .bind(error, now, now, jobId)
      .all();
    return firstRow(result);
  }

  async setOutputUploaded(jobId, slotId, outputKey, sizeBytes, contentType, now) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET output_key = ?, output_size_bytes = ?, output_content_type = ?,
             multipart_upload_id = '', updated_at = ?
         WHERE id = ? AND slot = ? AND status IN (${ACTIVE_SQL})
         RETURNING *`,
      )
      .bind(outputKey, sizeBytes, contentType, now, jobId, slotId)
      .all();
    return firstRow(result);
  }

  async setMultipart(jobId, slotId, uploadId, now) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET multipart_upload_id = ?, upload_started_at = ?, updated_at = ?
         WHERE id = ? AND slot = ? AND status IN (${ACTIVE_SQL})
           AND cancel_requested = 0
         RETURNING *`,
      )
      .bind(uploadId, now, now, jobId, slotId)
      .all();
    return firstRow(result);
  }

  async listPendingMultipart(limit = 20) {
    const result = await this.db
      .prepare(
        `SELECT * FROM renders
         WHERE multipart_upload_id != '' AND status IN (${TERMINAL_SQL})
         ORDER BY updated_at ASC LIMIT ?`,
      )
      .bind(Math.max(1, Math.min(100, limit)))
      .all();
    return result?.results || [];
  }

  async clearMultipart(jobId, now) {
    await this.db
      .prepare(
        "UPDATE renders SET multipart_upload_id = '', updated_at = ? WHERE id = ?",
      )
      .bind(now, jobId)
      .run();
  }

  async setDownloadLease(jobId, ownerUid, leaseExpiresAt, now) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET download_lease_expires_at = ?,
             download_state = CASE WHEN download_state = 'saved' THEN 'saved' ELSE 'downloading' END,
             updated_at = ?
         WHERE id = ? AND owner_uid = ? AND status = 'completed' AND deleted_at IS NULL
         RETURNING *`,
      )
      .bind(leaseExpiresAt, now, jobId, ownerUid)
      .all();
    return firstRow(result);
  }

  async confirmSaved(jobId, ownerUid, now, reason = "saved") {
    // Guard against a race with expiry maintenance: a row already deleted for
    // any reason other than "saved" (for example "expired" or "missing") must
    // never be reclassified as saved. A row already saved stays idempotent and
    // keeps its original deletion timestamp.
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET download_state = 'saved',
             download_confirmed_at = COALESCE(download_confirmed_at, ?),
             deleted_at = COALESCE(deleted_at, ?),
             deletion_reason = CASE WHEN deletion_reason = '' THEN ? ELSE deletion_reason END,
             download_lease_expires_at = NULL,
             updated_at = ?
         WHERE id = ? AND owner_uid = ? AND status = 'completed'
           AND (deleted_at IS NULL OR deletion_reason = 'saved')
           AND deletion_reason IN ('', 'saved')
         RETURNING *`,
      )
      .bind(now, now, reason, now, jobId, ownerUid)
      .all();
    return firstRow(result);
  }

  async listExpiredOutputs(now, limit = 50) {
    const result = await this.db
      .prepare(
        `SELECT * FROM renders
         WHERE status = 'completed' AND deleted_at IS NULL AND output_key != ''
           AND expires_at IS NOT NULL AND expires_at <= ?
           AND (download_lease_expires_at IS NULL OR download_lease_expires_at <= ?)
         ORDER BY expires_at ASC LIMIT ?`,
      )
      .bind(now, now, Math.max(1, Math.min(200, limit)))
      .all();
    return result?.results || [];
  }

  async recordDeletionSuccess(jobId, now, reason) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET deleted_at = COALESCE(deleted_at, ?),
             deletion_reason = CASE WHEN deletion_reason = '' THEN ? ELSE deletion_reason END,
             deletion_attempts = deletion_attempts + 1,
             last_delete_error = '',
             download_lease_expires_at = NULL,
             updated_at = ?
         WHERE id = ?
         RETURNING *`,
      )
      .bind(now, reason, now, jobId)
      .all();
    return firstRow(result);
  }

  async recordDeletionFailure(jobId, error, now) {
    const result = await this.db
      .prepare(
        `UPDATE renders
         SET deletion_attempts = deletion_attempts + 1,
             last_delete_error = ?, updated_at = ?
         WHERE id = ? AND deleted_at IS NULL
         RETURNING *`,
      )
      .bind(String(error).slice(0, 500), now, jobId)
      .all();
    return firstRow(result);
  }
}
