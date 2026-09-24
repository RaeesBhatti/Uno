// uno:text_builder -- bounded, linear UTF-8 construction.
//
// The POSIX fallback owns every allocation and every managed-heap reservation
// in ordinary Uno. The compiler leaves below are representation-independent:
// they account external memory and transfer a reservation into immutable
// Bytes. Ordinary UTF-8 validation promotes those Bytes to String without a
// payload copy. The leaves do not allocate or grow builder storage.

import "uno:bytes" as bytes
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import "uno:string" as string

type =Allocation = Allocation(
  private storage: =Storage,
  private reservation: =Reservation,
  private length: Int,
  private capacity: Int,
  private maximumLength: Int,
  private initialCapacity: Int,
)

/// Empty has no host allocation and no reservation. Allocated always owns a
/// non-null allocation with `capacity > length` and its exact reservation.
export type =Builder =
  | EmptyBuilder(private maximumLength: Int, private initialCapacity: Int)
  | AllocatedBuilder(private allocation: =Allocation)

/// Every bounded write returns the sole builder owner in both branches.
export type =AppendResult =
  | Appended(builder: =Builder)
  | LimitExceeded(builder: =Builder)

/// A consuming observation returns the same sole builder owner together with
/// its initialized byte length. The two values therefore cannot disagree.
export type =Measured = Measured(builder: =Builder, length: Int)

extern "<stdlib.h>" for posix {
  type "size_t" as AllocationSize(value: Int)
  type "void *" as StorageResult
  function "malloc" as hostAllocate(capacity: AllocationSize): =Storage
  function "free" as hostRelease(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as CInt(value: Int)
  type "size_t" as CopySize(value: Int)
  function "memcpy" as hostCopyString(
    destination: *Storage,
    source: *String,
    count: CopySize,
  ): StorageResult
  function "memmove" as hostMove(
    destination: *Storage,
    source: *Storage,
    count: CopySize,
  ): StorageResult
  function "memset" as hostFill(
    destination: *Storage,
    value: CInt,
    count: CopySize,
  ): StorageResult
}

let largestLength: Int = 9007199254740990

/// Create a builder whose finished UTF-8 payload is at most `maximumBytes`.
/// `firstAllocationBytes` is explicit because the compiler (4096) and codecs
/// (64) have materially different allocation profiles.
export function create(
  maximumBytes: Int,
  firstAllocationBytes: Int,
): =Builder {
  if (maximumBytes < 0 || maximumBytes > largestLength) {
    return panic("text builder maximum must be between 0 and Int.max - 1")
  }
  if (firstAllocationBytes <= 0) {
    return panic("text builder initial capacity must be positive")
  }
  return EmptyBuilder(
    maximumLength: maximumBytes,
    initialCapacity: firstAllocationBytes,
  )
}

/// Append one raw octet. UTF-8 is validated once, when `finish` publishes a
/// String, so callers may append a multi-byte scalar over several steps.
export function appendByte(
  builder: =Builder,
  byte: Int,
): =AppendResult {
  if (byte < 0 || byte > 255) {
    let _ = discard(builder: builder)
    return panic("bounded text byte must be between 0 and 255")
  }
  return match builder {
    EmptyBuilder(maximumLength, initialCapacity) => if (maximumLength == 0) {
      produce LimitExceeded(builder: EmptyBuilder(
        maximumLength: maximumLength,
        initialCapacity: initialCapacity,
      ))
    } else {
      produce appendByteTo(
        allocation: allocateFirst(
          maximumLength: maximumLength,
          initialCapacity: initialCapacity,
          required: 2,
        ),
        byte: byte,
      )
    },
    AllocatedBuilder(=allocation) => appendByteTo(
      allocation: allocation,
      byte: byte,
    ),
  }
}

function appendByteTo(
  allocation: =Allocation,
  byte: Int,
): =AppendResult {
  let Allocation(
    =storage,
    =reservation,
    length,
    capacity,
    maximumLength,
    initialCapacity,
  ) = allocation
  if (length >= maximumLength) {
    return LimitExceeded(builder: AllocatedBuilder(allocation: Allocation(
      storage: storage,
      reservation: reservation,
      length: length,
      capacity: capacity,
      maximumLength: maximumLength,
      initialCapacity: initialCapacity,
    )))
  }
  let nextLength = exactAdd(
    left: length,
    right: 1,
    message: "text builder length overflow",
  )
  let =ready = ensureCapacity(
    allocation: Allocation(
      storage: storage,
      reservation: reservation,
      length: length,
      capacity: capacity,
      maximumLength: maximumLength,
      initialCapacity: initialCapacity,
    ),
    required: exactAdd(
      left: nextLength,
      right: 1,
      message: "text builder capacity overflow",
    ),
  )
  let Allocation(
    =readyStorage,
    =readyReservation,
    _,
    readyCapacity,
    readyMaximum,
    readyInitial,
  ) = ready
  hostFill(
    destination: *readyStorage atBytes length,
    value: CInt(value: byte),
    count: CopySize(value: 1),
  )
  hostFill(
    destination: *readyStorage atBytes nextLength,
    value: CInt(value: 0),
    count: CopySize(value: 1),
  )
  return Appended(builder: AllocatedBuilder(allocation: Allocation(
    storage: readyStorage,
    reservation: readyReservation,
    length: nextLength,
    capacity: readyCapacity,
    maximumLength: readyMaximum,
    initialCapacity: readyInitial,
  )))
}

/// Append a UTF-8 byte range from an immutable Uno String.
export function appendSlice(
  builder: =Builder,
  source: String,
  from: Int,
  to: Int,
): =AppendResult {
  let sourceLength = string.utf8ByteLength(of: source)
  if (from < 0 || to < from || to > sourceLength) {
    let _ = discard(builder: builder)
    return panic("bounded text slice is outside the source string")
  }
  let extra = exactSubtract(
    left: to,
    right: from,
    message: "text builder slice length overflow",
  )
  return appendStringSlice(
    builder: builder,
    source: source,
    sourceOffset: from,
    extra: extra,
  )
}

/// Insert one complete String at a byte boundary. The compiler records LLVM
/// insertion locations in bytes, so this intentionally does not reinterpret
/// `at` as a Unicode scalar index.
export function insert(
  builder: =Builder,
  at: Int,
  text: String,
): =AppendResult {
  return match builder {
    EmptyBuilder(maximumLength, initialCapacity) => {
      if (at != 0) {
        produce panic("compiler text builder insertion outside bounds")
      } else {
        let extra = string.utf8ByteLength(of: text)
        produce if (extra > maximumLength) {
          produce LimitExceeded(builder: EmptyBuilder(
            maximumLength: maximumLength,
            initialCapacity: initialCapacity,
          ))
        } else if (extra == 0) {
          produce Appended(builder: EmptyBuilder(
            maximumLength: maximumLength,
            initialCapacity: initialCapacity,
          ))
        } else {
          produce insertInto(
            allocation: allocateFirst(
              maximumLength: maximumLength,
              initialCapacity: initialCapacity,
              required: exactAdd(
                left: extra,
                right: 1,
                message: "compiler text builder overflow",
              ),
            ),
            at: 0,
            text: text,
            extra: extra,
          )
        }
      }
    },
    AllocatedBuilder(=allocation) => insertAllocated(
      allocation: allocation,
      at: at,
      text: text,
    ),
  }
}

function insertAllocated(
  allocation: =Allocation,
  at: Int,
  text: String,
): =AppendResult {
  let Allocation(
    =storage,
    =reservation,
    length,
    capacity,
    maximumLength,
    initialCapacity,
  ) = allocation
  if (at < 0 || at > length) {
    discardParts(storage: storage, reservation: reservation)
    return panic("compiler text builder insertion outside bounds")
  }
  let extra = string.utf8ByteLength(of: text)
  if (extra > exactSubtract(
    left: maximumLength,
    right: length,
    message: "text builder remaining capacity overflow",
  )) {
    return LimitExceeded(builder: AllocatedBuilder(allocation: Allocation(
      storage: storage,
      reservation: reservation,
      length: length,
      capacity: capacity,
      maximumLength: maximumLength,
      initialCapacity: initialCapacity,
    )))
  }
  if (extra == 0) {
    return Appended(builder: AllocatedBuilder(allocation: Allocation(
      storage: storage,
      reservation: reservation,
      length: length,
      capacity: capacity,
      maximumLength: maximumLength,
      initialCapacity: initialCapacity,
    )))
  }
  let nextLength = exactAdd(
    left: length,
    right: extra,
    message: "compiler text builder overflow",
  )
  let =ready = ensureCapacity(
    allocation: Allocation(
      storage: storage,
      reservation: reservation,
      length: length,
      capacity: capacity,
      maximumLength: maximumLength,
      initialCapacity: initialCapacity,
    ),
    required: exactAdd(
      left: nextLength,
      right: 1,
      message: "compiler text builder overflow",
    ),
  )
  return insertInto(
    allocation: ready,
    at: at,
    text: text,
    extra: extra,
  )
}

function insertInto(
  allocation: =Allocation,
  at: Int,
  text: String,
  extra: Int,
): =AppendResult {
  let Allocation(
    =readyStorage,
    =readyReservation,
    length,
    readyCapacity,
    readyMaximum,
    readyInitial,
  ) = allocation
  let nextLength = exactAdd(
    left: length,
    right: extra,
    message: "compiler text builder overflow",
  )
  let moveTo = exactAdd(
    left: at,
    right: extra,
    message: "compiler text builder insertion overflow",
  )
  hostMove(
    destination: *readyStorage atBytes moveTo,
    source: *readyStorage atBytes at,
    count: CopySize(value: exactAdd(
      left: exactSubtract(
        left: length,
        right: at,
        message: "compiler text builder insertion overflow",
      ),
      right: 1,
      message: "compiler text builder insertion overflow",
    )),
  )
  hostCopyString(
    destination: *readyStorage atBytes at,
    source: *text,
    count: CopySize(value: extra),
  )
  return Appended(builder: AllocatedBuilder(allocation: Allocation(
    storage: readyStorage,
    reservation: readyReservation,
    length: nextLength,
    capacity: readyCapacity,
    maximumLength: readyMaximum,
    initialCapacity: readyInitial,
  )))
}

/// Consume the builder and transfer its allocation and existing reservation
/// directly into an immutable String. No payload copy occurs.
export function finish(builder: =Builder): String {
  return match builder {
    EmptyBuilder(_, _) => "",
    AllocatedBuilder(=allocation) => {
      let Allocation(=storage, =reservation, length, _, _, _) = allocation
      let adopted = bytes.adoptStorage(
        storage: storage,
        initializedBytes: length,
        reservation: reservation,
      )
      produce match bytes.toUtf8(of: adopted) {
        Some(text) => text,
        None => panic("text builder produced invalid UTF-8"),
      }
    },
  }
}

export function measure(builder: =Builder): =Measured {
  return match builder {
    EmptyBuilder(maximumLength, initialCapacity) => Measured(
      builder: EmptyBuilder(
        maximumLength: maximumLength,
        initialCapacity: initialCapacity,
      ),
      length: 0,
    ),
    AllocatedBuilder(=allocation) => {
      let Allocation(
        =storage,
        =reservation,
        length,
        capacity,
        maximumLength,
        initialCapacity,
      ) = allocation
      produce Measured(
        builder: AllocatedBuilder(allocation: Allocation(
          storage: storage,
          reservation: reservation,
          length: length,
          capacity: capacity,
          maximumLength: maximumLength,
          initialCapacity: initialCapacity,
        )),
        length: length,
      )
    },
  }
}

function appendStringSlice(
  builder: =Builder,
  source: String,
  sourceOffset: Int,
  extra: Int,
): =AppendResult {
  if (extra == 0) {
    return Appended(builder: builder)
  }
  return match builder {
    EmptyBuilder(maximumLength, initialCapacity) => if (extra > maximumLength) {
      produce LimitExceeded(builder: EmptyBuilder(
        maximumLength: maximumLength,
        initialCapacity: initialCapacity,
      ))
    } else {
      produce appendStringSliceTo(
        allocation: allocateFirst(
          maximumLength: maximumLength,
          initialCapacity: initialCapacity,
          required: exactAdd(
            left: extra,
            right: 1,
            message: "text builder capacity overflow",
          ),
        ),
        source: source,
        sourceOffset: sourceOffset,
        extra: extra,
      )
    },
    AllocatedBuilder(=allocation) => appendStringSliceTo(
      allocation: allocation,
      source: source,
      sourceOffset: sourceOffset,
      extra: extra,
    ),
  }
}

function appendStringSliceTo(
  allocation: =Allocation,
  source: String,
  sourceOffset: Int,
  extra: Int,
): =AppendResult {
  let Allocation(
    =storage,
    =reservation,
    length,
    capacity,
    maximumLength,
    initialCapacity,
  ) = allocation
  if (extra > exactSubtract(
    left: maximumLength,
    right: length,
    message: "text builder remaining capacity overflow",
  )) {
    return LimitExceeded(builder: AllocatedBuilder(allocation: Allocation(
      storage: storage,
      reservation: reservation,
      length: length,
      capacity: capacity,
      maximumLength: maximumLength,
      initialCapacity: initialCapacity,
    )))
  }
  let nextLength = exactAdd(
    left: length,
    right: extra,
    message: "text builder length overflow",
  )
  let =ready = ensureCapacity(
    allocation: Allocation(
      storage: storage,
      reservation: reservation,
      length: length,
      capacity: capacity,
      maximumLength: maximumLength,
      initialCapacity: initialCapacity,
    ),
    required: exactAdd(
      left: nextLength,
      right: 1,
      message: "text builder capacity overflow",
    ),
  )
  let Allocation(
    =readyStorage,
    =readyReservation,
    _,
    readyCapacity,
    readyMaximum,
    readyInitial,
  ) = ready
  hostCopyString(
    destination: *readyStorage atBytes length,
    source: *source atBytes sourceOffset,
    count: CopySize(value: extra),
  )
  hostFill(
    destination: *readyStorage atBytes nextLength,
    value: CInt(value: 0),
    count: CopySize(value: 1),
  )
  return Appended(builder: AllocatedBuilder(allocation: Allocation(
    storage: readyStorage,
    reservation: readyReservation,
    length: nextLength,
    capacity: readyCapacity,
    maximumLength: readyMaximum,
    initialCapacity: readyInitial,
  )))
}

function allocateFirst(
  maximumLength: Int,
  initialCapacity: Int,
  required: Int,
): =Allocation {
  let maximumCapacity = exactAdd(
    left: maximumLength,
    right: 1,
    message: "text builder capacity overflow",
  )
  if (required <= 0 || required > maximumCapacity) {
    return panic("text builder first allocation exceeds its declared maximum")
  }
  let capacity = growCapacity(
    capacity: 0,
    required: required,
    maximum: maximumCapacity,
    initial: initialCapacity,
  )
  let =reservation = managedStorage.reserve(bytes: capacity)
  let =allocation = hostAllocate(capacity: AllocationSize(value: capacity))
  return match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce panic("text builder allocation failed")
    },
    PresentStorage(=storage) => {
      hostFill(
        destination: *storage,
        value: CInt(value: 0),
        count: CopySize(value: 1),
      )
      produce Allocation(
        storage: storage,
        reservation: reservation,
        length: 0,
        capacity: capacity,
        maximumLength: maximumLength,
        initialCapacity: initialCapacity,
      )
    },
  }
}

function ensureCapacity(allocation: =Allocation, required: Int): =Allocation {
  let Allocation(
    =storage,
    =reservation,
    length,
    capacity,
    maximumLength,
    initialCapacity,
  ) = allocation
  if (required <= capacity) {
    return Allocation(
      storage: storage,
      reservation: reservation,
      length: length,
      capacity: capacity,
      maximumLength: maximumLength,
      initialCapacity: initialCapacity,
    )
  }
  let maximumCapacity = exactAdd(
    left: maximumLength,
    right: 1,
    message: "text builder capacity overflow",
  )
  if (required > maximumCapacity) {
    discardParts(storage: storage, reservation: reservation)
    return panic("text builder capacity exceeds its declared maximum")
  }
  let nextCapacity = growCapacity(
    capacity: capacity,
    required: required,
    maximum: maximumCapacity,
    initial: initialCapacity,
  )
  // Reserve before malloc. Until old storage is freed both complete
  // allocations are deliberately charged, matching peak live memory.
  let =nextReservation = managedStorage.reserve(bytes: nextCapacity)
  let =rawAllocation = hostAllocate(capacity: AllocationSize(value: nextCapacity))
  return match managedStorage.observe(storage: rawAllocation) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: nextReservation)
      discardParts(storage: storage, reservation: reservation)
      produce panic("text builder allocation failed")
    },
    PresentStorage(=nextStorage) => {
      hostMove(
        destination: *nextStorage,
        source: *storage,
        count: CopySize(value: exactAdd(
          left: length,
          right: 1,
          message: "text builder copy length overflow",
        )),
      )
      hostRelease(storage: storage)
      managedStorage.release(reservation: reservation)
      produce Allocation(
        storage: nextStorage,
        reservation: nextReservation,
        length: length,
        capacity: nextCapacity,
        maximumLength: maximumLength,
        initialCapacity: initialCapacity,
      )
    },
  }
}

function growCapacity(
  capacity: Int,
  required: Int,
  maximum: Int,
  initial: Int,
): Int {
  let halfMaximum = match maximum / 2 {
    Ok(value) => value,
    Err(_) => panic("text builder growth division failed"),
  }
  let candidate = if (capacity == 0) {
    produce if (initial > maximum) { produce maximum } else { produce initial }
  } else if (capacity > halfMaximum) {
    produce maximum
  } else {
    produce exactAdd(
      left: capacity,
      right: capacity,
      message: "text builder growth overflow",
    )
  }
  if (candidate < required) {
    return growCapacity(
      capacity: candidate,
      required: required,
      maximum: maximum,
      initial: initial,
    )
  }
  return candidate
}

/// Consume a partial builder without publishing or validating its contents.
export function discard(builder: =Builder): void {
  return match builder {
    EmptyBuilder(_, _) => void,
    AllocatedBuilder(=allocation) => discardAllocation(allocation: allocation),
  }
}

function discardAllocation(allocation: =Allocation): void {
  let Allocation(=storage, =reservation, _, _, _, _) = allocation
  return discardParts(storage: storage, reservation: reservation)
}

function discardParts(
  storage: =Storage,
  reservation: =Reservation,
): void {
  hostRelease(storage: storage)
  managedStorage.release(reservation: reservation)
  return void
}

function exactAdd(left: Int, right: Int, message: String): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic(message),
  }
}

function exactSubtract(left: Int, right: Int, message: String): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic(message),
  }
}

extern "./text_builder_shim.mjs" for web implements {
  create as create
  appendByte as appendByte
  appendSlice as appendSlice
  insert as insert
  finish as finish
  measure as measure
  discard as discard
}
