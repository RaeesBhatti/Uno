// posix:internal/entropy — private entropy kernel shared by native stdlib APIs.
// Uno owns the descriptor, buffers, retries, bounds, and errors. The host
// surface is only open/read/close/malloc/free plus their raw scalar facts.

import "uno:bytes" as byteValues
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:ffi/storage"
import { type RawDescriptor } from "posix:ffi/descriptor"
import {
  type HostInt,
  type HostSignedSize,
  type HostSize,
} from "posix:ffi/memory"

export type Error =
  | InvalidCount
  | AllocationFailed
  | HostFailed(code: Int, message: String)

extern "<stdlib.h>" for posix {
  function "malloc" as hostAllocate(capacity: HostSize): =Storage
  function "free" as hostRelease(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as FillByte(value: Int)
  type "void *" as StorageObservation
  function "memset" as hostFill(
    destination: *Storage,
    value: FillByte,
    count: HostSize,
  ): StorageObservation
}

extern "<fcntl.h>" for posix {
  constant "-1" as invalidDescriptor: RawDescriptor
  constant "O_RDONLY" as readOnly: HostInt
  constant "O_CLOEXEC" as closeOnExec: HostInt

  variadic function "open" as hostOpen(
    path: *String,
    flags: HostInt,
  ): RawDescriptor
}

extern "<unistd.h>" for posix {
  function "read" as hostRead(
    descriptor: RawDescriptor,
    destination: *Storage,
    capacity: HostSize,
  ): HostSignedSize
  function "close" as hostClose(descriptor: RawDescriptor): HostInt
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostInt
  constant "EINTR" as errnoInterrupted: HostInt
  constant "EIO" as errnoInputOutput: HostInt
}

type =EntropyDescriptor = EntropyDescriptor(raw: RawDescriptor)
type =Buffer = Buffer(
  storage: =Storage,
  reservation: =Reservation,
  capacity: Int,
)
type CloseStep = DescriptorClosed | DescriptorCloseFailed(code: Int)

let maximumBytes: Int = 67108864
let maximumChunkBytes: Int = 1048576

function sourceBytes(count: Int): Result<Bytes, Error> {
  if (count < 0 || count > maximumBytes) {
    return Err(InvalidCount)
  }
  if (count == 0) {
    return Ok(byteValues.empty)
  }
  let path = "/dev/urandom"
  let descriptor = hostOpen(
    path: *path,
    flags: HostInt(value: addFlags(
      left: readOnly.value,
      right: closeOnExec.value,
    )),
  )
  let code = hostErrno.value
  if (descriptor == invalidDescriptor) {
    return Err(HostFailed(
      code: code,
      message: "opening /dev/urandom failed with errno " + int.toString(of: code),
    ))
  }
  return readChunks(
    descriptor: EntropyDescriptor(raw: descriptor),
    remaining: count,
    reversed: [],
  )
}

function readChunks(
  descriptor: =EntropyDescriptor,
  remaining: Int,
  reversed: List<Bytes>,
): Result<Bytes, Error> {
  if (remaining == 0) {
    return match closeDescriptor(descriptor: descriptor) {
      DescriptorClosed => Ok(byteValues.concatAll(chunks: list.reverse(of: reversed))),
      DescriptorCloseFailed(code) => Err(HostFailed(
        code: code,
        message: "closing /dev/urandom failed with errno " + int.toString(of: code),
      )),
    }
  }
  let requested = if (remaining > maximumChunkBytes) {
    produce maximumChunkBytes
  } else {
    produce remaining
  }
  let allocated = allocationSize(capacity: requested)
  let =reservation = managedStorage.reserve(bytes: allocated)
  let =allocation = hostAllocate(capacity: HostSize(value: allocated))
  return match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce finishFailure(descriptor: descriptor, error: AllocationFailed)
    },
    PresentStorage(=storage) => readChunk(
      descriptor: descriptor,
      buffer: Buffer(
        storage: storage,
        reservation: reservation,
        capacity: requested,
      ),
      remaining: remaining,
      reversed: reversed,
    ),
  }
}

function readChunk(
  descriptor: =EntropyDescriptor,
  buffer: =Buffer,
  remaining: Int,
  reversed: List<Bytes>,
): Result<Bytes, Error> {
  let Buffer(=storage, =reservation, capacity) = buffer
  let EntropyDescriptor(rawDescriptor) = descriptor
  let read = hostRead(
    descriptor: rawDescriptor,
    destination: *storage,
    capacity: HostSize(value: capacity),
  ).value
  let code = hostErrno.value
  let =nextDescriptor = EntropyDescriptor(raw: rawDescriptor)
  if (read < 0) {
    return if (code == errnoInterrupted.value) {
      produce readChunk(
        descriptor: nextDescriptor,
        buffer: Buffer(
          storage: storage,
          reservation: reservation,
          capacity: capacity,
        ),
        remaining: remaining,
        reversed: reversed,
      )
    } else {
      releaseBuffer(storage: storage, reservation: reservation)
      produce finishFailure(
        descriptor: nextDescriptor,
        error: HostFailed(
          code: code,
          message: "reading /dev/urandom failed with errno " + int.toString(of: code),
        ),
      )
    }
  }
  if (read == 0) {
    releaseBuffer(storage: storage, reservation: reservation)
    return finishFailure(
      descriptor: nextDescriptor,
      error: HostFailed(
        code: errnoInputOutput.value,
        message: "reading /dev/urandom returned EOF",
      ),
    )
  }
  if (read > capacity) {
    releaseBuffer(storage: storage, reservation: reservation)
    return finishFailure(
      descriptor: nextDescriptor,
      error: HostFailed(
        code: errnoInputOutput.value,
        message: "read returned more entropy bytes than requested",
      ),
    )
  }
  let allocated = allocationSize(capacity: capacity)
  if (read >= allocated) {
    releaseBuffer(storage: storage, reservation: reservation)
    return panic("entropy terminator offset exceeds allocation")
  }
  hostFill(
    destination: *storage atBytes read,
    value: FillByte(value: 0),
    count: HostSize(value: 1),
  )
  let chunk = byteValues.adoptStorage(
    storage: storage,
    initializedBytes: read,
    reservation: reservation,
  )
  return readChunks(
    descriptor: nextDescriptor,
    remaining: subtractExact(left: remaining, right: read),
    reversed: list.prepend(item: chunk, onto: reversed),
  )
}

function releaseBuffer(
  storage: =Storage,
  reservation: =Reservation,
): void {
  hostRelease(storage: storage)
  managedStorage.release(reservation: reservation)
  return void
}

function finishFailure(
  descriptor: =EntropyDescriptor,
  error: Error,
): Result<Bytes, Error> {
  return match closeDescriptor(descriptor: descriptor) {
    DescriptorClosed => Err(error),
    DescriptorCloseFailed(closeCode) => Err(HostFailed(
      code: closeCode,
      message: errorMessage(error: error)
        + "; close failed with errno " + int.toString(of: closeCode),
    )),
  }
}

function closeDescriptor(descriptor: =EntropyDescriptor): CloseStep {
  let EntropyDescriptor(raw) = descriptor
  let status = hostClose(descriptor: raw).value
  let code = hostErrno.value
  return if (status == 0) {
    produce DescriptorClosed
  } else {
    produce DescriptorCloseFailed(code: code)
  }
}

function errorMessage(error: Error): String {
  return match error {
    InvalidCount => "invalid entropy byte count",
    AllocationFailed => "out of memory reading entropy",
    HostFailed(_, message) => message,
  }
}

function addFlags(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("entropy open flags overflow"),
  }
}

function subtractExact(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("entropy remaining-byte subtraction overflow"),
  }
}

function allocationSize(capacity: Int): Int {
  return match capacity + 1 {
    Ok(value) => value,
    Err(_) => panic("entropy buffer allocation size overflow"),
  }
}

export function bytes(count: Int): Result<Bytes, Error> {
  return sourceBytes(count: count)
}
