// uno:u64 — exact 64-bit unsigned integers represented as (hi: U32, lo: U32).
// All intermediate Int arithmetic stays strictly within exact 53-bit integers
// so POSIX and Web produce bit-identical results.

import { OutOfRange, type Ordering, Less, Equal, Greater } from "uno:core"
import "uno:u32" as u32
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:list" as list

/// Exact 64-bit unsigned integer (`0..18446744073709551615`).
export type U64 = U64(private hi: U32, private lo: U32)

/// Failure of `u64.fromString` or `u64.fromHex`.
export type ParseError =
  | InvalidU64

type DivRemPair = DivRemPair(quotient: U64, remainder: U64)

let two32: Int = 4294967296
let maxSafeHi: Int = 2097151
let u32Zero: U32 = u32Of(value: 0)
let u32One: U32 = u32Of(value: 1)
let u32Max: U32 = u32Of(value: 4294967295)

export let zero: U64 = U64(hi: u32Zero, lo: u32Zero)
export let one: U64 = U64(hi: u32Zero, lo: u32One)
export let maxValue: U64 = U64(hi: u32Max, lo: u32Max)

export function fromParts(hi: U32, lo: U32): U64 {
  return U64(hi: hi, lo: lo)
}

export function high(of: U64): U32 {
  return of.hi
}

export function low(of: U64): U32 {
  return of.lo
}

export function fromInt(of: Int): Result<U64, OutOfRange> {
  if (of < 0) {
    return Err(OutOfRange)
  }
  let hi = exactDiv(left: of, right: two32)
  let lo = exactRem(left: of, right: two32)
  return Ok(U64(hi: u32Of(value: hi), lo: u32Of(value: lo)))
}

export function toInt(of: U64): Result<Int, OutOfRange> {
  let hi = u32.toInt(of: of.hi)
  if (hi > maxSafeHi) {
    return Err(OutOfRange)
  }
  let lo = u32.toInt(of: of.lo)
  return Ok(exactAdd(left: exactMul(left: hi, right: two32), right: lo))
}

export function fromString(of: String): Result<U64, ParseError> {
  let encoded = bytes.fromUtf8(of: of)
  let length = bytes.length(of: encoded)
  if (length == 0) {
    return Err(InvalidU64)
  }
  return parseDecimal(encoded: encoded, at: 0, end: length, acc: zero)
}

export function fromHex(of: String): Result<U64, ParseError> {
  let encoded = bytes.fromUtf8(of: of)
  let length = bytes.length(of: encoded)
  if (length == 0) {
    return Err(InvalidU64)
  }
  let start = if (length >= 2) {
    let b0 = readByteUnchecked(encoded: encoded, at: 0)
    let b1 = readByteUnchecked(encoded: encoded, at: 1)
    produce if (b0 == 48 && (b1 == 120 || b1 == 88)) {
      produce 2
    } else {
      produce 0
    }
  } else {
    produce 0
  }
  if (start >= length) {
    return Err(InvalidU64)
  }
  return parseHex(encoded: encoded, at: start, end: length, acc: zero)
}

export function toString(of: U64): String {
  if (eq(left: of, right: zero)) {
    return "0"
  }
  let digits = collectDecimalBytes(value: of, acc: [])
  return asciiBytesToString(codes: digits)
}

export function toHex(of: U64): String {
  if (eq(left: of, right: zero)) {
    return "0"
  }
  let digits = collectHexBytes(value: of, acc: [])
  return asciiBytesToString(codes: digits)
}

export function toBytesBe(of: U64): Bytes {
  return wordToBytesBe(of: of)
}

function wordToBytesBe(of: U64): Bytes {
  let hi = u32.toInt(of: of.hi)
  let lo = u32.toInt(of: of.lo)
  return bytes.fromIntList(of: [
    byteAt(value: hi, divisor: 16777216),
    byteAt(value: hi, divisor: 65536),
    byteAt(value: hi, divisor: 256),
    byteAt(value: hi, divisor: 1),
    byteAt(value: lo, divisor: 16777216),
    byteAt(value: lo, divisor: 65536),
    byteAt(value: lo, divisor: 256),
    byteAt(value: lo, divisor: 1),
  ])
}

export function toBytesLe(of: U64): Bytes {
  return wordToBytesLe(of: of)
}

function wordToBytesLe(of: U64): Bytes {
  let hi = u32.toInt(of: of.hi)
  let lo = u32.toInt(of: of.lo)
  return bytes.fromIntList(of: [
    byteAt(value: lo, divisor: 1),
    byteAt(value: lo, divisor: 256),
    byteAt(value: lo, divisor: 65536),
    byteAt(value: lo, divisor: 16777216),
    byteAt(value: hi, divisor: 1),
    byteAt(value: hi, divisor: 256),
    byteAt(value: hi, divisor: 65536),
    byteAt(value: hi, divisor: 16777216),
  ])
}

export function fromBytesBe(of: Bytes): Result<U64, OutOfRange> {
  if (bytes.length(of: of) != 8) {
    return Err(OutOfRange)
  }
  return readBytesBe(of: of, at: 0)
}

export function fromBytesLe(of: Bytes): Result<U64, OutOfRange> {
  if (bytes.length(of: of) != 8) {
    return Err(OutOfRange)
  }
  return readBytesLe(of: of, at: 0)
}

export function readBytesBe(of: Bytes, at: Int): Result<U64, OutOfRange> {
  let b0 = try bytes.readU8(of: of, at: at)
  let b1 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 1))
  let b2 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 2))
  let b3 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 3))
  let b4 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 4))
  let b5 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 5))
  let b6 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 6))
  let b7 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 7))
  let hi = packU32(b3: b0, b2: b1, b1: b2, b0: b3)
  let lo = packU32(b3: b4, b2: b5, b1: b6, b0: b7)
  return Ok(U64(hi: hi, lo: lo))
}

export function readBytesLe(of: Bytes, at: Int): Result<U64, OutOfRange> {
  let b0 = try bytes.readU8(of: of, at: at)
  let b1 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 1))
  let b2 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 2))
  let b3 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 3))
  let b4 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 4))
  let b5 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 5))
  let b6 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 6))
  let b7 = try bytes.readU8(of: of, at: exactAdd(left: at, right: 7))
  let lo = packU32(b3: b3, b2: b2, b1: b1, b0: b0)
  let hi = packU32(b3: b7, b2: b6, b1: b5, b0: b4)
  return Ok(U64(hi: hi, lo: lo))
}

export function wrappingAdd(left: U64, right: U64): U64 {
  return rawWrappingAdd(left: left, right: right)
}

function rawWrappingAdd(left: U64, right: U64): U64 {
  let loSum = exactAdd(
    left: u32.toInt(of: left.lo),
    right: u32.toInt(of: right.lo),
  )
  let carry = loSum >= two32 ? 1 : 0
  let loOut = loSum >= two32 ? exactSub(left: loSum, right: two32) : loSum
  let hiSum = exactAdd(
    left: exactAdd(
      left: u32.toInt(of: left.hi),
      right: u32.toInt(of: right.hi),
    ),
    right: carry,
  )
  let hiOut = exactRem(left: hiSum, right: two32)
  return U64(hi: u32Of(value: hiOut), lo: u32Of(value: loOut))
}

export function wrappingSub(left: U64, right: U64): U64 {
  return rawWrappingSub(left: left, right: right)
}

function rawWrappingSub(left: U64, right: U64): U64 {
  let loDiff = exactSub(
    left: u32.toInt(of: left.lo),
    right: u32.toInt(of: right.lo),
  )
  let borrow = loDiff < 0 ? 1 : 0
  let loOut = loDiff < 0 ? exactAdd(left: loDiff, right: two32) : loDiff
  let hiDiff = exactSub(
    left: exactSub(
      left: u32.toInt(of: left.hi),
      right: u32.toInt(of: right.hi),
    ),
    right: borrow,
  )
  let hiOut = hiDiff < 0 ? exactAdd(left: hiDiff, right: two32) : hiDiff
  return U64(hi: u32Of(value: hiOut), lo: u32Of(value: loOut))
}

export function wrappingMul(left: U64, right: U64): U64 {
  return rawWrappingMul(left: left, right: right)
}

function rawWrappingMul(left: U64, right: U64): U64 {
  let lLo = u32.toInt(of: left.lo)
  let lHi = u32.toInt(of: left.hi)
  let rLo = u32.toInt(of: right.lo)
  let rHi = u32.toInt(of: right.hi)

  let a0 = exactRem(left: lLo, right: 65536)
  let a1 = exactDiv(left: lLo, right: 65536)
  let a2 = exactRem(left: lHi, right: 65536)
  let a3 = exactDiv(left: lHi, right: 65536)

  let b0 = exactRem(left: rLo, right: 65536)
  let b1 = exactDiv(left: rLo, right: 65536)
  let b2 = exactRem(left: rHi, right: 65536)
  let b3 = exactDiv(left: rHi, right: 65536)

  let p0 = exactMul(left: a0, right: b0)
  let c0 = exactRem(left: p0, right: 65536)
  let k0 = exactDiv(left: p0, right: 65536)

  let p1 = exactAdd(
    left: exactAdd(left: k0, right: exactMul(left: a0, right: b1)),
    right: exactMul(left: a1, right: b0),
  )
  let c1 = exactRem(left: p1, right: 65536)
  let k1 = exactDiv(left: p1, right: 65536)

  let p2 = exactAdd(
    left: exactAdd(
      left: exactAdd(left: k1, right: exactMul(left: a0, right: b2)),
      right: exactMul(left: a1, right: b1),
    ),
    right: exactMul(left: a2, right: b0),
  )
  let c2 = exactRem(left: p2, right: 65536)
  let k2 = exactDiv(left: p2, right: 65536)

  let p3 = exactAdd(
    left: exactAdd(
      left: exactAdd(
        left: exactAdd(left: k2, right: exactMul(left: a0, right: b3)),
        right: exactMul(left: a1, right: b2),
      ),
      right: exactMul(left: a2, right: b1),
    ),
    right: exactMul(left: a3, right: b0),
  )
  let c3 = exactRem(left: p3, right: 65536)

  let outLo = exactAdd(left: exactMul(left: c1, right: 65536), right: c0)
  let outHi = exactAdd(left: exactMul(left: c3, right: 65536), right: c2)
  return U64(hi: u32Of(value: outHi), lo: u32Of(value: outLo))
}

export function add(left: U64, right: U64): Result<U64, ArithError> {
  return match checkedAdd(left: left, right: right) {
    Some(value) => Ok(value),
    None => Err(Overflow),
  }
}

/// `None` exactly when the mathematical result exceeds 64 bits.
function checkedAdd(left: U64, right: U64): Option<U64> {
  let loSum = exactAdd(
    left: u32.toInt(of: left.lo),
    right: u32.toInt(of: right.lo),
  )
  let carry = loSum >= two32 ? 1 : 0
  let loOut = loSum >= two32 ? exactSub(left: loSum, right: two32) : loSum
  let hiSum = exactAdd(
    left: exactAdd(
      left: u32.toInt(of: left.hi),
      right: u32.toInt(of: right.hi),
    ),
    right: carry,
  )
  if (hiSum >= two32) {
    return None
  }
  return Some(U64(hi: u32Of(value: hiSum), lo: u32Of(value: loOut)))
}

export function sub(left: U64, right: U64): Result<U64, ArithError> {
  return match checkedSub(left: left, right: right) {
    Some(value) => Ok(value),
    None => Err(Overflow),
  }
}

/// `None` exactly when the mathematical result exceeds 64 bits.
function checkedSub(left: U64, right: U64): Option<U64> {
  let loDiff = exactSub(
    left: u32.toInt(of: left.lo),
    right: u32.toInt(of: right.lo),
  )
  let borrow = loDiff < 0 ? 1 : 0
  let loOut = loDiff < 0 ? exactAdd(left: loDiff, right: two32) : loDiff
  let hiDiff = exactSub(
    left: exactSub(
      left: u32.toInt(of: left.hi),
      right: u32.toInt(of: right.hi),
    ),
    right: borrow,
  )
  if (hiDiff < 0) {
    return None
  }
  return Some(U64(hi: u32Of(value: hiDiff), lo: u32Of(value: loOut)))
}

export function mul(left: U64, right: U64): Result<U64, ArithError> {
  return match checkedMul(left: left, right: right) {
    Some(value) => Ok(value),
    None => Err(Overflow),
  }
}

/// `None` exactly when the mathematical result exceeds 64 bits.
function checkedMul(left: U64, right: U64): Option<U64> {
  let lLo = u32.toInt(of: left.lo)
  let lHi = u32.toInt(of: left.hi)
  let rLo = u32.toInt(of: right.lo)
  let rHi = u32.toInt(of: right.hi)

  let a0 = exactRem(left: lLo, right: 65536)
  let a1 = exactDiv(left: lLo, right: 65536)
  let a2 = exactRem(left: lHi, right: 65536)
  let a3 = exactDiv(left: lHi, right: 65536)

  let b0 = exactRem(left: rLo, right: 65536)
  let b1 = exactDiv(left: rLo, right: 65536)
  let b2 = exactRem(left: rHi, right: 65536)
  let b3 = exactDiv(left: rHi, right: 65536)

  if ((a1 > 0 && b3 > 0)
    || (a2 > 0 && (b2 > 0 || b3 > 0))
    || (a3 > 0 && (b1 > 0 || b2 > 0 || b3 > 0))) {
    return None
  }

  let p0 = exactMul(left: a0, right: b0)
  let c0 = exactRem(left: p0, right: 65536)
  let k0 = exactDiv(left: p0, right: 65536)

  let p1 = exactAdd(
    left: exactAdd(left: k0, right: exactMul(left: a0, right: b1)),
    right: exactMul(left: a1, right: b0),
  )
  let c1 = exactRem(left: p1, right: 65536)
  let k1 = exactDiv(left: p1, right: 65536)

  let p2 = exactAdd(
    left: exactAdd(
      left: exactAdd(left: k1, right: exactMul(left: a0, right: b2)),
      right: exactMul(left: a1, right: b1),
    ),
    right: exactMul(left: a2, right: b0),
  )
  let c2 = exactRem(left: p2, right: 65536)
  let k2 = exactDiv(left: p2, right: 65536)

  let p3 = exactAdd(
    left: exactAdd(
      left: exactAdd(
        left: exactAdd(left: k2, right: exactMul(left: a0, right: b3)),
        right: exactMul(left: a1, right: b2),
      ),
      right: exactMul(left: a2, right: b1),
    ),
    right: exactMul(left: a3, right: b0),
  )
  let c3 = exactRem(left: p3, right: 65536)
  let k3 = exactDiv(left: p3, right: 65536)

  if (k3 > 0) {
    return None
  }

  let outLo = exactAdd(left: exactMul(left: c1, right: 65536), right: c0)
  let outHi = exactAdd(left: exactMul(left: c3, right: 65536), right: c2)
  return Some(U64(hi: u32Of(value: outHi), lo: u32Of(value: outLo)))
}

export function div(left: U64, right: U64): Result<U64, ArithError> {
  return match checkedDiv(left: left, right: right) {
    Some(value) => Ok(value),
    None => Err(DivisionByZero),
  }
}

export function rem(left: U64, right: U64): Result<U64, ArithError> {
  return match checkedRem(left: left, right: right) {
    Some(value) => Ok(value),
    None => Err(DivisionByZero),
  }
}

/// `None` exactly when `right` is zero.
function checkedDiv(left: U64, right: U64): Option<U64> {
  return match divRemInternal(left: left, right: right) {
    Ok(pair) => Some(pair.quotient),
    Err(_) => None,
  }
}

/// `None` exactly when `right` is zero.
function checkedRem(left: U64, right: U64): Option<U64> {
  return match divRemInternal(left: left, right: right) {
    Ok(pair) => Some(pair.remainder),
    Err(_) => None,
  }
}

// POSIX computes these on one native 64-bit word; results are rebuilt with
// the `U64` constructor's own schema, so they are indistinguishable from the
// Uno fallbacks above, which remain the contract and the Web implementation.
extern "rt:uno/u64" for posix implements {
  wrappingAdd as rawWrappingAdd
  wrappingSub as rawWrappingSub
  wrappingMul as rawWrappingMul
  checkedAdd as checkedAdd
  checkedSub as checkedSub
  checkedMul as checkedMul
  checkedDiv as checkedDiv
  checkedRem as checkedRem
  toBytesBe as wordToBytesBe
  toBytesLe as wordToBytesLe
}

export function bitAnd(left: U64, right: U64): U64 {
  return U64(
    hi: u32.bitAnd(left: left.hi, right: right.hi),
    lo: u32.bitAnd(left: left.lo, right: right.lo),
  )
}

export function bitOr(left: U64, right: U64): U64 {
  return U64(
    hi: u32BitOr(left: left.hi, right: right.hi),
    lo: u32BitOr(left: left.lo, right: right.lo),
  )
}

export function bitXor(left: U64, right: U64): U64 {
  return U64(
    hi: u32.bitXor(left: left.hi, right: right.hi),
    lo: u32.bitXor(left: left.lo, right: right.lo),
  )
}

export function bitNot(of: U64): U64 {
  return U64(
    hi: u32.bitNot(of: of.hi),
    lo: u32.bitNot(of: of.lo),
  )
}

export function shiftLeft(of: U64, by: Int): Result<U64, OutOfRange> {
  if (by < 0 || by > 63) {
    return Err(OutOfRange)
  }
  return Ok(shiftLeftUnchecked(of: of, by: by))
}

export function logicalShiftRight(of: U64, by: Int): Result<U64, OutOfRange> {
  if (by < 0 || by > 63) {
    return Err(OutOfRange)
  }
  return Ok(logicalShiftRightUnchecked(of: of, by: by))
}

export function rotateLeft(of: U64, by: Int): Result<U64, OutOfRange> {
  if (by < 0 || by > 63) {
    return Err(OutOfRange)
  }
  if (by == 0) {
    return Ok(of)
  }
  let leftPart = shiftLeftUnchecked(of: of, by: by)
  let rightPart = logicalShiftRightUnchecked(
    of: of,
    by: exactSub(left: 64, right: by),
  )
  return Ok(bitOr(left: leftPart, right: rightPart))
}

export function rotateRight(of: U64, by: Int): Result<U64, OutOfRange> {
  if (by < 0 || by > 63) {
    return Err(OutOfRange)
  }
  if (by == 0) {
    return Ok(of)
  }
  let rightPart = logicalShiftRightUnchecked(of: of, by: by)
  let leftPart = shiftLeftUnchecked(
    of: of,
    by: exactSub(left: 64, right: by),
  )
  return Ok(bitOr(left: leftPart, right: rightPart))
}

export function leadingZeros(of: U64): Int {
  let hi = u32.toInt(of: of.hi)
  if (hi != 0) {
    return clz32(value: hi)
  }
  return exactAdd(left: 32, right: clz32(value: u32.toInt(of: of.lo)))
}

export function trailingZeros(of: U64): Int {
  let lo = u32.toInt(of: of.lo)
  if (lo != 0) {
    return ctz32(value: lo)
  }
  return exactAdd(left: 32, right: ctz32(value: u32.toInt(of: of.hi)))
}

export function popCount(of: U64): Int {
  return exactAdd(
    left: popCount32(value: u32.toInt(of: of.hi)),
    right: popCount32(value: u32.toInt(of: of.lo)),
  )
}

export function compare(left: U64, right: U64): Ordering {
  let lHi = u32.toInt(of: left.hi)
  let rHi = u32.toInt(of: right.hi)
  if (lHi < rHi) {
    return Less
  }
  if (lHi > rHi) {
    return Greater
  }
  let lLo = u32.toInt(of: left.lo)
  let rLo = u32.toInt(of: right.lo)
  if (lLo < rLo) {
    return Less
  }
  if (lLo > rLo) {
    return Greater
  }
  return Equal
}

export function eq(left: U64, right: U64): Bool {
  return u32.eq(left: left.hi, right: right.hi)
    && u32.eq(left: left.lo, right: right.lo)
}

export function lt(left: U64, right: U64): Bool {
  return match compare(left: left, right: right) {
    Less => true,
    _ => false,
  }
}

export function le(left: U64, right: U64): Bool {
  return match compare(left: left, right: right) {
    Greater => false,
    _ => true,
  }
}

export function gt(left: U64, right: U64): Bool {
  return match compare(left: left, right: right) {
    Greater => true,
    _ => false,
  }
}

export function ge(left: U64, right: U64): Bool {
  return match compare(left: left, right: right) {
    Less => false,
    _ => true,
  }
}

function divRemInternal(left: U64, right: U64): Result<DivRemPair, ArithError> {
  if (eq(left: right, right: zero)) {
    return Err(DivisionByZero)
  }
  return match compare(left: left, right: right) {
    Less => Ok(DivRemPair(quotient: zero, remainder: left)),
    Equal => Ok(DivRemPair(quotient: one, remainder: zero)),
    Greater => {
      let shift = exactSub(
        left: leadingZeros(of: right),
        right: leadingZeros(of: left),
      )
      let shiftedDiv = shiftLeftUnchecked(of: right, by: shift)
      let bit = shiftLeftUnchecked(of: one, by: shift)
      produce Ok(divRemLoop(
        remainingSteps: exactAdd(left: shift, right: 1),
        rem: left,
        quot: zero,
        shiftedDiv: shiftedDiv,
        bit: bit,
      ))
    },
  }
}

function divRemLoop(
  remainingSteps: Int,
  rem: U64,
  quot: U64,
  shiftedDiv: U64,
  bit: U64,
): DivRemPair {
  if (remainingSteps == 0) {
    return DivRemPair(quotient: quot, remainder: rem)
  }
  let nextRem = ge(left: rem, right: shiftedDiv)
    ? wrappingSub(left: rem, right: shiftedDiv)
    : rem
  let nextQuot = ge(left: rem, right: shiftedDiv)
    ? bitOr(left: quot, right: bit)
    : quot
  return divRemLoop(
    remainingSteps: exactSub(left: remainingSteps, right: 1),
    rem: nextRem,
    quot: nextQuot,
    shiftedDiv: logicalShiftRightUnchecked(of: shiftedDiv, by: 1),
    bit: logicalShiftRightUnchecked(of: bit, by: 1),
  )
}

function shiftLeftUnchecked(of: U64, by: Int): U64 {
  if (by == 0) {
    return of
  }
  if (by < 32) {
    let newLo = u32ShiftLeft(of: of.lo, by: by)
    let carry = u32.logicalShiftRight(
      of: of.lo,
      by: exactSub(left: 32, right: by),
    )
    let newHi = u32BitOr(left: u32ShiftLeft(of: of.hi, by: by), right: carry)
    return U64(hi: newHi, lo: newLo)
  }
  if (by == 32) {
    return U64(hi: of.lo, lo: u32Zero)
  }
  return U64(
    hi: u32ShiftLeft(of: of.lo, by: exactSub(left: by, right: 32)),
    lo: u32Zero,
  )
}

function logicalShiftRightUnchecked(of: U64, by: Int): U64 {
  if (by == 0) {
    return of
  }
  if (by < 32) {
    let newHi = u32.logicalShiftRight(of: of.hi, by: by)
    let carry = u32ShiftLeft(
      of: of.hi,
      by: exactSub(left: 32, right: by),
    )
    let newLo = u32BitOr(
      left: u32.logicalShiftRight(of: of.lo, by: by),
      right: carry,
    )
    return U64(hi: newHi, lo: newLo)
  }
  if (by == 32) {
    return U64(hi: u32Zero, lo: of.hi)
  }
  return U64(
    hi: u32Zero,
    lo: u32.logicalShiftRight(of: of.hi, by: exactSub(left: by, right: 32)),
  )
}

function u32BitOr(left: U32, right: U32): U32 {
  return u32.bitNot(
    of: u32.bitAnd(
      left: u32.bitNot(of: left),
      right: u32.bitNot(of: right),
    ),
  )
}

function u32ShiftLeft(of: U32, by: Int): U32 {
  if (by == 0) {
    return of
  }
  let rotated = u32.rotateLeft(of: of, by: by)
  let lowMask = u32.logicalShiftRight(
    of: u32Max,
    by: exactSub(left: 32, right: by),
  )
  return u32.bitAnd(left: rotated, right: u32.bitNot(of: lowMask))
}

function clz32(value: Int): Int {
  if (value == 0) {
    return 32
  }
  let n0 = 0
  let v0 = value
  let step16 = v0 < 65536
  let n1 = step16 ? exactAdd(left: n0, right: 16) : n0
  let v1 = step16 ? exactMul(left: v0, right: 65536) : v0
  let step8 = v1 < 16777216
  let n2 = step8 ? exactAdd(left: n1, right: 8) : n1
  let v2 = step8 ? exactMul(left: v1, right: 256) : v1
  let step4 = v2 < 268435456
  let n3 = step4 ? exactAdd(left: n2, right: 4) : n2
  let v3 = step4 ? exactMul(left: v2, right: 16) : v2
  let step2 = v3 < 1073741824
  let n4 = step2 ? exactAdd(left: n3, right: 2) : n3
  let v4 = step2 ? exactMul(left: v3, right: 4) : v3
  return v4 < 2147483648 ? exactAdd(left: n4, right: 1) : n4
}

function ctz32(value: Int): Int {
  if (value == 0) {
    return 32
  }
  let step16 = exactRem(left: value, right: 65536) == 0
  let n1 = step16 ? 16 : 0
  let v1 = step16 ? exactDiv(left: value, right: 65536) : value
  let step8 = exactRem(left: v1, right: 256) == 0
  let n2 = step8 ? exactAdd(left: n1, right: 8) : n1
  let v2 = step8 ? exactDiv(left: v1, right: 256) : v1
  let step4 = exactRem(left: v2, right: 16) == 0
  let n3 = step4 ? exactAdd(left: n2, right: 4) : n2
  let v3 = step4 ? exactDiv(left: v2, right: 16) : v2
  let step2 = exactRem(left: v3, right: 4) == 0
  let n4 = step2 ? exactAdd(left: n3, right: 2) : n3
  let v4 = step2 ? exactDiv(left: v3, right: 4) : v3
  return exactRem(left: v4, right: 2) == 0 ? exactAdd(left: n4, right: 1) : n4
}

function popCount32(value: Int): Int {
  return popCountLoop(value: value, acc: 0)
}

function popCountLoop(value: Int, acc: Int): Int {
  if (value == 0) {
    return acc
  }
  let nibble = exactRem(left: value, right: 16)
  return popCountLoop(
    value: exactDiv(left: value, right: 16),
    acc: exactAdd(left: acc, right: nibblePop(nibble: nibble)),
  )
}

function nibblePop(nibble: Int): Int {
  return match nibble {
    0 => 0,
    1 => 1,
    2 => 1,
    3 => 2,
    4 => 1,
    5 => 2,
    6 => 2,
    7 => 3,
    8 => 1,
    9 => 2,
    10 => 2,
    11 => 3,
    12 => 2,
    13 => 3,
    14 => 3,
    _ => 4,
  }
}

function parseDecimal(
  encoded: Bytes,
  at: Int,
  end: Int,
  acc: U64,
): Result<U64, ParseError> {
  if (at == end) {
    return Ok(acc)
  }
  let code = readByteUnchecked(encoded: encoded, at: at)
  if (code < 48 || code > 57) {
    return Err(InvalidU64)
  }
  let digit = exactSub(left: code, right: 48)
  let ten = U64(hi: u32Zero, lo: u32Of(value: 10))
  let scaled = try parseMul(left: acc, right: ten)
  let next = try parseAdd(
    left: scaled,
    right: U64(hi: u32Zero, lo: u32Of(value: digit)),
  )
  return parseDecimal(
    encoded: encoded,
    at: exactAdd(left: at, right: 1),
    end: end,
    acc: next,
  )
}

function parseHex(
  encoded: Bytes,
  at: Int,
  end: Int,
  acc: U64,
): Result<U64, ParseError> {
  if (at == end) {
    return Ok(acc)
  }
  let code = readByteUnchecked(encoded: encoded, at: at)
  let digit = try parseHexDigit(code: code)
  let sixteen = U64(hi: u32Zero, lo: u32Of(value: 16))
  let scaled = try parseMul(left: acc, right: sixteen)
  let next = try parseAdd(
    left: scaled,
    right: U64(hi: u32Zero, lo: u32Of(value: digit)),
  )
  return parseHex(
    encoded: encoded,
    at: exactAdd(left: at, right: 1),
    end: end,
    acc: next,
  )
}

function parseMul(left: U64, right: U64): Result<U64, ParseError> {
  return match mul(left: left, right: right) {
    Ok(value) => Ok(value),
    Err(_) => Err(InvalidU64),
  }
}

function parseAdd(left: U64, right: U64): Result<U64, ParseError> {
  return match add(left: left, right: right) {
    Ok(value) => Ok(value),
    Err(_) => Err(InvalidU64),
  }
}

function parseHexDigit(code: Int): Result<Int, ParseError> {
  if (code >= 48 && code <= 57) {
    return Ok(exactSub(left: code, right: 48))
  }
  if (code >= 65 && code <= 70) {
    return Ok(exactSub(left: code, right: 55))
  }
  if (code >= 97 && code <= 102) {
    return Ok(exactSub(left: code, right: 87))
  }
  return Err(InvalidU64)
}

function collectDecimalBytes(value: U64, acc: List<Int>): List<Int> {
  if (eq(left: value, right: zero)) {
    return acc
  }
  let hi = u32.toInt(of: value.hi)
  let lo = u32.toInt(of: value.lo)
  let qHi = exactDiv(left: hi, right: 10)
  let rHi = exactRem(left: hi, right: 10)
  let combined = exactAdd(left: exactMul(left: rHi, right: two32), right: lo)
  let qLo = exactDiv(left: combined, right: 10)
  let digit = exactRem(left: combined, right: 10)
  let next = U64(hi: u32Of(value: qHi), lo: u32Of(value: qLo))
  return collectDecimalBytes(
    value: next,
    acc: list.prepend(item: exactAdd(left: 48, right: digit), onto: acc),
  )
}

function collectHexBytes(value: U64, acc: List<Int>): List<Int> {
  if (eq(left: value, right: zero)) {
    return acc
  }
  let lo = u32.toInt(of: value.lo)
  let nibble = exactRem(left: lo, right: 16)
  let code = nibble < 10
    ? exactAdd(left: 48, right: nibble)
    : exactAdd(left: 87, right: nibble)
  return collectHexBytes(
    value: logicalShiftRightUnchecked(of: value, by: 4),
    acc: list.prepend(item: code, onto: acc),
  )
}

function asciiBytesToString(codes: List<Int>): String {
  return match bytes.toUtf8(of: bytes.fromIntList(of: codes)) {
    Some(text) => text,
    None => panic("u64 ASCII formatting invariant"),
  }
}

function readByteUnchecked(encoded: Bytes, at: Int): Int {
  return match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("u64 byte index invariant"),
  }
}

function packU32(b3: Int, b2: Int, b1: Int, b0: Int): U32 {
  let value = exactAdd(
    left: exactAdd(
      left: exactAdd(
        left: exactMul(left: b3, right: 16777216),
        right: exactMul(left: b2, right: 65536),
      ),
      right: exactMul(left: b1, right: 256),
    ),
    right: b0,
  )
  return u32Of(value: value)
}

function byteAt(value: Int, divisor: Int): Int {
  return exactRem(left: exactDiv(left: value, right: divisor), right: 256)
}

function u32Of(value: Int): U32 {
  return match u32.fromInt(of: value) {
    Ok(found) => found,
    Err(_) => panic("u64 U32 narrowing invariant"),
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("u64 integer addition invariant"),
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("u64 integer subtraction invariant"),
  }
}

function exactMul(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("u64 integer multiplication invariant"),
  }
}

function exactDiv(left: Int, right: Int): Int {
  return match left / right {
    Ok(value) => value,
    Err(_) => panic("u64 integer division invariant"),
  }
}

function exactRem(left: Int, right: Int): Int {
  return match left % right {
    Ok(value) => value,
    Err(_) => panic("u64 integer remainder invariant"),
  }
}
