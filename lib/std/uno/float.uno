// uno:float — protocol methods for language type `Float` (R-OP-OVERLOAD).
// Finite only (R-FLOAT-FINITE). Literals must look like floats (`1.5`, `1e-9`).

import "uno:int" as int
import "uno:list" as list
import "uno:string" as string

/// Opaque host number (may be non-finite). Only constructed at the web host
/// boundary; native decimal parsing uses the private nominal HostDouble below.
export type JsNumber = JsNumber

export type NonFinite =
  | NaN
  | PosInfinity
  | NegInfinity

extern "rt:compiler/float" {
  function add as rawAdd(left: Float, right: Float): Result<Float, ArithError>
  function sub as rawSub(left: Float, right: Float): Result<Float, ArithError>
  function mul as rawMul(left: Float, right: Float): Result<Float, ArithError>
  function div as rawDiv(left: Float, right: Float): Result<Float, ArithError>
  function rem as rawRem(left: Float, right: Float): Result<Float, ArithError>
  function neg as rawNeg(of: Float): Result<Float, ArithError>
  function eq as rawEq(left: Float, right: Float): Bool
  function lt as rawLt(left: Float, right: Float): Bool
  function le as rawLe(left: Float, right: Float): Bool
  function gt as rawGt(left: Float, right: Float): Bool
  function ge as rawGe(left: Float, right: Float): Bool
}

function fromHostNative(of: JsNumber): Result<Float, NonFinite> {
  let JsNumber = of
  return panic("JsNumber has no POSIX constructor")
}

type Scientific = Scientific(digits: List<Int>, exponent: Int)

extern "<stdio.h>" for posix {
  type "size_t" as HostSize(value: Int)
  type "char" as HostChar(value: Int)
  type "int" as CInt(value: Int)

  mutable view "char *" as MutableChars {
    get value as readChar(of: MutableChars): HostChar
    set value as writeChar(of: MutableChars, to: HostChar): void
    offset as charOffset(of: MutableChars, by: HostSize): MutableChars
  }

  storage "char" array as =CharStorage {
    zeroed as makeChars(capacity: Int): =CharStorage
    address as charsAddress(of: *CharStorage): MutableChars
    end as endChars(of: =CharStorage): void
  }

  storage "char *" as =EndStorage {
    zeroed as makeEnd(): =EndStorage
    get value as parsedEnd(of: *EndStorage): MutableChars
    end as endEnd(of: =EndStorage): void
  }

  variadic function "snprintf" as formatScientific(
    destination: MutableChars,
    capacity: HostSize,
    format: *String,
    precision: CInt,
    value: Float,
  ): CInt
}

extern "<string.h>" for posix {
  function "memcpy" as copyChars(
    destination: MutableChars,
    source: *String,
    count: HostSize,
  ): void
}

// Declaration-only portability header: every selected operation below remains
// the literal libc symbol. Generated POSIX adapters define _GNU_SOURCE before
// their first system include so glibc exposes locale_t and strtod_l.
extern "./float_decimal_host.h" for posix {
  type "int" as LocaleMask(value: Int)
  type "locale_t" as LocalePointer
  type "double" as HostDouble

  constant "LC_NUMERIC_MASK" as numericMask: LocaleMask
  constant "((locale_t)0)" as nullLocale: LocalePointer

  function "newlocale" as createLocale(
    categoryMask: LocaleMask,
    name: *String,
    base: LocalePointer,
  ): LocalePointer
  function "uselocale" as selectThreadLocale(locale: LocalePointer): LocalePointer
  function "strtod_l" as parseRaw(
    source: MutableChars,
    end: *EndStorage,
    locale: LocalePointer,
  ): HostDouble
}

extern "<math.h>" for posix {
  macro function "isfinite" as hostIsFinite(value: HostDouble): CInt
  function "copysign" as exposeProvenFinite(
    magnitude: HostDouble,
    sign: HostDouble,
  ): Float
}

let outputCapacity: Int = 64
let maximumDecimalBytes: Int = 67108864

function initializeNumericLocale(unused: Int): LocalePointer {
  if (unused != 0) {
    return panic("numeric locale initializer argument invariant")
  }
  let name = "C"
  let locale = createLocale(
    categoryMask: numericMask,
    name: *name,
    base: nullLocale,
  )
  return if (locale == nullLocale) {
    produce panic("C numeric locale initialization failed")
  } else {
    produce locale
  }
}

// Intentional process-lifetime locale, matching other immutable module
// constants. It is never replaced and is borrowed by each conversion.
let numericLocale: LocalePointer = initializeNumericLocale(unused: 0)

function parseFiniteDecimalNative(
  source: String,
  from: Int,
  to: Int,
): Option<Float> {
  let sourceLength = string.utf8ByteLength(of: source)
  if (from < 0 || to <= from || to > sourceLength) {
    return None
  }
  let length = exactSubtract(left: to, right: from)
  if (length > maximumDecimalBytes) {
    return None
  }
  let allocated = exactAdd(left: length, right: 1)
  let =storage = makeChars(capacity: allocated)
  let start = charsAddress(of: *storage)
  copyChars(
    destination: start,
    source: *source atBytes from,
    count: HostSize(value: length),
  )
  writeChar(
    of: charOffset(of: start, by: HostSize(value: length)),
    to: HostChar(value: 0),
  )
  let =endStorage = makeEnd()
  let raw = parseRaw(
    source: start,
    end: *endStorage,
    locale: numericLocale,
  )
  let complete = parsedEnd(of: *endStorage)
    == charOffset(of: start, by: HostSize(value: length))
  let finite = hostIsFinite(value: raw).value != 0
  endEnd(of: endStorage)
  endChars(of: storage)
  return if (complete && finite) {
    produce Some(exposeProvenFinite(magnitude: raw, sign: raw))
  } else {
    produce None
  }
}

function toStringNative(of: Float): String {
  if (of == 0.0) {
    return "0"
  }
  let negative = of < 0.0
  let magnitude = if (negative) {
    produce match 0.0 - of {
      Ok(value) => value,
      Err(_) => panic("finite Float magnitude invariant"),
    }
  } else {
    produce of
  }
  let scientific = shortestScientific(
    magnitude: magnitude,
    significant: 1,
  )
  let Scientific(digits, exponent) = scientific
  let digitsText = ascii(chars: digits)
  let digitCount = listLength(values: digits)
  let decimalPosition = exactAdd(left: exponent, right: 1)
  let body = if (decimalPosition > 0 && decimalPosition <= 21) {
    produce if (decimalPosition >= digitCount) {
      produce digitsText + repeat(text: "0", count: exactSubtract(
        left: decimalPosition,
        right: digitCount,
      ))
    } else {
      produce string.slice(of: digitsText, from: 0, to: decimalPosition)
        + "." + string.slice(
          of: digitsText,
          from: decimalPosition,
          to: digitCount,
        )
    }
  } else if (decimalPosition <= 0 && decimalPosition > -6) {
    produce "0." + repeat(text: "0", count: exactSubtract(
      left: 0,
      right: decimalPosition,
    )) + digitsText
  } else {
    let coefficient = if (digitCount == 1) {
      produce digitsText
    } else {
      produce string.slice(of: digitsText, from: 0, to: 1)
        + "." + string.slice(of: digitsText, from: 1, to: digitCount)
    }
    produce coefficient + "e" + (if (exponent >= 0) { produce "+" } else { produce "" })
      + int.toString(of: exponent)
  }
  return if (negative) { produce "-" + body } else { produce body }
}

function shortestScientific(
  magnitude: Float,
  significant: Int,
): Scientific {
  if (significant > 17) {
    return panic("finite Float did not round-trip within 17 digits")
  }
  let candidate = scientificCandidate(
    magnitude: magnitude,
    significant: significant,
  )
  return match candidate {
    Some(value) => value,
    None => shortestScientific(
      magnitude: magnitude,
      significant: exactAdd(left: significant, right: 1),
    ),
  }
}

function scientificCandidate(
  magnitude: Float,
  significant: Int,
): Option<Scientific> {
  let =storage = makeChars(capacity: outputCapacity)
  let address = charsAddress(of: *storage)
  let priorLocale = selectThreadLocale(locale: numericLocale)
  if (priorLocale == nullLocale) {
    endChars(of: storage)
    return panic("selecting C numeric locale failed")
  }
  let format = "%.*e"
  let written = formatScientific(
    destination: address,
    capacity: HostSize(value: outputCapacity),
    format: *format,
    precision: CInt(value: exactSubtract(left: significant, right: 1)),
    value: magnitude,
  ).value
  let restored = selectThreadLocale(locale: priorLocale)
  if (restored == nullLocale) {
    endChars(of: storage)
    return panic("restoring numeric locale failed")
  }
  if (written <= 0 || written >= outputCapacity) {
    endChars(of: storage)
    return panic("scientific formatting exceeded its bounded storage")
  }
  let parts = scanScientific(
    source: address,
    written: written,
    at: 0,
    reversedDigits: [],
    exponentAt: -1,
  )
  return match parts {
    None => {
      endChars(of: storage)
      produce panic("snprintf scientific layout invariant")
    },
    Some(Scientific(digits, exponent)) => {
      let =endStorage = makeEnd()
      let raw = parseRaw(
        source: address,
        end: *endStorage,
        locale: numericLocale,
      )
      let complete = parsedEnd(of: *endStorage)
        == charOffset(of: address, by: HostSize(value: written))
      let finite = hostIsFinite(value: raw).value != 0
      let roundTrips = complete && finite
        && exposeProvenFinite(magnitude: raw, sign: raw) == magnitude
      endEnd(of: endStorage)
      endChars(of: storage)
      produce if (roundTrips && listLength(values: digits) == significant) {
        produce Some(Scientific(digits: digits, exponent: exponent))
      } else {
        produce None
      }
    },
  }
}

function scanScientific(
  source: MutableChars,
  written: Int,
  at: Int,
  reversedDigits: List<Int>,
  exponentAt: Int,
): Option<Scientific> {
  if (at == written) {
    if (exponentAt < 0) {
      return None
    }
    return match parseExponent(
      source: source,
      at: exactAdd(left: exponentAt, right: 1),
      end: written,
    ) {
      None => None,
      Some(exponent) => Some(Scientific(
        digits: list.reverse(of: reversedDigits),
        exponent: exponent,
      )),
    }
  }
  let byte = charAt(source: source, at: at)
  if (byte == 101) {
    return scanScientific(
      source: source,
      written: written,
      at: exactAdd(left: at, right: 1),
      reversedDigits: reversedDigits,
      exponentAt: at,
    )
  }
  let nextDigits = if (exponentAt < 0 && byte >= 48 && byte <= 57) {
    produce list.prepend(item: byte, onto: reversedDigits)
  } else {
    produce reversedDigits
  }
  return scanScientific(
    source: source,
    written: written,
    at: exactAdd(left: at, right: 1),
    reversedDigits: nextDigits,
    exponentAt: exponentAt,
  )
}

function parseExponent(
  source: MutableChars,
  at: Int,
  end: Int,
): Option<Int> {
  if (at >= end) {
    return None
  }
  let first = charAt(source: source, at: at)
  let negative = first == 45
  let digitsAt = if (first == 45 || first == 43) {
    produce exactAdd(left: at, right: 1)
  } else {
    produce at
  }
  return parseExponentDigits(
    source: source,
    at: digitsAt,
    end: end,
    value: 0,
    sign: negative ? NegativeExponent : PositiveExponent,
    digits: NoDigits,
  )
}

type ExponentSign =
  | NegativeExponent
  | PositiveExponent

type ExponentDigits =
  | DigitsSeen
  | NoDigits

function parseExponentDigits(
  source: MutableChars,
  at: Int,
  end: Int,
  value: Int,
  sign: ExponentSign,
  digits: ExponentDigits,
): Option<Int> {
  if (at == end) {
    return if (digits == DigitsSeen) {
      produce Some(if (sign == NegativeExponent) {
        produce exactSubtract(left: 0, right: value)
      } else {
        produce value
      })
    } else {
      produce None
    }
  }
  let byte = charAt(source: source, at: at)
  if (byte < 48 || byte > 57) {
    return None
  }
  return parseExponentDigits(
    source: source,
    at: exactAdd(left: at, right: 1),
    end: end,
    value: exactAdd(
      left: exactMultiply(left: value, right: 10),
      right: exactSubtract(left: byte, right: 48),
    ),
    sign: sign,
    digits: DigitsSeen,
  )
}

function charAt(source: MutableChars, at: Int): Int {
  return readChar(of: charOffset(
    of: source,
    by: HostSize(value: at),
  )).value
}

function ascii(chars: List<Int>): String {
  return match chars {
    [] => "",
    [byte, ...rest] => string.fromCodePoint(of: byte) + ascii(chars: rest),
  }
}

function repeat(text: String, count: Int): String {
  if (count <= 0) {
    return ""
  }
  return text + repeat(
    text: text,
    count: exactSubtract(left: count, right: 1),
  )
}

function listLength<T>(values: List<T>): Int {
  return match list.length(of: values) {
    Ok(value) => value,
    Err(_) => panic("shortest Float digit count overflow"),
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("Float decimal addition overflow"),
  }
}

function exactSubtract(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("Float decimal subtraction overflow"),
  }
}

function exactMultiply(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("Float decimal multiplication overflow"),
  }
}

extern "./float_shim.mjs" for web implements {
  toString as toStringNative
  parseFiniteDecimal as parseFiniteDecimalNative
  fromHost as fromHostNative
}

export function add(left: Float, right: Float): Result<Float, ArithError> {
  return rawAdd(left, right)
}

export function sub(left: Float, right: Float): Result<Float, ArithError> {
  return rawSub(left, right)
}

export function mul(left: Float, right: Float): Result<Float, ArithError> {
  return rawMul(left, right)
}

export function div(left: Float, right: Float): Result<Float, ArithError> {
  return rawDiv(left, right)
}

export function rem(left: Float, right: Float): Result<Float, ArithError> {
  return rawRem(left, right)
}

export function neg(of: Float): Result<Float, ArithError> {
  return rawNeg(of)
}

export function eq(left: Float, right: Float): Bool {
  return rawEq(left, right)
}

export function lt(left: Float, right: Float): Bool {
  return rawLt(left, right)
}

export function le(left: Float, right: Float): Bool {
  return rawLe(left, right)
}

export function gt(left: Float, right: Float): Bool {
  return rawGt(left, right)
}

export function ge(left: Float, right: Float): Bool {
  return rawGe(left, right)
}

export function fromHost(of: JsNumber): Result<Float, NonFinite> {
  return fromHostNative(of: of)
}

export function toString(of: Float): String {
  return toStringNative(of: of)
}

export function parseFiniteDecimal(
  source: String,
  from: Int,
  to: Int,
): Option<Float> {
  return parseFiniteDecimalNative(source: source, from: from, to: to)
}
