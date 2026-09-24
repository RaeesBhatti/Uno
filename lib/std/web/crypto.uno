// web:crypto — portable crypto: Web Crypto for hash/HMAC/PBKDF2; pure hex/xor/base64url helpers.
// Works in Node (globalThis.crypto) and browsers. Hash ops are async (subtle API).

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:string"
import "uno:int"
import "uno:list"

export type CryptoError = | CryptoError(message: String)

// Host kernels: Web Crypto (async) + getRandomValues/base64 (sync).
extern "./crypto_shim.mjs" {
  function sha256 as rawSha256(of: Bytes): AsyncResult<Bytes, CryptoError>
  function hmacSha256 as rawHmacSha256(
    key: Bytes,
    data: Bytes,
  ): AsyncResult<Bytes, CryptoError>
  function pbkdf2Sha256 as rawPbkdf2(
    password: Bytes,
    salt: Bytes,
    iterations: Int,
    keyLen: Int,
  ): AsyncResult<Bytes, CryptoError>
  function randomBytes as rawRandom(n: Int): Bytes
  function encodeBase64 as rawB64(of: Bytes): String
  function decodeBase64 as rawDecodeB64(of: String): Result<Bytes, CryptoError>
}

export async function sha256(of: Bytes): AsyncResult<Bytes, CryptoError> {
  return await rawSha256(of)
}

export async function hmacSha256(
  key: Bytes,
  data: Bytes,
): AsyncResult<Bytes, CryptoError> {
  return await rawHmacSha256(key, data)
}

export async function pbkdf2Sha256(
  password: Bytes,
  salt: Bytes,
  iterations: Int,
  keyLen: Int,
): AsyncResult<Bytes, CryptoError> {
  return await rawPbkdf2(password, salt, iterations, keyLen)
}

export function randomBytes(n: Int): Bytes {
  return rawRandom(n)
}

export function encodeBase64(of: Bytes): String {
  return rawB64(of)
}

export function decodeBase64(of: String): Result<Bytes, CryptoError> {
  return rawDecodeB64(of)
}

// ── Pure codecs on Bytes (no host) ─────────────────────────────────────

export function encodeHex(of: Bytes): String {
  let ints = bytes.toIntList(of: of)
  return hexFromInts(xs: ints, acc: "")
}

export function decodeHex(of: String): Result<Bytes, CryptoError> {
  let len = string.length(of: of)
  let rem = match len % 2 | Ok(v) => v | Err(_) => 1
  if (rem != 0) {
    return Err(CryptoError(message: "odd hex length"))
  }
  return match hexToInts(s: of, i: 0, acc: []) {
    Err(e) => Err(e),
    Ok(xs) => Ok(bytes.fromIntList(of: list.reverse(of: xs))),
  }
}

export function xorBytes(left: Bytes, right: Bytes): Result<Bytes, CryptoError> {
  if (bytes.length(of: left) != bytes.length(of: right)) {
    return Err(CryptoError(message: "xor length mismatch"))
  }
  let a = bytes.toIntList(of: left)
  let b = bytes.toIntList(of: right)
  return match xorLists(a: a, b: b, acc: []) {
    Err(e) => Err(e),
    Ok(xs) => Ok(bytes.fromIntList(of: list.reverse(of: xs))),
  }
}

/// Convenience: base64url random id (n random bytes). Sync (getRandomValues).
export function randomId(n: Int): String {
  let raw = encodeBase64(of: randomBytes(n: n))
  return b64url(s: raw, i: 0, acc: "")
}

/// Convenience: hex of n random bytes. Sync.
export function randomHex(n: Int): String {
  return encodeHex(of: randomBytes(n: n))
}

/// Convenience: SHA-256 hex of a UTF-8 string (async Web Crypto).
export async function sha256Hex(of: String): AsyncResult<String, CryptoError> {
  let dig = try await sha256(of: bytes.fromUtf8(of: of))
  return Ok(encodeHex(of: dig))
}

function hexFromInts(xs: List<Int>, acc: String): String {
  return match xs {
    [] => acc,
    [b, ...rest] => {
      let hi = match b / 16 | Ok(v) => v | Err(_) => 0
      let lo = match b % 16 | Ok(v) => v | Err(_) => 0
      produce hexFromInts(xs: rest, acc: acc + nibbleHex(n: hi) + nibbleHex(n: lo))
    },
  }
}

function hexToInts(s: String, i: Int, acc: List<Int>): Result<List<Int>, CryptoError> {
  let len = string.length(of: s)
  if (i >= len) {
    return Ok(acc)
  }
  let i2 = match i + 2 | Ok(v) => v | Err(_) => len
  let pair = string.slice(of: s, from: i, to: i2)
  let hiCh = string.slice(of: pair, from: 0, to: 1)
  let loCh = string.slice(of: pair, from: 1, to: 2)
  return match nibbleVal(ch: hiCh) {
    None => Err(CryptoError(message: "bad hex")),
    Some(hi) => match nibbleVal(ch: loCh) {
      None => Err(CryptoError(message: "bad hex")),
      Some(lo) => {
        let scaled = match hi * 16 | Ok(v) => v | Err(_) => 0
        let byte = match scaled + lo | Ok(v) => v | Err(_) => 0
        produce hexToInts(s: s, i: i2, acc: list.prepend(item: byte, onto: acc))
      },
    },
  }
}

function xorLists(a: List<Int>, b: List<Int>, acc: List<Int>): Result<List<Int>, CryptoError> {
  return match a {
    [] => match b {
      [] => Ok(acc),
      _ => Err(CryptoError(message: "xor length mismatch")),
    },
    [x, ...ar] => match b {
      [] => Err(CryptoError(message: "xor length mismatch")),
      [y, ...br] => {
        let z = xor8(x: x, y: y, bit: 1, acc: 0)
        produce xorLists(a: ar, b: br, acc: list.prepend(item: z, onto: acc))
      },
    },
  }
}

function xor8(x: Int, y: Int, bit: Int, acc: Int): Int {
  if (bit > 128) {
    return acc
  }
  let xb = bitParity(n: x, bit: bit)
  let yb = bitParity(n: y, bit: bit)
  let outBit = if (xb == yb) {
    produce 0
  } else {
    produce bit
  }
  let nextAcc = match acc + outBit | Ok(v) => v | Err(_) => acc
  let nextBit = match bit * 2 | Ok(v) => v | Err(_) => 256
  return xor8(x: x, y: y, bit: nextBit, acc: nextAcc)
}

function bitParity(n: Int, bit: Int): Int {
  return match n / bit {
    Err(_) => 0,
    Ok(v) => match v % 2 {
      Ok(r) => r,
      Err(_) => 0,
    },
  }
}

function nibbleHex(n: Int): String {
  return match n {
    0 => "0",
    1 => "1",
    2 => "2",
    3 => "3",
    4 => "4",
    5 => "5",
    6 => "6",
    7 => "7",
    8 => "8",
    9 => "9",
    10 => "a",
    11 => "b",
    12 => "c",
    13 => "d",
    14 => "e",
    15 => "f",
    _ => "0",
  }
}

function nibbleVal(ch: String): Option<Int> {
  return match ch {
    "0" => Some(0),
    "1" => Some(1),
    "2" => Some(2),
    "3" => Some(3),
    "4" => Some(4),
    "5" => Some(5),
    "6" => Some(6),
    "7" => Some(7),
    "8" => Some(8),
    "9" => Some(9),
    "a" => Some(10),
    "b" => Some(11),
    "c" => Some(12),
    "d" => Some(13),
    "e" => Some(14),
    "f" => Some(15),
    "A" => Some(10),
    "B" => Some(11),
    "C" => Some(12),
    "D" => Some(13),
    "E" => Some(14),
    "F" => Some(15),
    _ => None,
  }
}

function b64url(s: String, i: Int, acc: String): String {
  let len = string.length(of: s)
  if (i >= len) {
    return acc
  }
  let next = match i + 1 | Ok(v) => v | Err(_) => len
  let ch = string.slice(of: s, from: i, to: next)
  if (ch == "=") {
    return b64url(s: s, i: next, acc: acc)
  }
  let piece = match ch {
    "+" => "-",
    "/" => "_",
    other => other,
  }
  return b64url(s: s, i: next, acc: acc + piece)
}
