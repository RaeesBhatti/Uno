import "uno:string" as string
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "posix:fs" as fs
import "posix:path" as path
import "posix:env" as env
import "posix:io" as io
import "posix:clock" as clock
import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let fixture = match env.args(unused: 0) {
    Ok([_, fixture]) => fixture,
    _ => try Err(TestFailure(message: "usage: string_lowercase_native <oracle-fixture>")),
  }
  let file = match path.fromString(value: fixture) { Ok(value) => value, Err(error) => try Err(TestFailure(message: error.message)) }
  let data = match fs.readBytes(path: file, maximumBytes: 67108864) { Ok(value) => value, Err(error) => try Err(TestFailure(message: error.message)) }
  let at = try scalars(data: data, scalar: 0, at: 0)
  io.print(message: "PASS posix 1112064 Unicode scalar values compared with Node")
  return contexts(data: data, at: at, count: 0)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}

function add(left: Int, right: Int): Int {
  return match left + right { Ok(value) => value, Err(_) => left }
}

function readLength(data: Bytes, at: Int): Result<Int, TestFailure> {
  let length = match bytes.readI32Be(of: data, at: at) { Ok(value) => value, Err(_) => try Err(TestFailure(message: "truncated lowercase oracle length")) }
  if (length < 0) { return Err(TestFailure(message: "negative lowercase oracle length")) }
  return Ok(length)
}

function readString(data: Bytes, at: Int, length: Int): Result<String, TestFailure> {
  let end = add(left: at, right: length)
  if (end > bytes.length(of: data)) { return Err(TestFailure(message: "truncated lowercase oracle string")) }
  return Ok(match bytes.toUtf8(of: bytes.slice(of: data, from: at, to: end)) {
    Some(value) => value,
    None => "",
  })
}

function scalars(data: Bytes, scalar: Int, at: Int): Result<Int, TestFailure> {
  if (scalar == 1114112) { return Ok(at) }
  if (scalar == 55296) { return scalars(data: data, scalar: 57344, at: at) }
  let length = match bytes.readU8(of: data, at: at) { Ok(value) => value, Err(_) => 0 }
  let start = add(left: at, right: 1)
  let expected = try readString(data: data, at: start, length: length)
  let source = match string.fromCodePoint(of: scalar) { Ok(value) => value, Err(_) => "" }
  let actual = string.toLowerCase(of: source)
  if (actual != expected) { return Err(TestFailure(message: "lowercase scalar mismatch at decimal " + int.toString(of: scalar))) }
  return scalars(data: data, scalar: add(left: scalar, right: 1), at: add(left: start, right: length))
}

function now(): Result<Int, TestFailure> {
  return Ok(match clock.monotonicMilliseconds(unused: 0) { Ok(value) => value, Err(error) => try Err(TestFailure(message: error.message)) })
}

function contexts(data: Bytes, at: Int, count: Int): Result<Int, TestFailure> {
  if (at == bytes.length(of: data)) {
    io.print(message: "PASS posix " + int.toString(of: count) + " contexts including ASCII and mixed 1 MB inputs")
    return Ok(0)
  }
  let inputLength = try readLength(data: data, at: at)
  let expectedLength = try readLength(data: data, at: add(left: at, right: 4))
  let start = add(left: at, right: 8)
  let expectedStart = add(left: start, right: inputLength)
  let input = try readString(data: data, at: start, length: inputLength)
  let expected = try readString(data: data, at: expectedStart, length: expectedLength)
  let started = try now()
  let actual = string.toLowerCase(of: input)
  let elapsed = match (try now()) - started { Ok(value) => value, Err(_) => try Err(TestFailure(message: "lowercase test clock invariant")) }
  if (actual != expected) { return Err(TestFailure(message: "lowercase context mismatch at case " + int.toString(of: count))) }
  if (inputLength == 1000000) {
    io.print(message: "TIMING posix case=" + int.toString(of: count) + " bytes=1000000 milliseconds=" + int.toString(of: elapsed))
  }
  return contexts(data: data, at: add(left: expectedStart, right: expectedLength), count: add(left: count, right: 1))
}
