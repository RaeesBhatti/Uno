// posix:env — process environment and argv (POSIX target).
// Trust surface: compiler-captured argc/argv and borrowed environment host
// facts. Uno owns all validation, copying, UTF-8 checks, and collection
// construction.

import "uno:bytes" as bytes
import "uno:int" as int
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import { type =Storage, ReservedStorage } from "uno:ffi/storage"
import "uno:string" as string
import {
  type CStringStorage,
  type HostSize,
} from "posix:ffi/memory"
import { type SystemError, SystemError, InvalidInput } from "posix:system"

extern "rt:compiler/env" {
  function argumentCount as hostArgumentCount(): Int
  function argumentAt as hostArgumentAt(index: Int): CStringStorage
}

extern "<stdlib.h>" for posix {
  constant "NULL" as nullHostString: CStringStorage
  function "getenv" as hostGet(name: *String): CStringStorage
}

extern "<string.h>" for posix {
  type "int" as CInt(value: Int)
  function "strlen" as hostLength(storage: *CStringStorage): HostSize
  function "memcpy" as hostCopy(
    destination: *Storage,
    source: *CStringStorage,
    length: HostSize,
  ): void
  function "memset" as hostFill(
    destination: *Storage,
    value: CInt,
    length: HostSize,
  ): void
}

/// Command-line arguments (`argv`), including the program name at index 0.
/// Pass `0` for `unused`; its value is ignored. An argument that is not UTF-8 is
/// an `Err`: any replacement text could name a different file.
export function args(unused: Int): Result<List<String>, SystemError> {
  let count = unused == 0 ? hostArgumentCount() : hostArgumentCount()
  return copyArguments(
    index: match count - 1 { Ok(value) => value, Err(_) => -1 },
    result: [],
  )
}

/// Look up an environment variable by name: `Ok(None)` when it is not set, and an
/// `Err` when its value is not UTF-8.
export function get(name: String): Result<Option<String>, SystemError> {
  // The host would look up the text before the NUL instead.
  if (string.contains(of: name, substring: "\u{0}")) {
    return Ok(None)
  }
  let storage = hostGet(name: *name)
  if (storage == nullHostString) {
    return Ok(None)
  }
  return match copyHostString(storage: storage) {
    Some(value) => Ok(Some(value)),
    None => notUtf8(operation: "env.get", subject: name, message: "environment variable " + name + " is not valid UTF-8"),
  }
}

function copyArguments(index: Int, result: List<String>): Result<List<String>, SystemError> {
  if (index < 0) {
    return Ok(result)
  }
  let next = match index - 1 { Ok(value) => value, Err(_) => -1 }
  let storage = hostArgumentAt(index: index)
  if (storage == nullHostString) {
    return copyArguments(index: next, result: result)
  }
  return match copyHostString(storage: storage) {
    Some(argument) => copyArguments(index: next, result: list.prepend(item: argument, onto: result)),
    None => notUtf8(operation: "env.args", subject: int.toString(of: index), message: "argument " + int.toString(of: index) + " is not valid UTF-8"),
  }
}

function notUtf8<T>(operation: String, subject: String, message: String): Result<T, SystemError> {
  return Err(SystemError(kind: InvalidInput, operation: operation, subject: Some(subject), code: None, message: message))
}

/// A copy of the host's text, or None when its bytes are not UTF-8.
function copyHostString(storage: CStringStorage): Option<String> {
  let length = hostLength(storage: *storage).value
  let ReservedStorage(=buffer, =reservation) = managedStorage.allocateClamped(bytes: match length + 1 { Ok(value) => value, Err(_) => length })
  hostCopy(
    destination: *buffer,
    source: *storage,
    length: HostSize(value: length),
  )
  hostFill(
    destination: *buffer atBytes length,
    value: CInt(value: 0),
    length: HostSize(value: 1),
  )
  return bytes.toUtf8(of: bytes.adoptStorage(
    storage: buffer,
    initializedBytes: length,
    reservation: reservation,
  ))
}
