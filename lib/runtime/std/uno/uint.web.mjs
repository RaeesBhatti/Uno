// Web implementation of uno:uint protocol methods (R-OP-OVERLOAD).
import {
  numAdd, numSub, numMul, numDiv, numRem, numNeg,
  eq as runtimeEq,
} from "../../uno_runtime.mjs";

const D = "UInt";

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
  if (!Number.isInteger(of) || of < 0 || !Number.isSafeInteger(of)) return Err(OutOfRange);
  return Ok(of);
}
export function from(of) { return fromInt(of); }
export function toInt(of) { return of; }
export function toString(of) { return String(of); }
