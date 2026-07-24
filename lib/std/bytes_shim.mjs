import { Some, None } from "../runtime/ono_runtime.mjs";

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
  // Byte as language U8 (0…255 number).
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
