// WHATWG application/x-www-form-urlencoded parsing and serialization, the
// semantics of `URLSearchParams` that upstream relies on for `searchParams`,
// variant URLs (`?color=Blue&size=S%2FM`) and the search form. Shared by the
// native server and the browser so both produce byte-identical URLs.
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:list" as list
import "uno:string" as string
import "uno:int" as int
import "uno:u8" as u8
import { Keep, Drop } from "uno:core"

/// One name/value pair in document order (names may repeat).
export type Pair = Pair(name: String, value: String)

export type PathError = PathError(message: String)

/// `new URLSearchParams(input)` for a query without its leading `?`.
export function parse(query: String): List<Pair> {
  let input = bytes.fromUtf8(of: query)
  return list.reverse(of: parseFrom(input: input, start: 0, at: 0, reversed: []))
}

function parseFrom(input: Bytes, start: Int, at: Int, reversed: List<Pair>): List<Pair> {
  let end = bytes.length(of: input)
  if (at >= end) {
    return start == at ? reversed : list.prepend(item: pair(sequence: bytes.slice(of: input, from: start, to: at)), onto: reversed)
  }
  let next = step(at: at)
  if (byteAt(input: input, at: at) == 38) {
    let collected = start == at ? reversed : list.prepend(item: pair(sequence: bytes.slice(of: input, from: start, to: at)), onto: reversed)
    return parseFrom(input: input, start: next, at: next, reversed: collected)
  }
  return parseFrom(input: input, start: start, at: next, reversed: reversed)
}

function pair(sequence: Bytes): Pair {
  return match bytes.indexOf(in: sequence, needle: bytes.u8(of: 61), from: 0) {
    None => Pair(name: decodePart(input: sequence), value: ""),
    Some(at) => Pair(
      name: decodePart(input: bytes.slice(of: sequence, from: 0, to: at)),
      value: decodePart(input: bytes.slice(of: sequence, from: step(at: at), to: bytes.length(of: sequence))),
    ),
  }
}

/// `+` becomes a space, valid `%HH` escapes become bytes (invalid ones stay
/// literal), and the bytes are UTF-8 decoded with U+FFFD replacement.
function decodePart(input: Bytes): String {
  let decoded = bytes.fromIntList(of: list.reverse(of: unescape(input: input, at: 0, reversed: [], plusMeaning: PlusIsSpace)))
  return utf8Lossy(input: decoded)
}

/// Form values encode a space as `+`; path segments do not.
type PlusMeaning =
  | PlusIsSpace
  | PlusIsLiteral

function unescape(input: Bytes, at: Int, reversed: List<Int>, plusMeaning: PlusMeaning): List<Int> {
  let end = bytes.length(of: input)
  if (at >= end) {
    return reversed
  }
  let value = byteAt(input: input, at: at)
  let next = step(at: at)
  if (plusMeaning == PlusIsSpace && value == 43) {
    return unescape(input: input, at: next, reversed: list.prepend(item: 32, onto: reversed), plusMeaning: plusMeaning)
  }
  if (value == 37 && plus(left: at, right: 2) < end) {
    let high = hexValue(byte: byteAt(input: input, at: next))
    let low = hexValue(byte: byteAt(input: input, at: step(at: next)))
    return match high {
      Some(h) => match low {
        Some(l) => unescape(input: input, at: step(at: step(at: next)), reversed: list.prepend(item: plus(left: times(left: h, right: 16), right: l), onto: reversed), plusMeaning: plusMeaning),
        None => unescape(input: input, at: next, reversed: list.prepend(item: value, onto: reversed), plusMeaning: plusMeaning),
      },
      None => unescape(input: input, at: next, reversed: list.prepend(item: value, onto: reversed), plusMeaning: plusMeaning),
    }
  }
  return unescape(input: input, at: next, reversed: list.prepend(item: value, onto: reversed), plusMeaning: plusMeaning)
}

/// Percent-decode one path segment strictly (as `decodeURIComponent`):
/// malformed escapes or invalid UTF-8 are errors, `+` stays literal.
export function decodePathSegment(segment: String): Result<String, PathError> {
  let input = bytes.fromUtf8(of: segment)
  if (strictEscapes(input: input, at: 0) == BadEscape) {
    return Err(PathError(message: "malformed percent escape in path segment"))
  }
  let decoded = bytes.fromIntList(of: list.reverse(of: unescape(input: input, at: 0, reversed: [], plusMeaning: PlusIsLiteral)))
  return match bytes.toUtf8(of: decoded) {
    None => Err(PathError(message: "percent escapes in path segment are not valid UTF-8")),
    Some(value) => Ok(value),
  }
}

type EscapeCheck = | EscapesValid | BadEscape

function strictEscapes(input: Bytes, at: Int): EscapeCheck {
  let end = bytes.length(of: input)
  if (at >= end) {
    return EscapesValid
  }
  if (byteAt(input: input, at: at) != 37) {
    return strictEscapes(input: input, at: step(at: at))
  }
  if (plus(left: at, right: 2) >= end) {
    return BadEscape
  }
  let high = hexValue(byte: byteAt(input: input, at: step(at: at)))
  let low = hexValue(byte: byteAt(input: input, at: step(at: step(at: at))))
  return match high {
    None => BadEscape,
    Some(_) => match low {
      None => BadEscape,
      Some(_) => strictEscapes(input: input, at: step(at: step(at: step(at: at)))),
    },
  }
}

/// `URLSearchParams.prototype.toString()`.
export function serialize(pairs: List<Pair>): String {
  return match pairs {
    [] => "",
    [first, ...rest] => list.fold(
      over: rest,
      from: encodeComponent(value: first.name) + "=" + encodeComponent(value: first.value),
      with: (text: String, item: Pair) => text + "&" + encodeComponent(value: item.name) + "=" + encodeComponent(value: item.value),
    ),
  }
}

/// `params.set(name, value)`: replaces the first pair named `name` in place
/// and removes the later ones, or appends a new pair.
export function set(pairs: List<Pair>, name: String, value: String): List<Pair> {
  return match firstValue(pairs: pairs, name: name) {
    None => list.append(item: Pair(name: name, value: value), onto: pairs),
    Some(_) => replaceFirst(rest: pairs, name: name, value: value),
  }
}

function replaceFirst(rest: List<Pair>, name: String, value: String): List<Pair> {
  return match rest {
    [] => [],
    [first, ...tail] => first.name == name
      ? list.prepend(item: Pair(name: name, value: value), onto: list.filter(over: tail, where: (other: Pair) => other.name == name ? Drop : Keep))
      : list.prepend(item: first, onto: replaceFirst(rest: tail, name: name, value: value)),
  }
}

/// `params.get(name)`: the first value, if any.
export function firstValue(pairs: List<Pair>, name: String): Option<String> {
  return match pairs {
    [] => None,
    [first, ...rest] => first.name == name ? Some(first.value) : firstValue(pairs: rest, name: name),
  }
}

/// `params.getAll(name)`.
export function allValues(pairs: List<Pair>, name: String): List<String> {
  return list.map(over: list.filter(over: pairs, where: (pair: Pair) => pair.name == name ? Keep : Drop), transform: (pair: Pair) => pair.value)
}

/// The application/x-www-form-urlencoded byte serializer.
export function encodeComponent(value: String): String {
  let input = bytes.fromUtf8(of: value)
  return encodeFrom(input: input, at: 0, output: "")
}

function encodeFrom(input: Bytes, at: Int, output: String): String {
  if (at >= bytes.length(of: input)) {
    return output
  }
  let value = byteAt(input: input, at: at)
  let piece = value == 32 ? "+" : unreserved(byte: value) == Literal ? string.fromCodePoint(of: value) : "%" + hexDigit(value: div16(value: value)) + hexDigit(value: rem16(value: value))
  return encodeFrom(input: input, at: step(at: at), output: output + piece)
}

type ByteClass = | Literal | Escaped

function unreserved(byte: Int): ByteClass {
  if (byte == 42 || byte == 45 || byte == 46 || byte == 95) {
    return Literal
  }
  if ((byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)) {
    return Literal
  }
  return Escaped
}

let hexDigits: List<String> = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F"]

function hexDigit(value: Int): String {
  return match list.head(of: list.reverse(of: dropFirst(items: hexDigits, count: value))) {
    None => panic("hex digit out of range"),
    Some(_) => match list.head(of: dropFirst(items: hexDigits, count: value)) {
      None => panic("hex digit out of range"),
      Some(digit) => digit,
    },
  }
}

function dropFirst(items: List<String>, count: Int): List<String> {
  if (count <= 0) {
    return items
  }
  return match items {
    [] => [],
    [_, ...rest] => dropFirst(items: rest, count: match count - 1 | Ok(value) => value | Err(_) => 0),
  }
}

function hexValue(byte: Int): Option<Int> {
  if (byte >= 48 && byte <= 57) {
    return Some(minus(left: byte, right: 48))
  }
  if (byte >= 65 && byte <= 70) {
    return Some(minus(left: byte, right: 55))
  }
  if (byte >= 97 && byte <= 102) {
    return Some(minus(left: byte, right: 87))
  }
  return None
}

/// WHATWG "UTF-8 decode without BOM": each maximal invalid subpart becomes
/// U+FFFD. Valid input takes the strict fast path.
export function utf8Lossy(input: Bytes): String {
  return match bytes.toUtf8(of: input) {
    Some(text) => text,
    None => decodeLossy(input: input, at: 0, output: ""),
  }
}

function decodeLossy(input: Bytes, at: Int, output: String): String {
  let end = bytes.length(of: input)
  if (at >= end) {
    return output
  }
  let first = byteAt(input: input, at: at)
  if (first < 128) {
    return decodeLossy(input: input, at: step(at: at), output: output + string.fromCodePoint(of: first))
  }
  let shape = leadShape(byte: first)
  return match shape {
    Invalid => decodeLossy(input: input, at: step(at: at), output: output + "\u{FFFD}"),
    Lead(needed, initial, lower, upper) => continuation(input: input, at: step(at: at), needed: needed, codePoint: initial, lower: lower, upper: upper, output: output),
  }
}

type LeadShape = | Invalid | Lead(needed: Int, initial: Int, lower: Int, upper: Int)

function leadShape(byte: Int): LeadShape {
  if (byte >= 194 && byte <= 223) {
    return Lead(needed: 1, initial: minus(left: byte, right: 192), lower: 128, upper: 191)
  }
  if (byte >= 224 && byte <= 239) {
    let lower = byte == 224 ? 160 : 128
    let upper = byte == 237 ? 159 : 191
    return Lead(needed: 2, initial: minus(left: byte, right: 224), lower: lower, upper: upper)
  }
  if (byte >= 240 && byte <= 244) {
    let lower = byte == 240 ? 144 : 128
    let upper = byte == 244 ? 143 : 191
    return Lead(needed: 3, initial: minus(left: byte, right: 240), lower: lower, upper: upper)
  }
  return Invalid
}

function continuation(input: Bytes, at: Int, needed: Int, codePoint: Int, lower: Int, upper: Int, output: String): String {
  if (needed == 0) {
    return decodeLossy(input: input, at: at, output: output + string.fromCodePoint(of: codePoint))
  }
  if (at >= bytes.length(of: input)) {
    return output + "\u{FFFD}"
  }
  let value = byteAt(input: input, at: at)
  if (value < lower || value > upper) {
    // The offending byte is reprocessed as a potential lead byte.
    return decodeLossy(input: input, at: at, output: output + "\u{FFFD}")
  }
  return continuation(
    input: input,
    at: step(at: at),
    needed: minus(left: needed, right: 1),
    codePoint: plus(left: times(left: codePoint, right: 64), right: minus(left: value, right: 128)),
    lower: 128,
    upper: 191,
    output: output,
  )
}

function byteAt(input: Bytes, at: Int): Int {
  return match bytes.get(of: input, at: at) {
    None => panic("byte index out of range"),
    Some(value) => u8.toInt(of: value),
  }
}

// Bounded index arithmetic: inputs are request lines limited to 8 KiB.
function step(at: Int): Int {
  return plus(left: at, right: 1)
}

function plus(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => panic("bounded index arithmetic overflow")
}

function minus(left: Int, right: Int): Int {
  return match left - right | Ok(value) => value | Err(_) => panic("bounded index arithmetic overflow")
}

function times(left: Int, right: Int): Int {
  return match left * right | Ok(value) => value | Err(_) => panic("bounded index arithmetic overflow")
}

function div16(value: Int): Int {
  return match value / 16 | Ok(found) => found | Err(_) => panic("division by a non-zero constant")
}

function rem16(value: Int): Int {
  return match value % 16 | Ok(found) => found | Err(_) => panic("remainder by a non-zero constant")
}
