// Web implementation of ono:i32 protocol methods (R-OP-OVERLOAD).
import {
  numAdd, numSub, numMul, numDiv, numRem, numNeg,
  eq as runtimeEq,
} from "../../ono_runtime.mjs";

const D = "I32";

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

import { Ok, Err } from "../../ono_runtime.mjs";
import { OutOfRange } from "./core.web.mjs";

export function fromInt(of) {
  if (!Number.isInteger(of) || of < -2147483648 || of > 2147483647) return Err(OutOfRange);
  return Ok(of);
}
export function toInt(of) { return of; }
export function toString(of) { return String(of); }
