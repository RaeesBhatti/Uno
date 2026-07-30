// Cross-platform crypto kernels via Web Crypto API (browser + Node globalThis.crypto).
// No node:crypto / Buffer. subtle.* is async; random + base64 are sync pure/host.
import { Ok, Err, freeze } from "../../runtime/ono_runtime.mjs";

/** Single-ctor shape CryptoError → tag-free record. */
function cryptoError(message) {
  return freeze({ message: String(message) });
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
  const len = Math.max(0, Number(n) || 0);
  const out = new Uint8Array(len);
  if (len > 0) webCrypto().getRandomValues(out);
  return out;
}

/** Sync pure base64 (RFC 4648) — no Buffer. */
const B64 =
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

export function encodeBase64(of) {
  const bytes = asBufferSource(of);
  let out = "";
  for (let i = 0; i < bytes.length; i += 3) {
    const a = bytes[i];
    const b = i + 1 < bytes.length ? bytes[i + 1] : 0;
    const c = i + 2 < bytes.length ? bytes[i + 2] : 0;
    const triple = (a << 16) | (b << 8) | c;
    out += B64[(triple >> 18) & 63];
    out += B64[(triple >> 12) & 63];
    out += i + 1 < bytes.length ? B64[(triple >> 6) & 63] : "=";
    out += i + 2 < bytes.length ? B64[triple & 63] : "=";
  }
  return out;
}

export function decodeBase64(of) {
  try {
    const s = String(of).replace(/\s+/g, "");
    if (s.length % 4 === 1) return Err(cryptoError("bad base64 length"));
    const table = new Int16Array(128).fill(-1);
    for (let i = 0; i < 64; i++) table[B64.charCodeAt(i)] = i;
    const clean = s.replace(/=+$/, "");
    const out = new Uint8Array(Math.floor((clean.length * 3) / 4));
    let o = 0;
    for (let i = 0; i < clean.length; i += 4) {
      const c0 = table[clean.charCodeAt(i)] ?? -1;
      const c1 = table[clean.charCodeAt(i + 1)] ?? -1;
      const c2 = i + 2 < clean.length ? table[clean.charCodeAt(i + 2)] : 0;
      const c3 = i + 3 < clean.length ? table[clean.charCodeAt(i + 3)] : 0;
      if (c0 < 0 || c1 < 0 || (i + 2 < clean.length && c2 < 0) || (i + 3 < clean.length && c3 < 0)) {
        return Err(cryptoError("bad base64"));
      }
      const triple = (c0 << 18) | (c1 << 12) | (c2 << 6) | c3;
      out[o++] = (triple >> 16) & 255;
      if (i + 2 < clean.length) out[o++] = (triple >> 8) & 255;
      if (i + 3 < clean.length) out[o++] = triple & 255;
    }
    return Ok(out.subarray(0, o));
  } catch (e) {
    return Err(cryptoError(e && e.message ? e.message : e));
  }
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
