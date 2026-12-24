// posix:env — process environment and argv (POSIX target).
// Trust surface: compiler-captured argc/argv and borrowed environment host
// facts. Uno owns all validation, copying, UTF-8 checks, and collection
// construction.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import { type =Storage, ReservedStorage } from "uno:ffi/storage"
import "uno:string" as string
import {
  type CStringStorage,
  type HostSize,
} from "posix:ffi/memory"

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
/// Pass `0` for `unused`; its value is ignored. Bytes that are not UTF-8 become
/// U+FFFD.
export function args(unused: Int): List<String> {
  let count = unused == 0 ? hostArgumentCount() : hostArgumentCount()
  return copyArguments(
    index: match count - 1 { Ok(value) => value, Err(_) => -1 },
    result: [],
  )
}

/// Look up an environment variable by name. Bytes of its value that are not UTF-8
/// become U+FFFD.
export function get(name: String): Option<String> {
  // The host would look up the text before the NUL instead.
  if (string.contains(of: name, substring: "\u{0}")) {
    return None
  }
  let storage = hostGet(name: *name)
  return if (storage == nullHostString) {
    produce None
  } else {
    produce Some(copyHostString(storage: storage))
  }
}

function copyArguments(index: Int, result: List<String>): List<String> {
  if (index < 0) {
    return result
  }
  let storage = hostArgumentAt(index: index)
  return copyArguments(
    index: match index - 1 { Ok(value) => value, Err(_) => -1 },
    result: storage == nullHostString ? result : list.prepend(item: copyHostString(storage: storage), onto: result),
  )
}

function copyHostString(storage: CStringStorage): String {
  let length = hostLength(storage: *storage).value
  let ReservedStorage(=buffer, =reservation) = managedStorage.allocate(bytes: next(at: length))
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
  let copied = bytes.adoptStorage(
    storage: buffer,
    initializedBytes: length,
    reservation: reservation,
  )
  return match bytes.toUtf8(of: copied) {
    Some(value) => value,
    None => replaceInvalid(contents: copied, at: 0, reversed: []),
  }
}

/// Decode host bytes that are not all UTF-8, one sequence at a time.
function replaceInvalid(contents: Bytes, at: Int, reversed: List<String>): String {
  return match bytes.readU8(of: contents, at: at) {
    Err(_) => string.join(items: list.reverse(of: reversed), separator: ""),
    Ok(lead) => {
      let width = lead < 128 ? 1 : (lead < 224 ? 2 : (lead < 240 ? 3 : 4))
      let end = match at + width { Ok(value) => value, Err(_) => at }
      produce match bytes.toUtf8(of: bytes.slice(of: contents, from: at, to: end)) {
        Some(text) => replaceInvalid(contents: contents, at: end, reversed: list.prepend(item: text, onto: reversed)),
        None => replaceInvalid(contents: contents, at: next(at: at), reversed: list.prepend(item: "\u{FFFD}", onto: reversed)),
      }
    },
  }
}

function next(at: Int): Int {
  return match at + 1 { Ok(value) => value, Err(_) => at }
}
