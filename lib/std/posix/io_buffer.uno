// posix:io_buffer — reusable linear scratch storage and vectored writes.
//
// An IoBuffer is one bounded malloc allocation charged to the managed heap
// budget. Streaming loops allocate it once and lend it to every `readInto`;
// no per-chunk allocation happens until a caller explicitly copies bytes out.
// The descriptor-level helpers are shared building blocks for posix:stream,
// posix:fs, and the reactor kernel: `RawDescriptor` has no public constructor.

import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:list" as list
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import { type RawDescriptor } from "posix:descriptor"
import {
  type HostInt,
  type HostSignedSize,
  type HostSize,
} from "posix:host_memory"
import "posix:system" as system
import {
  type SystemError,
  SystemError,
  InvalidInput,
} from "posix:system"

extern "<stdlib.h>" for posix {
  function "malloc" as hostAllocate(
    capacity: HostSize,
  ): =Storage
  function "free" as hostRelease(
    storage: =Storage,
  ): void
}

extern "<string.h>" for posix {
  type "int" as FillByte(value: Int)
  type "void *" as StorageObservation
  type "void *" as ContentPointer
  function "memset" as hostFill(
    destination: *Storage,
    value: FillByte,
    length: HostSize,
  ): StorageObservation
  function "memcpy" as hostCopy(
    destination: *Storage,
    source: *Storage,
    length: HostSize,
  ): StorageObservation
  // Searching the first byte of a non-empty chunk for its own value returns
  // the chunk's content address as an opaque observation. That address is
  // only placed in an iovec while the owning Bytes value is still live.
  function "memchr" as hostLocate(
    contents: *Bytes,
    value: FillByte,
    length: HostSize,
  ): ContentPointer
}

extern "<unistd.h>" for posix {
  function "read" as hostRead(
    descriptor: RawDescriptor,
    destination: *Storage,
    capacity: HostSize,
  ): HostSignedSize
  function "write" as hostWrite(
    descriptor: RawDescriptor,
    contents: *Storage,
    length: HostSize,
  ): HostSignedSize
}

extern "<sys/uio.h>" for posix {
  storage "struct iovec" array as =IoVectors {
    zeroed as allocateIoVectors(capacity: Int): =IoVectors
    set "iov_base" at index as setVectorBase(
      of: *IoVectors,
      index: Int,
      value: ContentPointer,
    ): void
    set "iov_len" at index as setVectorLength(
      of: *IoVectors,
      index: Int,
      value: HostSize,
    ): void
    end as releaseIoVectors(of: =IoVectors): void
  }

  function "writev" as hostWriteVector(
    descriptor: RawDescriptor,
    vectors: *IoVectors,
    count: HostInt,
  ): HostSignedSize
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostInt
  constant "EINTR" as errnoInterrupted: HostInt
  constant "EINVAL" as errnoInvalidArgument: HostInt
}

let minimumCapacity: Int = 1
let maximumCapacity: Int = 67108864

/// At most this many non-empty chunks are gathered into one `writev`, well
/// below every supported host's IOV_MAX.
let maximumVectorEntries: Int = 64

/// One gathered batch never requests more than 1 GiB, so the total always
/// fits the host's ssize_t result. A single larger chunk is still sent alone.
let maximumVectorBytes: Int = 1073741824

/// Reusable scratch storage of a fixed capacity (1 byte through 64 MiB).
/// It starts zero-filled; afterwards each read overwrites only its prefix.
export type =IoBuffer = IoBuffer(
  private storage: =Storage,
  private reservation: =Reservation,
  private capacity: Int,
)

export type =BufferCapacity = BufferCapacity(buffer: =IoBuffer, capacity: Int)

export type =CopyOutStep =
  | CopiedOut(buffer: =IoBuffer, bytes: Bytes)
  | CopyOutFailed(buffer: =IoBuffer, error: SystemError)

/// Raw outcome of one descriptor transfer through a buffer. `count` is the
/// host result (negative on failure) and `code` the errno snapshot taken
/// immediately after the call. EINTR is retried before this is produced.
export type =BufferTransfer = BufferTransfer(
  buffer: =IoBuffer,
  count: Int,
  code: Int,
)

/// Raw outcome of one gathered write. `requested` is the byte total of the
/// batch actually submitted; `count == requested` means the next batch may
/// follow immediately.
export type VectorWrite = VectorWrite(count: Int, code: Int, requested: Int)

type VectorBatch = VectorBatch(items: List<Bytes>, entries: Int, total: Int)

type =VectorAttempt = VectorAttempt(vectors: =IoVectors, count: Int, code: Int)

/// Allocate one reusable buffer. Failure leaves nothing to release.
export function create(capacity: Int): Result<=IoBuffer, SystemError> {
  if (capacity < minimumCapacity || capacity > maximumCapacity) {
    return Err(SystemError(
      kind: InvalidInput,
      operation: "io_buffer.create",
      subject: None,
      code: None,
      message: "capacity must be between 1 and 67108864",
    ))
  }
  let =reservation = managedStorage.reserve(bytes: capacity)
  let =storage = hostAllocate(capacity: HostSize(value: capacity))
  let allocationErrno = hostErrno.value
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce Err(system.fromHostErrno(
        operation: "io_buffer.create",
        subject: None,
        code: allocationErrno,
        message: "out of memory allocating reusable I/O buffer",
      ))
    },
    PresentStorage(=present) => {
      // Zero once so copyOut or writeBuffer before any read can never expose
      // stale heap contents; reuse across reads keeps this a one-time cost.
      hostFill(
        destination: *present,
        value: FillByte(value: 0),
        length: HostSize(value: capacity),
      )
      produce Ok(IoBuffer(
        storage: present,
        reservation: reservation,
        capacity: capacity,
      ))
    },
  }
}

/// Observe the fixed capacity while returning the buffer.
export function capacity(buffer: =IoBuffer): =BufferCapacity {
  let IoBuffer(=storage, =reservation, capacity) = buffer
  return BufferCapacity(
    buffer: IoBuffer(storage: storage, reservation: reservation, capacity: capacity),
    capacity: capacity,
  )
}

/// Copy the first `length` bytes into a fresh immutable `Bytes`. This is the
/// only allocating operation; `length` must be between 0 and the capacity.
export function copyOut(buffer: =IoBuffer, length: Int): =CopyOutStep {
  let IoBuffer(=storage, =reservation, capacity) = buffer
  let =owned = IoBuffer(storage: storage, reservation: reservation, capacity: capacity)
  if (length < 0 || length > capacity) {
    return CopyOutFailed(
      buffer: owned,
      error: invalid(
        operation: "io_buffer.copyOut",
        message: "length must be between 0 and the buffer capacity",
      ),
    )
  }
  if (length == 0) {
    return CopiedOut(buffer: owned, bytes: bytes.empty)
  }
  let IoBuffer(=source, =sourceReservation, sourceCapacity) = owned
  let allocatedBytes = exactAdd(left: length, right: 1)
  let =copyReservation = managedStorage.reserve(bytes: allocatedBytes)
  let =copyStorage = hostAllocate(capacity: HostSize(value: allocatedBytes))
  let allocationErrno = hostErrno.value
  return match managedStorage.observe(storage: copyStorage) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: copyReservation)
      produce CopyOutFailed(
        buffer: IoBuffer(
          storage: source,
          reservation: sourceReservation,
          capacity: sourceCapacity,
        ),
        error: system.fromHostErrno(
          operation: "io_buffer.copyOut",
          subject: None,
          code: allocationErrno,
          message: "out of memory copying I/O buffer contents",
        ),
      )
    },
    PresentStorage(=present) => {
      hostCopy(
        destination: *present,
        source: *source,
        length: HostSize(value: length),
      )
      hostFill(
        destination: *present atBytes length,
        value: FillByte(value: 0),
        length: HostSize(value: 1),
      )
      produce CopiedOut(
        buffer: IoBuffer(
          storage: source,
          reservation: sourceReservation,
          capacity: sourceCapacity,
        ),
        bytes: bytes.adoptStorage(
          storage: present,
          initializedBytes: length,
          reservation: copyReservation,
        ),
      )
    },
  }
}

/// Free the storage and return its managed-heap charge exactly once.
export function release(buffer: =IoBuffer): void {
  let IoBuffer(=storage, =reservation, _) = buffer
  hostRelease(storage: storage)
  managedStorage.release(reservation: reservation)
  return void
}

/// Building block for POSIX capability modules: one `read(2)` of at most
/// `maximumBytes` (1 through the capacity) into the buffer's prefix.
export function readFromDescriptor(
  buffer: =IoBuffer,
  descriptor: RawDescriptor,
  maximumBytes: Int,
): =BufferTransfer {
  let IoBuffer(=storage, =reservation, capacity) = buffer
  if (maximumBytes < 1 || maximumBytes > capacity) {
    return BufferTransfer(
      buffer: IoBuffer(storage: storage, reservation: reservation, capacity: capacity),
      count: -1,
      code: errnoInvalidArgument.value,
    )
  }
  let result = hostRead(
    descriptor: descriptor,
    destination: *storage,
    capacity: HostSize(value: maximumBytes),
  ).value
  let code = hostErrno.value
  let =owned = IoBuffer(storage: storage, reservation: reservation, capacity: capacity)
  return if (result < 0 && code == errnoInterrupted.value) {
    produce readFromDescriptor(
      buffer: owned,
      descriptor: descriptor,
      maximumBytes: maximumBytes,
    )
  } else {
    produce BufferTransfer(buffer: owned, count: result, code: code)
  }
}

/// Building block for POSIX capability modules: one `write(2)` of the
/// buffer range `[from, to)`, where `0 <= from < to <= capacity`.
export function writeToDescriptor(
  buffer: =IoBuffer,
  descriptor: RawDescriptor,
  from: Int,
  to: Int,
): =BufferTransfer {
  let IoBuffer(=storage, =reservation, capacity) = buffer
  if (from < 0 || to <= from || to > capacity) {
    return BufferTransfer(
      buffer: IoBuffer(storage: storage, reservation: reservation, capacity: capacity),
      count: -1,
      code: errnoInvalidArgument.value,
    )
  }
  let result = hostWrite(
    descriptor: descriptor,
    contents: *storage atBytes from,
    length: HostSize(value: exactSubtract(left: to, right: from)),
  ).value
  let code = hostErrno.value
  let =owned = IoBuffer(storage: storage, reservation: reservation, capacity: capacity)
  return if (result < 0 && code == errnoInterrupted.value) {
    produce writeToDescriptor(buffer: owned, descriptor: descriptor, from: from, to: to)
  } else {
    produce BufferTransfer(buffer: owned, count: result, code: code)
  }
}

/// Building block for POSIX capability modules: gather the leading non-empty
/// chunks (at most 64 entries and 1 GiB, or one larger chunk) into a single
/// `writev(2)` without concatenating them. EINTR is retried. Empty chunks are
/// skipped; when every chunk is empty nothing is written and `requested` is 0.
export function writeVector(
  descriptor: RawDescriptor,
  chunks: List<Bytes>,
): VectorWrite {
  let VectorBatch(items, entries, total) = gatherBatch(
    chunks: chunks,
    batch: VectorBatch(items: [], entries: 0, total: 0),
  )
  if (entries == 0) {
    return VectorWrite(count: 0, code: 0, requested: 0)
  }
  let =vectors = allocateIoVectors(capacity: entries)
  let =filled = fillVectors(
    vectors: vectors,
    reversed: items,
    index: exactSubtract(left: entries, right: 1),
  )
  let VectorAttempt(=used, count, code) = writeVectorRetry(
    descriptor: descriptor,
    vectors: filled,
    entries: entries,
  )
  releaseIoVectors(of: used)
  // Reading every gathered chunk after the host call keeps each Bytes owner
  // live for the whole time its content address sits in the iovec array.
  let submitted = totalLength(chunks: items, total: 0)
  if (submitted != total) {
    return panic("io_buffer.writeVector batch changed during the host call")
  }
  return VectorWrite(count: count, code: code, requested: total)
}

/// Drop the first `count` bytes from a chunk sequence: whole chunks are
/// skipped and at most one chunk is sliced. Used to resume partial writes.
export function advanceChunks(chunks: List<Bytes>, count: Int): List<Bytes> {
  if (count <= 0) {
    return chunks
  }
  return match chunks {
    [] => [],
    [first, ...rest] => {
      let length = bytes.length(of: first)
      produce if (count >= length) {
        produce advanceChunks(chunks: rest, count: exactSubtract(left: count, right: length))
      } else {
        produce list.prepend(item: bytes.slice(of: first, from: count, to: length), onto: rest)
      }
    },
  }
}

/// Total byte length of a chunk sequence.
export function chunksLength(chunks: List<Bytes>): Int {
  return totalLength(chunks: chunks, total: 0)
}

function gatherBatch(chunks: List<Bytes>, batch: VectorBatch): VectorBatch {
  let VectorBatch(items, entries, total) = batch
  if (entries >= maximumVectorEntries) {
    return batch
  }
  return match chunks {
    [] => batch,
    [first, ...rest] => {
      let length = bytes.length(of: first)
      produce if (length == 0) {
        produce gatherBatch(chunks: rest, batch: batch)
      } else if (entries > 0 && length > exactSubtract(left: maximumVectorBytes, right: total)) {
        produce batch
      } else {
        produce gatherBatch(
          chunks: rest,
          batch: VectorBatch(
            items: list.prepend(item: first, onto: items),
            entries: exactAdd(left: entries, right: 1),
            total: exactAdd(left: total, right: length),
          ),
        )
      }
    },
  }
}

function fillVectors(
  vectors: =IoVectors,
  reversed: List<Bytes>,
  index: Int,
): =IoVectors {
  return match reversed {
    [] => vectors,
    [chunk, ...rest] => {
      let first = match bytes.readU8(of: chunk, at: 0) {
        Ok(value) => value,
        Err(_) => panic("io_buffer.writeVector gathered an empty chunk"),
      }
      let length = bytes.length(of: chunk)
      let address = hostLocate(
        contents: *chunk,
        value: FillByte(value: first),
        length: HostSize(value: 1),
      )
      setVectorBase(of: *vectors, index: index, value: address)
      setVectorLength(of: *vectors, index: index, value: HostSize(value: length))
      produce fillVectors(
        vectors: vectors,
        reversed: rest,
        index: exactSubtract(left: index, right: 1),
      )
    },
  }
}

function writeVectorRetry(
  descriptor: RawDescriptor,
  vectors: =IoVectors,
  entries: Int,
): =VectorAttempt {
  let result = hostWriteVector(
    descriptor: descriptor,
    vectors: *vectors,
    count: HostInt(value: entries),
  ).value
  let code = hostErrno.value
  return if (result < 0 && code == errnoInterrupted.value) {
    produce writeVectorRetry(descriptor: descriptor, vectors: vectors, entries: entries)
  } else {
    produce VectorAttempt(vectors: vectors, count: result, code: code)
  }
}

function totalLength(chunks: List<Bytes>, total: Int): Int {
  return match chunks {
    [] => total,
    [first, ...rest] => totalLength(
      chunks: rest,
      total: exactAdd(left: total, right: bytes.length(of: first)),
    ),
  }
}

function invalid(operation: String, message: String): SystemError {
  return SystemError(
    kind: InvalidInput,
    operation: operation,
    subject: None,
    code: None,
    message: message,
  )
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("io_buffer size overflow"),
  }
}

function exactSubtract(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("io_buffer size overflow"),
  }
}
