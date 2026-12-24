import "posix:env" as fixtureEnv
// Bounded whole-file reads preserve their size, file-kind, UTF-8, and error
// context contracts while their orchestration lives in ordinary Uno.
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "posix:fs" as fs
import "posix:path" as path
import { type Path } from "posix:path"
import {
  type SystemError,
  InvalidData,
  InvalidInput,
  ResourceLimit,
  Unsupported,
} from "posix:system"
import "uno:log"

type TestFailure = TestFailure(message: String)

type Probe = Passed | Failed

function requiredPath(value: String): Result<Path, TestFailure> {
  return Ok(match path.fromString(value: value) {
    Ok(pathValue) => pathValue,
    Err(error) => try Err(TestFailure(message: "invalid fixture path: " + error.message)),
  })
}

function writeFixture(pathValue: Path, contents: Bytes): Int {
  return match fs.writeBytes(path: pathValue, contents: contents) {
    Ok(_) => 0,
    Err(_) => 1,
  }
}

function doubledBytes(of: Bytes, remaining: Int): Bytes {
  if (remaining == 0) {
    return of
  }
  let next = match remaining - 1 {
    Ok(value) => value,
    Err(_) => remaining,
  }
  return doubledBytes(
    of: bytes.concat(left: of, right: of),
    remaining: next,
  )
}

function resourceLimitIsContextual(
  result: Result<Bytes, SystemError>,
  subject: String,
): Probe {
  return match result {
    Err(SystemError(ResourceLimit, operation, Some(found), None, message)) =>
      if (operation == "fs.readBytes"
        && found == subject
        && message == "file exceeds maximumBytes") {
        produce Passed
      } else {
        produce Failed
      },
    _ => Failed,
  }
}

function invalidBoundIsContextual(
  result: Result<Bytes, SystemError>,
  subject: String,
): Probe {
  return match result {
    Err(SystemError(InvalidInput, operation, Some(found), Some(_), message)) =>
      if (operation == "fs.readBytes"
        && found == subject
        && message == "maximumBytes must be between 0 and 67108864") {
        produce Passed
      } else {
        produce Failed
      },
    _ => Failed,
  }
}

function invalidTextIsContextual(pathValue: Path, subject: String): Probe {
  return match fs.readText(path: pathValue, maximumBytes: 4) {
    Err(SystemError(InvalidData, operation, Some(found), Some(_), message)) =>
      if (operation == "fs.readText"
        && found == subject
        && message == "file is not valid UTF-8") {
        produce Passed
      } else {
        produce Failed
      },
    _ => Failed,
  }
}

function directoryIsRejected(pathValue: Path, subject: String): Probe {
  return match fs.readBytes(path: pathValue, maximumBytes: 16) {
    Err(SystemError(Unsupported, operation, Some(found), None, message)) =>
      if (operation == "fs.readBytes"
        && found == subject
        && message == "bounded whole-file reads require a regular file") {
        produce Passed
      } else {
        produce Failed
      },
    _ => Failed,
  }
}

function checks(): Result<Int, TestFailure> {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Ok(Some(value)) => value, _ => try Err(TestFailure(message: "fixture requires TMPDIR")) }
  let dataPath = try requiredPath(value: tempRoot + "/uno-fs-bounded-read-data.bin")
  let emptyPath = try requiredPath(value: tempRoot + "/uno-fs-bounded-read-empty.bin")
  let largePath = try requiredPath(value: tempRoot + "/uno-fs-bounded-read-large.bin")
  let directoryPath = try requiredPath(value: tempRoot)
  let data = bytes.u8List(of: [65, 0, 66, 255])
  let largeData = doubledBytes(of: bytes.u8(of: 65), remaining: 21)
  let dataSubject = path.display(path: dataPath)
  let emptySubject = path.display(path: emptyPath)
  let directorySubject = path.display(path: directoryPath)
  let wroteData = writeFixture(pathValue: dataPath, contents: data)
  let wroteEmpty = writeFixture(pathValue: emptyPath, contents: bytes.empty)
  let wroteLarge = writeFixture(pathValue: largePath, contents: largeData)

  if (wroteData != 0 || wroteEmpty != 0 || wroteLarge != 0) {
    return Ok(1)
  }

  let exact = fs.readBytes(path: dataPath, maximumBytes: 4)
  if (exact != Ok(data)) {
    return Ok(2)
  }
  if (resourceLimitIsContextual(
    result: fs.readBytes(path: dataPath, maximumBytes: 3),
    subject: dataSubject,
  ) != Passed) {
    return Ok(3)
  }
  if (invalidBoundIsContextual(
    result: fs.readBytes(path: dataPath, maximumBytes: -1),
    subject: dataSubject,
  ) != Passed) {
    return Ok(4)
  }
  if (invalidBoundIsContextual(
    result: fs.readBytes(path: dataPath, maximumBytes: 67108865),
    subject: dataSubject,
  ) != Passed) {
    return Ok(5)
  }
  if (fs.readBytes(path: emptyPath, maximumBytes: 0) != Ok(bytes.empty)) {
    return Ok(6)
  }
  if (resourceLimitIsContextual(
    result: fs.readBytes(path: dataPath, maximumBytes: 0),
    subject: dataSubject,
  ) != Passed) {
    return Ok(7)
  }
  if (invalidTextIsContextual(pathValue: dataPath, subject: dataSubject) != Passed) {
    return Ok(8)
  }
  if (directoryIsRejected(pathValue: directoryPath, subject: directorySubject) != Passed) {
    return Ok(9)
  }
  if (emptySubject == "") {
    return Ok(10)
  }
  if (fs.readBytes(path: largePath, maximumBytes: 2097152) != Ok(largeData)) {
    return Ok(11)
  }

  return Ok(0)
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
