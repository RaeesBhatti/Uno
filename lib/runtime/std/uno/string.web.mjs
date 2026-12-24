import { Less, Equal, Greater, OutOfRange } from "./core.web.mjs";
import { Ok, Err, Some, None, list, nullaryCtor } from "../../uno_runtime.mjs";

export const ShortInput = nullaryCtor("ShortInput");
export const InvalidLength = nullaryCtor("InvalidLength");
export const Empty = nullaryCtor("Empty");
export const NonEmpty = nullaryCtor("NonEmpty");
export const Blank = nullaryCtor("Blank");
export const NotBlank = nullaryCtor("NotBlank");
export const AffixPresent = nullaryCtor("AffixPresent");
export const AffixAbsent = nullaryCtor("AffixAbsent");
export const NegativeCount = nullaryCtor("NegativeCount");
export const ResultTooLong = nullaryCtor("ResultTooLong");

// Mirrors string.uno: results longer than 2^27 code points are refused.
const maxBuiltLength = 134217728;
// Unicode White_Space, exactly as string.uno's `spacing` (U+FEFF excluded).
const whitespace = "\\t\\n\\v\\f\\r \\u0085\\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000";
const leadingWhitespace = new RegExp(`^[${whitespace}]+`, "u");
const whitespaceUnit = new RegExp(`[${whitespace}]`);
const onlyWhitespace = new RegExp(`^[${whitespace}]*$`, "u");

export function toLowerCase(of) {
  return of.toLowerCase();
}

export function toUpperCase(of) {
  return of.toUpperCase();
}

export function length(of) {
  // Code-point length without materializing a full Array (was O(n) alloc per call;
  // escape loops called this per character → O(n²) + GC thrash / UI freeze).
  const s = of == null ? "" : String(of);
  let n = 0;
  for (const _ of s) n++;
  return n;
}

export function utf16Length(of) {
  return of.length;
}

export function utf8ByteLength(of) {
  return new TextEncoder().encode(of == null ? "" : String(of)).length;
}

export function firstUtf8Byte(of) {
  const bytes = new TextEncoder().encode(of == null ? "" : String(of));
  return bytes.length === 0 ? -1 : bytes[0];
}

function isScalar(value) {
  return Number.isSafeInteger(value) && value >= 0 && value <= 0x10ffff && !(value >= 0xd800 && value <= 0xdfff);
}

export function fromCodePoint(of) {
  return isScalar(of) ? Ok(String.fromCodePoint(of)) : Err(OutOfRange);
}

export function utf16ColumnAtUtf8Offset(text, byteOffset) {
  const bytes = new TextEncoder().encode(String(text));
  let end = Math.max(0, Math.min(Number(byteOffset), bytes.length));
  while (end > 0 && end < bytes.length && (bytes[end] & 0xc0) === 0x80) end--;
  let start = end;
  while (start > 0 && bytes[start - 1] !== 0x0a) start--;
  return new TextDecoder("utf-8", { ignoreBOM: true }).decode(bytes.subarray(start, end)).length;
}

export function utf16ColumnAtCodePointOffset(text, codePointOffset) {
  const source = String(text);
  const wanted = Math.max(0, Number(codePointOffset));
  let utf16Offset = 0;
  let codePoints = 0;
  while (utf16Offset < source.length && codePoints < wanted) {
    const value = source.codePointAt(utf16Offset);
    utf16Offset += value > 0xffff ? 2 : 1;
    codePoints++;
  }
  const lineStart = source.lastIndexOf("\n", utf16Offset - 1) + 1;
  return utf16Offset - lineStart;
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

export function utf8Prefix(of, byteCount) {
  const count = Number(byteCount);
  if (!Number.isSafeInteger(count) || count < 0) return Err(InvalidLength);
  const bytes = new TextEncoder().encode(of == null ? "" : String(of));
  if (bytes.length < count) return Err(ShortInput);
  try {
    return Ok(new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes.subarray(0, count)));
  } catch {
    return Err(InvalidLength);
  }
}

export function slice(of, from, to) {
  const s = of == null ? "" : String(of);
  // Stream code points without Array.from of the whole string on every call.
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

export function toString(of) {
  return of;
}

export function isEmpty(of) {
  return of === "" ? Empty : NonEmpty;
}

export function isBlank(of) {
  return onlyWhitespace.test(of) ? Blank : NotBlank;
}

export function startsWith(of, prefix) {
  return of.startsWith(prefix) ? AffixPresent : AffixAbsent;
}

export function endsWith(of, suffix) {
  return of.endsWith(suffix) ? AffixPresent : AffixAbsent;
}

export function stripPrefix(of, prefix) {
  return of.startsWith(prefix) ? Some(of.slice(prefix.length)) : None;
}

export function stripSuffix(of, suffix) {
  return of.endsWith(suffix) ? Some(of.slice(0, of.length - suffix.length)) : None;
}

// UTF-16 offset of code point index `index` (clamped to the string end).
function utf16Offset(of, index) {
  let offset = 0;
  for (let count = 0; count < index && offset < of.length; count++) {
    offset += of.codePointAt(offset) > 0xffff ? 2 : 1;
  }
  return offset;
}

export function indexOf(of, needle, from) {
  const start = Math.min(Math.max(Number(from), 0), length(of));
  if (needle === "") return Some(start);
  const found = of.indexOf(needle, utf16Offset(of, start));
  return found < 0 ? None : Some(length(of.slice(0, found)));
}

export function lastIndexOf(of, needle) {
  const found = of.lastIndexOf(needle);
  return found < 0 ? None : Some(length(of.slice(0, found)));
}

export function trim(of) {
  return trimEnd(trimStart(of));
}

export function trimStart(of) {
  return of.replace(leadingWhitespace, "");
}

// A backward scan: an unanchored `[...]+$` regex would retry every interior
// whitespace run and go quadratic. All whitespace scalars are single units.
export function trimEnd(of) {
  let end = of.length;
  while (end > 0 && whitespaceUnit.test(of[end - 1])) end--;
  return of.slice(0, end);
}

export function split(of, separator) {
  return list(separator === "" ? Array.from(of) : of.split(separator));
}

export function lines(of) {
  const segments = of.split("\n");
  if (segments[segments.length - 1] === "") segments.pop();
  const last = segments.length - 1;
  // Only a "\r" that preceded a "\n" is part of the terminator.
  return list(segments.map((line, index) => (index < last || of.endsWith("\n")) && line.endsWith("\r") ? line.slice(0, -1) : line));
}

export function join(items, separator) {
  return Array.from(items).join(separator);
}

export function replace(of, target, replacement) {
  const found = of.indexOf(target);
  return found < 0 ? of : of.slice(0, found) + replacement + of.slice(found + target.length);
}

export function replaceAll(of, target, replacement) {
  if (target === "") return replacement + Array.from(of, (char) => char + replacement).join("");
  return of.split(target).join(replacement);
}

export function repeat(of, count) {
  if (count < 0) return Err(NegativeCount);
  if (length(of) * count > maxBuiltLength) return Err(ResultTooLong);
  return Ok(of.repeat(count));
}

function padded(of, targetLength, fill, place) {
  const current = length(of);
  const unit = length(fill);
  if (targetLength <= current || unit === 0) return Ok(of);
  if (targetLength > maxBuiltLength) return Err(ResultTooLong);
  const missing = targetLength - current;
  return Ok(place(fill.repeat(Math.floor(missing / unit)) + fill.slice(0, utf16Offset(fill, missing % unit))));
}

export function padStart(of, targetLength, fill) {
  return padded(of, targetLength, fill, (pad) => pad + of);
}

export function padEnd(of, targetLength, fill) {
  return padded(of, targetLength, fill, (pad) => of + pad);
}

export function chars(of) {
  return list(Array.from(of));
}

export function codePoints(of) {
  return list(Array.from(of, (char) => char.codePointAt(0)));
}

export function fromCodePoints(of) {
  const parts = [];
  for (const value of of) {
    if (!isScalar(value)) return Err(OutOfRange);
    parts.push(String.fromCodePoint(value));
  }
  return Ok(parts.join(""));
}
