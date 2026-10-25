// Cross-platform crypto kernels via Web Crypto API (browser + Node globalThis.crypto).
// Browser Web Crypto boundary. subtle.* is async; random + base64 are sync.
import { Ok, Err, isErr, shapeCtor } from "../../runtime/uno_runtime.mjs";
import {
  decodeBase64 as decodePortableBase64,
  encodeBase64 as encodePortableBase64,
  randomBytes as portableRandomBytes,
} from "../../runtime/std/uno/crypto_kernel.mjs";

function cryptoError(message) {
  return shapeCtor("CryptoError", { message: String(message) });
}

function webCrypto() {
  const c = globalThis.crypto;
  if (!c || typeof c.getRandomValues !== "function") {
    throw new Error("Web Crypto API unavailable (need globalThis.crypto)");
  }
  return c;
}

function subtle() {
  const c = webCrypto();
  if (!c.subtle) {
    throw new Error("Web Crypto subtle unavailable");
  }
  return c.subtle;
}

function asBufferSource(of) {
  if (of instanceof Uint8Array) return of;
  if (of instanceof ArrayBuffer) return new Uint8Array(of);
  if (ArrayBuffer.isView(of)) {
    return new Uint8Array(of.buffer, of.byteOffset, of.byteLength);
  }
  return new Uint8Array(of || []);
}

/** Sync: CSPRNG via getRandomValues (browser + Node). */
export function randomBytes(n) {
  const result = portableRandomBytes(n);
  if (isErr(result)) throw new Error(result.value.message);
  return result.value;
}

/** Sync base64 (RFC 4648) through the portable crypto kernel. */
export function encodeBase64(of) {
  return encodePortableBase64(asBufferSource(of));
}

export function decodeBase64(of) {
  const result = decodePortableBase64(of);
  return isErr(result) ? Err(cryptoError(result.value.message)) : result;
}

/** Async Web Crypto SHA-256 → AsyncResult-shaped Promise (Ok(bytes)). */
export async function sha256(of) {
  try {
    const dig = await subtle().digest("SHA-256", asBufferSource(of));
    return Ok(new Uint8Array(dig));
  } catch (e) {
    return Err(cryptoError(e && e.message ? e.message : e));
  }
}

/** Async Web Crypto HMAC-SHA-256. */
export async function hmacSha256(key, data) {
  try {
    const s = subtle();
    const cryptoKey = await s.importKey(
      "raw",
      asBufferSource(key),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["sign"],
    );
    const sig = await s.sign("HMAC", cryptoKey, asBufferSource(data));
    return Ok(new Uint8Array(sig));
  } catch (e) {
    return Err(cryptoError(e && e.message ? e.message : e));
  }
}

/** Async Web Crypto PBKDF2-HMAC-SHA-256. */
export async function pbkdf2Sha256(password, salt, iterations, keyLen) {
  try {
    const s = subtle();
    const baseKey = await s.importKey(
      "raw",
      asBufferSource(password),
      "PBKDF2",
      false,
      ["deriveBits"],
    );
    const bits = await s.deriveBits(
      {
        name: "PBKDF2",
        hash: "SHA-256",
        salt: asBufferSource(salt),
        iterations: Number(iterations),
      },
      baseKey,
      Number(keyLen) * 8,
    );
    return Ok(new Uint8Array(bits));
  } catch (e) {
    return Err(cryptoError(e && e.message ? e.message : e));
  }
}
