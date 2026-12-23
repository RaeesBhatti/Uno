// uno:form — application/x-www-form-urlencoded component codec (pure Uno).
// Decode: '+' → space, then %HH. Encode: encodeURIComponent-style (space as %20).

import "uno:string"
import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:bytes/builder" as buffer
import { type =ByteBuilder, type =ByteBuilderStep, Appended, BuilderFailed } from "uno:bytes/builder"
import "uno:list"

export type FormError = FormError(message: String)

type Mode = Encode | Permissive | Strict
type Chunk = Chunk(next: Int, data: Bytes)

/// Decode one form-urlencoded component (e.g. value after '=').
export function decodeComponent(s: String): String {
  return match transform(s, mode: Permissive) {
    Ok(text) => text,
    Err(_) => panic("form permissive decoding invariant"),
  }
}

/// Decode a form component as UTF-8 and reject malformed percent escapes.
/// Request boundaries should use this operation; `decodeComponent` remains a
/// permissive compatibility helper for existing callers.
export function decodeComponentStrict(s: String): Result<String, FormError> {
  return transform(s, mode: Strict)
}

/// Encode one form-urlencoded component (encodeURIComponent-style).
export function encodeComponent(s: String): String {
  return match transform(s, mode: Encode) {
    Ok(text) => text,
    Err(_) => panic("form encoding invariant"),
  }
}

function add(a: Int, b: Int): Int {
  return match a + b | Ok(value) => value | Err(_) => panic("form component index overflow")
}

function byte(source: Bytes, at: Int): Int {
  return match bytes.readU8(of: source, at) | Ok(value) => value | Err(_) => panic("form byte index invariant")
}

function transform(s: String, mode: Mode): Result<String, FormError> {
  let source = bytes.fromUtf8(of: s)
  let length = bytes.length(of: source)
  let first = nextChange(source, at: 0, end: length, mode)
  if (first == length) {
    // Strict decoding has always passed an initial BOM through bytes.toUtf8.
    if (mode == Strict && string.firstUtf8Byte(of: s) == 239) {
      return asText(data: source)
    }
    return Ok(s)
  }
  let data = try chunks(source, at: first, length, mode, reversed: [])
  let result = first == 0 ? data : bytes.concat(left: bytes.slice(of: source, from: 0, to: first), right: data)
  if (mode != Strict && string.firstUtf8Byte(of: s) == 239) {
    // A UTF-8 decoder may strip the BOM, but these two APIs preserve it.
    let prefixed = try asText(data: bytes.concat(left: bytes.u8(of: 32), right: result))
    return Ok(string.slice(of: prefixed, from: 1, to: string.length(of: prefixed)))
  }
  return asText(data: result)
}

function asText(data: Bytes): Result<String, FormError> {
  return match bytes.toUtf8(of: data) {
    None => Err(FormError(message: "percent escapes are not valid UTF-8")),
    Some(text) => Ok(text),
  }
}

// Coalesce untouched spans, including non-ASCII text (historically left
// unescaped by this encoder). No builder is needed for unchanged inputs.
function nextChange(source: Bytes, at: Int, end: Int, mode: Mode): Int {
  if (at >= end) { return at }
  let ch = byte(source, at)
  if (mode == Encode) {
    if (ch < 128 && !(ch >= 65 && ch <= 90 || ch >= 97 && ch <= 122 || ch >= 48 && ch <= 57
      || ch == 45 || ch == 95 || ch == 46 || ch == 33 || ch == 126 || ch >= 39 && ch <= 42)) {
      return at
    }
  } else if (ch == 37 || ch == 43) {
    return at
  }
  return nextChange(source, at: add(a: at, b: 1), end, mode)
}

// Bound the linear builder handoff depth independently of the component
// length. Validate UTF-8 only once, after joining all decoded chunks.
function chunks(source: Bytes, at: Int, length: Int, mode: Mode, reversed: List<Bytes>): Result<Bytes, FormError> {
  let limit = add(a: at, b: 1024)
  let end = limit < length ? limit : length
  let size = match end - at | Ok(n) => n | Err(_) => panic("form chunk size invariant")
  // A literal '%' at the boundary may retain two more four-byte scalars.
  let capacity = mode == Encode ? add(a: size, b: add(a: size, b: size)) : add(a: size, b: 8)
  let =output = match buffer.create(maximumBytes: capacity) {
    Ok(=builder) => builder,
    Err(_) => panic("form buffer size invariant"),
  }
  let part = try write(source, at, end, length, mode, output)
  if (part.next == length) {
    return match reversed {
      [] => Ok(part.data),
      _ => Ok(bytes.concatAll(chunks: list.reverse(of: list.prepend(item: part.data, onto: reversed)))),
    }
  }
  return chunks(source, at: part.next, length, mode, reversed: list.prepend(item: part.data, onto: reversed))
}

function written(step: =ByteBuilderStep): =ByteBuilder {
  return match step {
    Appended(=output) => output,
    BuilderFailed(=output, _) => {
      buffer.discard(builder: output)
      produce panic("form buffer write invariant")
    },
  }
}

function write(source: Bytes, at: Int, end: Int, length: Int, mode: Mode, output: =ByteBuilder): Result<Chunk, FormError> {
  let start = nextChange(source, at, end, mode)
  let =prefix = if (start > at) {
    produce written(step: buffer.appendBytes(builder: output, data: bytes.slice(of: source, from: at, to: start)))
  } else { produce output }
  if (start >= end) {
    return Ok(Chunk(next: start, data: buffer.finish(builder: prefix)))
  }
  let next = add(a: start, b: 1)
  let ch = byte(source, at: start)
  if (mode == Encode) {
    let high = match ch / 16 | Ok(n) => n | Err(_) => panic("form quotient invariant")
    let low = match ch % 16 | Ok(n) => n | Err(_) => panic("form remainder invariant")
    let upper = match hexDigit(n: high) * 256 | Ok(n) => n | Err(_) => panic("form hex invariant")
    let =percent = written(step: buffer.appendU8(builder: prefix, value: 37))
    let =escaped = written(step: buffer.appendU16Be(builder: percent, value: add(a: upper, b: hexDigit(n: low))))
    return write(source, at: next, end, length, mode, output: escaped)
  }
  if (ch == 43) {
    let =space = written(step: buffer.appendU8(builder: prefix, value: 32))
    return write(source, at: next, end, length, mode, output: space)
  }

  // The permissive decoder treats a complete escape as three code points,
  // even if malformed, and expands ASCII only. Preserve any '+' inside it.
  let second = afterCharacter(source, at: next, length)
  if (second >= length) {
    if (mode == Strict) {
      buffer.discard(builder: prefix)
      return Err(FormError(message: "incomplete percent escape"))
    }
    let =literal = written(step: buffer.appendU8(builder: prefix, value: 37))
    return write(source, at: next, end, length, mode, output: literal)
  }
  let high = hexValue(ch: byte(source, at: next))
  let low = hexValue(ch: byte(source, at: second))
  if (high < 0 || low < 0 || (mode == Permissive && high > 7)) {
    if (mode == Strict) {
      buffer.discard(builder: prefix)
      return Err(FormError(message: "invalid percent escape"))
    }
    let after = afterCharacter(source, at: second, length)
    let =literal = written(step: buffer.appendBytes(builder: prefix, data: bytes.slice(of: source, from: start, to: after)))
    return write(source, at: after, end, length, mode, output: literal)
  }
  let upper = match high * 16 | Ok(n) => n | Err(_) => panic("form hex invariant")
  let =decoded = written(step: buffer.appendU8(builder: prefix, value: add(a: upper, b: low)))
  return write(source, at: add(a: second, b: 1), end, length, mode, output: decoded)
}

function afterCharacter(source: Bytes, at: Int, length: Int): Int {
  if (at == length) { return length }
  let lead = byte(source, at)
  let width = if (lead < 128) { produce 1 } else if (lead < 224) { produce 2 } else if (lead < 240) { produce 3 } else { produce 4 }
  return add(a: at, b: width)
}

function hexValue(ch: Int): Int {
  if (ch >= 48 && ch <= 57) { return add(a: ch, b: -48) }
  if (ch >= 65 && ch <= 70) { return add(a: ch, b: -55) }
  if (ch >= 97 && ch <= 102) { return add(a: ch, b: -87) }
  return -1
}

function hexDigit(n: Int): Int {
  return add(a: n, b: n < 10 ? 48 : 55)
}
