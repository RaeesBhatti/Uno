import {
  Ok,
  Err,
  None,
  Some,
  nullaryCtor,
  numAdd,
  numSub,
  numMul,
  numDiv,
  numRem,
  numNeg,
  eq as runtimeEq,
} from "../../uno_runtime.mjs";

const D = "Float";

export function add(left, right) {
  return numAdd(left, right, D);
}
export function sub(left, right) {
  return numSub(left, right, D);
}
export function mul(left, right) {
  return numMul(left, right, D);
}
export function div(left, right) {
  return numDiv(left, right, D);
}
export function rem(left, right) {
  return numRem(left, right, D);
}
export function neg(of) {
  return numNeg(of, D);
}
export function eq(left, right) {
  return runtimeEq(left, right);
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

const NaN_ = () => nullaryCtor("NaN");
const PosInfinity = () => nullaryCtor("PosInfinity");
const NegInfinity = () => nullaryCtor("NegInfinity");

export function toString(of) {
  return String(of);
}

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

/// Correctly rounded finite decimal conversion for the private codec kernel.
/// `from` and `to` are UTF-8 byte offsets; JSON number tokens are ASCII.
export function parseFiniteDecimal(source, from, to) {
  if (typeof source !== "string" || !Number.isSafeInteger(from)
      || !Number.isSafeInteger(to) || from < 0 || to <= from) return None;
  const bytes = new TextEncoder().encode(source);
  if (to > bytes.byteLength) return None;
  const token = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes.slice(from, to));
  const value = Number(token);
  return Number.isFinite(value) ? Some(value) : None;
}
