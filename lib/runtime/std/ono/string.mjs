import { Less, Equal, Greater } from "./core.mjs";
import { setLabels } from "../../ono_runtime.mjs";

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
setLabels(slice, ["of", "from", "to"]);
setLabels(compare, ["left", "right"]);
setLabels(concat, ["left", "right"]);
setLabels(add, ["left", "right"]);
setLabels(eq, ["left", "right"]);
setLabels(lt, ["left", "right"]);
setLabels(le, ["left", "right"]);
setLabels(gt, ["left", "right"]);
setLabels(ge, ["left", "right"]);
setLabels(toString, ["of"]);
