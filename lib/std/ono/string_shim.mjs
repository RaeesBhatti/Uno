import { Less, Equal, Greater } from "./core.mjs";
import { Ok, Err, nullaryCtor } from "../../runtime/ono_runtime.mjs";

const ShortInput = nullaryCtor("ShortInput");
const InvalidLength = nullaryCtor("InvalidLength");

export function length(of) {
  // Code-point length without materializing a full Array (was O(n) alloc per
  // call; escape/check loops that called this per character froze the UI).
  const s = of == null ? "" : String(of);
  let n = 0;
  for (const _ of s) n++;
  return n;
}
export function utf16Length(of) {
  return of.length;
}
/** UTF-8 octet length (for HTTP Content-Length, etc.). */
export function utf8ByteLength(of) {
  return new TextEncoder().encode(of).length;
}
export function firstUtf8Byte(of) {
  const bytes = new TextEncoder().encode(of == null ? "" : String(of));
  return bytes.length === 0 ? -1 : bytes[0];
}
export function fromCodePoint(of) {
  return String.fromCodePoint(Number(of));
}
export function utf16ColumnAtUtf8Offset(text, byteOffset) {
  const bytes = new TextEncoder().encode(String(text));
  const end = Math.max(0, Math.min(Number(byteOffset), bytes.length));
  let start = end;
  while (start > 0 && bytes[start - 1] !== 0x0a) start--;
  return new TextDecoder().decode(bytes.subarray(start, end)).length;
}
export function utf8OffsetAtUtf16Position(text, line, character) {
  const source = String(text);
  let start = 0;
  for (let current = 0; current < Number(line); current++) {
    const newline = source.indexOf("\n", start);
    if (newline < 0) return new TextEncoder().encode(source).length;
    start = newline + 1;
  }
  const end = source.indexOf("\n", start);
  const lineEnd = end < 0 ? source.length : end;
  let target = Math.min(start + Math.max(0, Number(character)), lineEnd);
  if (target > start && target < lineEnd) {
    const code = source.charCodeAt(target);
    if (code >= 0xdc00 && code <= 0xdfff) target--;
  }
  return new TextEncoder().encode(source.slice(0, target)).length;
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
  const s = of == null ? "" : String(of);
  // Stream code points — avoid Array.from of the whole string on every call.
  let i = 0;
  let start = null;
  let end = null;
  let idx = 0;
  const f = Number(from);
  const t = Number(to);
  while (i < s.length) {
    const cp = s.codePointAt(i);
    const w = cp > 0xffff ? 2 : 1;
    if (idx === f) start = i;
    if (idx === t) {
      end = i;
      break;
    }
    i += w;
    idx++;
  }
  if (start == null) return "";
  if (end == null) end = s.length;
  return s.slice(start, end);
}
export function contains(of, substring) {
  return String(of).includes(String(substring));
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
