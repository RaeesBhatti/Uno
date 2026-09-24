// uno:json_value — explicit dynamic JSON trees for genuinely unknown shapes.

import "uno:dict" as dict
import "uno:bytes" as bytes
import "uno:bounded_text" as boundedText
import "uno:float" as float
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string
import { type DecodeError, DecodeError, type EncodeError, EncodeError } from "uno:core"
import { type Dict, Entry } from "uno:dict"
import { type Bytes } from "uno:bytes"
import {
  type =BoundedBuilder,
  type BoundedTextError,
} from "uno:bounded_text"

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

// JSON syntax and tree traversal are ordinary Uno. The bounded linear output
// owner is also ordinary Uno; only exact decimal conversion remains a host
// primitive.
type =Builder = Builder(private inner: =BoundedBuilder)

function builderCreate(maxBytes: Int): =Builder {
  return Builder(inner: boundedText.create(maxBytes: maxBytes))
}

function builderAppendByte(
  builder: =Builder,
  byte: Int,
): Result<=Builder, BoundedTextError> {
  let Builder(=inner) = builder
  return match boundedText.appendByte(builder: inner, byte: byte) {
    Ok(=next) => Ok(Builder(inner: next)),
    Err(error) => Err(error),
  }
}

function builderAppendSlice(
  builder: =Builder,
  source: String,
  from: Int,
  to: Int,
): Result<=Builder, BoundedTextError> {
  let Builder(=inner) = builder
  return match boundedText.appendSlice(
    builder: inner,
    source: source,
    from: from,
    to: to,
  ) {
    Ok(=next) => Ok(Builder(inner: next)),
    Err(error) => Err(error),
  }
}

function builderFinish(builder: =Builder): String {
  let Builder(=inner) = builder
  return boundedText.finish(builder: inner)
}

type =BuilderStep =
  | BuilderReady(builder: =Builder)
  | BuilderLimit

type Parsed<T> = Parsed(value: T, at: Int)
type ParsedHex = ParsedHex(value: Int, at: Int)
type JsonSource = JsonSource(text: String, bytes: Bytes, length: Int)
type IntegerScan = IntegerScan(at: Int, magnitude: Option<Int>)
type LiteralMatch = LiteralMatches | LiteralDiffers
type DecodedEscape = DecodedEscape(scalar: Int, at: Int)

type =EscapeBuilderResult =
  | EscapeBuilderReady(builder: =Builder, at: Int)
  | EscapeBuilderFailed(error: DecodeError)

type =WriteResult =
  | WriteReady(builder: =Builder)
  | WriteFailed(error: EncodeError)

let maxJsonBytes: Int = 67108864
let maxJsonDepth: Int = 256
let maxSafeInteger: Int = 9007199254740991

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

function divided(left: Int, right: Int): Int {
  return match left / right {
    Ok(value) => value,
    Err(_) => panic("JSON integer division failed"),
  }
}

function remainder(left: Int, right: Int): Int {
  return match left % right {
    Ok(value) => value,
    Err(_) => panic("JSON integer division failed"),
  }
}

function byteAt(input: Bytes, at: Int): Int {
  if (at < 0 || at >= bytes.length(of: input)) {
    return -1
  }
  return match bytes.readU8(of: input, at: at) {
    Ok(value) => value,
    Err(_) => -1,
  }
}

function decodeFailure(path: String, message: String): DecodeError {
  return DecodeError(path: path, message: message)
}

function childFieldPath(path: String, field: String): String {
  return if (path == "") { produce field } else { produce path + "." + field }
}

function childIndexPath(path: String, index: Int): String {
  return path + "[" + int.toString(of: index) + "]"
}

function appendByte(builder: =Builder, byte: Int): =BuilderStep {
  return match builderAppendByte(builder: builder, byte: byte) {
    Ok(=nextBuilder) => BuilderReady(builder: nextBuilder),
    Err(_) => BuilderLimit,
  }
}

function appendSlice(
  builder: =Builder,
  source: String,
  from: Int,
  to: Int,
): =BuilderStep {
  return match builderAppendSlice(
    builder: builder,
    source: source,
    from: from,
    to: to,
  ) {
    Ok(=nextBuilder) => BuilderReady(builder: nextBuilder),
    Err(_) => BuilderLimit,
  }
}

function appendSourceSlice(
  builder: =Builder,
  source: JsonSource,
  from: Int,
  to: Int,
): =BuilderStep {
  return appendSlice(
    builder: builder,
    source: source.text,
    from: from,
    to: to,
  )
}

function skipWhitespace(source: JsonSource, at: Int, length: Int): Int {
  if (at >= length) {
    return at
  }
  let byte = byteAt(input: source.bytes, at: at)
  return if (byte == 32 || byte == 10 || byte == 13 || byte == 9) {
    produce skipWhitespace(source: source, at: next(at: at), length: length)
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

function parseHex4(source: JsonSource, at: Int, path: String): Result<ParsedHex, DecodeError> {
  let h0 = hexValue(byte: byteAt(input: source.bytes, at: at))
  let h1At = next(at: at)
  let h1 = hexValue(byte: byteAt(input: source.bytes, at: h1At))
  let h2At = next(at: h1At)
  let h2 = hexValue(byte: byteAt(input: source.bytes, at: h2At))
  let h3At = next(at: h2At)
  let h3 = hexValue(byte: byteAt(input: source.bytes, at: h3At))
  return match h0 {
    None => Err(decodeFailure(path: path, message: "invalid unicode escape")),
    Some(a) => match h1 {
      None => Err(decodeFailure(path: path, message: "invalid unicode escape")),
      Some(b) => match h2 {
        None => Err(decodeFailure(path: path, message: "invalid unicode escape")),
        Some(c) => match h3 {
          None => Err(decodeFailure(path: path, message: "invalid unicode escape")),
          Some(d) => Ok(ParsedHex(
            value: plus(
              left: plus(
                left: times(left: a, right: 4096),
                right: times(left: b, right: 256),
              ),
              right: plus(left: times(left: c, right: 16), right: d),
            ),
            at: next(at: h3At),
          )),
        },
      },
    },
  }
}

function appendScalar(builder: =Builder, scalar: Int): =BuilderStep {
  if (scalar <= 127) {
    return appendByte(builder: builder, byte: scalar)
  } else if (scalar <= 2047) {
    let high = divided(left: scalar, right: 64)
    let low = remainder(left: scalar, right: 64)
    return match appendByte(builder: builder, byte: plus(left: 192, right: high)) {
      BuilderLimit => BuilderLimit,
      BuilderReady(=afterHigh) => appendByte(
        builder: afterHigh,
        byte: plus(left: 128, right: low),
      ),
    }
  } else if (scalar <= 65535) {
    let high = divided(left: scalar, right: 4096)
    let middle = remainder(left: divided(left: scalar, right: 64), right: 64)
    let low = remainder(left: scalar, right: 64)
    return match appendByte(builder: builder, byte: plus(left: 224, right: high)) {
      BuilderLimit => BuilderLimit,
      BuilderReady(=afterHigh) => match appendByte(
        builder: afterHigh,
        byte: plus(left: 128, right: middle),
      ) {
        BuilderLimit => BuilderLimit,
        BuilderReady(=afterMiddle) => appendByte(
          builder: afterMiddle,
          byte: plus(left: 128, right: low),
        ),
      },
    }
  } else {
    let high = divided(left: scalar, right: 262144)
    let second = remainder(left: divided(left: scalar, right: 4096), right: 64)
    let third = remainder(left: divided(left: scalar, right: 64), right: 64)
    let low = remainder(left: scalar, right: 64)
    return match appendByte(builder: builder, byte: plus(left: 240, right: high)) {
      BuilderLimit => BuilderLimit,
      BuilderReady(=afterHigh) => match appendByte(
        builder: afterHigh,
        byte: plus(left: 128, right: second),
      ) {
        BuilderLimit => BuilderLimit,
        BuilderReady(=afterSecond) => match appendByte(
          builder: afterSecond,
          byte: plus(left: 128, right: third),
        ) {
          BuilderLimit => BuilderLimit,
          BuilderReady(=afterThird) => appendByte(
            builder: afterThird,
            byte: plus(left: 128, right: low),
          ),
        },
      },
    }
  }
}

function abandonDecode(
  builder: =Builder,
  error: DecodeError,
): Result<Parsed<String>, DecodeError> {
  let discarded = builderFinish(builder: builder)
  return if (discarded == "") {
    produce Err(error)
  } else {
    produce Err(error)
  }
}

function abandonWrite(builder: =Builder, error: EncodeError): =WriteResult {
  let discarded = builderFinish(builder: builder)
  return if (discarded == "") {
    produce WriteFailed(error: error)
  } else {
    produce WriteFailed(error: error)
  }
}

function escapeBuilderFailure(
  builder: =Builder,
  error: DecodeError,
): =EscapeBuilderResult {
  let discarded = builderFinish(builder: builder)
  return if (discarded == "") {
    produce EscapeBuilderFailed(error: error)
  } else {
    produce EscapeBuilderFailed(error: error)
  }
}

function decodeEscape(
  source: JsonSource,
  escapedAt: Int,
  path: String,
): Result<DecodedEscape, DecodeError> {
  let escaped = byteAt(input: source.bytes, at: escapedAt)
  if (escaped == 117) {
    return match parseHex4(source: source, at: next(at: escapedAt), path: path) {
      Err(error) => Err(error),
      Ok(high) => if (high.value >= 55296 && high.value <= 56319) {
        produce decodeLowSurrogate(
          source: source,
          high: high.value,
          at: high.at,
          path: path,
        )
      } else if (high.value >= 56320 && high.value <= 57343) {
        produce Err(decodeFailure(
          path: path,
          message: "unexpected low surrogate in unicode escape",
        ))
      } else {
        produce Ok(DecodedEscape(scalar: high.value, at: high.at))
      },
    }
  }
  let decoded = if (escaped == 34 || escaped == 92 || escaped == 47) {
    produce escaped
  } else if (escaped == 98) {
    produce 8
  } else if (escaped == 102) {
    produce 12
  } else if (escaped == 110) {
    produce 10
  } else if (escaped == 114) {
    produce 13
  } else if (escaped == 116) {
    produce 9
  } else {
    produce -1
  }
  return if (decoded < 0) {
    produce Err(decodeFailure(path: path, message: "invalid string escape"))
  } else {
    produce Ok(DecodedEscape(scalar: decoded, at: next(at: escapedAt)))
  }
}

function decodeLowSurrogate(
  source: JsonSource,
  high: Int,
  at: Int,
  path: String,
): Result<DecodedEscape, DecodeError> {
  if (byteAt(input: source.bytes, at: at) != 92
    || byteAt(input: source.bytes, at: next(at: at)) != 117) {
    return Err(decodeFailure(
      path: path,
      message: "missing low surrogate after unicode escape",
    ))
  }
  return match parseHex4(source: source, at: plus(left: at, right: 2), path: path) {
    Err(_) => Err(decodeFailure(
      path: path,
      message: "invalid low surrogate in unicode escape",
    )),
    Ok(low) => if (low.value < 56320 || low.value > 57343) {
      produce Err(decodeFailure(
        path: path,
        message: "invalid low surrogate in unicode escape",
      ))
    } else {
      produce Ok(DecodedEscape(
        scalar: plus(
          left: 65536,
          right: plus(
            left: times(left: minus(left: high, right: 55296), right: 1024),
            right: minus(left: low.value, right: 56320),
          ),
        ),
        at: low.at,
      ))
    },
  }
}

function appendDecodedEscape(
  source: JsonSource,
  escapedAt: Int,
  path: String,
  builder: =Builder,
): =EscapeBuilderResult {
  return match decodeEscape(source: source, escapedAt: escapedAt, path: path) {
    Err(error) => escapeBuilderFailure(builder: builder, error: error),
    Ok(decoded) => match appendScalar(builder: builder, scalar: decoded.scalar) {
      BuilderLimit => EscapeBuilderFailed(error: decodeFailure(
        path: path,
        message: "decoded string limit exceeded",
      )),
      BuilderReady(=nextBuilder) => EscapeBuilderReady(
        builder: nextBuilder,
        at: decoded.at,
      ),
    },
  }
}

function continueEscapedString(
  source: JsonSource,
  at: Int,
  rawStart: Int,
  length: Int,
  path: String,
  builder: =Builder,
): Result<Parsed<String>, DecodeError> {
  if (at >= length) {
    return abandonDecode(
      builder: builder,
      error: decodeFailure(path: path, message: "unterminated string"),
    )
  }
  let byte = byteAt(input: source.bytes, at: at)
  if (byte == 34) {
    return match appendSourceSlice(builder: builder, source: source, from: rawStart, to: at) {
      BuilderLimit => Err(decodeFailure(path: path, message: "decoded string limit exceeded")),
      BuilderReady(=complete) => Ok(Parsed(
        value: builderFinish(builder: complete),
        at: next(at: at),
      )),
    }
  } else if (byte < 32) {
    return abandonDecode(
      builder: builder,
      error: decodeFailure(
        path: path,
        message: "unescaped control character in string",
      ),
    )
  } else if (byte != 92) {
    return continueEscapedString(
      source: source,
      at: next(at: at),
      rawStart: rawStart,
      length: length,
      path: path,
      builder: builder,
    )
  }
  let escapedAt = next(at: at)
  if (escapedAt >= length) {
    return abandonDecode(
      builder: builder,
      error: decodeFailure(path: path, message: "unterminated string escape"),
    )
  }
  return match appendSourceSlice(builder: builder, source: source, from: rawStart, to: at) {
    BuilderLimit => Err(decodeFailure(path: path, message: "decoded string limit exceeded")),
    BuilderReady(=beforeEscape) => match appendDecodedEscape(
      source: source,
      escapedAt: escapedAt,
      path: path,
      builder: beforeEscape,
    ) {
      EscapeBuilderFailed(error) => Err(error),
      EscapeBuilderReady(=nextBuilder, afterEscape) => continueEscapedString(
        source: source,
        at: afterEscape,
        rawStart: afterEscape,
        length: length,
        path: path,
        builder: nextBuilder,
      ),
    },
  }
}

function scanPlainString(
  source: JsonSource,
  at: Int,
  start: Int,
  length: Int,
  path: String,
): Result<Parsed<String>, DecodeError> {
  if (at >= length) {
    return Err(decodeFailure(path: path, message: "unterminated string"))
  }
  let byte = byteAt(input: source.bytes, at: at)
  if (byte == 34) {
    let =builder = builderCreate(maxBytes: length)
    return match appendSourceSlice(builder: builder, source: source, from: start, to: at) {
      BuilderLimit => Err(decodeFailure(path: path, message: "decoded string limit exceeded")),
      BuilderReady(=complete) => Ok(Parsed(
        value: builderFinish(builder: complete),
        at: next(at: at),
      )),
    }
  } else if (byte < 32) {
    return Err(decodeFailure(
      path: path,
      message: "unescaped control character in string",
    ))
  } else if (byte == 92) {
    let =builder = builderCreate(maxBytes: length)
    return match appendSourceSlice(builder: builder, source: source, from: start, to: at) {
      BuilderLimit => Err(decodeFailure(path: path, message: "decoded string limit exceeded")),
      BuilderReady(=ready) => match appendDecodedEscape(
        source: source,
        escapedAt: next(at: at),
        path: path,
        builder: ready,
      ) {
        EscapeBuilderFailed(error) => Err(error),
        EscapeBuilderReady(=nextBuilder, afterEscape) => continueEscapedString(
          source: source,
          at: afterEscape,
          rawStart: afterEscape,
          length: length,
          path: path,
          builder: nextBuilder,
        ),
      },
    }
  } else {
    return scanPlainString(
      source: source,
      at: next(at: at),
      start: start,
      length: length,
      path: path,
    )
  }
}

function parseStringAt(
  source: JsonSource,
  at: Int,
  length: Int,
  path: String,
): Result<Parsed<String>, DecodeError> {
  if (byteAt(input: source.bytes, at: at) != 34) {
    return Err(decodeFailure(path: path, message: "expected string"))
  }
  let start = next(at: at)
  return scanPlainString(source: source, at: start, start: start, length: length, path: path)
}

function digitValue(byte: Int): Int {
  return minus(left: byte, right: 48)
}

function scanIntegerDigits(
  source: JsonSource,
  at: Int,
  length: Int,
  magnitude: Option<Int>,
): IntegerScan {
  if (at >= length) {
    return IntegerScan(at: at, magnitude: magnitude)
  }
  let byte = byteAt(input: source.bytes, at: at)
  if (byte < 48 || byte > 57) {
    return IntegerScan(at: at, magnitude: magnitude)
  }
  let nextMagnitude = match magnitude {
    None => None,
    Some(value) => match value * 10 {
      Err(_) => None,
      Ok(timesTen) => match timesTen + digitValue(byte: byte) {
        Err(_) => None,
        Ok(withDigit) => if (withDigit <= maxSafeInteger) {
          produce Some(withDigit)
        } else {
          produce None
        },
      },
    },
  }
  return scanIntegerDigits(
    source: source,
    at: next(at: at),
    length: length,
    magnitude: nextMagnitude,
  )
}

function scanDigits(source: JsonSource, at: Int, length: Int): Int {
  if (at >= length) {
    return at
  }
  let byte = byteAt(input: source.bytes, at: at)
  return if (byte >= 48 && byte <= 57) {
    produce scanDigits(source: source, at: next(at: at), length: length)
  } else {
    produce at
  }
}

function parseNumber(
  source: JsonSource,
  at: Int,
  length: Int,
  path: String,
): Result<Parsed<Value>, DecodeError> {
  let negative = byteAt(input: source.bytes, at: at) == 45
  let digitsAt = if (negative) { produce next(at: at) } else { produce at }
  if (digitsAt >= length) {
    return Err(decodeFailure(path: path, message: "invalid json number"))
  }
  let first = byteAt(input: source.bytes, at: digitsAt)
  let integerResult: Result<IntegerScan, DecodeError> = if (first == 48) {
    produce Ok(IntegerScan(at: next(at: digitsAt), magnitude: Some(0)))
  } else if (first >= 49 && first <= 57) {
    produce Ok(scanIntegerDigits(
      source: source,
      at: digitsAt,
      length: length,
      magnitude: Some(0),
    ))
  } else {
    produce Err(decodeFailure(path: path, message: "invalid json number"))
  }
  return match integerResult {
    Err(error) => Err(error),
    Ok(integer) => parseNumberAfterInteger(
      source: source,
      tokenStart: at,
      length: length,
      path: path,
      negative: negative,
      leadingZero: first == 48,
      integer: integer,
    ),
  }
}

function parseNumberAfterInteger(
  source: JsonSource,
  tokenStart: Int,
  length: Int,
  path: String,
  negative: Bool,
  leadingZero: Bool,
  integer: IntegerScan,
): Result<Parsed<Value>, DecodeError> {
  let afterInteger = byteAt(input: source.bytes, at: integer.at)
  if (leadingZero && afterInteger >= 48 && afterInteger <= 57) {
    return Err(decodeFailure(path: path, message: "invalid json number"))
  }
  let fractionMarker = byteAt(input: source.bytes, at: integer.at)
  let fractionResult: Result<Int, DecodeError> = if (fractionMarker == 46) {
    let fractionStart = next(at: integer.at)
    let end = scanDigits(source: source, at: fractionStart, length: length)
    if (end == fractionStart) {
      produce Err(decodeFailure(path: path, message: "invalid json number"))
    } else {
      produce Ok(end)
    }
  } else {
    produce Ok(integer.at)
  }
  return match fractionResult {
    Err(error) => Err(error),
    Ok(fractionEnd) => parseNumberExponent(
      source: source,
      tokenStart: tokenStart,
      length: length,
      path: path,
      negative: negative,
      integer: integer,
      fractionEnd: fractionEnd,
    ),
  }
}

function parseNumberExponent(
  source: JsonSource,
  tokenStart: Int,
  length: Int,
  path: String,
  negative: Bool,
  integer: IntegerScan,
  fractionEnd: Int,
): Result<Parsed<Value>, DecodeError> {
  let exponentMarker = byteAt(input: source.bytes, at: fractionEnd)
  let endResult: Result<Int, DecodeError> = if (exponentMarker == 101 || exponentMarker == 69) {
    let signAt = next(at: fractionEnd)
    let exponentFirst = byteAt(input: source.bytes, at: signAt)
    let exponentStart = if (exponentFirst == 43 || exponentFirst == 45) {
      produce next(at: signAt)
    } else {
      produce signAt
    }
    let end = scanDigits(source: source, at: exponentStart, length: length)
    if (end == exponentStart) {
      produce Err(decodeFailure(path: path, message: "invalid json number"))
    } else {
      produce Ok(end)
    }
  } else {
    produce Ok(fractionEnd)
  }
  return match endResult {
    Err(error) => Err(error),
    Ok(tokenEnd) => finishNumber(
      source: source,
      tokenStart: tokenStart,
      tokenEnd: tokenEnd,
      path: path,
      negative: negative,
      integer: integer,
      floatSyntax: fractionEnd != integer.at || tokenEnd != fractionEnd,
    ),
  }
}

function finishNumber(
  source: JsonSource,
  tokenStart: Int,
  tokenEnd: Int,
  path: String,
  negative: Bool,
  integer: IntegerScan,
  floatSyntax: Bool,
): Result<Parsed<Value>, DecodeError> {
  if (!floatSyntax) {
    return match integer.magnitude {
      Some(magnitude) => Ok(Parsed(
        value: JsonInt(if (negative && magnitude != 0) {
          produce minus(left: 0, right: magnitude)
        } else {
          produce magnitude
        }),
        at: tokenEnd,
      )),
      None => match float.parseFiniteDecimal(source: source.text, from: tokenStart, to: tokenEnd) {
        Some(value) => Ok(Parsed(value: JsonFloat(value), at: tokenEnd)),
        None => Err(decodeFailure(path: path, message: "invalid json number")),
      },
    }
  }
  return match float.parseFiniteDecimal(source: source.text, from: tokenStart, to: tokenEnd) {
    Some(value) => Ok(Parsed(value: JsonFloat(value), at: tokenEnd)),
    None => Err(decodeFailure(path: path, message: "invalid json number")),
  }
}

function parseValue(
  source: JsonSource,
  at: Int,
  length: Int,
  depth: Int,
  path: String,
): Result<Parsed<Value>, DecodeError> {
  let start = skipWhitespace(source: source, at: at, length: length)
  if (start >= length) {
    return Err(decodeFailure(path: path, message: "expected json value"))
  }
  let first = byteAt(input: source.bytes, at: start)
  if (first == 34) {
    return match parseStringAt(source: source, at: start, length: length, path: path) {
      Err(error) => Err(error),
      Ok(parsed) => Ok(Parsed(value: JsonString(parsed.value), at: parsed.at)),
    }
  } else if (first == 91) {
    return if (depth >= maxJsonDepth) {
      produce Err(decodeFailure(path: path, message: "JSON nesting limit exceeded"))
    } else {
      produce parseArray(
        source: source,
        at: next(at: start),
        length: length,
        depth: next(at: depth),
        path: path,
        reversed: [],
        index: 0,
        allowEmpty: true,
      )
    }
  } else if (first == 123) {
    return if (depth >= maxJsonDepth) {
      produce Err(decodeFailure(path: path, message: "JSON nesting limit exceeded"))
    } else {
      produce parseObject(
        source: source,
        at: next(at: start),
        length: length,
        depth: next(at: depth),
        path: path,
        reversed: [],
        seen: dict.from(entries: []),
        allowEmpty: true,
      )
    }
  } else if (first == 45 || (first >= 48 && first <= 57)) {
    return parseNumber(source: source, at: start, length: length, path: path)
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
    return Err(decodeFailure(path: path, message: "invalid json value"))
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
  return if (plus(left: at, right: 4) <= source.length
    && byteAt(input: source.bytes, at: at) == a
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
  length: Int,
  depth: Int,
  path: String,
  reversed: List<Value>,
  index: Int,
  allowEmpty: Bool,
): Result<Parsed<Value>, DecodeError> {
  let start = skipWhitespace(source: source, at: at, length: length)
  if (byteAt(input: source.bytes, at: start) == 93) {
    return if (allowEmpty) {
      produce Ok(Parsed(value: JsonArray(list.reverse(of: reversed)), at: next(at: start)))
    } else {
      produce Err(decodeFailure(
        path: childIndexPath(path: path, index: index),
        message: "expected json value",
      ))
    }
  }
  let itemPath = childIndexPath(path: path, index: index)
  return match parseValue(
    source: source,
    at: start,
    length: length,
    depth: depth,
    path: itemPath,
  ) {
    Err(error) => Err(error),
    Ok(parsed) => {
      let delimiterAt = skipWhitespace(source: source, at: parsed.at, length: length)
      let delimiter = byteAt(input: source.bytes, at: delimiterAt)
      if (delimiter == 93) {
        produce Ok(Parsed(
          value: JsonArray(list.reverse(of: list.prepend(item: parsed.value, onto: reversed))),
          at: next(at: delimiterAt),
        ))
      } else if (delimiter == 44) {
        produce parseArray(
          source: source,
          at: next(at: delimiterAt),
          length: length,
          depth: depth,
          path: path,
          reversed: list.prepend(item: parsed.value, onto: reversed),
          index: next(at: index),
          allowEmpty: false,
        )
      } else {
        produce Err(decodeFailure(path: path, message: "expected ',' or ']'"))
      }
    },
  }
}

function parseObject(
  source: JsonSource,
  at: Int,
  length: Int,
  depth: Int,
  path: String,
  reversed: List<Entry<String, Value>>,
  seen: Dict<String, Value>,
  allowEmpty: Bool,
): Result<Parsed<Value>, DecodeError> {
  let start = skipWhitespace(source: source, at: at, length: length)
  if (byteAt(input: source.bytes, at: start) == 125) {
    return if (allowEmpty) {
      produce Ok(Parsed(
        value: JsonObject(dict.from(entries: list.reverse(of: reversed))),
        at: next(at: start),
      ))
    } else {
      produce Err(decodeFailure(path: path, message: "expected string"))
    }
  }
  return match parseStringAt(source: source, at: start, length: length, path: path) {
    Err(error) => Err(error),
    Ok(key) => {
      let fieldPath = childFieldPath(path: path, field: key.value)
      if (dict.has(dict: seen, key: key.value)) {
        produce Err(decodeFailure(path: fieldPath, message: "duplicate field"))
      } else {
        let colonAt = skipWhitespace(source: source, at: key.at, length: length)
        if (byteAt(input: source.bytes, at: colonAt) != 58) {
          produce Err(decodeFailure(path: fieldPath, message: "expected ':'"))
        } else {
          produce match parseValue(
            source: source,
            at: next(at: colonAt),
            length: length,
            depth: depth,
            path: fieldPath,
          ) {
            Err(error) => Err(error),
            Ok(parsed) => {
              let delimiterAt = skipWhitespace(source: source, at: parsed.at, length: length)
              let delimiter = byteAt(input: source.bytes, at: delimiterAt)
              let entry = Entry(key: key.value, value: parsed.value)
              if (delimiter == 125) {
                produce Ok(Parsed(
                  value: JsonObject(dict.from(entries: list.reverse(
                    of: list.prepend(item: entry, onto: reversed),
                  ))),
                  at: next(at: delimiterAt),
                ))
              } else if (delimiter == 44) {
                produce parseObject(
                  source: source,
                  at: next(at: delimiterAt),
                  length: length,
                  depth: depth,
                  path: path,
                  reversed: list.prepend(item: entry, onto: reversed),
                  seen: dict.insert(dict: seen, key: key.value, value: parsed.value),
                  allowEmpty: false,
                )
              } else {
                produce Err(decodeFailure(path: path, message: "expected ',' or '}'"))
              }
            },
          }
        }
      }
    },
  }
}

function rawParse(source: String): Result<Value, DecodeError> {
  let length = string.utf8ByteLength(of: source)
  if (length > maxJsonBytes) {
    return Err(decodeFailure(path: "", message: "json input limit exceeded"))
  }
  let input = JsonSource(
    text: source,
    bytes: bytes.fromUtf8(of: source),
    length: length,
  )
  return match parseValue(source: input, at: 0, length: length, depth: 0, path: "") {
    Err(error) => Err(error),
    Ok(parsed) => {
      let end = skipWhitespace(source: input, at: parsed.at, length: length)
      if (end == length) {
        produce Ok(parsed.value)
      } else {
        produce Err(decodeFailure(
          path: "",
          message: "trailing characters after json value",
        ))
      }
    },
  }
}

function writeError(path: String, message: String): =WriteResult {
  return WriteFailed(error: EncodeError(path: path, message: message))
}

function appendText(builder: =Builder, text: String, path: String): =WriteResult {
  return match appendSlice(
    builder: builder,
    source: text,
    from: 0,
    to: string.utf8ByteLength(of: text),
  ) {
    BuilderReady(=nextBuilder) => WriteReady(builder: nextBuilder),
    BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
  }
}

function appendHexDigit(builder: =Builder, value: Int, path: String): =WriteResult {
  let byte = if (value < 10) {
    produce plus(left: 48, right: value)
  } else {
    produce plus(left: 87, right: value)
  }
  return match appendByte(builder: builder, byte: byte) {
    BuilderReady(=nextBuilder) => WriteReady(builder: nextBuilder),
    BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
  }
}

function writeQuoted(
  source: String,
  builder: =Builder,
  path: String,
): =WriteResult {
  return match appendByte(builder: builder, byte: 34) {
    BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
    BuilderReady(=afterQuote) => writeQuotedRest(
      source: source,
      input: bytes.fromUtf8(of: source),
      at: 0,
      rawStart: 0,
      length: string.utf8ByteLength(of: source),
      builder: afterQuote,
      path: path,
    ),
  }
}

function writeQuotedRest(
  source: String,
  input: Bytes,
  at: Int,
  rawStart: Int,
  length: Int,
  builder: =Builder,
  path: String,
): =WriteResult {
  if (at >= length) {
    return match appendSlice(builder: builder, source: source, from: rawStart, to: at) {
      BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
      BuilderReady(=beforeQuote) => match appendByte(builder: beforeQuote, byte: 34) {
        BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
        BuilderReady(=complete) => WriteReady(builder: complete),
      },
    }
  }
  let byte = byteAt(input: input, at: at)
  if (byte != 34 && byte != 92 && byte >= 32) {
    return writeQuotedRest(
      source: source,
      input: input,
      at: next(at: at),
      rawStart: rawStart,
      length: length,
      builder: builder,
      path: path,
    )
  }
  return match appendSlice(builder: builder, source: source, from: rawStart, to: at) {
    BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
    BuilderReady(=beforeEscape) => writeEscape(
      source: source,
      input: input,
      byte: byte,
      at: next(at: at),
      length: length,
      builder: beforeEscape,
      path: path,
    ),
  }
}

function writeEscape(
  source: String,
  input: Bytes,
  byte: Int,
  at: Int,
  length: Int,
  builder: =Builder,
  path: String,
): =WriteResult {
  let shortEscape = if (byte == 34) {
    produce "\\\""
  } else if (byte == 92) {
    produce "\\\\"
  } else if (byte == 8) {
    produce "\\b"
  } else if (byte == 12) {
    produce "\\f"
  } else if (byte == 10) {
    produce "\\n"
  } else if (byte == 13) {
    produce "\\r"
  } else if (byte == 9) {
    produce "\\t"
  } else {
    produce ""
  }
  if (shortEscape != "") {
    return match appendText(builder: builder, text: shortEscape, path: path) {
      WriteFailed(error) => WriteFailed(error: error),
      WriteReady(=nextBuilder) => writeQuotedRest(
        source: source,
        input: input,
        at: at,
        rawStart: at,
        length: length,
        builder: nextBuilder,
        path: path,
      ),
    }
  }
  return match appendText(builder: builder, text: "\\u00", path: path) {
    WriteFailed(error) => WriteFailed(error: error),
    WriteReady(=prefix) => {
      let high = divided(left: byte, right: 16)
      let low = remainder(left: byte, right: 16)
      produce match appendHexDigit(builder: prefix, value: high, path: path) {
        WriteFailed(error) => WriteFailed(error: error),
        WriteReady(=afterHigh) => match appendHexDigit(
          builder: afterHigh,
          value: low,
          path: path,
        ) {
          WriteFailed(error) => WriteFailed(error: error),
          WriteReady(=afterLow) => writeQuotedRest(
            source: source,
            input: input,
            at: at,
            rawStart: at,
            length: length,
            builder: afterLow,
            path: path,
          ),
        },
      }
    },
  }
}

function writeValue(
  value: Value,
  builder: =Builder,
  depth: Int,
  path: String,
): =WriteResult {
  return match value {
    JsonNull => appendText(builder: builder, text: "null", path: path),
    JsonBool(flag) => appendText(
      builder: builder,
      text: if (flag) { produce "true" } else { produce "false" },
      path: path,
    ),
    JsonInt(number) => if (number < -9007199254740991 || number > maxSafeInteger) {
      produce abandonWrite(
        builder: builder,
        error: EncodeError(path: path, message: "invalid JsonInt"),
      )
    } else {
      produce appendText(builder: builder, text: int.toString(of: number), path: path)
    },
    JsonFloat(number) => appendText(
      builder: builder,
      text: float.toString(of: number),
      path: path,
    ),
    JsonString(text) => writeQuoted(source: text, builder: builder, path: path),
    JsonArray(items) => if (depth >= maxJsonDepth) {
      produce abandonWrite(
        builder: builder,
        error: EncodeError(path: path, message: "JSON nesting limit exceeded"),
      )
    } else {
      produce match appendByte(builder: builder, byte: 91) {
        BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
        BuilderReady(=afterOpen) => writeArray(
          items: items,
          builder: afterOpen,
          depth: next(at: depth),
          path: path,
          index: 0,
          first: true,
        ),
      }
    },
    JsonObject(object) => if (depth >= maxJsonDepth) {
      produce abandonWrite(
        builder: builder,
        error: EncodeError(path: path, message: "JSON nesting limit exceeded"),
      )
    } else {
      produce match appendByte(builder: builder, byte: 123) {
        BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
        BuilderReady(=afterOpen) => writeObject(
          entries: dict.toList(dict: object),
          builder: afterOpen,
          depth: next(at: depth),
          path: path,
          first: true,
        ),
      }
    },
  }
}

function writeArray(
  items: List<Value>,
  builder: =Builder,
  depth: Int,
  path: String,
  index: Int,
  first: Bool,
): =WriteResult {
  return match items {
    [] => match appendByte(builder: builder, byte: 93) {
      BuilderReady(=complete) => WriteReady(builder: complete),
      BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
    },
    [item, ...rest] => {
      let itemPath = childIndexPath(path: path, index: index)
      let =withSeparator = if (first) {
        produce BuilderReady(builder: builder)
      } else {
        produce appendByte(builder: builder, byte: 44)
      }
      produce match withSeparator {
        BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
        BuilderReady(=ready) => match writeValue(
          value: item,
          builder: ready,
          depth: depth,
          path: itemPath,
        ) {
          WriteFailed(error) => WriteFailed(error: error),
          WriteReady(=afterItem) => writeArray(
            items: rest,
            builder: afterItem,
            depth: depth,
            path: path,
            index: next(at: index),
            first: false,
          ),
        },
      }
    },
  }
}

function writeObject(
  entries: List<Entry<String, Value>>,
  builder: =Builder,
  depth: Int,
  path: String,
  first: Bool,
): =WriteResult {
  return match entries {
    [] => match appendByte(builder: builder, byte: 125) {
      BuilderReady(=complete) => WriteReady(builder: complete),
      BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
    },
    [entry, ...rest] => {
      let fieldPath = childFieldPath(path: path, field: entry.key)
      let =withSeparator = if (first) {
        produce BuilderReady(builder: builder)
      } else {
        produce appendByte(builder: builder, byte: 44)
      }
      produce match withSeparator {
        BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
        BuilderReady(=ready) => match writeQuoted(
          source: entry.key,
          builder: ready,
          path: fieldPath,
        ) {
          WriteFailed(error) => WriteFailed(error: error),
          WriteReady(=afterKey) => match appendByte(builder: afterKey, byte: 58) {
            BuilderLimit => writeError(path: path, message: "JSON output limit exceeded"),
            BuilderReady(=beforeValue) => match writeValue(
              value: entry.value,
              builder: beforeValue,
              depth: depth,
              path: fieldPath,
            ) {
              WriteFailed(error) => WriteFailed(error: error),
              WriteReady(=afterValue) => writeObject(
                entries: rest,
                builder: afterValue,
                depth: depth,
                path: path,
                first: false,
              ),
            },
          },
        },
      }
    },
  }
}

function rawStringify(value: Value): Result<String, EncodeError> {
  let =builder = builderCreate(maxBytes: maxJsonBytes)
  return match writeValue(value: value, builder: builder, depth: 0, path: "") {
    WriteFailed(error) => Err(error),
    WriteReady(=complete) => Ok(builderFinish(builder: complete)),
  }
}

// Web engines already ship highly optimized JSON primitives. The target
// implementation replaces only these private fallbacks; the typed public API
// and its contracts remain Uno-owned and identical on every target.
extern "./json_value_shim.mjs" for web implements {
  parse as rawParse
  stringify as rawStringify
}

export function parse(source: String): Result<Value, DecodeError> {
  return rawParse(source: source)
}

export function stringify(value: Value): Result<String, EncodeError> {
  return rawStringify(value: value)
}
