import "uno:bytes" as byteOps
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import "uno:list" as list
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

function digit(ch: String): Int {
  let alphabet = "0123456789abcdef"
  return match string.indexOf(of: alphabet, needle: string.toLowerCase(of: ch), from: 0) {
    Some(position) => position,
    None => -1,
  }
}

function readHex(text: String, at: Int, values: List<Int>): Result<Uuid, UuidError> {
  if (at == 32) {
    return fromBytes(bytes: byteOps.fromIntList(of: list.reverse(of: values)))
  }

  let hi = digit(ch: string.slice(of: text, from: at, to: plus(a: at, b: 1)))
  let lo = digit(ch: string.slice(of: text, from: plus(a: at, b: 1), to: plus(a: at, b: 2)))
  if (hi < 0 || lo < 0) {
    return Err(UuidError(message: "UUID contains non-hexadecimal characters"))
  }

  return readHex(
    text,
    at: plus(a: at, b: 2),
    values: list.prepend(item: plus(a: times(a: hi, b: 16), b: lo), onto: values),
  )
}

export function parse(text: String): Result<Uuid, UuidError> {
  if (string.length(of: text) == 36 && (string.slice(of: text, from: 8, to: 9) != "-" || string.slice(of: text, from: 13, to: 14) != "-" || string.slice(of: text, from: 18, to: 19) != "-" || string.slice(of: text, from: 23, to: 24) != "-")) {
    return Err(UuidError(message: "UUID has misplaced hyphens"))
  }

  let compact = string.length(of: text) == 36 ? string.slice(of: text, from: 0, to: 8) + string.slice(of: text, from: 9, to: 13) + string.slice(of: text, from: 14, to: 18) + string.slice(of: text, from: 19, to: 23) + string.slice(of: text, from: 24, to: 36) : text
  if (string.length(of: compact) != 32) {
    return Err(UuidError(message: "UUID must be 32 hex digits or canonical 36-character form"))
  }

  return readHex(text: compact, at: 0, values: [])
}

export function toString(of: Uuid): String {
  let hex = crypto.encodeHex(of: of.raw)
  return string.slice(of: hex, from: 0, to: 8) + "-" + string.slice(of: hex, from: 8, to: 12) + "-" + string.slice(of: hex, from: 12, to: 16) + "-" + string.slice(of: hex, from: 16, to: 20) + "-" + string.slice(of: hex, from: 20, to: 32)
}

export function v4FromRandom(random16: Bytes): Result<Uuid, UuidError> {
  if (byteOps.length(of: random16) != 16) {
    return Err(UuidError(message: "UUID random input must contain exactly 16 bytes"))
  }

  return fromBytes(bytes: v4Bytes(source: random16, at: 0, reversed: []))
}

function v4Bytes(source: Bytes, at: Int, reversed: List<Int>): Bytes {
  if (at == 16) {
    return byteOps.fromIntList(of: list.reverse(of: reversed))
  }

  let raw = match byteOps.readU8(of: source, at) {
    Ok(value) => value,
    Err(_) => panic("UUID byte index invariant"),
  }
  let modified = match at {
    6 => plus(a: 64, b: modulo(a: raw, b: 16)),
    8 => plus(a: 128, b: modulo(a: raw, b: 64)),
    _ => raw,
  }

  return v4Bytes(source, at: plus(a: at, b: 1), reversed: list.prepend(item: modified, onto: reversed))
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
