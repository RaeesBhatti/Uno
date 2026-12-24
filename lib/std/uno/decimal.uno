// uno:decimal — exact arbitrary-precision base-10 financial decimals.
// Uses unboxed Int coefficients for |coeff| <= 10^15 - 1 (exact across POSIX
// and Web) and promotes automatically to uno:bigint beyond that ceiling.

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
  NegativeValue,
  NonNegativeValue,
} from "uno:bigint"
import "uno:bigint" as bigint
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string

let bigTwo: BigInt = bigint.fromInt(of: 2)
let bigTen: BigInt = bigint.fromInt(of: 10)
let bigMinusOne: BigInt = bigint.neg(of: bigint.one)

let maxAllowedScale: Int = 100000
let maxPow10Shift: Int = 4000
let maxPlainZeros: Int = 64

// Exact 15-digit safe-integer ceiling: 10^15 - 1 < 2^53 - 1.
// Guarantees a + b, a - b, -a, 2 * |r|, and pow10Int(0..15) never overflow
// IEEE-754 safe integers on Web or i64 on POSIX, and keeps SmallDecimal
// representation strictly canonical.
let maxSmallCoeff: Int = 999999999999999
let maxSmallPow10: Int = 15

let minAllowedScale: Int = -100000
let minPow10Shift: Int = -4000
let minSmallCoeff: Int = -999999999999999
let minSmallPow10: Int = -15
let smallMinusOne: Int = -1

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

/// Exact base-10 decimal (`value = coeff * 10^(-decScale)`).
export type Decimal =
  | SmallDecimal(private coeff: Int, private decScale: Int)
  | BigDecimal(private coeff: BigInt, private decScale: Int)

type SmallMantissaResult =
  | SmallMantissa(
    acc: Int,
    sigDigits: Int,
    digitCount: Int,
    fracDigits: Int,
    nextIndex: Int,
  )
  | NeedBigMantissa

type DecimalPoint =
  | PointSeen
  | PointNotSeen

type MantissaParse = MantissaParse(
  digitsReversed: List<Int>,
  digitCount: Int,
  fracDigits: Int,
  sawDot: DecimalPoint,
  nextIndex: Int,
)

export let zero: Decimal = SmallDecimal(coeff: 0, decScale: 0)
export let one: Decimal = SmallDecimal(coeff: 1, decScale: 0)

export function fromInt(of: Int): Decimal {
  if (of >= minSmallCoeff && of <= maxSmallCoeff) {
    return SmallDecimal(coeff: of, decScale: 0)
  }
  return BigDecimal(coeff: bigint.fromInt(of: of), decScale: 0)
}

export function fromBigInt(
  coefficient: BigInt,
  scale: Int,
): Result<Decimal, DecimalError> {
  if (scale < minAllowedScale || scale > maxAllowedScale) {
    return Err(ScaleOutOfRange)
  }
  return Ok(fromBigParts(coeff: coefficient, decScale: scale))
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
  let fast = try parseMantissaSmall(
    encoded: encoded,
    at: start,
    end: length,
    acc: 0,
    sigDigits: 0,
    digitCount: 0,
    fracDigits: 0,
    sawDot: PointNotSeen,
  )
  return match fast {
    NeedBigMantissa => fromStringBig(
      encoded: encoded,
      start: start,
      length: length,
      negative: negative ? NegativeValue : NonNegativeValue,
    ),
    SmallMantissa(acc, sigDigits, digitCount, fracDigits, nextIndex) => {
      if (digitCount == 0) {
        produce Err(InvalidDecimal)
      } else {
        let exponent = if (nextIndex < length) {
          produce try parseExponent(
            encoded: encoded,
            at: nextIndex,
            end: length,
          )
        } else {
          produce 0
        }
        let rawScale = try checkedScaleSub(
          left: fracDigits,
          right: exponent,
        )
        produce if (rawScale < minAllowedScale || rawScale > maxAllowedScale) {
          produce Err(ScaleOutOfRange)
        } else if (sigDigits == 0) {
          let zeroScale = (rawScale >= 0 && rawScale <= maxPlainZeros)
            ? rawScale
            : 0
          produce Ok(SmallDecimal(coeff: 0, decScale: zeroScale))
        } else {
          let signedCoeff = negative
            ? (match 0 - acc {
              Ok(v) => v,
              Err(_) => panic("decimal parse negation invariant"),
            })
            : acc
          produce Ok(SmallDecimal(coeff: signedCoeff, decScale: rawScale))
        }
      }
    },
  }
}

export function toString(of: Decimal): String {
  return match of {
    SmallDecimal(coeff, decScale) => {
      let negative = coeff < 0
      let absCoeff = negative
        ? (match 0 - coeff {
          Ok(v) => v,
          Err(_) => panic("decimal toString abs invariant"),
        })
        : coeff
      produce formatDecimalParts(
        polarity: negative ? NegativeValue : NonNegativeValue,
        magnitude: coeff == 0 ? ZeroValue : NonZeroValue,
        digits: int.toString(of: absCoeff),
        decScale: decScale,
      )
    },
    BigDecimal(coeff, decScale) => {
      produce formatDecimalParts(
        polarity: bigint.isNegative(of: coeff),
        magnitude: bigint.isZero(of: coeff),
        digits: bigint.toString(of: bigint.abs(of: coeff)),
        decScale: decScale,
      )
    },
  }
}

export function isZero(of: Decimal): Magnitude {
  return match of {
    SmallDecimal(coeff, _) => coeff == 0 ? ZeroValue : NonZeroValue,
    BigDecimal(coeff, _) => bigint.isZero(of: coeff),
  }
}

export function isNegative(of: Decimal): Polarity {
  return match of {
    SmallDecimal(coeff, _) => coeff < 0 ? NegativeValue : NonNegativeValue,
    BigDecimal(coeff, _) => bigint.isNegative(of: coeff),
  }
}

export function sign(of: Decimal): Sign {
  return match of {
    SmallDecimal(coeff, _) => if (coeff < 0) {
      produce Negative
    } else if (coeff == 0) {
      produce Zero
    } else {
      produce Positive
    },
    BigDecimal(coeff, _) => bigint.sign(of: coeff),
  }
}

export function scale(of: Decimal): Int {
  return match of {
    SmallDecimal(_, decScale) => decScale,
    BigDecimal(_, decScale) => decScale,
  }
}

export function coefficient(of: Decimal): BigInt {
  return match of {
    SmallDecimal(coeff, _) => bigint.fromInt(of: coeff),
    BigDecimal(coeff, _) => coeff,
  }
}

export function neg(of: Decimal): Decimal {
  return match of {
    SmallDecimal(coeff, decScale) => SmallDecimal(
      coeff: match int.sub(left: 0, right: coeff) {
        Ok(v) => v,
        Err(_) => panic("decimal small neg invariant"),
      },
      decScale: decScale,
    ),
    BigDecimal(coeff, decScale) => BigDecimal(
      coeff: bigint.neg(of: coeff),
      decScale: decScale,
    ),
  }
}

export function abs(of: Decimal): Decimal {
  return match of {
    SmallDecimal(coeff, decScale) => coeff < 0
      ? SmallDecimal(
        coeff: match 0 - coeff {
          Ok(v) => v,
          Err(_) => panic("decimal small abs invariant"),
        },
        decScale: decScale,
      )
      : of,
    BigDecimal(coeff, decScale) => BigDecimal(
      coeff: bigint.abs(of: coeff),
      decScale: decScale,
    ),
  }
}

export function add(left: Decimal, right: Decimal): Result<Decimal, DecimalError> {
  return match left {
    SmallDecimal(lc, ls) => match right {
      SmallDecimal(rc, rs) => if (ls == rs) {
        let sum = match lc + rc {
          Ok(v) => v,
          Err(_) => panic("decimal small add invariant"),
        }
        produce (sum >= -999999999999999 && sum <= 999999999999999)
          ? Ok(SmallDecimal(coeff: sum, decScale: ls))
          : Ok(BigDecimal(coeff: bigint.fromInt(of: sum), decScale: ls))
      } else {
        produce addSmallDiffScale(
          left: left,
          lc: lc,
          ls: ls,
          right: right,
          rc: rc,
          rs: rs,
        )
      },
      BigDecimal(rc, rs) => (lc == 0 && ls <= rs)
        ? Ok(right)
        : addBig(
          left: left,
          leftCoeff: bigint.fromInt(of: lc),
          leftScale: ls,
          right: right,
          rightCoeff: rc,
          rightScale: rs,
        ),
    },
    BigDecimal(lc, ls) => match right {
      SmallDecimal(rc, rs) => (rc == 0 && rs <= ls)
        ? Ok(left)
        : addBig(
          left: left,
          leftCoeff: lc,
          leftScale: ls,
          right: right,
          rightCoeff: bigint.fromInt(of: rc),
          rightScale: rs,
        ),
      BigDecimal(rc, rs) => addBig(
        left: left,
        leftCoeff: lc,
        leftScale: ls,
        right: right,
        rightCoeff: rc,
        rightScale: rs,
      ),
    },
  }
}

export function sub(left: Decimal, right: Decimal): Result<Decimal, DecimalError> {
  return match left {
    SmallDecimal(lc, ls) => match right {
      SmallDecimal(rc, rs) => if (ls == rs) {
        let diff = match lc - rc {
          Ok(v) => v,
          Err(_) => panic("decimal small sub invariant"),
        }
        produce (diff >= -999999999999999 && diff <= 999999999999999)
          ? Ok(SmallDecimal(coeff: diff, decScale: ls))
          : Ok(BigDecimal(coeff: bigint.fromInt(of: diff), decScale: ls))
      } else {
        let negRc = match 0 - rc {
          Ok(v) => v,
          Err(_) => panic("decimal small sub neg invariant"),
        }
        produce addSmallDiffScale(
          left: left,
          lc: lc,
          ls: ls,
          right: SmallDecimal(coeff: negRc, decScale: rs),
          rc: negRc,
          rs: rs,
        )
      },
      BigDecimal(_, _) => add(left: left, right: neg(of: right)),
    },
    BigDecimal(_, _) => add(left: left, right: neg(of: right)),
  }
}

export function mul(left: Decimal, right: Decimal): Result<Decimal, DecimalError> {
  return match left {
    SmallDecimal(lc, ls) => match right {
      SmallDecimal(rc, rs) => match ls + rs {
        Err(_) => Err(ScaleOutOfRange),
        Ok(nextScale) => if (nextScale < -100000 || nextScale > 100000) {
          produce Err(ScaleOutOfRange)
        } else {
          produce match lc * rc {
            Ok(prod) => (prod >= -999999999999999 && prod <= 999999999999999)
              ? Ok(SmallDecimal(coeff: prod, decScale: nextScale))
              : Ok(BigDecimal(
                coeff: bigint.mul(
                  left: bigint.fromInt(of: lc),
                  right: bigint.fromInt(of: rc),
                ),
                decScale: nextScale,
              )),
            Err(_) => Ok(BigDecimal(
              coeff: bigint.mul(
                left: bigint.fromInt(of: lc),
                right: bigint.fromInt(of: rc),
              ),
              decScale: nextScale,
            )),
          }
        },
      },
      BigDecimal(rc, rs) => mulBig(
        leftCoeff: bigint.fromInt(of: lc),
        leftScale: ls,
        rightCoeff: rc,
        rightScale: rs,
      ),
    },
    BigDecimal(lc, ls) => match right {
      SmallDecimal(rc, rs) => mulBig(
        leftCoeff: lc,
        leftScale: ls,
        rightCoeff: bigint.fromInt(of: rc),
        rightScale: rs,
      ),
      BigDecimal(rc, rs) => mulBig(
        leftCoeff: lc,
        leftScale: ls,
        rightCoeff: rc,
        rightScale: rs,
      ),
    },
  }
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
  return match right {
    SmallDecimal(rc, rs) => if (rc == 0) {
      produce Err(DivideByZero)
    } else {
      produce match left {
        SmallDecimal(lc, ls) => lc == 0
          ? Ok(SmallDecimal(coeff: 0, decScale: scale))
          : divRoundedSmallNonZero(
            lc: lc,
            ls: ls,
            rc: rc,
            rs: rs,
            scale: scale,
            mode: mode,
          ),
        BigDecimal(lc, ls) => match bigint.isZero(of: lc) {
          ZeroValue => Ok(SmallDecimal(coeff: 0, decScale: scale)),
          NonZeroValue => divRoundedBigNonZero(
            leftCoeff: lc,
            leftScale: ls,
            rightCoeff: bigint.fromInt(of: rc),
            rightScale: rs,
            scale: scale,
            mode: mode,
          ),
        },
      }
    },
    BigDecimal(rc, rs) => match bigint.isZero(of: rc) {
      ZeroValue => Err(DivideByZero),
      NonZeroValue => match left {
        SmallDecimal(lc, ls) => lc == 0
          ? Ok(SmallDecimal(coeff: 0, decScale: scale))
          : divRoundedBigNonZero(
            leftCoeff: bigint.fromInt(of: lc),
            leftScale: ls,
            rightCoeff: rc,
            rightScale: rs,
            scale: scale,
            mode: mode,
          ),
        BigDecimal(lc, ls) => match bigint.isZero(of: lc) {
          ZeroValue => Ok(SmallDecimal(coeff: 0, decScale: scale)),
          NonZeroValue => divRoundedBigNonZero(
            leftCoeff: lc,
            leftScale: ls,
            rightCoeff: rc,
            rightScale: rs,
            scale: scale,
            mode: mode,
          ),
        },
      },
    },
  }
}

export function round(
  of: Decimal,
  scale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  if (scale < -100000 || scale > 100000) {
    return Err(ScaleOutOfRange)
  }
  return match of {
    SmallDecimal(coeff, decScale) => if (decScale <= scale) {
      produce Ok(of)
    } else if (coeff == 0) {
      produce Ok(SmallDecimal(coeff: 0, decScale: scale))
    } else {
      produce match decScale - scale {
        Err(_) => Err(ScaleOutOfRange),
        Ok(drop) => if (drop > 15) {
          produce Ok(SmallDecimal(
            coeff: roundTinyNonZeroSmall(isNeg: coeff < 0 ? NegativeValue : NonNegativeValue, mode: mode),
            decScale: scale,
          ))
        } else {
          let den = pow10Int(n: drop)
          let rounded = divWithRoundingSmall(
            numerator: coeff,
            denominator: den,
            mode: mode,
          )
          produce Ok(SmallDecimal(coeff: rounded, decScale: scale))
        },
      }
    },
    BigDecimal(coeff, decScale) => if (decScale <= scale) {
      produce Ok(of)
    } else {
      produce match bigint.isZero(of: coeff) {
        ZeroValue => Ok(SmallDecimal(coeff: 0, decScale: scale)),
        NonZeroValue => roundBigNonZeroDown(
          coeff: coeff,
          currentScale: decScale,
          targetScale: scale,
          mode: mode,
        ),
      }
    },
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
  return match of {
    SmallDecimal(coeff, decScale) => if (scale == decScale) {
      produce Ok(of)
    } else if (coeff == 0) {
      produce Ok(SmallDecimal(coeff: 0, decScale: scale))
    } else if (scale > decScale) {
      produce match scale - decScale {
        Err(_) => Err(ScaleOutOfRange),
        Ok(grow) => if (grow > maxPow10Shift) {
          produce Err(ScaleOutOfRange)
        } else if (grow <= maxSmallPow10) {
          produce match coeff * pow10Int(n: grow) {
            Ok(scaled) => (scaled >= minSmallCoeff && scaled <= maxSmallCoeff)
              ? Ok(SmallDecimal(coeff: scaled, decScale: scale))
              : Ok(BigDecimal(
                coeff: bigint.mul(
                  left: bigint.fromInt(of: coeff),
                  right: pow10(n: grow),
                ),
                decScale: scale,
              )),
            Err(_) => Ok(BigDecimal(
              coeff: bigint.mul(
                left: bigint.fromInt(of: coeff),
                right: pow10(n: grow),
              ),
              decScale: scale,
            )),
          }
        } else {
          produce Ok(BigDecimal(
            coeff: bigint.mul(
              left: bigint.fromInt(of: coeff),
              right: pow10(n: grow),
            ),
            decScale: scale,
          ))
        },
      }
    } else {
      produce roundSmallNonZeroDown(
        coeff: coeff,
        currentScale: decScale,
        targetScale: scale,
        mode: mode,
      )
    },
    BigDecimal(coeff, decScale) => if (scale == decScale) {
      produce Ok(of)
    } else {
      produce match bigint.isZero(of: coeff) {
        ZeroValue => Ok(SmallDecimal(coeff: 0, decScale: scale)),
        NonZeroValue => if (scale > decScale) {
          let grow = exactSub(left: scale, right: decScale)
          produce if (grow > maxPow10Shift) {
            produce Err(ScaleOutOfRange)
          } else {
            produce Ok(BigDecimal(
              coeff: bigint.mul(left: coeff, right: pow10(n: grow)),
              decScale: scale,
            ))
          }
        } else {
          produce roundBigNonZeroDown(
            coeff: coeff,
            currentScale: decScale,
            targetScale: scale,
            mode: mode,
          )
        },
      }
    },
  }
}

export function normalize(of: Decimal): Decimal {
  return match of {
    SmallDecimal(coeff, decScale) => if (coeff == 0) {
      produce zero
    } else if (decScale <= 0) {
      produce of
    } else {
      produce stripTrailingZerosSmall(coeff: coeff, currentScale: decScale)
    },
    BigDecimal(coeff, decScale) => match bigint.isZero(of: coeff) {
      ZeroValue => zero,
      NonZeroValue => if (decScale <= 0) {
        produce of
      } else {
        produce stripTrailingZerosBig(unscaled: coeff, currentScale: decScale)
      },
    },
  }
}

export function compare(left: Decimal, right: Decimal): Ordering {
  return match left {
    SmallDecimal(lc, ls) => match right {
      SmallDecimal(rc, rs) => compareSmall(lc: lc, ls: ls, rc: rc, rs: rs),
      BigDecimal(rc, _) => compareMixedOrBig(
        leftSign: signSmall(coeff: lc),
        rightSign: bigint.sign(of: rc),
        left: left,
        right: right,
      ),
    },
    BigDecimal(lc, _) => match right {
      SmallDecimal(rc, _) => compareMixedOrBig(
        leftSign: bigint.sign(of: lc),
        rightSign: signSmall(coeff: rc),
        left: left,
        right: right,
      ),
      BigDecimal(rc, _) => compareMixedOrBig(
        leftSign: bigint.sign(of: lc),
        rightSign: bigint.sign(of: rc),
        left: left,
        right: right,
      ),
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

function fromBigParts(coeff: BigInt, decScale: Int): Decimal {
  return match bigint.toInt(of: coeff) {
    Ok(v) => (v >= minSmallCoeff && v <= maxSmallCoeff)
      ? SmallDecimal(coeff: v, decScale: decScale)
      : BigDecimal(coeff: coeff, decScale: decScale),
    Err(_) => BigDecimal(coeff: coeff, decScale: decScale),
  }
}

function addSmallDiffScale(
  left: Decimal,
  lc: Int,
  ls: Int,
  right: Decimal,
  rc: Int,
  rs: Int,
): Result<Decimal, DecimalError> {
  if (lc == 0 && ls <= rs) {
    return Ok(right)
  }
  if (rc == 0 && rs <= ls) {
    return Ok(left)
  }
  if (ls > rs) {
    return match ls - rs {
      Err(_) => Err(ScaleOutOfRange),
      Ok(diff) => if (diff > 4000) {
        produce Err(ScaleOutOfRange)
      } else if (diff <= 15) {
        let factor = pow10Int(n: diff)
        produce match rc * factor {
          Ok(scaledRight) => if (scaledRight >= -999999999999999 && scaledRight <= 999999999999999) {
            let sum = match lc + scaledRight {
              Ok(v) => v,
              Err(_) => panic("decimal small aligned add invariant"),
            }
            produce (sum >= -999999999999999 && sum <= 999999999999999)
              ? Ok(SmallDecimal(coeff: sum, decScale: ls))
              : Ok(BigDecimal(coeff: bigint.fromInt(of: sum), decScale: ls))
          } else {
            produce addBig(
              left: left,
              leftCoeff: bigint.fromInt(of: lc),
              leftScale: ls,
              right: right,
              rightCoeff: bigint.fromInt(of: rc),
              rightScale: rs,
            )
          },
          Err(_) => addBig(
            left: left,
            leftCoeff: bigint.fromInt(of: lc),
            leftScale: ls,
            right: right,
            rightCoeff: bigint.fromInt(of: rc),
            rightScale: rs,
          ),
        }
      } else {
        produce addBig(
          left: left,
          leftCoeff: bigint.fromInt(of: lc),
          leftScale: ls,
          right: right,
          rightCoeff: bigint.fromInt(of: rc),
          rightScale: rs,
        )
      },
    }
  }
  return match rs - ls {
    Err(_) => Err(ScaleOutOfRange),
    Ok(diff) => if (diff > 4000) {
      produce Err(ScaleOutOfRange)
    } else if (diff <= 15) {
      let factor = pow10Int(n: diff)
      produce match lc * factor {
        Ok(scaledLeft) => if (scaledLeft >= -999999999999999 && scaledLeft <= 999999999999999) {
          let sum = match scaledLeft + rc {
            Ok(v) => v,
            Err(_) => panic("decimal small aligned add invariant"),
          }
          produce (sum >= -999999999999999 && sum <= 999999999999999)
            ? Ok(SmallDecimal(coeff: sum, decScale: rs))
            : Ok(BigDecimal(coeff: bigint.fromInt(of: sum), decScale: rs))
        } else {
          produce addBig(
            left: left,
            leftCoeff: bigint.fromInt(of: lc),
            leftScale: ls,
            right: right,
            rightCoeff: bigint.fromInt(of: rc),
            rightScale: rs,
          )
        },
        Err(_) => addBig(
          left: left,
          leftCoeff: bigint.fromInt(of: lc),
          leftScale: ls,
          right: right,
          rightCoeff: bigint.fromInt(of: rc),
          rightScale: rs,
        ),
      }
    } else {
      produce addBig(
        left: left,
        leftCoeff: bigint.fromInt(of: lc),
        leftScale: ls,
        right: right,
        rightCoeff: bigint.fromInt(of: rc),
        rightScale: rs,
      )
    },
  }
}

function addBig(
  left: Decimal,
  leftCoeff: BigInt,
  leftScale: Int,
  right: Decimal,
  rightCoeff: BigInt,
  rightScale: Int,
): Result<Decimal, DecimalError> {
  if (leftScale == rightScale) {
    return Ok(fromBigParts(
      coeff: bigint.add(left: leftCoeff, right: rightCoeff),
      decScale: leftScale,
    ))
  }
  let leftZero = match bigint.isZero(of: leftCoeff) {
    ZeroValue => true,
    NonZeroValue => false,
  }
  let rightZero = match bigint.isZero(of: rightCoeff) {
    ZeroValue => true,
    NonZeroValue => false,
  }
  if (leftZero && leftScale <= rightScale) {
    return Ok(right)
  }
  if (rightZero && rightScale <= leftScale) {
    return Ok(left)
  }
  if (leftScale > rightScale) {
    let diff = try checkedScaleSub(left: leftScale, right: rightScale)
    if (diff > maxPow10Shift) {
      return Err(ScaleOutOfRange)
    }
    let scaledRight = bigint.mul(left: rightCoeff, right: pow10(n: diff))
    return Ok(fromBigParts(
      coeff: bigint.add(left: leftCoeff, right: scaledRight),
      decScale: leftScale,
    ))
  }
  let diff = try checkedScaleSub(left: rightScale, right: leftScale)
  if (diff > maxPow10Shift) {
    return Err(ScaleOutOfRange)
  }
  let scaledLeft = bigint.mul(left: leftCoeff, right: pow10(n: diff))
  return Ok(fromBigParts(
    coeff: bigint.add(left: scaledLeft, right: rightCoeff),
    decScale: rightScale,
  ))
}

function mulBig(
  leftCoeff: BigInt,
  leftScale: Int,
  rightCoeff: BigInt,
  rightScale: Int,
): Result<Decimal, DecimalError> {
  let nextScale = try checkedScaleAdd(left: leftScale, right: rightScale)
  if (nextScale < minAllowedScale || nextScale > maxAllowedScale) {
    return Err(ScaleOutOfRange)
  }
  return Ok(fromBigParts(
    coeff: bigint.mul(left: leftCoeff, right: rightCoeff),
    decScale: nextScale,
  ))
}

function roundSmallNonZeroDown(
  coeff: Int,
  currentScale: Int,
  targetScale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  return match currentScale - targetScale {
    Err(_) => Err(ScaleOutOfRange),
    Ok(drop) => if (drop > 15) {
      produce Ok(SmallDecimal(
        coeff: roundTinyNonZeroSmall(isNeg: coeff < 0 ? NegativeValue : NonNegativeValue, mode: mode),
        decScale: targetScale,
      ))
    } else {
      let den = pow10Int(n: drop)
      let rounded = divWithRoundingSmall(
        numerator: coeff,
        denominator: den,
        mode: mode,
      )
      produce Ok(SmallDecimal(coeff: rounded, decScale: targetScale))
    },
  }
}

function divRoundedSmallNonZero(
  lc: Int,
  ls: Int,
  rc: Int,
  rs: Int,
  scale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  let scaleDelta = try checkedScaleSub(left: rs, right: ls)
  let shift = try checkedScaleAdd(left: scale, right: scaleDelta)
  let absL = lc < 0
    ? (match 0 - lc {
      Ok(v) => v,
      Err(_) => panic("decimal div absL invariant"),
    })
    : lc
  let absR = rc < 0
    ? (match 0 - rc {
      Ok(v) => v,
      Err(_) => panic("decimal div absR invariant"),
    })
    : rc
  let leftDigits = smallDigitCount(absVal: absL)
  let rightDigits = smallDigitCount(absVal: absR)
  let digitDelta = match leftDigits - rightDigits {
    Ok(v) => v,
    Err(_) => panic("decimal div digitDelta invariant"),
  }
  let orderPlus1 = match digitDelta + 1 {
    Ok(v) => v,
    Err(_) => panic("decimal div orderPlus1 invariant"),
  }
  let upperOrder = match orderPlus1 + shift {
    Ok(v) => v,
    Err(_) => panic("decimal div upperOrder invariant"),
  }
  if (upperOrder < 0) {
    let resultNeg = (lc < 0) != (rc < 0)
    return Ok(SmallDecimal(
      coeff: roundTinyNonZeroSmall(isNeg: resultNeg ? NegativeValue : NonNegativeValue, mode: mode),
      decScale: scale,
    ))
  }
  if (shift < minPow10Shift || shift > maxPow10Shift) {
    return Err(ScaleOutOfRange)
  }
  if (shift >= 0 && shift <= maxSmallPow10) {
    let scaledNumOpt = shift == 0
      ? Ok(lc)
      : (lc * pow10Int(n: shift))
    return match scaledNumOpt {
      Ok(scaledNum) => if (scaledNum >= minSmallCoeff && scaledNum <= maxSmallCoeff) {
        let num = rc < 0
          ? (match 0 - scaledNum {
            Ok(v) => v,
            Err(_) => panic("decimal div signNum invariant"),
          })
          : scaledNum
        let rounded = divWithRoundingSmall(
          numerator: num,
          denominator: absR,
          mode: mode,
        )
        produce Ok(SmallDecimal(coeff: rounded, decScale: scale))
      } else {
        produce divRoundedBigNonZero(
          leftCoeff: bigint.fromInt(of: lc),
          leftScale: ls,
          rightCoeff: bigint.fromInt(of: rc),
          rightScale: rs,
          scale: scale,
          mode: mode,
        )
      },
      Err(_) => divRoundedBigNonZero(
        leftCoeff: bigint.fromInt(of: lc),
        leftScale: ls,
        rightCoeff: bigint.fromInt(of: rc),
        rightScale: rs,
        scale: scale,
        mode: mode,
      ),
    }
  }
  if (shift < 0 && shift >= minSmallPow10) {
    let negShift = match 0 - shift {
      Ok(v) => v,
      Err(_) => panic("decimal div negShift invariant"),
    }
    return match absR * pow10Int(n: negShift) {
      Ok(scaledDen) => if (scaledDen <= maxSmallCoeff) {
        let num = rc < 0
          ? (match 0 - lc {
            Ok(v) => v,
            Err(_) => panic("decimal div signNum2 invariant"),
          })
          : lc
        let rounded = divWithRoundingSmall(
          numerator: num,
          denominator: scaledDen,
          mode: mode,
        )
        produce Ok(SmallDecimal(coeff: rounded, decScale: scale))
      } else {
        produce divRoundedBigNonZero(
          leftCoeff: bigint.fromInt(of: lc),
          leftScale: ls,
          rightCoeff: bigint.fromInt(of: rc),
          rightScale: rs,
          scale: scale,
          mode: mode,
        )
      },
      Err(_) => divRoundedBigNonZero(
        leftCoeff: bigint.fromInt(of: lc),
        leftScale: ls,
        rightCoeff: bigint.fromInt(of: rc),
        rightScale: rs,
        scale: scale,
        mode: mode,
      ),
    }
  }
  return divRoundedBigNonZero(
    leftCoeff: bigint.fromInt(of: lc),
    leftScale: ls,
    rightCoeff: bigint.fromInt(of: rc),
    rightScale: rs,
    scale: scale,
    mode: mode,
  )
}

function roundTinyNonZeroSmall(isNeg: Polarity, mode: RoundingMode): Int {
  return match mode {
    Floor => isNeg == NegativeValue ? smallMinusOne : 0,
    Ceiling => isNeg == NegativeValue ? 0 : 1,
    _ => 0,
  }
}

function divWithRoundingSmall(
  numerator: Int,
  denominator: Int,
  mode: RoundingMode,
): Int {
  let q = match numerator / denominator {
    Ok(v) => v,
    Err(_) => panic("decimal small div invariant"),
  }
  let prod = match q * denominator {
    Ok(v) => v,
    Err(_) => panic("decimal small div prod invariant"),
  }
  let r = match numerator - prod {
    Ok(v) => v,
    Err(_) => panic("decimal small div rem invariant"),
  }
  if (r == 0) {
    return q
  }
  let isNeg = numerator < 0
  let absR = r < 0
    ? (match 0 - r {
      Ok(v) => v,
      Err(_) => panic("decimal small absR invariant"),
    })
    : r
  let twiceAbsR = match absR + absR {
    Ok(v) => v,
    Err(_) => panic("decimal small twiceAbsR invariant"),
  }
  return match mode {
    HalfEven => if (twiceAbsR < denominator) {
      produce q
    } else if (twiceAbsR > denominator) {
      produce isNeg
        ? (match q - 1 {
          Ok(v) => v,
          Err(_) => panic("decimal stepAway neg invariant"),
        })
        : (match q + 1 {
          Ok(v) => v,
          Err(_) => panic("decimal stepAway pos invariant"),
        })
    } else {
      let remTwo = match q % 2 {
        Ok(v) => v,
        Err(_) => panic("decimal small parity invariant"),
      }
      produce remTwo == 0
        ? q
        : (isNeg
          ? (match q - 1 {
            Ok(v) => v,
            Err(_) => panic("decimal stepAway neg invariant"),
          })
          : (match q + 1 {
            Ok(v) => v,
            Err(_) => panic("decimal stepAway pos invariant"),
          }))
    },
    HalfUp => twiceAbsR < denominator
      ? q
      : (isNeg
        ? (match q - 1 {
          Ok(v) => v,
          Err(_) => panic("decimal stepAway neg invariant"),
        })
        : (match q + 1 {
          Ok(v) => v,
          Err(_) => panic("decimal stepAway pos invariant"),
        })),
    Truncate => q,
    Floor => isNeg
      ? (match q - 1 {
        Ok(v) => v,
        Err(_) => panic("decimal floor step invariant"),
      })
      : q,
    Ceiling => isNeg
      ? q
      : (match q + 1 {
        Ok(v) => v,
        Err(_) => panic("decimal ceiling step invariant"),
      }),
    HalfDown => twiceAbsR > denominator
      ? (isNeg
        ? (match q - 1 {
          Ok(v) => v,
          Err(_) => panic("decimal stepAway neg invariant"),
        })
        : (match q + 1 {
          Ok(v) => v,
          Err(_) => panic("decimal stepAway pos invariant"),
        }))
      : q,
  }
}

function stripTrailingZerosSmall(coeff: Int, currentScale: Int): Decimal {
  if (currentScale <= 0) {
    return SmallDecimal(coeff: coeff, decScale: currentScale)
  }
  let rem = match coeff % 10 {
    Ok(v) => v,
    Err(_) => panic("decimal small normalize rem invariant"),
  }
  if (rem == 0) {
    let next = match coeff / 10 {
      Ok(v) => v,
      Err(_) => panic("decimal small normalize div invariant"),
    }
    let nextScale = match currentScale - 1 {
      Ok(v) => v,
      Err(_) => panic("decimal small normalize scale invariant"),
    }
    return stripTrailingZerosSmall(coeff: next, currentScale: nextScale)
  }
  return SmallDecimal(coeff: coeff, decScale: currentScale)
}

function signSmall(coeff: Int): Sign {
  if (coeff < 0) {
    return Negative
  }
  if (coeff == 0) {
    return Zero
  }
  return Positive
}

function compareSmall(lc: Int, ls: Int, rc: Int, rs: Int): Ordering {
  if (ls == rs) {
    if (lc < rc) {
      return Less
    }
    if (lc > rc) {
      return Greater
    }
    return Equal
  }
  if (lc < 0) {
    if (rc >= 0) {
      return Less
    }
  } else if (lc == 0) {
    if (rc < 0) {
      return Greater
    }
    if (rc > 0) {
      return Less
    }
    return Equal
  } else {
    if (rc <= 0) {
      return Greater
    }
  }
  let isNeg = lc < 0
  let absL = isNeg
    ? (match 0 - lc {
      Ok(v) => v,
      Err(_) => panic("decimal cmp absL invariant"),
    })
    : lc
  let absR = isNeg
    ? (match 0 - rc {
      Ok(v) => v,
      Err(_) => panic("decimal cmp absR invariant"),
    })
    : rc
  let lDigits = smallDigitCount(absVal: absL)
  let rDigits = smallDigitCount(absVal: absR)
  let lOrder = match lDigits - ls {
    Ok(v) => v,
    Err(_) => panic("decimal cmp lOrder invariant"),
  }
  let rOrder = match rDigits - rs {
    Ok(v) => v,
    Err(_) => panic("decimal cmp rOrder invariant"),
  }
  if (lOrder < rOrder) {
    return isNeg ? Greater : Less
  }
  if (lOrder > rOrder) {
    return isNeg ? Less : Greater
  }
  // lOrder == rOrder implies |ls - rs| == |lDigits - rDigits| <= 14, so the
  // scaled magnitude is strictly < 10^15 and never overflows Int.
  let magOrd = if (ls > rs) {
    let diff = match ls - rs {
      Ok(v) => v,
      Err(_) => panic("decimal cmp diff invariant"),
    }
    let scaledR = match absR * pow10Int(n: diff) {
      Ok(v) => v,
      Err(_) => panic("decimal cmp scaleR invariant"),
    }
    produce if (absL < scaledR) {
      produce Less
    } else if (absL > scaledR) {
      produce Greater
    } else {
      produce Equal
    }
  } else {
    let diff = match rs - ls {
      Ok(v) => v,
      Err(_) => panic("decimal cmp diff invariant"),
    }
    let scaledL = match absL * pow10Int(n: diff) {
      Ok(v) => v,
      Err(_) => panic("decimal cmp scaleL invariant"),
    }
    produce if (scaledL < absR) {
      produce Less
    } else if (scaledL > absR) {
      produce Greater
    } else {
      produce Equal
    }
  }
  return isNeg ? flipOrdering(ord: magOrd) : magOrd
}

function smallDigitCount(absVal: Int): Int {
  if (absVal < 100000000) {
    if (absVal < 10000) {
      if (absVal < 100) {
        return absVal < 10 ? 1 : 2
      }
      return absVal < 1000 ? 3 : 4
    }
    if (absVal < 1000000) {
      return absVal < 100000 ? 5 : 6
    }
    return absVal < 10000000 ? 7 : 8
  }
  if (absVal < 1000000000000) {
    if (absVal < 10000000000) {
      return absVal < 1000000000 ? 9 : 10
    }
    return absVal < 100000000000 ? 11 : 12
  }
  if (absVal < 100000000000000) {
    return absVal < 10000000000000 ? 13 : 14
  }
  return 15
}

function pow10Int(n: Int): Int {
  return match n {
    0 => 1,
    1 => 10,
    2 => 100,
    3 => 1000,
    4 => 10000,
    5 => 100000,
    6 => 1000000,
    7 => 10000000,
    8 => 100000000,
    9 => 1000000000,
    10 => 10000000000,
    11 => 100000000000,
    12 => 1000000000000,
    13 => 10000000000000,
    14 => 100000000000000,
    15 => 1000000000000000,
    _ => panic("decimal pow10Int range invariant"),
  }
}

function compareMixedOrBig(
  leftSign: Sign,
  rightSign: Sign,
  left: Decimal,
  right: Decimal,
): Ordering {
  return match leftSign {
    Negative => match rightSign {
      Negative => flipOrdering(ord: comparePosMagBig(left: left, right: right)),
      _ => Less,
    },
    Zero => match rightSign {
      Negative => Greater,
      Zero => Equal,
      Positive => Less,
    },
    Positive => match rightSign {
      Positive => comparePosMagBig(left: left, right: right),
      _ => Greater,
    },
  }
}

function absDecimalDigits(of: Decimal): String {
  return match of {
    SmallDecimal(coeff, _) => {
      let absCoeff = coeff < 0
        ? (match 0 - coeff {
          Ok(v) => v,
          Err(_) => panic("decimal absDigits invariant"),
        })
        : coeff
      produce int.toString(of: absCoeff)
    },
    BigDecimal(coeff, _) => bigint.toString(of: bigint.abs(of: coeff)),
  }
}

function comparePosMagBig(left: Decimal, right: Decimal): Ordering {
  let lScale = scale(of: left)
  let rScale = scale(of: right)
  if (lScale == rScale) {
    return bigint.compare(
      left: bigint.abs(of: coefficient(of: left)),
      right: bigint.abs(of: coefficient(of: right)),
    )
  }
  let lBytes = bytes.fromUtf8(of: absDecimalDigits(of: left))
  let rBytes = bytes.fromUtf8(of: absDecimalDigits(of: right))
  let lLen = bytes.length(of: lBytes)
  let rLen = bytes.length(of: rBytes)
  let lOrder = exactSub(left: lLen, right: lScale)
  let rOrder = exactSub(left: rLen, right: rScale)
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

function divRoundedBigNonZero(
  leftCoeff: BigInt,
  leftScale: Int,
  rightCoeff: BigInt,
  rightScale: Int,
  scale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  let scaleDelta = try checkedScaleSub(left: rightScale, right: leftScale)
  let shift = try checkedScaleAdd(left: scale, right: scaleDelta)
  let leftDigits = decimalDigitCount(value: bigint.abs(of: leftCoeff))
  let rightDigits = decimalDigitCount(value: bigint.abs(of: rightCoeff))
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
    let resultNeg = bigint.lt(left: leftCoeff, right: bigint.zero)
      != bigint.lt(left: rightCoeff, right: bigint.zero)
    return Ok(SmallDecimal(
      coeff: roundTinyNonZeroSmall(isNeg: resultNeg ? NegativeValue : NonNegativeValue, mode: mode),
      decScale: scale,
    ))
  }
  if (shift < exactSub(left: 0, right: maxPow10Shift) || shift > maxPow10Shift) {
    return Err(ScaleOutOfRange)
  }
  let rawNum = shift >= 0
    ? bigint.mul(left: leftCoeff, right: pow10(n: shift))
    : leftCoeff
  let rawDen = shift >= 0
    ? rightCoeff
    : bigint.mul(
      left: rightCoeff,
      right: pow10(n: exactSub(left: 0, right: shift)),
    )
  let denNeg = bigint.lt(left: rawDen, right: bigint.zero)
  let num = denNeg ? bigint.neg(of: rawNum) : rawNum
  let den = denNeg ? bigint.neg(of: rawDen) : rawDen
  let rounded = divWithRoundingBig(
    numerator: num,
    denominator: den,
    mode: mode,
  )
  return Ok(fromBigParts(coeff: rounded, decScale: scale))
}

function roundBigNonZeroDown(
  coeff: BigInt,
  currentScale: Int,
  targetScale: Int,
  mode: RoundingMode,
): Result<Decimal, DecimalError> {
  let drop = try checkedScaleSub(left: currentScale, right: targetScale)
  let digits = decimalDigitCount(value: bigint.abs(of: coeff))
  if (drop > digits) {
    let isNeg = bigint.lt(left: coeff, right: bigint.zero)
    return Ok(SmallDecimal(
      coeff: roundTinyNonZeroSmall(isNeg: isNeg ? NegativeValue : NonNegativeValue, mode: mode),
      decScale: targetScale,
    ))
  }
  if (drop > maxPow10Shift) {
    return Err(ScaleOutOfRange)
  }
  let rounded = divWithRoundingBig(
    numerator: coeff,
    denominator: pow10(n: drop),
    mode: mode,
  )
  return Ok(fromBigParts(coeff: rounded, decScale: targetScale))
}

function divWithRoundingBig(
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

function stripTrailingZerosBig(unscaled: BigInt, currentScale: Int): Decimal {
  if (currentScale <= 0) {
    return fromBigParts(coeff: unscaled, decScale: currentScale)
  }
  let pair = match bigint.divRem(left: unscaled, right: bigTen) {
    Ok(value) => value,
    Err(_) => panic("decimal normalize division invariant"),
  }
  return match bigint.isZero(of: pair.remainder) {
    ZeroValue => stripTrailingZerosBig(
      unscaled: pair.quotient,
      currentScale: exactSub(left: currentScale, right: 1),
    ),
    NonZeroValue => fromBigParts(coeff: unscaled, decScale: currentScale),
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

function formatDecimalParts(
  polarity: Polarity,
  magnitude: Magnitude,
  digits: String,
  decScale: Int,
): String {
  let body = if (decScale == 0) {
    produce digits
  } else if (decScale < 0) {
    produce if (magnitude == ZeroValue) {
      produce "0"
    } else {
      let zeros = match 0 - decScale {
        Ok(v) => v,
        Err(_) => panic("decimal format zeros invariant"),
      }
      produce if (zeros <= maxPlainZeros) {
        produce string.concat(left: digits, right: repeatZero(count: zeros))
      } else {
        produce string.concat(
          left: digits,
          right: string.concat(left: "e+", right: int.toString(of: zeros)),
        )
      }
    }
  } else {
    let len = string.length(of: digits)
    produce if (len <= decScale) {
      let pad = match decScale - len {
        Ok(v) => v,
        Err(_) => panic("decimal format pad invariant"),
      }
      produce if (pad <= maxPlainZeros) {
        produce string.concat(
          left: "0.",
          right: string.concat(left: repeatZero(count: pad), right: digits),
        )
      } else if (magnitude == ZeroValue) {
        produce "0"
      } else {
        produce string.concat(
          left: digits,
          right: string.concat(
            left: "e-",
            right: int.toString(of: decScale),
          ),
        )
      }
    } else {
      let splitAt = match len - decScale {
        Ok(v) => v,
        Err(_) => panic("decimal format splitAt invariant"),
      }
      let intPart = string.slice(of: digits, from: 0, to: splitAt)
      let fracPart = string.slice(of: digits, from: splitAt, to: len)
      produce string.concat(
        left: intPart,
        right: string.concat(left: ".", right: fracPart),
      )
    }
  }
  return polarity == NegativeValue ? string.concat(left: "-", right: body) : body
}

function parseMantissaSmall(
  encoded: Bytes,
  at: Int,
  end: Int,
  acc: Int,
  sigDigits: Int,
  digitCount: Int,
  fracDigits: Int,
  sawDot: DecimalPoint,
): Result<SmallMantissaResult, DecimalError> {
  if (at == end) {
    return Ok(SmallMantissa(
      acc: acc,
      sigDigits: sigDigits,
      digitCount: digitCount,
      fracDigits: fracDigits,
      nextIndex: at,
    ))
  }
  let code = readByteUnchecked(encoded: encoded, at: at)
  if (code >= 48 && code <= 57) {
    let digit = match code - 48 {
      Ok(v) => v,
      Err(_) => panic("decimal digit sub invariant"),
    }
    let nextAt = match at + 1 {
      Ok(v) => v,
      Err(_) => panic("decimal parse idx invariant"),
    }
    let nextDigitCount = match digitCount + 1 {
      Ok(v) => v,
      Err(_) => panic("decimal parse count invariant"),
    }
    let nextFrac = sawDot == PointSeen
      ? (match fracDigits + 1 {
        Ok(v) => v,
        Err(_) => panic("decimal parse frac invariant"),
      })
      : fracDigits
    if (sigDigits == 0 && digit == 0) {
      return parseMantissaSmall(
        encoded: encoded,
        at: nextAt,
        end: end,
        acc: 0,
        sigDigits: 0,
        digitCount: nextDigitCount,
        fracDigits: nextFrac,
        sawDot: sawDot,
      )
    }
    if (sigDigits >= maxSmallPow10) {
      return Ok(NeedBigMantissa)
    }
    let shifted = match acc * 10 {
      Ok(v) => v,
      Err(_) => panic("decimal parse shift invariant"),
    }
    let nextAcc = match shifted + digit {
      Ok(v) => v,
      Err(_) => panic("decimal parse acc invariant"),
    }
    let nextSig = match sigDigits + 1 {
      Ok(v) => v,
      Err(_) => panic("decimal parse sig invariant"),
    }
    return parseMantissaSmall(
      encoded: encoded,
      at: nextAt,
      end: end,
      acc: nextAcc,
      sigDigits: nextSig,
      digitCount: nextDigitCount,
      fracDigits: nextFrac,
      sawDot: sawDot,
    )
  }
  if (code == 46) {
    if (sawDot == PointSeen) {
      return Err(InvalidDecimal)
    }
    let nextAt = match at + 1 {
      Ok(v) => v,
      Err(_) => panic("decimal parse dot idx invariant"),
    }
    return parseMantissaSmall(
      encoded: encoded,
      at: nextAt,
      end: end,
      acc: acc,
      sigDigits: sigDigits,
      digitCount: digitCount,
      fracDigits: fracDigits,
      sawDot: PointSeen,
    )
  }
  if (code == 101 || code == 69) {
    return Ok(SmallMantissa(
      acc: acc,
      sigDigits: sigDigits,
      digitCount: digitCount,
      fracDigits: fracDigits,
      nextIndex: at,
    ))
  }
  return Err(InvalidDecimal)
}

function fromStringBig(
  encoded: Bytes,
  start: Int,
  length: Int,
  negative: Polarity,
): Result<Decimal, DecimalError> {
  let mantissa = try parseMantissa(
    encoded: encoded,
    at: start,
    end: length,
    digitsReversed: [],
    digitCount: 0,
    fracDigits: 0,
    sawDot: PointNotSeen,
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
      produce Ok(SmallDecimal(coeff: 0, decScale: zeroScale))
    },
    NonZeroValue => {
      let signedCoeff = negative == NegativeValue ? bigint.neg(of: mag) : mag
      produce Ok(fromBigParts(coeff: signedCoeff, decScale: rawScale))
    },
  }
}

function parseMantissa(
  encoded: Bytes,
  at: Int,
  end: Int,
  digitsReversed: List<Int>,
  digitCount: Int,
  fracDigits: Int,
  sawDot: DecimalPoint,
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
    let nextFrac = sawDot == PointSeen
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
    if (sawDot == PointSeen) {
      return Err(InvalidDecimal)
    }
    return parseMantissa(
      encoded: encoded,
      at: exactAdd(left: at, right: 1),
      end: end,
      digitsReversed: digitsReversed,
      digitCount: digitCount,
      fracDigits: fracDigits,
      sawDot: PointSeen,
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
