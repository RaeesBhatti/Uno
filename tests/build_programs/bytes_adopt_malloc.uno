import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:ffi/storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:ffi/storage"
import "uno:log"

type TestFailure = TestFailure(message: String)

extern "./bytes_adopt_malloc.h" for posix {
  type "int" as HostByte(value: Int)
  type "size_t" as HostSize(value: Int)
  function malloc as allocateStorage(capacity: HostSize): =Storage
  function free as releaseStorage(storage: =Storage): void
  function memset as fillStorage(
    destination: *Storage,
    byte: HostByte,
    count: HostSize,
  ): void
}

type =Buffer = Buffer(
  storage: =Storage,
  reservation: =Reservation,
  capacity: Int,
)

function exactIncrement(value: Int): Int {
  return match value + 1 {
    Ok(result) => result,
    Err(_) => value,
  }
}

function filled(capacity: Int, byte: Int): Result<Bytes, TestFailure> {
  let allocatedBytes = exactIncrement(value: capacity)
  let =reservation = managedStorage.reserveClamped(bytes: allocatedBytes)
  let =allocation = allocateStorage(capacity: HostSize(value: allocatedBytes))
  return Ok(match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      releaseStorage(storage: missing)
      managedStorage.release(reservation: reservation)
      produce try Err(TestFailure(message: "test allocation failed"))
    },
    PresentStorage(=storage) => try freezeFilled(
      buffer: Buffer(
        storage: storage,
        reservation: reservation,
        capacity: capacity,
      ),
      byte: byte,
    ),
  })
}

function freezeFilled(buffer: =Buffer, byte: Int): Result<Bytes, TestFailure> {
  let Buffer(=storage, =reservation, capacity) = buffer
  if (byte < 0 || byte > 255) {
    releaseStorage(storage: storage)
    managedStorage.release(reservation: reservation)
    return Err(TestFailure(message: "test byte outside range"))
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
  return Ok(bytes.adoptStorage(
    storage: storage,
    initializedBytes: capacity,
    reservation: reservation,
  ))
}

function allocateAndDrop(unused: Int): Result<void, TestFailure> {
  if (unused != 0) {
    return Err(TestFailure(message: "allocation churn seed must be zero"))
  }
  let dropped = try filled(capacity: 262144, byte: 97)
  if (bytes.length(of: dropped) != 262144) {
    return Err(TestFailure(message: "adopted Bytes length changed"))
  }
  return Ok(void)
}

function churn(remaining: Int, retained: Bytes): Result<Bytes, TestFailure> {
  if (remaining == 0) {
    return Ok(retained)
  }

  // Complete this frame before recurring so the just-adopted buffer must be
  // released; retaining all 96 buffers would exceed the bounded gate.
  try allocateAndDrop(unused: 0)

  return churn(
    remaining: match remaining - 1 | Ok(value) => value | Err(_) => 0,
    retained: retained,
  )
}

function checks(): Result<Int, TestFailure> {
  let backing = try filled(capacity: 262144, byte: 97)
  let retained = bytes.slice(of: backing, from: 1, to: 262144)
  let afterCollections = try churn(remaining: 96, retained: retained)

  return Ok(match bytes.readU8(of: afterCollections, at: 200000) {
    Ok(value) => bytes.length(of: afterCollections) == 262143 && value == 97 ? 0 : 1,
    Err(_) => 2,
  })
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
