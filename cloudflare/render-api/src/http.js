export class HttpError extends Error {
  constructor(status, detail, code = "") {
    super(detail);
    this.status = status;
    this.detail = detail;
    this.code = code;
  }
}

export function jsonResponse(data, status = 200, headers = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      "Referrer-Policy": "no-referrer",
      ...headers,
    },
  });
}

export function errorResponse(error) {
  if (error instanceof HttpError) {
    return jsonResponse(
      { detail: error.detail, ...(error.code ? { code: error.code } : {}) },
      error.status,
    );
  }
  console.error("render-api internal error", error);
  return jsonResponse({ detail: "The render service hit an internal error." }, 500);
}

export function parseAllowedOrigins(env) {
  return String(env?.RENDER_ALLOWED_ORIGINS || "")
    .split(",")
    .map((value) => value.trim())
    .filter(Boolean);
}

export function isOriginAllowed(origin, env) {
  if (!origin) return true;
  const allowed = parseAllowedOrigins(env);
  if (allowed.includes(origin)) return true;
  if (String(env?.RENDER_ALLOW_LOCALHOST_CORS || "").toLowerCase() === "true") {
    return /^https?:\/\/(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/i.test(origin);
  }
  return false;
}

export function corsHeaders(request, env) {
  const origin = request.headers.get("Origin");
  if (!origin || !isOriginAllowed(origin, env)) {
    return { Vary: "Origin" };
  }
  return {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
    "Access-Control-Allow-Headers": "Authorization, Content-Type",
    "Access-Control-Expose-Headers": "Content-Length, Content-Disposition",
    "Access-Control-Max-Age": "86400",
    Vary: "Origin",
  };
}

export function withCors(response, request, env) {
  const copy = new Response(response.body, response);
  for (const [key, value] of Object.entries(corsHeaders(request, env))) {
    copy.headers.set(key, value);
  }
  copy.headers.set("X-Content-Type-Options", "nosniff");
  copy.headers.set("Referrer-Policy", "no-referrer");
  if (new URL(request.url).pathname.startsWith("/v1/")) {
    if (!copy.headers.has("Cache-Control")) {
      copy.headers.set("Cache-Control", "no-store");
    }
  }
  return copy;
}

export function constantTimeEqual(a, b) {
  const left = String(a ?? "");
  const right = String(b ?? "");
  let mismatch = left.length ^ right.length;
  const length = Math.max(left.length, right.length);
  for (let index = 0; index < length; index += 1) {
    mismatch |= (left.charCodeAt(index) || 0) ^ (right.charCodeAt(index) || 0);
  }
  return mismatch === 0;
}

export function bytesToBase64Url(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

export function base64UrlToBytes(value) {
  const base64 = String(value)
    .replace(/-/g, "+")
    .replace(/_/g, "/")
    .padEnd(Math.ceil(value.length / 4) * 4, "=");
  const binary = atob(base64);
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

export function textToBase64Url(value) {
  return bytesToBase64Url(new TextEncoder().encode(value));
}

export function base64UrlToText(value) {
  return new TextDecoder().decode(base64UrlToBytes(value));
}
