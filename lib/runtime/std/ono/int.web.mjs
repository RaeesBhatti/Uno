// Shim for ono:int protocol methods.
import {
  numAdd, numSub, numMul, numDiv, numRem, numNeg,
  eq as runtimeEq,
  isSome, Ok, Err, nullaryCtor,
} from "../../ono_runtime.mjs";

const D = "Int";
export const InvalidInt = nullaryCtor("InvalidInt");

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

// Mixed overloads share Int domain (fixed-width values are still JS numbers).
export const mixAdd = add;
export const mixSub = sub;
export const mixMul = mul;
export const mixDiv = div;
export const mixRem = rem;
export const mixEq = eq;
export const mixLt = lt;
export const mixLe = le;
export const mixGt = gt;
export const mixGe = ge;

export function toString(of) { return String(isSome(of) ? of.value : of); }
export function toFloat(of) { return of; }

/** Base-10 integer text → Result<Int, ParseError>. */
export function fromString(of) {
  if (typeof of !== "string" || !/^-?\d+$/.test(of)) {
    return Err(InvalidInt);
  }
  const n = Number(of);
  if (!Number.isSafeInteger(n)) {
    return Err(InvalidInt);
  }
  return Ok(n);
}

/** Identity cast fixed-width / Int → Int carrier for mixed ops. */
export function widen(of) { return of; }
