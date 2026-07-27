import {
  Ok, Err,
  numAdd, numSub, numMul, numDiv, numRem, numNeg,
  eq as runtimeEq,
} from "../../runtime/ono_runtime.mjs";

const D = "Float";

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

function NaN_() {
  return Object.freeze({ tag: "NaN" });
}
function PosInfinity() {
  return Object.freeze({ tag: "PosInfinity" });
}
function NegInfinity() {
  return Object.freeze({ tag: "NegInfinity" });
}

export function toString(of) {
  return String(of);
}

/** Host boundary: only finite numbers are Ono `Float`. */
export function fromHost(of) {
  if (typeof of !== "number") {
    return Err(NaN_());
  }
  if (Number.isNaN(of)) {
    return Err(NaN_());
  }
  if (of === Number.POSITIVE_INFINITY) {
    return Err(PosInfinity());
  }
  if (of === Number.NEGATIVE_INFINITY) {
    return Err(NegInfinity());
  }
  return Ok(of);
}
