import "posix:env" as fixtureEnv
import "uno:bytes"
import "uno:time/date" as date
import "uno:int"
import "posix:fs"
import "posix:path"
import { type Path } from "posix:path"
import "posix:process"
import {
  Exited, Signaled, ChildProcess, InheritEnvironment, InheritWorkingDirectory,
  RunStatusFinished, RunStatusWaitFailed, RunStatusFinishedWithCleanupErrors,
  RunStatusWaitFailedWithCleanupErrors,
} from "posix:process"
import "uno:list"
import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Ok(Some(value)) => value, _ => try Err(TestFailure(message: "fixture requires TMPDIR")) }
  let rootText = tempRoot + "/uno-fs-write-beneath-" + int.toString(
    of: date.nowMs(unused: 0),
  )
  let setup = (try commandExit(arguments: ["mkdir", "-p", rootText + "/real"])) == 0
    && (try commandExit(arguments: ["ln", "-s", rootText + "/real", rootText + "/linked-parent"])) == 0
    && (try commandExit(arguments: ["ln", "-s", rootText + "/outside", rootText + "/real/linked-file"])) == 0
  let result = if (!setup) {
    produce 10
  } else {
    produce try probe(root: try requiredPath(value: rootText))
  }
  let cleaned = try commandExit(arguments: ["rm", "-rf", rootText])
  return Ok(if (cleaned == 0) { produce result } else { produce 11 })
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

function probe(root: Path): Result<Int, TestFailure> {
  let file = try requiredPath(value: "real/value.txt")
  let first = fs.writeBytesBeneath(
    root: root,
    relative: file,
    contents: bytes.fromUtf8(of: "first"),
  )
  let replacement = fs.writeBytesBeneath(
    root: root,
    relative: file,
    contents: bytes.fromUtf8(of: "replacement"),
  )
  let readBack = fs.readBytesBeneath(
    root: root,
    relative: file,
    maximumBytes: 64,
  )
  let range = fs.readBytesRangeBeneath(
    root: root,
    relative: file,
    offset: 4,
    maximumBytes: 3,
  )
  let escaped = fs.writeBytesBeneath(
    root: root,
    relative: try requiredPath(value: "../escaped.txt"),
    contents: bytes.fromUtf8(of: "escape"),
  )
  let linkedParent = fs.writeBytesBeneath(
    root: root,
    relative: try requiredPath(value: "linked-parent/value.txt"),
    contents: bytes.fromUtf8(of: "escape"),
  )
  let linkedFile = fs.writeBytesBeneath(
    root: root,
    relative: try requiredPath(value: "real/linked-file"),
    contents: bytes.fromUtf8(of: "escape"),
  )
  // Keep results with distinct success types out of one homogeneous List.
  return Ok(match [first, replacement, escaped, linkedParent, linkedFile] {
    [Ok(_), Ok(_), Err(_), Err(_), Err(_)] => match [readBack, range] {
      [Ok(contents), Ok(part)] => if (
        bytes.toUtf8(of: contents) == Some("replacement") &&
        bytes.toUtf8(of: part) == Some("ace")
      ) { produce 0 } else { produce 12 },
      _ => 13,
    },
    _ => 13,
  })
}

function commandExit(arguments: List<String>): Result<Int, TestFailure> {
  return Ok(match runFixture(cmd: "/usr/bin/env", args: arguments) {
    Err(FixtureError(message)) => try Err(TestFailure(message: message)),
    Ok(exitCode) => exitCode,
  })
}

function requiredPath(value: String): Result<Path, TestFailure> {
  return Ok(match path.fromString(value: value) {
    Err(error) => try Err(TestFailure(message: error.message)),
    Ok(result) => result,
  })
}

type FixtureError = FixtureError(message: String)

function runFixture(cmd: String, args: List<String>): Result<Int, FixtureError> {
  return match process.command(program: cmd, arguments: args) {
    Err(error) => Err(FixtureError(message: "invalid fixture command " + cmd + ": " + error.message)),
    Ok(command) => match process.runInherited(
      command: command, environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory, family: ChildProcess,
    ) {
      Err(error) => Err(FixtureError(message: "fixture spawn " + cmd + ": " + error.message)),
      Ok(RunStatusFinished(Exited(code))) => Ok(code),
      Ok(RunStatusFinished(Signaled(signal))) => Err(FixtureError(message: "fixture signaled: " + inspect(signal))),
      Ok(RunStatusFinishedWithCleanupErrors(status, errors)) => Err(FixtureError(message: "fixture cleanup failed: " + inspect(status) + "; " + inspect(errors))),
      Ok(RunStatusWaitFailed(=child, error)) => process.abortAfterCleanupFailure(process: child, errors: [error], operation: "filesystem fixture " + cmd),
      Ok(RunStatusWaitFailedWithCleanupErrors(=child, error, errors)) => process.abortAfterCleanupFailure(process: child, errors: list.prepend(item: error, onto: errors), operation: "filesystem fixture " + cmd),
    },
  }
}
