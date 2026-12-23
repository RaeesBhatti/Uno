// uno:i32 — checked protocol methods for the language type `I32`.

import { OutOfRange } from "uno:core"
import "uno:internal/fixed_int_kernel" as fixed

extern "rt:uno/fixed_int" {
  function narrow as narrowUnchecked(of: Int): I32
  function widen as widenToInt(of: I32): Int
}

export function add(left: I32, right: I32): Result<I32, ArithError> {
  let value = try fixed.i32Add(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function sub(left: I32, right: I32): Result<I32, ArithError> {
  let value = try fixed.i32Sub(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function mul(left: I32, right: I32): Result<I32, ArithError> {
  let value = try fixed.i32Mul(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function div(left: I32, right: I32): Result<I32, ArithError> {
  let value = try fixed.i32Div(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function rem(left: I32, right: I32): Result<I32, ArithError> {
  let value = try fixed.i32Rem(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function neg(of: I32): Result<I32, ArithError> {
  let value = try fixed.i32Neg(of: widenToInt(of: of))
  return Ok(narrowUnchecked(of: value))
}

export function eq(left: I32, right: I32): Bool {
  return widenToInt(of: left) == widenToInt(of: right)
}

export function lt(left: I32, right: I32): Bool {
  return widenToInt(of: left) < widenToInt(of: right)
}

export function le(left: I32, right: I32): Bool {
  return widenToInt(of: left) <= widenToInt(of: right)
}

export function gt(left: I32, right: I32): Bool {
  return widenToInt(of: left) > widenToInt(of: right)
}

export function ge(left: I32, right: I32): Bool {
  return widenToInt(of: left) >= widenToInt(of: right)
}

export function fromInt(of: Int): Result<I32, OutOfRange> {
  if (of < -2147483648 || of > 2147483647) {
    return Err(OutOfRange)
  }

  return Ok(narrowUnchecked(of: of))
}

export function toInt(of: I32): Int {
  return widenToInt(of: of)
}

export function toString(of: I32): String {
  return fixed.decimalString(of: widenToInt(of: of))
}

extern "./i32_shim.mjs" for web implements {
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
