// uno:i64 — exact 64-bit signed two's-complement integers (-2^63..2^63-1).
// Backed by (hi: U32, lo: U32) and uno:u64 for 100% bit-identical POSIX and Web parity.

import { OutOfRange, type Ordering } from "uno:core"
import "uno:u32" as u32
import { type U64 } from "uno:u64"
import "uno:u64" as u64
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:string" as string

/// Exact 64-bit signed two's-complement integer (`-9223372036854775808..9223372036854775807`).
export type I64 = I64(private hi: U32, private lo: U32)

/// Failure of `i64.fromString`.
export type ParseError =
  | InvalidI64

let signBitHiInt: Int = 2147483648
let u32Zero: U32 = u32Of(value: 0)
let u32One: U32 = u32Of(value: 1)
let u32SignBit: U32 = u32Of(value: 2147483648)
let u32MaxPosHi: U32 = u32Of(value: 2147483647)
let u32Max: U32 = u32Of(value: 4294967295)

let signBitU64: U64 = u64.fromParts(hi: u32SignBit, lo: u32Zero)
let maxPosU64: U64 = u64.fromParts(hi: u32MaxPosHi, lo: u32Max)
let minusOne: I64 = I64(hi: u32Max, lo: u32Max)

export let zero: I64 = I64(hi: u32Zero, lo: u32Zero)
export let one: I64 = I64(hi: u32Zero, lo: u32One)
export let minValue: I64 = I64(hi: u32SignBit, lo: u32Zero)
export let maxValue: I64 = I64(hi: u32MaxPosHi, lo: u32Max)

export function fromU64Bits(of: U64): I64 {
  return I64(hi: u64.high(of: of), lo: u64.low(of: of))
}

export function toU64Bits(of: I64): U64 {
  return u64.fromParts(hi: of.hi, lo: of.lo)
}

export function fromInt(of: Int): I64 {
  if (of >= 0) {
    let bits = match u64.fromInt(of: of) {
      Ok(value) => value,
      Err(_) => panic("i64.fromInt non-negative invariant"),
    }
    return fromU64Bits(of: bits)
  }
  let magnitude = exactSub(left: 0, right: of)
  let magBits = match u64.fromInt(of: magnitude) {
    Ok(value) => value,
    Err(_) => panic("i64.fromInt negative magnitude invariant"),
  }
  return fromU64Bits(of: u64.wrappingSub(left: u64.zero, right: magBits))
}

export function toInt(of: I64): Result<Int, OutOfRange> {
  if (u32.toInt(of: of.hi) < signBitHiInt) {
    return u64.toInt(of: toU64Bits(of: of))
  }
  let magBits = u64.wrappingSub(left: u64.zero, right: toU64Bits(of: of))
  let mag = try u64.toInt(of: magBits)
  return Ok(exactSub(left: 0, right: mag))
}

export function fromString(of: String): Result<I64, ParseError> {
  let encoded = bytes.fromUtf8(of: of)
  let length = bytes.length(of: encoded)
  if (length == 0) {
    return Err(InvalidI64)
  }
  let first = match bytes.readU8(of: encoded, at: 0) {
    Ok(value) => value,
    Err(_) => panic("i64.fromString index invariant"),
  }
  if (first == 45) {
    if (length == 1) {
      return Err(InvalidI64)
    }
    let restText = string.slice(of: of, from: 1, to: string.length(of: of))
    let mag = try parseMagnitude(of: restText)
    if (u64.gt(left: mag, right: signBitU64)) {
      return Err(InvalidI64)
    }
    if (u64.eq(left: mag, right: signBitU64)) {
      return Ok(minValue)
    }
    return Ok(fromU64Bits(of: u64.wrappingSub(left: u64.zero, right: mag)))
  }
  let mag = try parseMagnitude(of: of)
  if (u64.gt(left: mag, right: maxPosU64)) {
    return Err(InvalidI64)
  }
  return Ok(fromU64Bits(of: mag))
}

function parseMagnitude(of: String): Result<U64, ParseError> {
  return match u64.fromString(of: of) {
    Ok(value) => Ok(value),
    Err(_) => Err(InvalidI64),
  }
}

export function toString(of: I64): String {
  if (u32.toInt(of: of.hi) < signBitHiInt) {
    return u64.toString(of: toU64Bits(of: of))
  }
  let mag = u64.wrappingSub(left: u64.zero, right: toU64Bits(of: of))
  return string.concat(left: "-", right: u64.toString(of: mag))
}

export function toBytesBe(of: I64): Bytes {
  return wordToBytesBe(of: of)
}

export function toBytesLe(of: I64): Bytes {
  return wordToBytesLe(of: of)
}

function wordToBytesBe(of: I64): Bytes {
  return u64.toBytesBe(of: toU64Bits(of: of))
}

function wordToBytesLe(of: I64): Bytes {
  return u64.toBytesLe(of: toU64Bits(of: of))
}

// POSIX encodes the (hi, lo) word directly without an intermediate U64.
extern "rt:uno/i64" for posix implements {
  toBytesBe as wordToBytesBe
  toBytesLe as wordToBytesLe
}

export function fromBytesBe(of: Bytes): Result<I64, OutOfRange> {
  let bits = try u64.fromBytesBe(of: of)
  return Ok(fromU64Bits(of: bits))
}

export function fromBytesLe(of: Bytes): Result<I64, OutOfRange> {
  let bits = try u64.fromBytesLe(of: of)
  return Ok(fromU64Bits(of: bits))
}

export function readBytesBe(of: Bytes, at: Int): Result<I64, OutOfRange> {
  let bits = try u64.readBytesBe(of: of, at: at)
  return Ok(fromU64Bits(of: bits))
}

export function readBytesLe(of: Bytes, at: Int): Result<I64, OutOfRange> {
  let bits = try u64.readBytesLe(of: of, at: at)
  return Ok(fromU64Bits(of: bits))
}

export function wrappingAdd(left: I64, right: I64): I64 {
  return fromU64Bits(of: u64.wrappingAdd(
    left: toU64Bits(of: left),
    right: toU64Bits(of: right),
  ))
}

export function wrappingSub(left: I64, right: I64): I64 {
  return fromU64Bits(of: u64.wrappingSub(
    left: toU64Bits(of: left),
    right: toU64Bits(of: right),
  ))
}

export function wrappingMul(left: I64, right: I64): I64 {
  return fromU64Bits(of: u64.wrappingMul(
    left: toU64Bits(of: left),
    right: toU64Bits(of: right),
  ))
}

export function wrappingNeg(of: I64): I64 {
  return fromU64Bits(of: u64.wrappingSub(
    left: u64.zero,
    right: toU64Bits(of: of),
  ))
}

export function add(left: I64, right: I64): Result<I64, ArithError> {
  let sum = wrappingAdd(left: left, right: right)
  let leftNeg = u32.toInt(of: left.hi) >= signBitHiInt
  let rightNeg = u32.toInt(of: right.hi) >= signBitHiInt
  let sumNeg = u32.toInt(of: sum.hi) >= signBitHiInt
  if (leftNeg == rightNeg && sumNeg != leftNeg) {
    return Err(Overflow)
  }
  return Ok(sum)
}

export function sub(left: I64, right: I64): Result<I64, ArithError> {
  let diff = wrappingSub(left: left, right: right)
  let leftNeg = u32.toInt(of: left.hi) >= signBitHiInt
  let rightNeg = u32.toInt(of: right.hi) >= signBitHiInt
  let diffNeg = u32.toInt(of: diff.hi) >= signBitHiInt
  if (leftNeg != rightNeg && diffNeg != leftNeg) {
    return Err(Overflow)
  }
  return Ok(diff)
}

export function neg(of: I64): Result<I64, ArithError> {
  if (eq(left: of, right: minValue)) {
    return Err(Overflow)
  }
  return Ok(wrappingNeg(of: of))
}

export function mul(left: I64, right: I64): Result<I64, ArithError> {
  if (eq(left: left, right: zero) || eq(left: right, right: zero)) {
    return Ok(zero)
  }
  let leftNeg = u32.toInt(of: left.hi) >= signBitHiInt
  let rightNeg = u32.toInt(of: right.hi) >= signBitHiInt
  let resultNeg = leftNeg != rightNeg
  let absLeft = absBits(of: left)
  let absRight = absBits(of: right)
  let prod = try u64.mul(left: absLeft, right: absRight)
  if (resultNeg) {
    if (u64.gt(left: prod, right: signBitU64)) {
      return Err(Overflow)
    }
    return Ok(fromU64Bits(of: u64.wrappingSub(left: u64.zero, right: prod)))
  }
  if (u64.gt(left: prod, right: maxPosU64)) {
    return Err(Overflow)
  }
  return Ok(fromU64Bits(of: prod))
}

export function div(left: I64, right: I64): Result<I64, ArithError> {
  if (eq(left: right, right: zero)) {
    return Err(DivisionByZero)
  }
  if (eq(left: left, right: minValue) && eq(left: right, right: minusOne)) {
    return Err(Overflow)
  }
  let leftNeg = u32.toInt(of: left.hi) >= signBitHiInt
  let rightNeg = u32.toInt(of: right.hi) >= signBitHiInt
  let resultNeg = leftNeg != rightNeg
  let q = try u64.div(left: absBits(of: left), right: absBits(of: right))
  if (resultNeg) {
    return Ok(fromU64Bits(of: u64.wrappingSub(left: u64.zero, right: q)))
  }
  return Ok(fromU64Bits(of: q))
}

export function rem(left: I64, right: I64): Result<I64, ArithError> {
  if (eq(left: right, right: zero)) {
    return Err(DivisionByZero)
  }
  if (eq(left: left, right: minValue) && eq(left: right, right: minusOne)) {
    return Err(Overflow)
  }
  let leftNeg = u32.toInt(of: left.hi) >= signBitHiInt
  let r = try u64.rem(left: absBits(of: left), right: absBits(of: right))
  if (leftNeg && !u64.eq(left: r, right: u64.zero)) {
    return Ok(fromU64Bits(of: u64.wrappingSub(left: u64.zero, right: r)))
  }
  return Ok(fromU64Bits(of: r))
}

export function bitAnd(left: I64, right: I64): I64 {
  return fromU64Bits(of: u64.bitAnd(
    left: toU64Bits(of: left),
    right: toU64Bits(of: right),
  ))
}

export function bitOr(left: I64, right: I64): I64 {
  return fromU64Bits(of: u64.bitOr(
    left: toU64Bits(of: left),
    right: toU64Bits(of: right),
  ))
}

export function bitXor(left: I64, right: I64): I64 {
  return fromU64Bits(of: u64.bitXor(
    left: toU64Bits(of: left),
    right: toU64Bits(of: right),
  ))
}

export function bitNot(of: I64): I64 {
  return fromU64Bits(of: u64.bitNot(of: toU64Bits(of: of)))
}

export function shiftLeft(of: I64, by: Int): Result<I64, OutOfRange> {
  let shifted = try u64.shiftLeft(of: toU64Bits(of: of), by: by)
  return Ok(fromU64Bits(of: shifted))
}

export function logicalShiftRight(of: I64, by: Int): Result<I64, OutOfRange> {
  let shifted = try u64.logicalShiftRight(of: toU64Bits(of: of), by: by)
  return Ok(fromU64Bits(of: shifted))
}

export function arithmeticShiftRight(of: I64, by: Int): Result<I64, OutOfRange> {
  if (by < 0 || by > 63) {
    return Err(OutOfRange)
  }
  if (by == 0) {
    return Ok(of)
  }
  let logical = try u64.logicalShiftRight(of: toU64Bits(of: of), by: by)
  if (u32.toInt(of: of.hi) < signBitHiInt) {
    return Ok(fromU64Bits(of: logical))
  }
  let mask = try u64.shiftLeft(
    of: u64.maxValue,
    by: exactSub(left: 64, right: by),
  )
  return Ok(fromU64Bits(of: u64.bitOr(left: logical, right: mask)))
}

export function rotateLeft(of: I64, by: Int): Result<I64, OutOfRange> {
  let rotated = try u64.rotateLeft(of: toU64Bits(of: of), by: by)
  return Ok(fromU64Bits(of: rotated))
}

export function rotateRight(of: I64, by: Int): Result<I64, OutOfRange> {
  let rotated = try u64.rotateRight(of: toU64Bits(of: of), by: by)
  return Ok(fromU64Bits(of: rotated))
}

export function leadingZeros(of: I64): Int {
  return u64.leadingZeros(of: toU64Bits(of: of))
}

export function trailingZeros(of: I64): Int {
  return u64.trailingZeros(of: toU64Bits(of: of))
}

export function popCount(of: I64): Int {
  return u64.popCount(of: toU64Bits(of: of))
}

export function compare(left: I64, right: I64): Ordering {
  let flippedLeft = u64.bitXor(left: toU64Bits(of: left), right: signBitU64)
  let flippedRight = u64.bitXor(left: toU64Bits(of: right), right: signBitU64)
  return u64.compare(left: flippedLeft, right: flippedRight)
}

export function eq(left: I64, right: I64): Bool {
  return u32.eq(left: left.hi, right: right.hi)
    && u32.eq(left: left.lo, right: right.lo)
}

export function lt(left: I64, right: I64): Bool {
  return match compare(left: left, right: right) {
    Less => true,
    _ => false,
  }
}

export function le(left: I64, right: I64): Bool {
  return match compare(left: left, right: right) {
    Greater => false,
    _ => true,
  }
}

export function gt(left: I64, right: I64): Bool {
  return match compare(left: left, right: right) {
    Greater => true,
    _ => false,
  }
}

export function ge(left: I64, right: I64): Bool {
  return match compare(left: left, right: right) {
    Less => false,
    _ => true,
  }
}

function absBits(of: I64): U64 {
  let bits = toU64Bits(of: of)
  if (u32.toInt(of: of.hi) >= signBitHiInt) {
    return u64.wrappingSub(left: u64.zero, right: bits)
  }
  return bits
}

function u32Of(value: Int): U32 {
  return match u32.fromInt(of: value) {
    Ok(found) => found,
    Err(_) => panic("i64 U32 narrowing invariant"),
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("i64 integer subtraction invariant"),
  }
}
