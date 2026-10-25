import "uno:string" as string
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "posix:fs" as fs
import "posix:path" as path
import "posix:env" as env
import "posix:io" as io
import "posix:clock" as clock

export function main(): Int {
  let fixture = match env.args(unused: 0) {
    [_, fixture] => fixture,
    _ => panic("usage: string_lowercase_native <oracle-fixture>"),
  }
  let file = match path.fromString(value: fixture) { Ok(value) => value, Err(error) => panic(error.message) }
  let data = match fs.readBytes(path: file, maximumBytes: 67108864) { Ok(value) => value, Err(error) => panic(error.message) }
  let at = scalars(data: data, scalar: 0, at: 0)
  io.print(message: "PASS posix 1112064 Unicode scalar values compared with Node")
  return contexts(data: data, at: at, count: 0)
}

function add(left: Int, right: Int): Int {
  return match left + right { Ok(value) => value, Err(_) => panic("lowercase test offset overflow") }
}

function readLength(data: Bytes, at: Int): Int {
  let length = match bytes.readI32Be(of: data, at: at) { Ok(value) => value, Err(_) => panic("truncated lowercase oracle length") }
  if (length < 0) { return panic("negative lowercase oracle length") }
  return length
}

function readString(data: Bytes, at: Int, length: Int): String {
  let end = add(left: at, right: length)
  if (end > bytes.length(of: data)) { return panic("truncated lowercase oracle string") }
  return match bytes.toUtf8(of: bytes.slice(of: data, from: at, to: end)) {
    Some(value) => value,
    None => panic("invalid UTF-8 in lowercase oracle"),
  }
}

function scalars(data: Bytes, scalar: Int, at: Int): Int {
  if (scalar == 1114112) { return at }
  if (scalar == 55296) { return scalars(data: data, scalar: 57344, at: at) }
  let length = match bytes.readU8(of: data, at: at) { Ok(value) => value, Err(_) => panic("truncated lowercase oracle byte") }
  let start = add(left: at, right: 1)
  let expected = readString(data: data, at: start, length: length)
  let actual = string.toLowerCase(of: string.fromCodePoint(of: scalar))
  if (actual != expected) { return panic("lowercase scalar mismatch at decimal " + int.toString(of: scalar)) }
  return scalars(data: data, scalar: add(left: scalar, right: 1), at: add(left: start, right: length))
}

function now(): Int {
  return match clock.monotonicMilliseconds(unused: 0) { Ok(value) => value, Err(error) => panic(error.message) }
}

function contexts(data: Bytes, at: Int, count: Int): Int {
  if (at == bytes.length(of: data)) {
    io.print(message: "PASS posix " + int.toString(of: count) + " contexts including ASCII and mixed 1 MB inputs")
    return 0
  }
  let inputLength = readLength(data: data, at: at)
  let expectedLength = readLength(data: data, at: add(left: at, right: 4))
  let start = add(left: at, right: 8)
  let expectedStart = add(left: start, right: inputLength)
  let input = readString(data: data, at: start, length: inputLength)
  let expected = readString(data: data, at: expectedStart, length: expectedLength)
  let started = now()
  let actual = string.toLowerCase(of: input)
  let elapsed = match now() - started { Ok(value) => value, Err(_) => panic("lowercase test clock invariant") }
  if (actual != expected) { return panic("lowercase context mismatch at case " + int.toString(of: count)) }
  if (inputLength == 1000000) {
    io.print(message: "TIMING posix case=" + int.toString(of: count) + " bytes=1000000 milliseconds=" + int.toString(of: elapsed))
  }
  return contexts(data: data, at: add(left: expectedStart, right: expectedLength), count: add(left: count, right: 1))
}
