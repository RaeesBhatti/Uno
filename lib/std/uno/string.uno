// uno:string — string operations + operator protocol (R-OP-OVERLOAD / R-TEMPLATE-TOSTRING).

import { type Ordering, Less, Equal, Greater } from "uno:core"
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes

/// Errors from UTF-8 framing helpers (`utf8Prefix`).
export type Utf8Error = | ShortInput | InvalidLength

extern "rt:compiler/string" {
  function concat as rawConcat(left: String, right: String): String
  function add as rawAdd(left: String, right: String): String
  function eq as rawEq(left: String, right: String): Bool
  function lt as rawLt(left: String, right: String): Bool
  function le as rawLe(left: String, right: String): Bool
  function gt as rawGt(left: String, right: String): Bool
  function ge as rawGe(left: String, right: String): Bool
  function length as rawLength(of: String): Int
  function utf8ByteLength as rawUtf8ByteLength(of: String): Int
  function firstUtf8Byte as rawFirstUtf8Byte(of: String): Int
  function slice as rawSlice(of: String, from: Int, to: Int): String
}

function rawUtf16Length(of: String): Int {
  let encoded = bytes.fromUtf8(of: of)
  return countUtf16Units(
    encoded: encoded,
    at: 0,
    end: bytes.length(of: encoded),
    units: 0,
  )
}

function rawFromCodePoint(of: Int): String {
  if (of < 0 || of > 1114111 || (of >= 55296 && of <= 57343)) {
    return panic("String code point must be a Unicode scalar value")
  }

  let encoded = if (of <= 127) {
    produce [of]
  } else if (of <= 2047) {
    produce [plus(left: 192, right: quotient(of: of, by: 64)), plus(left: 128, right: remainder(of: of, by: 64))]
  } else if (of <= 65535) {
    produce [
      plus(left: 224, right: quotient(of: of, by: 4096)),
      plus(left: 128, right: remainder(of: quotient(of: of, by: 64), by: 64)),
      plus(left: 128, right: remainder(of: of, by: 64)),
    ]
  } else {
    produce [
      plus(left: 240, right: quotient(of: of, by: 262144)),
      plus(left: 128, right: remainder(of: quotient(of: of, by: 4096), by: 64)),
      plus(left: 128, right: remainder(of: quotient(of: of, by: 64), by: 64)),
      plus(left: 128, right: remainder(of: of, by: 64)),
    ]
  }

  return match bytes.toUtf8(of: bytes.fromIntList(of: encoded)) {
    Some(value) => value,
    None => panic("String code point encoding invariant"),
  }
}

function rawUtf16ColumnAtUtf8Offset(text: String, byteOffset: Int): Int {
  let encoded = bytes.fromUtf8(of: text)
  let length = bytes.length(of: encoded)
  let requested = clamp(of: byteOffset, minimum: 0, maximum: length)
  let end = codePointBoundary(encoded: encoded, at: requested, length: length)
  let start = lineStart(encoded: encoded, before: end)
  return countUtf16Units(encoded: encoded, at: start, end: end, units: 0)
}

function rawUtf8OffsetAtUtf16Position(
  text: String,
  line: Int,
  character: Int,
): Int {
  let encoded = bytes.fromUtf8(of: text)
  let length = bytes.length(of: encoded)
  let wantedLine = if (line < 0) { produce 0 } else { produce line }
  let wantedCharacter = if (character < 0) { produce 0 } else { produce character }
  return match findLineStart(
    encoded: encoded,
    at: 0,
    length: length,
    remaining: wantedLine,
  ) {
    None => length,
    Some(start) => utf8OffsetInLine(
      encoded: encoded,
      at: start,
      end: lineEnd(encoded: encoded, at: start, length: length),
      units: 0,
      wanted: wantedCharacter,
    ),
  }
}

/// First `byteCount` UTF-8 octets of `of` as a String (exact prefix).
/// Err(`ShortInput`) means the source is shorter; Err(`InvalidLength`) means
/// the count is negative or would split a Unicode scalar value.
function rawUtf8Prefix(of: String, byteCount: Int): Result<String, Utf8Error> {
  if (byteCount < 0) {
    return Err(InvalidLength)
  }
  let encoded = bytes.fromUtf8(of: of)
  if (byteCount > bytes.length(of: encoded)) {
    return Err(ShortInput)
  }
  return match bytes.toUtf8(of: bytes.slice(of: encoded, from: 0, to: byteCount)) {
    Some(value) => Ok(value),
    None => Err(InvalidLength),
  }
}

function has(of: String, substring: String): Bool {
  return match bytes.indexOf(
    in: bytes.fromUtf8(of: of),
    needle: bytes.fromUtf8(of: substring),
    from: 0,
  ) {
    Some(_) => true,
    None => false,
  }
}

function rawCompare(left: String, right: String): Ordering {
  let leftBytes = bytes.fromUtf8(of: left)
  let rightBytes = bytes.fromUtf8(of: right)
  return compareBytes(
    left: leftBytes,
    right: rightBytes,
    at: 0,
    leftLength: bytes.length(of: leftBytes),
    rightLength: bytes.length(of: rightBytes),
  )
}

// Web builds use the browser's optimized Unicode and byte primitives. POSIX
// executes the portable Uno implementations above.
extern "./string_shim.mjs" for web implements {
  utf16Length as rawUtf16Length
  fromCodePoint as rawFromCodePoint
  utf16ColumnAtUtf8Offset as rawUtf16ColumnAtUtf8Offset
  utf8OffsetAtUtf16Position as rawUtf8OffsetAtUtf16Position
  utf8Prefix as rawUtf8Prefix
  contains as has
  compare as rawCompare
}

export function length(of: String): Int {
  return rawLength(of)
}
export function utf16Length(of: String): Int {
  return rawUtf16Length(of)
}

/// UTF-8 **byte** length (HTTP `Content-Length`, wire sizes). Prefer `length` for code points.
export function utf8ByteLength(of: String): Int {
  return rawUtf8ByteLength(of)
}

/// First UTF-8 octet, or -1 for an empty string.
export function firstUtf8Byte(of: String): Int {
  return rawFirstUtf8Byte(of)
}

/// Construct one Unicode scalar value. Callers must validate the scalar range.
export function fromCodePoint(of: Int): String {
  return rawFromCodePoint(of)
}

/// LSP geometry without changing normal String indexing semantics.
export function utf16ColumnAtUtf8Offset(text: String, byteOffset: Int): Int {
  return rawUtf16ColumnAtUtf8Offset(text, byteOffset)
}

/// LSP column for a compiler span. Lexer/parser spans use code-point offsets,
/// while the UTF-16 geometry kernel consumes a UTF-8 byte offset.
export function utf16ColumnAtCodePointOffset(
  text: String,
  codePointOffset: Int,
): Int {
  let length = rawLength(of: text)
  let bounded = if (codePointOffset < 0) {
    produce 0
  } else if (codePointOffset > length) {
    produce length
  } else {
    produce codePointOffset
  }
  let prefix = rawSlice(of: text, from: 0, to: bounded)
  return rawUtf16ColumnAtUtf8Offset(
    text: text,
    byteOffset: rawUtf8ByteLength(of: prefix),
  )
}

export function utf8OffsetAtUtf16Position(
  text: String,
  line: Int,
  character: Int,
): Int {
  return rawUtf8OffsetAtUtf16Position(text, line, character)
}

/// Prefix of `of` spanning exactly `byteCount` UTF-8 octets.
/// Used for HTTP body framing when the socket is UTF-8 decoded but CL is octets.
export function utf8Prefix(of: String, byteCount: Int): Result<String, Utf8Error> {
  return rawUtf8Prefix(of, byteCount)
}

export function slice(of: String, from: Int, to: Int): String {
  return rawSlice(of, from, to)
}
export function contains(of: String, substring: String): Bool {
  return has(of: of, substring: substring)
}
export function compare(left: String, right: String): Ordering {
  return rawCompare(left, right)
}
export function concat(left: String, right: String): String {
  return rawConcat(left, right)
}

/// String concatenation — surface `+` desugars here (R-OP-OVERLOAD).
export function add(left: String, right: String): String {
  return rawAdd(left, right)
}

export function eq(left: String, right: String): Bool {
  return rawEq(left, right)
}
export function lt(left: String, right: String): Bool {
  return rawLt(left, right)
}
export function le(left: String, right: String): Bool {
  return rawLe(left, right)
}
export function gt(left: String, right: String): Bool {
  return rawGt(left, right)
}
export function ge(left: String, right: String): Bool {
  return rawGe(left, right)
}

/// Identity — untagged templates hole `String` via toString (R-TEMPLATE-TOSTRING).
export function toString(of: String): String {
  return of
}

function countUtf16Units(encoded: Bytes, at: Int, end: Int, units: Int): Int {
  if (at >= end) {
    return units
  }
  let lead = byteAt(encoded: encoded, at: at)
  return countUtf16Units(
    encoded: encoded,
    at: plus(left: at, right: utf8Width(lead: lead)),
    end: end,
    units: plus(left: units, right: if (lead >= 240) { produce 2 } else { produce 1 }),
  )
}

function codePointBoundary(encoded: Bytes, at: Int, length: Int): Int {
  if (at <= 0 || at >= length) {
    return at
  }
  let value = byteAt(encoded: encoded, at: at)
  return if (value >= 128 && value < 192) {
    produce codePointBoundary(encoded: encoded, at: minus(left: at, right: 1), length: length)
  } else {
    produce at
  }
}

function lineStart(encoded: Bytes, before: Int): Int {
  if (before <= 0 || byteAt(encoded: encoded, at: minus(left: before, right: 1)) == 10) {
    return before
  }
  return lineStart(encoded: encoded, before: minus(left: before, right: 1))
}

function findLineStart(
  encoded: Bytes,
  at: Int,
  length: Int,
  remaining: Int,
): Option<Int> {
  if (remaining == 0) {
    return Some(at)
  }
  if (at >= length) {
    return None
  }
  return if (byteAt(encoded: encoded, at: at) == 10) {
    produce findLineStart(
      encoded: encoded,
      at: plus(left: at, right: 1),
      length: length,
      remaining: minus(left: remaining, right: 1),
    )
  } else {
    produce findLineStart(
      encoded: encoded,
      at: plus(left: at, right: 1),
      length: length,
      remaining: remaining,
    )
  }
}

function lineEnd(encoded: Bytes, at: Int, length: Int): Int {
  if (at >= length || byteAt(encoded: encoded, at: at) == 10) {
    return at
  }
  return lineEnd(encoded: encoded, at: plus(left: at, right: 1), length: length)
}

function utf8OffsetInLine(
  encoded: Bytes,
  at: Int,
  end: Int,
  units: Int,
  wanted: Int,
): Int {
  if (at >= end || units >= wanted) {
    return at
  }
  let lead = byteAt(encoded: encoded, at: at)
  let nextUnits = plus(
    left: units,
    right: if (lead >= 240) { produce 2 } else { produce 1 },
  )
  if (nextUnits > wanted) {
    return at
  }
  return utf8OffsetInLine(
    encoded: encoded,
    at: plus(left: at, right: utf8Width(lead: lead)),
    end: end,
    units: nextUnits,
    wanted: wanted,
  )
}

function compareBytes(
  left: Bytes,
  right: Bytes,
  at: Int,
  leftLength: Int,
  rightLength: Int,
): Ordering {
  if (at >= leftLength) {
    return if (at >= rightLength) { produce Equal } else { produce Less }
  }
  if (at >= rightLength) {
    return Greater
  }
  let leftByte = byteAt(encoded: left, at: at)
  let rightByte = byteAt(encoded: right, at: at)
  if (leftByte < rightByte) {
    return Less
  }
  if (leftByte > rightByte) {
    return Greater
  }
  return compareBytes(
    left: left,
    right: right,
    at: plus(left: at, right: 1),
    leftLength: leftLength,
    rightLength: rightLength,
  )
}

function utf8Width(lead: Int): Int {
  return if (lead < 128) {
    produce 1
  } else if (lead < 224) {
    produce 2
  } else if (lead < 240) {
    produce 3
  } else {
    produce 4
  }
}

function byteAt(encoded: Bytes, at: Int): Int {
  return match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("String UTF-8 index invariant"),
  }
}

function clamp(of: Int, minimum: Int, maximum: Int): Int {
  return if (of < minimum) {
    produce minimum
  } else if (of > maximum) {
    produce maximum
  } else {
    produce of
  }
}

function quotient(of: Int, by: Int): Int {
  return match of / by {
    Ok(value) => value,
    Err(_) => panic("String integer division invariant"),
  }
}

function remainder(of: Int, by: Int): Int {
  return match of % by {
    Ok(value) => value,
    Err(_) => panic("String integer remainder invariant"),
  }
}

function plus(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("String integer addition overflow"),
  }
}

function minus(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("String integer subtraction overflow"),
  }
}
