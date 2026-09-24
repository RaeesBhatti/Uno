// Fixed-signature open wrappers preserve POSIX read/create/append flags and
// close-on-exec while Uno owns capability and error construction.
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "posix:fs" as fs
import { type =WriteFile, WriteComplete, WriteFailed } from "posix:fs"
import "posix:path" as path
import { type Path } from "posix:path"
import "posix:process" as process
import { RunResult, LegacyCleanupFailed } from "posix:process"
import { SystemError, NotFound } from "posix:system"

function requiredPath(value: String): Path {
  return match path.fromString(value: value) {
    Ok(found) => found,
    Err(error) => panic("invalid open-mode fixture path: " + error.message),
  }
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
      let =child = process.runLegacy(
        cmd: "/bin/sh",
        args: [
          "-c",
          "for f in /dev/fd/*; do if test \"$(readlink $f 2>/dev/null)\" = /tmp/uno-fs-open-modes.bin; then exit 9; fi; done; exit 0",
        ],
      )
      let closed = fs.close(file: file)
      produce match child {
        Err(_) => 8,
        Ok(LegacyCleanupFailed(=liveChild, errors)) => process.abortAfterCleanupFailure(
          process: liveChild,
          errors: errors,
          operation: "fs_open_modes.closeOnExec",
        ),
        Ok(RunResult(exitCode, _, _)) => match closed {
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

export function main(): Int {
  let filePath = requiredPath(value: "/tmp/uno-fs-open-modes.bin")
  let missingPath = requiredPath(value: "/tmp/uno-fs-open-modes-missing.bin")
  let directoryPath = requiredPath(value: "/tmp")
  let first = bytes.fromUtf8(of: "first")
  let second = bytes.fromUtf8(of: "-second")

  let created = create(pathValue: filePath, contents: first)
  if (created != 0) { return created }
  let appended = append(pathValue: filePath, contents: second)
  if (appended != 0) { return appended }
  if (
    fs.readBytes(path: filePath, maximumBytes: 12)
      != Ok(bytes.fromUtf8(of: "first-second"))
  ) {
    return 30
  }

  let truncated = create(pathValue: filePath, contents: bytes.empty)
  if (truncated != 0) { return truncated }
  if (fs.readBytes(path: filePath, maximumBytes: 0) != Ok(bytes.empty)) {
    return 50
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
  if (missingCode != 0) { return missingCode }

  let =rejectedCreate = fs.createWrite(path: directoryPath)
  let createCode = match rejectedCreate {
    Ok(=unexpected) => match fs.close(file: unexpected) {
      Ok(_) => 55,
      Err(_) => 56,
    },
    Err(SystemError(_, operation, Some(subject), Some(_), _)) => if (
      operation == "fs.createWrite" && subject == "/tmp"
    ) {
      produce 0
    } else {
      produce 57
    },
    Err(_) => 58,
  }
  if (createCode != 0) { return createCode }

  let leakCode = closeOnExec(pathValue: filePath)
  return leakCode
}
