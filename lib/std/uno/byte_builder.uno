// uno:byte_builder -- bounded, linear binary construction.
//
// POSIX owns one contiguous host allocation and its exact managed-heap
// reservation in ordinary Uno. Appends write straight into that allocation,
// growth doubles up to the declared maximum, and `finish` transfers the
// allocation into immutable Bytes without a payload copy. Web replaces every
// operation that touches the storage with byte_builder_shim.mjs; range
// validation stays here so both targets reject exactly the same inputs.

import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import { type I64 } from "uno:i64"
import "uno:i64" as i64
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import "uno:string" as string
import "uno:u32" as u32
import { type U64 } from "uno:u64"
import "uno:u64" as u64

/// Maximum permitted byte builder capacity (64 MiB).
export let maxCapacityBytes: Int = 67108864

let firstAllocationBytes: Int = 256

/// Structured failure from `byte_builder` creation or append operations.
export type ByteBuilderError =
  | InvalidCapacity
  | LimitExceeded
  | ValueOutOfRange

/// Linear bounded binary builder. Must be consumed by `finish` or `discard`.
/// Owns one host allocation and its exact reservation with
/// `length < capacity <= maximumBytes + 1`; the spare byte holds the
/// terminator that `bytes.adoptStorage` requires.
export type =ByteBuilder = ByteBuilder(
  private storage: =Storage,
  private reservation: =Reservation,
  private length: Int,
  private capacity: Int,
  private maximumBytes: Int,
)

/// Result of a bounded append step: returns sole ownership of the builder in
/// both success and failure branches.
export type =ByteBuilderStep =
  | Appended(builder: =ByteBuilder)
  | BuilderFailed(builder: =ByteBuilder, error: ByteBuilderError)

/// Consuming length observation returning the sole builder owner alongside its
/// exact accumulated byte length.
export type =MeasuredByteBuilder = MeasuredByteBuilder(
  builder: =ByteBuilder,
  length: Int,
)

type ByteOrder =
  | BigEndian
  | LittleEndian

extern "<stdlib.h>" for posix {
  type "size_t" as AllocationSize(value: Int)
  function "malloc" as hostAllocate(capacity: AllocationSize): =Storage
  function "free" as hostRelease(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as CInt(value: Int)
  type "size_t" as CopySize(value: Int)
  type "void *" as StorageResult
  function "memcpy" as hostCopyBytes(
    destination: *Storage,
    source: *Bytes,
    count: CopySize,
  ): StorageResult
  function "memcpy" as hostCopyString(
    destination: *Storage,
    source: *String,
    count: CopySize,
  ): StorageResult
  function "memcpy" as hostCopyStorage(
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

export function create(
  maximumBytes: Int,
): Result<=ByteBuilder, ByteBuilderError> {
  if (maximumBytes < 0 || maximumBytes > maxCapacityBytes) {
    return Err(InvalidCapacity)
  }
  return Ok(allocateBuilder(maximumBytes: maximumBytes))
}

export function appendBytes(
  builder: =ByteBuilder,
  data: Bytes,
): =ByteBuilderStep {
  let ByteBuilder(=storage, =reservation, length, capacity, maximumBytes) = builder
  let extra = bytes.length(of: data)
  if (extra > exactSub(left: maximumBytes, right: length)) {
    return BuilderFailed(
      builder: ByteBuilder(
        storage: storage,
        reservation: reservation,
        length: length,
        capacity: capacity,
        maximumBytes: maximumBytes,
      ),
      error: LimitExceeded,
    )
  }
  let end = exactAdd(left: length, right: extra)
  if (end >= capacity) {
    return appendBytes(
      builder: grow(
        storage: storage,
        reservation: reservation,
        length: length,
        capacity: capacity,
        maximumBytes: maximumBytes,
        required: exactAdd(left: end, right: 1),
      ),
      data: data,
    )
  }
  if (extra > 0) {
    hostCopyBytes(
      destination: *storage atBytes length,
      source: *data,
      count: CopySize(value: extra),
    )
  }
  return Appended(builder: ByteBuilder(
    storage: storage,
    reservation: reservation,
    length: end,
    capacity: capacity,
    maximumBytes: maximumBytes,
  ))
}

export function appendU8(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 255) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendBigEndian(builder: builder, high: 0, low: value, width: 1)
}

export function appendU16Be(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 65535) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendBigEndian(builder: builder, high: 0, low: value, width: 2)
}

export function appendU16Le(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 65535) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendLittleEndian(builder: builder, high: 0, low: value, width: 2)
}

export function appendU32Be(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 4294967295) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendBigEndian(builder: builder, high: 0, low: value, width: 4)
}

export function appendU32Le(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 4294967295) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendLittleEndian(builder: builder, high: 0, low: value, width: 4)
}

export function appendI32Be(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < -2147483648 || value > 2147483647) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendBigEndian(
    builder: builder,
    high: 0,
    low: twosComplement32(value: value),
    width: 4,
  )
}

export function appendI32Le(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < -2147483648 || value > 2147483647) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendLittleEndian(
    builder: builder,
    high: 0,
    low: twosComplement32(value: value),
    width: 4,
  )
}

export function appendU64Be(
  builder: =ByteBuilder,
  value: U64,
): =ByteBuilderStep {
  return appendBigEndian(
    builder: builder,
    high: u32.toInt(of: u64.high(of: value)),
    low: u32.toInt(of: u64.low(of: value)),
    width: 8,
  )
}

export function appendU64Le(
  builder: =ByteBuilder,
  value: U64,
): =ByteBuilderStep {
  return appendLittleEndian(
    builder: builder,
    high: u32.toInt(of: u64.high(of: value)),
    low: u32.toInt(of: u64.low(of: value)),
    width: 8,
  )
}

export function appendI64Be(
  builder: =ByteBuilder,
  value: I64,
): =ByteBuilderStep {
  return appendU64Be(builder: builder, value: i64.toU64Bits(of: value))
}

export function appendI64Le(
  builder: =ByteBuilder,
  value: I64,
): =ByteBuilderStep {
  return appendU64Le(builder: builder, value: i64.toU64Bits(of: value))
}

export function appendUtf8(
  builder: =ByteBuilder,
  text: String,
): =ByteBuilderStep {
  let ByteBuilder(=storage, =reservation, length, capacity, maximumBytes) = builder
  let extra = string.utf8ByteLength(of: text)
  if (extra > exactSub(left: maximumBytes, right: length)) {
    return BuilderFailed(
      builder: ByteBuilder(
        storage: storage,
        reservation: reservation,
        length: length,
        capacity: capacity,
        maximumBytes: maximumBytes,
      ),
      error: LimitExceeded,
    )
  }
  let end = exactAdd(left: length, right: extra)
  if (end >= capacity) {
    return appendUtf8(
      builder: grow(
        storage: storage,
        reservation: reservation,
        length: length,
        capacity: capacity,
        maximumBytes: maximumBytes,
        required: exactAdd(left: end, right: 1),
      ),
      text: text,
    )
  }
  if (extra > 0) {
    hostCopyString(
      destination: *storage atBytes length,
      source: *text,
      count: CopySize(value: extra),
    )
  }
  return Appended(builder: ByteBuilder(
    storage: storage,
    reservation: reservation,
    length: end,
    capacity: capacity,
    maximumBytes: maximumBytes,
  ))
}

export function measure(builder: =ByteBuilder): =MeasuredByteBuilder {
  let ByteBuilder(=storage, =reservation, length, capacity, maximumBytes) = builder
  return MeasuredByteBuilder(
    builder: ByteBuilder(
      storage: storage,
      reservation: reservation,
      length: length,
      capacity: capacity,
      maximumBytes: maximumBytes,
    ),
    length: length,
  )
}

/// Consume the builder and transfer its allocation and reservation directly
/// into immutable Bytes. No payload copy occurs.
export function finish(builder: =ByteBuilder): Bytes {
  let ByteBuilder(=storage, =reservation, length, _, _) = builder
  if (length == 0) {
    releaseParts(storage: storage, reservation: reservation)
    return bytes.empty
  }
  hostFill(
    destination: *storage atBytes length,
    value: CInt(value: 0),
    count: CopySize(value: 1),
  )
  return bytes.adoptStorage(
    storage: storage,
    initializedBytes: length,
    reservation: reservation,
  )
}

export function discard(builder: =ByteBuilder): void {
  let ByteBuilder(=storage, =reservation, _, _, _) = builder
  return releaseParts(storage: storage, reservation: reservation)
}

function allocateBuilder(maximumBytes: Int): =ByteBuilder {
  let maximumCapacity = exactAdd(left: maximumBytes, right: 1)
  // A maximum within the first allocation gets its terminator byte up front
  // rather than a one-byte reallocation when the builder fills.
  let capacity = if (maximumBytes <= firstAllocationBytes) {
    produce maximumCapacity
  } else {
    produce firstAllocationBytes
  }
  let =reservation = managedStorage.reserve(bytes: capacity)
  let =allocation = hostAllocate(capacity: AllocationSize(value: capacity))
  return match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      releaseParts(storage: missing, reservation: reservation)
      produce panic("byte builder allocation failed")
    },
    PresentStorage(=storage) => ByteBuilder(
      storage: storage,
      reservation: reservation,
      length: 0,
      capacity: capacity,
      maximumBytes: maximumBytes,
    ),
  }
}

/// Append the low `width` bytes of the 64-bit value `high * 2^32 + low`,
/// most significant first. `high` and `low` are each within 0..2^32-1 and
/// `high` is 0 whenever `width` is 1, 2 or 4.
function appendBigEndian(
  builder: =ByteBuilder,
  high: Int,
  low: Int,
  width: Int,
): =ByteBuilderStep {
  return appendOrdered(
    builder: builder,
    high: high,
    low: low,
    width: width,
    order: BigEndian,
  )
}

/// Little-endian counterpart of `appendBigEndian`.
function appendLittleEndian(
  builder: =ByteBuilder,
  high: Int,
  low: Int,
  width: Int,
): =ByteBuilderStep {
  return appendOrdered(
    builder: builder,
    high: high,
    low: low,
    width: width,
    order: LittleEndian,
  )
}

function appendOrdered(
  builder: =ByteBuilder,
  high: Int,
  low: Int,
  width: Int,
  order: ByteOrder,
): =ByteBuilderStep {
  let ByteBuilder(=storage, =reservation, length, capacity, maximumBytes) = builder
  if (width > exactSub(left: maximumBytes, right: length)) {
    return BuilderFailed(
      builder: ByteBuilder(
        storage: storage,
        reservation: reservation,
        length: length,
        capacity: capacity,
        maximumBytes: maximumBytes,
      ),
      error: LimitExceeded,
    )
  }
  let end = exactAdd(left: length, right: width)
  if (end >= capacity) {
    return appendOrdered(
      builder: grow(
        storage: storage,
        reservation: reservation,
        length: length,
        capacity: capacity,
        maximumBytes: maximumBytes,
        required: exactAdd(left: end, right: 1),
      ),
      high: high,
      low: low,
      width: width,
      order: order,
    )
  }
  let =written = match order {
    BigEndian => if (width == 8) {
      produce storeWordBigEndian(
        storage: storeWordBigEndian(
          storage: storage,
          at: length,
          value: high,
          width: 4,
        ),
        at: exactAdd(left: length, right: 4),
        value: low,
        width: 4,
      )
    } else {
      produce storeWordBigEndian(
        storage: storage,
        at: length,
        value: low,
        width: width,
      )
    },
    LittleEndian => if (width == 8) {
      produce storeWordLittleEndian(
        storage: storeWordLittleEndian(
          storage: storage,
          at: length,
          value: low,
          width: 4,
        ),
        at: exactAdd(left: length, right: 4),
        value: high,
        width: 4,
      )
    } else {
      produce storeWordLittleEndian(
        storage: storage,
        at: length,
        value: low,
        width: width,
      )
    },
  }
  return Appended(builder: ByteBuilder(
    storage: written,
    reservation: reservation,
    length: end,
    capacity: capacity,
    maximumBytes: maximumBytes,
  ))
}

// The word stores below write the low `width` (1, 2 or 4) bytes of the
// nonnegative `value`. `memset` converts its fill value to `unsigned char`,
// which keeps exactly the low 8 bits, so no remainder is needed per byte.

function storeWordBigEndian(
  storage: =Storage,
  at: Int,
  value: Int,
  width: Int,
): =Storage {
  if (width == 4) {
    hostFill(
      destination: *storage atBytes at,
      value: CInt(value: exactDiv(left: value, right: 16777216)),
      count: CopySize(value: 1),
    )
    hostFill(
      destination: *storage atBytes exactAdd(left: at, right: 1),
      value: CInt(value: exactDiv(left: value, right: 65536)),
      count: CopySize(value: 1),
    )
    hostFill(
      destination: *storage atBytes exactAdd(left: at, right: 2),
      value: CInt(value: exactDiv(left: value, right: 256)),
      count: CopySize(value: 1),
    )
    hostFill(
      destination: *storage atBytes exactAdd(left: at, right: 3),
      value: CInt(value: value),
      count: CopySize(value: 1),
    )
  } else if (width == 2) {
    hostFill(
      destination: *storage atBytes at,
      value: CInt(value: exactDiv(left: value, right: 256)),
      count: CopySize(value: 1),
    )
    hostFill(
      destination: *storage atBytes exactAdd(left: at, right: 1),
      value: CInt(value: value),
      count: CopySize(value: 1),
    )
  } else {
    hostFill(
      destination: *storage atBytes at,
      value: CInt(value: value),
      count: CopySize(value: 1),
    )
  }
  return storage
}

function storeWordLittleEndian(
  storage: =Storage,
  at: Int,
  value: Int,
  width: Int,
): =Storage {
  hostFill(
    destination: *storage atBytes at,
    value: CInt(value: value),
    count: CopySize(value: 1),
  )
  if (width >= 2) {
    hostFill(
      destination: *storage atBytes exactAdd(left: at, right: 1),
      value: CInt(value: exactDiv(left: value, right: 256)),
      count: CopySize(value: 1),
    )
  }
  if (width == 4) {
    hostFill(
      destination: *storage atBytes exactAdd(left: at, right: 2),
      value: CInt(value: exactDiv(left: value, right: 65536)),
      count: CopySize(value: 1),
    )
    hostFill(
      destination: *storage atBytes exactAdd(left: at, right: 3),
      value: CInt(value: exactDiv(left: value, right: 16777216)),
      count: CopySize(value: 1),
    )
  }
  return storage
}

/// Move the contents into a larger allocation with `capacity >= required`.
function grow(
  storage: =Storage,
  reservation: =Reservation,
  length: Int,
  capacity: Int,
  maximumBytes: Int,
  required: Int,
): =ByteBuilder {
  let maximumCapacity = exactAdd(left: maximumBytes, right: 1)
  if (required > maximumCapacity) {
    releaseParts(storage: storage, reservation: reservation)
    return panic("byte builder capacity exceeds its declared maximum")
  }
  let nextCapacity = growCapacity(
    capacity: capacity,
    required: required,
    maximum: maximumCapacity,
  )
  // Reserve before malloc. Until the old storage is freed both allocations
  // are deliberately charged, matching peak live memory.
  let =nextReservation = managedStorage.reserve(bytes: nextCapacity)
  let =rawAllocation = hostAllocate(capacity: AllocationSize(value: nextCapacity))
  return match managedStorage.observe(storage: rawAllocation) {
    NullStorage(=missing) => {
      releaseParts(storage: missing, reservation: nextReservation)
      releaseParts(storage: storage, reservation: reservation)
      produce panic("byte builder allocation failed")
    },
    PresentStorage(=nextStorage) => {
      if (length > 0) {
        hostCopyStorage(
          destination: *nextStorage,
          source: *storage,
          count: CopySize(value: length),
        )
      }
      releaseParts(storage: storage, reservation: reservation)
      produce ByteBuilder(
        storage: nextStorage,
        reservation: nextReservation,
        length: length,
        capacity: nextCapacity,
        maximumBytes: maximumBytes,
      )
    },
  }
}

/// Double toward `maximum` (= maximumBytes + 1). Once doubling would reach
/// `maximum - 1` or beyond, jump straight to `maximum` so a power-of-two
/// fill never needs a final one-byte reallocation for the terminator.
function growCapacity(capacity: Int, required: Int, maximum: Int): Int {
  let candidate = if (capacity >= exactDiv(left: maximum, right: 2)) {
    produce maximum
  } else {
    produce exactAdd(left: capacity, right: capacity)
  }
  if (candidate < required) {
    return growCapacity(capacity: candidate, required: required, maximum: maximum)
  }
  return candidate
}

function releaseParts(storage: =Storage, reservation: =Reservation): void {
  hostRelease(storage: storage)
  managedStorage.release(reservation: reservation)
  return void
}

function twosComplement32(value: Int): Int {
  return if (value < 0) {
    produce exactAdd(left: value, right: 4294967296)
  } else {
    produce value
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("byte_builder integer addition invariant"),
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("byte_builder integer subtraction invariant"),
  }
}

function exactDiv(left: Int, right: Int): Int {
  return match left / right {
    Ok(value) => value,
    Err(_) => panic("byte_builder integer division invariant"),
  }
}

// Web keeps the same linear protocol over a growable Uint8Array.
extern "./byte_builder_shim.mjs" for web implements {
  allocate as allocateBuilder
  appendBytes as appendBytes
  appendBigEndian as appendBigEndian
  appendLittleEndian as appendLittleEndian
  appendUtf8 as appendUtf8
  measure as measure
  finish as finish
  discard as discard
}
