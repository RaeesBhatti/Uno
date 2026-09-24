// posix:io — stdout / stderr text I/O (POSIX target).
// Trust surface: declared raw POSIX calls with compiler-generated exact C
// adapters. Buffer ownership and bounded I/O policy remain in Uno.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "uno:list" as list
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import {
  type HostSignedSize,
  type HostSize,
} from "posix:host_memory"

/// Proof that a line was written to a stream.
export type Printed = | Printed

/// Proof that bytes were written (no trailing newline required).
export type Written = | Written

/// Failure reading stdin (or other host I/O).
export type IoError = IoError(message: String)

type HeaderValue =
  | NotContentLength
  | ContentLength(value: Int)
  | InvalidContentLength

type HeaderNameMatch = HeaderNameMatches | HeaderNameDiffers
type =InputBuffer = InputBuffer(
  storage: =Storage,
  reservation: =Reservation,
  capacity: Int,
)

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
    length: HostSize,
  ): StorageObservation
}

extern "<stdio.h>" for posix {
  type "FILE *" as InputStream
  type "int" as HostInt(value: Int)
  constant "EOF" as hostEndOfFile: HostInt
  variable "stdin" as hostStdin: InputStream
  function "fgetc" as hostReadByte(stream: InputStream): HostInt
  function "fread" as hostRead(
    destination: *Storage,
    size: HostSize,
    count: HostSize,
    stream: InputStream,
  ): HostSize
  function "ferror" as hostReadError(stream: InputStream): HostInt
}

// The host boundary is just the POSIX call. Buffer traversal, short-write
// handling, and error construction remain ordinary Uno.
extern "<unistd.h>" for posix {
  type "int" as Descriptor
  constant "STDOUT_FILENO" as stdoutDescriptor: Descriptor
  constant "STDERR_FILENO" as stderrDescriptor: Descriptor
  function "write" as hostWrite(
    descriptor: Descriptor,
    contents: *Bytes,
    length: HostSize,
  ): HostSignedSize
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: Int
  constant "EINTR" as errnoInterrupted: Int
}

/// Write `message` plus a newline to stdout.
export function print(message: String): Printed {
  return match writeAll(
    descriptor: stdoutDescriptor,
    contents: bytes.fromUtf8(of: message + "\n"),
  ) {
    Ok(_) => Printed,
    Err(error) => panic("io.print: " + error.message),
  }
}

/// Write `message` plus a newline to stderr.
export function eprint(message: String): Printed {
  return match writeAll(
    descriptor: stderrDescriptor,
    contents: bytes.fromUtf8(of: message + "\n"),
  ) {
    Ok(_) => Printed,
    Err(error) => panic("io.eprint: " + error.message),
  }
}

/// Write `message` to stdout without a trailing newline.
export function write(message: String): Result<Written, IoError> {
  return writeAll(
    descriptor: stdoutDescriptor,
    contents: bytes.fromUtf8(of: message),
  )
}

/// Write `message` to stderr without a trailing newline.
export function ewrite(message: String): Result<Written, IoError> {
  return writeAll(
    descriptor: stderrDescriptor,
    contents: bytes.fromUtf8(of: message),
  )
}

/// Read stdin through EOF with an explicit 0…64 MiB memory bound.
export function readStdin(maximumBytes: Int): Result<String, IoError> {
  if (maximumBytes < 0 || maximumBytes > 67108864) {
    return Err(ioError(
      message: "readStdin maximumBytes must be between 0 and 67108864",
    ))
  }
  return readStdinChunks(
    remaining: maximumBytes,
    reversedChunks: [],
  )
}

/// Read one LSP framed message body (`Content-Length` headers + body).
/// Returns `Err` on EOF or framing error. Pass `0` for `unused`.
export function readLspMessage(unused: Int): Result<String, IoError> {
  if (unused != 0) {
    return Err(ioError(message: "readLspMessage unused must be 0"))
  }
  return readLspHeader(
    reversedBytes: [],
    length: 0,
    previous1: -1,
    previous2: -1,
    previous3: -1,
  )
}

function readStdinChunks(
  remaining: Int,
  reversedChunks: List<Bytes>,
): Result<String, IoError> {
  let requested = if (remaining == 0) {
    produce 1
  } else if (remaining > 1048576) {
    produce 1048576
  } else {
    produce remaining
  }
  return match readHostChunk(maximumBytes: requested) {
    Err(error) => Err(error),
    Ok(None) => finishText(chunks: list.reverse(of: reversedChunks)),
    Ok(Some(chunk)) => if (remaining == 0) {
      produce Err(ioError(message: "stdin exceeds maximumBytes"))
    } else {
      let count = bytes.length(of: chunk)
      produce readStdinChunks(
        remaining: exactSub(left: remaining, right: count),
        reversedChunks: list.prepend(item: chunk, onto: reversedChunks),
      )
    },
  }
}

function readHostChunk(maximumBytes: Int): Result<Option<Bytes>, IoError> {
  let allocatedBytes = bufferAllocationSize(capacity: maximumBytes)
  let =reservation = managedStorage.reserve(bytes: allocatedBytes)
  let =storage = hostAllocate(capacity: HostSize(value: allocatedBytes))
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce Err(ioError(message: "out of memory reading stdin"))
    },
    PresentStorage(=present) => {
      let =buffer = InputBuffer(
        storage: present,
        reservation: reservation,
        capacity: maximumBytes,
      )
      let InputBuffer(=ownedStorage, =ownedReservation, capacity) = buffer
      let read = hostRead(
        destination: *ownedStorage,
        size: HostSize(value: 1),
        count: HostSize(value: capacity),
        stream: hostStdin,
      )
      let count = read.value
      if (count == 0) {
        hostRelease(storage: ownedStorage)
        managedStorage.release(reservation: ownedReservation)
        produce if (hostReadError(stream: hostStdin).value != 0) {
          produce Err(ioError(message: "stdin read failed"))
        } else {
          produce Ok(None)
        }
      } else {
        let contents = freezeInputBuffer(
          buffer: InputBuffer(
            storage: ownedStorage,
            reservation: ownedReservation,
            capacity: capacity,
          ),
          initializedBytes: count,
        )
        produce Ok(Some(contents))
      }
    },
  }
}

function bufferAllocationSize(capacity: Int): Int {
  return exactAdd(left: capacity, right: 1)
}

function freezeInputBuffer(
  buffer: =InputBuffer,
  initializedBytes: Int,
): Bytes {
  let InputBuffer(=storage, =reservation, capacity) = buffer
  if (initializedBytes < 0 || initializedBytes > capacity) {
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return panic("stdin initialized bytes exceed buffer capacity")
  }
  hostFill(
    destination: *storage atBytes initializedBytes,
    value: FillByte(value: 0),
    length: HostSize(value: 1),
  )
  return bytes.adoptStorage(
    storage: storage,
    initializedBytes: initializedBytes,
    reservation: reservation,
  )
}

function finishText(chunks: List<Bytes>): Result<String, IoError> {
  return match bytes.toUtf8(of: bytes.concatAll(chunks: chunks)) {
    Some(text) => Ok(text),
    None => Err(ioError(message: "stdin is not valid UTF-8")),
  }
}

function readLspHeader(
  reversedBytes: List<Int>,
  length: Int,
  previous1: Int,
  previous2: Int,
  previous3: Int,
): Result<String, IoError> {
  let next = hostReadByte(stream: hostStdin).value
  if (next == hostEndOfFile.value) {
    return Err(ioError(message: "EOF"))
  }
  let nextLength = exactAdd(left: length, right: 1)
  if (nextLength > 65536) {
    return Err(ioError(message: "LSP headers too large"))
  }
  let nextReversed = list.prepend(item: next, onto: reversedBytes)
  let complete = (previous1 == 10 && next == 10)
    || (previous3 == 13 && previous2 == 10 && previous1 == 13 && next == 10)
  if (complete) {
    let header = bytes.fromIntList(of: list.reverse(of: nextReversed))
    return match contentLength(header: header) {
      Err(error) => Err(error),
      Ok(length) => readLspBody(
        remaining: length,
        reversedChunks: [],
      ),
    }
  }
  return readLspHeader(
    reversedBytes: nextReversed,
    length: nextLength,
    previous1: next,
    previous2: previous1,
    previous3: previous2,
  )
}

function contentLength(header: Bytes): Result<Int, IoError> {
  return findContentLength(
    header: header,
    at: 0,
    length: bytes.length(of: header),
    found: None,
  )
}

function findContentLength(
  header: Bytes,
  at: Int,
  length: Int,
  found: Option<Int>,
): Result<Int, IoError> {
  if (at >= length) {
    return match found {
      Some(value) => Ok(value),
      None => Err(ioError(message: "missing Content-Length")),
    }
  }
  let end = lineEnd(header: header, at: at, length: length)
  let contentEnd = if (end > at && byteAt(header: header, at: exactSub(
    left: end,
    right: 1,
  )) == 13) {
    produce exactSub(left: end, right: 1)
  } else {
    produce end
  }
  let parsed = parseHeaderLine(header: header, from: at, to: contentEnd)
  let next = if (end < length) { produce exactAdd(left: end, right: 1) } else { produce end }
  return match parsed {
    NotContentLength => findContentLength(
      header: header,
      at: next,
      length: length,
      found: found,
    ),
    InvalidContentLength => Err(ioError(message: "invalid Content-Length")),
    ContentLength(value) => match found {
      Some(_) => Err(ioError(message: "duplicate Content-Length")),
      None => findContentLength(
        header: header,
        at: next,
        length: length,
        found: Some(value),
      ),
    },
  }
}

function lineEnd(header: Bytes, at: Int, length: Int): Int {
  if (at >= length || byteAt(header: header, at: at) == 10) {
    return at
  }
  return lineEnd(
    header: header,
    at: exactAdd(left: at, right: 1),
    length: length,
  )
}

function parseHeaderLine(header: Bytes, from: Int, to: Int): HeaderValue {
  let name = [99, 111, 110, 116, 101, 110, 116, 45, 108, 101, 110, 103, 116, 104, 58]
  return match matchesAsciiLower(
    header: header,
    at: from,
    to: to,
    expected: name,
  ) {
    HeaderNameDiffers => NotContentLength,
    HeaderNameMatches => {
    let valueStart = skipHeaderSpaces(
      header: header,
      at: exactAdd(left: from, right: 15),
      to: to,
    )
    produce parseLengthDigits(
      header: header,
      at: valueStart,
      to: to,
      value: 0,
      foundDigit: false,
    )
    },
  }
}

function matchesAsciiLower(
  header: Bytes,
  at: Int,
  to: Int,
  expected: List<Int>,
): HeaderNameMatch {
  return match expected {
    [] => HeaderNameMatches,
    [byte, ...rest] => if (at >= to) {
      produce HeaderNameDiffers
    } else {
      let actual = byteAt(header: header, at: at)
      let lower = if (actual >= 65 && actual <= 90) {
        produce exactAdd(left: actual, right: 32)
      } else {
        produce actual
      }
      produce if (lower != byte) {
        produce HeaderNameDiffers
      } else {
        produce matchesAsciiLower(
          header: header,
          at: exactAdd(left: at, right: 1),
          to: to,
          expected: rest,
        )
      }
    },
  }
}

function skipHeaderSpaces(header: Bytes, at: Int, to: Int): Int {
  if (at >= to) {
    return at
  }
  let byte = byteAt(header: header, at: at)
  return if (byte == 32 || byte == 9) {
    produce skipHeaderSpaces(
      header: header,
      at: exactAdd(left: at, right: 1),
      to: to,
    )
  } else {
    produce at
  }
}

function parseLengthDigits(
  header: Bytes,
  at: Int,
  to: Int,
  value: Int,
  foundDigit: Bool,
): HeaderValue {
  if (at >= to) {
    return if (foundDigit) { produce ContentLength(value: value) } else { produce InvalidContentLength }
  }
  let byte = byteAt(header: header, at: at)
  if (byte >= 48 && byte <= 57) {
    let digit = exactSub(left: byte, right: 48)
    let next = exactAdd(left: exactMul(left: value, right: 10), right: digit)
    if (next > 67108864) {
      return InvalidContentLength
    }
    return parseLengthDigits(
      header: header,
      at: exactAdd(left: at, right: 1),
      to: to,
      value: next,
      foundDigit: true,
    )
  }
  return if ((byte == 32 || byte == 9) && foundDigit) {
    produce if (skipHeaderSpaces(header: header, at: at, to: to) == to) {
      produce ContentLength(value: value)
    } else {
      produce InvalidContentLength
    }
  } else {
    produce InvalidContentLength
  }
}

function readLspBody(
  remaining: Int,
  reversedChunks: List<Bytes>,
): Result<String, IoError> {
  if (remaining == 0) {
    return finishText(chunks: list.reverse(of: reversedChunks))
  }
  let requested = if (remaining > 1048576) { produce 1048576 } else { produce remaining }
  return match readHostChunk(maximumBytes: requested) {
    Err(error) => Err(error),
    Ok(None) => Err(ioError(message: "EOF mid-body")),
    Ok(Some(chunk)) => readLspBody(
      remaining: exactSub(left: remaining, right: bytes.length(of: chunk)),
      reversedChunks: list.prepend(item: chunk, onto: reversedChunks),
    ),
  }
}

function byteAt(header: Bytes, at: Int): Int {
  return match bytes.readU8(of: header, at: at) {
    Ok(byte) => byte,
    Err(_) => panic("io header byte invariant"),
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("io integer addition invariant"),
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("io integer subtraction invariant"),
  }
}

function exactMul(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("io integer multiplication invariant"),
  }
}

function ioError(message: String): IoError {
  return IoError(message: message)
}

function writeAll(
  descriptor: Descriptor,
  contents: Bytes,
): Result<Written, IoError> {
  let length = bytes.length(of: contents)
  if (length == 0) {
    return Ok(Written)
  }
  let result = hostWrite(
    descriptor: descriptor,
    contents: *contents,
    length: HostSize(value: length),
  )
  let code = hostErrno
  let written = result.value
  return if (written < 0) {
    produce if (code == errnoInterrupted) {
      produce writeAll(descriptor: descriptor, contents: contents)
    } else {
      produce Err(IoError(message: "write failed with errno " + int.toString(of: code)))
    }
  } else if (written <= 0 || written > length) {
      produce Err(IoError(message: "write returned an invalid byte count"))
  } else if (written == length) {
    produce Ok(Written)
  } else {
    produce writeAll(
      descriptor: descriptor,
      contents: bytes.slice(of: contents, from: written, to: length),
    )
  }
}
