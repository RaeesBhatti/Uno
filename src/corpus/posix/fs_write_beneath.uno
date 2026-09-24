import "uno:bytes"
import "uno:date" as date
import "uno:int"
import "posix:fs"
import "posix:path"
import { type Path } from "posix:path"
import "posix:process"
import { RunResult, LegacyCleanupFailed } from "posix:process"

export function main(): Int {
  let rootText = "/tmp/uno-fs-write-beneath-" + int.toString(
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
  return match process.runLegacy(cmd: "/usr/bin/env", args: arguments) {
    Err(_) => -1,
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "fs_write_beneath.commandExit",
    ),
    Ok(RunResult(exitCode, _, _)) => exitCode,
  }
}

function requiredPath(value: String): Path {
  return match path.fromString(value: value) {
    Err(error) => panic(error.message),
    Ok(result) => result,
  }
}
