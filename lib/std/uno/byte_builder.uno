// uno:byte_builder — bounded linear binary builder with O(N) chunked assembly.
// Pure Uno implementation producing identical results on POSIX and Web.

import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:list" as list
import "uno:string" as string
import { type U64 } from "uno:u64"
import "uno:u64" as u64
import { type I64 } from "uno:i64"
import "uno:i64" as i64

/// Maximum permitted byte builder capacity (64 MiB).
export let maxCapacityBytes: Int = 67108864

let flushThreshold: Int = 256

/// Structured failure from `byte_builder` creation or append operations.
export type ByteBuilderError =
  | InvalidCapacity
  | LimitExceeded
  | ValueOutOfRange

/// Linear bounded binary builder. Must be consumed by `finish` or `discard`.
export type =ByteBuilder = ByteBuilder(
  private pending: List<Int>,
  private pendingLength: Int,
  private chunks: List<Bytes>,
  private chunkCount: Int,
  private blocks: List<Bytes>,
  private blockCount: Int,
  private superBlocks: List<Bytes>,
  private totalLength: Int,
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

export function create(
  maximumBytes: Int,
): Result<=ByteBuilder, ByteBuilderError> {
  if (maximumBytes < 0 || maximumBytes > maxCapacityBytes) {
    return Err(InvalidCapacity)
  }
  return Ok(ByteBuilder(
    pending: [],
    pendingLength: 0,
    chunks: [],
    chunkCount: 0,
    blocks: [],
    blockCount: 0,
    superBlocks: [],
    totalLength: 0,
    maximumBytes: maximumBytes,
  ))
}

export function appendBytes(
  builder: =ByteBuilder,
  data: Bytes,
): =ByteBuilderStep {
  let ByteBuilder(
    pending,
    pendingLength,
    chunks,
    chunkCount,
    blocks,
    blockCount,
    superBlocks,
    totalLength,
    maximumBytes,
  ) = builder
  let addLen = bytes.length(of: data)
  if (addLen == 0) {
    return Appended(builder: ByteBuilder(
      pending: pending,
      pendingLength: pendingLength,
      chunks: chunks,
      chunkCount: chunkCount,
      blocks: blocks,
      blockCount: blockCount,
      superBlocks: superBlocks,
      totalLength: totalLength,
      maximumBytes: maximumBytes,
    ))
  }
  let remaining = exactSub(left: maximumBytes, right: totalLength)
  if (addLen > remaining) {
    return BuilderFailed(
      builder: ByteBuilder(
        pending: pending,
        pendingLength: pendingLength,
        chunks: chunks,
        chunkCount: chunkCount,
        blocks: blocks,
        blockCount: blockCount,
        superBlocks: superBlocks,
        totalLength: totalLength,
        maximumBytes: maximumBytes,
      ),
      error: LimitExceeded,
    )
  }
  let =flushed = flushPending(builder: ByteBuilder(
    pending: pending,
    pendingLength: pendingLength,
    chunks: chunks,
    chunkCount: chunkCount,
    blocks: blocks,
    blockCount: blockCount,
    superBlocks: superBlocks,
    totalLength: totalLength,
    maximumBytes: maximumBytes,
  ))
  let =pushed = pushChunk(
    builder: flushed,
    chunk: data,
    addedLength: addLen,
  )
  return Appended(builder: pushed)
}

export function appendU8(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 255) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendSmallList(builder: builder, octets: [value], count: 1)
}

export function appendU16Be(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 65535) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendSmallList(
    builder: builder,
    octets: [
      exactDiv(left: value, right: 256),
      exactRem(left: value, right: 256),
    ],
    count: 2,
  )
}

export function appendU16Le(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 65535) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendSmallList(
    builder: builder,
    octets: [
      exactRem(left: value, right: 256),
      exactDiv(left: value, right: 256),
    ],
    count: 2,
  )
}

export function appendU32Be(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 4294967295) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendSmallList(
    builder: builder,
    octets: [
      byteAt(value: value, divisor: 16777216),
      byteAt(value: value, divisor: 65536),
      byteAt(value: value, divisor: 256),
      byteAt(value: value, divisor: 1),
    ],
    count: 4,
  )
}

export function appendU32Le(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < 0 || value > 4294967295) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  return appendSmallList(
    builder: builder,
    octets: [
      byteAt(value: value, divisor: 1),
      byteAt(value: value, divisor: 256),
      byteAt(value: value, divisor: 65536),
      byteAt(value: value, divisor: 16777216),
    ],
    count: 4,
  )
}

export function appendI32Be(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < -2147483648 || value > 2147483647) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  let unsignedValue = value < 0
    ? exactAdd(left: value, right: 4294967296)
    : value
  return appendU32Be(builder: builder, value: unsignedValue)
}

export function appendI32Le(
  builder: =ByteBuilder,
  value: Int,
): =ByteBuilderStep {
  if (value < -2147483648 || value > 2147483647) {
    return BuilderFailed(builder: builder, error: ValueOutOfRange)
  }
  let unsignedValue = value < 0
    ? exactAdd(left: value, right: 4294967296)
    : value
  return appendU32Le(builder: builder, value: unsignedValue)
}

export function appendU64Be(
  builder: =ByteBuilder,
  value: U64,
): =ByteBuilderStep {
  return appendBytes(builder: builder, data: u64.toBytesBe(of: value))
}

export function appendU64Le(
  builder: =ByteBuilder,
  value: U64,
): =ByteBuilderStep {
  return appendBytes(builder: builder, data: u64.toBytesLe(of: value))
}

export function appendI64Be(
  builder: =ByteBuilder,
  value: I64,
): =ByteBuilderStep {
  return appendBytes(builder: builder, data: i64.toBytesBe(of: value))
}

export function appendI64Le(
  builder: =ByteBuilder,
  value: I64,
): =ByteBuilderStep {
  return appendBytes(builder: builder, data: i64.toBytesLe(of: value))
}

export function appendUtf8(
  builder: =ByteBuilder,
  text: String,
): =ByteBuilderStep {
  let ByteBuilder(
    pending,
    pendingLength,
    chunks,
    chunkCount,
    blocks,
    blockCount,
    superBlocks,
    totalLength,
    maximumBytes,
  ) = builder
  let remaining = exactSub(left: maximumBytes, right: totalLength)
  let =rebuilt = ByteBuilder(
    pending: pending,
    pendingLength: pendingLength,
    chunks: chunks,
    chunkCount: chunkCount,
    blocks: blocks,
    blockCount: blockCount,
    superBlocks: superBlocks,
    totalLength: totalLength,
    maximumBytes: maximumBytes,
  )
  // Every Unicode scalar value encodes to at least 1 UTF-8 byte, so rejecting
  // when code-point count already exceeds `remaining` avoids allocating UTF-8
  // bytes for oversized inputs.
  if (string.length(of: text) > remaining) {
    return BuilderFailed(builder: rebuilt, error: LimitExceeded)
  }
  return appendBytes(builder: rebuilt, data: bytes.fromUtf8(of: text))
}

export function measure(builder: =ByteBuilder): =MeasuredByteBuilder {
  let ByteBuilder(
    pending,
    pendingLength,
    chunks,
    chunkCount,
    blocks,
    blockCount,
    superBlocks,
    totalLength,
    maximumBytes,
  ) = builder
  return MeasuredByteBuilder(
    builder: ByteBuilder(
      pending: pending,
      pendingLength: pendingLength,
      chunks: chunks,
      chunkCount: chunkCount,
      blocks: blocks,
      blockCount: blockCount,
      superBlocks: superBlocks,
      totalLength: totalLength,
      maximumBytes: maximumBytes,
    ),
    length: totalLength,
  )
}

export function finish(builder: =ByteBuilder): Bytes {
  let =flushed = flushPending(builder: builder)
  let ByteBuilder(
    _,
    _,
    chunks,
    chunkCount,
    blocks,
    blockCount,
    superBlocks,
    totalLength,
    _,
  ) = flushed
  if (totalLength == 0) {
    return bytes.empty
  }
  let allBlocks = if (chunkCount > 0) {
    let tailBlock = bytes.concatAll(chunks: list.reverse(of: chunks))
    produce list.prepend(item: tailBlock, onto: blocks)
  } else {
    produce blocks
  }
  let hasBlocks = blockCount > 0 || chunkCount > 0
  let allSuperBlocks = if (hasBlocks) {
    let tailSuper = bytes.concatAll(chunks: list.reverse(of: allBlocks))
    produce list.prepend(item: tailSuper, onto: superBlocks)
  } else {
    produce superBlocks
  }
  return bytes.concatAll(chunks: list.reverse(of: allSuperBlocks))
}

export function discard(builder: =ByteBuilder): void {
  let ByteBuilder(_, _, _, _, _, _, _, _, _) = builder
  return void
}

function appendSmallList(
  builder: =ByteBuilder,
  octets: List<Int>,
  count: Int,
): =ByteBuilderStep {
  let ByteBuilder(
    pending,
    pendingLength,
    chunks,
    chunkCount,
    blocks,
    blockCount,
    superBlocks,
    totalLength,
    maximumBytes,
  ) = builder
  let remaining = exactSub(left: maximumBytes, right: totalLength)
  if (count > remaining) {
    return BuilderFailed(
      builder: ByteBuilder(
        pending: pending,
        pendingLength: pendingLength,
        chunks: chunks,
        chunkCount: chunkCount,
        blocks: blocks,
        blockCount: blockCount,
        superBlocks: superBlocks,
        totalLength: totalLength,
        maximumBytes: maximumBytes,
      ),
      error: LimitExceeded,
    )
  }
  let nextPending = prependReversed(items: octets, onto: pending)
  let nextPendingLen = exactAdd(left: pendingLength, right: count)
  let nextTotal = exactAdd(left: totalLength, right: count)
  let =updated = ByteBuilder(
    pending: nextPending,
    pendingLength: nextPendingLen,
    chunks: chunks,
    chunkCount: chunkCount,
    blocks: blocks,
    blockCount: blockCount,
    superBlocks: superBlocks,
    totalLength: nextTotal,
    maximumBytes: maximumBytes,
  )
  if (nextPendingLen >= flushThreshold) {
    return Appended(builder: flushPending(builder: updated))
  }
  return Appended(builder: updated)
}

function flushPending(builder: =ByteBuilder): =ByteBuilder {
  let ByteBuilder(
    pending,
    pendingLength,
    chunks,
    chunkCount,
    blocks,
    blockCount,
    superBlocks,
    totalLength,
    maximumBytes,
  ) = builder
  if (pendingLength == 0) {
    return ByteBuilder(
      pending: pending,
      pendingLength: pendingLength,
      chunks: chunks,
      chunkCount: chunkCount,
      blocks: blocks,
      blockCount: blockCount,
      superBlocks: superBlocks,
      totalLength: totalLength,
      maximumBytes: maximumBytes,
    )
  }
  let chunk = bytes.fromIntList(of: list.reverse(of: pending))
  return pushChunk(
    builder: ByteBuilder(
      pending: [],
      pendingLength: 0,
      chunks: chunks,
      chunkCount: chunkCount,
      blocks: blocks,
      blockCount: blockCount,
      superBlocks: superBlocks,
      totalLength: totalLength,
      maximumBytes: maximumBytes,
    ),
    chunk: chunk,
    addedLength: 0,
  )
}

function pushChunk(
  builder: =ByteBuilder,
  chunk: Bytes,
  addedLength: Int,
): =ByteBuilder {
  let ByteBuilder(
    pending,
    pendingLength,
    chunks,
    chunkCount,
    blocks,
    blockCount,
    superBlocks,
    totalLength,
    maximumBytes,
  ) = builder
  let nextTotal = exactAdd(left: totalLength, right: addedLength)
  let nextChunks = list.prepend(item: chunk, onto: chunks)
  let nextChunkCount = exactAdd(left: chunkCount, right: 1)
  if (nextChunkCount < flushThreshold) {
    return ByteBuilder(
      pending: pending,
      pendingLength: pendingLength,
      chunks: nextChunks,
      chunkCount: nextChunkCount,
      blocks: blocks,
      blockCount: blockCount,
      superBlocks: superBlocks,
      totalLength: nextTotal,
      maximumBytes: maximumBytes,
    )
  }
  let mergedBlock = bytes.concatAll(chunks: list.reverse(of: nextChunks))
  let nextBlocks = list.prepend(item: mergedBlock, onto: blocks)
  let nextBlockCount = exactAdd(left: blockCount, right: 1)
  if (nextBlockCount < flushThreshold) {
    return ByteBuilder(
      pending: pending,
      pendingLength: pendingLength,
      chunks: [],
      chunkCount: 0,
      blocks: nextBlocks,
      blockCount: nextBlockCount,
      superBlocks: superBlocks,
      totalLength: nextTotal,
      maximumBytes: maximumBytes,
    )
  }
  let mergedSuper = bytes.concatAll(chunks: list.reverse(of: nextBlocks))
  let nextSuperBlocks = list.prepend(item: mergedSuper, onto: superBlocks)
  return ByteBuilder(
    pending: pending,
    pendingLength: pendingLength,
    chunks: [],
    chunkCount: 0,
    blocks: [],
    blockCount: 0,
    superBlocks: nextSuperBlocks,
    totalLength: nextTotal,
    maximumBytes: maximumBytes,
  )
}

function prependReversed(items: List<Int>, onto: List<Int>): List<Int> {
  return match items {
    [] => onto,
    [head, ...tail] => prependReversed(
      items: tail,
      onto: list.prepend(item: head, onto: onto),
    ),
  }
}

function byteAt(value: Int, divisor: Int): Int {
  return exactRem(left: exactDiv(left: value, right: divisor), right: 256)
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

function exactRem(left: Int, right: Int): Int {
  return match left % right {
    Ok(value) => value,
    Err(_) => panic("byte_builder integer remainder invariant"),
  }
}
