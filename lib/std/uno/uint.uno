// uno:uint — checked protocol methods for the language type `UInt`.

import { OutOfRange } from "uno:core"
import "uno:internal/fixed_int_kernel" as fixed

extern "rt:uno/fixed_int" {
  function narrow as narrowUnchecked(of: Int): UInt
  function widen as widenToInt(of: UInt): Int
}

export function add(left: UInt, right: UInt): Result<UInt, ArithError> {
  let value = try fixed.unsignedAdd(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
    maximum: 9007199254740991,
  )
  return Ok(narrowUnchecked(of: value))
}

export function sub(left: UInt, right: UInt): Result<UInt, ArithError> {
  let value = try fixed.unsignedSub(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function mul(left: UInt, right: UInt): Result<UInt, ArithError> {
  let value = try fixed.unsignedMul(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
    maximum: 9007199254740991,
  )
  return Ok(narrowUnchecked(of: value))
}

export function div(left: UInt, right: UInt): Result<UInt, ArithError> {
  let value = try fixed.unsignedDiv(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function rem(left: UInt, right: UInt): Result<UInt, ArithError> {
  let value = try fixed.unsignedRem(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function neg(of: UInt): Result<UInt, ArithError> {
  let value = try fixed.unsignedNeg(of: widenToInt(of: of))
  return Ok(narrowUnchecked(of: value))
}

export function eq(left: UInt, right: UInt): Bool {
  return widenToInt(of: left) == widenToInt(of: right)
}

export function lt(left: UInt, right: UInt): Bool {
  return widenToInt(of: left) < widenToInt(of: right)
}

export function le(left: UInt, right: UInt): Bool {
  return widenToInt(of: left) <= widenToInt(of: right)
}

export function gt(left: UInt, right: UInt): Bool {
  return widenToInt(of: left) > widenToInt(of: right)
}

export function ge(left: UInt, right: UInt): Bool {
  return widenToInt(of: left) >= widenToInt(of: right)
}

export function fromInt(of: Int): Result<UInt, OutOfRange> {
  // Int and UInt intentionally share the safe-integer upper bound. The upper
  // check protects values arriving from a native boundary that violated Int's
  // invariant; ordinary Uno code can only exercise the lower bound.
  if (of < 0 || of > 9007199254740991) {
    return Err(OutOfRange)
  }

  return Ok(narrowUnchecked(of: of))
}

/// Alias of `fromInt` (historical name).
export function from(of: Int): Result<UInt, OutOfRange> {
  return fromInt(of: of)
}

export function toInt(of: UInt): Int {
  return widenToInt(of: of)
}

export function toString(of: UInt): String {
  return fixed.decimalString(of: widenToInt(of: of))
}

extern "./uint_shim.mjs" for web implements {
  add as add
  sub as sub
  mul as mul
  div as div
  rem as rem
  neg as neg
  eq as eq
  lt as lt
  le as le
  gt as gt
  ge as ge
  fromInt as fromInt
  from as from
  toInt as toInt
  toString as toString
}
