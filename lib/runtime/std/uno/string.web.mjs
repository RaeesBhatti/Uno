import { Less, Equal, Greater } from "./core.web.mjs";
import { Ok, Err, nullaryCtor, setLabels } from "../../uno_runtime.mjs";

export const ShortInput = nullaryCtor("ShortInput");
export const InvalidLength = nullaryCtor("InvalidLength");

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

export function fromCodePoint(of) {
  return String.fromCodePoint(Number(of));
}

export function utf16ColumnAtUtf8Offset(text, byteOffset) {
  const bytes = new TextEncoder().encode(String(text));
  let end = Math.max(0, Math.min(Number(byteOffset), bytes.length));
  while (end > 0 && end < bytes.length && (bytes[end] & 0xc0) === 0x80) end--;
  let start = end;
  while (start > 0 && bytes[start - 1] !== 0x0a) start--;
  return new TextDecoder().decode(bytes.subarray(start, end)).length;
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
    return Ok(new TextDecoder("utf-8", { fatal: true }).decode(bytes.subarray(0, count)));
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

setLabels(length, ["of"]);
setLabels(utf16Length, ["of"]);
setLabels(utf8ByteLength, ["of"]);
setLabels(firstUtf8Byte, ["of"]);
setLabels(fromCodePoint, ["of"]);
setLabels(utf16ColumnAtUtf8Offset, ["text", "byteOffset"]);
setLabels(utf16ColumnAtCodePointOffset, ["text", "codePointOffset"]);
setLabels(utf8OffsetAtUtf16Position, ["text", "line", "character"]);
setLabels(utf8Prefix, ["of", "byteCount"]);
setLabels(slice, ["of", "from", "to"]);
setLabels(contains, ["of", "substring"]);
setLabels(compare, ["left", "right"]);
setLabels(concat, ["left", "right"]);
setLabels(add, ["left", "right"]);
setLabels(eq, ["left", "right"]);
setLabels(lt, ["left", "right"]);
setLabels(le, ["left", "right"]);
setLabels(gt, ["left", "right"]);
setLabels(ge, ["left", "right"]);
setLabels(toString, ["of"]);
