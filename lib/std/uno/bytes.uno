// uno:bytes — byte buffers.

import { type OutOfRange, OutOfRange } from "uno:core"
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  ReservedStorage,
} from "uno:ffi/storage"

/// Contiguous byte sequence (JS `Uint8Array` at the host).
export type Bytes = Bytes

extern "<string.h>" for posix {
  type "int" as CInt(value: Int)
  type "size_t" as FillSize(value: Int)
  function "memset" as hostFill(
    destination: *Storage,
    value: CInt,
    count: FillSize,
  ): void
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
  function indexOf as rawIndexOf(in: Bytes, needle: Bytes, from: Int): Option<Int>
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
  return rawIndexOf(in: in, needle: needle, from: from)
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

/// One byte per value. A value outside 0–255 is `OutOfRange`.
export function fromIntList(of: List<Int>): Result<Bytes, OutOfRange> {
  try requireBytes(values: of)
  return Ok(u8List(of: of))
}

/// Take over `storage` as `Bytes` without copying. This is the low-level end of
/// `uno:ffi/storage`, for code that manages host memory itself. The caller must
/// pass the reservation made for this very allocation and of exactly its size, an
/// `initializedBytes` less than that size, and storage whose first
/// `initializedBytes` bytes are written and followed by a 0 byte.
///
/// The runtime stops the program when `storage` is NULL, when `initializedBytes`
/// is not from 0 to one less than the reserved size, or when the byte after them
/// is not 0. Only the web build also compares the size of `storage` with the
/// reservation. A native build cannot ask `malloc` for that size, so there a
/// reservation that belongs to other storage goes unnoticed: the heap budget is
/// then wrong, and the check for the 0 byte can read past a smaller allocation.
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

/// One byte: `of` modulo 256.
export function u8(of: Int): Bytes {
  return u8List(of: [of])
}

/// One byte per value, each modulo 256 as in `u8`.
export function u8List(of: List<Int>): Bytes {
  let count = match list.length(of: of) {
    Ok(value) => value,
    Err(_) => 0,
  }
  if (count == 0) {
    return empty
  }
  let allocated = exactAdd(left: count, right: 1)
  let ReservedStorage(=storage, =reservation) = managedStorage.allocateClamped(bytes: allocated)
  let =written = writeBytes(values: of, storage: storage, at: 0, count: count)
  hostFill(destination: *written atBytes count, value: CInt(value: 0), count: FillSize(value: 1))
  return adoptStorage(storage: written, initializedBytes: count, reservation: reservation)
}

export function i32Be(of: Int): Bytes {
  let value = unsigned(of: of, modulus: 4294967296)
  return u8List(of: [
    byteAt(value: value, divisor: 16777216),
    byteAt(value: value, divisor: 65536),
    byteAt(value: value, divisor: 256),
    byteAt(value: value, divisor: 1),
  ])
}

export function i16Be(of: Int): Bytes {
  let value = unsigned(of: of, modulus: 65536)
  return u8List(of: [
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

function requireBytes(values: List<Int>): Result<void, OutOfRange> {
  return match values {
    [] => Ok(void),
    [value, ...rest] => if (value < 0 || value > 255) {
      produce Err(OutOfRange)
    } else {
      produce requireBytes(values: rest)
    },
  }
}

/// Write at most `count` values from offset `at`, so a write never leaves the storage.
function writeBytes(values: List<Int>, storage: =Storage, at: Int, count: Int): =Storage {
  return match values {
    [value, ...rest] if at < count => {
      hostFill(
        destination: *storage atBytes at,
        value: CInt(value: unsigned(of: value, modulus: 256)),
        count: FillSize(value: 1),
      )
      produce writeBytes(values: rest, storage: storage, at: exactAdd(left: at, right: 1), count: count)
    },
    _ => storage,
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
    Err(_) => 0,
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
    Err(_) => of,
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
    Err(_) => value,
  }
  return match divided % 256 {
    Ok(found) => found,
    Err(_) => divided,
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function exactMul(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => left,
  }
}
