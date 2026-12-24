// uno:bigint — arbitrary-precision signed integers in canonical base 2^24.
// Limb multiply-accumulate products stay <= 2^48 (and limbsToSafeInt reaches
// 2^53 - 1), keeping all Int arithmetic exact across POSIX and Web.

import { OutOfRange, type Ordering, Less, Equal, Greater } from "uno:core"
import "uno:list" as list
import "uno:u32" as u32
import { type U64 } from "uno:u64"
import "uno:u64" as u64
import { type I64 } from "uno:i64"
import "uno:i64" as i64
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:string" as string

let limbBase: Int = 16777216
let limbMask: Int = 16777215
let halfLimbBase: Int = 8388608
let decChunkBase: Int = 10000000
let maxSafeInt: Int = 9007199254740991
let maxShiftBits: Int = 1048576

/// Arbitrary-precision signed integer. Representation is private and canonical:
/// zero is always non-negative with empty limbs; limbs are base 2^24 LSB-first.
export type BigInt = BigInt(
  private polarity: Polarity,
  private limbs: List<Int>,
)

/// Failure of `bigint.fromString` or `bigint.fromHex`.
export type ParseError =
  | InvalidBigInt

/// Truncating quotient and remainder pair from `bigint.divRem`.
export type DivRem = DivRem(quotient: BigInt, remainder: BigInt)

/// Three-way sign classification for `bigint.sign`.
export type Sign =
  | Negative
  | Zero
  | Positive

/// Zero classification for `bigint.isZero`.
export type Magnitude =
  | ZeroValue
  | NonZeroValue

/// Negative classification for `bigint.isNegative`.
export type Polarity =
  | NegativeValue
  | NonNegativeValue

type DivRemSmallResult = DivRemSmallResult(
  quotient: List<Int>,
  remainder: Int,
)

type DivRemMagResult = DivRemMagResult(
  quotient: List<Int>,
  remainder: List<Int>,
)

export let zero: BigInt = BigInt(polarity: NonNegativeValue, limbs: [])
export let one: BigInt = BigInt(polarity: NonNegativeValue, limbs: [1])

export function fromInt(of: Int): BigInt {
  if (of == 0) {
    return zero
  }
  let isNeg = of < 0
  let mag = isNeg ? exactSub(left: 0, right: of) : of
  return BigInt(polarity: isNeg ? NegativeValue : NonNegativeValue, limbs: intToLimbs(value: mag))
}

export function toInt(of: BigInt): Result<Int, OutOfRange> {
  let mag = try limbsToSafeInt(limbs: of.limbs)
  if (of.polarity == NegativeValue) {
    return Ok(exactSub(left: 0, right: mag))
  }
  return Ok(mag)
}

export function fromU64(of: U64): BigInt {
  let hi = u32.toInt(of: u64.high(of: of))
  let lo = u32.toInt(of: u64.low(of: of))
  if (hi == 0 && lo == 0) {
    return zero
  }
  let l0 = exactRem(left: lo, right: limbBase)
  let loTop = exactDiv(left: lo, right: limbBase)
  let hiLow16 = exactRem(left: hi, right: 65536)
  let l1 = exactAdd(left: loTop, right: exactMul(left: hiLow16, right: 256))
  let l2 = exactDiv(left: hi, right: 65536)
  return makeCanonical(polarity: NonNegativeValue, limbs: [l0, l1, l2])
}

export function fromI64(of: I64): BigInt {
  if (i64.eq(left: of, right: i64.zero)) {
    return zero
  }
  if (i64.lt(left: of, right: i64.zero)) {
    let magBits = u64.wrappingSub(
      left: u64.zero,
      right: i64.toU64Bits(of: of),
    )
    let mag = fromU64(of: magBits)
    return BigInt(polarity: NegativeValue, limbs: mag.limbs)
  }
  return fromU64(of: i64.toU64Bits(of: of))
}

export function fromString(of: String): Result<BigInt, ParseError> {
  let encoded = bytes.fromUtf8(of: of)
  let length = bytes.length(of: encoded)
  if (length == 0) {
    return Err(InvalidBigInt)
  }
  let first = readByteUnchecked(encoded: encoded, at: 0)
  let negative = first == 45
  let start = (first == 45 || first == 43) ? 1 : 0
  if (start >= length) {
    return Err(InvalidBigInt)
  }
  let limbs = try parseDecimalChunks(
    encoded: encoded,
    at: start,
    end: length,
    acc: [],
  )
  return Ok(makeCanonical(polarity: negative ? NegativeValue : NonNegativeValue, limbs: limbs))
}

export function fromHex(of: String): Result<BigInt, ParseError> {
  let encoded = bytes.fromUtf8(of: of)
  let length = bytes.length(of: encoded)
  if (length == 0) {
    return Err(InvalidBigInt)
  }
  let first = readByteUnchecked(encoded: encoded, at: 0)
  let negative = first == 45
  let afterSign = (first == 45 || first == 43) ? 1 : 0
  let start = if (exactAdd(left: afterSign, right: 1) < length) {
    let b0 = readByteUnchecked(encoded: encoded, at: afterSign)
    let b1 = readByteUnchecked(
      encoded: encoded,
      at: exactAdd(left: afterSign, right: 1),
    )
    produce (b0 == 48 && (b1 == 120 || b1 == 88))
      ? exactAdd(left: afterSign, right: 2)
      : afterSign
  } else {
    produce afterSign
  }
  if (start >= length) {
    return Err(InvalidBigInt)
  }
  let limbs = try parseHexLoop(
    encoded: encoded,
    at: start,
    end: length,
    acc: [],
  )
  return Ok(makeCanonical(polarity: negative ? NegativeValue : NonNegativeValue, limbs: limbs))
}

export function toString(of: BigInt): String {
  return match of.limbs {
    [] => "0",
    _ => {
      let digits = collectDecimalString(limbs: of.limbs, acc: [])
      let body = asciiBytesToString(codes: digits)
      produce of.polarity == NegativeValue ? string.concat(left: "-", right: body) : body
    },
  }
}

export function toHex(of: BigInt): String {
  return match of.limbs {
    [] => "0",
    _ => {
      let revLimbs = list.reverse(of: of.limbs)
      let codes = formatHexLimbs(msbLimbs: revLimbs, position: LeadingLimb, acc: [])
      let body = asciiBytesToString(codes: list.reverse(of: codes))
      produce of.polarity == NegativeValue ? string.concat(left: "-", right: body) : body
    },
  }
}

export function isZero(of: BigInt): Magnitude {
  return match of.limbs {
    [] => ZeroValue,
    _ => NonZeroValue,
  }
}

export function isNegative(of: BigInt): Polarity {
  return of.polarity
}

export function sign(of: BigInt): Sign {
  return match of.limbs {
    [] => Zero,
    _ => of.polarity == NegativeValue ? Negative : Positive,
  }
}

export function neg(of: BigInt): BigInt {
  return match of.limbs {
    [] => zero,
    _ => BigInt(polarity: of.polarity == NonNegativeValue ? NegativeValue : NonNegativeValue, limbs: of.limbs),
  }
}

export function abs(of: BigInt): BigInt {
  return BigInt(polarity: NonNegativeValue, limbs: of.limbs)
}

export function add(left: BigInt, right: BigInt): BigInt {
  if (left.polarity == right.polarity) {
    return makeCanonical(
      polarity: left.polarity,
      limbs: addMagnitudes(left: left.limbs, right: right.limbs),
    )
  }
  return match compareMagnitudes(left: left.limbs, right: right.limbs) {
    0 => zero,
    1 => makeCanonical(
      polarity: left.polarity,
      limbs: subMagnitudes(left: left.limbs, right: right.limbs),
    ),
    _ => makeCanonical(
      polarity: right.polarity,
      limbs: subMagnitudes(left: right.limbs, right: left.limbs),
    ),
  }
}

export function sub(left: BigInt, right: BigInt): BigInt {
  return add(left: left, right: neg(of: right))
}

export function mul(left: BigInt, right: BigInt): BigInt {
  return match left.limbs {
    [] => zero,
    _ => match right.limbs {
      [] => zero,
      _ => makeCanonical(
        polarity: left.polarity != right.polarity ? NegativeValue : NonNegativeValue,
        limbs: mulMagnitudes(left: left.limbs, right: right.limbs),
      ),
    },
  }
}

export function divRem(left: BigInt, right: BigInt): Result<DivRem, ArithError> {
  return match right.limbs {
    [] => Err(DivisionByZero),
    _ => {
      produce match divRemMagnitudes(dividend: left.limbs, divisor: right.limbs) {
        [quotientLimbs, remainderLimbs] => Ok(DivRem(
          quotient: makeCanonical(
            polarity: left.polarity != right.polarity ? NegativeValue : NonNegativeValue,
            limbs: quotientLimbs,
          ),
          remainder: makeCanonical(
            polarity: left.polarity,
            limbs: remainderLimbs,
          ),
        )),
        _ => panic("bigint divRemMagnitudes must return [quotient, remainder]"),
      }
    },
  }
}

export function div(left: BigInt, right: BigInt): Result<BigInt, ArithError> {
  let pair = try divRem(left: left, right: right)
  return Ok(pair.quotient)
}

export function rem(left: BigInt, right: BigInt): Result<BigInt, ArithError> {
  let pair = try divRem(left: left, right: right)
  return Ok(pair.remainder)
}

export function pow(base: BigInt, exponent: Int): Result<BigInt, OutOfRange> {
  if (exponent < 0) {
    return Err(OutOfRange)
  }
  if (exponent == 0) {
    return Ok(one)
  }
  if (exponent == 1) {
    if (bitLengthMag(limbs: base.limbs) > maxShiftBits) {
      return Err(OutOfRange)
    }
    return Ok(base)
  }
  return match base.limbs {
    [] => Ok(zero),
    [1] => if (base.polarity == NonNegativeValue) {
      produce Ok(one)
    } else {
      produce Ok(exactRem(left: exponent, right: 2) == 0 ? one : base)
    },
    _ => {
      let minBitsPerStep = exactSub(
        left: bitLengthMag(limbs: base.limbs),
        right: 1,
      )
      let maxAllowedExp = exactDiv(left: maxShiftBits, right: minBitsPerStep)
      if (exponent > maxAllowedExp) {
        produce Err(OutOfRange)
      } else {
        produce powLoop(base: base, exp: exponent, acc: one)
      }
    },
  }
}

export function gcd(left: BigInt, right: BigInt): BigInt {
  return gcdLoop(a: abs(of: left), b: abs(of: right))
}

export function bitAnd(left: BigInt, right: BigInt): BigInt {
  if (left.polarity == NonNegativeValue && right.polarity == NonNegativeValue) {
    return makeCanonical(
      polarity: NonNegativeValue,
      limbs: andMag(left: left.limbs, right: right.limbs),
    )
  }
  if (left.polarity == NonNegativeValue && right.polarity == NegativeValue) {
    let rMinus1 = subOneMag(limbs: right.limbs)
    return makeCanonical(
      polarity: NonNegativeValue,
      limbs: andNotMag(left: left.limbs, right: rMinus1),
    )
  }
  if (left.polarity == NegativeValue && right.polarity == NonNegativeValue) {
    let lMinus1 = subOneMag(limbs: left.limbs)
    return makeCanonical(
      polarity: NonNegativeValue,
      limbs: andNotMag(left: right.limbs, right: lMinus1),
    )
  }
  let lMinus1 = subOneMag(limbs: left.limbs)
  let rMinus1 = subOneMag(limbs: right.limbs)
  let combined = orMag(left: lMinus1, right: rMinus1)
  return makeCanonical(
    polarity: NegativeValue,
    limbs: addOneMag(limbs: combined),
  )
}

export function bitOr(left: BigInt, right: BigInt): BigInt {
  if (left.polarity == NonNegativeValue && right.polarity == NonNegativeValue) {
    return makeCanonical(
      polarity: NonNegativeValue,
      limbs: orMag(left: left.limbs, right: right.limbs),
    )
  }
  if (left.polarity == NonNegativeValue && right.polarity == NegativeValue) {
    let rMinus1 = subOneMag(limbs: right.limbs)
    let combined = andNotMag(left: rMinus1, right: left.limbs)
    return makeCanonical(polarity: NegativeValue, limbs: addOneMag(limbs: combined))
  }
  if (left.polarity == NegativeValue && right.polarity == NonNegativeValue) {
    let lMinus1 = subOneMag(limbs: left.limbs)
    let combined = andNotMag(left: lMinus1, right: right.limbs)
    return makeCanonical(polarity: NegativeValue, limbs: addOneMag(limbs: combined))
  }
  let lMinus1 = subOneMag(limbs: left.limbs)
  let rMinus1 = subOneMag(limbs: right.limbs)
  let combined = andMag(left: lMinus1, right: rMinus1)
  return makeCanonical(polarity: NegativeValue, limbs: addOneMag(limbs: combined))
}

export function bitXor(left: BigInt, right: BigInt): BigInt {
  if (left.polarity == NonNegativeValue && right.polarity == NonNegativeValue) {
    return makeCanonical(
      polarity: NonNegativeValue,
      limbs: xorMag(left: left.limbs, right: right.limbs),
    )
  }
  if (left.polarity == NonNegativeValue && right.polarity == NegativeValue) {
    let rMinus1 = subOneMag(limbs: right.limbs)
    let combined = xorMag(left: left.limbs, right: rMinus1)
    return makeCanonical(polarity: NegativeValue, limbs: addOneMag(limbs: combined))
  }
  if (left.polarity == NegativeValue && right.polarity == NonNegativeValue) {
    let lMinus1 = subOneMag(limbs: left.limbs)
    let combined = xorMag(left: lMinus1, right: right.limbs)
    return makeCanonical(polarity: NegativeValue, limbs: addOneMag(limbs: combined))
  }
  let lMinus1 = subOneMag(limbs: left.limbs)
  let rMinus1 = subOneMag(limbs: right.limbs)
  return makeCanonical(
    polarity: NonNegativeValue,
    limbs: xorMag(left: lMinus1, right: rMinus1),
  )
}

export function shiftLeft(of: BigInt, by: Int): Result<BigInt, OutOfRange> {
  if (by < 0 || by > maxShiftBits) {
    return Err(OutOfRange)
  }
  return match of.limbs {
    [] => Ok(zero),
    _ => Ok(makeCanonical(
      polarity: of.polarity,
      limbs: shiftLeftMag(limbs: of.limbs, bits: by),
    )),
  }
}

export function shiftRight(of: BigInt, by: Int): Result<BigInt, OutOfRange> {
  if (by < 0 || by > maxShiftBits) {
    return Err(OutOfRange)
  }
  return match of.limbs {
    [] => Ok(zero),
    _ => if (of.polarity == NonNegativeValue) {
      produce Ok(makeCanonical(
        polarity: NonNegativeValue,
        limbs: shiftRightMag(limbs: of.limbs, bits: by),
      ))
    } else {
      let minus1 = subOneMag(limbs: of.limbs)
      let shifted = shiftRightMag(limbs: minus1, bits: by)
      produce Ok(makeCanonical(
        polarity: NegativeValue,
        limbs: addOneMag(limbs: shifted),
      ))
    },
  }
}

export function compare(left: BigInt, right: BigInt): Ordering {
  if (left.polarity == NegativeValue && right.polarity == NonNegativeValue) {
    return Less
  }
  if (left.polarity == NonNegativeValue && right.polarity == NegativeValue) {
    return Greater
  }
  let magOrd = match compareMagnitudes(left: left.limbs, right: right.limbs) {
    0 => Equal,
    1 => Greater,
    _ => Less,
  }
  if (left.polarity == NonNegativeValue) {
    return magOrd
  }
  return match magOrd {
    Less => Greater,
    Equal => Equal,
    Greater => Less,
  }
}

export function eq(left: BigInt, right: BigInt): Bool {
  return match compare(left: left, right: right) {
    Equal => true,
    _ => false,
  }
}

export function lt(left: BigInt, right: BigInt): Bool {
  return match compare(left: left, right: right) {
    Less => true,
    _ => false,
  }
}

export function le(left: BigInt, right: BigInt): Bool {
  return match compare(left: left, right: right) {
    Greater => false,
    _ => true,
  }
}

export function gt(left: BigInt, right: BigInt): Bool {
  return match compare(left: left, right: right) {
    Greater => true,
    _ => false,
  }
}

export function ge(left: BigInt, right: BigInt): Bool {
  return match compare(left: left, right: right) {
    Less => false,
    _ => true,
  }
}

// POSIX implements these over contiguous limb storage; each body below is
// the Web implementation and the canonical result contract.

function addMagnitudes(left: List<Int>, right: List<Int>): List<Int> {
  return addMag(left: left, right: right, carry: 0)
}

function subMagnitudes(left: List<Int>, right: List<Int>): List<Int> {
  return subMag(left: left, right: right, borrow: 0)
}

/// -1, 0 or 1 as `left` is below, equal to or above `right`.
function compareMagnitudes(left: List<Int>, right: List<Int>): Int {
  return match compareMag(left: left, right: right) {
    Less => -1,
    Equal => 0,
    Greater => 1,
  }
}

function trimMagnitude(limbs: List<Int>): List<Int> {
  return trimTrailingZeros(limbs: limbs)
}

function mulMagnitudes(left: List<Int>, right: List<Int>): List<Int> {
  return trimTrailingZeros(limbs: mulMag(left: left, right: right))
}

/// `[quotient, remainder]`; `divisor` is non-zero.
function divRemMagnitudes(dividend: List<Int>, divisor: List<Int>): List<List<Int>> {
  let res = divRemMag(dividend: dividend, divisor: divisor)
  return [trimTrailingZeros(limbs: res.quotient), trimTrailingZeros(limbs: res.remainder)]
}

extern "rt:uno/bigint" for posix implements {
  addMagnitudes as addMagnitudes
  subMagnitudes as subMagnitudes
  compareMagnitudes as compareMagnitudes
  trimMagnitude as trimMagnitude
  mulMagnitudes as mulMagnitudes
  divRemMagnitudes as divRemMagnitudes
}

// --- Core magnitude helpers (base 2^24, LSB-first) ---

function makeCanonical(polarity: Polarity, limbs: List<Int>): BigInt {
  let trimmed = trimMagnitude(limbs: limbs)
  return match trimmed {
    [] => zero,
    _ => BigInt(polarity: polarity, limbs: trimmed),
  }
}

function trimTrailingZeros(limbs: List<Int>): List<Int> {
  return list.reverse(of: dropLeadingZeros(limbs: list.reverse(of: limbs)))
}

function dropLeadingZeros(limbs: List<Int>): List<Int> {
  return match limbs {
    [] => [],
    [head, ...tail] => head == 0 ? dropLeadingZeros(limbs: tail) : limbs,
  }
}

function intToLimbs(value: Int): List<Int> {
  if (value == 0) {
    return []
  }
  let lo = exactRem(left: value, right: limbBase)
  let rest = exactDiv(left: value, right: limbBase)
  return list.prepend(item: lo, onto: intToLimbs(value: rest))
}

function limbsToSafeInt(limbs: List<Int>): Result<Int, OutOfRange> {
  return match limbs {
    [] => Ok(0),
    [l0] => Ok(l0),
    [l0, l1] => Ok(exactAdd(left: l0, right: exactMul(left: l1, right: limbBase))),
    [l0, l1, l2] => {
      if (l2 > 31) {
        produce Err(OutOfRange)
      } else {
        let low48 = exactAdd(
          left: l0,
          right: exactMul(left: l1, right: limbBase),
        )
        let highPart = exactMul(left: l2, right: 281474976710656)
        let total = exactAdd(left: low48, right: highPart)
        produce total > maxSafeInt ? Err(OutOfRange) : Ok(total)
      }
    },
    _ => Err(OutOfRange),
  }
}

function compareMag(left: List<Int>, right: List<Int>): Ordering {
  let leftLen = listLen(items: left)
  let rightLen = listLen(items: right)
  if (leftLen < rightLen) {
    return Less
  }
  if (leftLen > rightLen) {
    return Greater
  }
  return compareMsb(
    left: list.reverse(of: left),
    right: list.reverse(of: right),
  )
}

function compareMsb(left: List<Int>, right: List<Int>): Ordering {
  return match left {
    [] => Equal,
    [lHead, ...lTail] => match right {
      [] => Greater,
      [rHead, ...rTail] => if (lHead < rHead) {
        produce Less
      } else if (lHead > rHead) {
        produce Greater
      } else {
        produce compareMsb(left: lTail, right: rTail)
      },
    },
  }
}

function addMag(left: List<Int>, right: List<Int>, carry: Int): List<Int> {
  return list.reverse(
    of: addMagGo(left: left, right: right, carry: carry, acc: []),
  )
}

function addMagGo(
  left: List<Int>,
  right: List<Int>,
  carry: Int,
  acc: List<Int>,
): List<Int> {
  return match left {
    [] => match right {
      [] => carry == 0 ? acc : list.prepend(item: carry, onto: acc),
      [rHead, ...rTail] => {
        if (carry == 0) {
          produce reverseAppend(from: right, onto: acc)
        }
        let sum = exactAdd(left: rHead, right: carry)
        let nextCarry = sum >= limbBase ? 1 : 0
        let digit = sum >= limbBase ? exactSub(left: sum, right: limbBase) : sum
        produce addMagGo(
          left: [],
          right: rTail,
          carry: nextCarry,
          acc: list.prepend(item: digit, onto: acc),
        )
      },
    },
    [lHead, ...lTail] => match right {
      [] => {
        if (carry == 0) {
          produce reverseAppend(from: left, onto: acc)
        }
        let sum = exactAdd(left: lHead, right: carry)
        let nextCarry = sum >= limbBase ? 1 : 0
        let digit = sum >= limbBase ? exactSub(left: sum, right: limbBase) : sum
        produce addMagGo(
          left: lTail,
          right: [],
          carry: nextCarry,
          acc: list.prepend(item: digit, onto: acc),
        )
      },
      [rHead, ...rTail] => {
        let sum = exactAdd(
          left: exactAdd(left: lHead, right: rHead),
          right: carry,
        )
        let nextCarry = sum >= limbBase ? 1 : 0
        let digit = sum >= limbBase ? exactSub(left: sum, right: limbBase) : sum
        produce addMagGo(
          left: lTail,
          right: rTail,
          carry: nextCarry,
          acc: list.prepend(item: digit, onto: acc),
        )
      },
    },
  }
}

function addOneMag(limbs: List<Int>): List<Int> {
  return addMag(left: limbs, right: [1], carry: 0)
}

function subOneMag(limbs: List<Int>): List<Int> {
  return trimTrailingZeros(limbs: subMag(left: limbs, right: [1], borrow: 0))
}

function subMag(left: List<Int>, right: List<Int>, borrow: Int): List<Int> {
  return list.reverse(
    of: subMagGo(left: left, right: right, borrow: borrow, acc: []),
  )
}

function subMagGo(
  left: List<Int>,
  right: List<Int>,
  borrow: Int,
  acc: List<Int>,
): List<Int> {
  return match left {
    [] => acc,
    [lHead, ...lTail] => match right {
      [] => {
        if (borrow == 0) {
          produce reverseAppend(from: left, onto: acc)
        }
        let diff = exactSub(left: lHead, right: borrow)
        let nextBorrow = diff < 0 ? 1 : 0
        let digit = diff < 0 ? exactAdd(left: diff, right: limbBase) : diff
        produce subMagGo(
          left: lTail,
          right: [],
          borrow: nextBorrow,
          acc: list.prepend(item: digit, onto: acc),
        )
      },
      [rHead, ...rTail] => {
        let diff = exactSub(
          left: exactSub(left: lHead, right: rHead),
          right: borrow,
        )
        let nextBorrow = diff < 0 ? 1 : 0
        let digit = diff < 0 ? exactAdd(left: diff, right: limbBase) : diff
        produce subMagGo(
          left: lTail,
          right: rTail,
          borrow: nextBorrow,
          acc: list.prepend(item: digit, onto: acc),
        )
      },
    },
  }
}

function mulSmallMag(limbs: List<Int>, factor: Int): List<Int> {
  if (factor == 0) {
    return []
  }
  if (factor == 1) {
    return limbs
  }
  return trimTrailingZeros(
    limbs: list.reverse(
      of: mulSmallGo(limbs: limbs, factor: factor, carry: 0, acc: []),
    ),
  )
}

function mulSmallGo(
  limbs: List<Int>,
  factor: Int,
  carry: Int,
  acc: List<Int>,
): List<Int> {
  return match limbs {
    [] => carry == 0 ? acc : list.prepend(item: carry, onto: acc),
    [head, ...tail] => {
      let prod = exactAdd(left: exactMul(left: head, right: factor), right: carry)
      let digit = exactRem(left: prod, right: limbBase)
      let nextCarry = exactDiv(left: prod, right: limbBase)
      produce mulSmallGo(
        limbs: tail,
        factor: factor,
        carry: nextCarry,
        acc: list.prepend(item: digit, onto: acc),
      )
    },
  }
}

function mulMag(left: List<Int>, right: List<Int>): List<Int> {
  return match right {
    [] => [],
    [single] => mulSmallMag(limbs: left, factor: single),
    _ => match left {
      [] => [],
      [single] => mulSmallMag(limbs: right, factor: single),
      _ => if (listLen(items: left) < listLen(items: right)) {
        produce mulMagLoop(
          left: right,
          rightMsb: list.reverse(of: left),
          acc: [],
        )
      } else {
        produce mulMagLoop(
          left: left,
          rightMsb: list.reverse(of: right),
          acc: [],
        )
      },
    },
  }
}

function mulMagLoop(
  left: List<Int>,
  rightMsb: List<Int>,
  acc: List<Int>,
): List<Int> {
  return match rightMsb {
    [] => acc,
    [rHead, ...rTail] => {
      let shifted = match acc {
        [] => [],
        _ => list.prepend(item: 0, onto: acc),
      }
      let partial = mulSmallMag(limbs: left, factor: rHead)
      let nextAcc = match partial {
        [] => shifted,
        _ => addMag(left: shifted, right: partial, carry: 0),
      }
      produce mulMagLoop(left: left, rightMsb: rTail, acc: nextAcc)
    },
  }
}

function divRemSmallMag(limbs: List<Int>, divisor: Int): DivRemSmallResult {
  let rev = list.reverse(of: limbs)
  return divRemSmallGo(
    msbLimbs: rev,
    divisor: divisor,
    rem: 0,
    qLsb: [],
  )
}

function divRemSmallGo(
  msbLimbs: List<Int>,
  divisor: Int,
  rem: Int,
  qLsb: List<Int>,
): DivRemSmallResult {
  return match msbLimbs {
    [] => DivRemSmallResult(
      quotient: trimTrailingZeros(limbs: qLsb),
      remainder: rem,
    ),
    [head, ...tail] => {
      let cur = exactAdd(left: exactMul(left: rem, right: limbBase), right: head)
      let qDigit = exactDiv(left: cur, right: divisor)
      let nextRem = exactRem(left: cur, right: divisor)
      produce divRemSmallGo(
        msbLimbs: tail,
        divisor: divisor,
        rem: nextRem,
        qLsb: list.prepend(item: qDigit, onto: qLsb),
      )
    },
  }
}

function divRemMag(dividend: List<Int>, divisor: List<Int>): DivRemMagResult {
  return match compareMag(left: dividend, right: divisor) {
    Less => DivRemMagResult(quotient: [], remainder: dividend),
    Equal => DivRemMagResult(quotient: [1], remainder: []),
    Greater => match divisor {
      [single] => {
        let res = divRemSmallMag(limbs: dividend, divisor: single)
        produce DivRemMagResult(
          quotient: res.quotient,
          remainder: res.remainder == 0 ? [] : [res.remainder],
        )
      },
      _ => divRemMultiMag(dividend: dividend, divisor: divisor),
    },
  }
}

function divRemMultiMag(
  dividend: List<Int>,
  divisor: List<Int>,
): DivRemMagResult {
  let n = listLen(items: divisor)
  let topLimb = lastLimb(limbs: divisor)
  let normShift = countNormShift(value: topLimb, shift: 0)
  let aNorm = normShift == 0
    ? dividend
    : shiftLeftSmallBits(limbs: dividend, bits: normShift)
  let bNorm = normShift == 0
    ? divisor
    : shiftLeftSmallBits(limbs: divisor, bits: normShift)
  let bTop = lastLimb(limbs: bNorm)
  let raw = divRemKnuthLoop(
    aMsb: list.reverse(of: aNorm),
    bNorm: bNorm,
    bLen: n,
    bTop: bTop,
    curRem: [],
    qLsb: [],
  )
  let unNormRem = normShift == 0
    ? raw.remainder
    : shiftRightSmallBits(limbs: raw.remainder, bits: normShift)
  return DivRemMagResult(
    quotient: trimTrailingZeros(limbs: raw.quotient),
    remainder: trimTrailingZeros(limbs: unNormRem),
  )
}

function divRemKnuthLoop(
  aMsb: List<Int>,
  bNorm: List<Int>,
  bLen: Int,
  bTop: Int,
  curRem: List<Int>,
  qLsb: List<Int>,
): DivRemMagResult {
  return match aMsb {
    [] => DivRemMagResult(quotient: qLsb, remainder: curRem),
    [limb, ...tail] => {
      let nextRem = match curRem {
        [] => limb == 0 ? [] : [limb],
        _ => list.prepend(item: limb, onto: curRem),
      }
      let step = match compareMag(left: nextRem, right: bNorm) {
        Less => DivRemSmallResult(quotient: nextRem, remainder: 0),
        _ => {
          let rLen = listLen(items: nextRem)
          let rHi = rLen > bLen ? limbAt(limbs: nextRem, at: bLen) : 0
          let rLo = limbAt(limbs: nextRem, at: exactSub(left: bLen, right: 1))
          let numerator = exactAdd(
            left: exactMul(left: rHi, right: limbBase),
            right: rLo,
          )
          let rawEst = exactDiv(left: numerator, right: bTop)
          let qHat = rawEst >= limbBase ? limbMask : rawEst
          let prod = mulSmallMag(limbs: bNorm, factor: qHat)
          produce adjustQuotientDigit(
            rem: nextRem,
            bNorm: bNorm,
            qHat: qHat,
            prod: prod,
          )
        },
      }
      produce divRemKnuthLoop(
        aMsb: tail,
        bNorm: bNorm,
        bLen: bLen,
        bTop: bTop,
        curRem: step.quotient,
        qLsb: list.prepend(item: step.remainder, onto: qLsb),
      )
    },
  }
}

// Reuses DivRemSmallResult to return (quotient: remainingLimbs, remainder: qDigit).
function adjustQuotientDigit(
  rem: List<Int>,
  bNorm: List<Int>,
  qHat: Int,
  prod: List<Int>,
): DivRemSmallResult {
  return match compareMag(left: prod, right: rem) {
    Greater => adjustQuotientDigit(
      rem: rem,
      bNorm: bNorm,
      qHat: exactSub(left: qHat, right: 1),
      prod: trimTrailingZeros(limbs: subMag(left: prod, right: bNorm, borrow: 0)),
    ),
    _ => DivRemSmallResult(
      quotient: trimTrailingZeros(limbs: subMag(left: rem, right: prod, borrow: 0)),
      remainder: qHat,
    ),
  }
}

function countNormShift(value: Int, shift: Int): Int {
  if (value >= halfLimbBase) {
    return shift
  }
  return countNormShift(
    value: exactMul(left: value, right: 2),
    shift: exactAdd(left: shift, right: 1),
  )
}

function powLoop(
  base: BigInt,
  exp: Int,
  acc: BigInt,
): Result<BigInt, OutOfRange> {
  if (exp == 0) {
    return Ok(acc)
  }
  let nextAcc = if (exactRem(left: exp, right: 2) == 1) {
    produce try mulBounded(left: acc, right: base)
  } else {
    produce acc
  }
  let halfExp = exactDiv(left: exp, right: 2)
  if (halfExp == 0) {
    return Ok(nextAcc)
  }
  let nextBase = try mulBounded(left: base, right: base)
  return powLoop(
    base: nextBase,
    exp: halfExp,
    acc: nextAcc,
  )
}

function mulBounded(left: BigInt, right: BigInt): Result<BigInt, OutOfRange> {
  let lBits = bitLengthMag(limbs: left.limbs)
  let rBits = bitLengthMag(limbs: right.limbs)
  if (lBits > 0 && rBits > 0) {
    let minResultBits = exactSub(
      left: exactAdd(left: lBits, right: rBits),
      right: 1,
    )
    if (minResultBits > maxShiftBits) {
      return Err(OutOfRange)
    }
  }
  let product = mul(left: left, right: right)
  if (bitLengthMag(limbs: product.limbs) > maxShiftBits) {
    return Err(OutOfRange)
  }
  return Ok(product)
}

function gcdLoop(a: BigInt, b: BigInt): BigInt {
  return match b.limbs {
    [] => a,
    _ => {
      let r = match rem(left: a, right: b) {
        Ok(value) => value,
        Err(_) => panic("bigint.gcd remainder invariant"),
      }
      produce gcdLoop(a: b, b: r)
    },
  }
}

// --- Bitwise magnitude operations ---

function andMag(left: List<Int>, right: List<Int>): List<Int> {
  return list.reverse(of: andMagGo(left: left, right: right, acc: []))
}

function andMagGo(
  left: List<Int>,
  right: List<Int>,
  acc: List<Int>,
): List<Int> {
  return match left {
    [] => acc,
    [lHead, ...lTail] => match right {
      [] => acc,
      [rHead, ...rTail] => andMagGo(
        left: lTail,
        right: rTail,
        acc: list.prepend(item: limbAnd(left: lHead, right: rHead), onto: acc),
      ),
    },
  }
}

function orMag(left: List<Int>, right: List<Int>): List<Int> {
  return list.reverse(of: orMagGo(left: left, right: right, acc: []))
}

function orMagGo(
  left: List<Int>,
  right: List<Int>,
  acc: List<Int>,
): List<Int> {
  return match left {
    [] => reverseAppend(from: right, onto: acc),
    [lHead, ...lTail] => match right {
      [] => reverseAppend(from: left, onto: acc),
      [rHead, ...rTail] => orMagGo(
        left: lTail,
        right: rTail,
        acc: list.prepend(item: limbOr(left: lHead, right: rHead), onto: acc),
      ),
    },
  }
}

function xorMag(left: List<Int>, right: List<Int>): List<Int> {
  return list.reverse(of: xorMagGo(left: left, right: right, acc: []))
}

function xorMagGo(
  left: List<Int>,
  right: List<Int>,
  acc: List<Int>,
): List<Int> {
  return match left {
    [] => reverseAppend(from: right, onto: acc),
    [lHead, ...lTail] => match right {
      [] => reverseAppend(from: left, onto: acc),
      [rHead, ...rTail] => xorMagGo(
        left: lTail,
        right: rTail,
        acc: list.prepend(item: limbXor(left: lHead, right: rHead), onto: acc),
      ),
    },
  }
}

function andNotMag(left: List<Int>, right: List<Int>): List<Int> {
  return list.reverse(of: andNotMagGo(left: left, right: right, acc: []))
}

function andNotMagGo(
  left: List<Int>,
  right: List<Int>,
  acc: List<Int>,
): List<Int> {
  return match left {
    [] => acc,
    [lHead, ...lTail] => match right {
      [] => reverseAppend(from: left, onto: acc),
      [rHead, ...rTail] => andNotMagGo(
        left: lTail,
        right: rTail,
        acc: list.prepend(
          item: limbAndNot(left: lHead, right: rHead),
          onto: acc,
        ),
      ),
    },
  }
}

function reverseAppend(from: List<Int>, onto: List<Int>): List<Int> {
  return match from {
    [] => onto,
    [head, ...tail] => reverseAppend(
      from: tail,
      onto: list.prepend(item: head, onto: onto),
    ),
  }
}

function shiftLeftMag(limbs: List<Int>, bits: Int): List<Int> {
  if (bits == 0) {
    return limbs
  }
  let wholeLimbs = exactDiv(left: bits, right: 24)
  let remBits = exactRem(left: bits, right: 24)
  let bitShifted = remBits == 0
    ? limbs
    : shiftLeftSmallBits(limbs: limbs, bits: remBits)
  return prependZeroLimbs(count: wholeLimbs, onto: bitShifted)
}

function shiftRightMag(limbs: List<Int>, bits: Int): List<Int> {
  if (bits == 0) {
    return limbs
  }
  let wholeLimbs = exactDiv(left: bits, right: 24)
  let remBits = exactRem(left: bits, right: 24)
  let dropped = dropLimbs(limbs: limbs, count: wholeLimbs)
  return remBits == 0
    ? dropped
    : shiftRightSmallBits(limbs: dropped, bits: remBits)
}

function shiftLeftSmallBits(limbs: List<Int>, bits: Int): List<Int> {
  let mult = pow2(n: bits)
  return list.reverse(
    of: mulSmallGo(limbs: limbs, factor: mult, carry: 0, acc: []),
  )
}

function shiftRightSmallBits(limbs: List<Int>, bits: Int): List<Int> {
  let divFactor = pow2(n: bits)
  let mulCarry = pow2(n: exactSub(left: 24, right: bits))
  let shiftedLsb = shiftRightMsbGo(
    msbLimbs: list.reverse(of: limbs),
    divFactor: divFactor,
    mulCarry: mulCarry,
    carry: 0,
    acc: [],
  )
  return trimTrailingZeros(limbs: shiftedLsb)
}

function shiftRightMsbGo(
  msbLimbs: List<Int>,
  divFactor: Int,
  mulCarry: Int,
  carry: Int,
  acc: List<Int>,
): List<Int> {
  return match msbLimbs {
    [] => acc,
    [head, ...tail] => {
      let shifted = exactAdd(
        left: exactDiv(left: head, right: divFactor),
        right: exactMul(left: carry, right: mulCarry),
      )
      let lowBits = exactRem(left: head, right: divFactor)
      produce shiftRightMsbGo(
        msbLimbs: tail,
        divFactor: divFactor,
        mulCarry: mulCarry,
        carry: lowBits,
        acc: list.prepend(item: shifted, onto: acc),
      )
    },
  }
}

function bitLengthMag(limbs: List<Int>): Int {
  let count = listLen(items: limbs)
  if (count == 0) {
    return 0
  }
  let top = lastLimb(limbs: limbs)
  let topBits = bitLengthSmall(value: top, acc: 0)
  return exactAdd(
    left: exactMul(left: exactSub(left: count, right: 1), right: 24),
    right: topBits,
  )
}

function bitLengthSmall(value: Int, acc: Int): Int {
  if (value <= 0) {
    return acc
  }
  return bitLengthSmall(
    value: exactDiv(left: value, right: 2),
    acc: exactAdd(left: acc, right: 1),
  )
}

function prependZeroLimbs(count: Int, onto: List<Int>): List<Int> {
  if (count <= 0) {
    return onto
  }
  return prependZeroLimbs(
    count: exactSub(left: count, right: 1),
    onto: list.prepend(item: 0, onto: onto),
  )
}

function dropLimbs(limbs: List<Int>, count: Int): List<Int> {
  if (count <= 0) {
    return limbs
  }
  return match limbs {
    [] => [],
    [_, ...tail] => dropLimbs(
      limbs: tail,
      count: exactSub(left: count, right: 1),
    ),
  }
}

function limbAnd(left: Int, right: Int): Int {
  return u32.toInt(of: u32.bitAnd(left: u32Of(value: left), right: u32Of(value: right)))
}

function limbXor(left: Int, right: Int): Int {
  return u32.toInt(of: u32.bitXor(left: u32Of(value: left), right: u32Of(value: right)))
}

function limbOr(left: Int, right: Int): Int {
  let a = u32Of(value: left)
  let b = u32Of(value: right)
  return u32.toInt(
    of: u32.bitNot(of: u32.bitAnd(left: u32.bitNot(of: a), right: u32.bitNot(of: b))),
  )
}

function limbAndNot(left: Int, right: Int): Int {
  let a = u32Of(value: left)
  let b = u32Of(value: right)
  return u32.toInt(of: u32.bitAnd(left: a, right: u32.bitNot(of: b)))
}

// --- Parsing & formatting helpers ---

function parseDecimalChunks(
  encoded: Bytes,
  at: Int,
  end: Int,
  acc: List<Int>,
): Result<List<Int>, ParseError> {
  if (at == end) {
    return Ok(acc)
  }
  let remaining = exactSub(left: end, right: at)
  let chunkSize = remaining >= 7 ? 7 : remaining
  let chunkEnd = exactAdd(left: at, right: chunkSize)
  let chunkValue = try parseSmallDecimal(
    encoded: encoded,
    at: at,
    end: chunkEnd,
    acc: 0,
  )
  let scale = pow10Small(n: chunkSize)
  let scaled = mulSmallMag(limbs: acc, factor: scale)
  let next = chunkValue == 0
    ? scaled
    : addMag(left: scaled, right: [chunkValue], carry: 0)
  return parseDecimalChunks(
    encoded: encoded,
    at: chunkEnd,
    end: end,
    acc: next,
  )
}

function parseSmallDecimal(
  encoded: Bytes,
  at: Int,
  end: Int,
  acc: Int,
): Result<Int, ParseError> {
  if (at == end) {
    return Ok(acc)
  }
  let code = readByteUnchecked(encoded: encoded, at: at)
  if (code < 48 || code > 57) {
    return Err(InvalidBigInt)
  }
  let digit = exactSub(left: code, right: 48)
  let next = exactAdd(left: exactMul(left: acc, right: 10), right: digit)
  return parseSmallDecimal(
    encoded: encoded,
    at: exactAdd(left: at, right: 1),
    end: end,
    acc: next,
  )
}

function parseHexLoop(
  encoded: Bytes,
  at: Int,
  end: Int,
  acc: List<Int>,
): Result<List<Int>, ParseError> {
  if (at == end) {
    return Ok(acc)
  }
  let remaining = exactSub(left: end, right: at)
  let chunkSize = remaining >= 6 ? 6 : remaining
  let chunkEnd = exactAdd(left: at, right: chunkSize)
  let chunkValue = try parseSmallHex(
    encoded: encoded,
    at: at,
    end: chunkEnd,
    acc: 0,
  )
  let next = if (chunkSize == 6) {
    let shifted = match acc {
      [] => [],
      _ => list.prepend(item: 0, onto: acc),
    }
    produce chunkValue == 0
      ? shifted
      : addMag(left: shifted, right: [chunkValue], carry: 0)
  } else {
    let mult = pow2(n: exactMul(left: chunkSize, right: 4))
    let scaled = mulSmallMag(limbs: acc, factor: mult)
    produce chunkValue == 0
      ? scaled
      : addMag(left: scaled, right: [chunkValue], carry: 0)
  }
  return parseHexLoop(
    encoded: encoded,
    at: chunkEnd,
    end: end,
    acc: next,
  )
}

function parseSmallHex(
  encoded: Bytes,
  at: Int,
  end: Int,
  acc: Int,
): Result<Int, ParseError> {
  if (at == end) {
    return Ok(acc)
  }
  let code = readByteUnchecked(encoded: encoded, at: at)
  let digit = try parseHexDigit(code: code)
  let next = exactAdd(left: exactMul(left: acc, right: 16), right: digit)
  return parseSmallHex(
    encoded: encoded,
    at: exactAdd(left: at, right: 1),
    end: end,
    acc: next,
  )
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
  return Err(InvalidBigInt)
}

function collectDecimalString(limbs: List<Int>, acc: List<Int>): List<Int> {
  let step = divRemSmallMag(limbs: limbs, divisor: decChunkBase)
  return match step.quotient {
    [] => prependMinimalDecimal(value: step.remainder, acc: acc),
    _ => collectDecimalString(
      limbs: step.quotient,
      acc: prependPaddedDecimal(value: step.remainder, width: 7, acc: acc),
    ),
  }
}

function prependMinimalDecimal(value: Int, acc: List<Int>): List<Int> {
  if (value < 10) {
    return list.prepend(item: exactAdd(left: 48, right: value), onto: acc)
  }
  let digit = exactRem(left: value, right: 10)
  return prependMinimalDecimal(
    value: exactDiv(left: value, right: 10),
    acc: list.prepend(item: exactAdd(left: 48, right: digit), onto: acc),
  )
}

function prependPaddedDecimal(
  value: Int,
  width: Int,
  acc: List<Int>,
): List<Int> {
  if (width == 0) {
    return acc
  }
  let digit = exactRem(left: value, right: 10)
  return prependPaddedDecimal(
    value: exactDiv(left: value, right: 10),
    width: exactSub(left: width, right: 1),
    acc: list.prepend(item: exactAdd(left: 48, right: digit), onto: acc),
  )
}

type LimbPosition =
  | LeadingLimb
  | LowerLimb

function formatHexLimbs(
  msbLimbs: List<Int>,
  position: LimbPosition,
  acc: List<Int>,
): List<Int> {
  return match msbLimbs {
    [] => acc,
    [head, ...tail] => {
      let nextAcc = position == LeadingLimb
        ? pushMinimalHexReversed(value: head, acc: acc)
        : pushPaddedHexReversed(value: head, shift: 20, acc: acc)
      produce formatHexLimbs(msbLimbs: tail, position: LowerLimb, acc: nextAcc)
    },
  }
}

function pushMinimalHexReversed(value: Int, acc: List<Int>): List<Int> {
  let digits = collectSmallHexForward(value: value, acc: [])
  return prependAll(items: digits, onto: acc)
}

function collectSmallHexForward(value: Int, acc: List<Int>): List<Int> {
  let nibble = exactRem(left: value, right: 16)
  let nextAcc = list.prepend(item: hexCharCode(nibble: nibble), onto: acc)
  let rest = exactDiv(left: value, right: 16)
  if (rest == 0) {
    return nextAcc
  }
  return collectSmallHexForward(value: rest, acc: nextAcc)
}

function pushPaddedHexReversed(
  value: Int,
  shift: Int,
  acc: List<Int>,
): List<Int> {
  if (shift < 0) {
    return acc
  }
  let divisor = pow2(n: shift)
  let nibble = exactRem(left: exactDiv(left: value, right: divisor), right: 16)
  return pushPaddedHexReversed(
    value: value,
    shift: exactSub(left: shift, right: 4),
    acc: list.prepend(item: hexCharCode(nibble: nibble), onto: acc),
  )
}

function hexCharCode(nibble: Int): Int {
  return nibble < 10
    ? exactAdd(left: 48, right: nibble)
    : exactAdd(left: 87, right: nibble)
}

function prependAll(items: List<Int>, onto: List<Int>): List<Int> {
  return match items {
    [] => onto,
    [head, ...tail] => prependAll(
      items: tail,
      onto: list.prepend(item: head, onto: onto),
    ),
  }
}

// --- Low-level utility helpers ---

function listLen(items: List<Int>): Int {
  return match list.length(of: items) {
    Ok(value) => value,
    Err(_) => panic("bigint list length invariant"),
  }
}

function lastLimb(limbs: List<Int>): Int {
  return match list.last(of: limbs) {
    Some(value) => value,
    None => panic("bigint lastLimb non-empty invariant"),
  }
}

function limbAt(limbs: List<Int>, at: Int): Int {
  return match limbs {
    [] => 0,
    [head, ...tail] => at == 0
      ? head
      : limbAt(limbs: tail, at: exactSub(left: at, right: 1)),
  }
}

function pow2(n: Int): Int {
  return pow2Loop(n: n, acc: 1)
}

function pow2Loop(n: Int, acc: Int): Int {
  if (n <= 0) {
    return acc
  }
  return pow2Loop(
    n: exactSub(left: n, right: 1),
    acc: exactMul(left: acc, right: 2),
  )
}

function pow10Small(n: Int): Int {
  return match n {
    0 => 1,
    1 => 10,
    2 => 100,
    3 => 1000,
    4 => 10000,
    5 => 100000,
    6 => 1000000,
    _ => 10000000,
  }
}

function asciiBytesToString(codes: List<Int>): String {
  return match bytes.toUtf8(of: bytes.fromIntList(of: codes)) {
    Some(text) => text,
    None => panic("bigint ASCII formatting invariant"),
  }
}

function readByteUnchecked(encoded: Bytes, at: Int): Int {
  return match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("bigint byte index invariant"),
  }
}

function u32Of(value: Int): U32 {
  return match u32.fromInt(of: value) {
    Ok(found) => found,
    Err(_) => panic("bigint U32 narrowing invariant"),
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("bigint integer addition invariant"),
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("bigint integer subtraction invariant"),
  }
}

function exactMul(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("bigint integer multiplication invariant"),
  }
}

function exactDiv(left: Int, right: Int): Int {
  return match left / right {
    Ok(value) => value,
    Err(_) => panic("bigint integer division invariant"),
  }
}

function exactRem(left: Int, right: Int): Int {
  return match left % right {
    Ok(value) => value,
    Err(_) => panic("bigint integer remainder invariant"),
  }
}
