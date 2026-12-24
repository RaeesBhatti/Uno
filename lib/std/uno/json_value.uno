// uno:json_value — explicit dynamic JSON trees for genuinely unknown shapes.

import "uno:dict" as dict
import "uno:bytes" as bytes
import "uno:float" as float
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string
import { type DecodeError, DecodeError, type EncodeError, EncodeError } from "uno:core"
import { type Dict, Entry } from "uno:dict"
import { type Bytes } from "uno:bytes"

/// Closed JSON data model. Prefer a typed `Schema<T>` and `uno:json` whenever
/// the wire shape is known.
export type Value =
  | JsonNull
  | JsonBool(Bool)
  | JsonInt(Int)
  | JsonFloat(Float)
  | JsonString(String)
  | JsonArray(List<Value>)
  | JsonObject(Dict<String, Value>)

// JSON syntax and tree traversal are ordinary Uno. Strings are copied as whole
// runs: libc finds the next byte that JSON escapes, and only exact decimal
// conversion remains another host primitive.
extern "<string.h>" for posix {
  type "size_t" as RunLength(value: Int)
  function "strcspn" as hostRunLength(source: *String, stops: *String): RunLength
}

type Parsed<T> = Parsed(value: T, at: Int)
type ParsedHex = ParsedHex(value: Int, at: Int)
type JsonSource = JsonSource(text: String, bytes: Bytes, length: Int)
type IntegerScan = IntegerScan(at: Int, magnitude: Option<Int>)
type LiteralMatch = LiteralMatches | LiteralDiffers
type DecodedEscape = DecodedEscape(text: String, at: Int)

/// Text under construction: `batch` follows the pieces in `reversed`. Pieces
/// hold at least `pieceBytes`, so their list stays small beside the text.
type Pieces = Pieces(reversed: List<String>, batch: String)

/// One step from a container to a value inside it.
type Segment = | Member(name: String) | Element(index: Int)

/// A failure and its location, outermost segment first. Containers add their
/// segment while a failure returns through them, so success builds no paths.
type Failure = Failure(within: List<Segment>, message: String)

let maxJsonBytes: Int = 67108864
let pieceBytes: Int = 4096
let maxJsonDepth: Int = 256
let maxSafeInteger: Int = 9007199254740991

// Every byte a JSON string must escape. `strcspn` also stops at NUL.
let escapedBytes: String = "\"\\\u{1}\u{2}\u{3}\u{4}\u{5}\u{6}\u{7}\u{8}\u{9}\u{a}\u{b}\u{c}\u{d}\u{e}\u{f}\u{10}\u{11}\u{12}\u{13}\u{14}\u{15}\u{16}\u{17}\u{18}\u{19}\u{1a}\u{1b}\u{1c}\u{1d}\u{1e}\u{1f}"

function next(at: Int): Int {
  return match at + 1 {
    Ok(value) => value,
    Err(_) => panic("JSON offset overflow"),
  }
}

function plus(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("JSON offset overflow"),
  }
}

function minus(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("JSON integer overflow"),
  }
}

function times(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("JSON integer overflow"),
  }
}

function byteAt(input: Bytes, at: Int): Int {
  return match bytes.readU8(of: input, at: at) {
    Ok(value) => value,
    Err(_) => -1,
  }
}

function extended(pieces: Pieces, text: String): Pieces {
  let batch = pieces.batch + text
  return if (string.utf8ByteLength(of: batch) < pieceBytes) {
    produce Pieces(reversed: pieces.reversed, batch: batch)
  } else {
    produce Pieces(reversed: list.prepend(item: batch, onto: pieces.reversed), batch: "")
  }
}

function joined(pieces: Pieces): String {
  return match pieces.reversed {
    [] => pieces.batch,
    _ => string.join(
      items: list.reverse(of: list.prepend(item: pieces.batch, onto: pieces.reversed)),
      separator: "",
    ),
  }
}

function failed<T>(message: String): Result<T, Failure> {
  return Err(Failure(within: [], message: message))
}

function inside(segment: Segment, failure: Failure): Failure {
  return Failure(
    within: list.prepend(item: segment, onto: failure.within),
    message: failure.message,
  )
}

function pathText(within: List<Segment>, path: String): String {
  return match within {
    [] => path,
    [Member(name), ...rest] => pathText(
      within: rest,
      path: path == "" ? name : path + "." + name,
    ),
    [Element(index), ...rest] => pathText(
      within: rest,
      path: path + "[" + int.toString(of: index) + "]",
    ),
  }
}

/// First offset at or after `at` holding a quote, backslash, control byte, or
/// the end of the text.
function runEnd(text: String, at: Int): Int {
  return plus(
    left: at,
    right: hostRunLength(source: *text atBytes at, stops: *escapedBytes).value,
  )
}

/// Copy a run whose ends lie beside ASCII bytes or the ends of the text, which
/// never divides a UTF-8 sequence.
function runText(input: Bytes, from: Int, to: Int): String {
  return match bytes.toUtf8(of: bytes.slice(of: input, from: from, to: to)) {
    Some(text) => text,
    None => panic("JSON string run divided a UTF-8 sequence"),
  }
}

function skipWhitespace(source: JsonSource, at: Int): Int {
  let byte = byteAt(input: source.bytes, at: at)
  return if (byte == 32 || byte == 10 || byte == 13 || byte == 9) {
    produce skipWhitespace(source: source, at: next(at: at))
  } else {
    produce at
  }
}

function hexValue(byte: Int): Option<Int> {
  if (byte >= 48 && byte <= 57) {
    return Some(minus(left: byte, right: 48))
  } else if (byte >= 97 && byte <= 102) {
    return Some(minus(left: byte, right: 87))
  } else if (byte >= 65 && byte <= 70) {
    return Some(minus(left: byte, right: 55))
  } else {
    return None
  }
}

function parseHex4(source: JsonSource, at: Int): Result<ParsedHex, Failure> {
  return parseHexDigits(source: source, at: at, remaining: 4, value: 0)
}

function parseHexDigits(
  source: JsonSource,
  at: Int,
  remaining: Int,
  value: Int,
): Result<ParsedHex, Failure> {
  if (remaining == 0) {
    return Ok(ParsedHex(value: value, at: at))
  }
  return match hexValue(byte: byteAt(input: source.bytes, at: at)) {
    None => failed(message: "invalid unicode escape"),
    Some(digit) => parseHexDigits(
      source: source,
      at: next(at: at),
      remaining: minus(left: remaining, right: 1),
      value: plus(left: times(left: value, right: 16), right: digit),
    ),
  }
}

function decodeEscape(source: JsonSource, escapedAt: Int): Result<DecodedEscape, Failure> {
  let escaped = byteAt(input: source.bytes, at: escapedAt)
  if (escaped == 117) {
    let high = try parseHex4(source: source, at: next(at: escapedAt))
    return if (high.value >= 55296 && high.value <= 56319) {
      produce decodeLowSurrogate(source: source, high: high.value, at: high.at)
    } else if (high.value >= 56320 && high.value <= 57343) {
      produce failed(message: "unexpected low surrogate in unicode escape")
    } else {
      produce Ok(DecodedEscape(
        text: string.fromCodePoints(of: [high.value]),
        at: high.at,
      ))
    }
  }
  let text = if (escaped == 34) {
    produce "\""
  } else if (escaped == 92) {
    produce "\\"
  } else if (escaped == 47) {
    produce "/"
  } else if (escaped == 98) {
    produce "\u{8}"
  } else if (escaped == 102) {
    produce "\u{c}"
  } else if (escaped == 110) {
    produce "\n"
  } else if (escaped == 114) {
    produce "\u{d}"
  } else if (escaped == 116) {
    produce "\t"
  } else {
    produce ""
  }
  return if (text == "") {
    produce failed(message: "invalid string escape")
  } else {
    produce Ok(DecodedEscape(text: text, at: next(at: escapedAt)))
  }
}

function decodeLowSurrogate(
  source: JsonSource,
  high: Int,
  at: Int,
): Result<DecodedEscape, Failure> {
  if (byteAt(input: source.bytes, at: at) != 92
    || byteAt(input: source.bytes, at: next(at: at)) != 117) {
    return failed(message: "missing low surrogate after unicode escape")
  }
  return match parseHex4(source: source, at: plus(left: at, right: 2)) {
    Err(_) => failed(message: "invalid low surrogate in unicode escape"),
    Ok(low) => if (low.value < 56320 || low.value > 57343) {
      produce failed(message: "invalid low surrogate in unicode escape")
    } else {
      produce Ok(DecodedEscape(
        text: string.fromCodePoints(of: [plus(
          left: 65536,
          right: plus(
            left: times(left: minus(left: high, right: 55296), right: 1024),
            right: minus(left: low.value, right: 56320),
          ),
        )]),
        at: low.at,
      ))
    },
  }
}

/// Read string contents from `at`. `decoded` holds the text before it once an
/// escape has been read.
function parseStringRest(
  source: JsonSource,
  at: Int,
  decoded: Option<Pieces>,
): Result<Parsed<String>, Failure> {
  let end = runEnd(text: source.text, at: at)
  if (end >= source.length) {
    return failed(message: "unterminated string")
  }
  let byte = byteAt(input: source.bytes, at: end)
  if (byte < 32) {
    return failed(message: "unescaped control character in string")
  }
  let run = runText(input: source.bytes, from: at, to: end)
  if (byte == 34) {
    return Ok(Parsed(
      value: match decoded {
        None => run,
        Some(pieces) => joined(pieces: extended(pieces: pieces, text: run)),
      },
      at: next(at: end),
    ))
  }
  let escapedAt = next(at: end)
  if (escapedAt >= source.length && decoded != None) {
    return failed(message: "unterminated string escape")
  }
  let before = match decoded {
    None => Pieces(reversed: [], batch: run),
    Some(pieces) => extended(pieces: pieces, text: run),
  }
  let escape = try decodeEscape(source: source, escapedAt: escapedAt)
  return parseStringRest(
    source: source,
    at: escape.at,
    decoded: Some(extended(pieces: before, text: escape.text)),
  )
}

function parseStringAt(source: JsonSource, at: Int): Result<Parsed<String>, Failure> {
  if (byteAt(input: source.bytes, at: at) != 34) {
    return failed(message: "expected string")
  }
  return parseStringRest(source: source, at: next(at: at), decoded: None)
}

function scanIntegerDigits(source: JsonSource, at: Int, magnitude: Int): IntegerScan {
  let byte = byteAt(input: source.bytes, at: at)
  if (byte < 48 || byte > 57) {
    return IntegerScan(at: at, magnitude: Some(magnitude))
  }
  // maxSafeInteger / 10: past it, another digit always leaves the safe range.
  if (magnitude > 900719925474099) {
    return IntegerScan(at: scanDigits(source: source, at: at), magnitude: None)
  }
  let shifted = times(left: magnitude, right: 10)
  let digit = minus(left: byte, right: 48)
  return if (digit > minus(left: maxSafeInteger, right: shifted)) {
    produce IntegerScan(at: scanDigits(source: source, at: at), magnitude: None)
  } else {
    produce scanIntegerDigits(
      source: source,
      at: next(at: at),
      magnitude: plus(left: shifted, right: digit),
    )
  }
}

function scanDigits(source: JsonSource, at: Int): Int {
  let byte = byteAt(input: source.bytes, at: at)
  return if (byte >= 48 && byte <= 57) {
    produce scanDigits(source: source, at: next(at: at))
  } else {
    produce at
  }
}

function parseNumber(source: JsonSource, at: Int): Result<Parsed<Value>, Failure> {
  let negative = byteAt(input: source.bytes, at: at) == 45
  let digitsAt = if (negative) { produce next(at: at) } else { produce at }
  let first = byteAt(input: source.bytes, at: digitsAt)
  if (first < 48 || first > 57) {
    return failed(message: "invalid json number")
  }
  let integer = if (first == 48) {
    produce IntegerScan(at: next(at: digitsAt), magnitude: Some(0))
  } else {
    produce scanIntegerDigits(source: source, at: digitsAt, magnitude: 0)
  }
  let marker = byteAt(input: source.bytes, at: integer.at)
  if (first == 48 && marker >= 48 && marker <= 57) {
    return failed(message: "invalid json number")
  }
  let fractionEnd = if (marker == 46) {
    produce scanDigits(source: source, at: next(at: integer.at))
  } else {
    produce integer.at
  }
  if (marker == 46 && fractionEnd == next(at: integer.at)) {
    return failed(message: "invalid json number")
  }
  let tokenEnd = try exponentEnd(source: source, at: fractionEnd)
  return match integer.magnitude {
    Some(magnitude) => if (tokenEnd == integer.at) {
      produce Ok(Parsed(
        value: JsonInt(if (negative && magnitude != 0) {
          produce minus(left: 0, right: magnitude)
        } else {
          produce magnitude
        }),
        at: tokenEnd,
      ))
    } else {
      produce parseDecimal(source: source, from: at, to: tokenEnd)
    },
    None => parseDecimal(source: source, from: at, to: tokenEnd),
  }
}

/// End of the optional exponent at `at`, or `at` itself without one.
function exponentEnd(source: JsonSource, at: Int): Result<Int, Failure> {
  let marker = byteAt(input: source.bytes, at: at)
  if (marker != 101 && marker != 69) {
    return Ok(at)
  }
  let signAt = next(at: at)
  let sign = byteAt(input: source.bytes, at: signAt)
  let digitsAt = if (sign == 43 || sign == 45) {
    produce next(at: signAt)
  } else {
    produce signAt
  }
  let end = scanDigits(source: source, at: digitsAt)
  return if (end == digitsAt) {
    produce failed(message: "invalid json number")
  } else {
    produce Ok(end)
  }
}

function parseDecimal(source: JsonSource, from: Int, to: Int): Result<Parsed<Value>, Failure> {
  return match float.parseFiniteDecimal(source: source.text, from: from, to: to) {
    Some(value) => Ok(Parsed(value: JsonFloat(value), at: to)),
    None => failed(message: "invalid json number"),
  }
}

function parseValue(source: JsonSource, at: Int, depth: Int): Result<Parsed<Value>, Failure> {
  let start = skipWhitespace(source: source, at: at)
  if (start >= source.length) {
    return failed(message: "expected json value")
  }
  let first = byteAt(input: source.bytes, at: start)
  if (first == 34) {
    return match parseStringAt(source: source, at: start) {
      Err(failure) => Err(failure),
      Ok(parsed) => Ok(Parsed(value: JsonString(parsed.value), at: parsed.at)),
    }
  } else if (first == 91) {
    return if (depth >= maxJsonDepth) {
      produce failed(message: "JSON nesting limit exceeded")
    } else {
      produce parseArray(
        source: source,
        at: next(at: start),
        depth: next(at: depth),
        reversed: [],
        index: 0,
      )
    }
  } else if (first == 123) {
    return if (depth >= maxJsonDepth) {
      produce failed(message: "JSON nesting limit exceeded")
    } else {
      produce parseObject(
        source: source,
        at: next(at: start),
        depth: next(at: depth),
        members: dict.from(entries: []),
        opening: EmptyAllowed,
      )
    }
  } else if (first == 45 || (first >= 48 && first <= 57)) {
    return parseNumber(source: source, at: start)
  } else if (matches4(source: source, at: start, a: 116, b: 114, c: 117, d: 101)
    == LiteralMatches) {
    return Ok(Parsed(value: JsonBool(true), at: plus(left: start, right: 4)))
  } else if (matches5(source: source, at: start, a: 102, b: 97, c: 108, d: 115, e: 101)
    == LiteralMatches) {
    return Ok(Parsed(value: JsonBool(false), at: plus(left: start, right: 5)))
  } else if (matches4(source: source, at: start, a: 110, b: 117, c: 108, d: 108)
    == LiteralMatches) {
    return Ok(Parsed(value: JsonNull, at: plus(left: start, right: 4)))
  } else {
    return failed(message: "invalid json value")
  }
}

function matches4(
  source: JsonSource,
  at: Int,
  a: Int,
  b: Int,
  c: Int,
  d: Int,
): LiteralMatch {
  return if (byteAt(input: source.bytes, at: at) == a
    && byteAt(input: source.bytes, at: plus(left: at, right: 1)) == b
    && byteAt(input: source.bytes, at: plus(left: at, right: 2)) == c
    && byteAt(input: source.bytes, at: plus(left: at, right: 3)) == d) {
    produce LiteralMatches
  } else {
    produce LiteralDiffers
  }
}

function matches5(
  source: JsonSource,
  at: Int,
  a: Int,
  b: Int,
  c: Int,
  d: Int,
  e: Int,
): LiteralMatch {
  return if (matches4(source: source, at: at, a: a, b: b, c: c, d: d)
      == LiteralMatches
    && byteAt(input: source.bytes, at: plus(left: at, right: 4)) == e) {
    produce LiteralMatches
  } else {
    produce LiteralDiffers
  }
}

function parseArray(
  source: JsonSource,
  at: Int,
  depth: Int,
  reversed: List<Value>,
  index: Int,
): Result<Parsed<Value>, Failure> {
  let start = skipWhitespace(source: source, at: at)
  if (byteAt(input: source.bytes, at: start) == 93) {
    return if (index == 0) {
      produce Ok(Parsed(value: JsonArray([]), at: next(at: start)))
    } else {
      produce Err(Failure(within: [Element(index: index)], message: "expected json value"))
    }
  }
  return match parseValue(source: source, at: start, depth: depth) {
    Err(failure) => Err(inside(segment: Element(index: index), failure: failure)),
    Ok(parsed) => {
      let items = list.prepend(item: parsed.value, onto: reversed)
      let delimiterAt = skipWhitespace(source: source, at: parsed.at)
      let delimiter = byteAt(input: source.bytes, at: delimiterAt)
      if (delimiter == 93) {
        produce Ok(Parsed(
          value: JsonArray(list.reverse(of: items)),
          at: next(at: delimiterAt),
        ))
      } else if (delimiter == 44) {
        produce parseArray(
          source: source,
          at: next(at: delimiterAt),
          depth: depth,
          reversed: items,
          index: next(at: index),
        )
      } else {
        produce failed(message: "expected ',' or ']'")
      }
    },
  }
}

/// Whether `}` may close the object here: not after a comma.
type ObjectStart =
  | EmptyAllowed
  | MemberRequired

function parseObject(
  source: JsonSource,
  at: Int,
  depth: Int,
  members: Dict<String, Value>,
  opening: ObjectStart,
): Result<Parsed<Value>, Failure> {
  let start = skipWhitespace(source: source, at: at)
  if (opening == EmptyAllowed && byteAt(input: source.bytes, at: start) == 125) {
    return Ok(Parsed(value: JsonObject(members), at: next(at: start)))
  }
  let key = try parseStringAt(source: source, at: start)
  let segment = Member(name: key.value)
  if (dict.has(dict: members, key: key.value)) {
    return Err(Failure(within: [segment], message: "duplicate field"))
  }
  let colonAt = skipWhitespace(source: source, at: key.at)
  if (byteAt(input: source.bytes, at: colonAt) != 58) {
    return Err(Failure(within: [segment], message: "expected ':'"))
  }
  return match parseValue(source: source, at: next(at: colonAt), depth: depth) {
    Err(failure) => Err(inside(segment: segment, failure: failure)),
    Ok(parsed) => {
      let extended = dict.insert(dict: members, key: key.value, value: parsed.value)
      let delimiterAt = skipWhitespace(source: source, at: parsed.at)
      let delimiter = byteAt(input: source.bytes, at: delimiterAt)
      if (delimiter == 125) {
        produce Ok(Parsed(value: JsonObject(extended), at: next(at: delimiterAt)))
      } else if (delimiter == 44) {
        produce parseObject(
          source: source,
          at: next(at: delimiterAt),
          depth: depth,
          members: extended,
          opening: MemberRequired,
        )
      } else {
        produce failed(message: "expected ',' or '}'")
      }
    },
  }
}

function rawParse(source: String): Result<Value, DecodeError> {
  let length = string.utf8ByteLength(of: source)
  if (length > maxJsonBytes) {
    return Err(DecodeError(path: "", message: "json input limit exceeded"))
  }
  let input = JsonSource(
    text: source,
    bytes: bytes.fromUtf8(of: source),
    length: length,
  )
  return match parseValue(source: input, at: 0, depth: 0) {
    Err(failure) => Err(DecodeError(
      path: pathText(within: failure.within, path: ""),
      message: failure.message,
    )),
    Ok(parsed) => if (skipWhitespace(source: input, at: parsed.at) == length) {
      produce Ok(parsed.value)
    } else {
      produce Err(DecodeError(path: "", message: "trailing characters after json value"))
    },
  }
}

/// Scan a JSON object whose keys are exactly `expectedKeys`, in that order and
/// written without escapes. Returns the JSON text of each value in the same
/// order.
///
/// Returns None for every other text, including any that `parse` rejects, so a
/// caller that expects one common layout can try this first and then `parse`.
/// On POSIX that is faster than `parse`, because common values are checked
/// without being built. The Web scan runs `parse` as well, so there it costs more.
export function scanObjectOrdered(
  source: String,
  expectedKeys: List<String>,
): Option<List<String>> {
  let length = string.utf8ByteLength(of: source)
  if (length > maxJsonBytes) {
    return None
  }
  let input = JsonSource(
    text: source,
    bytes: bytes.fromUtf8(of: source),
    length: length,
  )
  let open = skipWhitespace(source: input, at: 0)
  if (byteAt(input: input.bytes, at: open) != 123) {
    return None
  }
  return scanMembers(
    source: input,
    at: next(at: open),
    expectedKeys: expectedKeys,
    members: dict.from(entries: []),
  )
}

function scanMembers(
  source: JsonSource,
  at: Int,
  expectedKeys: List<String>,
  members: Dict<String, String>,
): Option<List<String>> {
  let start = skipWhitespace(source: source, at: at)
  let first = byteAt(input: source.bytes, at: start)
  return match expectedKeys {
    [] => if (first == 125
      && skipWhitespace(source: source, at: next(at: start)) == source.length) {
      produce Some(list.map(
        over: dict.toList(dict: members),
        transform: (member: Entry<String, String>) => member.value,
      ))
    } else {
      produce None
    },
    [expected, ...rest] => {
      let keyAt = if (dict.toList(dict: members) == []) {
        produce start
      } else if (first == 44) {
        produce skipWhitespace(source: source, at: next(at: start))
      } else {
        produce source.length
      }
      produce match scanMember(source: source, at: keyAt, expected: expected) {
        Some(value) => if (dict.has(dict: members, key: expected)) {
          produce None
        } else {
          produce scanMembers(
            source: source,
            at: value.at,
            expectedKeys: rest,
            members: dict.insert(dict: members, key: expected, value: value.value),
          )
        },
        None => None,
      }
    },
  }
}

/// The text of the value whose key starts at `at`, if that key is `expected`.
function scanMember(source: JsonSource, at: Int, expected: String): Option<Parsed<String>> {
  return match parseStringAt(source: source, at: at) {
    Err(_) => None,
    Ok(key) => {
      // An escape is longer than the text it stands for.
      let unescapedEnd = plus(left: at, right: plus(left: string.utf8ByteLength(of: expected), right: 2))
      let colonAt = skipWhitespace(source: source, at: key.at)
      let valueAt = skipWhitespace(source: source, at: next(at: colonAt))
      produce if (key.value != expected || key.at != unescapedEnd
        || byteAt(input: source.bytes, at: colonAt) != 58) {
        produce None
      } else {
        produce match parseValue(source: source, at: valueAt, depth: 1) {
          Err(_) => None,
          Ok(parsed) => Some(Parsed(
            value: runText(input: source.bytes, from: valueAt, to: parsed.at),
            at: parsed.at,
          )),
        }
      }
    },
  }
}

/// The JSON string literal for `text`, or None when it needs more than `room`
/// bytes. Work stops at `room`, however much escaping would add.
export function quoted(text: String, room: Int): Option<String> {
  let length = string.utf8ByteLength(of: text)
  let unescaped = minus(left: minus(left: room, right: length), right: 2)
  if (unescaped < 0) {
    return None
  }
  let end = runEnd(text: text, at: 0)
  if (end == length) {
    return Some("\"" + text + "\"")
  }
  return escapedPieces(
    input: bytes.fromUtf8(of: text),
    text: text,
    from: 0,
    end: end,
    length: length,
    spare: unescaped,
    pieces: Pieces(reversed: [], batch: "\""),
  )
}

/// `spare` is the room left once every remaining byte of `text` is written.
function escapedPieces(
  input: Bytes,
  text: String,
  from: Int,
  end: Int,
  length: Int,
  spare: Int,
  pieces: Pieces,
): Option<String> {
  let run = runText(input: input, from: from, to: end)
  if (end == length) {
    return Some(joined(pieces: extended(pieces: pieces, text: run + "\"")))
  }
  let escape = escapeText(byte: byteAt(input: input, at: end))
  let spareAfter = next(at: roomAfter(room: spare, text: escape))
  if (spareAfter < 0) {
    return None
  }
  let after = next(at: end)
  return escapedPieces(
    input: input,
    text: text,
    from: after,
    end: runEnd(text: text, at: after),
    length: length,
    spare: spareAfter,
    pieces: extended(pieces: pieces, text: run + escape),
  )
}

function escapeText(byte: Int): String {
  if (byte == 34) {
    return "\\\""
  } else if (byte == 92) {
    return "\\\\"
  } else if (byte == 8) {
    return "\\b"
  } else if (byte == 12) {
    return "\\f"
  } else if (byte == 10) {
    return "\\n"
  } else if (byte == 13) {
    return "\\r"
  } else if (byte == 9) {
    return "\\t"
  }
  let low = if (byte < 16) { produce byte } else { produce minus(left: byte, right: 16) }
  return (byte < 16 ? "\\u000" : "\\u001")
    + string.slice(of: "0123456789abcdef", from: low, to: next(at: low))
}

/// Admit one output token while `room` bytes of the output limit remain.
function token(text: String, room: Int): Result<String, Failure> {
  return if (string.utf8ByteLength(of: text) > room) {
    produce failed(message: "JSON output limit exceeded")
  } else {
    produce Ok(text)
  }
}

function stringToken(text: String, room: Int): Result<String, Failure> {
  return match quoted(text: text, room: room) {
    Some(literal) => Ok(literal),
    None => failed(message: "JSON output limit exceeded"),
  }
}

function roomAfter(room: Int, text: String): Int {
  return minus(left: room, right: string.utf8ByteLength(of: text))
}

function writeValue(value: Value, depth: Int, room: Int): Result<String, Failure> {
  return match value {
    JsonNull => token(text: "null", room: room),
    JsonBool(flag) => token(text: flag ? "true" : "false", room: room),
    JsonInt(number) => if (number < -9007199254740991 || number > maxSafeInteger) {
      produce failed(message: "invalid JsonInt")
    } else {
      produce token(text: int.toString(of: number), room: room)
    },
    JsonFloat(number) => token(text: float.toString(of: number), room: room),
    JsonString(text) => stringToken(text: text, room: room),
    JsonArray(items) => if (depth >= maxJsonDepth) {
      produce failed(message: "JSON nesting limit exceeded")
    } else {
      let open = try token(text: "[", room: room)
      produce writeArray(
        rest: items,
        depth: next(at: depth),
        room: roomAfter(room: room, text: open),
        index: 0,
        pieces: Pieces(reversed: [], batch: open),
      )
    },
    JsonObject(object) => if (depth >= maxJsonDepth) {
      produce failed(message: "JSON nesting limit exceeded")
    } else {
      let open = try token(text: "{", room: room)
      produce writeObject(
        rest: dict.toList(dict: object),
        depth: next(at: depth),
        room: roomAfter(room: room, text: open),
        before: "",
        pieces: Pieces(reversed: [], batch: open),
      )
    },
  }
}

function writeArray(
  rest: List<Value>,
  depth: Int,
  room: Int,
  index: Int,
  pieces: Pieces,
): Result<String, Failure> {
  return match rest {
    [] => {
      let close = try token(text: "]", room: room)
      produce Ok(joined(pieces: extended(pieces: pieces, text: close)))
    },
    [item, ...tail] => {
      let before = try token(text: index == 0 ? "" : ",", room: room)
      let remaining = roomAfter(room: room, text: before)
      produce match writeValue(value: item, depth: depth, room: remaining) {
        Err(failure) => Err(inside(segment: Element(index: index), failure: failure)),
        Ok(text) => writeArray(
          rest: tail,
          depth: depth,
          room: roomAfter(room: remaining, text: text),
          index: next(at: index),
          pieces: extended(pieces: pieces, text: before + text),
        ),
      }
    },
  }
}

function writeObject(
  rest: List<Entry<String, Value>>,
  depth: Int,
  room: Int,
  before: String,
  pieces: Pieces,
): Result<String, Failure> {
  return match rest {
    [] => {
      let close = try token(text: "}", room: room)
      produce Ok(joined(pieces: extended(pieces: pieces, text: close)))
    },
    [entry, ...tail] => {
      let comma = try token(text: before, room: room)
      let keyRoom = roomAfter(room: room, text: comma)
      let key = try match stringToken(text: entry.key, room: keyRoom) {
        Ok(text) => Ok(text),
        Err(failure) => Err(inside(segment: Member(name: entry.key), failure: failure)),
      }
      let colon = try token(text: ":", room: roomAfter(room: keyRoom, text: key))
      let named = key + colon
      let valueRoom = roomAfter(room: keyRoom, text: named)
      produce match writeValue(value: entry.value, depth: depth, room: valueRoom) {
        Err(failure) => Err(inside(segment: Member(name: entry.key), failure: failure)),
        Ok(text) => writeObject(
          rest: tail,
          depth: depth,
          room: roomAfter(room: valueRoom, text: text),
          before: ",",
          pieces: extended(pieces: pieces, text: comma + named + text),
        ),
      }
    },
  }
}

function rawStringify(value: Value): Result<String, EncodeError> {
  return match writeValue(value: value, depth: 0, room: maxJsonBytes) {
    Err(failure) => Err(EncodeError(
      path: pathText(within: failure.within, path: ""),
      message: failure.message,
    )),
    Ok(text) => Ok(text),
  }
}

// Web engines already ship highly optimized JSON primitives. The target
// implementation replaces only these functions; their contracts remain
// Uno-owned and identical on every target.
extern "./json_value_shim.mjs" for web implements {
  parse as rawParse
  stringify as rawStringify
  quoted as quoted
  scanObjectOrdered as scanObjectOrdered
}

// POSIX reads and writes the text in one pass, with the contracts above.
extern "rt:uno/json_value" for posix implements {
  parse as rawParse
  stringify as rawStringify
  quoted as quoted
  scanObjectOrdered as scanObjectOrdered
}

export function parse(source: String): Result<Value, DecodeError> {
  return rawParse(source: source)
}

export function stringify(value: Value): Result<String, EncodeError> {
  return rawStringify(value: value)
}
