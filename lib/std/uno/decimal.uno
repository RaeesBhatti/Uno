// uno:decimal — exact arbitrary-precision base-10 financial decimals.
// Backed by uno:bigint unscaled coefficient and Int scale: value = coefficient * 10^(-scale).

import { type Ordering, Less, Equal, Greater } from "uno:core"
import {
  type BigInt,
  type Magnitude,
  type Polarity,
  type Sign,
  Negative,
  Zero,
  Positive,
  ZeroValue,
  NonZeroValue,
} from "uno:bigint"
import "uno:bigint" as bigint
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:list" as list
import "uno:string" as string

let maxAllowedScale: Int = 100000
let minAllowedScale: Int = -100000
let maxPow10Shift: Int = 4000
let maxPlainZeros: Int = 64

let bigTwo: BigInt = bigint.fromInt(of: 2)
let bigTen: BigInt = bigint.fromInt(of: 10)
let bigMinusOne: BigInt = bigint.fromInt(of: -1)

/// Rounding strategy for `decimal.divRounded`, `decimal.round`, and `decimal.rescale`.
export type RoundingMode =
  | HalfEven
  | HalfUp
  | HalfDown
  | Floor
  | Ceiling
  | Truncate

/// Failure from decimal parsing, arithmetic scale bounds, or division by zero.
export type DecimalError =
  | DivideByZero
  | InvalidDecimal
  | ScaleOutOfRange

/// Exact base-10 decimal (`value = unscaled * 10^(-decimalScale)`).
export type Decimal = Decimal(
  private unscaled: BigInt,
  private decimalScale: Int,
)

type MantissaParse = MantissaParse(
  digitsReversed: List<Int>,
  digitCount: Int,
  fracDigits: Int,
  sawDot: Bool,
  nextIndex: Int,
)

export let zero: Decimal = Decimal(unscaled: bigint.zero, decimalScale: 0)
export let one: Decimal = Decimal(unscaled: bigint.one, decimalScale: 0)

export function fromInt(of: Int): Decimal {
  return Decimal(unscaled: bigint.fromInt(of: of), decimalScale: 0)
}

export function fromBigInt(
  coefficient: BigInt,
  scale: Int,
): Result<Decimal, DecimalError> {
  if (scale < minAllowedScale || scale > maxAllowedScale) {
    return Err(ScaleOutOfRange)
  }
  return Ok(Decimal(unscaled: coefficient, decimalScale: scale))
}

export function fromString(of: String): Result<Decimal, DecimalError> {
  let encoded = bytes.fromUtf8(of: of)
  let length = bytes.length(of: encoded)
  if (length == 0) {
    return Err(InvalidDecimal)
  }
  let first = readByteUnchecked(encoded: encoded, at: 0)
  let negative = first == 45
  let start = (first == 45 || first == 43) ? 1 : 0
  if (start >= length) {
    return Err(InvalidDecimal)
  }
  let mantissa = try parseMantissa(
    encoded: encoded,
    at: start,
    end: length,
    digitsReversed: [],
    digitCount: 0,
    fracDigits: 0,
    sawDot: false,
  )
  if (mantissa.digitCount == 0) {
    return Err(InvalidDecimal)
  }
  let exponent = if (mantissa.nextIndex < length) {
    produce try parseExponent(
      encoded: encoded,
      at: mantissa.nextIndex,
      end: length,
    )
  } else {
    produce 0
  }
  let rawScale = try checkedScaleSub(
    left: mantissa.fracDigits,
    right: exponent,
  )
  if (rawScale < minAllowedScale || rawScale > maxAllowedScale) {
    return Err(ScaleOutOfRange)
  }
  let digitBytes = list.reverse(of: mantissa.digitsReversed)
  let digitText = asciiBytesToString(codes: digitBytes)
  let mag = try parseBigIntDigits(text: digitText)
  return match bigint.isZero(of: mag) {
    ZeroValue => {
      let zeroScale = (rawScale >= 0 && rawScale <= maxPlainZeros)
        ? rawScale
        : 0
      produce Ok(Decimal(unscaled: bigint.zero, decimalScale: zeroScale))
    },
    NonZeroValue => {
      let signedCoeff = negative ? bigint.neg(of: mag) : mag
      produce Ok(Decimal(unscaled: signedCoeff, decimalScale: rawScale))
    },
  }
}

export function toString(of: Decimal): String {
  let negFlag = bigint.lt(left: of.unscaled, right: bigint.zero)
  let digits = bigint.toString(of: bigint.abs(of: of.unscaled))
  let body = if (of.decimalScale == 0) {
    produce digits
  } else if (of.decimalScale < 0) {
    produce match bigint.isZero(of: of.unscaled) {
      ZeroValue => "0",
      NonZeroValue => {
        let zeros = exactSub(left: 0, right: of.decimalScale)
        produce if (zeros <= maxPlainZeros) {
          produce string.concat(left: digits, right: repeatZero(count: zeros))
        } else {
          produce string.concat(
            left: digits,
            right: string.concat(left: "e+", right: intToDecimalText(value: zeros)),
          )
        }
      },
    }
  } else {
    let len = string.length(of: digits)
    produce if (len <= of.decimalScale) {
      let pad = exactSub(left: of.decimalScale, right: len)
      produce if (pad <= maxPlainZeros) {
        produce string.concat(
          left: "0.",
          right: string.concat(left: repeatZero(count: pad), right: digits),
        )
      } else {
        produce match bigint.isZero(of: of.unscaled) {
          ZeroValue => "0",
          NonZeroValue => string.concat(
            left: digits,
            right: string.concat(
              left: "e-",
              right: intToDecimalText(value: of.decimalScale),
            ),
          ),
        }
      }
    } else {
      let splitAt = exactSub(left: len, right: of.decimalScale)
      let intPart = string.slice(of: digits, from: 0, to: splitAt)
      let fracPart = string.slice(of: digits, from: splitAt, to: len)
      produce string.concat(
        left: intPart,
        right: string.concat(left: ".", right: fracPart),
      )
    }
  }
  return negFlag ? string.concat(left: "-", right: body) : body
}

export function isZero(of: Decimal): Magnitude {
  return bigint.isZero(of: of.unscaled)
}

export function isNegative(of: Decimal): Polarity {
  return bigint.isNegative(of: of.unscaled)
}

export function sign(of: Decimal): Sign {
  return bigint.sign(of: of.unscaled)
}

export function scale(of: Decimal): Int {
  return of.decimalScale
}

export function coefficient(of: Decimal): BigInt {
  return of.unscaled
}

export function neg(of: Decimal): Decimal {
  return Decimal(
    unscaled: bigint.neg(of: of.unscaled),
    decimalScale: of.decimalScale,
  )
}

export function abs(of: Decimal): Decimal {
  return Decimal(
    unscaled: bigint.abs(of: of.unscaled),
    decimalScale: of.decimalScale,
  )
}

export function add(left: Decimal, right: Decimal): Result<Decimal, DecimalError> {
  if (left.decimalScale == right.decimalScale) {
    return Ok(Decimal(
      unscaled: bigint.add(left: left.unscaled, right: right.unscaled),
      decimalScale: left.decimalScale,
    ))
  }
  let leftZero = match bigint.isZero(of: left.unscaled) {
    ZeroValue => true,
    NonZeroValue => false,
  }
  let rightZero = match bigint.isZero(of: right.unscaled) {
    ZeroValue => true,
    NonZeroValue => false,
  }
  if (leftZero && left.decimalScale <= right.decimalScale) {
    return Ok(right)
  }
  if (rightZero && right.decimalScale <= left.decimalScale) {
    return Ok(left)
  }
  if (left.decimalScale > right.decimalScale) {
    let diff = try checkedScaleSub(
      left: left.decimalScale,
      right: right.decimalScale,
    )
    if (diff > maxPow10Shift) {
      return Err(ScaleOutOfRange)
    }
    let scaledRight = bigint.mul(left: right.unscaled, right: pow10(n: diff))
    return Ok(Decimal(
      unscaled: bigint.add(left: left.unscaled, right: scaledRight),
      decimalScale: left.decimalScale,
    ))
  }
  let diff = try checkedScaleSub(
    left: right.decimalScale,
    right: left.decimalScale,
  )
  if (diff > maxPow10Shift) {
    return Err(ScaleOutOfRange)
  }
  let scaledLeft = bigint.mul(left: left.unscaled, right: pow10(n: diff))
  return Ok(Decimal(
    unscaled: bigint.add(left: scaledLeft, right: right.unscaled),
    decimalScale: right.decimalScale,
  ))
}

export function sub(left: Decimal, right: Decimal): Result<Decimal, DecimalError> {
  return add(left: left, right: neg(of: right))
}

export function mul(left: Decimal, right: Decimal): Result<Decimal, DecimalError> {
  let nextScale = try checkedScaleAdd(
    left: left.decimalScale,
    right: right.decimalScale,
  )
  if (nextScale < minAllowedScale || nextScale > maxAllowedScale) {
    return Err(ScaleOutOfRange)
  }
  return Ok(Decimal(
    unscaled: bigint.mul(left: left.unscaled, right: right.unscaled),
    decimalScale: nextScale,
  ))
}

export function divRounded(
  left: Decimal,
  right: Decimal,
  scale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  if (scale < minAllowedScale || scale > maxAllowedScale) {
    return Err(ScaleOutOfRange)
  }
  return match bigint.isZero(of: right.unscaled) {
    ZeroValue => Err(DivideByZero),
    NonZeroValue => match bigint.isZero(of: left.unscaled) {
      ZeroValue => Ok(Decimal(unscaled: bigint.zero, decimalScale: scale)),
      NonZeroValue => divRoundedNonZero(
        left: left,
        right: right,
        scale: scale,
        mode: mode,
      ),
    },
  }
}

export function round(
  of: Decimal,
  scale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  if (scale < minAllowedScale || scale > maxAllowedScale) {
    return Err(ScaleOutOfRange)
  }
  if (of.decimalScale <= scale) {
    return Ok(of)
  }
  return match bigint.isZero(of: of.unscaled) {
    ZeroValue => Ok(Decimal(unscaled: bigint.zero, decimalScale: scale)),
    NonZeroValue => roundNonZeroDown(of: of, scale: scale, mode: mode),
  }
}

export function rescale(
  of: Decimal,
  scale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  if (scale < minAllowedScale || scale > maxAllowedScale) {
    return Err(ScaleOutOfRange)
  }
  if (scale == of.decimalScale) {
    return Ok(of)
  }
  return match bigint.isZero(of: of.unscaled) {
    ZeroValue => Ok(Decimal(unscaled: bigint.zero, decimalScale: scale)),
    NonZeroValue => if (scale > of.decimalScale) {
      let grow = exactSub(left: scale, right: of.decimalScale)
      produce if (grow > maxPow10Shift) {
        produce Err(ScaleOutOfRange)
      } else {
        produce Ok(Decimal(
          unscaled: bigint.mul(left: of.unscaled, right: pow10(n: grow)),
          decimalScale: scale,
        ))
      }
    } else {
      produce roundNonZeroDown(of: of, scale: scale, mode: mode)
    },
  }
}

export function normalize(of: Decimal): Decimal {
  return match bigint.isZero(of: of.unscaled) {
    ZeroValue => zero,
    NonZeroValue => if (of.decimalScale <= 0) {
      produce of
    } else {
      produce stripTrailingZeros(
        unscaled: of.unscaled,
        currentScale: of.decimalScale,
      )
    },
  }
}

export function compare(left: Decimal, right: Decimal): Ordering {
  let lSign = bigint.sign(of: left.unscaled)
  let rSign = bigint.sign(of: right.unscaled)
  return match lSign {
    Negative => match rSign {
      Negative => flipOrdering(ord: comparePosMag(left: left, right: right)),
      _ => Less,
    },
    Zero => match rSign {
      Negative => Greater,
      Zero => Equal,
      Positive => Less,
    },
    Positive => match rSign {
      Positive => comparePosMag(left: left, right: right),
      _ => Greater,
    },
  }
}

export function eq(left: Decimal, right: Decimal): Bool {
  return match compare(left: left, right: right) {
    Equal => true,
    _ => false,
  }
}

export function lt(left: Decimal, right: Decimal): Bool {
  return match compare(left: left, right: right) {
    Less => true,
    _ => false,
  }
}

export function le(left: Decimal, right: Decimal): Bool {
  return match compare(left: left, right: right) {
    Greater => false,
    _ => true,
  }
}

export function gt(left: Decimal, right: Decimal): Bool {
  return match compare(left: left, right: right) {
    Greater => true,
    _ => false,
  }
}

export function ge(left: Decimal, right: Decimal): Bool {
  return match compare(left: left, right: right) {
    Less => false,
    _ => true,
  }
}

// --- Comparison helpers (pow10-free) ---

function comparePosMag(left: Decimal, right: Decimal): Ordering {
  if (left.decimalScale == right.decimalScale) {
    return bigint.compare(
      left: bigint.abs(of: left.unscaled),
      right: bigint.abs(of: right.unscaled),
    )
  }
  let lBytes = bytes.fromUtf8(of: bigint.toString(of: bigint.abs(of: left.unscaled)))
  let rBytes = bytes.fromUtf8(of: bigint.toString(of: bigint.abs(of: right.unscaled)))
  let lLen = bytes.length(of: lBytes)
  let rLen = bytes.length(of: rBytes)
  let lOrder = exactSub(left: lLen, right: left.decimalScale)
  let rOrder = exactSub(left: rLen, right: right.decimalScale)
  if (lOrder < rOrder) {
    return Less
  }
  if (lOrder > rOrder) {
    return Greater
  }
  let maxLen = lLen >= rLen ? lLen : rLen
  return comparePaddedDigits(
    left: lBytes,
    leftLen: lLen,
    right: rBytes,
    rightLen: rLen,
    at: 0,
    end: maxLen,
  )
}

function comparePaddedDigits(
  left: Bytes,
  leftLen: Int,
  right: Bytes,
  rightLen: Int,
  at: Int,
  end: Int,
): Ordering {
  if (at >= end) {
    return Equal
  }
  let lByte = at < leftLen ? readByteUnchecked(encoded: left, at: at) : 48
  let rByte = at < rightLen ? readByteUnchecked(encoded: right, at: at) : 48
  if (lByte < rByte) {
    return Less
  }
  if (lByte > rByte) {
    return Greater
  }
  return comparePaddedDigits(
    left: left,
    leftLen: leftLen,
    right: right,
    rightLen: rightLen,
    at: exactAdd(left: at, right: 1),
    end: end,
  )
}

function flipOrdering(ord: Ordering): Ordering {
  return match ord {
    Less => Greater,
    Equal => Equal,
    Greater => Less,
  }
}

// --- Rounding & scaling helpers ---

function divRoundedNonZero(
  left: Decimal,
  right: Decimal,
  scale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  let scaleDelta = try checkedScaleSub(
    left: right.decimalScale,
    right: left.decimalScale,
  )
  let shift = try checkedScaleAdd(left: scale, right: scaleDelta)
  let leftDigits = decimalDigitCount(value: bigint.abs(of: left.unscaled))
  let rightDigits = decimalDigitCount(value: bigint.abs(of: right.unscaled))
  // |left/right| * 10^shift < 10^(leftDigits - rightDigits + 1 + shift).
  // When that upper exponent is < 0, the scaled quotient is strictly in (0, 0.1) < 0.5,
  // so exact rounding is O(1) without constructing a huge pow10 denominator.
  let upperOrder = exactAdd(
    left: exactAdd(
      left: exactSub(left: leftDigits, right: rightDigits),
      right: 1,
    ),
    right: shift,
  )
  if (upperOrder < 0) {
    let resultNeg = bigint.lt(left: left.unscaled, right: bigint.zero)
      != bigint.lt(left: right.unscaled, right: bigint.zero)
    return Ok(Decimal(
      unscaled: roundTinyNonZero(isNeg: resultNeg, mode: mode),
      decimalScale: scale,
    ))
  }
  if (shift < exactSub(left: 0, right: maxPow10Shift) || shift > maxPow10Shift) {
    return Err(ScaleOutOfRange)
  }
  let rawNum = shift >= 0
    ? bigint.mul(left: left.unscaled, right: pow10(n: shift))
    : left.unscaled
  let rawDen = shift >= 0
    ? right.unscaled
    : bigint.mul(
      left: right.unscaled,
      right: pow10(n: exactSub(left: 0, right: shift)),
    )
  let denNeg = bigint.lt(left: rawDen, right: bigint.zero)
  let num = denNeg ? bigint.neg(of: rawNum) : rawNum
  let den = denNeg ? bigint.neg(of: rawDen) : rawDen
  let rounded = divWithRounding(
    numerator: num,
    denominator: den,
    mode: mode,
  )
  return Ok(Decimal(unscaled: rounded, decimalScale: scale))
}

function roundNonZeroDown(
  of: Decimal,
  scale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  let drop = try checkedScaleSub(left: of.decimalScale, right: scale)
  let digits = decimalDigitCount(value: bigint.abs(of: of.unscaled))
  if (drop > exactAdd(left: digits, right: 1)) {
    let isNeg = bigint.lt(left: of.unscaled, right: bigint.zero)
    return Ok(Decimal(
      unscaled: roundTinyNonZero(isNeg: isNeg, mode: mode),
      decimalScale: scale,
    ))
  }
  if (drop > maxPow10Shift) {
    return Err(ScaleOutOfRange)
  }
  let rounded = divWithRounding(
    numerator: of.unscaled,
    denominator: pow10(n: drop),
    mode: mode,
  )
  return Ok(Decimal(unscaled: rounded, decimalScale: scale))
}

function roundTinyNonZero(isNeg: Bool, mode: RoundingMode): BigInt {
  return match mode {
    Floor => isNeg ? bigMinusOne : bigint.zero,
    Ceiling => isNeg ? bigint.zero : bigint.one,
    _ => bigint.zero,
  }
}

function divWithRounding(
  numerator: BigInt,
  denominator: BigInt,
  mode: RoundingMode,
): BigInt {
  let pair = match bigint.divRem(left: numerator, right: denominator) {
    Ok(value) => value,
    Err(_) => panic("decimal division denominator invariant"),
  }
  let q = pair.quotient
  let r = pair.remainder
  return match bigint.isZero(of: r) {
    ZeroValue => q,
    NonZeroValue => {
      let isNeg = bigint.lt(left: numerator, right: bigint.zero)
      let absR = bigint.abs(of: r)
      let twiceAbsR = bigint.mul(left: absR, right: bigTwo)
      let cmpHalf = bigint.compare(left: twiceAbsR, right: denominator)
      let stepAway = isNeg ? bigMinusOne : bigint.one
      produce match mode {
        Truncate => q,
        Floor => isNeg ? bigint.sub(left: q, right: bigint.one) : q,
        Ceiling => isNeg ? q : bigint.add(left: q, right: bigint.one),
        HalfUp => match cmpHalf {
          Less => q,
          _ => bigint.add(left: q, right: stepAway),
        },
        HalfDown => match cmpHalf {
          Greater => bigint.add(left: q, right: stepAway),
          _ => q,
        },
        HalfEven => match cmpHalf {
          Less => q,
          Greater => bigint.add(left: q, right: stepAway),
          Equal => {
            let oddCheck = match bigint.rem(left: q, right: bigTwo) {
              Ok(remTwo) => bigint.isZero(of: remTwo),
              Err(_) => panic("decimal parity check invariant"),
            }
            produce match oddCheck {
              ZeroValue => q,
              NonZeroValue => bigint.add(left: q, right: stepAway),
            }
          },
        },
      }
    },
  }
}

function stripTrailingZeros(unscaled: BigInt, currentScale: Int): Decimal {
  if (currentScale <= 0) {
    return Decimal(unscaled: unscaled, decimalScale: currentScale)
  }
  let pair = match bigint.divRem(left: unscaled, right: bigTen) {
    Ok(value) => value,
    Err(_) => panic("decimal normalize division invariant"),
  }
  return match bigint.isZero(of: pair.remainder) {
    ZeroValue => stripTrailingZeros(
      unscaled: pair.quotient,
      currentScale: exactSub(left: currentScale, right: 1),
    ),
    NonZeroValue => Decimal(unscaled: unscaled, decimalScale: currentScale),
  }
}

function decimalDigitCount(value: BigInt): Int {
  return string.length(of: bigint.toString(of: value))
}

function pow10(n: Int): BigInt {
  return match bigint.pow(base: bigTen, exponent: n) {
    Ok(value) => value,
    Err(_) => panic("decimal pow10 exponent invariant"),
  }
}

// --- Parsing & formatting helpers ---

function parseMantissa(
  encoded: Bytes,
  at: Int,
  end: Int,
  digitsReversed: List<Int>,
  digitCount: Int,
  fracDigits: Int,
  sawDot: Bool,
): Result<MantissaParse, DecimalError> {
  if (at == end) {
    return Ok(MantissaParse(
      digitsReversed: digitsReversed,
      digitCount: digitCount,
      fracDigits: fracDigits,
      sawDot: sawDot,
      nextIndex: at,
    ))
  }
  let code = readByteUnchecked(encoded: encoded, at: at)
  if (code >= 48 && code <= 57) {
    let nextFrac = sawDot
      ? exactAdd(left: fracDigits, right: 1)
      : fracDigits
    return parseMantissa(
      encoded: encoded,
      at: exactAdd(left: at, right: 1),
      end: end,
      digitsReversed: list.prepend(item: code, onto: digitsReversed),
      digitCount: exactAdd(left: digitCount, right: 1),
      fracDigits: nextFrac,
      sawDot: sawDot,
    )
  }
  if (code == 46) {
    if (sawDot) {
      return Err(InvalidDecimal)
    }
    return parseMantissa(
      encoded: encoded,
      at: exactAdd(left: at, right: 1),
      end: end,
      digitsReversed: digitsReversed,
      digitCount: digitCount,
      fracDigits: fracDigits,
      sawDot: true,
    )
  }
  if (code == 101 || code == 69) {
    return Ok(MantissaParse(
      digitsReversed: digitsReversed,
      digitCount: digitCount,
      fracDigits: fracDigits,
      sawDot: sawDot,
      nextIndex: at,
    ))
  }
  return Err(InvalidDecimal)
}

function parseExponent(
  encoded: Bytes,
  at: Int,
  end: Int,
): Result<Int, DecimalError> {
  let afterE = exactAdd(left: at, right: 1)
  if (afterE >= end) {
    return Err(InvalidDecimal)
  }
  let first = readByteUnchecked(encoded: encoded, at: afterE)
  let negative = first == 45
  let start = (first == 45 || first == 43)
    ? exactAdd(left: afterE, right: 1)
    : afterE
  if (start >= end) {
    return Err(InvalidDecimal)
  }
  let mag = try parseExponentDigits(
    encoded: encoded,
    at: start,
    end: end,
    acc: 0,
  )
  return Ok(negative ? exactSub(left: 0, right: mag) : mag)
}

function parseExponentDigits(
  encoded: Bytes,
  at: Int,
  end: Int,
  acc: Int,
): Result<Int, DecimalError> {
  if (at == end) {
    return Ok(acc)
  }
  let code = readByteUnchecked(encoded: encoded, at: at)
  if (code < 48 || code > 57) {
    return Err(InvalidDecimal)
  }
  let digit = exactSub(left: code, right: 48)
  if (acc > maxAllowedScale) {
    return Err(ScaleOutOfRange)
  }
  let next = exactAdd(left: exactMul(left: acc, right: 10), right: digit)
  return parseExponentDigits(
    encoded: encoded,
    at: exactAdd(left: at, right: 1),
    end: end,
    acc: next,
  )
}

function checkedScaleAdd(left: Int, right: Int): Result<Int, DecimalError> {
  return match left + right {
    Ok(value) => Ok(value),
    Err(_) => Err(ScaleOutOfRange),
  }
}

function checkedScaleSub(left: Int, right: Int): Result<Int, DecimalError> {
  return match left - right {
    Ok(value) => Ok(value),
    Err(_) => Err(ScaleOutOfRange),
  }
}

function parseBigIntDigits(text: String): Result<BigInt, DecimalError> {
  return match bigint.fromString(of: text) {
    Ok(value) => Ok(value),
    Err(_) => Err(InvalidDecimal),
  }
}

function intToDecimalText(value: Int): String {
  return bigint.toString(of: bigint.fromInt(of: value))
}

function repeatZero(count: Int): String {
  return asciiBytesToString(codes: repeatZeroBytes(count: count, acc: []))
}

function repeatZeroBytes(count: Int, acc: List<Int>): List<Int> {
  if (count <= 0) {
    return acc
  }
  return repeatZeroBytes(
    count: exactSub(left: count, right: 1),
    acc: list.prepend(item: 48, onto: acc),
  )
}

function asciiBytesToString(codes: List<Int>): String {
  return match bytes.toUtf8(of: bytes.fromIntList(of: codes)) {
    Some(text) => text,
    None => panic("decimal ASCII formatting invariant"),
  }
}

function readByteUnchecked(encoded: Bytes, at: Int): Int {
  return match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("decimal byte index invariant"),
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("decimal integer addition invariant"),
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("decimal integer subtraction invariant"),
  }
}

function exactMul(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("decimal integer multiplication invariant"),
  }
}
