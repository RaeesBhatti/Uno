// uno:string — string operations + operator protocol (R-OP-OVERLOAD / R-TEMPLATE-TOSTRING).

import { type Ordering, Less, Equal, Greater } from "uno:core"
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:list" as list
import "uno:managed_storage" as managedStorage
import { type =Storage, type =Reservation, NullStorage, PresentStorage } from "uno:managed_storage"
import "file:./case_tables.uno" as caseTables
import { type PropertyMembership, PropertyPresent, PropertyAbsent } from "file:./case_tables.uno"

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
  toLowerCase as rawToLowerCase
}

/// Unicode 17.0 Default Case Conversion, including Final_Sigma and expansions.
/// Locale-independent, with the semantics of ECMAScript String.toLowerCase.
export function toLowerCase(of: String): String {
  return rawToLowerCase(of: of)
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

// Keep linear builder handoffs bounded, like the stdlib's base64 encoder.
// Chunks retain the context of the original input, never the converted text.
// This fixed-capacity writer uses the same managed storage transfer as bytes.
// text_builder cannot be imported here: it itself depends on uno:string.
type =LowercaseBuffer = LowercaseBuffer(
  private storage: =Storage,
  private reservation: =Reservation,
  private at: Int,
  private capacity: Int,
)

extern "<stdlib.h>" for posix {
  type "size_t" as LowercaseSize(value: Int)
  function "malloc" as lowercaseAllocate(capacity: LowercaseSize): =Storage
  function "free" as lowercaseFree(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as LowercaseByte(value: Int)
  type "void *" as LowercaseWriteObservation
  function "memset" as lowercaseFill(destination: *Storage, value: LowercaseByte, count: LowercaseSize): LowercaseWriteObservation
}

type LowercaseChunk = LowercaseChunk(encoded: Bytes, next: Int, precededByCased: Bool)

function rawToLowerCase(of: String): String {
  let length = rawUtf8ByteLength(of: of)
  if (length == 0) { return of }
  let encoded = bytes.fromUtf8(of: of)
  // Code-point length is cached by the runtime. Equality with byte length
  // identifies all-ASCII text without consulting any Unicode tables.
  let ascii = rawLength(of: of) == length
  let chunks = lowercaseChunks(
    encoded: encoded, at: 0, length: length, ascii: ascii,
    precededByCased: false, reversed: [],
  )
  return match bytes.toUtf8(of: bytes.concatAll(chunks: list.reverse(of: chunks))) {
    Some(value) => value,
    None => panic("Lowercase UTF-8 output invariant"),
  }
}

function lowercaseChunks(
  encoded: Bytes, at: Int, length: Int, ascii: Bool,
  precededByCased: Bool, reversed: List<Bytes>,
): List<Bytes> {
  if (at >= length) { return reversed }
  let end = if (minus(left: length, right: at) > 1024) {
    produce plus(left: at, right: 1024)
  } else { produce length }
  // Each input scalar expands to at most three times its UTF-8 length.
  // A final scalar can cross the nominal chunk boundary by three bytes.
  let span = minus(left: end, right: at)
  let capacity = if (ascii) {
    produce plus(left: span, right: 1)
  } else {
    let expanded = match span * 3 { Ok(value) => value, Err(_) => panic("Lowercase chunk size overflow") }
    produce plus(left: expanded, right: 10)
  }
  let =reservation = managedStorage.reserve(bytes: capacity)
  let =allocation = lowercaseAllocate(capacity: LowercaseSize(value: capacity))
  let =builder = match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      lowercaseFree(storage: missing)
      managedStorage.release(reservation: reservation)
      produce panic("Lowercase chunk allocation failed")
    },
    PresentStorage(=storage) => LowercaseBuffer(
      storage: storage, reservation: reservation, at: 0, capacity: capacity,
    ),
  }
  let chunk = if (ascii) {
    produce LowercaseChunk(
      encoded: lowercaseAscii(encoded: encoded, at: at, end: end, builder: builder),
      next: end, precededByCased: false,
    )
  } else {
    produce lowercaseUnicode(
      encoded: encoded, at: at, end: end, length: length,
      precededByCased: precededByCased, builder: builder,
    )
  }
  return lowercaseChunks(
    encoded: encoded, at: chunk.next, length: length, ascii: ascii,
    precededByCased: chunk.precededByCased,
    reversed: list.prepend(item: chunk.encoded, onto: reversed),
  )
}

function lowercaseAscii(encoded: Bytes, at: Int, end: Int, builder: =LowercaseBuffer): Bytes {
  if (at >= end) { return lowercaseFinish(builder: builder) }
  let value = byteAt(encoded: encoded, at: at)
  let lowered = if (value >= 65 && value <= 90) {
    produce plus(left: value, right: 32)
  } else { produce value }
  let =next = lowercaseAppendByte(builder: builder, byte: lowered)
  return lowercaseAscii(encoded: encoded, at: plus(left: at, right: 1), end: end, builder: next)
}

function lowercaseUnicode(
  encoded: Bytes, at: Int, end: Int, length: Int,
  precededByCased: Bool, builder: =LowercaseBuffer,
): LowercaseChunk {
  if (at >= end) {
    return LowercaseChunk(encoded: lowercaseFinish(builder: builder), next: at, precededByCased: precededByCased)
  }
  let scalar = lowercaseScalarAt(encoded: encoded, at: at)
  let next = plus(left: at, right: utf8Width(lead: byteAt(encoded: encoded, at: at)))
  let lowered = if (scalar == 931 && precededByCased && lowercaseFollowedByCased(encoded: encoded, at: next, length: length) == PropertyAbsent) {
    produce 962
  } else if (scalar < 128) {
    produce if (scalar >= 65 && scalar <= 90) { produce plus(left: scalar, right: 32) } else { produce scalar }
  } else { produce caseTables.lowercaseScalar(of: scalar) }
  let =written = match caseTables.lowercaseExpansion(of: scalar) {
    None => if (lowered < 128) {
      produce lowercaseAppendByte(builder: builder, byte: lowered)
    } else {
      let width = if (lowered < 2048) { produce 2 } else if (lowered < 65536) { produce 3 } else { produce 4 }
      let divisor = if (width == 2) { produce 64 } else if (width == 3) { produce 4096 } else { produce 262144 }
      let prefix = if (width == 2) { produce 192 } else if (width == 3) { produce 224 } else { produce 240 }
      let =first = lowercaseAppendByte(
        builder: builder, byte: plus(left: prefix, right: quotient(of: lowered, by: divisor)),
      )
      produce lowercaseAppendContinuation(builder: first, scalar: lowered, divisor: quotient(of: divisor, by: 64))
    },
    Some(expansion) => lowercaseAppendExpansion(
      builder: builder, encoded: bytes.fromUtf8(of: expansion), at: 0,
      length: rawUtf8ByteLength(of: expansion),
    ),
  }
  // Case_Ignorable wins when a scalar has both properties (e.g. U+0345).
  let cased = if (caseTables.isCaseIgnorable(of: scalar) == PropertyPresent) {
    produce precededByCased
  } else { produce caseTables.isCased(of: scalar) == PropertyPresent }
  return lowercaseUnicode(
    encoded: encoded, at: next, end: end, length: length,
    precededByCased: cased, builder: written,
  )
}

function lowercaseFollowedByCased(encoded: Bytes, at: Int, length: Int): PropertyMembership {
  if (at >= length) { return PropertyAbsent }
  let scalar = lowercaseScalarAt(encoded: encoded, at: at)
  if (caseTables.isCaseIgnorable(of: scalar) == PropertyPresent) {
    return lowercaseFollowedByCased(
      encoded: encoded,
      at: plus(left: at, right: utf8Width(lead: byteAt(encoded: encoded, at: at))),
      length: length,
    )
  }
  return caseTables.isCased(of: scalar)
}

function lowercaseScalarAt(encoded: Bytes, at: Int): Int {
  let lead = byteAt(encoded: encoded, at: at)
  if (lead < 128) { return lead }
  let width = utf8Width(lead: lead)
  let prefix = if (width == 2) { produce 192 } else if (width == 3) { produce 224 } else { produce 240 }
  return lowercaseDecode(
    encoded: encoded, at: plus(left: at, right: 1),
    remaining: minus(left: width, right: 1), value: minus(left: lead, right: prefix),
  )
}

function lowercaseDecode(encoded: Bytes, at: Int, remaining: Int, value: Int): Int {
  if (remaining == 0) { return value }
  let shifted = match value * 64 { Ok(found) => found, Err(_) => panic("Lowercase UTF-8 scalar overflow") }
  return lowercaseDecode(
    encoded: encoded, at: plus(left: at, right: 1), remaining: minus(left: remaining, right: 1),
    value: plus(left: shifted, right: minus(left: byteAt(encoded: encoded, at: at), right: 128)),
  )
}

function lowercaseFinish(builder: =LowercaseBuffer): Bytes {
  let LowercaseBuffer(=storage, =reservation, at, _) = builder
  lowercaseFill(destination: *storage atBytes at, value: LowercaseByte(value: 0), count: LowercaseSize(value: 1))
  return bytes.adoptStorage(storage: storage, initializedBytes: at, reservation: reservation)
}

function lowercaseAppendByte(builder: =LowercaseBuffer, byte: Int): =LowercaseBuffer {
  let LowercaseBuffer(=storage, =reservation, at, capacity) = builder
  if (byte < 0 || byte > 255 || at >= minus(left: capacity, right: 1)) {
    lowercaseFree(storage: storage)
    managedStorage.release(reservation: reservation)
    return panic("Lowercase byte or chunk capacity invariant")
  }
  lowercaseFill(destination: *storage atBytes at, value: LowercaseByte(value: byte), count: LowercaseSize(value: 1))
  return LowercaseBuffer(storage: storage, reservation: reservation, at: plus(left: at, right: 1), capacity: capacity)
}

function lowercaseAppendExpansion(builder: =LowercaseBuffer, encoded: Bytes, at: Int, length: Int): =LowercaseBuffer {
  if (at >= length) { return builder }
  let =next = lowercaseAppendByte(builder: builder, byte: byteAt(encoded: encoded, at: at))
  return lowercaseAppendExpansion(builder: next, encoded: encoded, at: plus(left: at, right: 1), length: length)
}

function lowercaseAppendContinuation(builder: =LowercaseBuffer, scalar: Int, divisor: Int): =LowercaseBuffer {
  let =next = lowercaseAppendByte(
    builder: builder,
    byte: plus(left: 128, right: remainder(of: quotient(of: scalar, by: divisor), by: 64)),
  )
  if (divisor == 1) { return next }
  return lowercaseAppendContinuation(builder: next, scalar: scalar, divisor: quotient(of: divisor, by: 64))
}
