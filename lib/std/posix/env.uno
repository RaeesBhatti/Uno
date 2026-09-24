// posix:env — process environment and argv (POSIX target).
// Trust surface: compiler-captured argc/argv and borrowed environment host
// facts. Uno owns all validation, copying, UTF-8 checks, and collection
// construction.

import "uno:bytes" as bytes
import "uno:int" as int
import "uno:list" as list
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import "uno:string" as string
import {
  type CStringStorage,
  type HostSize,
} from "posix:host_memory"

extern "rt:compiler/env" {
  function argumentCount as hostArgumentCount(): Int
  function argumentAt as hostArgumentAt(index: Int): CStringStorage
}

extern "<stdlib.h>" for posix {
  constant "NULL" as nullHostString: CStringStorage
  function "getenv" as hostGet(name: *String): CStringStorage
  function "malloc" as hostAllocate(capacity: HostSize): =Storage
  function "free" as hostRelease(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as CInt(value: Int)
  type "void *" as StorageObservation
  function "strlen" as hostLength(storage: *CStringStorage): HostSize
  function "memcpy" as hostCopy(
    destination: *Storage,
    source: *CStringStorage,
    length: HostSize,
  ): StorageObservation
  function "memset" as hostFill(
    destination: *Storage,
    value: CInt,
    length: HostSize,
  ): StorageObservation
}

type =HostStringCopy = HostStringCopy(
  storage: =Storage,
  reservation: =Reservation,
  initializedBytes: Int,
  allocatedBytes: Int,
)

/// Command-line arguments (`argv`), including the program name at index 0.
/// Pass `0` for `unused` (nullary functions are illegal outside `main` / `extern`).
export function args(unused: Int): List<String> {
  if (unused != 0) {
    return panic("env.args unused must be 0")
  }
  let count = hostArgumentCount()
  if (count < 0) {
    return panic("host returned a negative argc")
  }
  return copyArguments(
    index: match count - 1 { Ok(value) => value, Err(_) => -1 },
    result: [],
  )
}

/// Look up an environment variable by name.
export function get(name: String): Option<String> {
  if (string.contains(of: name, substring: string.fromCodePoint(of: 0))) {
    return panic("env.get name must not contain NUL")
  }
  let storage = hostGet(name: *name)
  return if (storage == nullHostString) {
    produce None
  } else {
    produce Some(copyHostString(storage: storage, context: "environment variable " + name))
  }
}

function copyArguments(index: Int, result: List<String>): List<String> {
  if (index < 0) {
    return result
  }
  let storage = hostArgumentAt(index: index)
  if (storage == nullHostString) {
    return panic("host argv contains NULL at index " + int.toString(of: index))
  }
  return copyArguments(
    index: match index - 1 { Ok(value) => value, Err(_) => -1 },
    result: list.prepend(
      item: copyHostString(
        storage: storage,
        context: "argv[" + int.toString(of: index) + "]",
      ),
      onto: result,
    ),
  )
}

function copyHostString(storage: CStringStorage, context: String): String {
  let initializedBytes = hostLength(storage: *storage).value
  let allocatedBytes = match initializedBytes + 1 {
    Ok(value) => value,
    Err(_) => panic(context + " length exceeds Uno Int"),
  }
  let =reservation = managedStorage.reserve(bytes: allocatedBytes)
  let =destination = hostAllocate(
    capacity: HostSize(value: allocatedBytes),
  )
  return match managedStorage.observe(storage: destination) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce panic("out of memory copying " + context)
    },
    PresentStorage(=present) => {
      let =owned = HostStringCopy(
        storage: present,
        reservation: reservation,
        initializedBytes: initializedBytes,
        allocatedBytes: allocatedBytes,
      )
      let HostStringCopy(=buffer, =reserved, length, capacity) = owned
      if (length < 0 || length >= capacity) {
        hostRelease(storage: buffer)
        managedStorage.release(reservation: reserved)
        produce panic("environment string allocation invariant")
      }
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
        reservation: reserved,
      )
      produce match bytes.toUtf8(of: copied) {
        Some(value) => value,
        None => panic(context + " is not valid UTF-8"),
      }
    },
  }
}
