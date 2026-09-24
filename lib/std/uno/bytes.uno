// uno:bytes — byte buffers.

import { type OutOfRange } from "uno:core"
import "uno:list" as list
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"

/// Contiguous byte sequence (JS `Uint8Array` at the host).
export type Bytes = Bytes

type ByteMatch = BytesMatch | BytesDiffer

type =WriteState = WriteState(
  private storage: =Storage,
  private reservation: =Reservation,
  private at: Int,
  private allocated: Int,
)

extern "<stdlib.h>" for posix {
  type "size_t" as AllocationSize(value: Int)
  function "malloc" as hostAllocate(capacity: AllocationSize): =Storage
  function "free" as hostRelease(storage: =Storage): void
}

extern "<string.h>" for posix {
  type "int" as CInt(value: Int)
  type "size_t" as FillSize(value: Int)
  type "void *" as StorageObservation
  function "memset" as hostFill(
    destination: *Storage,
    value: CInt,
    count: FillSize,
  ): StorageObservation
}

extern "rt:compiler/bytes" {
  function adoptMallocStorage as rawAdoptStorage(
    storage: =Storage,
    initializedBytes: Int,
    reservation: =Reservation,
  ): Bytes
}

extern "rt:uno/bytes" {
  function empty as loadEmpty(): Bytes
  function length as rawLength(of: Bytes): Int
  function concat as rawConcat(left: Bytes, right: Bytes): Bytes
  function slice as rawSlice(of: Bytes, from: Int, to: Int): Bytes
  function get as rawGet(of: Bytes, at: Int): Option<U8>
  function fromUtf8 as rawFromUtf8(of: String): Bytes
  function toUtf8 as rawToUtf8(of: Bytes): Option<String>
  function readU8 as rawReadU8(of: Bytes, at: Int): Result<Int, OutOfRange>
}

export let empty: Bytes = loadEmpty()

export function length(of: Bytes): Int {
  return rawLength(of)
}

export function concat(left: Bytes, right: Bytes): Bytes {
  return rawConcat(left, right)
}

/// Join byte chunks through a balanced concatenation tree. The backing Bytes
/// representation can flatten that tree once when a host operation needs a
/// contiguous buffer, without repeatedly copying a growing prefix here.
export function concatAll(chunks: List<Bytes>): Bytes {
  return match chunks {
    [] => empty,
    [only] => only,
    _ => concatAll(chunks: mergePairs(chunks: chunks, reversed: [])),
  }
}

export function slice(of: Bytes, from: Int, to: Int): Bytes {
  return rawSlice(of, from, to)
}

/// First byte offset at or after `from` where the complete `needle` occurs.
export function indexOf(in: Bytes, needle: Bytes, from: Int): Option<Int> {
  let start = if (from < 0) { produce 0 } else { produce from }
  let inputLength = length(of: in)
  let needleLength = length(of: needle)
  if (start > inputLength) {
    return None
  }
  if (needleLength == 0) {
    return Some(start)
  }
  if (needleLength > inputLength) {
    return None
  }
  let finalStart = exactSub(left: inputLength, right: needleLength)
  return findAt(
    input: in,
    needle: needle,
    at: start,
    finalStart: finalStart,
    needleLength: needleLength,
  )
}

export function get(of: Bytes, at: Int): Option<U8> {
  return rawGet(of, at)
}

export function fromUtf8(of: String): Bytes {
  return rawFromUtf8(of)
}

export function toUtf8(of: Bytes): Option<String> {
  return rawToUtf8(of)
}

export function fromIntList(of: List<Int>): Bytes {
  validateBytes(values: of)
  let count = match list.length(of: of) {
    Ok(value) => value,
    Err(_) => panic("bytes.fromIntList length overflow"),
  }
  if (count == 0) {
    return empty
  }
  let allocated = exactManagedAdd(
    left: count,
    right: 1,
    message: "bytes.fromIntList allocation overflow",
  )
  let =reservation = managedStorage.reserve(bytes: allocated)
  let =allocation = hostAllocate(capacity: AllocationSize(value: allocated))
  return match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce panic("bytes.fromIntList allocation failed")
    },
    PresentStorage(=storage) => {
      let =written = writeBytes(
        values: of,
        state: WriteState(
          storage: storage,
          reservation: reservation,
          at: 0,
          allocated: allocated,
        ),
      )
      let WriteState(=readyStorage, =readyReservation, initialized, readyAllocated) = written
      if (initialized != count || initialized >= readyAllocated) {
        hostRelease(storage: readyStorage)
        managedStorage.release(reservation: readyReservation)
        produce panic("bytes.fromIntList initialized length invariant")
      }
      hostFill(
        destination: *readyStorage atBytes initialized,
        value: CInt(value: 0),
        count: FillSize(value: 1),
      )
      produce adoptStorage(
        storage: readyStorage,
        initializedBytes: initialized,
        reservation: readyReservation,
      )
    },
  }
}

export function adoptStorage(
  storage: =Storage,
  initializedBytes: Int,
  reservation: =Reservation,
): Bytes {
  return rawAdoptStorage(
    storage: storage,
    initializedBytes: initializedBytes,
    reservation: reservation,
  )
}

export function toIntList(of: Bytes): List<Int> {
  return list.reverse(of: collectInts(
    bytes: of,
    at: 0,
    length: length(of: of),
    reversed: [],
  ))
}

export function u8(of: Int): Bytes {
  return fromIntList(of: [unsigned(of: of, modulus: 256)])
}

export function i32Be(of: Int): Bytes {
  let value = unsigned(of: of, modulus: 4294967296)
  return fromIntList(of: [
    byteAt(value: value, divisor: 16777216),
    byteAt(value: value, divisor: 65536),
    byteAt(value: value, divisor: 256),
    byteAt(value: value, divisor: 1),
  ])
}

export function i16Be(of: Int): Bytes {
  let value = unsigned(of: of, modulus: 65536)
  return fromIntList(of: [
    byteAt(value: value, divisor: 256),
    byteAt(value: value, divisor: 1),
  ])
}

export function readI32Be(of: Bytes, at: Int): Result<Int, OutOfRange> {
  let b0 = try readU8(of: of, at: at)
  let b1 = try readU8(of: of, at: exactAdd(left: at, right: 1))
  let b2 = try readU8(of: of, at: exactAdd(left: at, right: 2))
  let b3 = try readU8(of: of, at: exactAdd(left: at, right: 3))
  let unsignedValue = exactAdd(
    left: exactAdd(
      left: exactAdd(
        left: exactMul(left: b0, right: 16777216),
        right: exactMul(left: b1, right: 65536),
      ),
      right: exactMul(left: b2, right: 256),
    ),
    right: b3,
  )
  return Ok(if (unsignedValue >= 2147483648) {
    produce exactSub(left: unsignedValue, right: 4294967296)
  } else {
    produce unsignedValue
  })
}

export function readI16Be(of: Bytes, at: Int): Result<Int, OutOfRange> {
  let high = try readU8(of: of, at: at)
  let low = try readU8(of: of, at: exactAdd(left: at, right: 1))
  let unsignedValue = exactAdd(left: exactMul(left: high, right: 256), right: low)
  return Ok(if (unsignedValue >= 32768) {
    produce exactSub(left: unsignedValue, right: 65536)
  } else {
    produce unsignedValue
  })
}

export function readU8(of: Bytes, at: Int): Result<Int, OutOfRange> {
  return rawReadU8(of: of, at: at)
}

function validateBytes(values: List<Int>): void {
  return match values {
    [] => void,
    [value, ...rest] => if (value < 0 || value > 255) {
      produce panic("bytes.fromIntList values must be between 0 and 255")
    } else {
      produce validateBytes(values: rest)
    },
  }
}

function writeBytes(values: List<Int>, state: =WriteState): =WriteState {
  return match values {
    [] => state,
    [value, ...rest] => {
      let WriteState(=storage, =reservation, at, allocated) = state
      if (at < 0 || at >= exactManagedSub(
        left: allocated,
        right: 1,
        message: "bytes.fromIntList write bound underflow",
      )) {
        hostRelease(storage: storage)
        managedStorage.release(reservation: reservation)
        produce panic("bytes.fromIntList write exceeded its allocation")
      }
      hostFill(
        destination: *storage atBytes at,
        value: CInt(value: value),
        count: FillSize(value: 1),
      )
      produce writeBytes(
        values: rest,
        state: WriteState(
          storage: storage,
          reservation: reservation,
          at: exactManagedAdd(
            left: at,
            right: 1,
            message: "bytes.fromIntList write offset overflow",
          ),
          allocated: allocated,
        ),
      )
    },
  }
}

function exactManagedAdd(left: Int, right: Int, message: String): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic(message),
  }
}

function exactManagedSub(left: Int, right: Int, message: String): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic(message),
  }
}

function mergePairs(chunks: List<Bytes>, reversed: List<Bytes>): List<Bytes> {
  return match chunks {
    [] => list.reverse(of: reversed),
    [only] => list.reverse(of: list.prepend(item: only, onto: reversed)),
    [left, right, ...rest] => mergePairs(
      chunks: rest,
      reversed: list.prepend(
        item: rawConcat(left: left, right: right),
        onto: reversed,
      ),
    ),
  }
}

function findAt(
  input: Bytes,
  needle: Bytes,
  at: Int,
  finalStart: Int,
  needleLength: Int,
): Option<Int> {
  if (at > finalStart) {
    return None
  }
  return match matchesAt(
    input: input,
    needle: needle,
    inputAt: at,
    needleAt: 0,
    needleLength: needleLength,
  ) {
    BytesMatch => Some(at),
    BytesDiffer => findAt(
      input: input,
      needle: needle,
      at: exactAdd(left: at, right: 1),
      finalStart: finalStart,
      needleLength: needleLength,
    ),
  }
}

function matchesAt(
  input: Bytes,
  needle: Bytes,
  inputAt: Int,
  needleAt: Int,
  needleLength: Int,
): ByteMatch {
  if (needleAt == needleLength) {
    return BytesMatch
  }
  let inputByte = rawReadU8(
    of: input,
    at: exactAdd(left: inputAt, right: needleAt),
  )
  let needleByte = rawReadU8(of: needle, at: needleAt)
  return match inputByte {
    Err(_) => BytesDiffer,
    Ok(left) => match needleByte {
      Err(_) => BytesDiffer,
      Ok(right) => if (left != right) {
        produce BytesDiffer
      } else {
        produce matchesAt(
          input: input,
          needle: needle,
          inputAt: inputAt,
          needleAt: exactAdd(left: needleAt, right: 1),
          needleLength: needleLength,
        )
      },
    },
  }
}

function collectInts(
  bytes: Bytes,
  at: Int,
  length: Int,
  reversed: List<Int>,
): List<Int> {
  if (at == length) {
    return reversed
  }
  let value = match rawReadU8(of: bytes, at: at) {
    Err(_) => panic("bytes.toIntList index invariant"),
    Ok(found) => found,
  }
  return collectInts(
    bytes: bytes,
    at: exactAdd(left: at, right: 1),
    length: length,
    reversed: list.prepend(item: value, onto: reversed),
  )
}

function unsigned(of: Int, modulus: Int): Int {
  let remainder = match of % modulus {
    Ok(value) => value,
    Err(_) => panic("bytes unsigned modulus invariant"),
  }
  return if (remainder < 0) {
    produce exactAdd(left: remainder, right: modulus)
  } else {
    produce remainder
  }
}

function byteAt(value: Int, divisor: Int): Int {
  let divided = match value / divisor {
    Ok(found) => found,
    Err(_) => panic("bytes divisor invariant"),
  }
  return match divided % 256 {
    Ok(found) => found,
    Err(_) => panic("bytes byte modulus invariant"),
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("bytes integer addition invariant"),
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("bytes integer subtraction invariant"),
  }
}

function exactMul(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("bytes integer multiplication invariant"),
  }
}
