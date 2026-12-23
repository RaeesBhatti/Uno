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

export function main(): Int {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Some(value) => value, None => panic("fixture requires TMPDIR") }
  let rootText = tempRoot + "/uno-fs-write-beneath-" + int.toString(
    of: date.nowMs(unused: 0),
  )
  let setup = commandExit(arguments: ["mkdir", "-p", rootText + "/real"]) == 0
    && commandExit(arguments: ["ln", "-s", rootText + "/real", rootText + "/linked-parent"]) == 0
    && commandExit(arguments: ["ln", "-s", rootText + "/outside", rootText + "/real/linked-file"]) == 0
  let result = if (!setup) {
    produce 10
  } else {
    produce probe(root: requiredPath(value: rootText))
  }
  let cleaned = commandExit(arguments: ["rm", "-rf", rootText])
  return if (cleaned == 0) { produce result } else { produce 11 }
}

function probe(root: Path): Int {
  let file = requiredPath(value: "real/value.txt")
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
    relative: requiredPath(value: "../escaped.txt"),
    contents: bytes.fromUtf8(of: "escape"),
  )
  let linkedParent = fs.writeBytesBeneath(
    root: root,
    relative: requiredPath(value: "linked-parent/value.txt"),
    contents: bytes.fromUtf8(of: "escape"),
  )
  let linkedFile = fs.writeBytesBeneath(
    root: root,
    relative: requiredPath(value: "real/linked-file"),
    contents: bytes.fromUtf8(of: "escape"),
  )
  // Keep results with distinct success types out of one homogeneous List.
  return match [first, replacement, escaped, linkedParent, linkedFile] {
    [Ok(_), Ok(_), Err(_), Err(_), Err(_)] => match [readBack, range] {
      [Ok(contents), Ok(part)] => if (
        bytes.toUtf8(of: contents) == Some("replacement") &&
        bytes.toUtf8(of: part) == Some("ace")
      ) { produce 0 } else { produce 12 },
      _ => 13,
    },
    _ => 13,
  }
}

function commandExit(arguments: List<String>): Int {
  return match runFixture(cmd: "/usr/bin/env", args: arguments) {
    Err(FixtureError(message)) => panic(message),
    Ok(exitCode) => exitCode,
  }
}

function requiredPath(value: String): Path {
  return match path.fromString(value: value) {
    Err(error) => panic(error.message),
    Ok(result) => result,
  }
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
