import { HttpError } from "../src/http.js";
import { D1Store } from "../src/store.js";

/** A D1Store backed by the tiny in-memory FakeD1 SQL implementation below. */
export function makeStore() {
  const db = new FakeD1();
  const store = new D1Store(db);
  store.renders = db.renders;
  store.assets = db.assets;
  return store;
}

const RENDER_DEFAULTS = {
  id: "",
  owner_uid: "",
  status: "queued",
  phase: "queued",
  progress: 0,
  error: "",
  warnings: "[]",
  kind: "movie",
  title: "",
  movie_id: "",
  width: 0,
  height: 0,
  fps: 0,
  duration_ms: 0,
  frames_done: 0,
  total_frames: 0,
  size_bytes: 0,
  elapsed_seconds: 0,
  has_audio: 0,
  manifest_key: "",
  slot: "",
  attempt: 0,
  lease_expires_at: null,
  cancel_requested: 0,
  output_key: "",
  output_content_type: "video/mp4",
  output_size_bytes: 0,
  multipart_upload_id: "",
  upload_started_at: null,
  created_at: 0,
  updated_at: 0,
  started_at: null,
  finished_at: null,
  completed_at: null,
  expires_at: null,
  download_state: "none",
  download_lease_expires_at: null,
  download_confirmed_at: null,
  deleted_at: null,
  deletion_reason: "",
  deletion_attempts: 0,
  last_delete_error: "",
};

function splitTopLevel(text, separator) {
  const parts = [];
  let start = 0;
  let depth = 0;
  let quoted = false;
  for (let index = 0; index < text.length; index += 1) {
    const char = text[index];
    if (char === "'") {
      if (quoted && text[index + 1] === "'") index += 1;
      else quoted = !quoted;
    } else if (!quoted) {
      if (char === "(") depth += 1;
      else if (char === ")") depth -= 1;
      else if (depth === 0 && text.slice(index, index + separator.length).toUpperCase() === separator.toUpperCase()) {
        parts.push(text.slice(start, index).trim());
        index += separator.length - 1;
        start = index + 1;
      }
    }
  }
  parts.push(text.slice(start).trim());
  return parts.filter((part) => part.length > 0);
}

function stripOuterParens(text) {
  let value = text.trim();
  while (value.startsWith("(") && value.endsWith(")")) {
    let depth = 0;
    let quoted = false;
    let closesAtEnd = true;
    for (let index = 0; index < value.length; index += 1) {
      const char = value[index];
      if (char === "'") quoted = !quoted;
      else if (!quoted) {
        if (char === "(") depth += 1;
        else if (char === ")") {
          depth -= 1;
          if (depth === 0 && index < value.length - 1) {
            closesAtEnd = false;
            break;
          }
        }
      }
    }
    if (!closesAtEnd) break;
    value = value.slice(1, -1).trim();
  }
  return value;
}

function parseLiteral(raw) {
  const text = raw.trim();
  if (/^'.*'$/.test(text) && text.length >= 2) {
    return text.slice(1, -1).replace(/''/g, "'");
  }
  if (/^NULL$/i.test(text)) return null;
  if (/^-?\d+(\.\d+)?$/.test(text)) return Number(text);
  return text;
}

function evalCondition(condition, row, args) {
  const clean = stripOuterParens(condition);
  const orParts = splitTopLevel(clean, " OR ");
  if (orParts.length > 1) {
    let result = false;
    for (const part of orParts) {
      if (evalCondition(part, row, args)) result = true;
    }
    return result;
  }
  const andParts = splitTopLevel(clean, " AND ");
  if (andParts.length > 1) {
    let result = true;
    for (const part of andParts) {
      if (!evalCondition(part, row, args)) result = false;
    }
    return result;
  }
  let match = clean.match(/^([A-Za-z_][A-Za-z0-9_]*)\s+(NOT\s+)?IN\s*\((.+)\)$/i);
  if (match) {
    const column = match[1];
    const values = splitTopLevel(match[3], ",").map(parseLiteral);
    const included = values.includes(row[column]);
    return match[2] ? !included : included;
  }
  if (/^([A-Za-z_][A-Za-z0-9_]*)\s+IS\s+NULL$/i.test(clean)) {
    const column = clean.split(/\s+/)[0];
    return row[column] === null || row[column] === undefined;
  }
  if (/^([A-Za-z_][A-Za-z0-9_]*)\s+IS\s+NOT\s+NULL$/i.test(clean)) {
    const column = clean.split(/\s+/)[0];
    return row[column] !== null && row[column] !== undefined;
  }
  match = clean.match(/^([A-Za-z_][A-Za-z0-9_]*)\s*(<=|>=|!=|=|<|>)\s*(.+)$/);
  if (match) {
    const column = match[1];
    const operator = match[2];
    const raw = match[3].trim();
    const right = raw === "?" ? args.shift() : parseLiteral(raw);
    const left = row[column];
    switch (operator) {
      case "=":
        return left === right;
      case "!=":
        return left !== right;
      case "<":
        return left !== null && left < right;
      case "<=":
        return left !== null && left <= right;
      case ">":
        return left !== null && left > right;
      case ">=":
        return left !== null && left >= right;
      default:
        return false;
    }
  }
  throw new Error(`FakeD1 cannot evaluate condition: ${condition}`);
}

function evalExpr(expr, row, args) {
  const text = expr.trim();
  if (text === "?") return args.shift();
  if (/^COALESCE\(([A-Za-z_][A-Za-z0-9_]*),\s*\?\)$/i.test(text)) {
    const column = text.match(/^COALESCE\(([A-Za-z_][A-Za-z0-9_]*),\s*\?\)$/i)[1];
    const fallback = args.shift();
    return row[column] === null || row[column] === undefined ? fallback : row[column];
  }
  const caseSimple = text.match(/^CASE\s+WHEN\s+(.+?)\s+THEN\s+(.+?)\s+ELSE\s+(.+?)\s+END$/i);
  if (caseSimple) {
    // All CASE statements used by the store keep any placeholder in ELSE.
    let thenValue;
    let elseValue;
    const thenRaw = caseSimple[2].trim();
    const elseRaw = caseSimple[3].trim();
    if (thenRaw === "?") thenValue = args.shift();
    else if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(thenRaw) && Object.prototype.hasOwnProperty.call(row, thenRaw)) {
      thenValue = row[thenRaw];
    } else thenValue = parseLiteral(thenRaw);
    if (elseRaw === "?") elseValue = args.shift();
    else if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(elseRaw) && Object.prototype.hasOwnProperty.call(row, elseRaw)) {
      elseValue = row[elseRaw];
    } else elseValue = parseLiteral(elseRaw);
    return evalCondition(caseSimple[1], row, []) ? thenValue : elseValue;
  }
  const increment = text.match(/^([A-Za-z_][A-Za-z0-9_]*)\s*\+\s*(\d+)$/);
  if (increment) {
    return Number(row[increment[1]] || 0) + Number(increment[2]);
  }
  if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(text) && Object.prototype.hasOwnProperty.call(row, text)) {
    return row[text];
  }
  return parseLiteral(text);
}

function parseSet(sql, args) {
  const setStart = sql.indexOf(" SET ");
  const whereStart = sql.indexOf(" WHERE ");
  if (setStart < 0) throw new Error(`No SET in ${sql}`);
  const clause = sql.slice(setStart + 5, whereStart < 0 ? undefined : whereStart);
  const assignments = splitTopLevel(clause, ",").map((piece) => {
    const eq = piece.indexOf("=");
    return {
      column: piece.slice(0, eq).trim(),
      expr: piece.slice(eq + 1).trim(),
    };
  });
  const where = whereStart < 0 ? "" : sql.slice(whereStart + 7);
  const whereClause = where.replace(/\s+ORDER BY[\s\S]*$/i, "").replace(/\s+RETURNING[\s\S]*$/i, "").trim();
  const orderMatch = where.match(/ORDER BY\s+([A-Za-z_][A-Za-z0-9_]*)\s+(ASC|DESC)/i);
  const limitMatch = where.match(/LIMIT\s+(\?|\d+)/i);
  return { assignments, whereClause, orderMatch, limitMatch };
}

class FakeStatement {
  constructor(db, sql, args = []) {
    this.db = db;
    this.sql = sql.replace(/\s+/g, " ").trim();
    this.args = args;
  }

  bind(...args) {
    return new FakeStatement(this.db, this.sql, args);
  }

  async first() {
    const rows = this._execute("first");
    return rows[0] || null;
  }

  async all() {
    return { results: this._execute("all") };
  }

  async run() {
    this._execute("run");
    return { success: true, meta: {} };
  }

  _execute(mode) {
    const sql = this.sql;
    const args = [...this.args];
    if (/^SELECT \* FROM assets WHERE /i.test(sql)) {
      const where = sql.match(/WHERE (.+)$/i)[1].replace(/\s+LIMIT.*$/i, "");
      return [...this.db.assets.values()].filter((row) => evalCondition(where, row, args));
    }
    if (/^INSERT INTO assets /i.test(sql)) {
      const match = sql.match(/INSERT INTO assets \(([^)]+)\) VALUES \(([^)]+)\)/i);
      const columns = match[1].split(",").map((c) => c.trim());
      const row = {};
      columns.forEach((column, index) => { row[column] = args[index]; });
      this.db.assets.set(row.id, row);
      return [];
    }
    if (/^INSERT INTO renders /i.test(sql)) {
      const match = sql.match(/INSERT INTO renders \(([^)]+)\) VALUES \(([^)]+)\)/i);
      const columns = match[1].split(",").map((c) => c.trim());
      const row = { ...RENDER_DEFAULTS };
      columns.forEach((column, index) => { row[column] = args[index]; });
      this.db.renders.set(row.id, row);
      return [];
    }
    if (/^UPDATE renders SET /i.test(sql) && /WHERE id = \( SELECT id FROM renders/i.test(sql)) {
      // claimNextQueued: (slotId, now, leaseExpiresAt)
      const candidates = [...this.db.renders.values()]
        .filter((row) => row.status === "queued" && Number(row.cancel_requested) === 0)
        .sort((a, b) => a.created_at - b.created_at);
      if (!candidates.length) return [];
      const row = candidates[0];
      row.status = "starting";
      row.phase = "starting";
      row.slot = args[0];
      row.attempt = Number(row.attempt || 0) + 1;
      row.updated_at = args[1];
      row.lease_expires_at = args[2];
      row.error = "";
      return [row];
    }
    if (/^UPDATE renders SET /i.test(sql)) {
      const { assignments } = parseSet(sql, args);
      const whereStart = sql.indexOf(" WHERE ");
      const whereRaw = sql.slice(whereStart + 7).replace(/\s+RETURNING[\s\S]*$/i, "").trim();
      if (!whereRaw) return [];
      const setArgs = [];
      const wherePlaceholders = (whereRaw.match(/\?/g) || []).length;
      setArgs.push(...args.slice(0, args.length - wherePlaceholders));
      const whereArgs = args.slice(args.length - wherePlaceholders);
      const updates = {};
      const evaluationArgs = [...setArgs];
      for (const assignment of assignments) {
        // Consume placeholders in assignment order.
        updates[assignment.column] = evalExpr(assignment.expr, {}, evaluationArgs);
      }
      const rows = [...this.db.renders.values()].filter((row) => {
        const pointer = [...whereArgs];
        return evalCondition(whereRaw, row, pointer);
      });
      if (!rows.length) return [];
      for (const row of rows) {
        const localArgs = [...setArgs];
        for (const assignment of assignments) {
          row[assignment.column] = evalExpr(assignment.expr, row, localArgs);
        }
      }
      return rows;
    }
    if (/^SELECT \* FROM renders WHERE /i.test(sql)) {
      const whereStart = sql.indexOf(" WHERE ");
      const afterWhere = sql.slice(whereStart + 7);
      const whereClause = afterWhere
        .replace(/\s+ORDER BY[\s\S]*$/i, "")
        .replace(/\s+LIMIT[\s\S]*$/i, "")
        .trim();
      const orderMatch = afterWhere.match(/ORDER BY\s+([A-Za-z_][A-Za-z0-9_]*)\s+(ASC|DESC)/i);
      const limitMatch = afterWhere.match(/LIMIT\s+(\?|\d+)/i);
      const whereArgs = [...args];
      // Remove LIMIT placeholder arg from the end before evaluating WHERE.
      let limit = null;
      if (limitMatch) {
        if (limitMatch[1] === "?") {
          limit = Number(whereArgs.pop());
        } else {
          limit = Number(limitMatch[1]);
        }
      }
      const pointer = [...whereArgs];
      let rows = [...this.db.renders.values()].filter((row) => evalCondition(whereClause, row, pointer));
      if (orderMatch) {
        const column = orderMatch[1];
        const direction = orderMatch[2].toUpperCase() === "DESC" ? -1 : 1;
        rows = rows.sort((a, b) => {
          const left = a[column] ?? 0;
          const right = b[column] ?? 0;
          if (left === right) return String(a.id).localeCompare(String(b.id));
          return left < right ? -direction : direction;
        });
      }
      if (limit !== null) rows = rows.slice(0, limit);
      return rows;
    }
    throw new Error(`FakeD1 does not support SQL (${mode}): ${sql}`);
  }
}

export class FakeD1 {
  constructor() {
    this.assets = new Map();
    this.renders = new Map();
  }

  prepare(sql) {
    return new FakeStatement(this, sql);
  }
}

export class MemoryBucket {
  constructor() {
    this.objects = new Map();
    this.uploads = new Map();
    this.nextUploadId = 1;
    this.failNextDelete = 0;
    this.failDeleteKeys = new Set();
    this.failNextPut = 0;
  }

  _object(key) {
    const entry = this.objects.get(key);
    if (!entry) return null;
    const bytes = entry.bytes;
    return {
      key,
      size: bytes.length,
      etag: entry.etag,
      httpMetadata: entry.httpMetadata,
      customMetadata: entry.customMetadata,
      body: bytes,
      async arrayBuffer() {
        return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
      },
      async text() {
        return new TextDecoder().decode(bytes);
      },
    };
  }

  async put(key, value, options = {}) {
    if (this.failNextPut > 0) {
      this.failNextPut -= 1;
      throw new Error("temporary R2 put failure");
    }
    let bytes;
    if (value instanceof Uint8Array) bytes = new Uint8Array(value);
    else if (typeof value === "string") bytes = new TextEncoder().encode(value);
    else bytes = new Uint8Array(await new Response(value).arrayBuffer());
    this.objects.set(key, {
      bytes,
      etag: `"etag-${bytes.length}"`,
      httpMetadata: options.httpMetadata || {},
      customMetadata: options.customMetadata || {},
    });
    return this._object(key);
  }

  async head(key) {
    return this._object(key);
  }

  async get(key, options = {}) {
    const entry = this.objects.get(key);
    if (!entry) return null;
    if (options.range) {
      const { offset = 0, length } = options.range;
      const sliced = new Uint8Array(entry.bytes.slice(offset, length === undefined ? undefined : offset + length));
      return {
        key,
        size: sliced.length,
        etag: entry.etag,
        httpMetadata: entry.httpMetadata,
        customMetadata: entry.customMetadata,
        body: sliced,
        async arrayBuffer() {
          return sliced.buffer.slice(sliced.byteOffset, sliced.byteOffset + sliced.byteLength);
        },
        async text() {
          return new TextDecoder().decode(sliced);
        },
      };
    }
    return this._object(key);
  }

  async delete(key) {
    if (this.failDeleteKeys.has(key) || this.failNextDelete > 0) {
      if (this.failNextDelete > 0) this.failNextDelete -= 1;
      throw new Error("temporary R2 delete failure");
    }
    return this.objects.delete(key) ? 1 : 0;
  }

  _multipart(uploadId, key, options) {
    const self = this;
    const state = this.uploads.get(uploadId);
    const parts = state.parts;
    return {
      uploadId,
      key,
      async uploadPart(partNumber, data) {
        const bytes = data instanceof Uint8Array
          ? new Uint8Array(data)
          : new Uint8Array(await new Response(data).arrayBuffer());
        parts.set(Number(partNumber), bytes);
        return {
          partNumber: Number(partNumber),
          etag: `"part-${partNumber}-${bytes.length}"`,
        };
      },
      async complete(list) {
        const upload = self.uploads.get(uploadId);
        if (!upload || upload.aborted) throw new Error("multipart upload is not active");
        const ordered = [...list].sort((a, b) => Number(a.partNumber) - Number(b.partNumber));
        let total = 0;
        for (const part of ordered) total += parts.get(Number(part.partNumber)).length;
        const combined = new Uint8Array(total);
        let offset = 0;
        for (const part of ordered) {
          const bytes = parts.get(Number(part.partNumber));
          combined.set(bytes, offset);
          offset += bytes.length;
        }
        await self.put(key, combined, options);
        self.uploads.delete(uploadId);
        const object = self.objects.get(key);
        return { key, etag: object.etag };
      },
      async abort() {
        const upload = self.uploads.get(uploadId);
        if (upload) upload.aborted = true;
        self.uploads.delete(uploadId);
      },
    };
  }

  async createMultipartUpload(key, options = {}) {
    const uploadId = `upload-${this.nextUploadId++}`;
    this.uploads.set(uploadId, { key, options, aborted: false, parts: new Map() });
    return this._multipart(uploadId, key, options);
  }

  resumeMultipartUpload(key, uploadId) {
    const upload = this.uploads.get(uploadId);
    if (!upload || upload.key !== key) {
      throw new Error("multipart upload not found");
    }
    return this._multipart(uploadId, key, upload.options);
  }
}

export function makeEnv(extra = {}) {
  return {
    FIREBASE_PROJECT_ID: "yokedin-test",
    RENDER_ALLOWED_ORIGINS: "https://app.example",
    RENDER_ALLOW_LOCALHOST_CORS: "false",
    RENDER_SLOT_COUNT: "2",
    RENDER_MP4_RETENTION_SECONDS: "7200",
    RENDER_DOWNLOAD_LEASE_SECONDS: "900",
    RENDER_MAX_UPLOAD_BYTES: String(64 * 1024 * 1024),
    RENDER_MAX_MANIFEST_BYTES: String(4 * 1024 * 1024),
    RENDER_DOWNLOAD_SIGNING_KEY: "test-signing-secret-that-is-long-enough",
    RENDER_SIGNED_DOWNLOAD_TTL_SECONDS: "300",
    RENDER_RATE_LIMIT_MODE: "local",
    ...extra,
  };
}

export function authOverrides(uid = "user-a") {
  return {
    verifyToken: async (request) => {
      const authorization = request.headers.get("Authorization") || "";
      if (!/^Bearer\s+test:/.test(authorization)) {
        throw new HttpError(401, "a bearer token is required");
      }
      return uid;
    },
  };
}

export function apiRequest(path, { method = "GET", uid = "user-a", body, headers = {}, origin } = {}) {
  const finalHeaders = { ...headers };
  if (uid) finalHeaders.Authorization = `Bearer test:${uid}`;
  if (origin) finalHeaders.Origin = origin;
  let requestBody = body;
  if (body !== undefined && body !== null && !(body instanceof FormData) &&
      !(body instanceof Uint8Array) && !(body instanceof ArrayBuffer) && typeof body !== "string") {
    finalHeaders["Content-Type"] = "application/json";
    requestBody = JSON.stringify(body);
  }
  return new Request(`https://render.example${path}`, {
    method,
    headers: finalHeaders,
    body: requestBody,
  });
}

export const PNG_BYTES = new Uint8Array([
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
]);

export function mp4Bytes(size = 2048, fill = 0) {
  const bytes = new Uint8Array(size);
  bytes.fill(fill);
  bytes[0] = 0x00;
  bytes[1] = 0x00;
  bytes[2] = 0x00;
  bytes[3] = 0x18;
  bytes.set([0x66, 0x74, 0x79, 0x70], 4); // ftyp at offset 4
  bytes.set([0x69, 0x73, 0x6f, 0x6d], 8);
  return bytes;
}

export function validMovieManifest(assetId, extra = {}) {
  return {
    schemaVersion: 1,
    title: "Test Movie",
    movieId: "movie-1",
    output: { width: 640, height: 360, fps: 24, videoBitrateKbps: 2000 },
    scenes: [
      {
        index: 0,
        durationMs: 3000,
        imageAssetId: assetId,
        imageUrl: "",
        characters: [],
        dialogue: [],
      },
    ],
    audio: {},
    ...extra,
  };
}

export function assetForm(bytes = PNG_BYTES, name = "scene.png", type = "image/png") {
  const form = new FormData();
  form.append("file", new Blob([bytes], { type }), name);
  return form;
}

export function slotEnv(store, bucket) {
  const kicked = [];
  const slotId = "slot-0";
  const env = {
    RENDER_SLOT: {
      idFromName: () => ({ toString: () => slotId }),
      get: () => ({
        fetch: async (request) => {
          kicked.push(await request.json());
          return new Response(JSON.stringify({ ok: true }), {
            status: 200,
            headers: { "Content-Type": "application/json" },
          });
        },
      }),
    },
  };
  return { env, kicked, slotId };
}

export async function call(env, request, overrides = {}) {
  const { handleRequest } = await import("../src/core.js");
  const pending = [];
  const ctx = { waitUntil(promise) { pending.push(promise); } };
  const response = await handleRequest(request, env, ctx, overrides);
  await Promise.allSettled(pending);
  return response;
}

export async function uploadAsset(env, store, bucket, uid, overrides, bytes = PNG_BYTES, name = "scene.png") {
  const form = assetForm(bytes, name);
  const response = await call(
    env,
    new Request("https://render.example/v1/assets", {
      method: "POST",
      headers: { Authorization: `Bearer test:${uid}` },
      body: form,
    }),
    { store, bucket, ...authOverrides(uid), ...overrides },
  );
  if (response.status !== 201) throw new Error(`asset upload failed: ${response.status} ${await response.text()}`);
  return response.json();
}

export async function submitRender(env, store, bucket, uid, manifest, overrides = {}) {
  const response = await call(
    env,
    apiRequest("/v1/renders", { method: "POST", uid, body: manifest }),
    { store, bucket, ...authOverrides(uid), kickCoordinator: async () => {}, ...overrides },
  );
  const body = await response.json();
  if (response.status !== 202) throw new Error(`render submit failed: ${response.status} ${JSON.stringify(body)}`);
  return body;
}

export async function completeRenderThroughGateways({
  env,
  store,
  bucket,
  owner = "user-a",
  slotId = "slot-0",
  token = "slot-token-1234567890",
  manifest,
  videoBytes = mp4Bytes(),
  nowRef,
}) {
  const { handleD1Gateway, handleR2Gateway } = await import("../src/core.js");
  const job = await submitRender(env, store, bucket, owner, manifest, { now: () => nowRef.value });
  const claimed = store.renders.get(job.id);
  claimed.slot = slotId;
  claimed.status = "rendering";
  claimed.phase = "rendering";
  claimed.attempt = 1;
  claimed.lease_expires_at = nowRef.value + 120000;
  claimed.started_at = nowRef.value;
  const props = { slotId, token };
  const deps = { store, bucket, now: () => nowRef.value };
  const d1 = (path, init = {}) => handleD1Gateway(
    new Request(`https://render-d1.internal${path}`, {
      ...init,
      headers: { "x-render-slot-token": token, "Content-Type": "application/json", ...(init.headers || {}) },
    }),
    env,
    props,
    deps,
  );
  const r2 = (path, init = {}) => handleR2Gateway(
    new Request(`https://render-r2.internal${path}`, {
      ...init,
      headers: { "x-render-slot-token": token, ...(init.headers || {}) },
    }),
    env,
    props,
    deps,
  );
  const start = await r2(`/v1/jobs/${job.id}/upload/start`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ sizeBytes: videoBytes.length }),
  });
  if (start.status !== 200) throw new Error(`upload start failed: ${start.status} ${await start.text()}`);
  const started = await start.json();
  const partSize = started.partSizeBytes;
  const parts = [];
  let partNumber = 1;
  for (let offset = 0; offset < videoBytes.length; offset += partSize) {
    const chunk = videoBytes.slice(offset, offset + partSize);
    const part = await r2(
      `/v1/jobs/${job.id}/upload/part?uploadId=${encodeURIComponent(started.uploadId)}&partNumber=${partNumber}`,
      { method: "PUT", body: chunk },
    );
    if (part.status !== 200) throw new Error(`upload part failed: ${part.status} ${await part.text()}`);
    const partBody = await part.json();
    parts.push({ partNumber: partBody.partNumber, etag: partBody.etag });
    partNumber += 1;
  }
  const completeUpload = await r2(`/v1/jobs/${job.id}/upload/complete`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ uploadId: started.uploadId, parts, sizeBytes: videoBytes.length }),
  });
  if (completeUpload.status !== 200) throw new Error(`upload complete failed: ${completeUpload.status} ${await completeUpload.text()}`);
  const completed = await d1(`/v1/jobs/${job.id}/complete`, {
    method: "POST",
    body: JSON.stringify({
      width: 640,
      height: 360,
      fps: 24,
      durationMs: 3000,
      frames: 72,
      sizeBytes: videoBytes.length,
      elapsedSeconds: 4.2,
      hasAudio: false,
      warnings: [],
    }),
  });
  if (completed.status !== 200) throw new Error(`job complete failed: ${completed.status} ${await completed.text()}`);
  return { jobId: job.id, d1, r2, started, completed: await completed.json() };
}
