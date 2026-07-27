import { Less, Equal, Greater } from "./core.mjs";
import { Ok, Err, nullaryCtor } from "../../runtime/ono_runtime.mjs";

const ShortInput = nullaryCtor("ShortInput");
const InvalidLength = nullaryCtor("InvalidLength");

export function length(of) {
  return Array.from(of).length;
}
export function utf16Length(of) {
  return of.length;
}
/** UTF-8 octet length (for HTTP Content-Length, etc.). */
export function utf8ByteLength(of) {
  return new TextEncoder().encode(of).length;
}

/**
 * First `byteCount` UTF-8 octets of `of`, decoded back to a string.
 * @param {string} of
 * @param {number} byteCount
 * @returns {{ tag: string, value?: unknown }}
 */
export function utf8Prefix(of, byteCount) {
  const n = Number(byteCount);
  if (!Number.isFinite(n) || n < 0 || !Number.isInteger(n)) {
    return Err(InvalidLength);
  }
  const bytes = new TextEncoder().encode(of == null ? "" : String(of));
  if (bytes.length < n) {
    return Err(ShortInput);
  }
  return Ok(new TextDecoder().decode(bytes.subarray(0, n)));
}

export function slice(of, from, to) {
  const chars = Array.from(of);
  return chars.slice(from, to).join("");
}
export function compare(left, right) {
  if (left < right) return Less;
  if (left > right) return Greater;
  return Equal;
}
export function concat(left, right) {
  return left + right;
}
export function add(left, right) {
  return left + right;
}
export function eq(left, right) {
  return left === right;
}
export function lt(left, right) {
  return left < right;
}
export function le(left, right) {
  return left <= right;
}
export function gt(left, right) {
  return left > right;
}
export function ge(left, right) {
  return left >= right;
}
