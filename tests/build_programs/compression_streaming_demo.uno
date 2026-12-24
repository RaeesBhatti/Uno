// Comprehensive verification of streaming & one-shot gzip, zlib, rawDeflate,
// zstd, and brotli codecs: roundtrips, chunk boundaries, zip-bomb protection,
// truncated/corrupted/trailing-garbage rejection, invalid levels, aborts, and
// optional Node node:zlib bidirectional interoperability.
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "uno:list" as list
import "uno:string" as string
import "posix:compress/brotli" as brotli
import {
  type =BrotliCompressor,
  type =BrotliDecompressor,
  type BrotliError,
  BrotliCompressedChunk,
  BrotliCompressFailed,
  BrotliDecompressedChunk,
  BrotliDecompressFailed,
} from "posix:compress/brotli"
import "posix:env" as env
import "posix:fs" as fs
import "posix:compress/gzip" as gzip
import {
  type =GzipCompressor,
  type =GzipDecompressor,
  type GzipError,
  type GzipLevel,
  type Format,
  Gzip,
  Zlib,
  RawDeflate,
  CompressedChunk,
  CompressFailed,
  DecompressedChunk,
  DecompressFailed,
} from "posix:compress/gzip"
import "posix:io" as io
import "posix:path" as path
import "posix:compress/zstd" as zstd
import {
  type =ZstdCompressor,
  type =ZstdDecompressor,
  type ZstdError,
  ZstdCompressedChunk,
  ZstdCompressFailed,
  ZstdDecompressedChunk,
  ZstdDecompressFailed,
} from "posix:compress/zstd"
import "uno:log"

type TestFailure = TestFailure(message: String)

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

function exactMod(left: Int, right: Int): Int {
  return match left % right {
    Ok(value) => value,
    Err(_) => left,
  }
}

function exactDiv(left: Int, right: Int): Int {
  return match left / right {
    Ok(value) => value,
    Err(_) => left,
  }
}

type Verdict =
  | Holds
  | Broken

function assertTrue(condition: Verdict, label: String): Result<void, TestFailure> {
  if (condition == Broken) {
    return Err(TestFailure(message: "ASSERTION FAILED: " + label))
  }
  return Ok(void)
}

function assertBytesEqualAt(left: Bytes, right: Bytes, at: Int, length: Int, label: String): Result<void, TestFailure> {
  if (at >= length) {
    return Ok(void)
  }
  let a = match bytes.readU8(of: left, at: at) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let b = match bytes.readU8(of: right, at: at) {
    Ok(v) => v,
    Err(_) => 0,
  }
  if (a != b) {
    let msg = "BYTES MISMATCH (" + label + ") at offset " + int.toString(of: at)
      + ": actual=" + int.toString(of: a) + " expected=" + int.toString(of: b)
    return Err(TestFailure(message: msg))
  }
  return assertBytesEqualAt(
    left: left,
    right: right,
    at: exactAdd(left: at, right: 1),
    length: length,
    label: label,
  )
}

function assertBytesEqual(actual: Bytes, expected: Bytes, label: String): Result<void, TestFailure> {
  let leftLen = bytes.length(of: actual)
  let rightLen = bytes.length(of: expected)
  if (leftLen != rightLen) {
    let msg = "BYTES MISMATCH (" + label + "): actual_len="
      + int.toString(of: leftLen)
      + " expected_len="
      + int.toString(of: rightLen)
    return Err(TestFailure(message: msg))
  }
  return assertBytesEqualAt(left: actual, right: expected, at: 0, length: leftLen, label: label)
}

function repeatBytes(unit: Bytes, totalBytes: Int): Bytes {
  return repeatDoubling(piece: unit, remaining: totalBytes, acc: [])
}

function repeatDoubling(piece: Bytes, remaining: Int, acc: List<Bytes>): Bytes {
  if (remaining <= 0) {
    return bytes.concatAll(chunks: list.reverse(of: acc))
  }
  let pieceLen = bytes.length(of: piece)
  if (pieceLen >= remaining) {
    let tail = bytes.slice(of: piece, from: 0, to: remaining)
    return bytes.concatAll(chunks: list.reverse(of: list.prepend(item: tail, onto: acc)))
  }
  let nextAcc = list.prepend(item: piece, onto: acc)
  let nextRem = exactSub(left: remaining, right: pieceLen)
  let doubled = bytes.concat(left: piece, right: piece)
  return repeatDoubling(piece: doubled, remaining: nextRem, acc: nextAcc)
}

function makeZeros(count: Int): Bytes {
  let block = bytes.u8List(of: [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ])
  return repeatBytes(unit: block, totalBytes: count)
}

function makePseudoRandomList(count: Int, seed: Int, acc: List<Int>): List<Int> {
  if (count <= 0) {
    return list.reverse(of: acc)
  }
  // LCG (mod 2^31 - 1) producing high-entropy incompressible bytes.
  let nextSeed = exactMod(
    left: exactAdd(left: exactMul(left: seed, right: 1103515245), right: 12345),
    right: 2147483647,
  )
  let byteVal = exactMod(left: exactDiv(left: nextSeed, right: 65536), right: 256)
  return makePseudoRandomList(
    count: exactSub(left: count, right: 1),
    seed: nextSeed,
    acc: list.prepend(item: byteVal, onto: acc),
  )
}

function makePseudoRandom(count: Int): Bytes {
  // Generate 4096-byte pseudo-random blocks and concat to reach `count` quickly.
  return makePseudoRandomChunks(remaining: count, seed: 133742, acc: [])
}

function makePseudoRandomChunks(remaining: Int, seed: Int, acc: List<Bytes>): Bytes {
  if (remaining <= 0) {
    return bytes.concatAll(chunks: list.reverse(of: acc))
  }
  let step = if (remaining > 4096) { produce 4096 } else { produce remaining }
  let chunk = bytes.u8List(of: makePseudoRandomList(count: step, seed: seed, acc: []))
  let nextSeed = exactMod(left: exactAdd(left: seed, right: 7919), right: 2147483647)
  return makePseudoRandomChunks(
    remaining: exactSub(left: remaining, right: step),
    seed: nextSeed,
    acc: list.prepend(item: chunk, onto: acc),
  )
}

function splitByPattern(
  data: Bytes,
  offset: Int,
  total: Int,
  sizes: List<Int>,
  cycle: List<Int>,
  acc: List<Bytes>,
): List<Bytes> {
  if (offset >= total) {
    return list.reverse(of: acc)
  }
  return match sizes {
    [] => splitByPattern(data: data, offset: offset, total: total, sizes: cycle, cycle: cycle, acc: acc),
    [size, ...rest] => {
      if (size == 0) {
        produce splitByPattern(
          data: data,
          offset: offset,
          total: total,
          sizes: rest,
          cycle: cycle,
          acc: list.prepend(item: bytes.empty, onto: acc),
        )
      } else {
        let rem = exactSub(left: total, right: offset)
        let take = if (size > rem) { produce rem } else { produce size }
        let nextOffset = exactAdd(left: offset, right: take)
        let piece = bytes.slice(of: data, from: offset, to: nextOffset)
        produce splitByPattern(
          data: data,
          offset: nextOffset,
          total: total,
          sizes: rest,
          cycle: cycle,
          acc: list.prepend(item: piece, onto: acc),
        )
      }
    },
  }
}

function chunkBytes(data: Bytes, pattern: List<Int>): List<Bytes> {
  let total = bytes.length(of: data)
  if (total == 0) {
    return [bytes.empty]
  }
  return splitByPattern(data: data, offset: 0, total: total, sizes: pattern, cycle: pattern, acc: [])
}

function flipByte(data: Bytes, at: Int): Bytes {
  let len = bytes.length(of: data)
  let orig = match bytes.readU8(of: data, at: at) {
    Ok(v) => v,
    Err(_) => 0,
  }
  let flipped = exactMod(left: exactAdd(left: orig, right: 85), right: 256)
  let prefix = bytes.slice(of: data, from: 0, to: at)
  let suffix = bytes.slice(of: data, from: exactAdd(left: at, right: 1), to: len)
  return bytes.concatAll(chunks: [prefix, bytes.u8(of: flipped), suffix])
}

// --- Streaming helpers for Gzip/Zlib/RawDeflate ---

function streamGzipCompressLoop(
  compressor: =GzipCompressor,
  chunks: List<Bytes>,
  acc: List<Bytes>,
): Result<Bytes, GzipError> {
  return match chunks {
    [] => match gzip.finishCompress(compressor: compressor) {
      Err(error) => Err(error),
      Ok(tail) => Ok(bytes.concatAll(chunks: list.reverse(of: list.prepend(item: tail, onto: acc)))),
    },
    [chunk, ...rest] => match gzip.pushCompress(compressor: compressor, chunk: chunk) {
      CompressFailed(error) => Err(error),
      CompressedChunk(=next, out) => streamGzipCompressLoop(
        compressor: next,
        chunks: rest,
        acc: bytes.length(of: out) > 0 ? list.prepend(item: out, onto: acc) : acc,
      ),
    },
  }
}

function streamGzipCompress(
  data: Bytes,
  level: GzipLevel,
  format: Format,
  pattern: List<Int>,
): Result<Bytes, GzipError> {
  return match gzip.startCompressFormat(level: level, format: format) {
    Err(error) => Err(error),
    Ok(=comp) => streamGzipCompressLoop(
      compressor: comp,
      chunks: chunkBytes(data: data, pattern: pattern),
      acc: [],
    ),
  }
}

function streamGzipDecompressLoopClean(
  decompressor: =GzipDecompressor,
  chunks: List<Bytes>,
  acc: List<Bytes>,
): Result<Bytes, GzipError> {
  return match chunks {
    [] => match gzip.finishDecompress(decompressor: decompressor) {
      Err(error) => Err(error),
      Ok(tail) => Ok(bytes.concatAll(chunks: list.reverse(of: list.prepend(item: tail, onto: acc)))),
    },
    [chunk, ...rest] => match gzip.pushDecompress(decompressor: decompressor, chunk: chunk) {
      DecompressFailed(error) => Err(error),
      DecompressedChunk(=next, out) => streamGzipDecompressLoopClean(
        decompressor: next,
        chunks: rest,
        acc: bytes.length(of: out) > 0 ? list.prepend(item: out, onto: acc) : acc,
      ),
    },
  }
}

function streamGzipDecompress(
  data: Bytes,
  format: Format,
  maxBytes: Int,
  pattern: List<Int>,
): Result<Bytes, GzipError> {
  return match gzip.startDecompressFormat(format: format, maximumOutputBytes: maxBytes) {
    Err(error) => Err(error),
    Ok(=decomp) => streamGzipDecompressLoopClean(
      decompressor: decomp,
      chunks: chunkBytes(data: data, pattern: pattern),
      acc: [],
    ),
  }
}

// --- Streaming helpers for Zstd ---

function streamZstdCompressLoop(
  compressor: =ZstdCompressor,
  chunks: List<Bytes>,
  acc: List<Bytes>,
): Result<Bytes, ZstdError> {
  return match chunks {
    [] => match zstd.finishCompress(compressor: compressor) {
      Err(error) => Err(error),
      Ok(tail) => Ok(bytes.concatAll(chunks: list.reverse(of: list.prepend(item: tail, onto: acc)))),
    },
    [chunk, ...rest] => match zstd.pushCompress(compressor: compressor, chunk: chunk) {
      ZstdCompressFailed(error) => Err(error),
      ZstdCompressedChunk(=next, out) => streamZstdCompressLoop(
        compressor: next,
        chunks: rest,
        acc: bytes.length(of: out) > 0 ? list.prepend(item: out, onto: acc) : acc,
      ),
    },
  }
}

function streamZstdCompress(data: Bytes, level: Int, pattern: List<Int>): Result<Bytes, ZstdError> {
  return match zstd.startCompress(level: level) {
    Err(error) => Err(error),
    Ok(=comp) => streamZstdCompressLoop(
      compressor: comp,
      chunks: chunkBytes(data: data, pattern: pattern),
      acc: [],
    ),
  }
}

function streamZstdDecompressLoop(
  decompressor: =ZstdDecompressor,
  chunks: List<Bytes>,
  acc: List<Bytes>,
): Result<Bytes, ZstdError> {
  return match chunks {
    [] => match zstd.finishDecompress(decompressor: decompressor) {
      Err(error) => Err(error),
      Ok(tail) => Ok(bytes.concatAll(chunks: list.reverse(of: list.prepend(item: tail, onto: acc)))),
    },
    [chunk, ...rest] => match zstd.pushDecompress(decompressor: decompressor, chunk: chunk) {
      ZstdDecompressFailed(error) => Err(error),
      ZstdDecompressedChunk(=next, out) => streamZstdDecompressLoop(
        decompressor: next,
        chunks: rest,
        acc: bytes.length(of: out) > 0 ? list.prepend(item: out, onto: acc) : acc,
      ),
    },
  }
}

function streamZstdDecompress(data: Bytes, maxBytes: Int, pattern: List<Int>): Result<Bytes, ZstdError> {
  return match zstd.startDecompress(maximumOutputBytes: maxBytes) {
    Err(error) => Err(error),
    Ok(=decomp) => streamZstdDecompressLoop(
      decompressor: decomp,
      chunks: chunkBytes(data: data, pattern: pattern),
      acc: [],
    ),
  }
}

// --- Streaming helpers for Brotli ---

function streamBrotliCompressLoop(
  compressor: =BrotliCompressor,
  chunks: List<Bytes>,
  acc: List<Bytes>,
): Result<Bytes, BrotliError> {
  return match chunks {
    [] => match brotli.finishCompress(compressor: compressor) {
      Err(error) => Err(error),
      Ok(tail) => Ok(bytes.concatAll(chunks: list.reverse(of: list.prepend(item: tail, onto: acc)))),
    },
    [chunk, ...rest] => match brotli.pushCompress(compressor: compressor, chunk: chunk) {
      BrotliCompressFailed(error) => Err(error),
      BrotliCompressedChunk(=next, out) => streamBrotliCompressLoop(
        compressor: next,
        chunks: rest,
        acc: bytes.length(of: out) > 0 ? list.prepend(item: out, onto: acc) : acc,
      ),
    },
  }
}

function streamBrotliCompress(data: Bytes, quality: Int, pattern: List<Int>): Result<Bytes, BrotliError> {
  return match brotli.startCompress(quality: quality) {
    Err(error) => Err(error),
    Ok(=comp) => streamBrotliCompressLoop(
      compressor: comp,
      chunks: chunkBytes(data: data, pattern: pattern),
      acc: [],
    ),
  }
}

function streamBrotliDecompressLoop(
  decompressor: =BrotliDecompressor,
  chunks: List<Bytes>,
  acc: List<Bytes>,
): Result<Bytes, BrotliError> {
  return match chunks {
    [] => match brotli.finishDecompress(decompressor: decompressor) {
      Err(error) => Err(error),
      Ok(tail) => Ok(bytes.concatAll(chunks: list.reverse(of: list.prepend(item: tail, onto: acc)))),
    },
    [chunk, ...rest] => match brotli.pushDecompress(decompressor: decompressor, chunk: chunk) {
      BrotliDecompressFailed(error) => Err(error),
      BrotliDecompressedChunk(=next, out) => streamBrotliDecompressLoop(
        decompressor: next,
        chunks: rest,
        acc: bytes.length(of: out) > 0 ? list.prepend(item: out, onto: acc) : acc,
      ),
    },
  }
}

function streamBrotliDecompress(data: Bytes, maxBytes: Int, pattern: List<Int>): Result<Bytes, BrotliError> {
  return match brotli.startDecompress(maximumOutputBytes: maxBytes) {
    Err(error) => Err(error),
    Ok(=decomp) => streamBrotliDecompressLoop(
      decompressor: decomp,
      chunks: chunkBytes(data: data, pattern: pattern),
      acc: [],
    ),
  }
}

// --- Test Suites ---

function testGzipFormatSuite(
  name: String,
  format: Format,
  level: GzipLevel,
  emptyData: Bytes,
  smallData: Bytes,
  randomData: Bytes,
  largeHtml: Bytes,
  bombZeros: Bytes,
): Result<void, TestFailure> {
  // 1. One-shot roundtrips
  let cEmpty = match gzip.compressWithFormat(bytes: emptyData, level: level, format: format) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " compress empty failed: " + e.message)),
  }
  let dEmpty = match gzip.decompressWithFormat(bytes: cEmpty, format: format, maximumOutputBytes: 0) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " decompress empty (bound=0) failed: " + e.message)),
  }
  try assertBytesEqual(actual: dEmpty, expected: emptyData, label: name + " empty")

  let cSmall = match gzip.compressWithFormat(bytes: smallData, level: level, format: format) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " compress small failed: " + e.message)),
  }
  let smallLen = bytes.length(of: smallData)
  let dSmallExact = match gzip.decompressWithFormat(bytes: cSmall, format: format, maximumOutputBytes: smallLen) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " decompress small exact bound failed: " + e.message)),
  }
  try assertBytesEqual(actual: dSmallExact, expected: smallData, label: name + " small exact")

  // Bound 1 byte too small MUST fail
  let smallTooTight = match gzip.decompressWithFormat(
    bytes: cSmall,
    format: format,
    maximumOutputBytes: exactSub(left: smallLen, right: 1),
  ) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: smallTooTight ? Holds : Broken, label: name + " tight bound rejection")

  // Bound 0 on non-empty MUST fail
  let zeroOnNonEmpty = match gzip.decompressWithFormat(bytes: cSmall, format: format, maximumOutputBytes: 0) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: zeroOnNonEmpty ? Holds : Broken, label: name + " zero bound on non-empty")

  // Negative bound MUST fail
  let negBound = match gzip.decompressWithFormat(bytes: cSmall, format: format, maximumOutputBytes: -1) {
    Ok(_) => false,
    Err(_) => true,
  }
  try assertTrue(condition: negBound ? Holds : Broken, label: name + " negative bound")

  // 2. Streaming 1-byte chunks (both compress and decompress) + interleaved empty chunks
  let sSmallComp = match streamGzipCompress(data: smallData, level: level, format: format, pattern: [0, 1, 0, 1]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " stream compress 1-byte failed: " + e.message)),
  }
  let sSmallDecomp = match streamGzipDecompress(data: sSmallComp, format: format, maxBytes: smallLen, pattern: [0, 1]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " stream decompress 1-byte failed: " + e.message)),
  }
  try assertBytesEqual(actual: sSmallDecomp, expected: smallData, label: name + " 1-byte stream roundtrip")

  // 3. Incompressible random bytes (uneven chunks)
  let cRand = match streamGzipCompress(data: randomData, level: level, format: format, pattern: [1, 7, 0, 31, 513, 8191]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " stream compress random failed: " + e.message)),
  }
  let dRand = match streamGzipDecompress(
    data: cRand,
    format: format,
    maxBytes: bytes.length(of: randomData),
    pattern: [3, 19, 0, 257, 4093],
  ) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " stream decompress random failed: " + e.message)),
  }
  try assertBytesEqual(actual: dRand, expected: randomData, label: name + " random roundtrip")

  // 4. Highly compressible 1 MiB HTML (uneven chunks)
  let cHtml = match streamGzipCompress(data: largeHtml, level: level, format: format, pattern: [13, 4099, 65537, 0, 1021]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " stream compress 1 MiB HTML failed: " + e.message)),
  }
  try assertTrue(condition: bytes.length(of: cHtml) < 20000 ? Holds : Broken, label: name + " 1 MiB HTML compressed well")
  let dHtml = match streamGzipDecompress(
    data: cHtml,
    format: format,
    maxBytes: bytes.length(of: largeHtml),
    pattern: [5, 17, 129, 1024],
  ) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " stream decompress 1 MiB HTML failed: " + e.message)),
  }
  try assertBytesEqual(actual: dHtml, expected: largeHtml, label: name + " 1 MiB HTML roundtrip")

  // 5. Zip-bomb protection (2 MiB zeros -> bound 4096)
  let cBomb = match gzip.compressWithFormat(bytes: bombZeros, level: level, format: format) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: name + " compress bomb failed: " + e.message)),
  }
  let bombOneShot = match gzip.decompressWithFormat(bytes: cBomb, format: format, maximumOutputBytes: 4096) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: bombOneShot ? Holds : Broken, label: name + " one-shot zip bomb blocked")
  let bombStream = match streamGzipDecompress(data: cBomb, format: format, maxBytes: 4096, pattern: [7, 13, 64]) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: bombStream ? Holds : Broken, label: name + " streaming zip bomb blocked")

  // 6. Truncated stream, empty stream, corrupted stream, trailing garbage
  let emptyCompressedRejected = match gzip.decompressWithFormat(bytes: bytes.empty, format: format, maximumOutputBytes: 1024) {
    Ok(_) => false,
    Err(_) => true,
  }
  try assertTrue(condition: emptyCompressedRejected ? Holds : Broken, label: name + " empty input rejected")

  let truncated = bytes.slice(of: cSmall, from: 0, to: exactSub(left: bytes.length(of: cSmall), right: 1))
  let truncatedRejected = match gzip.decompressWithFormat(bytes: truncated, format: format, maximumOutputBytes: 1024) {
    Ok(_) => false,
    Err(_) => true,
  }
  try assertTrue(condition: truncatedRejected ? Holds : Broken, label: name + " truncated rejected")

  let corrupted = flipByte(data: cSmall, at: exactDiv(left: bytes.length(of: cSmall), right: 2))
  let corruptedRejected = match gzip.decompressWithFormat(bytes: corrupted, format: format, maximumOutputBytes: 1024) {
    Ok(_) => false,
    Err(_) => true,
  }
  try assertTrue(condition: corruptedRejected ? Holds : Broken, label: name + " corrupted rejected")

  let withTrailing = bytes.concat(left: cSmall, right: bytes.fromUtf8(of: "JUNK"))
  let trailingOneShot = match gzip.decompressWithFormat(bytes: withTrailing, format: format, maximumOutputBytes: 1024) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "trailing"),
  }
  try assertTrue(condition: trailingOneShot ? Holds : Broken, label: name + " trailing garbage same-chunk rejected")

  // Trailing garbage arriving in a separate pushDecompress call after valid stream end
  let trailingNextChunk = match gzip.startDecompressFormat(format: format, maximumOutputBytes: 1024) {
    Err(_) => false,
    Ok(=d0) => match gzip.pushDecompress(decompressor: d0, chunk: cSmall) {
      DecompressFailed(_) => false,
      DecompressedChunk(=d1, _) => match gzip.pushDecompress(decompressor: d1, chunk: bytes.empty) {
        DecompressFailed(_) => false,
        DecompressedChunk(=d2, _) => match gzip.pushDecompress(decompressor: d2, chunk: bytes.fromUtf8(of: "X")) {
          DecompressFailed(e) => string.contains(of: e.message, substring: "trailing"),
          DecompressedChunk(=d3, _) => {
            gzip.abortDecompress(decompressor: d3)
            produce false
          },
        },
      },
    },
  }
  try assertTrue(condition: trailingNextChunk ? Holds : Broken, label: name + " trailing garbage next-chunk rejected")

  // 7. Explicit abort paths (immediate and mid-stream)
  match gzip.startCompressFormat(level: level, format: format) {
    Ok(=c0) => gzip.abortCompress(compressor: c0),
    Err(e) => try Err(TestFailure(message: name + " startCompress for abort failed: " + e.message)),
  }
  match gzip.startCompressFormat(level: level, format: format) {
    Ok(=c0) => match gzip.pushCompress(compressor: c0, chunk: smallData) {
      CompressedChunk(=c1, _) => gzip.abortCompress(compressor: c1),
      CompressFailed(e) => try Err(TestFailure(message: name + " pushCompress for abort failed: " + e.message)),
    },
    Err(e) => try Err(TestFailure(message: name + " startCompress mid-stream abort failed: " + e.message)),
  }
  match gzip.startDecompressFormat(format: format, maximumOutputBytes: 1024) {
    Ok(=d0) => gzip.abortDecompress(decompressor: d0),
    Err(e) => try Err(TestFailure(message: name + " startDecompress for abort failed: " + e.message)),
  }
  match gzip.startDecompressFormat(format: format, maximumOutputBytes: 1024) {
    Ok(=d0) => match gzip.pushDecompress(decompressor: d0, chunk: truncated) {
      DecompressedChunk(=d1, _) => gzip.abortDecompress(decompressor: d1),
      DecompressFailed(e) => try Err(TestFailure(message: name + " pushDecompress for abort failed: " + e.message)),
    },
    Err(e) => try Err(TestFailure(message: name + " startDecompress mid-stream abort failed: " + e.message)),
  }
  return Ok(void)
}

function testZstdSuite(
  emptyData: Bytes,
  smallData: Bytes,
  randomData: Bytes,
  largeHtml: Bytes,
  bombZeros: Bytes,
): Result<void, TestFailure> {
  // Invalid levels
  let lowLevel = match zstd.compress(bytes: smallData, level: 0) { Ok(_) => false, Err(_) => true }
  let negLevel = match zstd.startCompress(level: -1) {
    Ok(=c) => { zstd.abortCompress(compressor: c) produce false },
    Err(_) => true,
  }
  let highLevel = match zstd.compress(bytes: smallData, level: 23) { Ok(_) => false, Err(_) => true }
  try assertTrue(condition: lowLevel && negLevel && highLevel ? Holds : Broken, label: "zstd invalid levels rejected")

  // Empty input
  let cEmpty = match zstd.compress(bytes: emptyData, level: 3) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd compress empty failed: " + e.message)),
  }
  let dEmpty = match zstd.decompress(bytes: cEmpty, maximumOutputBytes: 0) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd decompress empty failed: " + e.message)),
  }
  try assertBytesEqual(actual: dEmpty, expected: emptyData, label: "zstd empty")

  // Small payload + exact bound + tight bound + negative bound
  let cSmall = match zstd.compress(bytes: smallData, level: 3) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd compress small failed: " + e.message)),
  }
  let smallLen = bytes.length(of: smallData)
  let dSmall = match zstd.decompress(bytes: cSmall, maximumOutputBytes: smallLen) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd decompress small exact failed: " + e.message)),
  }
  try assertBytesEqual(actual: dSmall, expected: smallData, label: "zstd small exact")

  let tightRejected = match zstd.decompress(bytes: cSmall, maximumOutputBytes: exactSub(left: smallLen, right: 1)) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: tightRejected ? Holds : Broken, label: "zstd tight bound rejected")

  let zeroRejected = match zstd.decompress(bytes: cSmall, maximumOutputBytes: 0) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: zeroRejected ? Holds : Broken, label: "zstd zero bound on non-empty rejected")

  let negRejected = match zstd.decompress(bytes: cSmall, maximumOutputBytes: -1) {
    Ok(_) => false,
    Err(_) => true,
  }
  try assertTrue(condition: negRejected ? Holds : Broken, label: "zstd negative bound rejected")

  // 1-byte streaming roundtrip
  let sSmallComp = match streamZstdCompress(data: smallData, level: 5, pattern: [0, 1, 0, 1]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd stream compress 1-byte failed: " + e.message)),
  }
  let sSmallDecomp = match streamZstdDecompress(data: sSmallComp, maxBytes: smallLen, pattern: [0, 1]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd stream decompress 1-byte failed: " + e.message)),
  }
  try assertBytesEqual(actual: sSmallDecomp, expected: smallData, label: "zstd 1-byte stream roundtrip")

  // Incompressible random bytes
  let cRand = match streamZstdCompress(data: randomData, level: 1, pattern: [1, 7, 0, 31, 513, 8191]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd stream compress random failed: " + e.message)),
  }
  let dRand = match streamZstdDecompress(data: cRand, maxBytes: bytes.length(of: randomData), pattern: [3, 19, 0, 257, 4093]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd stream decompress random failed: " + e.message)),
  }
  try assertBytesEqual(actual: dRand, expected: randomData, label: "zstd random roundtrip")

  // 1 MiB HTML
  let cHtml = match streamZstdCompress(data: largeHtml, level: 3, pattern: [13, 4099, 65537, 0, 1021]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd stream compress 1 MiB HTML failed: " + e.message)),
  }
  try assertTrue(condition: bytes.length(of: cHtml) < 20000 ? Holds : Broken, label: "zstd 1 MiB HTML compressed well")
  let dHtml = match streamZstdDecompress(data: cHtml, maxBytes: bytes.length(of: largeHtml), pattern: [5, 17, 129, 1024]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd stream decompress 1 MiB HTML failed: " + e.message)),
  }
  try assertBytesEqual(actual: dHtml, expected: largeHtml, label: "zstd 1 MiB HTML roundtrip")

  // Zip bomb (2 MiB zeros, bound 4096)
  let cBomb = match zstd.compress(bytes: bombZeros, level: 3) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "zstd compress bomb failed: " + e.message)),
  }
  let bombOneShot = match zstd.decompress(bytes: cBomb, maximumOutputBytes: 4096) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: bombOneShot ? Holds : Broken, label: "zstd one-shot zip bomb blocked")
  let bombStream = match streamZstdDecompress(data: cBomb, maxBytes: 4096, pattern: [7, 13, 64]) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: bombStream ? Holds : Broken, label: "zstd streaming zip bomb blocked")

  // Empty, truncated, corrupted, trailing garbage
  let emptyRejected = match zstd.decompress(bytes: bytes.empty, maximumOutputBytes: 1024) { Ok(_) => false, Err(_) => true }
  try assertTrue(condition: emptyRejected ? Holds : Broken, label: "zstd empty stream rejected")

  let truncated = bytes.slice(of: cSmall, from: 0, to: exactSub(left: bytes.length(of: cSmall), right: 1))
  let truncatedRejected = match zstd.decompress(bytes: truncated, maximumOutputBytes: 1024) { Ok(_) => false, Err(_) => true }
  try assertTrue(condition: truncatedRejected ? Holds : Broken, label: "zstd truncated rejected")

  let corrupted = flipByte(data: cSmall, at: 0)
  let corruptedRejected = match zstd.decompress(bytes: corrupted, maximumOutputBytes: 1024) { Ok(_) => false, Err(_) => true }
  try assertTrue(condition: corruptedRejected ? Holds : Broken, label: "zstd corrupted rejected")

  // Skippable frames (RFC 8878 §3.1.2: 0x184D2A50..0x184D2A5F) must be rejected
  // cleanly whether standalone or prepended before a real zstd frame, one-shot or streaming.
  let skippableStandalone = bytes.u8List(of: [80, 42, 77, 24, 4, 0, 0, 0, 1, 2, 3, 4])
  let skippableHighMagic = bytes.u8List(of: [95, 42, 77, 24, 0, 0, 0, 0])
  let skippableWithReal = bytes.concat(left: skippableStandalone, right: cSmall)
  let skippableOneShot = match zstd.decompress(bytes: skippableStandalone, maximumOutputBytes: 1024) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "skippable"),
  }
  try assertTrue(condition: skippableOneShot ? Holds : Broken, label: "zstd standalone skippable frame rejected (one-shot)")
  let skippableStream = match streamZstdDecompress(data: skippableStandalone, maxBytes: 1024, pattern: [1]) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "skippable"),
  }
  try assertTrue(condition: skippableStream ? Holds : Broken, label: "zstd standalone skippable frame rejected (1-byte stream)")
  let skippableHighRejected = match zstd.decompress(bytes: skippableHighMagic, maximumOutputBytes: 1024) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "skippable"),
  }
  try assertTrue(condition: skippableHighRejected ? Holds : Broken, label: "zstd 0x184D2A5F skippable frame rejected")
  let skippablePlusRealOneShot = match zstd.decompress(bytes: skippableWithReal, maximumOutputBytes: 1024) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "skippable"),
  }
  try assertTrue(condition: skippablePlusRealOneShot ? Holds : Broken, label: "zstd skippable + real frame rejected (one-shot)")
  let skippablePlusRealStream = match streamZstdDecompress(data: skippableWithReal, maxBytes: 1024, pattern: [1, 3]) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "skippable"),
  }
  try assertTrue(condition: skippablePlusRealStream ? Holds : Broken, label: "zstd skippable + real frame rejected (streaming)")

  let trailing = bytes.concat(left: cSmall, right: bytes.fromUtf8(of: "JUNK"))
  let trailingRejected = match zstd.decompress(bytes: trailing, maximumOutputBytes: 1024) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "trailing"),
  }
  try assertTrue(condition: trailingRejected ? Holds : Broken, label: "zstd trailing same-chunk rejected")

  let trailingNextChunk = match zstd.startDecompress(maximumOutputBytes: 1024) {
    Err(_) => false,
    Ok(=d0) => match zstd.pushDecompress(decompressor: d0, chunk: cSmall) {
      ZstdDecompressFailed(_) => false,
      ZstdDecompressedChunk(=d1, _) => match zstd.pushDecompress(decompressor: d1, chunk: bytes.empty) {
        ZstdDecompressFailed(_) => false,
        ZstdDecompressedChunk(=d2, _) => match zstd.pushDecompress(decompressor: d2, chunk: bytes.fromUtf8(of: "X")) {
          ZstdDecompressFailed(e) => string.contains(of: e.message, substring: "trailing"),
          ZstdDecompressedChunk(=d3, _) => {
            zstd.abortDecompress(decompressor: d3)
            produce false
          },
        },
      },
    },
  }
  try assertTrue(condition: trailingNextChunk ? Holds : Broken, label: "zstd trailing next-chunk rejected")

  // Explicit abort paths
  match zstd.startCompress(level: 3) {
    Ok(=c0) => zstd.abortCompress(compressor: c0),
    Err(e) => try Err(TestFailure(message: "zstd startCompress abort failed: " + e.message)),
  }
  match zstd.startCompress(level: 3) {
    Ok(=c0) => match zstd.pushCompress(compressor: c0, chunk: smallData) {
      ZstdCompressedChunk(=c1, _) => zstd.abortCompress(compressor: c1),
      ZstdCompressFailed(e) => try Err(TestFailure(message: "zstd pushCompress abort failed: " + e.message)),
    },
    Err(e) => try Err(TestFailure(message: "zstd startCompress mid abort failed: " + e.message)),
  }
  match zstd.startDecompress(maximumOutputBytes: 1024) {
    Ok(=d0) => zstd.abortDecompress(decompressor: d0),
    Err(e) => try Err(TestFailure(message: "zstd startDecompress abort failed: " + e.message)),
  }
  match zstd.startDecompress(maximumOutputBytes: 1024) {
    Ok(=d0) => match zstd.pushDecompress(decompressor: d0, chunk: truncated) {
      ZstdDecompressedChunk(=d1, _) => zstd.abortDecompress(decompressor: d1),
      ZstdDecompressFailed(e) => try Err(TestFailure(message: "zstd pushDecompress abort failed: " + e.message)),
    },
    Err(e) => try Err(TestFailure(message: "zstd startDecompress mid abort failed: " + e.message)),
  }
  return Ok(void)
}

function testBrotliSuite(
  emptyData: Bytes,
  smallData: Bytes,
  randomData: Bytes,
  largeHtml: Bytes,
  bombZeros: Bytes,
): Result<void, TestFailure> {
  // Invalid qualities
  let negQuality = match brotli.compress(bytes: smallData, quality: -1) { Ok(_) => false, Err(_) => true }
  let highQuality = match brotli.startCompress(quality: 12) {
    Ok(=c) => { brotli.abortCompress(compressor: c) produce false },
    Err(_) => true,
  }
  try assertTrue(condition: negQuality && highQuality ? Holds : Broken, label: "brotli invalid quality rejected")

  // Empty input (quality 0 and quality 6)
  let cEmpty = match brotli.compress(bytes: emptyData, quality: 6) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli compress empty failed: " + e.message)),
  }
  let dEmpty = match brotli.decompress(bytes: cEmpty, maximumOutputBytes: 0) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli decompress empty failed: " + e.message)),
  }
  try assertBytesEqual(actual: dEmpty, expected: emptyData, label: "brotli empty")

  // Small payload + exact bound + tight bound + negative bound
  let cSmall = match brotli.compress(bytes: smallData, quality: 6) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli compress small failed: " + e.message)),
  }
  let smallLen = bytes.length(of: smallData)
  let dSmall = match brotli.decompress(bytes: cSmall, maximumOutputBytes: smallLen) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli decompress small exact failed: " + e.message)),
  }
  try assertBytesEqual(actual: dSmall, expected: smallData, label: "brotli small exact")

  let tightRejected = match brotli.decompress(bytes: cSmall, maximumOutputBytes: exactSub(left: smallLen, right: 1)) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: tightRejected ? Holds : Broken, label: "brotli tight bound rejected")

  let zeroRejected = match brotli.decompress(bytes: cSmall, maximumOutputBytes: 0) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: zeroRejected ? Holds : Broken, label: "brotli zero bound on non-empty rejected")

  let negRejected = match brotli.decompress(bytes: cSmall, maximumOutputBytes: -1) {
    Ok(_) => false,
    Err(_) => true,
  }
  try assertTrue(condition: negRejected ? Holds : Broken, label: "brotli negative bound rejected")

  // 1-byte streaming roundtrip
  let sSmallComp = match streamBrotliCompress(data: smallData, quality: 4, pattern: [0, 1, 0, 1]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli stream compress 1-byte failed: " + e.message)),
  }
  let sSmallDecomp = match streamBrotliDecompress(data: sSmallComp, maxBytes: smallLen, pattern: [0, 1]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli stream decompress 1-byte failed: " + e.message)),
  }
  try assertBytesEqual(actual: sSmallDecomp, expected: smallData, label: "brotli 1-byte stream roundtrip")

  // Incompressible random bytes
  let cRand = match streamBrotliCompress(data: randomData, quality: 1, pattern: [1, 7, 0, 31, 513, 8191]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli stream compress random failed: " + e.message)),
  }
  let dRand = match streamBrotliDecompress(data: cRand, maxBytes: bytes.length(of: randomData), pattern: [3, 19, 0, 257, 4093]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli stream decompress random failed: " + e.message)),
  }
  try assertBytesEqual(actual: dRand, expected: randomData, label: "brotli random roundtrip")

  // 1 MiB HTML
  let cHtml = match streamBrotliCompress(data: largeHtml, quality: 4, pattern: [13, 4099, 65537, 0, 1021]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli stream compress 1 MiB HTML failed: " + e.message)),
  }
  try assertTrue(condition: bytes.length(of: cHtml) < 20000 ? Holds : Broken, label: "brotli 1 MiB HTML compressed well")
  let dHtml = match streamBrotliDecompress(data: cHtml, maxBytes: bytes.length(of: largeHtml), pattern: [5, 17, 129, 1024]) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli stream decompress 1 MiB HTML failed: " + e.message)),
  }
  try assertBytesEqual(actual: dHtml, expected: largeHtml, label: "brotli 1 MiB HTML roundtrip")

  // Zip bomb (2 MiB zeros, bound 4096)
  let cBomb = match brotli.compress(bytes: bombZeros, quality: 4) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "brotli compress bomb failed: " + e.message)),
  }
  let bombOneShot = match brotli.decompress(bytes: cBomb, maximumOutputBytes: 4096) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: bombOneShot ? Holds : Broken, label: "brotli one-shot zip bomb blocked")
  let bombStream = match streamBrotliDecompress(data: cBomb, maxBytes: 4096, pattern: [7, 13, 64]) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "maximumOutputBytes"),
  }
  try assertTrue(condition: bombStream ? Holds : Broken, label: "brotli streaming zip bomb blocked")

  // Empty, truncated, corrupted, trailing garbage
  let emptyRejected = match brotli.decompress(bytes: bytes.empty, maximumOutputBytes: 1024) { Ok(_) => false, Err(_) => true }
  try assertTrue(condition: emptyRejected ? Holds : Broken, label: "brotli empty stream rejected")

  let truncated = bytes.slice(of: cSmall, from: 0, to: exactSub(left: bytes.length(of: cSmall), right: 1))
  let truncatedRejected = match brotli.decompress(bytes: truncated, maximumOutputBytes: 1024) { Ok(_) => false, Err(_) => true }
  try assertTrue(condition: truncatedRejected ? Holds : Broken, label: "brotli truncated rejected")

  let corrupted = flipByte(data: cSmall, at: 0)
  let corruptedRejected = match brotli.decompress(bytes: corrupted, maximumOutputBytes: 1024) { Ok(_) => false, Err(_) => true }
  try assertTrue(condition: corruptedRejected ? Holds : Broken, label: "brotli corrupted rejected")

  let trailing = bytes.concat(left: cSmall, right: bytes.fromUtf8(of: "JUNK"))
  let trailingRejected = match brotli.decompress(bytes: trailing, maximumOutputBytes: 1024) {
    Ok(_) => false,
    Err(e) => string.contains(of: e.message, substring: "trailing"),
  }
  try assertTrue(condition: trailingRejected ? Holds : Broken, label: "brotli trailing same-chunk rejected")

  let trailingNextChunk = match brotli.startDecompress(maximumOutputBytes: 1024) {
    Err(_) => false,
    Ok(=d0) => match brotli.pushDecompress(decompressor: d0, chunk: cSmall) {
      BrotliDecompressFailed(_) => false,
      BrotliDecompressedChunk(=d1, _) => match brotli.pushDecompress(decompressor: d1, chunk: bytes.empty) {
        BrotliDecompressFailed(_) => false,
        BrotliDecompressedChunk(=d2, _) => match brotli.pushDecompress(decompressor: d2, chunk: bytes.fromUtf8(of: "X")) {
          BrotliDecompressFailed(e) => string.contains(of: e.message, substring: "trailing"),
          BrotliDecompressedChunk(=d3, _) => {
            brotli.abortDecompress(decompressor: d3)
            produce false
          },
        },
      },
    },
  }
  try assertTrue(condition: trailingNextChunk ? Holds : Broken, label: "brotli trailing next-chunk rejected")

  // Explicit abort paths
  match brotli.startCompress(quality: 4) {
    Ok(=c0) => brotli.abortCompress(compressor: c0),
    Err(e) => try Err(TestFailure(message: "brotli startCompress abort failed: " + e.message)),
  }
  match brotli.startCompress(quality: 4) {
    Ok(=c0) => match brotli.pushCompress(compressor: c0, chunk: smallData) {
      BrotliCompressedChunk(=c1, _) => brotli.abortCompress(compressor: c1),
      BrotliCompressFailed(e) => try Err(TestFailure(message: "brotli pushCompress abort failed: " + e.message)),
    },
    Err(e) => try Err(TestFailure(message: "brotli startCompress mid abort failed: " + e.message)),
  }
  match brotli.startDecompress(maximumOutputBytes: 1024) {
    Ok(=d0) => brotli.abortDecompress(decompressor: d0),
    Err(e) => try Err(TestFailure(message: "brotli startDecompress abort failed: " + e.message)),
  }
  match brotli.startDecompress(maximumOutputBytes: 1024) {
    Ok(=d0) => match brotli.pushDecompress(decompressor: d0, chunk: truncated) {
      BrotliDecompressedChunk(=d1, _) => brotli.abortDecompress(decompressor: d1),
      BrotliDecompressFailed(e) => try Err(TestFailure(message: "brotli pushDecompress abort failed: " + e.message)),
    },
    Err(e) => try Err(TestFailure(message: "brotli startDecompress mid abort failed: " + e.message)),
  }
  return Ok(void)
}

function readFileOrPanic(filePath: String): Result<Bytes, TestFailure> {
  let p = match path.fromString(value: filePath) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "invalid path " + filePath + ": " + e.message)),
  }
  return Ok(match fs.readBytes(path: p, maximumBytes: 16777216) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "read failed " + filePath + ": " + e.message)),
  })
}

function writeFileOrPanic(filePath: String, data: Bytes): Result<void, TestFailure> {
  let p = match path.fromString(value: filePath) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "invalid path " + filePath + ": " + e.message)),
  }
  match fs.writeBytes(path: p, contents: data) {
    Ok(_) => void,
    Err(e) => try Err(TestFailure(message: "write failed " + filePath + ": " + e.message)),
  }
  return Ok(void)
}

function runNodeInterop(dir: String): Result<void, TestFailure> {
  let plain = try readFileOrPanic(filePath: dir + "/node.plain")
  let plainLen = bytes.length(of: plain)
  let level6 = match gzip.level(value: 6) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: e.message)),
  }

  // Decompress Node-produced artifacts in Uno (one-shot + streaming)
  let nodeGz = try readFileOrPanic(filePath: dir + "/node.gzip")
  let nodeZlib = try readFileOrPanic(filePath: dir + "/node.zlib")
  let nodeRaw = try readFileOrPanic(filePath: dir + "/node.rawdeflate")
  let nodeZstd = try readFileOrPanic(filePath: dir + "/node.zstd")
  let nodeBrotli = try readFileOrPanic(filePath: dir + "/node.brotli")

  try assertBytesEqual(
    actual: match gzip.decompress(bytes: nodeGz, maximumOutputBytes: plainLen) { Ok(v) => v, Err(e) => try Err(TestFailure(message: "node.gzip: " + e.message)) },
    expected: plain,
    label: "interop node.gzip one-shot",
  )
  try assertBytesEqual(
    actual: match streamGzipDecompress(data: nodeGz, format: Gzip, maxBytes: plainLen, pattern: [1, 17, 257]) { Ok(v) => v, Err(e) => try Err(TestFailure(message: "node.gzip stream: " + e.message)) },
    expected: plain,
    label: "interop node.gzip stream",
  )
  try assertBytesEqual(
    actual: match gzip.decompressWithFormat(bytes: nodeZlib, format: Zlib, maximumOutputBytes: plainLen) { Ok(v) => v, Err(e) => try Err(TestFailure(message: "node.zlib: " + e.message)) },
    expected: plain,
    label: "interop node.zlib one-shot",
  )
  try assertBytesEqual(
    actual: match gzip.decompressWithFormat(bytes: nodeRaw, format: RawDeflate, maximumOutputBytes: plainLen) { Ok(v) => v, Err(e) => try Err(TestFailure(message: "node.rawdeflate: " + e.message)) },
    expected: plain,
    label: "interop node.rawdeflate one-shot",
  )
  try assertBytesEqual(
    actual: match zstd.decompress(bytes: nodeZstd, maximumOutputBytes: plainLen) { Ok(v) => v, Err(e) => try Err(TestFailure(message: "node.zstd: " + e.message)) },
    expected: plain,
    label: "interop node.zstd one-shot",
  )
  try assertBytesEqual(
    actual: match streamZstdDecompress(data: nodeZstd, maxBytes: plainLen, pattern: [1, 17, 257]) { Ok(v) => v, Err(e) => try Err(TestFailure(message: "node.zstd stream: " + e.message)) },
    expected: plain,
    label: "interop node.zstd stream",
  )
  try assertBytesEqual(
    actual: match brotli.decompress(bytes: nodeBrotli, maximumOutputBytes: plainLen) { Ok(v) => v, Err(e) => try Err(TestFailure(message: "node.brotli: " + e.message)) },
    expected: plain,
    label: "interop node.brotli one-shot",
  )
  try assertBytesEqual(
    actual: match streamBrotliDecompress(data: nodeBrotli, maxBytes: plainLen, pattern: [1, 17, 257]) { Ok(v) => v, Err(e) => try Err(TestFailure(message: "node.brotli stream: " + e.message)) },
    expected: plain,
    label: "interop node.brotli stream",
  )

  // Produce Uno-compressed artifacts (streaming with uneven chunks) for Node to verify
  try writeFileOrPanic(
    filePath: dir + "/uno.gzip",
    data: match streamGzipCompress(data: plain, level: level6, format: Gzip, pattern: [7, 131, 4093]) { Ok(v) => v, Err(e) => try Err(TestFailure(message: e.message)) },
  )
  try writeFileOrPanic(
    filePath: dir + "/uno.zlib",
    data: match streamGzipCompress(data: plain, level: level6, format: Zlib, pattern: [7, 131, 4093]) { Ok(v) => v, Err(e) => try Err(TestFailure(message: e.message)) },
  )
  try writeFileOrPanic(
    filePath: dir + "/uno.rawdeflate",
    data: match streamGzipCompress(data: plain, level: level6, format: RawDeflate, pattern: [7, 131, 4093]) { Ok(v) => v, Err(e) => try Err(TestFailure(message: e.message)) },
  )
  try writeFileOrPanic(
    filePath: dir + "/uno.zstd",
    data: match streamZstdCompress(data: plain, level: 3, pattern: [7, 131, 4093]) { Ok(v) => v, Err(e) => try Err(TestFailure(message: e.message)) },
  )
  try writeFileOrPanic(
    filePath: dir + "/uno.brotli",
    data: match streamBrotliCompress(data: plain, quality: 5, pattern: [7, 131, 4093]) { Ok(v) => v, Err(e) => try Err(TestFailure(message: e.message)) },
  )
  io.print(message: "interop: verified Node <-> Uno for gzip, zlib, rawDeflate, zstd, brotli")
  return Ok(void)
}

function checks(): Result<Int, TestFailure> {
  let emptyData = bytes.empty
  let smallData = bytes.fromUtf8(of: "Hello streaming compression!\nUnicode: café 🌍\nNUL:\u{0000}end")
  let htmlUnit = bytes.fromUtf8(
    of: "<!doctype html><html><body><article><h1>Uno Streaming Compression</h1><p>Repeated payload block with UTF-8 café &amp; numbers 0123456789.</p></article></body></html>\n",
  )
  let largeHtml = repeatBytes(unit: htmlUnit, totalBytes: 1048576)
  let randomData = makePseudoRandom(count: 65536)
  let bombZeros = makeZeros(count: 2097152)

  let level6 = match gzip.level(value: 6) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: e.message)),
  }

  // Backward-compatible gzip.compress + gzip.decompress
  let compatGz = match gzip.compress(bytes: smallData, level: level6) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "compat gzip.compress failed: " + e.message)),
  }
  let compatDec = match gzip.decompress(bytes: compatGz, maximumOutputBytes: bytes.length(of: smallData)) {
    Ok(v) => v,
    Err(e) => try Err(TestFailure(message: "compat gzip.decompress failed: " + e.message)),
  }
  try assertBytesEqual(actual: compatDec, expected: smallData, label: "compat gzip roundtrip")

  // Test all 3 zlib formats (Gzip, Zlib, RawDeflate)
  try testGzipFormatSuite(
    name: "gzip",
    format: Gzip,
    level: level6,
    emptyData: emptyData,
    smallData: smallData,
    randomData: randomData,
    largeHtml: largeHtml,
    bombZeros: bombZeros,
  )
  try testGzipFormatSuite(
    name: "zlib",
    format: Zlib,
    level: level6,
    emptyData: emptyData,
    smallData: smallData,
    randomData: randomData,
    largeHtml: largeHtml,
    bombZeros: bombZeros,
  )
  try testGzipFormatSuite(
    name: "rawDeflate",
    format: RawDeflate,
    level: level6,
    emptyData: emptyData,
    smallData: smallData,
    randomData: randomData,
    largeHtml: largeHtml,
    bombZeros: bombZeros,
  )

  // Test Zstandard
  try testZstdSuite(
    emptyData: emptyData,
    smallData: smallData,
    randomData: randomData,
    largeHtml: largeHtml,
    bombZeros: bombZeros,
  )

  // Test Brotli
  try testBrotliSuite(
    emptyData: emptyData,
    smallData: smallData,
    randomData: randomData,
    largeHtml: largeHtml,
    bombZeros: bombZeros,
  )

  // Optional Node node:zlib interop directory
  match env.get(name: "UNO_COMPRESSION_INTEROP_DIR") {
    Ok(Some(dir)) => try runNodeInterop(dir: dir),
    Ok(None) => void,
    Err(error) => try Err(TestFailure(message: error.message)),
  }

  io.print(message: "compression_streaming_demo: ALL PASS (gzip, zlib, rawDeflate, zstd, brotli)")
  return Ok(0)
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
