// uno:string — string operations + operator protocol (R-OP-OVERLOAD / R-TEMPLATE-TOSTRING).

import { type Ordering, Less, Equal, Greater } from "uno:core"
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import { type =Storage, type =Reservation, NullStorage, PresentStorage } from "uno:ffi/storage"
import "uno:internal/case_tables" as caseTables
import { type PropertyMembership, PropertyPresent, PropertyAbsent } from "uno:internal/case_tables"
import "uno:internal/unicode_upper_tables" as upperTables

/// Errors from UTF-8 framing helpers (`utf8Prefix`).
export type Utf8Error = | ShortInput | InvalidLength

/// `isEmpty` answer.
export type Emptiness = | Empty | NonEmpty

/// `isBlank` answer.
export type Blankness = | Blank | NotBlank

/// `startsWith` / `endsWith` answer.
export type AffixMatch = | AffixPresent | AffixAbsent

/// Errors from `repeat`: a negative count, or a result longer than
/// 134217728 (2^27) code points.
export type StringError = | NegativeCount | ResultTooLong

// Largest string, in code points, that `repeat` and padding will build. It
// keeps every result within JavaScript engines' string length limits.
let maxBuiltLength = 134217728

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
  toLowerCase as rawToLowerCase
  toUpperCase as rawToUpperCase
}

/// Unicode 17.0 Default Case Conversion, including Final_Sigma and expansions.
/// Locale-independent, with the semantics of ECMAScript String.toLowerCase.
export function toLowerCase(of: String): String {
  return rawToLowerCase(of: of)
}

/// Unicode 17.0 full uppercase mapping, including expansions (`ß` -> `SS`).
/// Locale-independent, with the semantics of ECMAScript String.toUpperCase.
export function toUpperCase(of: String): String {
  return rawToUpperCase(of: of)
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

// Text utilities. Indices and lengths count code points. "Whitespace" is the
// Unicode White_Space property: U+0009..U+000D, U+0020, U+0085, U+00A0,
// U+1680, U+2000..U+200A, U+2028, U+2029, U+202F, U+205F and U+3000. Unlike
// ECMAScript trim, U+FEFF (byte order mark) is not whitespace.

export function isEmpty(of: String): Emptiness {
  return if (rawUtf8ByteLength(of: of) == 0) { produce Empty } else { produce NonEmpty }
}

/// Blank when every code point is whitespace (including for "").
export function isBlank(of: String): Blankness {
  let encoded = bytes.fromUtf8(of: of)
  let length = bytes.length(of: encoded)
  return if (skipWhitespace(encoded: encoded, at: 0, length: length) == length) {
    produce Blank
  } else {
    produce NotBlank
  }
}

export function startsWith(of: String, prefix: String): AffixMatch {
  let encoded = bytes.fromUtf8(of: of)
  let wanted = bytes.fromUtf8(of: prefix)
  let size = bytes.length(of: wanted)
  return if (size <= bytes.length(of: encoded) && bytes.slice(of: encoded, from: 0, to: size) == wanted) {
    produce AffixPresent
  } else {
    produce AffixAbsent
  }
}

export function endsWith(of: String, suffix: String): AffixMatch {
  let encoded = bytes.fromUtf8(of: of)
  let wanted = bytes.fromUtf8(of: suffix)
  let length = bytes.length(of: encoded)
  let size = bytes.length(of: wanted)
  return if (size <= length && bytes.slice(of: encoded, from: minus(left: length, right: size), to: length) == wanted) {
    produce AffixPresent
  } else {
    produce AffixAbsent
  }
}

/// `of` without `prefix`, or None when `of` does not start with it.
export function stripPrefix(of: String, prefix: String): Option<String> {
  if (startsWith(of: of, prefix: prefix) == AffixPresent) {
    let encoded = bytes.fromUtf8(of: of)
    return Some(textOf(
      encoded: bytes.slice(of: encoded, from: rawUtf8ByteLength(of: prefix), to: bytes.length(of: encoded)),
    ))
  }
  return None
}

/// `of` without `suffix`, or None when `of` does not end with it.
export function stripSuffix(of: String, suffix: String): Option<String> {
  if (endsWith(of: of, suffix: suffix) == AffixPresent) {
    let encoded = bytes.fromUtf8(of: of)
    let end = minus(left: bytes.length(of: encoded), right: rawUtf8ByteLength(of: suffix))
    return Some(textOf(encoded: bytes.slice(of: encoded, from: 0, to: end)))
  }
  return None
}

/// Code-point index of the first `needle` starting at or after code point
/// `from`. `from` is clamped to [0, length]; an empty needle is found at the
/// clamped `from`.
export function indexOf(of: String, needle: String, from: Int): Option<Int> {
  let start = clamp(of: from, minimum: 0, maximum: rawLength(of: of))
  if (rawUtf8ByteLength(of: needle) == 0) {
    return Some(start)
  }
  let encoded = bytes.fromUtf8(of: of)
  return match bytes.indexOf(
    in: encoded,
    needle: bytes.fromUtf8(of: needle),
    from: rawUtf8ByteLength(of: rawSlice(of: of, from: 0, to: start)),
  ) {
    None => None,
    Some(found) => Some(codePointCount(encoded: encoded, end: found)),
  }
}

/// Code-point index of the last `needle`; an empty needle is found at `length`.
export function lastIndexOf(of: String, needle: String): Option<Int> {
  if (rawUtf8ByteLength(of: needle) == 0) {
    return Some(rawLength(of: of))
  }
  let encoded = bytes.fromUtf8(of: of)
  return match lastByteIndex(
    encoded: encoded,
    needle: bytes.fromUtf8(of: needle),
    from: 0,
    found: None,
  ) {
    None => None,
    Some(found) => Some(codePointCount(encoded: encoded, end: found)),
  }
}

export function trim(of: String): String {
  return trimEnd(of: trimStart(of: of))
}

export function trimStart(of: String): String {
  let encoded = bytes.fromUtf8(of: of)
  let length = bytes.length(of: encoded)
  return textOf(encoded: bytes.slice(
    of: encoded,
    from: skipWhitespace(encoded: encoded, at: 0, length: length),
    to: length,
  ))
}

export function trimEnd(of: String): String {
  let encoded = bytes.fromUtf8(of: of)
  return textOf(encoded: bytes.slice(
    of: encoded,
    from: 0,
    to: skipWhitespaceBackward(encoded: encoded, end: bytes.length(of: encoded)),
  ))
}

/// ECMAScript `split` on code points: an empty separator yields `chars`, and
/// empty leading, trailing and adjacent segments are kept ("" yields [""]).
export function split(of: String, separator: String): List<String> {
  if (rawUtf8ByteLength(of: separator) == 0) {
    return chars(of: of)
  }
  let encoded = bytes.fromUtf8(of: of)
  let needle = bytes.fromUtf8(of: separator)
  return list.reverse(of: splitSegments(
    encoded: encoded,
    needle: needle,
    size: bytes.length(of: needle),
    at: 0,
    reversed: [],
  ))
}

/// Lines separated by "\n" or "\r\n". A final terminator does not start another
/// line, so "" yields [] and "a\n" yields ["a"]. A lone "\r" is line content.
export function lines(of: String): List<String> {
  let encoded = bytes.fromUtf8(of: of)
  return list.reverse(of: lineSegments(
    encoded: encoded,
    newline: bytes.fromUtf8(of: "\n"),
    length: bytes.length(of: encoded),
    at: 0,
    reversed: [],
  ))
}

export function join(items: List<String>, separator: String): String {
  return match items {
    [] => "",
    [first, ...rest] => textOf(encoded: bytes.concatAll(chunks: list.reverse(of: joinChunks(
      items: rest,
      separator: bytes.fromUtf8(of: separator),
      reversed: [bytes.fromUtf8(of: first)],
    )))),
  }
}

/// Replace the first occurrence of `target`. An empty target matches at 0.
export function replace(of: String, target: String, with: String): String {
  if (rawUtf8ByteLength(of: target) == 0) {
    return rawConcat(left: with, right: of)
  }
  let encoded = bytes.fromUtf8(of: of)
  let needle = bytes.fromUtf8(of: target)
  return match bytes.indexOf(in: encoded, needle: needle, from: 0) {
    None => of,
    Some(found) => textOf(encoded: bytes.concatAll(chunks: [
      bytes.slice(of: encoded, from: 0, to: found),
      bytes.fromUtf8(of: with),
      bytes.slice(
        of: encoded,
        from: plus(left: found, right: bytes.length(of: needle)),
        to: bytes.length(of: encoded),
      ),
    ])),
  }
}

/// Replace every non-overlapping occurrence, scanning left to right. An empty
/// target matches before every code point and at the end.
export function replaceAll(of: String, target: String, with: String): String {
  if (rawUtf8ByteLength(of: target) == 0) {
    if (rawUtf8ByteLength(of: of) == 0) {
      return with
    }
    return rawConcat(
      left: rawConcat(left: with, right: join(items: chars(of: of), separator: with)),
      right: with,
    )
  }
  return join(items: split(of: of, separator: target), separator: with)
}

export function repeat(of: String, count: Int): Result<String, StringError> {
  if (count < 0) {
    return Err(NegativeCount)
  }
  let fits = match rawLength(of: of) * count {
    Ok(total) => total <= maxBuiltLength,
    Err(_) => false,
  }
  if (!fits) {
    return Err(ResultTooLong)
  }
  return Ok(textOf(encoded: repeatBytes(unit: bytes.fromUtf8(of: of), count: count)))
}

/// Pad on the left with `with` (repeated, then cut by code point) to `length`
/// code points. Unchanged when already long enough or `with` is "". Panics
/// when `length` exceeds 134217728 (2^27) code points.
export function padStart(of: String, length: Int, with: String): String {
  return rawConcat(left: padding(of: of, length: length, with: with), right: of)
}

/// Pad on the right; otherwise identical to `padStart`.
export function padEnd(of: String, length: Int, with: String): String {
  return rawConcat(left: of, right: padding(of: of, length: length, with: with))
}

/// One single-code-point string per code point.
export function chars(of: String): List<String> {
  let encoded = bytes.fromUtf8(of: of)
  return list.reverse(of: charSegments(
    encoded: encoded,
    length: bytes.length(of: encoded),
    at: 0,
    reversed: [],
  ))
}

/// Unicode scalar values of `of`, in order.
export function codePoints(of: String): List<Int> {
  let encoded = bytes.fromUtf8(of: of)
  return list.reverse(of: scalarValues(
    encoded: encoded,
    length: bytes.length(of: encoded),
    at: 0,
    reversed: [],
  ))
}

/// Inverse of `codePoints`. Panics when a value is not a Unicode scalar value.
export function fromCodePoints(of: List<Int>): String {
  return textOf(encoded: bytes.fromIntList(of: list.reverse(of: encodeScalars(rest: of, reversed: []))))
}

function textOf(encoded: Bytes): String {
  return match bytes.toUtf8(of: encoded) {
    Some(value) => value,
    None => panic("String UTF-8 boundary invariant"),
  }
}

function codePointCount(encoded: Bytes, end: Int): Int {
  return rawLength(of: textOf(encoded: bytes.slice(of: encoded, from: 0, to: end)))
}

type Spacing = | Whitespace | Visible

function spacing(of: Int): Spacing {
  return if ((of >= 9 && of <= 13) || of == 32 || of == 133 || of == 160
    || of == 5760 || (of >= 8192 && of <= 8202) || of == 8232
    || of == 8233 || of == 8239 || of == 8287 || of == 12288) {
    produce Whitespace
  } else {
    produce Visible
  }
}

function skipWhitespace(encoded: Bytes, at: Int, length: Int): Int {
  if (at >= length || spacing(of: scalarAt(encoded: encoded, at: at)) == Visible) {
    return at
  }
  return skipWhitespace(
    encoded: encoded,
    at: plus(left: at, right: utf8Width(lead: byteAt(encoded: encoded, at: at))),
    length: length,
  )
}

function skipWhitespaceBackward(encoded: Bytes, end: Int): Int {
  if (end <= 0) {
    return end
  }
  let start = codePointBoundary(encoded: encoded, at: minus(left: end, right: 1), length: end)
  if (spacing(of: scalarAt(encoded: encoded, at: start)) == Visible) {
    return end
  }
  return skipWhitespaceBackward(encoded: encoded, end: start)
}

function lastByteIndex(encoded: Bytes, needle: Bytes, from: Int, found: Option<Int>): Option<Int> {
  return match bytes.indexOf(in: encoded, needle: needle, from: from) {
    None => found,
    Some(at) => lastByteIndex(
      encoded: encoded,
      needle: needle,
      from: plus(left: at, right: 1),
      found: Some(at),
    ),
  }
}

function splitSegments(
  encoded: Bytes,
  needle: Bytes,
  size: Int,
  at: Int,
  reversed: List<String>,
): List<String> {
  return match bytes.indexOf(in: encoded, needle: needle, from: at) {
    None => list.prepend(
      item: textOf(encoded: bytes.slice(of: encoded, from: at, to: bytes.length(of: encoded))),
      onto: reversed,
    ),
    Some(found) => splitSegments(
      encoded: encoded,
      needle: needle,
      size: size,
      at: plus(left: found, right: size),
      reversed: list.prepend(
        item: textOf(encoded: bytes.slice(of: encoded, from: at, to: found)),
        onto: reversed,
      ),
    ),
  }
}

function lineSegments(
  encoded: Bytes,
  newline: Bytes,
  length: Int,
  at: Int,
  reversed: List<String>,
): List<String> {
  if (at >= length) {
    return reversed
  }
  return match bytes.indexOf(in: encoded, needle: newline, from: at) {
    None => list.prepend(
      item: textOf(encoded: bytes.slice(of: encoded, from: at, to: length)),
      onto: reversed,
    ),
    Some(found) => {
      let end = if (found > at && byteAt(encoded: encoded, at: minus(left: found, right: 1)) == 13) {
        produce minus(left: found, right: 1)
      } else {
        produce found
      }
      produce lineSegments(
        encoded: encoded,
        newline: newline,
        length: length,
        at: plus(left: found, right: 1),
        reversed: list.prepend(
          item: textOf(encoded: bytes.slice(of: encoded, from: at, to: end)),
          onto: reversed,
        ),
      )
    },
  }
}

function joinChunks(items: List<String>, separator: Bytes, reversed: List<Bytes>): List<Bytes> {
  return match items {
    [] => reversed,
    [item, ...rest] => joinChunks(
      items: rest,
      separator: separator,
      reversed: list.prepend(
        item: bytes.fromUtf8(of: item),
        onto: list.prepend(item: separator, onto: reversed),
      ),
    ),
  }
}

// Doubling keeps the work O(result) with O(log count) concatenations.
function repeatBytes(unit: Bytes, count: Int): Bytes {
  if (count == 0) {
    return bytes.empty
  }
  let half = repeatBytes(unit: unit, count: quotient(of: count, by: 2))
  let doubled = bytes.concat(left: half, right: half)
  return if (remainder(of: count, by: 2) == 1) {
    produce bytes.concat(left: doubled, right: unit)
  } else {
    produce doubled
  }
}

function padding(of: String, length: Int, with: String): String {
  let current = rawLength(of: of)
  let unit = rawLength(of: with)
  if (length <= current || unit == 0) {
    return ""
  }
  if (length > maxBuiltLength) {
    return panic("string padding length exceeds 134217728 code points")
  }
  let missing = minus(left: length, right: current)
  return rawConcat(
    left: textOf(encoded: repeatBytes(unit: bytes.fromUtf8(of: with), count: quotient(of: missing, by: unit))),
    right: rawSlice(of: with, from: 0, to: remainder(of: missing, by: unit)),
  )
}

function charSegments(encoded: Bytes, length: Int, at: Int, reversed: List<String>): List<String> {
  if (at >= length) {
    return reversed
  }
  let next = plus(left: at, right: utf8Width(lead: byteAt(encoded: encoded, at: at)))
  return charSegments(
    encoded: encoded,
    length: length,
    at: next,
    reversed: list.prepend(item: textOf(encoded: bytes.slice(of: encoded, from: at, to: next)), onto: reversed),
  )
}

function scalarValues(encoded: Bytes, length: Int, at: Int, reversed: List<Int>): List<Int> {
  if (at >= length) {
    return reversed
  }
  return scalarValues(
    encoded: encoded,
    length: length,
    at: plus(left: at, right: utf8Width(lead: byteAt(encoded: encoded, at: at))),
    reversed: list.prepend(item: scalarAt(encoded: encoded, at: at), onto: reversed),
  )
}

// Emits each scalar's UTF-8 bytes onto a reversed byte list.
function encodeScalars(rest: List<Int>, reversed: List<Int>): List<Int> {
  return match rest {
    [] => reversed,
    [value, ...tail] => {
      let scalar = if (value < 0 || value > 1114111 || (value >= 55296 && value <= 57343)) {
        produce panic("String code point must be a Unicode scalar value")
      } else {
        produce value
      }
      produce encodeScalars(rest: tail, reversed: if (scalar < 128) {
        produce list.prepend(item: scalar, onto: reversed)
      } else if (scalar < 2048) {
        produce prependAll(items: [
          plus(left: 192, right: quotient(of: scalar, by: 64)),
          plus(left: 128, right: remainder(of: scalar, by: 64)),
        ], onto: reversed)
      } else if (scalar < 65536) {
        produce prependAll(items: [
          plus(left: 224, right: quotient(of: scalar, by: 4096)),
          plus(left: 128, right: remainder(of: quotient(of: scalar, by: 64), by: 64)),
          plus(left: 128, right: remainder(of: scalar, by: 64)),
        ], onto: reversed)
      } else {
        produce prependAll(items: [
          plus(left: 240, right: quotient(of: scalar, by: 262144)),
          plus(left: 128, right: remainder(of: quotient(of: scalar, by: 4096), by: 64)),
          plus(left: 128, right: remainder(of: quotient(of: scalar, by: 64), by: 64)),
          plus(left: 128, right: remainder(of: scalar, by: 64)),
        ], onto: reversed)
      })
    },
  }
}

function prependAll(items: List<Int>, onto: List<Int>): List<Int> {
  return match items {
    [] => onto,
    [item, ...rest] => prependAll(items: rest, onto: list.prepend(item: item, onto: onto)),
  }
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

// Keep linear builder handoffs bounded, like the stdlib's base64 encoder.
// Chunks retain the context of the original input, never the converted text.
// This fixed-capacity writer uses the same managed storage transfer as bytes.
// uno:text/builder cannot be imported here: it itself depends on uno:string.
type =CaseBuffer = CaseBuffer(
  private storage: =Storage,
  private reservation: =Reservation,
  private at: Int,
  private capacity: Int,
)

extern "<stdlib.h>" for posix {
  type "size_t" as CaseSize(value: Int)
  function "malloc" as caseAllocate(capacity: CaseSize): =Storage
  function "free" as caseFree(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as CaseByte(value: Int)
  function "memset" as caseFill(destination: *Storage, value: CaseByte, count: CaseSize): void
}

type CaseMapping = | Lower | Upper

type CaseChunk = CaseChunk(encoded: Bytes, next: Int, precededByCased: PropertyMembership)

function rawToLowerCase(of: String): String {
  return caseMap(of: of, mapping: Lower)
}

function rawToUpperCase(of: String): String {
  return caseMap(of: of, mapping: Upper)
}

function caseMap(of: String, mapping: CaseMapping): String {
  let length = rawUtf8ByteLength(of: of)
  if (length == 0) { return of }
  let encoded = bytes.fromUtf8(of: of)
  // Code-point length is cached by the runtime. Equality with byte length
  // identifies all-ASCII text without consulting any Unicode tables.
  let encoding = rawLength(of: of) == length ? AsciiOnly : AnyUnicode
  let chunks = caseChunks(
    encoded: encoded, at: 0, length: length, encoding: encoding, mapping: mapping,
    precededByCased: PropertyAbsent, reversed: [],
  )
  return match bytes.toUtf8(of: bytes.concatAll(chunks: list.reverse(of: chunks))) {
    Some(value) => value,
    None => panic("Case mapping UTF-8 output invariant"),
  }
}

type TextEncoding =
  | AsciiOnly
  | AnyUnicode

function caseChunks(
  encoded: Bytes, at: Int, length: Int, encoding: TextEncoding, mapping: CaseMapping,
  precededByCased: PropertyMembership, reversed: List<Bytes>,
): List<Bytes> {
  if (at >= length) { return reversed }
  let end = if (minus(left: length, right: at) > 1024) {
    produce plus(left: at, right: 1024)
  } else { produce length }
  // Each input scalar expands to at most three times its UTF-8 length.
  // A final scalar can cross the nominal chunk boundary by three bytes.
  let span = minus(left: end, right: at)
  let capacity = if (encoding == AsciiOnly) {
    produce plus(left: span, right: 1)
  } else {
    let expanded = match span * 3 { Ok(value) => value, Err(_) => panic("Case mapping chunk size overflow") }
    produce plus(left: expanded, right: 10)
  }
  let =reservation = managedStorage.reserve(bytes: capacity)
  let =allocation = caseAllocate(capacity: CaseSize(value: capacity))
  let =builder = match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      caseFree(storage: missing)
      managedStorage.release(reservation: reservation)
      produce panic("Case mapping chunk allocation failed")
    },
    PresentStorage(=storage) => CaseBuffer(
      storage: storage, reservation: reservation, at: 0, capacity: capacity,
    ),
  }
  let chunk = if (encoding == AsciiOnly) {
    produce CaseChunk(
      encoded: caseAscii(encoded: encoded, at: at, end: end, mapping: mapping, builder: builder),
      next: end, precededByCased: PropertyAbsent,
    )
  } else {
    produce match mapping {
      Lower => lowercaseUnicode(
        encoded: encoded, at: at, end: end, length: length,
        precededByCased: precededByCased, builder: builder,
      ),
      Upper => uppercaseUnicode(encoded: encoded, at: at, end: end, builder: builder),
    }
  }
  return caseChunks(
    encoded: encoded, at: chunk.next, length: length, encoding: encoding, mapping: mapping,
    precededByCased: chunk.precededByCased,
    reversed: list.prepend(item: chunk.encoded, onto: reversed),
  )
}

function caseAscii(encoded: Bytes, at: Int, end: Int, mapping: CaseMapping, builder: =CaseBuffer): Bytes {
  if (at >= end) { return caseFinish(builder: builder) }
  let =next = caseAppendByte(builder: builder, byte: asciiCase(of: byteAt(encoded: encoded, at: at), mapping: mapping))
  return caseAscii(encoded: encoded, at: plus(left: at, right: 1), end: end, mapping: mapping, builder: next)
}

function asciiCase(of: Int, mapping: CaseMapping): Int {
  return match mapping {
    Lower => if (of >= 65 && of <= 90) { produce plus(left: of, right: 32) } else { produce of },
    Upper => if (of >= 97 && of <= 122) { produce minus(left: of, right: 32) } else { produce of },
  }
}

function lowercaseUnicode(
  encoded: Bytes, at: Int, end: Int, length: Int,
  precededByCased: PropertyMembership, builder: =CaseBuffer,
): CaseChunk {
  if (at >= end) {
    return CaseChunk(encoded: caseFinish(builder: builder), next: at, precededByCased: precededByCased)
  }
  let scalar = scalarAt(encoded: encoded, at: at)
  let next = plus(left: at, right: utf8Width(lead: byteAt(encoded: encoded, at: at)))
  let lowered = if (scalar == 931 && precededByCased == PropertyPresent && lowercaseFollowedByCased(encoded: encoded, at: next, length: length) == PropertyAbsent) {
    produce 962
  } else if (scalar < 128) {
    produce asciiCase(of: scalar, mapping: Lower)
  } else { produce caseTables.lowercaseScalar(of: scalar) }
  let =written = match caseTables.lowercaseExpansion(of: scalar) {
    None => caseAppendScalar(builder: builder, scalar: lowered),
    Some(expansion) => caseAppendExpansion(
      builder: builder, encoded: bytes.fromUtf8(of: expansion), at: 0,
      length: rawUtf8ByteLength(of: expansion),
    ),
  }
  // Case_Ignorable wins when a scalar has both properties (e.g. U+0345).
  let cased = if (caseTables.isCaseIgnorable(of: scalar) == PropertyPresent) {
    produce precededByCased
  } else { produce caseTables.isCased(of: scalar) }
  return lowercaseUnicode(
    encoded: encoded, at: next, end: end, length: length,
    precededByCased: cased, builder: written,
  )
}

// Uppercasing is context-free: no locale rules and no Final_Sigma analogue.
function uppercaseUnicode(encoded: Bytes, at: Int, end: Int, builder: =CaseBuffer): CaseChunk {
  if (at >= end) {
    return CaseChunk(encoded: caseFinish(builder: builder), next: at, precededByCased: PropertyAbsent)
  }
  let scalar = scalarAt(encoded: encoded, at: at)
  let next = plus(left: at, right: utf8Width(lead: byteAt(encoded: encoded, at: at)))
  let =written = match upperTables.uppercaseExpansion(of: scalar) {
    None => caseAppendScalar(
      builder: builder,
      scalar: if (scalar < 128) {
        produce asciiCase(of: scalar, mapping: Upper)
      } else { produce upperTables.uppercaseScalar(of: scalar) },
    ),
    Some(expansion) => caseAppendExpansion(
      builder: builder, encoded: bytes.fromUtf8(of: expansion), at: 0,
      length: rawUtf8ByteLength(of: expansion),
    ),
  }
  return uppercaseUnicode(encoded: encoded, at: next, end: end, builder: written)
}

function lowercaseFollowedByCased(encoded: Bytes, at: Int, length: Int): PropertyMembership {
  if (at >= length) { return PropertyAbsent }
  let scalar = scalarAt(encoded: encoded, at: at)
  if (caseTables.isCaseIgnorable(of: scalar) == PropertyPresent) {
    return lowercaseFollowedByCased(
      encoded: encoded,
      at: plus(left: at, right: utf8Width(lead: byteAt(encoded: encoded, at: at))),
      length: length,
    )
  }
  return caseTables.isCased(of: scalar)
}

/// Scalar value of the UTF-8 sequence starting at byte `at` (a boundary).
function scalarAt(encoded: Bytes, at: Int): Int {
  let lead = byteAt(encoded: encoded, at: at)
  if (lead < 128) { return lead }
  let width = utf8Width(lead: lead)
  let prefix = if (width == 2) { produce 192 } else if (width == 3) { produce 224 } else { produce 240 }
  return decodeScalar(
    encoded: encoded, at: plus(left: at, right: 1),
    remaining: minus(left: width, right: 1), value: minus(left: lead, right: prefix),
  )
}

function decodeScalar(encoded: Bytes, at: Int, remaining: Int, value: Int): Int {
  if (remaining == 0) { return value }
  let shifted = match value * 64 { Ok(found) => found, Err(_) => panic("String UTF-8 scalar overflow") }
  return decodeScalar(
    encoded: encoded, at: plus(left: at, right: 1), remaining: minus(left: remaining, right: 1),
    value: plus(left: shifted, right: minus(left: byteAt(encoded: encoded, at: at), right: 128)),
  )
}

function caseFinish(builder: =CaseBuffer): Bytes {
  let CaseBuffer(=storage, =reservation, at, _) = builder
  caseFill(destination: *storage atBytes at, value: CaseByte(value: 0), count: CaseSize(value: 1))
  return bytes.adoptStorage(storage: storage, initializedBytes: at, reservation: reservation)
}

function caseAppendByte(builder: =CaseBuffer, byte: Int): =CaseBuffer {
  let CaseBuffer(=storage, =reservation, at, capacity) = builder
  if (byte < 0 || byte > 255 || at >= minus(left: capacity, right: 1)) {
    caseFree(storage: storage)
    managedStorage.release(reservation: reservation)
    return panic("Case mapping byte or chunk capacity invariant")
  }
  caseFill(destination: *storage atBytes at, value: CaseByte(value: byte), count: CaseSize(value: 1))
  return CaseBuffer(storage: storage, reservation: reservation, at: plus(left: at, right: 1), capacity: capacity)
}

function caseAppendScalar(builder: =CaseBuffer, scalar: Int): =CaseBuffer {
  if (scalar < 128) { return caseAppendByte(builder: builder, byte: scalar) }
  let width = if (scalar < 2048) { produce 2 } else if (scalar < 65536) { produce 3 } else { produce 4 }
  let divisor = if (width == 2) { produce 64 } else if (width == 3) { produce 4096 } else { produce 262144 }
  let prefix = if (width == 2) { produce 192 } else if (width == 3) { produce 224 } else { produce 240 }
  let =first = caseAppendByte(
    builder: builder, byte: plus(left: prefix, right: quotient(of: scalar, by: divisor)),
  )
  return caseAppendContinuation(builder: first, scalar: scalar, divisor: quotient(of: divisor, by: 64))
}

function caseAppendExpansion(builder: =CaseBuffer, encoded: Bytes, at: Int, length: Int): =CaseBuffer {
  if (at >= length) { return builder }
  let =next = caseAppendByte(builder: builder, byte: byteAt(encoded: encoded, at: at))
  return caseAppendExpansion(builder: next, encoded: encoded, at: plus(left: at, right: 1), length: length)
}

function caseAppendContinuation(builder: =CaseBuffer, scalar: Int, divisor: Int): =CaseBuffer {
  let =next = caseAppendByte(
    builder: builder,
    byte: plus(left: 128, right: remainder(of: quotient(of: scalar, by: divisor), by: 64)),
  )
  if (divisor == 1) { return next }
  return caseAppendContinuation(builder: next, scalar: scalar, divisor: quotient(of: divisor, by: 64))
}
