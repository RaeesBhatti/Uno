// Compiler-facing filesystem boundary.
//
// Compiler internals identify source and output files by their module-path
// spelling. This module is the single place where those strings become
// validated POSIX paths. Every whole-file read has an explicit bound and every
// host failure remains a structured SystemError.

import { type Bytes } from "uno:bytes"
import "posix:fs" as fs
import { type Presence } from "posix:fs"
import "posix:path" as path
import { type SystemError } from "posix:system"
import { type Written } from "posix:io"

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
