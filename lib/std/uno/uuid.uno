import "uno:bytes" as byteOps
import { type Bytes } from "uno:bytes"
import "uno:bytes/builder" as buffer
import { type =ByteBuilder, type =ByteBuilderStep, Appended, BuilderFailed } from "uno:bytes/builder"
import "uno:string" as string

export type Uuid =
  | Uuid(private raw: Bytes)

export type UuidError =
  | UuidError(message: String)

export let nilUuid: Uuid = Uuid(raw: byteOps.fromIntList(of: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))

export function fromBytes(bytes: Bytes): Result<Uuid, UuidError> {
  return byteOps.length(of: bytes) == 16 ? Ok(Uuid(raw: byteOps.slice(of: bytes, from: 0, to: 16))) : Err(UuidError(message: "UUID must contain exactly 16 bytes"))
}

export function toBytes(of: Uuid): Bytes {
  return byteOps.slice(of: of.raw, from: 0, to: 16)
}

function builder(size: Int): =ByteBuilder {
  return match buffer.create(maximumBytes: size) {
    Ok(=output) => output,
    Err(_) => panic("UUID buffer size invariant"),
  }
}

function written(step: =ByteBuilderStep): =ByteBuilder {
  return match step {
    Appended(=output) => output,
    BuilderFailed(=output, _) => {
      buffer.discard(builder: output)
      produce panic("UUID buffer write invariant")
    },
  }
}

function octet(source: Bytes, at: Int): Int {
  return match byteOps.readU8(of: source, at) {
    Ok(value) => value,
    Err(_) => panic("UUID byte index invariant"),
  }
}

function digit(byte: Int): Int {
  if (byte >= 48 && byte <= 57) { return plus(a: byte, b: -48) }
  if (byte >= 65 && byte <= 70) { return plus(a: byte, b: -55) }
  if (byte >= 97 && byte <= 102) { return plus(a: byte, b: -87) }
  return -1
}

export function parse(text: String): Result<Uuid, UuidError> {
  let length = string.length(of: text)
  if (length != 32 && length != 36) {
    return Err(UuidError(message: "UUID must be 32 hex digits or canonical 36-character form"))
  }
  let source = byteOps.fromUtf8(of: text)
  if (length == 36) {
    // Malformed Unicode inputs still report hyphen errors by code point.
    let misplaced = if (byteOps.length(of: source) == 36) {
      produce octet(source, at: 8) != 45 || octet(source, at: 13) != 45
        || octet(source, at: 18) != 45 || octet(source, at: 23) != 45
    } else {
      produce string.indexOf(of: text, needle: "-", from: 8) != Some(8)
        || string.indexOf(of: text, needle: "-", from: 13) != Some(13)
        || string.indexOf(of: text, needle: "-", from: 18) != Some(18)
        || string.indexOf(of: text, needle: "-", from: 23) != Some(23)
    }
    if (misplaced) {
      return Err(UuidError(message: "UUID has misplaced hyphens"))
    }
  }
  return readHex(source, at: 0, length, output: builder(size: 16))
}

function readHex(source: Bytes, at: Int, length: Int, output: =ByteBuilder): Result<Uuid, UuidError> {
  if (at == length) {
    return Ok(Uuid(raw: buffer.finish(builder: output)))
  }
  let skip = length == 36 && (at == 8 || at == 13 || at == 18 || at == 23)
  let start = skip ? plus(a: at, b: 1) : at
  let hi = digit(byte: octet(source, at: start))
  let lo = digit(byte: octet(source, at: plus(a: start, b: 1)))
  if (hi < 0 || lo < 0) {
    buffer.discard(builder: output)
    return Err(UuidError(message: "UUID contains non-hexadecimal characters"))
  }
  let byte = plus(a: times(a: hi, b: 16), b: lo)
  return readHex(source, at: plus(a: start, b: 2), length,
    output: written(step: buffer.appendU8(builder: output, value: byte)))
}

export function toString(of: Uuid): String {
  return writeHex(source: of.raw, at: 0, output: builder(size: 36))
}

function hex(value: Int): Int {
  return plus(a: value, b: value < 10 ? 48 : 87)
}

function hexPair(byte: Int): Int {
  let high = match byte / 16 | Ok(value) => value | Err(_) => panic("UUID arithmetic invariant")
  return plus(a: times(a: hex(value: high), b: 256), b: hex(value: modulo(a: byte, b: 16)))
}

function writeHex(source: Bytes, at: Int, output: =ByteBuilder): String {
  if (at == 16) {
    return match byteOps.toUtf8(of: buffer.finish(builder: output)) {
      Some(value) => value,
      None => panic("UUID text invariant"),
    }
  }
  let =prefix = if (at == 4 || at == 6 || at == 8 || at == 10) {
    produce written(step: buffer.appendU8(builder: output, value: 45))
  } else { produce output }
  let left = hexPair(byte: octet(source, at))
  let right = hexPair(byte: octet(source, at: plus(a: at, b: 1)))
  let word = plus(a: times(a: left, b: 65536), b: right)
  return writeHex(source, at: plus(a: at, b: 2),
    output: written(step: buffer.appendU32Be(builder: prefix, value: word)))
}

export function v4FromRandom(random16: Bytes): Result<Uuid, UuidError> {
  if (byteOps.length(of: random16) != 16) {
    return Err(UuidError(message: "UUID random input must contain exactly 16 bytes"))
  }

  let version = plus(a: 64, b: modulo(a: octet(source: random16, at: 6), b: 16))
  let variant = plus(a: 128, b: modulo(a: octet(source: random16, at: 8), b: 64))
  let =prefix = written(step: buffer.appendBytes(builder: builder(size: 16),
    data: byteOps.slice(of: random16, from: 0, to: 6)))
  let =middle = written(step: buffer.appendU16Be(builder: prefix,
    value: plus(a: times(a: version, b: 256), b: octet(source: random16, at: 7))))
  let =marked = written(step: buffer.appendU8(builder: middle, value: variant))
  let =output = written(step: buffer.appendBytes(builder: marked,
    data: byteOps.slice(of: random16, from: 9, to: 16)))
  return Ok(Uuid(raw: buffer.finish(builder: output)))
}

function plus(a: Int, b: Int): Int {
  return match a + b | Ok(value) => value | Err(_) => panic("UUID arithmetic invariant")
}

function times(a: Int, b: Int): Int {
  return match a * b | Ok(value) => value | Err(_) => panic("UUID arithmetic invariant")
}

function modulo(a: Int, b: Int): Int {
  return match a % b | Ok(value) => value | Err(_) => panic("UUID arithmetic invariant")
}
