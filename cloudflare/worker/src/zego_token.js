/**
 * ZEGO Token04 minting for browser calling.
 *
 * The native Android/iOS app authenticates to ZEGO with the project AppSign, but
 * the Web SDK refuses AppSign and only accepts a short-lived token. That token
 * is minted here, on the server, because it needs the project ServerSecret,
 * which must never reach a browser.
 *
 * The binary layout is the documented Token04 format (see ZEGO's
 * zego_server_assistant):
 *
 *   "04" + base64( expire:int64BE | ivLen:uint16BE | iv | cipherLen:uint16BE | cipher )
 *
 * The ciphertext is AES-256-CBC/PKCS#7 over a JSON payload naming the app, the
 * user and the expiry. The IV is 16 ASCII characters from ZEGO's own alphabet.
 *
 * The token deliberately carries publish/login privileges but no room id, so
 * one token can both sign the browser into ZIM (to receive call invitations)
 * and join whichever room an accepted invitation names. Room access is
 * therefore decided by the invitation flow, not by the token, and the token is
 * kept short-lived for that reason.
 */

const TOKEN_VERSION = "04";
const IV_ALPHABET = "0123456789abcdefghijklmnopqrstuvwxyz";
const IV_LENGTH = 16;
const SECRET_LENGTH = 32;
const DEFAULT_TTL_SECONDS = 60 * 60;
const MIN_TTL_SECONDS = 60;
const MAX_TTL_SECONDS = 24 * 60 * 60;

/** Sent to the browser with a token so it can build the Kit Token locally. */
export const DEFAULT_ZEGO_APP_ID = 2026811334;

const encoder = new TextEncoder();

function randomBytes(length) {
  const bytes = new Uint8Array(length);
  crypto.getRandomValues(bytes);
  return bytes;
}

/** Base64 of a byte array, chunked so a longer payload cannot blow the stack. */
function bytesToBase64(bytes) {
  let binary = "";
  const chunkSize = 0x8000;
  for (let index = 0; index < bytes.length; index += chunkSize) {
    binary += String.fromCharCode.apply(
      null,
      bytes.subarray(index, index + chunkSize)
    );
  }
  return btoa(binary);
}

/** 16 ASCII characters, the same shape ZEGO's generators produce. */
function makeIv() {
  const bytes = randomBytes(IV_LENGTH);
  let iv = "";
  for (let index = 0; index < IV_LENGTH; index += 1) {
    iv += IV_ALPHABET[bytes[index] % IV_ALPHABET.length];
  }
  return iv;
}

/** A signed 32-bit nonce, echoed back in the token payload. */
function makeNonce() {
  return new DataView(randomBytes(4).buffer).getInt32(0, false);
}

export function clampZegoTtl(seconds) {
  const value = Number(seconds);
  if (!Number.isFinite(value) || value <= 0) return DEFAULT_TTL_SECONDS;
  return Math.min(MAX_TTL_SECONDS, Math.max(MIN_TTL_SECONDS, Math.round(value)));
}

/**
 * Builds one Token04.
 *
 * Throws on a configuration problem (bad AppID or ServerSecret) so the caller
 * can return a clear 503 instead of minting a token ZEGO will reject.
 */
export async function generateToken04({
  appId,
  userId,
  secret,
  effectiveTimeInSeconds = DEFAULT_TTL_SECONDS,
  payload = "",
}) {
  const numericAppId = Number(appId);
  if (!Number.isInteger(numericAppId) || numericAppId <= 0) {
    throw new Error("ZEGO AppID is not configured correctly.");
  }
  if (typeof userId !== "string" || userId.length === 0) {
    throw new Error("A ZEGO user id is required.");
  }
  if (typeof secret !== "string" || secret.length !== SECRET_LENGTH) {
    throw new Error("ZEGO ServerSecret must be a 32 character string.");
  }

  const ttl = clampZegoTtl(effectiveTimeInSeconds);
  const createTime = Math.floor(Date.now() / 1000);
  const expire = createTime + ttl;
  const iv = makeIv();

  const plaintext = JSON.stringify({
    app_id: numericAppId,
    user_id: userId,
    nonce: makeNonce(),
    ctime: createTime,
    expire,
    payload: payload || "",
  });

  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "AES-CBC" },
    false,
    ["encrypt"]
  );

  // WebCrypto's AES-CBC always applies PKCS#7 padding, which is what the
  // official generators produce (OpenSSL calls it PKCS5 for 16-byte blocks).
  const cipher = new Uint8Array(
    await crypto.subtle.encrypt(
      { name: "AES-CBC", iv: encoder.encode(iv) },
      key,
      encoder.encode(plaintext)
    )
  );

  const buffer = new Uint8Array(8 + 2 + IV_LENGTH + 2 + cipher.length);
  const view = new DataView(buffer.buffer);
  view.setBigInt64(0, BigInt(expire), false);
  view.setUint16(8, IV_LENGTH, false);
  buffer.set(encoder.encode(iv), 10);
  view.setUint16(10 + IV_LENGTH, cipher.length, false);
  buffer.set(cipher, 12 + IV_LENGTH);

  return {
    token: TOKEN_VERSION + bytesToBase64(buffer),
    expire,
    ttl,
    appId: numericAppId,
  };
}

export function readZegoAppId(env) {
  const configured = Number(env?.ZEGO_APP_ID);
  if (Number.isInteger(configured) && configured > 0) return configured;
  return DEFAULT_ZEGO_APP_ID;
}

/**
 * Mints the token for one authenticated user.
 *
 * `env.ZEGO_SERVER_SECRET` is a Worker secret; it is read here, used for the
 * AES key, and never logged or returned.
 */
export async function mintZegoToken(env, userId) {
  const secret =
    typeof env?.ZEGO_SERVER_SECRET === "string"
      ? env.ZEGO_SERVER_SECRET.trim()
      : "";

  if (secret.length !== SECRET_LENGTH) {
    return { error: "ZEGO_NOT_CONFIGURED" };
  }

  const appId = readZegoAppId(env);

  // Login and publish are both allowed; the room is chosen by the invitation.
  const payload = JSON.stringify({
    privilege: { 1: 1, 2: 1 },
    stream_id_list: null,
  });

  try {
    const minted = await generateToken04({
      appId,
      userId,
      secret,
      effectiveTimeInSeconds: env?.ZEGO_TOKEN_TTL_SECONDS,
      payload,
    });
    return minted;
  } catch (error) {
    console.error(`ZEGO token generation failed: ${error?.message || error}`);
    return { error: "ZEGO_TOKEN_FAILED" };
  }
}
