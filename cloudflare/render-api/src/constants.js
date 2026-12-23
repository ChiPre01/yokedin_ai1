export const SERVICE_NAME = "yokedin-render-api";

export const ACTIVE_STATUSES = [
  "starting",
  "downloading",
  "rendering",
  "finalizing",
];

export const TERMINAL_STATUSES = ["completed", "failed", "cancelled"];

export const DEFAULT_MAX_RENDER_SECONDS = 1800;
export const DEFAULT_MP4_RETENTION_SECONDS = 7200;
export const DEFAULT_DOWNLOAD_LEASE_SECONDS = 900;
export const DEFAULT_MAX_UPLOAD_BYTES = 64 * 1024 * 1024;
export const DEFAULT_MAX_MANIFEST_BYTES = 4 * 1024 * 1024;
export const DEFAULT_SLOT_COUNT = 2;
export const DEFAULT_INSTANCE_TYPE = "standard-2";

export const MAX_MOVIE_DURATION_MS = 600000; // 10 minutes, existing movie manifest cap
export const MAX_STUDIO_DURATION_MS = 1800000; // 30 minutes, existing Studio manifest cap

export const UPLOAD_PART_BYTES = 8 * 1024 * 1024; // below the 100 MiB container outbound limit
export const LEASE_MS_PROGRESS = 120000; // container heartbeat window
export const LEASE_MS_START = 180000; // startup/download grace window
export const MAX_JOB_ATTEMPTS = 2;
export const ALARM_INTERVAL_MS = 60000;
export const SLOT_ALARM_INTERVAL_MS = 20000;
export const SIGNED_DOWNLOAD_TTL_SECONDS = 300;

export const ALLOWED_IMAGE_EXTENSIONS = [".png", ".jpg", ".jpeg", ".webp"];
export const ALLOWED_MEDIA_EXTENSIONS = [
  ".wav",
  ".mp3",
  ".m4a",
  ".mp4",
  ".aac",
  ".png",
  ".jpg",
  ".jpeg",
  ".webp",
];

export function num(env, key, fallback) {
  const value = Number(env?.[key]);
  return Number.isFinite(value) && value > 0 ? value : fallback;
}

export function outputKeyFor(ownerUid, jobId) {
  return `render-outputs/${ownerUid}/${jobId}.mp4`;
}

/**
 * Older releases stored outputs at render-outputs/<uid>/<jobId>.mp4.
 * Completed jobs that predate attempt-specific keys stay readable and
 * deletable through this legacy path, but new writes always use outputKeyFor.
 */
export function legacyOutputKeyFor(ownerUid, jobId) {
  return `render-outputs/${ownerUid}/${jobId}.mp4`;
}

export function outputKeyMatches(ownerUid, jobId, attempt, key, options = {}) {
  if (!key) return false;
  if (key === outputKeyFor(ownerUid, jobId, attempt)) return true;
  return Boolean(options.allowLegacy) && key === legacyOutputKeyFor(ownerUid, jobId);
}

export function manifestKeyFor(ownerUid, jobId) {
  return `render-manifests/${ownerUid}/${jobId}.json`;
}

export function inputKeyFor(ownerUid, assetId, extension) {
  return `render-inputs/${ownerUid}/${assetId}${extension}`;
}
