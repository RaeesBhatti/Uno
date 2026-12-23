// uno:u16 — checked protocol methods for the language type `U16`.

import { OutOfRange } from "uno:core"
import "uno:internal/fixed_int_kernel" as fixed

extern "rt:uno/fixed_int" {
  function narrow as narrowUnchecked(of: Int): U16
  function widen as widenToInt(of: U16): Int
}

export function add(left: U16, right: U16): Result<U16, ArithError> {
  let value = try fixed.unsignedAdd(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
    maximum: 65535,
  )
  return Ok(narrowUnchecked(of: value))
}

export function sub(left: U16, right: U16): Result<U16, ArithError> {
  let value = try fixed.unsignedSub(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function mul(left: U16, right: U16): Result<U16, ArithError> {
  let value = try fixed.unsignedMul(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
    maximum: 65535,
  )
  return Ok(narrowUnchecked(of: value))
}

export function div(left: U16, right: U16): Result<U16, ArithError> {
  let value = try fixed.unsignedDiv(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function rem(left: U16, right: U16): Result<U16, ArithError> {
  let value = try fixed.unsignedRem(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function neg(of: U16): Result<U16, ArithError> {
  let value = try fixed.unsignedNeg(of: widenToInt(of: of))
  return Ok(narrowUnchecked(of: value))
}

export function eq(left: U16, right: U16): Bool {
  return widenToInt(of: left) == widenToInt(of: right)
}

export function lt(left: U16, right: U16): Bool {
  return widenToInt(of: left) < widenToInt(of: right)
}

export function le(left: U16, right: U16): Bool {
  return widenToInt(of: left) <= widenToInt(of: right)
}

export function gt(left: U16, right: U16): Bool {
  return widenToInt(of: left) > widenToInt(of: right)
}

export function ge(left: U16, right: U16): Bool {
  return widenToInt(of: left) >= widenToInt(of: right)
}

export function fromInt(of: Int): Result<U16, OutOfRange> {
  if (of < 0 || of > 65535) {
    return Err(OutOfRange)
  }

  return Ok(narrowUnchecked(of: of))
}

export function toInt(of: U16): Int {
  return widenToInt(of: of)
}

export function toString(of: U16): String {
  return fixed.decimalString(of: widenToInt(of: of))
}

extern "./u16_shim.mjs" for web implements {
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
  toInt as toInt
  toString as toString
}
