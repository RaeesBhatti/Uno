import { Some, None, Ok, Err, nullaryCtor } from "../../runtime/ono_runtime.mjs";

const OutOfRange = nullaryCtor("OutOfRange");

export function empty() {
  return new Uint8Array(0);
}

export function length(of) {
  return of.byteLength;
}

export function concat(left, right) {
  const out = new Uint8Array(left.byteLength + right.byteLength);
  out.set(left, 0);
  out.set(right, left.byteLength);
  return out;
}

export function slice(of, from, to) {
  return of.slice(from, to);
}

export function get(of, at) {
  if (!Number.isInteger(at) || at < 0 || at >= of.byteLength) return None;
  return Some(of[at]);
}

export function fromUtf8(of) {
  return new TextEncoder().encode(of);
}

export function toUtf8(of) {
  try {
    return Some(new TextDecoder("utf-8", { fatal: true }).decode(of));
  } catch {
    return None;
  }
}

export function fromIntList(of) {
  const arr = Array.isArray(of) ? of : [];
  const out = new Uint8Array(arr.length);
  for (let i = 0; i < arr.length; i++) {
    out[i] = Number(arr[i]) & 0xff;
  }
  return out;
}

export function toIntList(of) {
  const out = [];
  for (let i = 0; i < of.byteLength; i++) out.push(of[i]);
  return out;
}

export function u8(of) {
  return new Uint8Array([Number(of) & 0xff]);
}

export function i32Be(of) {
  const n = Number(of) | 0;
  return new Uint8Array([(n >>> 24) & 0xff, (n >>> 16) & 0xff, (n >>> 8) & 0xff, n & 0xff]);
}

export function i16Be(of) {
  const n = Number(of) | 0;
  return new Uint8Array([(n >>> 8) & 0xff, n & 0xff]);
}

export function readI32Be(of, at) {
  const i = Number(at);
  if (!Number.isInteger(i) || i < 0 || i + 4 > of.byteLength) return Err(OutOfRange);
  const v = ((of[i] << 24) | (of[i + 1] << 16) | (of[i + 2] << 8) | of[i + 3]) | 0;
  // Interpret as unsigned 32 for lengths often needed
  return Ok(v >>> 0);
}

export function readI16Be(of, at) {
  const i = Number(at);
  if (!Number.isInteger(i) || i < 0 || i + 2 > of.byteLength) return Err(OutOfRange);
  return Ok(((of[i] << 8) | of[i + 1]) | 0);
}

export function readU8(of, at) {
  const i = Number(at);
  if (!Number.isInteger(i) || i < 0 || i >= of.byteLength) return Err(OutOfRange);
  return Ok(of[i]);
}


