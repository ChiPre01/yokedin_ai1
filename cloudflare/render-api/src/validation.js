import { HttpError } from "./http.js";
import {
  ALLOWED_MEDIA_EXTENSIONS,
  DEFAULT_MAX_MANIFEST_BYTES,
  MAX_MOVIE_DURATION_MS,
  MAX_STUDIO_DURATION_MS,
  num,
} from "./constants.js";

const ASSET_ID = /^[A-Za-z0-9]{8,64}$/;
const SAFE_ID = /^[A-Za-z0-9_-]{1,128}$/;
const CONTROL_CHARS = /[\x00-\x08\x0b\x0c\x0e-\x1f]/g;
const SUPPORTED_FPS = new Set([12, 15, 24, 25, 30, 50, 60]);

const MAGIC = {
  ".wav": [[0, "RIFF"]],
  ".mp3": [[0, "ID3"], [0, [0xff, 0xfb]], [0, [0xff, 0xf3]], [0, [0xff, 0xf2]]],
  ".m4a": [[4, "ftyp"]],
  ".mp4": [[4, "ftyp"]],
  ".aac": [[0, [0xff, 0xf1]], [0, [0xff, 0xf9]]],
  ".png": [[0, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]]],
  ".jpg": [[0, [0xff, 0xd8, 0xff]]],
  ".jpeg": [[0, [0xff, 0xd8, 0xff]]],
  ".webp": [[0, "RIFF"]],
};

function matches(bytes, offset, expected) {
  if (offset + expected.length > bytes.length) return false;
  if (typeof expected === "string") {
    for (let i = 0; i < expected.length; i += 1) {
      if (bytes[offset + i] !== expected.charCodeAt(i)) return false;
    }
    return true;
  }
  for (let i = 0; i < expected.length; i += 1) {
    if (bytes[offset + i] !== expected[i]) return false;
  }
  return true;
}

function sniffs(extension, bytes) {
  const checks = MAGIC[extension] || [];
  return checks.some(([offset, expected]) => matches(bytes, offset, expected));
}

export function sniffMediaExtension(filename, contentType, bytes) {
  const candidates = [];
  const name = String(filename || "");
  const dot = name.lastIndexOf(".");
  if (dot >= 0) candidates.push(name.slice(dot).toLowerCase());
  const type = String(contentType || "").split(";")[0].trim().toLowerCase();
  const guessed = {
    "audio/wav": ".wav",
    "audio/x-wav": ".wav",
    "audio/mpeg": ".mp3",
    "audio/mp3": ".mp3",
    "audio/mp4": ".m4a",
    "audio/x-m4a": ".m4a",
    "audio/aac": ".aac",
    "video/mp4": ".mp4",
    "image/png": ".png",
    "image/jpeg": ".jpg",
    "image/jpg": ".jpg",
    "image/webp": ".webp",
  }[type];
  if (guessed) candidates.push(guessed);

  for (const candidate of candidates) {
    const extension = candidate === ".jpeg" ? ".jpg" : candidate;
    if (ALLOWED_MEDIA_EXTENSIONS.includes(extension) && sniffs(extension, bytes)) {
      return extension;
    }
  }
  for (const extension of ALLOWED_MEDIA_EXTENSIONS) {
    if (sniffs(extension, bytes)) return extension;
  }
  throw new HttpError(
    415,
    "unsupported file type: upload WAV, MP3, M4A, AAC, MP4, PNG, JPEG or WebP",
  );
}

function cleanText(value) {
  return String(value ?? "").replace(CONTROL_CHARS, "").trim();
}

function validateMediaUrl(value, label) {
  const url = String(value ?? "").trim();
  if (!url) return "";
  if (url.length > 2048) throw new HttpError(422, `invalid manifest: ${label} is too long`);
  let parsed;
  try {
    parsed = new URL(url);
  } catch {
    throw new HttpError(422, `invalid manifest: ${label} is not a valid URL`);
  }
  if (parsed.protocol !== "https:" || !parsed.hostname) {
    throw new HttpError(422, `invalid manifest: ${label} must use https`);
  }
  return url;
}

function validateAssetId(value, label) {
  const id = String(value ?? "").trim();
  if (id && !ASSET_ID.test(id)) {
    throw new HttpError(422, `invalid manifest: ${label} is not a valid asset identifier`);
  }
  return id;
}

function optionalAssetRef(refs, id, purpose, label) {
  const clean = validateAssetId(id, label);
  if (clean) refs.push({ id: clean, purpose });
  return clean;
}

function parseMovieManifest(payload) {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
    throw new HttpError(422, "invalid manifest: the body must be a JSON object");
  }
  if (payload.schemaVersion !== 1) {
    throw new HttpError(422, "invalid manifest: schemaVersion must be 1");
  }
  const output = payload.output;
  if (!output || typeof output !== "object") {
    throw new HttpError(422, "invalid manifest: output is required");
  }
  const width = Number(output.width);
  const height = Number(output.height);
  const fps = Number(output.fps ?? 24);
  const bitrate = Number(output.videoBitrateKbps ?? 4200);
  if (!Number.isInteger(width) || !Number.isInteger(height) || width < 240 || height < 240 ||
      width > 3840 || height > 3840 || width % 2 || height % 2 || width * height > 3840 * 2160) {
    throw new HttpError(422, "invalid manifest: width and height must be even and within 4K");
  }
  if (!SUPPORTED_FPS.has(fps)) throw new HttpError(422, "invalid manifest: fps is not supported");
  if (!Number.isFinite(bitrate) || bitrate < 400 || bitrate > 20000) {
    throw new HttpError(422, "invalid manifest: videoBitrateKbps is out of range");
  }
  const scenes = payload.scenes;
  if (!Array.isArray(scenes) || scenes.length < 1 || scenes.length > 48) {
    throw new HttpError(422, "invalid manifest: scenes must have 1-48 entries");
  }

  const refs = [];
  const indexes = new Set();
  let totalMs = 0;
  for (const [position, scene] of scenes.entries()) {
    if (!scene || typeof scene !== "object") {
      throw new HttpError(422, `invalid manifest: scene ${position} is not an object`);
    }
    const index = Number(scene.index);
    if (!Number.isInteger(index) || index < 0 || index > 255 || indexes.has(index)) {
      throw new HttpError(422, "invalid manifest: scene indexes must be unique numbers 0-255");
    }
    indexes.add(index);
    const duration = Number(scene.durationMs);
    if (!Number.isFinite(duration) || duration < 500 || duration > 120000) {
      throw new HttpError(422, "invalid manifest: scene duration is out of range");
    }
    validateMediaUrl(scene.imageUrl, `scene ${index} imageUrl`);
    optionalAssetRef(refs, scene.imageAssetId, `scene ${index} image`, `scene ${index} imageAssetId`);
    if (scene.characters !== undefined && !Array.isArray(scene.characters)) {
      throw new HttpError(422, "invalid manifest: characters must be a list");
    }
    if ((scene.characters || []).length > 6) {
      throw new HttpError(422, "invalid manifest: a scene may have at most 6 characters");
    }
    for (const character of scene.characters || []) {
      if (!character || typeof character !== "object") {
        throw new HttpError(422, "invalid manifest: a character is not an object");
      }
      if (character.portraitUrl) validateMediaUrl(character.portraitUrl, "portraitUrl");
      optionalAssetRef(
        refs,
        character.portraitAssetId,
        `scene ${index} portrait`,
        "portraitAssetId",
      );
    }
    if (scene.dialogue !== undefined && !Array.isArray(scene.dialogue)) {
      throw new HttpError(422, "invalid manifest: dialogue must be a list");
    }
    if ((scene.dialogue || []).length > 16) {
      throw new HttpError(422, "invalid manifest: a scene may have at most 16 dialogue lines");
    }
    let longestLine = 0;
    for (const line of scene.dialogue || []) {
      if (!line || typeof line !== "object") {
        throw new HttpError(422, "invalid manifest: a dialogue line is not an object");
      }
      if (line.audioUrl) validateMediaUrl(line.audioUrl, "audioUrl");
      optionalAssetRef(refs, line.audioAssetId, `scene ${index} line`, "audioAssetId");
      const end = Number(line.startMs || 0) + Number(line.durationMs || 0);
      if (!Number.isFinite(end) || end < 0) {
        throw new HttpError(422, "invalid manifest: dialogue timing is invalid");
      }
      longestLine = Math.max(longestLine, end);
    }
    if (longestLine > duration + 1000) {
      throw new HttpError(422, "invalid manifest: dialogue runs past the end of the scene");
    }
    totalMs += Math.max(500, duration, longestLine);
  }
  if (totalMs > MAX_MOVIE_DURATION_MS) {
    throw new HttpError(422, `invalid manifest: movie is longer than ${MAX_MOVIE_DURATION_MS} ms`);
  }

  const audio = payload.audio && typeof payload.audio === "object" ? payload.audio : {};
  if (audio.dialogueUrl) validateMediaUrl(audio.dialogueUrl, "dialogueUrl");
  if (audio.musicUrl) validateMediaUrl(audio.musicUrl, "musicUrl");
  optionalAssetRef(refs, audio.dialogueAssetId, "dialogue mix", "dialogueAssetId");
  optionalAssetRef(refs, audio.musicAssetId, "music", "musicAssetId");
  if (audio.narration !== undefined && !Array.isArray(audio.narration)) {
    throw new HttpError(422, "invalid manifest: narration must be a list");
  }
  for (const [index, cue] of (audio.narration || []).entries()) {
    if (!cue || typeof cue !== "object") {
      throw new HttpError(422, "invalid manifest: narration cue is not an object");
    }
    if (cue.audioUrl) validateMediaUrl(cue.audioUrl, "narration audioUrl");
    optionalAssetRef(refs, cue.audioAssetId, `narration ${index}`, "narration audioAssetId");
  }

  return {
    kind: "movie",
    refs,
    title: cleanText(payload.title).slice(0, 200) || "Yoked In movie",
    movieId: SAFE_ID.test(String(payload.movieId || "")) ? String(payload.movieId) : "",
    width,
    height,
    fps,
    durationMs: totalMs,
  };
}

function parseStudioManifest(payload) {
  if (payload.schemaVersion !== undefined && payload.schemaVersion !== 1) {
    throw new HttpError(422, "invalid manifest: schemaVersion must be 1");
  }
  const output = payload.output && typeof payload.output === "object" ? payload.output : payload;
  const width = Number(output.width ?? 1080);
  const height = Number(output.height ?? 1920);
  const fps = Number(output.fps ?? 30);
  const durationMs = Number(payload.durationMs);
  if (!Number.isInteger(width) || !Number.isInteger(height) || width < 64 || height < 64 ||
      width > 3840 || height > 3840 || width % 2 || height % 2) {
    throw new HttpError(422, "invalid manifest: width and height must be even and within 4K");
  }
  if (!Number.isFinite(fps) || fps < 6 || fps > 60) {
    throw new HttpError(422, "invalid manifest: fps must be 6-60");
  }
  if (!Number.isFinite(durationMs) || durationMs < 200 || durationMs > MAX_STUDIO_DURATION_MS) {
    throw new HttpError(422, "invalid manifest: durationMs is out of range");
  }
  if (Math.ceil(durationMs * fps / 1000) > 108000) {
    throw new HttpError(422, "invalid manifest: the project has too many frames");
  }
  const tracks = payload.tracks;
  if (!Array.isArray(tracks) || tracks.length < 1 || tracks.length > 24) {
    throw new HttpError(422, "invalid manifest: tracks must have 1-24 entries");
  }
  let clipTotal = 0;
  for (const track of tracks) {
    if (!track || typeof track !== "object") {
      throw new HttpError(422, "invalid manifest: a track is not an object");
    }
    if (track.clips !== undefined && !Array.isArray(track.clips)) {
      throw new HttpError(422, "invalid manifest: track clips must be a list");
    }
    clipTotal += (track.clips || []).length;
  }
  if (clipTotal > 2000) {
    throw new HttpError(422, "invalid manifest: the project has too many clips");
  }

  const refs = [];
  if (payload.assets !== undefined && (typeof payload.assets !== "object" || Array.isArray(payload.assets) || payload.assets === null)) {
    throw new HttpError(422, "invalid manifest: assets must be an object");
  }
  for (const [localId, assetId] of Object.entries(payload.assets || {})) {
    if (!SAFE_ID.test(localId)) continue;
    optionalAssetRef(refs, assetId, `media ${localId}`, "assets");
  }
  optionalAssetRef(refs, payload.audioAssetId, "studio audio mix", "audioAssetId");

  return {
    kind: "studio",
    refs,
    title: cleanText(payload.title).slice(0, 200) || "Yoked In Studio",
    movieId: "",
    width,
    height,
    fps,
    durationMs,
  };
}

export function validateManifest(payload) {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
    throw new HttpError(422, "invalid manifest: the body must be a JSON object");
  }
  if (payload.kind === "studio") return parseStudioManifest(payload);
  return parseMovieManifest(payload);
}

export function maxManifestBytes(env) {
  return num(env, "RENDER_MAX_MANIFEST_BYTES", DEFAULT_MAX_MANIFEST_BYTES);
}

export function maxUploadBytes(env) {
  return num(env, "RENDER_MAX_UPLOAD_BYTES", 64 * 1024 * 1024);
}

export function safeDownloadFilename(title) {
  const safe = String(title || "yoked_in_movie")
    .replace(/[^A-Za-z0-9 _-]/g, "")
    .trim()
    .replace(/\s+/g, "_")
    .slice(0, 60);
  return `${safe || "yoked_in_movie"}.mp4`;
}

export function isIssuedAssetId(value) {
  return ASSET_ID.test(String(value || ""));
}
