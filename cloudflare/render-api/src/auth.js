import { HttpError, base64UrlToBytes, constantTimeEqual } from "./http.js";
import { num } from "./constants.js";

const DEFAULT_JWKS_URL =
  "https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com";
const FIREBASE_UID = /^[A-Za-z0-9_-]{1,128}$/;

const jwksCache = new Map();

function decodeJsonPart(value) {
  return JSON.parse(new TextDecoder().decode(base64UrlToBytes(value)));
}

async function fetchJwks(url, fetchImpl) {
  const cached = jwksCache.get(url);
  if (cached && Date.now() < cached.expiresAt) return cached.keys;

  const response = await fetchImpl(url);
  if (!response.ok) throw new Error("Unable to retrieve Firebase signing keys");
  const data = await response.json();
  if (!data || !Array.isArray(data.keys)) {
    throw new Error("Firebase signing keys response was malformed");
  }
  const cacheControl = response.headers.get("Cache-Control") || "";
  const match = cacheControl.match(/max-age=(\d+)/i);
  const seconds = match ? Number(match[1]) : 3600;
  jwksCache.set(url, {
    keys: data.keys,
    expiresAt: Date.now() + Math.max(60, seconds) * 1000,
  });
  return data.keys;
}

export function clearJwksCacheForTests() {
  jwksCache.clear();
}

/**
 * Verify a Firebase Authentication ID token (RS256) against Google's JWK set.
 * Returns the verified claims, including `sub` (the Firebase UID).
 */
export async function verifyFirebaseToken(token, options = {}) {
  const projectId = String(options.projectId || "").trim();
  if (!projectId) {
    throw new HttpError(503, "Firebase token verification is not configured.");
  }
  if (!token || typeof token !== "string") {
    throw new HttpError(401, "a bearer token is required");
  }

  let header;
  let claims;
  try {
    const parts = token.split(".");
    if (parts.length !== 3) throw new Error("malformed token");
    header = decodeJsonPart(parts[0]);
    claims = decodeJsonPart(parts[1]);
    if (!header || header.alg !== "RS256" || !header.kid) {
      throw new Error("unsupported token header");
    }

    const now = Math.floor((options.nowMs ?? Date.now()) / 1000);
    const leeway = 30;
    if (
      claims.aud !== projectId ||
      claims.iss !== `https://securetoken.google.com/${projectId}` ||
      typeof claims.sub !== "string" ||
      !FIREBASE_UID.test(claims.sub) ||
      typeof claims.exp !== "number" ||
      claims.exp + leeway <= now ||
      typeof claims.iat !== "number" ||
      claims.iat > now + 60 ||
      typeof claims.auth_time !== "number" ||
      claims.auth_time > now + 60
    ) {
      throw new Error("invalid token claims");
    }

    const fetchImpl = options.fetchImpl || fetch;
    const jwksUrl = options.jwksUrl || DEFAULT_JWKS_URL;
    let keys = options.jwksKeys;
    if (!keys) {
      try {
        keys = await fetchJwks(jwksUrl, fetchImpl);
      } catch (error) {
        console.error("Firebase signing keys could not be fetched", error);
        throw new HttpError(503, "Firebase token verification is unavailable.");
      }
    }
    const jwk = keys.find((key) => key.kid === header.kid);
    if (!jwk || jwk.kty !== "RSA") throw new Error("signing key not found");

    const publicKey = await crypto.subtle.importKey(
      "jwk",
      jwk,
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["verify"],
    );
    const valid = await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5",
      publicKey,
      base64UrlToBytes(parts[2]),
      new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
    );
    if (!valid) throw new Error("bad signature");
  } catch (error) {
    if (error instanceof HttpError) throw error;
    // Never echo the token itself.
    throw new HttpError(401, "the Firebase token was rejected");
  }

  return claims;
}

export function bearerToken(request) {
  const authorization = request.headers.get("Authorization") || "";
  const match = authorization.match(/^Bearer\s+(.+)$/i);
  return match ? match[1].trim() : "";
}

export async function verifyFirebaseRequest(request, env, options = {}) {
  const projectId = String(env?.FIREBASE_PROJECT_ID || "").trim();
  if (!projectId || projectId.startsWith("REPLACE_")) {
    throw new HttpError(503, "Firebase token verification is not configured.");
  }
  const token = bearerToken(request);
  if (!token) throw new HttpError(401, "a bearer token is required");
  const claims = await verifyFirebaseToken(token, {
    ...options,
    projectId,
  });
  return claims.sub;
}

// Per-action Cloudflare Rate Limiting bindings. A small in-isolate fallback is
// allowed only in explicit local/test mode (RENDER_RATE_LIMIT_MODE=local|test).
// Deployed production mode (the default, and explicit "production" in
// wrangler.jsonc) fails closed when a binding is missing or fails.
const localCounters = new Map();

export function resetRateLimitsForTests() {
  localCounters.clear();
}

const LIMITS = {
  upload: 20,
  render: 10,
  file: 120,
  confirm: 30,
  general: 240,
};

const RATE_LIMITER_BINDINGS = {
  upload: "RENDER_UPLOAD_RATE_LIMITER",
  render: "RENDER_RENDER_RATE_LIMITER",
  file: "RENDER_FILE_RATE_LIMITER",
  confirm: "RENDER_CONFIRM_RATE_LIMITER",
  general: "RENDER_GENERAL_RATE_LIMITER",
};

function normalizeRateLimitAction(action) {
  return Object.prototype.hasOwnProperty.call(LIMITS, action) ? action : "general";
}

export function rateLimiterBindingName(action) {
  return RATE_LIMITER_BINDINGS[normalizeRateLimitAction(action)];
}

function isLocalRateLimitMode(env) {
  const mode = String(env?.RENDER_RATE_LIMIT_MODE || "")
    .trim()
    .toLowerCase();
  return mode === "local" || mode === "test";
}

function rateLimiterUnavailable() {
  return new HttpError(
    503,
    "The render service rate limiter is unavailable.",
    "RATE_LIMITER_UNAVAILABLE",
  );
}

export async function enforceRateLimit(env, uid, action, overrides = {}) {
  const normalized = normalizeRateLimitAction(action);
  const key = `${normalized}:${uid}`;
  const limit = LIMITS[normalized];
  const bindingName = RATE_LIMITER_BINDINGS[normalized];
  const binding = overrides.rateLimiter !== undefined
    ? overrides.rateLimiter
    : env?.[bindingName];

  if (binding === null || binding === undefined) {
    if (!isLocalRateLimitMode(env)) {
      console.error(`render rate limiter binding ${bindingName} is missing`);
      throw rateLimiterUnavailable();
    }
  } else {
    if (typeof binding.limit !== "function") {
      console.error(`render rate limiter binding ${bindingName} is invalid`);
      throw rateLimiterUnavailable();
    }
    try {
      const result = await binding.limit({ key });
      if (!result || typeof result.success !== "boolean") {
        throw new Error("malformed rate limiter result");
      }
      if (!result.success) {
        throw new HttpError(429, "Too many requests. Try again shortly.", "RATE_LIMITED");
      }
      return;
    } catch (error) {
      if (error instanceof HttpError) throw error;
      console.error("render rate limiter failed", error);
      throw rateLimiterUnavailable();
    }
  }

  // Local/test fallback only. Production never reaches this path without a
  // configured Cloudflare binding.
  const now = overrides.nowMs ?? Date.now();
  const windowMs = 60_000;
  const entry = localCounters.get(key);
  if (!entry || now - entry.startedAt >= windowMs) {
    localCounters.set(key, { startedAt: now, count: 1 });
    return;
  }
  entry.count += 1;
  if (entry.count > limit) {
    throw new HttpError(429, "Too many requests. Try again shortly.", "RATE_LIMITED");
  }
}

export async function verifyDownloadToken(token, secret, jobId, nowMs) {
  if (!token || !secret) return null;
  const parts = token.split(".");
  if (parts.length !== 2) return null;
  const [payloadPart, signaturePart] = parts;
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const expected = await crypto.subtle.sign(
    "HMAC",
    key,
    new TextEncoder().encode(payloadPart),
  );
  const expectedPart = btoa(String.fromCharCode(...new Uint8Array(expected)))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
  if (!constantTimeEqual(signaturePart, expectedPart)) return null;
  try {
    const payload = JSON.parse(
      new TextDecoder().decode(base64UrlToBytes(payloadPart)),
    );
    if (!payload || payload.j !== jobId) return null;
    if (typeof payload.e !== "number" || payload.e <= nowMs) return null;
    if (typeof payload.u !== "string" || !FIREBASE_UID.test(payload.u)) return null;
    return payload;
  } catch {
    return null;
  }
}

export async function createDownloadToken(jobId, uid, secret, ttlSeconds, nowMs = Date.now()) {
  const expiresAt = nowMs + ttlSeconds * 1000;
  const payloadPart = btoa(
    JSON.stringify({ j: jobId, u: uid, e: expiresAt }),
  )
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "HMAC",
    key,
    new TextEncoder().encode(payloadPart),
  );
  const signaturePart = btoa(String.fromCharCode(...new Uint8Array(signature)))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
  return { token: `${payloadPart}.${signaturePart}`, expiresAt };
}

export function signedDownloadTtl(env) {
  const value = num(env, "RENDER_SIGNED_DOWNLOAD_TTL_SECONDS", 300);
  return Math.max(30, Math.min(900, Math.floor(value)));
}
