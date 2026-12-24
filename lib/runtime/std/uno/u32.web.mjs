// Web implementation of uno:u32 protocol methods (R-OP-OVERLOAD).
import {
  numAdd, numSub, numMul, numDiv, numRem, numNeg,
  eq as runtimeEq,
} from "../../uno_runtime.mjs";

const D = "U32";

export function add(left, right) { return numAdd(left, right, D); }
export function sub(left, right) { return numSub(left, right, D); }
export function mul(left, right) { return numMul(left, right, D); }
export function div(left, right) { return numDiv(left, right, D); }
export function rem(left, right) { return numRem(left, right, D); }
export function neg(of) { return numNeg(of, D); }
export function eq(left, right) { return runtimeEq(left, right); }
export function lt(left, right) { return left < right; }
export function le(left, right) { return left <= right; }
export function gt(left, right) { return left > right; }
export function ge(left, right) { return left >= right; }

import { Ok, Err } from "../../uno_runtime.mjs";
import { OutOfRange } from "./core.web.mjs";

export function fromInt(of) {
  if (!Number.isInteger(of) || of < 0 || of > 4294967295) return Err(OutOfRange);
  return Ok(of);
}
export function fromIntWrapping(of) { return of >>> 0; }
export function toInt(of) { return of; }
export function toString(of) { return String(of); }

export function wrappingAdd(left, right) { return (left + right) >>> 0; }
export function bitAnd(left, right) { return (left & right) >>> 0; }
export function bitXor(left, right) { return (left ^ right) >>> 0; }
export function bitNot(of) { return (~of) >>> 0; }
function shift(by) {
  if (!Number.isInteger(by) || by < 0 || by > 31) throw new Error("U32 shift must be in 0...31");
  return by;
}
export function logicalShiftRight(of, by) { return of >>> shift(by); }
export function rotateLeft(of, by) {
  const n = shift(by);
  return n === 0 ? of >>> 0 : ((of << n) | (of >>> (32 - n))) >>> 0;
}
export function rotateRight(of, by) {
  const n = shift(by);
  return n === 0 ? of >>> 0 : ((of >>> n) | (of << (32 - n))) >>> 0;
}
