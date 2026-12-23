// Web kernel for uno:crypto. Web Crypto owns cryptographic operations; this
// adapter only normalizes explicit Uno Result errors and bounded arguments.
import { Err, Ok, isErr, nullaryCtor, shapeCtor } from "../../uno_runtime.mjs";
import { constantTimeEqual } from "./bytes.web.mjs";

const Same = nullaryCtor("Same");
const Different = nullaryCtor("Different");

function cryptoError(message) {
  return shapeCtor("CryptoError", { message: String(message) });
}

function bytes(value, operation) {
  if (!(value instanceof Uint8Array)) {
    throw new TypeError(`${operation} requires Bytes`);
  }
  return value;
}

function subtle() {
  if (!globalThis.crypto?.subtle) {
    throw new Error("Web Crypto subtle API is unavailable");
  }
  return globalThis.crypto.subtle;
}

export async function sha256(of) {
  try {
    return Ok(new Uint8Array(await subtle().digest("SHA-256", bytes(of, "crypto.sha256"))));
  } catch (error) {
    return Err(cryptoError(`crypto.sha256: ${error?.message ?? error}`));
  }
}

const SHA256_K = new Uint32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85,
  0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1,
  0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
  0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee,
  0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]);

function rotateRight(value, count) {
  return ((value >>> count) | (value << (32 - count))) >>> 0;
}

export function sha256Sync(of) {
  try {
    const input = bytes(of, "crypto.sha256Sync");
    if (input.byteLength > 67_108_864) return Err(cryptoError("crypto.sha256Sync: input exceeds 64 MiB"));
    const bitLength = input.byteLength * 8;
    const paddedLength = ((input.byteLength + 9 + 63) >> 6) << 6;
    const message = new Uint8Array(paddedLength);
    message.set(input);
    message[input.byteLength] = 0x80;
    const view = new DataView(message.buffer);
    view.setUint32(paddedLength - 8, Math.floor(bitLength / 0x1_0000_0000), false);
    view.setUint32(paddedLength - 4, bitLength >>> 0, false);
    const hash = new Uint32Array([
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]);
    const words = new Uint32Array(64);
    for (let offset = 0; offset < message.byteLength; offset += 64) {
      for (let index = 0; index < 16; index += 1) words[index] = view.getUint32(offset + index * 4, false);
      for (let index = 16; index < 64; index += 1) {
        const x = words[index - 15];
        const y = words[index - 2];
        const s0 = rotateRight(x, 7) ^ rotateRight(x, 18) ^ (x >>> 3);
        const s1 = rotateRight(y, 17) ^ rotateRight(y, 19) ^ (y >>> 10);
        words[index] = (words[index - 16] + s0 + words[index - 7] + s1) >>> 0;
      }
      let [a, b, c, d, e, f, g, h] = hash;
      for (let index = 0; index < 64; index += 1) {
        const s1 = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25);
        const choice = (e & f) ^ (~e & g);
        const temp1 = (h + s1 + choice + SHA256_K[index] + words[index]) >>> 0;
        const s0 = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22);
        const majority = (a & b) ^ (a & c) ^ (b & c);
        const temp2 = (s0 + majority) >>> 0;
        h = g; g = f; f = e; e = (d + temp1) >>> 0;
        d = c; c = b; b = a; a = (temp1 + temp2) >>> 0;
      }
      hash[0] = (hash[0] + a) >>> 0; hash[1] = (hash[1] + b) >>> 0;
      hash[2] = (hash[2] + c) >>> 0; hash[3] = (hash[3] + d) >>> 0;
      hash[4] = (hash[4] + e) >>> 0; hash[5] = (hash[5] + f) >>> 0;
      hash[6] = (hash[6] + g) >>> 0; hash[7] = (hash[7] + h) >>> 0;
    }
    const digest = new Uint8Array(32);
    const output = new DataView(digest.buffer);
    for (let index = 0; index < hash.length; index += 1) output.setUint32(index * 4, hash[index], false);
    return Ok(digest);
  } catch (error) {
    return Err(cryptoError(`crypto.sha256Sync: ${error?.message ?? error}`));
  }
}

export async function sha1(of) {
  try {
    return Ok(new Uint8Array(await subtle().digest("SHA-1", bytes(of, "crypto.sha1"))));
  } catch (error) {
    return Err(cryptoError(`crypto.sha1: ${error?.message ?? error}`));
  }
}

// Small non-suspending protocol kernel. This is deliberately separate from
// Web Crypto's async digest so a native-style linear transport can complete a
// WebSocket handshake without retaining ownership across an await.
export function sha1Sync(of) {
  try {
    const input = bytes(of, "crypto.sha1Sync");
    if (input.byteLength > 67_108_864) {
      return Err(cryptoError("crypto.sha1Sync: input exceeds 64 MiB"));
    }
    const bitLength = input.byteLength * 8;
    const paddedLength = ((input.byteLength + 9 + 63) >> 6) << 6;
    const message = new Uint8Array(paddedLength);
    message.set(input);
    message[input.byteLength] = 0x80;
    const view = new DataView(message.buffer);
    view.setUint32(paddedLength - 8, Math.floor(bitLength / 0x1_0000_0000), false);
    view.setUint32(paddedLength - 4, bitLength >>> 0, false);

    let h0 = 0x67452301;
    let h1 = 0xefcdab89;
    let h2 = 0x98badcfe;
    let h3 = 0x10325476;
    let h4 = 0xc3d2e1f0;
    const words = new Uint32Array(80);
    for (let offset = 0; offset < message.byteLength; offset += 64) {
      for (let index = 0; index < 16; index += 1) {
        words[index] = view.getUint32(offset + index * 4, false);
      }
      for (let index = 16; index < 80; index += 1) {
        const value = words[index - 3] ^ words[index - 8] ^ words[index - 14] ^ words[index - 16];
        words[index] = ((value << 1) | (value >>> 31)) >>> 0;
      }
      let a = h0;
      let b = h1;
      let c = h2;
      let d = h3;
      let e = h4;
      for (let index = 0; index < 80; index += 1) {
        let f;
        let k;
        if (index < 20) {
          f = (b & c) | (~b & d);
          k = 0x5a827999;
        } else if (index < 40) {
          f = b ^ c ^ d;
          k = 0x6ed9eba1;
        } else if (index < 60) {
          f = (b & c) | (b & d) | (c & d);
          k = 0x8f1bbcdc;
        } else {
          f = b ^ c ^ d;
          k = 0xca62c1d6;
        }
        const rotated = ((a << 5) | (a >>> 27)) >>> 0;
        const temp = (rotated + (f >>> 0) + e + k + words[index]) >>> 0;
        e = d;
        d = c;
        c = ((b << 30) | (b >>> 2)) >>> 0;
        b = a;
        a = temp;
      }
      h0 = (h0 + a) >>> 0;
      h1 = (h1 + b) >>> 0;
      h2 = (h2 + c) >>> 0;
      h3 = (h3 + d) >>> 0;
      h4 = (h4 + e) >>> 0;
    }
    const digest = new Uint8Array(20);
    const output = new DataView(digest.buffer);
    output.setUint32(0, h0, false);
    output.setUint32(4, h1, false);
    output.setUint32(8, h2, false);
    output.setUint32(12, h3, false);
    output.setUint32(16, h4, false);
    return Ok(digest);
  } catch (error) {
    return Err(cryptoError(`crypto.sha1Sync: ${error?.message ?? error}`));
  }
}

export async function hmacSha256(key, data) {
  try {
    const imported = await subtle().importKey(
      "raw",
      bytes(key, "crypto.hmacSha256 key"),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["sign"],
    );
    return Ok(new Uint8Array(await subtle().sign(
      "HMAC",
      imported,
      bytes(data, "crypto.hmacSha256 data"),
    )));
  } catch (error) {
    return Err(cryptoError(`crypto.hmacSha256: ${error?.message ?? error}`));
  }
}

export function hmacSha256Sync(key, data) {
  try {
    let normalized = bytes(key, "crypto.hmacSha256Sync key");
    const input = bytes(data, "crypto.hmacSha256Sync data");
    if (normalized.length > 67_108_864 || input.length > 67_108_864) {
      return Err(cryptoError("crypto.hmacSha256Sync: input exceeds 64 MiB"));
    }
    if (normalized.length > 64) {
      const digest = sha256Sync(normalized);
      if (isErr(digest)) return digest;
      normalized = digest.value;
    }
    const innerPad = new Uint8Array(64);
    const outerPad = new Uint8Array(64);
    innerPad.fill(0x36);
    outerPad.fill(0x5c);
    for (let index = 0; index < normalized.length; index += 1) {
      innerPad[index] ^= normalized[index];
      outerPad[index] ^= normalized[index];
    }
    const innerInput = new Uint8Array(64 + input.length);
    innerInput.set(innerPad); innerInput.set(input, 64);
    const inner = sha256Sync(innerInput);
    if (isErr(inner)) return inner;
    const outerInput = new Uint8Array(96);
    outerInput.set(outerPad); outerInput.set(inner.value, 64);
    return sha256Sync(outerInput);
  } catch (error) {
    return Err(cryptoError(`crypto.hmacSha256Sync: ${error?.message ?? error}`));
  }
}

export async function pbkdf2Sha256(password, salt, iterations, keyLength) {
  if (!Number.isSafeInteger(iterations) || iterations < 1 || iterations > 1_000_000) {
    return Err(cryptoError("crypto.pbkdf2Sha256: iterations must be between 1 and 1000000"));
  }
  if (!Number.isSafeInteger(keyLength) || keyLength < 1 || keyLength > 1024) {
    return Err(cryptoError("crypto.pbkdf2Sha256: keyLength must be between 1 and 1024"));
  }
  try {
    const imported = await subtle().importKey(
      "raw",
      bytes(password, "crypto.pbkdf2Sha256 password"),
      "PBKDF2",
      false,
      ["deriveBits"],
    );
    const result = await subtle().deriveBits(
      { name: "PBKDF2", hash: "SHA-256", salt: bytes(salt, "crypto.pbkdf2Sha256 salt"), iterations },
      imported,
      keyLength * 8,
    );
    return Ok(new Uint8Array(result));
  } catch (error) {
    return Err(cryptoError(`crypto.pbkdf2Sha256: ${error?.message ?? error}`));
  }
}

// Web Crypto derives only asynchronously, so this runs the HMAC rounds here.
export function pbkdf2Sha256Sync(password, salt, iterations, keyLength) {
  if (!Number.isSafeInteger(iterations) || iterations < 1 || iterations > 1_000_000) {
    return Err(cryptoError("crypto.pbkdf2Sha256Sync: iterations must be between 1 and 1000000"));
  }
  if (!Number.isSafeInteger(keyLength) || keyLength < 1 || keyLength > 1024) {
    return Err(cryptoError("crypto.pbkdf2Sha256Sync: keyLength must be between 1 and 1024"));
  }
  try {
    // HMAC replaces a key longer than one block by its digest; do that once.
    let key = bytes(password, "crypto.pbkdf2Sha256Sync password");
    if (key.length > 64) key = digestValue(sha256Sync(key));
    const saltBytes = bytes(salt, "crypto.pbkdf2Sha256Sync salt");
    const message = new Uint8Array(saltBytes.length + 4);
    message.set(saltBytes);
    const output = new Uint8Array(keyLength);
    for (let offset = 0; offset < keyLength; offset += 32) {
      new DataView(message.buffer).setUint32(saltBytes.length, offset / 32 + 1, false);
      let round = digestValue(hmacSha256Sync(key, message));
      const block = round.slice();
      for (let iteration = 1; iteration < iterations; iteration += 1) {
        round = digestValue(hmacSha256Sync(key, round));
        for (let index = 0; index < 32; index += 1) block[index] ^= round[index];
      }
      output.set(block.subarray(0, Math.min(32, keyLength - offset)), offset);
    }
    return Ok(output);
  } catch (error) {
    return Err(cryptoError(`crypto.pbkdf2Sha256Sync: ${error?.message ?? error}`));
  }
}

function digestValue(result) {
  if (isErr(result)) throw new Error(result.value.message);
  return result.value;
}

export function randomBytes(count) {
  if (!Number.isSafeInteger(count) || count < 0 || count > 67_108_864) {
    return Err(cryptoError("crypto.randomBytes: count must be between 0 and 67108864"));
  }
  try {
    const output = new Uint8Array(count);
    for (let offset = 0; offset < output.length; offset += 65_536) {
      globalThis.crypto.getRandomValues(output.subarray(offset, Math.min(offset + 65_536, output.length)));
    }
    return Ok(output);
  } catch (error) {
    return Err(cryptoError(`crypto.randomBytes: ${error?.message ?? error}`));
  }
}

export function encodeBase64(of) {
  const input = bytes(of, "crypto.encodeBase64");
  let binary = "";
  for (let offset = 0; offset < input.length; offset += 0x8000) {
    binary += String.fromCharCode(...input.subarray(offset, Math.min(offset + 0x8000, input.length)));
  }
  return btoa(binary);
}

export function decodeBase64(of) {
  try {
    if (typeof of !== "string" || of.length % 4 !== 0) throw new Error("invalid base64 length");
    // Match the portable Uno decoder: complete ASCII quartets, with padding
    // only in the final quartet. atob alone permits whitespace and missing padding.
    if (!/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(of)) {
      throw new Error("invalid base64 character or padding");
    }
    const binary = atob(of);
    const output = new Uint8Array(binary.length);
    for (let index = 0; index < binary.length; index += 1) output[index] = binary.charCodeAt(index);
    return Ok(output);
  } catch (error) {
    return Err(cryptoError(`crypto.decodeBase64: ${error?.message ?? error}`));
  }
}

export function xor(left, right) {
  const a = bytes(left, "crypto.xor left");
  const b = bytes(right, "crypto.xor right");
  if (a.length !== b.length) return Err(cryptoError("crypto.xor: lengths differ"));
  const output = new Uint8Array(a.length);
  for (let index = 0; index < a.length; index += 1) output[index] = a[index] ^ b[index];
  return Ok(output);
}

function ecdsaDerToRaw(value) {
  if (value.length === 64) return value;
  let at = 0;
  if (value[at++] !== 0x30) throw new Error("ECDSA signature is not a DER sequence");
  const sequenceLength = value[at++];
  if (sequenceLength !== value.length - at || value[at++] !== 0x02) throw new Error("invalid ECDSA DER length");
  const rLength = value[at++];
  const r = value.subarray(at, at + rLength); at += rLength;
  if (at >= value.length || value[at++] !== 0x02) throw new Error("invalid ECDSA DER integer");
  const sLength = value[at++];
  const s = value.subarray(at, at + sLength); at += sLength;
  if (at !== value.length || rLength < 1 || rLength > 33 || sLength < 1 || sLength > 33) {
    throw new Error("invalid ECDSA DER scalar");
  }
  const rPad = r[0] === 0 ? 1 : 0;
  const sPad = s[0] === 0 ? 1 : 0;
  const raw = new Uint8Array(64);
  raw.set(r.subarray(rPad), 32 - (rLength - rPad));
  raw.set(s.subarray(sPad), 64 - (sLength - sPad));
  return raw;
}

export async function verifySignature(algorithm, subjectPublicKeyInfo, message, signature) {
  try {
    const spki = bytes(subjectPublicKeyInfo, "crypto.verifySignature subjectPublicKeyInfo");
    const data = bytes(message, "crypto.verifySignature message");
    let sig = bytes(signature, "crypto.verifySignature signature");
    const s = subtle();
    if (algorithm === "ed25519") {
      if (spki.length !== 44 || sig.length !== 64) throw new Error("malformed Ed25519 key or signature length");
      const key = await s.importKey("spki", spki, { name: "Ed25519" }, false, ["verify"]);
      return Ok(await s.verify({ name: "Ed25519" }, key, sig, data));
    }
    if (algorithm === "ecdsa-p256-sha256") {
      if (spki.length !== 91) throw new Error("malformed P-256 key length");
      sig = ecdsaDerToRaw(sig);
      const key = await s.importKey("spki", spki, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
      return Ok(await s.verify({ name: "ECDSA", hash: "SHA-256" }, key, sig, data));
    }
    return Err(cryptoError("crypto.verifySignature: unsupported algorithm"));
  } catch (error) {
    return Err(cryptoError(`crypto.verifySignature: ${error?.message ?? error}`));
  }
}

export function verifySignatureSync() {
  return Err(cryptoError("crypto.verifySignatureSync: unavailable on the web target; use verifySignature"));
}

export function secureEqual(left, right) {
  const a = bytes(left, "crypto.secureEqual left");
  const b = bytes(right, "crypto.secureEqual right");
  return constantTimeEqual(a, b);
}

export function secureCompare(left, right) {
  return secureEqual(left, right) ? Same : Different;
}

export async function aes256GcmSeal(key, nonce, plaintext, associatedData) {
  try {
    const rawKey = bytes(key, "crypto.aes256GcmSeal key");
    const iv = bytes(nonce, "crypto.aes256GcmSeal nonce");
    const input = bytes(plaintext, "crypto.aes256GcmSeal plaintext");
    const aad = bytes(associatedData, "crypto.aes256GcmSeal associatedData");
    if (rawKey.length !== 32 || iv.length !== 12) throw new Error("invalid AES-256-GCM key or nonce length");
    if (input.length > 67_108_864 || aad.length > 67_108_864) throw new Error("input exceeds 64 MiB");
    const imported = await subtle().importKey("raw", rawKey, { name: "AES-GCM" }, false, ["encrypt"]);
    const output = await subtle().encrypt(
      { name: "AES-GCM", iv, additionalData: aad, tagLength: 128 },
      imported,
      input,
    );
    return Ok(new Uint8Array(output));
  } catch (error) {
    return Err(cryptoError(`crypto.aes256GcmSeal: ${error?.message ?? error}`));
  }
}

export function aes256GcmSealSync() {
  return Err(cryptoError("crypto.aes256GcmSealSync: unavailable on the web target; use aes256GcmSeal"));
}

export async function aes256GcmOpen(key, nonce, sealed, associatedData) {
  try {
    const rawKey = bytes(key, "crypto.aes256GcmOpen key");
    const iv = bytes(nonce, "crypto.aes256GcmOpen nonce");
    const input = bytes(sealed, "crypto.aes256GcmOpen sealed");
    const aad = bytes(associatedData, "crypto.aes256GcmOpen associatedData");
    if (rawKey.length !== 32 || iv.length !== 12 || input.length < 16) throw new Error("invalid AES-256-GCM key, nonce, or sealed length");
    if (input.length > 67_108_880 || aad.length > 67_108_864) throw new Error("input exceeds 64 MiB");
    const imported = await subtle().importKey("raw", rawKey, { name: "AES-GCM" }, false, ["decrypt"]);
    const output = await subtle().decrypt(
      { name: "AES-GCM", iv, additionalData: aad, tagLength: 128 },
      imported,
      input,
    );
    return Ok(new Uint8Array(output));
  } catch (error) {
    return Err(cryptoError(`crypto.aes256GcmOpen: ${error?.message ?? error}`));
  }
}

export function aes256GcmOpenSync() {
  return Err(cryptoError("crypto.aes256GcmOpenSync: unavailable on the web target; use aes256GcmOpen"));
}

// Native OpenSSL streams do not exist on the web target. Starting one returns
// a CryptoError, so uno:crypto uses its portable Uno digest kernels and AES-GCM
// streaming reports itself unavailable (Web Crypto has no incremental digest or
// AES-GCM interface). No web value can reach the remaining stream operations.
function nativeStreamUnavailable(operation) {
  return Err(cryptoError(`crypto.${operation}: OpenSSL streaming is unavailable on the web target`));
}

function noNativeStream(operation) {
  throw new TypeError(`crypto.${operation}: no native stream exists on the web target`);
}

export function startDigestStream() {
  return nativeStreamUnavailable("digestStart");
}

export function updateDigestStream() {
  noNativeStream("digestUpdate");
}

export function finishDigestStream() {
  noNativeStream("digestFinish");
}

export function abortDigestStream() {
  noNativeStream("digestAbort");
}

export function startGcmStream(decrypting) {
  return nativeStreamUnavailable(decrypting ? "aes256GcmOpenStart" : "aes256GcmSealStart");
}

export function updateGcmStream() {
  noNativeStream("aes256GcmUpdate");
}

export function sealFinishGcmStream() {
  noNativeStream("aes256GcmSealFinish");
}

export function openFinishGcmStream() {
  noNativeStream("aes256GcmOpenFinish");
}

export function abortGcmStream() {
  noNativeStream("aes256GcmAbort");
}
