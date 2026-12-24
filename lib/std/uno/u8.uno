// uno:u8 — checked protocol methods for the language type `U8`.

import { OutOfRange } from "uno:core"
import "uno:internal/fixed_int_kernel" as fixed

// Fixed-width integers use the same immediate payload as Int. Only the two
// representation identities remain compiler-owned; formatting is ordinary Uno.
extern "rt:uno/fixed_int" {
  function narrow as narrowUnchecked(of: Int): U8
  function widen as widenToInt(of: U8): Int
}

export function add(left: U8, right: U8): Result<U8, ArithError> {
  let value = try fixed.unsignedAdd(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
    maximum: 255,
  )
  return Ok(narrowUnchecked(of: value))
}

export function sub(left: U8, right: U8): Result<U8, ArithError> {
  let value = try fixed.unsignedSub(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function mul(left: U8, right: U8): Result<U8, ArithError> {
  let value = try fixed.unsignedMul(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
    maximum: 255,
  )
  return Ok(narrowUnchecked(of: value))
}

export function div(left: U8, right: U8): Result<U8, ArithError> {
  let value = try fixed.unsignedDiv(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function rem(left: U8, right: U8): Result<U8, ArithError> {
  let value = try fixed.unsignedRem(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function neg(of: U8): Result<U8, ArithError> {
  let value = try fixed.unsignedNeg(of: widenToInt(of: of))
  return Ok(narrowUnchecked(of: value))
}

export function eq(left: U8, right: U8): Bool {
  return widenToInt(of: left) == widenToInt(of: right)
}

export function lt(left: U8, right: U8): Bool {
  return widenToInt(of: left) < widenToInt(of: right)
}

export function le(left: U8, right: U8): Bool {
  return widenToInt(of: left) <= widenToInt(of: right)
}

export function gt(left: U8, right: U8): Bool {
  return widenToInt(of: left) > widenToInt(of: right)
}

export function ge(left: U8, right: U8): Bool {
  return widenToInt(of: left) >= widenToInt(of: right)
}

export function fromInt(of: Int): Result<U8, OutOfRange> {
  if (of < 0 || of > 255) {
    return Err(OutOfRange)
  }

  return Ok(narrowUnchecked(of: of))
}

/// The low 8 bits of `of`: its value modulo 256, as in `bytes.u8`.
export function fromIntWrapping(of: Int): U8 {
  if (of >= 0 && of <= 255) {
    return narrowUnchecked(of: of)
  }
  let remainder = match of % 256 { Ok(value) => value, Err(_) => 0 }
  return narrowUnchecked(of: remainder < 0 ? match remainder + 256 { Ok(value) => value, Err(_) => 0 } : remainder)
}

export function toInt(of: U8): Int {
  return widenToInt(of: of)
}

export function toString(of: U8): String {
  return fixed.decimalString(of: widenToInt(of: of))
}

// Web builds replace the portable implementations above with the host's
// optimized numeric primitives. POSIX executes the Uno implementations.
extern "./u8_shim.mjs" for web implements {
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
  fromIntWrapping as fromIntWrapping
  toInt as toInt
  toString as toString
}
