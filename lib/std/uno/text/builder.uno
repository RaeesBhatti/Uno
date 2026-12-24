// uno:text/builder -- bounded, linear UTF-8 construction.
//
// The POSIX fallback owns every allocation and every managed-heap reservation
// in ordinary Uno. The compiler leaves below are representation-independent:
// they account external memory and transfer a reservation into immutable
// Bytes. Ordinary UTF-8 validation promotes those Bytes to String without a
// payload copy. The leaves do not allocate or grow builder storage.

import "uno:bytes" as bytes
import "uno:ffi/storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  ReservedStorage,
} from "uno:ffi/storage"
import "uno:string" as string
import "uno:u8" as u8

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

/// The appended octets are not UTF-8 text.
export type InvalidUtf8 = | InvalidUtf8

extern "<stdlib.h>" for posix {
  function "free" as hostRelease(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as CInt(value: Int)
  type "size_t" as CopySize(value: Int)
  function "memcpy" as hostCopyString(
    destination: *Storage,
    source: *String,
    count: CopySize,
  ): void
  function "memmove" as hostMove(
    destination: *Storage,
    source: *Storage,
    count: CopySize,
  ): void
  function "memset" as hostFill(
    destination: *Storage,
    value: CInt,
    count: CopySize,
  ): void
}

let largestLength: Int = 9007199254740990

/// Create a builder whose finished UTF-8 payload is at most `maximumBytes`.
/// `firstAllocationBytes` is explicit because the compiler (4096) and codecs
/// (64) have materially different allocation profiles.
export function create(
  maximumBytes: Int,
  firstAllocationBytes: Int,
): =Builder {
  return EmptyBuilder(
    maximumLength: clamp(of: maximumBytes, minimum: 0, maximum: largestLength),
    initialCapacity: clamp(of: firstAllocationBytes, minimum: 1, maximum: largestLength),
  )
}

/// Append one raw octet. UTF-8 is validated once, when `finish` publishes a
/// String, so callers may append a multi-byte scalar over several steps.
export function appendByte(
  builder: =Builder,
  byte: U8,
): =AppendResult {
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
  byte: U8,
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
    value: CInt(value: u8.toInt(of: byte)),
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

/// Append a UTF-8 byte range from an immutable Uno String. Offsets are clamped
/// to the source, as in `bytes.slice`.
export function appendSlice(
  builder: =Builder,
  source: String,
  from: Int,
  to: Int,
): =AppendResult {
  let start = clamp(of: from, minimum: 0, maximum: string.utf8ByteLength(of: source))
  let end = clamp(of: to, minimum: start, maximum: string.utf8ByteLength(of: source))
  return appendStringSlice(
    builder: builder,
    source: source,
    sourceOffset: start,
    extra: exactSubtract(left: end, right: start),
  )
}

/// Insert one complete String at a byte boundary. The compiler records LLVM
/// insertion locations in bytes, so this intentionally does not reinterpret
/// `at` as a Unicode scalar index. `at` is clamped to the text built so far.
export function insert(
  builder: =Builder,
  at: Int,
  text: String,
): =AppendResult {
  return match builder {
    EmptyBuilder(maximumLength, initialCapacity) => appendStringSlice(
      builder: EmptyBuilder(maximumLength: maximumLength, initialCapacity: initialCapacity),
      source: text,
      sourceOffset: 0,
      extra: string.utf8ByteLength(of: text),
    ),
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
  let extra = string.utf8ByteLength(of: text)
  if (extra > exactSubtract(
    left: maximumLength,
    right: length,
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
    ),
  )
  return insertInto(
    allocation: ready,
    at: clamp(of: at, minimum: 0, maximum: length),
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
  )
  let moveTo = exactAdd(
    left: at,
    right: extra,
  )
  hostMove(
    destination: *readyStorage atBytes moveTo,
    source: *readyStorage atBytes at,
    count: CopySize(value: exactAdd(
      left: exactSubtract(
        left: length,
        right: at,
      ),
      right: 1,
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
export function finish(builder: =Builder): Result<String, InvalidUtf8> {
  return match builder {
    EmptyBuilder(_, _) => Ok(""),
    AllocatedBuilder(=allocation) => {
      let Allocation(=storage, =reservation, length, _, _, _) = allocation
      let adopted = bytes.adoptStorage(
        storage: storage,
        initializedBytes: length,
        reservation: reservation,
      )
      produce match bytes.toUtf8(of: adopted) {
        Some(text) => Ok(text),
        None => Err(InvalidUtf8),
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

/// `required` is at most `maximumLength + 1`, here and in `ensureCapacity`:
/// every caller first compares what it adds with the remaining length.
function allocateFirst(
  maximumLength: Int,
  initialCapacity: Int,
  required: Int,
): =Allocation {
  let maximumCapacity = exactAdd(
    left: maximumLength,
    right: 1,
  )
  let capacity = growCapacity(
    capacity: 0,
    required: required,
    maximum: maximumCapacity,
    initial: initialCapacity,
  )
  let ReservedStorage(=storage, =reservation) = managedStorage.allocateClamped(bytes: capacity)
  hostFill(
    destination: *storage,
    value: CInt(value: 0),
    count: CopySize(value: 1),
  )
  return Allocation(
    storage: storage,
    reservation: reservation,
    length: 0,
    capacity: capacity,
    maximumLength: maximumLength,
    initialCapacity: initialCapacity,
  )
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
  )
  let nextCapacity = growCapacity(
    capacity: capacity,
    required: required,
    maximum: maximumCapacity,
    initial: initialCapacity,
  )
  // Until old storage is freed both complete allocations are deliberately
  // charged, matching peak live memory.
  let ReservedStorage(=nextStorage, =nextReservation) = managedStorage.allocateClamped(bytes: nextCapacity)
  hostMove(
    destination: *nextStorage,
    source: *storage,
    count: CopySize(value: exactAdd(left: length, right: 1)),
  )
  hostRelease(storage: storage)
  managedStorage.release(reservation: reservation)
  return Allocation(
    storage: nextStorage,
    reservation: nextReservation,
    length: length,
    capacity: nextCapacity,
    maximumLength: maximumLength,
    initialCapacity: initialCapacity,
  )
}

function growCapacity(
  capacity: Int,
  required: Int,
  maximum: Int,
  initial: Int,
): Int {
  let halfMaximum = match maximum / 2 {
    Ok(value) => value,
    Err(_) => maximum,
  }
  let candidate = if (capacity == 0) {
    produce if (initial > maximum) { produce maximum } else { produce initial }
  } else if (capacity > halfMaximum) {
    produce maximum
  } else {
    produce exactAdd(
      left: capacity,
      right: capacity,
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

function clamp(of: Int, minimum: Int, maximum: Int): Int {
  return of < minimum ? minimum : (of > maximum ? maximum : of)
}

// Builder lengths and capacities are bounded by `largestLength` and by host
// memory, so this arithmetic never overflows.
function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function exactSubtract(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => left,
  }
}

extern "./builder_shim.mjs" for web implements {
  create as create
  appendByte as appendByte
  appendSlice as appendSlice
  insert as insert
  finish as finish
  measure as measure
  discard as discard
}
