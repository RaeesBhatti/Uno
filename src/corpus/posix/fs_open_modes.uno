import "posix:env" as fixtureEnv
// Fixed-signature open wrappers preserve POSIX read/create/append flags and
// close-on-exec while Uno owns capability and error construction.
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "posix:fs" as fs
import { type =WriteFile, WriteComplete, WriteFailed } from "posix:fs"
import "posix:path" as path
import { type Path } from "posix:path"
import "posix:process" as process
import {
  Exited, Signaled, ChildProcess, InheritEnvironment, InheritWorkingDirectory,
  RunStatusFinished, RunStatusWaitFailed, RunStatusFinishedWithCleanupErrors,
  RunStatusWaitFailedWithCleanupErrors,
} from "posix:process"
import "uno:list"
import { SystemError, NotFound } from "posix:system"
import "uno:log"

type TestFailure = TestFailure(message: String)

function requiredPath(value: String): Result<Path, TestFailure> {
  return Ok(match path.fromString(value: value) {
    Ok(found) => found,
    Err(error) => try Err(TestFailure(message: "invalid open-mode fixture path: " + error.message)),
  })
}

function writeAndClose(file: =WriteFile, contents: Bytes): Int {
  return match fs.write(file: file, contents: contents) {
    WriteFailed(=next, _, _) => match fs.close(file: next) {
      Ok(_) => 1,
      Err(_) => 2,
    },
    WriteComplete(=next, _) => match fs.close(file: next) {
      Ok(_) => 0,
      Err(_) => 3,
    },
  }
}

function create(pathValue: Path, contents: Bytes): Int {
  return match fs.createWrite(path: pathValue) {
    Err(_) => 4,
    Ok(=file) => writeAndClose(file: file, contents: contents),
  }
}

function append(pathValue: Path, contents: Bytes): Int {
  return match fs.appendWrite(path: pathValue) {
    Err(_) => 5,
    Ok(=file) => writeAndClose(file: file, contents: contents),
  }
}

function closeOnExec(pathValue: Path): Int {
  return match fs.openRead(path: pathValue) {
    Err(_) => 6,
    Ok(=file) => {
      let child = runFixture(
        cmd: "/bin/sh",
        args: [
          "-c",
          "for f in /dev/fd/*; do if test \"$(readlink $f 2>/dev/null)\" = \"$1\"; then exit 9; fi; done; exit 0",
          "uno-close-on-exec", path.display(path: pathValue),
        ],
      )
      let closed = fs.close(file: file)
      produce match child {
        Err(_) => 8,
        Ok(exitCode) => match closed {
          Err(_) => 7,
          Ok(_) => if (exitCode == 0) {
            produce 0
          } else {
            produce 9
          },
        },
      }
    },
  }
}

function checks(): Result<Int, TestFailure> {
  let tempRoot = match fixtureEnv.get(name: "TMPDIR") { Ok(Some(value)) => value, _ => try Err(TestFailure(message: "fixture requires TMPDIR")) }
  let filePath = try requiredPath(value: tempRoot + "/uno-fs-open-modes.bin")
  let missingPath = try requiredPath(value: tempRoot + "/uno-fs-open-modes-missing.bin")
  let directoryPath = try requiredPath(value: tempRoot)
  let first = bytes.fromUtf8(of: "first")
  let second = bytes.fromUtf8(of: "-second")

  let created = create(pathValue: filePath, contents: first)
  if (created != 0) { return Ok(created) }
  let appended = append(pathValue: filePath, contents: second)
  if (appended != 0) { return Ok(appended) }
  if (
    fs.readBytes(path: filePath, maximumBytes: 12)
      != Ok(bytes.fromUtf8(of: "first-second"))
  ) {
    return Ok(30)
  }

  let truncated = create(pathValue: filePath, contents: bytes.empty)
  if (truncated != 0) { return Ok(truncated) }
  if (fs.readBytes(path: filePath, maximumBytes: 0) != Ok(bytes.empty)) {
    return Ok(50)
  }

  let =missing = fs.openRead(path: missingPath)
  let missingCode = match missing {
    Ok(=unexpected) => match fs.close(file: unexpected) {
      Ok(_) => 51,
      Err(_) => 52,
    },
    Err(SystemError(NotFound, operation, Some(subject), Some(_), _)) => if (
      operation == "fs.openRead" && subject == path.display(path: missingPath)
    ) {
      produce 0
    } else {
      produce 53
    },
    Err(_) => 54,
  }
  if (missingCode != 0) { return Ok(missingCode) }

  let =rejectedCreate = fs.createWrite(path: directoryPath)
  let createCode = match rejectedCreate {
    Ok(=unexpected) => match fs.close(file: unexpected) {
      Ok(_) => 55,
      Err(_) => 56,
    },
    Err(SystemError(_, operation, Some(subject), Some(_), _)) => if (
      operation == "fs.createWrite" && subject == tempRoot
    ) {
      produce 0
    } else {
      produce 57
    },
    Err(_) => 58,
  }
  if (createCode != 0) { return Ok(createCode) }

  let leakCode = closeOnExec(pathValue: filePath)
  return Ok(leakCode)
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
