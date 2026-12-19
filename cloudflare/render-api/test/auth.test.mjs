import test from "node:test";
import assert from "node:assert/strict";
import {
  createDownloadToken,
  verifyDownloadToken,
  verifyFirebaseRequest,
  verifyFirebaseToken,
} from "../src/auth.js";
import { bytesToBase64Url, textToBase64Url } from "../src/http.js";

const encoder = new TextEncoder();

async function makeKeyPair() {
  const pair = await crypto.subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign", "verify"],
  );
  const privateJwk = await crypto.subtle.exportKey("jwk", pair.privateKey);
  const publicJwk = await crypto.subtle.exportKey("jwk", pair.publicKey);
  publicJwk.kid = "test-key-1";
  publicJwk.alg = "RS256";
  publicJwk.use = "sig";
  return { privateKey: pair.privateKey, privateJwk, publicJwk };
}

async function signJwt(privateJwk, header, claims) {
  const headerPart = textToBase64Url(JSON.stringify(header));
  const payloadPart = textToBase64Url(JSON.stringify(claims));
  const key = await crypto.subtle.importKey(
    "jwk",
    { ...privateJwk, alg: "RS256", ext: true },
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    encoder.encode(`${headerPart}.${payloadPart}`),
  );
  return `${headerPart}.${payloadPart}.${bytesToBase64Url(new Uint8Array(signature))}`;
}

const PROJECT = "yokedin-806c2";
const NOW = 1_800_000_000_000;

function claims(overrides = {}) {
  const seconds = Math.floor(NOW / 1000);
  return {
    aud: PROJECT,
    iss: `https://securetoken.google.com/${PROJECT}`,
    sub: "firebase-user-123",
    auth_time: seconds - 60,
    iat: seconds - 30,
    exp: seconds + 3600,
    ...overrides,
  };
}

test("Firebase ID token: valid RS256 token returns the verified UID", async () => {
  const key = await makeKeyPair();
  const token = await signJwt(key.privateJwk, { alg: "RS256", kid: "test-key-1", typ: "JWT" }, claims());
  const verified = await verifyFirebaseToken(token, {
    projectId: PROJECT,
    nowMs: NOW,
    jwksKeys: [key.publicJwk],
  });
  assert.equal(verified.sub, "firebase-user-123");
});

test("Firebase ID token: rejects expired, wrong audience, wrong issuer, bad signature and unsupported alg", async () => {
  const key = await makeKeyPair();
  const other = await makeKeyPair();
  const header = { alg: "RS256", kid: "test-key-1", typ: "JWT" };
  const options = { projectId: PROJECT, nowMs: NOW, jwksKeys: [key.publicJwk] };

  const expired = await signJwt(key.privateJwk, header, claims({ exp: Math.floor(NOW / 1000) - 120 }));
  await assert.rejects(verifyFirebaseToken(expired, options), /rejected/);

  const wrongAud = await signJwt(key.privateJwk, header, claims({ aud: "other-project" }));
  await assert.rejects(verifyFirebaseToken(wrongAud, options), /rejected/);

  const wrongIss = await signJwt(key.privateJwk, header, claims({ iss: "https://securetoken.google.com/other" }));
  await assert.rejects(verifyFirebaseToken(wrongIss, options), /rejected/);

  const badSignature = await signJwt(other.privateJwk, header, claims());
  await assert.rejects(verifyFirebaseToken(badSignature, options), /rejected/);

  const noneAlg = `${textToBase64Url(JSON.stringify({ alg: "none", kid: "test-key-1" }))}.${textToBase64Url(JSON.stringify(claims()))}.`;
  await assert.rejects(verifyFirebaseToken(noneAlg, options), /rejected/);

  const missingKid = await signJwt(key.privateJwk, { alg: "RS256", typ: "JWT" }, claims());
  await assert.rejects(verifyFirebaseToken(missingKid, options), /rejected/);

  const unknownKid = await signJwt(key.privateJwk, { alg: "RS256", kid: "other-key" }, claims());
  await assert.rejects(verifyFirebaseToken(unknownKid, options), /rejected/);

  const malformed = await verifyFirebaseToken("not-a-jwt", options).catch((error) => error);
  assert.equal(malformed.status, 401);
});

test("verifyFirebaseRequest requires a bearer token and uses FIREBASE_PROJECT_ID", async () => {
  const key = await makeKeyPair();
  const token = await signJwt(key.privateJwk, { alg: "RS256", kid: "test-key-1" }, claims());
  const env = { FIREBASE_PROJECT_ID: PROJECT };

  const missing = await verifyFirebaseRequest(new Request("https://x.example/v1/renders"), env).catch((error) => error);
  assert.equal(missing.status, 401);

  const wrongScheme = await verifyFirebaseRequest(
    new Request("https://x.example/v1/renders", { headers: { Authorization: `Basic ${token}` } }),
    env,
  ).catch((error) => error);
  assert.equal(wrongScheme.status, 401);

  const valid = await verifyFirebaseRequest(
    new Request("https://x.example/v1/renders", { headers: { Authorization: `Bearer ${token}` } }),
    env,
    { jwksKeys: [key.publicJwk], nowMs: NOW },
  );
  assert.equal(valid, "firebase-user-123");

  const unconfigured = await verifyFirebaseRequest(
    new Request("https://x.example/v1/renders", { headers: { Authorization: `Bearer ${token}` } }),
    { FIREBASE_PROJECT_ID: "REPLACE_WITH_FIREBASE_PROJECT_ID" },
    { jwksKeys: [key.publicJwk], nowMs: NOW },
  ).catch((error) => error);
  assert.equal(unconfigured.status, 503);
});

test("signed download tokens are job/uid scoped, tamper-evident and expire", async () => {
  const secret = "a-long-download-signing-secret";
  const { token, expiresAt } = await createDownloadToken("job-1", "user-a", secret, 300, NOW);
  assert.equal(expiresAt, NOW + 300_000);

  const payload = await verifyDownloadToken(token, secret, "job-1", NOW + 1000);
  assert.equal(payload.u, "user-a");
  assert.equal(payload.j, "job-1");

  assert.equal(await verifyDownloadToken(token, secret, "job-2", NOW + 1000), null);
  assert.equal(await verifyDownloadToken(token, "wrong-secret", "job-1", NOW + 1000), null);
  assert.equal(await verifyDownloadToken(token, secret, "job-1", NOW + 300_001), null);
  assert.equal(await verifyDownloadToken(token.replace(/.$/, "x"), secret, "job-1", NOW + 1000), null);
  assert.equal(await verifyDownloadToken("", secret, "job-1", NOW), null);
});
