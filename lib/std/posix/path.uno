// posix:path — validated, opaque POSIX filesystem paths.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import "uno:string"
import "posix:system" as system
import { type CStringStorage, type HostSize } from "posix:host_memory"
import {
  type SystemError,
  SystemError,
  InvalidData,
  InvalidInput,
} from "posix:system"

/// A host path with two invariants: it is non-empty and contains no NUL byte.
/// The representation is private so every Path crosses `fromString`.
export type Path = Path(private value: String)

extern "rt:posix/host" for posix {
  function "uno_host_executable_path" as hostExecutablePath(): CStringStorage
}

extern "<unistd.h>" for posix {
  function "getcwd" as hostCurrentDirectory(
    buffer: CStringStorage,
    capacity: HostSize,
  ): CStringStorage
}

extern "<stdlib.h>" for posix {
  constant "NULL" as nullStorage: CStringStorage
  function "malloc" as allocateUnoStorage(capacity: HostSize): =Storage
  function "free" as releaseUnoStorage(storage: =Storage): void
  function "free" as releaseHostStorage(storage: CStringStorage): void
  function "realpath" as hostCanonicalize(
    path: *String,
    resolved: CStringStorage,
  ): CStringStorage
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: Int
}

extern "<string.h>" for posix {
  type "int" as FillByte(value: Int)
  type "void *" as StorageObservation
  function "strlen" as hostLength(storage: *CStringStorage): HostSize
  function "memcpy" as copyHostStorage(
    destination: *Storage,
    source: *CStringStorage,
    length: HostSize,
  ): StorageObservation
  function "memset" as fillUnoStorage(
    destination: *Storage,
    value: FillByte,
    length: HostSize,
  ): StorageObservation
}

// `CStringStorage` is an ordinary imported pointer so it can represent `NULL`.
// This private linear wrapper records the actual ownership fact: a successful
// getcwd/realpath allocation has exactly one matching free.
type =OwnedPathStorage = OwnedPathStorage(storage: CStringStorage)
type =PathCopy = PathCopy(
  host: =OwnedPathStorage,
  storage: =Storage,
  reservation: =Reservation,
  initializedBytes: Int,
  allocatedBytes: Int,
)

function invalid(operation: String, subject: String, message: String): Result<Path, SystemError> {
  return Err(SystemError(
    kind: InvalidInput,
    operation: operation,
    subject: Some(subject),
    code: None,
    message: message,
  ))
}

/// Validate a host path. Empty strings and embedded NUL bytes are rejected.
export function fromString(value: String): Result<Path, SystemError> {
  return if (value == "") {
    produce invalid(
      operation: "path.fromString",
      subject: value,
      message: "path must not be empty",
    )
  } else if (string.contains(of: value, substring: string.fromCodePoint(of: 0))) {
    produce invalid(
      operation: "path.fromString",
      subject: value,
      message: "path must not contain NUL",
    )
  } else {
    produce Ok(Path(value: value))
  }
}

/// Lossless host representation for diagnostics and process arguments.
export function display(path: Path): String {
  let Path(value) = path
  return value
}

/// Append a relative child path. Absolute children are rejected explicitly.
export function join(base: Path, child: Path): Result<Path, SystemError> {
  let Path(baseValue) = base
  let Path(childValue) = child
  if (string.slice(of: childValue, from: 0, to: 1) == "/") {
    return invalid(
      operation: "path.join",
      subject: childValue,
      message: "child path must be relative and non-empty",
    )
  }
  let baseLength = string.length(of: baseValue)
  let finalOffset = match baseLength - 1 | Ok(value) => value | Err(_) => 0
  let separator = if (string.slice(of: baseValue, from: finalOffset, to: baseLength) == "/") {
    produce ""
  } else {
    produce "/"
  }
  return Ok(Path(value: baseValue + separator + childValue))
}

/// The process current working directory.
export function currentDirectory(unused: Int): Result<Path, SystemError> {
  if (unused != 0) {
    return invalid(
      operation: "path.currentDirectory",
      subject: int.toString(of: unused),
      message: "currentDirectory unused must be 0",
    )
  }
  let storage = hostCurrentDirectory(
    buffer: nullStorage,
    capacity: HostSize(value: 0),
  )
  let code = hostErrno
  return if (storage == nullStorage) {
    produce Err(system.fromHostErrno(
      operation: "path.currentDirectory",
      subject: None,
      code: code,
      message: "getcwd failed with errno " + int.toString(of: code),
    ))
  } else {
    produce finishHostPath(
      owned: OwnedPathStorage(storage: storage),
      operation: "path.currentDirectory",
      subject: None,
    )
  }
}

/// Absolute, symlink-free identity of this executable, observed through the
/// host executable API. argv[0] and the caller's working directory are never
/// used to choose its installation or resource directory.
export function executablePath(): Result<Path, SystemError> {
  let storage = hostExecutablePath()
  let code = hostErrno
  return if (storage == nullStorage) {
    produce Err(system.fromHostErrno(
      operation: "path.executablePath",
      subject: None,
      code: code,
      message: "cannot resolve running executable with errno " + int.toString(of: code),
    ))
  } else {
    produce finishHostPath(
      owned: OwnedPathStorage(storage: storage),
      operation: "path.executablePath",
      subject: None,
    )
  }
}

/// Resolve an existing path to its absolute, symlink-free host identity.
/// This is required at capability boundaries where the kernel compares the
/// resolved vnode path rather than the spelling supplied by the caller.
export function canonicalize(path: Path): Result<Path, SystemError> {
  let Path(value) = path
  let storage = hostCanonicalize(path: *value, resolved: nullStorage)
  let code = hostErrno
  return if (storage == nullStorage) {
    produce Err(system.fromHostErrno(
      operation: "path.canonicalize",
      subject: Some(value),
      code: code,
      message: "realpath failed with errno " + int.toString(of: code),
    ))
  } else {
    produce finishHostPath(
      owned: OwnedPathStorage(storage: storage),
      operation: "path.canonicalize",
      subject: Some(value),
    )
  }
}

function finishHostPath(
  owned: =OwnedPathStorage,
  operation: String,
  subject: Option<String>,
): Result<Path, SystemError> {
  let OwnedPathStorage(hostStorage) = owned
  let initializedBytes = hostLength(storage: *hostStorage).value
  let allocatedBytes = pathAllocationSize(length: initializedBytes)
  let =reservation = managedStorage.reserve(bytes: allocatedBytes)
  let =destination = allocateUnoStorage(capacity: HostSize(value: allocatedBytes))
  let code = hostErrno
  return match managedStorage.observe(storage: destination) {
    NullStorage(=missing) => {
      releaseUnoStorage(storage: missing)
      managedStorage.release(reservation: reservation)
      releaseHostStorage(storage: hostStorage)
      produce Err(system.fromHostErrno(
        operation: operation,
        subject: subject,
        code: code,
        message: "out of memory copying host path",
      ))
    },
    PresentStorage(=present) => {
      let =copy = PathCopy(
        host: OwnedPathStorage(storage: hostStorage),
        storage: present,
        reservation: reservation,
        initializedBytes: initializedBytes,
        allocatedBytes: allocatedBytes,
      )
      let PathCopy(
        =host,
        =storage,
        =reserved,
        length,
        capacity,
      ) = copy
      let OwnedPathStorage(source) = host
      if (length < 0 || length >= capacity) {
        releaseUnoStorage(storage: storage)
        managedStorage.release(reservation: reserved)
        releaseHostStorage(storage: source)
        produce panic("host path allocation invariant")
      }
      copyHostStorage(
        destination: *storage,
        source: *source,
        length: HostSize(value: length),
      )
      fillUnoStorage(
        destination: *storage atBytes length,
        value: FillByte(value: 0),
        length: HostSize(value: 1),
      )
      releaseHostStorage(storage: source)
      let copied = bytes.adoptStorage(
        storage: storage,
        initializedBytes: length,
        reservation: reserved,
      )
      produce match bytes.toUtf8(of: copied) {
        Some(value) => Ok(Path(value: value)),
        None => Err(SystemError(
          kind: InvalidData,
          operation: operation,
          subject: subject,
          code: None,
          message: "host returned a path that is not valid UTF-8",
        )),
      }
    },
  }
}

function pathAllocationSize(length: Int): Int {
  return match length + 1 {
    Ok(value) => value,
    Err(_) => panic("host path length overflow"),
  }
}
