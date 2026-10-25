// Compiler-facing filesystem boundary.
//
// Compiler internals identify source and output files by their module-path
// spelling. This module is the single place where those strings become
// validated POSIX paths. Every whole-file read has an explicit bound and every
// host failure remains a structured SystemError.

import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "posix:fs" as fs
import { type Presence, type ReplaceableFile } from "posix:fs"
import "posix:path" as path
import "uno:string" as string
import {
  type SystemError,
  SystemError,
  InvalidData,
  InvalidInput,
} from "posix:system"
import { type Written } from "posix:io"
import { type Path } from "posix:path"

export function readText(
  file: String,
  maximumBytes: Int,
): Result<String, SystemError> {
  let validated = try path.fromString(value: file)
  return fs.readText(path: validated, maximumBytes: maximumBytes)
}

export function readBytes(
  file: String,
  maximumBytes: Int,
): Result<Bytes, SystemError> {
  let validated = try path.fromString(value: file)
  return fs.readBytes(path: validated, maximumBytes: maximumBytes)
}

export function writeText(
  file: String,
  contents: String,
): Result<Written, SystemError> {
  let validated = try path.fromString(value: file)
  return fs.writeText(path: validated, contents: contents)
}

export function writeBytes(
  file: String,
  contents: Bytes,
): Result<Written, SystemError> {
  let validated = try path.fromString(value: file)
  return fs.writeBytes(path: validated, contents: contents)
}

export function presence(file: String): Result<Presence, SystemError> {
  let validated = try path.fromString(value: file)
  return fs.presence(path: validated)
}

/// A source file as it was read for in-place rewriting: its text and the
/// verified snapshot that `replaceText` requires.
export type ReplaceableText = ReplaceableText(text: String, private snapshot: ReplaceableFile)

/// Read a source file that will be rewritten (the formatter). The final
/// component is never a symlink, a FIFO cannot block the open, and a shared
/// inode is refused instead of being detached by the replacement.
export function readReplaceableText(
  file: String,
  maximumBytes: Int,
): Result<ReplaceableText, SystemError> {
  let location = try splitFile(file: file)
  let snapshot = try fs.readReplaceableBeneath(
    root: location.directory,
    relative: location.name,
    maximumBytes: maximumBytes,
  )
  return match bytes.toUtf8(of: snapshot.contents) {
    Some(text) => Ok(ReplaceableText(text: text, snapshot: snapshot)),
    None => Err(SystemError(
      kind: InvalidData,
      operation: "hostFs.readReplaceableText",
      subject: Some(file),
      code: None,
      message: "file is not valid UTF-8",
    )),
  }
}

/// Atomically replace the file `loaded` was read from, failing with "source
/// changed" if it was modified since (see `fs.replaceBeneath`).
export function replaceText(
  loaded: ReplaceableText,
  contents: String,
): Result<Written, SystemError> {
  return fs.replaceBeneath(
    loaded: loaded.snapshot,
    contents: bytes.fromUtf8(of: contents),
  )
}

type FileLocation = FileLocation(directory: Path, name: Path)

function splitFile(file: String): Result<FileLocation, SystemError> {
  let length = string.length(of: file)
  if (length == 0) {
    return Err(SystemError(
      kind: InvalidInput,
      operation: "hostFs.splitFile",
      subject: Some(file),
      code: None,
      message: "file path must not be empty",
    ))
  }
  let slash = lastSlash(file: file, at: 0, last: None)
  let name = match slash {
    None => file,
    Some(index) => string.slice(of: file, from: exactNext(value: index), to: length),
  }
  let directory = match slash {
    None => ".",
    Some(index) => if (index == 0) {
      produce "/"
    } else {
      produce string.slice(of: file, from: 0, to: index)
    },
  }
  return Ok(FileLocation(
    directory: try path.fromString(value: directory),
    name: try path.fromString(value: name),
  ))
}

function lastSlash(file: String, at: Int, last: Option<Int>): Option<Int> {
  if (at >= string.length(of: file)) {
    return last
  }
  let next = exactNext(value: at)
  return if (string.slice(of: file, from: at, to: next) == "/") {
    produce lastSlash(file: file, at: next, last: Some(at))
  } else {
    produce lastSlash(file: file, at: next, last: last)
  }
}

function exactNext(value: Int): Int {
  return match value + 1 {
    Ok(next) => next,
    Err(_) => panic("path index overflow"),
  }
}
