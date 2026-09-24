import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"

extern "./bytes_adopt_malloc.h" for posix {
  type "int" as HostByte(value: Int)
  type "size_t" as HostSize(value: Int)
  type "void *" as StorageObservation
  function malloc as allocateStorage(capacity: HostSize): =Storage
  function free as releaseStorage(storage: =Storage): void
  function memset as fillStorage(
    destination: *Storage,
    byte: HostByte,
    count: HostSize,
  ): StorageObservation
}

type =Buffer = Buffer(
  storage: =Storage,
  reservation: =Reservation,
  capacity: Int,
)

function exactIncrement(value: Int): Int {
  return match value + 1 {
    Ok(result) => result,
    Err(_) => panic("test allocation overflow"),
  }
}

function filled(capacity: Int, byte: Int): Bytes {
  let allocatedBytes = exactIncrement(value: capacity)
  let =reservation = managedStorage.reserve(bytes: allocatedBytes)
  let =allocation = allocateStorage(capacity: HostSize(value: allocatedBytes))
  return match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      releaseStorage(storage: missing)
      managedStorage.release(reservation: reservation)
      produce panic("test allocation failed")
    },
    PresentStorage(=storage) => freezeFilled(
      buffer: Buffer(
        storage: storage,
        reservation: reservation,
        capacity: capacity,
      ),
      byte: byte,
    ),
  }
}

function freezeFilled(buffer: =Buffer, byte: Int): Bytes {
  let Buffer(=storage, =reservation, capacity) = buffer
  if (byte < 0 || byte > 255) {
    releaseStorage(storage: storage)
    managedStorage.release(reservation: reservation)
    return panic("test byte outside range")
  }

  fillStorage(
    destination: *storage,
    byte: HostByte(value: byte),
    count: HostSize(value: capacity),
  )
  fillStorage(
    destination: *storage atBytes capacity,
    byte: HostByte(value: 0),
    count: HostSize(value: 1),
  )
  return bytes.adoptStorage(
    storage: storage,
    initializedBytes: capacity,
    reservation: reservation,
  )
}

function allocateAndDrop(unused: Int): void {
  if (unused != 0) {
    return panic("allocation churn seed must be zero")
  }
  let dropped = filled(capacity: 262144, byte: 97)
  if (bytes.length(of: dropped) != 262144) {
    return panic("adopted Bytes length changed")
  }
  return void
}

function churn(remaining: Int, retained: Bytes): Bytes {
  if (remaining == 0) {
    return retained
  }

  // Complete this frame before recurring so the just-adopted buffer must be
  // released; retaining all 96 buffers would exceed the bounded gate.
  allocateAndDrop(unused: 0)

  return churn(
    remaining: match remaining - 1 | Ok(value) => value | Err(_) => 0,
    retained: retained,
  )
}

export function main(): Int {
  let backing = filled(capacity: 262144, byte: 97)
  let retained = bytes.slice(of: backing, from: 1, to: 262144)
  let afterCollections = churn(remaining: 96, retained: retained)

  return match bytes.readU8(of: afterCollections, at: 200000) {
    Ok(value) => bytes.length(of: afterCollections) == 262143 && value == 97 ? 0 : 1,
    Err(_) => 2,
  }
}
