// `uno:ffi/storage` is one protocol on both targets: a negative size is a value,
// and reserved storage becomes `Bytes` through `bytes.adoptStorage`.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:ffi/storage" as managedStorage
import { type =Storage, NegativeSize, ReservedStorage, type StorageError } from "uno:ffi/storage"
import "uno:log"

extern "<string.h>" for posix {
  type "int" as Fill(value: Int)
  type "size_t" as FillSize(value: Int)
  function "memset" as fill(destination: *Storage, value: Fill, count: FillSize): void
}

function clearStorage(storage: =Storage, count: Int): =Storage {
  fill(destination: *storage, value: Fill(value: 0), count: FillSize(value: count))
  return storage
}

extern "./storage_portable_shim.mjs" for web implements {
  clear as clearStorage
}

function reserveOutcome(size: Int): Option<StorageError> {
  return match managedStorage.reserve(bytes: size) {
    Err(error) => Some(error),
    Ok(=reservation) => {
      managedStorage.release(reservation: reservation)
      produce None
    },
  }
}

/// `count` zero bytes; the byte after them is the terminator adoption requires.
function zeros(count: Int): Result<Bytes, StorageError> {
  let size = match count + 1 { Ok(value) => value, Err(_) => count }
  return match managedStorage.allocate(bytes: size) {
    Err(error) => Err(error),
    Ok(ReservedStorage(=storage, =reservation)) => Ok(bytes.adoptStorage(
      storage: clearStorage(storage: storage, count: size),
      initializedBytes: count,
      reservation: reservation,
    )),
  }
}

export function main(): Int {
  let exact = reserveOutcome(size: -1) == Some(NegativeSize)
    && reserveOutcome(size: -9007199254740991) == Some(NegativeSize)
    && reserveOutcome(size: 0) == None
    && reserveOutcome(size: 16) == None
    && zeros(count: -2) == Err(NegativeSize)
    && zeros(count: 0) == Ok(bytes.empty)
    && zeros(count: 3) == Ok(bytes.u8List(of: [0, 0, 0]))
  managedStorage.release(reservation: managedStorage.reserveClamped(bytes: -1))
  if (exact) {
    return 0
  } else {
    log.error(message: "portable storage differs from its contract")
    return 1
  }
}
