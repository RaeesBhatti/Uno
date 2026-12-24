// uno:u32 — checked protocol methods for the language type `U32`.

import { OutOfRange } from "uno:core"
import "uno:internal/fixed_int_kernel" as fixed

extern "rt:uno/fixed_int" {
  function narrow as narrowUnchecked(of: Int): U32
  function widen as widenToInt(of: U32): Int
}

extern "rt:compiler/u32" {
  function wrappingAdd as rawWrappingAdd(left: U32, right: U32): U32
  function bitAnd as rawBitAnd(left: U32, right: U32): U32
  function bitXor as rawBitXor(left: U32, right: U32): U32
  function bitNot as rawBitNot(of: U32): U32
  function logicalShiftRight as rawLogicalShiftRight(of: U32, by: Int): U32
  function rotateLeft as rawRotateLeft(of: U32, by: Int): U32
  function rotateRight as rawRotateRight(of: U32, by: Int): U32
}

export function wrappingAdd(left: U32, right: U32): U32 {
  return rawWrappingAdd(left: left, right: right)
}

export function bitAnd(left: U32, right: U32): U32 {
  return rawBitAnd(left: left, right: right)
}

export function bitXor(left: U32, right: U32): U32 {
  return rawBitXor(left: left, right: right)
}

export function bitNot(of: U32): U32 {
  return rawBitNot(of: of)
}

export function logicalShiftRight(of: U32, by: Int): U32 {
  return rawLogicalShiftRight(of: of, by: by)
}

export function rotateLeft(of: U32, by: Int): U32 {
  return rawRotateLeft(of: of, by: by)
}

export function rotateRight(of: U32, by: Int): U32 {
  return rawRotateRight(of: of, by: by)
}

export function add(left: U32, right: U32): Result<U32, ArithError> {
  let value = try fixed.unsignedAdd(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
    maximum: 4294967295,
  )
  return Ok(narrowUnchecked(of: value))
}

export function sub(left: U32, right: U32): Result<U32, ArithError> {
  let value = try fixed.unsignedSub(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function mul(left: U32, right: U32): Result<U32, ArithError> {
  let value = try fixed.unsignedMul(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
    maximum: 4294967295,
  )
  return Ok(narrowUnchecked(of: value))
}

export function div(left: U32, right: U32): Result<U32, ArithError> {
  let value = try fixed.unsignedDiv(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function rem(left: U32, right: U32): Result<U32, ArithError> {
  let value = try fixed.unsignedRem(
    left: widenToInt(of: left),
    right: widenToInt(of: right),
  )
  return Ok(narrowUnchecked(of: value))
}

export function neg(of: U32): Result<U32, ArithError> {
  let value = try fixed.unsignedNeg(of: widenToInt(of: of))
  return Ok(narrowUnchecked(of: value))
}

export function eq(left: U32, right: U32): Bool {
  return widenToInt(of: left) == widenToInt(of: right)
}

export function lt(left: U32, right: U32): Bool {
  return widenToInt(of: left) < widenToInt(of: right)
}

export function le(left: U32, right: U32): Bool {
  return widenToInt(of: left) <= widenToInt(of: right)
}

export function gt(left: U32, right: U32): Bool {
  return widenToInt(of: left) > widenToInt(of: right)
}

export function ge(left: U32, right: U32): Bool {
  return widenToInt(of: left) >= widenToInt(of: right)
}

export function fromInt(of: Int): Result<U32, OutOfRange> {
  if (of < 0 || of > 4294967295) {
    return Err(OutOfRange)
  }

  return Ok(narrowUnchecked(of: of))
}

/// The low 32 bits of `of`: its value modulo 2^32.
export function fromIntWrapping(of: Int): U32 {
  if (of >= 0 && of <= 4294967295) {
    return narrowUnchecked(of: of)
  }
  let remainder = match of % 4294967296 { Ok(value) => value, Err(_) => 0 }
  return narrowUnchecked(of: remainder < 0 ? match remainder + 4294967296 { Ok(value) => value, Err(_) => 0 } : remainder)
}

export function toInt(of: U32): Int {
  return widenToInt(of: of)
}

export function toString(of: U32): String {
  return fixed.decimalString(of: widenToInt(of: of))
}

extern "./u32_shim.mjs" for web implements {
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
  wrappingAdd as wrappingAdd
  bitAnd as bitAnd
  bitXor as bitXor
  bitNot as bitNot
  logicalShiftRight as logicalShiftRight
  rotateLeft as rotateLeft
  rotateRight as rotateRight
}
