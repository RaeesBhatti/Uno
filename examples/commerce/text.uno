// String operations upstream gets from JavaScript and `uno:string` does not
// provide: case mapping, whitespace splitting and `parseInt`. Shared by the
// native server and the browser so both produce identical results.
import "uno:string" as string
import "uno:bytes" as bytes
import "uno:list" as list
import "uno:int" as int

/// `String.prototype.toLowerCase`. INTERIM: maps ASCII A-Z only, because
/// `uno:string` has no Unicode case mapping yet (toolchain request R2). Every
/// fixture string that is lowercased (titles, descriptions, tags, option
/// names) is ASCII, so only non-ASCII search queries can differ from upstream.
export function toLowerCase(of: String): String {
  let input = bytes.fromUtf8(of: of)
  let lowered = bytes.fromIntList(of: list.map(over: bytes.toIntList(of: input), transform: (value: Int) => value >= 65 && value <= 90 ? lowerByte(value: value) : value))
  // Only ASCII bytes change, so the UTF-8 sequence stays valid.
  return match bytes.toUtf8(of: lowered) {
    Some(text) => text,
    None => panic("ASCII case mapping preserves UTF-8"),
  }
}

function lowerByte(value: Int): Int {
  return match value + 32 | Ok(lower) => lower | Err(_) => panic("byte arithmetic")
}

export type Whitespace = | IsWhitespace | NotWhitespace

/// ECMAScript `\s`: WhiteSpace and LineTerminator code points.
export function classify(character: String): Whitespace {
  return match character {
    "\u{9}" | "\u{A}" | "\u{B}" | "\u{C}" | "\u{D}" | " " | "\u{A0}" | "\u{1680}" => IsWhitespace,
    "\u{2000}" | "\u{2001}" | "\u{2002}" | "\u{2003}" | "\u{2004}" | "\u{2005}" | "\u{2006}" => IsWhitespace,
    "\u{2007}" | "\u{2008}" | "\u{2009}" | "\u{200A}" | "\u{2028}" | "\u{2029}" | "\u{202F}" => IsWhitespace,
    "\u{205F}" | "\u{3000}" | "\u{FEFF}" => IsWhitespace,
    _ => NotWhitespace,
  }
}

/// `value.split(/\s+/).filter(Boolean)`.
export function words(of: String): List<String> {
  return list.reverse(of: wordsFrom(value: of, at: 0, length: string.length(of: of), start: 0, reversed: []))
}

function wordsFrom(value: String, at: Int, length: Int, start: Int, reversed: List<String>): List<String> {
  if (at >= length) {
    return start < at ? list.prepend(item: string.slice(of: value, from: start, to: at), onto: reversed) : reversed
  }
  let next = step(at: at)
  return match classify(character: string.slice(of: value, from: at, to: next)) {
    NotWhitespace => wordsFrom(value: value, at: next, length: length, start: start, reversed: reversed),
    IsWhitespace => wordsFrom(
      value: value,
      at: next,
      length: length,
      start: next,
      reversed: start < at ? list.prepend(item: string.slice(of: value, from: start, to: at), onto: reversed) : reversed,
    ),
  }
}

/// `parseInt(value, 10)` for safe integers: leading whitespace, an optional
/// sign and the longest run of decimal digits. `None` is `NaN` (no digits);
/// values beyond the safe integer range are also `None`.
export function parseInteger(of: String): Option<Int> {
  let length = string.length(of: of)
  let start = skipWhitespace(value: of, at: 0, length: length)
  let sign = string.slice(of: of, from: start, to: step(at: start))
  let negative = sign == "-"
  let digitsStart = sign == "-" || sign == "+" ? step(at: start) : start
  let digitsEnd = digitRun(value: of, at: digitsStart, length: length)
  if (digitsEnd == digitsStart) {
    return None
  }
  return match int.fromString(of: string.slice(of: of, from: digitsStart, to: digitsEnd)) {
    Err(_) => None,
    Ok(magnitude) => negative ? negated(value: magnitude) : Some(magnitude),
  }
}

function negated(value: Int): Option<Int> {
  return match 0 - value {
    Err(_) => None,
    Ok(result) => Some(result),
  }
}

function skipWhitespace(value: String, at: Int, length: Int): Int {
  if (at >= length) {
    return at
  }
  let next = step(at: at)
  return match classify(character: string.slice(of: value, from: at, to: next)) {
    IsWhitespace => skipWhitespace(value: value, at: next, length: length),
    NotWhitespace => at,
  }
}

function digitRun(value: String, at: Int, length: Int): Int {
  if (at >= length) {
    return at
  }
  let next = step(at: at)
  return match string.slice(of: value, from: at, to: next) {
    "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" => digitRun(value: value, at: next, length: length),
    _ => at,
  }
}

/// `String.prototype.trim`.
export function trim(of: String): String {
  let length = string.length(of: of)
  let start = skipWhitespace(value: of, at: 0, length: length)
  let end = trimEnd(value: of, end: length, start: start)
  return string.slice(of: of, from: start, to: end)
}

function trimEnd(value: String, end: Int, start: Int): Int {
  if (end <= start) {
    return start
  }
  let last = match end - 1 | Ok(found) => found | Err(_) => panic("string index underflow")
  return match classify(character: string.slice(of: value, from: last, to: end)) {
    IsWhitespace => trimEnd(value: value, end: last, start: start),
    NotWhitespace => end,
  }
}

export type Prefix = | HasPrefix(rest: String) | NoPrefix

/// `value.startsWith(prefix)`, returning the remainder.
export function stripPrefix(of: String, prefix: String): Prefix {
  let size = string.length(of: prefix)
  let total = string.length(of: of)
  if (size > total) {
    return NoPrefix
  }
  return string.slice(of: of, from: 0, to: size) == prefix ? HasPrefix(rest: string.slice(of: of, from: size, to: total)) : NoPrefix
}

/// `value.split(separator)` for a one-character separator.
export function split(of: String, separator: String): List<String> {
  return list.reverse(of: splitFrom(value: of, separator: separator, at: 0, length: string.length(of: of), start: 0, reversed: []))
}

function splitFrom(value: String, separator: String, at: Int, length: Int, start: Int, reversed: List<String>): List<String> {
  if (at >= length) {
    return list.prepend(item: string.slice(of: value, from: start, to: at), onto: reversed)
  }
  let next = step(at: at)
  if (string.slice(of: value, from: at, to: next) == separator) {
    return splitFrom(value: value, separator: separator, at: next, length: length, start: next, reversed: list.prepend(item: string.slice(of: value, from: start, to: at), onto: reversed))
  }
  return splitFrom(value: value, separator: separator, at: next, length: length, start: start, reversed: reversed)
}

/// Strings are bounded by request and fixture limits far below 2^53.
function step(at: Int): Int {
  return match at + 1 | Ok(value) => value | Err(_) => panic("string index overflow")
}
