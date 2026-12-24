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

const MAXIMUM_DECIMAL_BYTES = 67108864;

/** A digit or one of `+ - . e E`. */
function isDecimalByte(byte) {
  return (byte >= 48 && byte <= 57) || byte === 43 || byte === 45 || byte === 46 || byte === 69 || byte === 101;
}

/// Correctly rounded finite decimal conversion for the private codec kernel.
/// `from` and `to` are UTF-8 byte offsets. `Number` alone would also accept
/// spaces, a byte-order mark and radix prefixes, so only the bytes of a decimal
/// reach it; the native build makes the same check.
export function parseFiniteDecimal(source, from, to) {
  if (typeof source !== "string" || !Number.isSafeInteger(from)
      || !Number.isSafeInteger(to) || from < 0 || to <= from) return None;
  const bytes = new TextEncoder().encode(source);
  if (to > bytes.byteLength || to - from > MAXIMUM_DECIMAL_BYTES) return None;
  const token = bytes.subarray(from, to);
  if (!token.every(isDecimalByte)) return None;
  const value = Number(new TextDecoder().decode(token));
  return Number.isFinite(value) ? Some(value) : None;
}
