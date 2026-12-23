/**
 * Round-trip test for the Worker's Token04 generator.
 *
 * It mints a token with the Worker code, then decodes it with Node's crypto in
 * exactly the layout the official ZEGO generators use. A token that passes here
 * has the right envelope, IV, padding and JSON payload; only ZEGO itself can
 * confirm the ServerSecret belongs to the AppID.
 *
 * Run: node cloudflare/worker/test/zego_token.test.mjs
 */

import { readFile } from "node:fs/promises";
import { createDecipheriv } from "node:crypto";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const here = dirname(fileURLToPath(import.meta.url));

// src/zego_token.js is an ES module without a package.json type field, so it is
// imported through a data URL instead of adding build config for one test.
const source = await readFile(join(here, "..", "src", "zego_token.js"), "utf8");
const moduleUrl = `data:text/javascript;base64,${Buffer.from(source).toString(
  "base64"
)}`;
const { generateToken04, clampZegoTtl, mintZegoToken } = await import(moduleUrl);

const APP_ID = 2026811334;
const SECRET = "0123456789abcdef0123456789abcdef";
const USER_ID = "uid_web_listener_01";

let failures = 0;

function check(label, condition, detail = "") {
  if (condition) {
    console.log(`  ok   ${label}`);
    return;
  }
  failures += 1;
  console.log(`  FAIL ${label}${detail ? ` (${detail})` : ""}`);
}

function decodeToken(token) {
  const body = Buffer.from(token.slice(2), "base64");
  const expire = Number(body.readBigInt64BE(0));
  const ivLength = body.readUInt16BE(8);
  const iv = body.subarray(10, 10 + ivLength);
  const cipherLength = body.readUInt16BE(10 + ivLength);
  const cipher = body.subarray(12 + ivLength, 12 + ivLength + cipherLength);
  return { expire, iv, cipher, cipherLength, bodyLength: body.length };
}

console.log("Token04 envelope");

const minted = await generateToken04({
  appId: APP_ID,
  userId: USER_ID,
  secret: SECRET,
  effectiveTimeInSeconds: 3600,
  payload: JSON.stringify({ privilege: { 1: 1, 2: 1 }, stream_id_list: null }),
});

check("starts with the 04 version flag", minted.token.startsWith("04"));
check("token is one base64 body", /^04[A-Za-z0-9+/]+={0,2}$/.test(minted.token));

const decoded = decodeToken(minted.token);
check("iv is 16 bytes", decoded.iv.length === 16, `got ${decoded.iv.length}`);
check(
  "iv uses ZEGO's alphabet",
  /^[0-9a-z]{16}$/.test(decoded.iv.toString("utf8")),
  decoded.iv.toString("utf8")
);
check(
  "ciphertext is block aligned",
  decoded.cipherLength > 0 && decoded.cipherLength % 16 === 0,
  `got ${decoded.cipherLength}`
);
check(
  "envelope length matches its fields",
  decoded.bodyLength === 8 + 2 + 16 + 2 + decoded.cipherLength
);
check(
  "expiry is about one hour out",
  Math.abs(minted.expire - (Math.floor(Date.now() / 1000) + 3600)) <= 5,
  String(minted.expire)
);

console.log("Payload decryption");

const decipher = createDecipheriv(
  "aes-256-cbc",
  Buffer.from(SECRET, "utf8"),
  decoded.iv
);
const plaintext = Buffer.concat([
  decipher.update(decoded.cipher),
  decipher.final(),
]).toString("utf8");

let payload;
try {
  payload = JSON.parse(plaintext);
} catch (error) {
  check("payload is JSON", false, plaintext.slice(0, 120));
}

if (payload) {
  check("payload is JSON", true);
  check("app_id matches", payload.app_id === APP_ID, String(payload.app_id));
  check("user_id matches", payload.user_id === USER_ID, payload.user_id);
  check(
    "nonce is an int32",
    Number.isInteger(payload.nonce) &&
      payload.nonce >= -2147483648 &&
      payload.nonce <= 2147483647,
    String(payload.nonce)
  );
  check(
    "expire field matches the envelope",
    payload.expire === decoded.expire,
    `${payload.expire} vs ${decoded.expire}`
  );
  check(
    "ctime precedes expire",
    payload.ctime < payload.expire,
    `${payload.ctime} / ${payload.expire}`
  );

  let inner = null;
  try {
    inner = JSON.parse(payload.payload);
  } catch (error) {
    check("privilege payload is JSON", false);
  }
  check("privilege payload is JSON", inner !== null);
  check("login privilege granted", inner?.privilege?.["1"] === 1);
  check("publish privilege granted", inner?.privilege?.["2"] === 1);
}

console.log("TTL clamping");

check("default is one hour", clampZegoTtl(undefined) === 3600);
check("below the floor is raised", clampZegoTtl(5) === 60);
check("above the ceiling is lowered", clampZegoTtl(999999) === 86400);
check("a valid value is kept", clampZegoTtl(1800) === 1800);

console.log("Configuration handling");

check(
  "missing secret reports ZEGO_NOT_CONFIGURED",
  (await mintZegoToken({}, USER_ID)).error === "ZEGO_NOT_CONFIGURED"
);
check(
  "a short secret is refused",
  (await mintZegoToken({ ZEGO_SERVER_SECRET: "too-short" }, USER_ID)).error ===
    "ZEGO_NOT_CONFIGURED"
);

const viaEnv = await mintZegoToken(
  { ZEGO_SERVER_SECRET: SECRET, ZEGO_APP_ID: "2026811334" },
  USER_ID
);
check("mintZegoToken returns a token", typeof viaEnv.token === "string");
check("mintZegoToken reports the app id", viaEnv.appId === APP_ID);

const viaDefaultAppId = await mintZegoToken(
  { ZEGO_SERVER_SECRET: SECRET },
  USER_ID
);
check(
  "the app id falls back to the configured default",
  viaDefaultAppId.appId === APP_ID,
  String(viaDefaultAppId.appId)
);

console.log(
  failures === 0 ? "\nAll ZEGO token checks passed." : `\n${failures} check(s) failed.`
);
process.exit(failures === 0 ? 0 : 1);
