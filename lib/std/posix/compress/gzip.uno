// RFC 1952 gzip and RFC 1950/1951 zlib/deflate compression and decompression
// (one-shot and linear streaming) with explicit, validated levels and output bounds.
import { type Bytes } from "uno:bytes"
import "uno:log" as log
import "posix:internal/gzip_kernel" as kernel
import {
  type =Compressor,
  type =Decompressor,
  KernelCompressedChunk,
  KernelCompressFailed,
  KernelDecompressedChunk,
  KernelDecompressFailed,
} from "posix:internal/gzip_kernel"

export type GzipLevel = GzipLevel(private value: Int)
export type GzipError = GzipError(message: String)

export type Format =
  | Gzip
  | Zlib
  | RawDeflate

export type =GzipCompressor = GzipCompressor(private state: =Compressor)
export type =CompressStep =
  | CompressedChunk(compressor: =GzipCompressor, output: Bytes)
  | CompressFailed(error: GzipError)

export type =GzipDecompressor = GzipDecompressor(private state: =Decompressor)
export type =DecompressStep =
  | DecompressedChunk(decompressor: =GzipDecompressor, output: Bytes)
  | DecompressFailed(error: GzipError)

function windowBitsFor(format: Format): Int {
  return match format {
    Gzip => 31,
    Zlib => 15,
    RawDeflate => -15,
  }
}

/// Validate an explicit zlib compression level (1 through 9).
export function level(value: Int): Result<GzipLevel, GzipError> {
  if (value < 1 || value > 9) {
    let message = "gzip.level: value must be between 1 and 9"
    log.error(message: message)
    return Err(GzipError(message: message))
  }
  return Ok(GzipLevel(value: value))
}

/// Produce one complete gzip member from 0 through 64 MiB of input.
export function compress(bytes: Bytes, level: GzipLevel): Result<Bytes, GzipError> {
  return match kernel.compress(bytes: bytes, level: level.value) {
    Ok(value) => Ok(value),
    Err(error) => {
      log.error(message: error.message)
      produce Err(GzipError(message: error.message))
    },
  }
}

/// Produce one complete compressed stream in Gzip, Zlib, or RawDeflate format.
export function compressWithFormat(bytes: Bytes, level: GzipLevel, format: Format): Result<Bytes, GzipError> {
  return match kernel.compressWithFormat(
    bytes: bytes,
    level: level.value,
    windowBits: windowBitsFor(format: format),
  ) {
    Ok(value) => Ok(value),
    Err(error) => Err(GzipError(message: error.message)),
  }
}

/// Decompress one complete RFC 1952 gzip member with a mandatory output bound.
/// Rejects truncated streams, corrupted data, trailing garbage, and output above
/// `maximumOutputBytes`.
export function decompress(bytes: Bytes, maximumOutputBytes: Int): Result<Bytes, GzipError> {
  return decompressWithFormat(bytes: bytes, format: Gzip, maximumOutputBytes: maximumOutputBytes)
}

/// Decompress one complete stream in Gzip, Zlib, or RawDeflate format with a
/// mandatory output bound.
export function decompressWithFormat(
  bytes: Bytes,
  format: Format,
  maximumOutputBytes: Int,
): Result<Bytes, GzipError> {
  return match kernel.decompressWithFormat(
    bytes: bytes,
    windowBits: windowBitsFor(format: format),
    maximumOutputBytes: maximumOutputBytes,
  ) {
    Ok(value) => Ok(value),
    Err(error) => Err(GzipError(message: error.message)),
  }
}

/// Start a linear streaming RFC 1952 gzip compressor.
export function startCompress(level: GzipLevel): Result<=GzipCompressor, GzipError> {
  return startCompressFormat(level: level, format: Gzip)
}

/// Start a linear streaming compressor for Gzip, Zlib, or RawDeflate format.
export function startCompressFormat(level: GzipLevel, format: Format): Result<=GzipCompressor, GzipError> {
  return match kernel.startCompress(level: level.value, windowBits: windowBitsFor(format: format)) {
    Ok(=state) => Ok(GzipCompressor(state: state)),
    Err(error) => Err(GzipError(message: error.message)),
  }
}

/// Push a chunk into a streaming compressor. On failure the stream is closed.
export function pushCompress(compressor: =GzipCompressor, chunk: Bytes): =CompressStep {
  let GzipCompressor(=state) = compressor
  return match kernel.pushCompress(compressor: state, chunk: chunk) {
    KernelCompressedChunk(=nextState, output) => CompressedChunk(
      compressor: GzipCompressor(state: nextState),
      output: output,
    ),
    KernelCompressFailed(error) => CompressFailed(error: GzipError(message: error.message)),
  }
}

/// Emit everything pushed so far without ending the stream (`Z_SYNC_FLUSH`), so
/// the peer can decode it at once. The output ends with the empty stored block
/// `00 00 ff ff`. On failure the stream is closed.
export function flushCompress(compressor: =GzipCompressor): =CompressStep {
  let GzipCompressor(=state) = compressor
  return match kernel.flushCompress(compressor: state) {
    KernelCompressedChunk(=nextState, output) => CompressedChunk(
      compressor: GzipCompressor(state: nextState),
      output: output,
    ),
    KernelCompressFailed(error) => CompressFailed(error: GzipError(message: error.message)),
  }
}

/// Flush pending output, emit trailer, and release the streaming compressor.
export function finishCompress(compressor: =GzipCompressor): Result<Bytes, GzipError> {
  let GzipCompressor(=state) = compressor
  return match kernel.finishCompress(compressor: state) {
    Ok(output) => Ok(output),
    Err(error) => Err(GzipError(message: error.message)),
  }
}

/// Abort a streaming compressor and release all native resources.
export function abortCompress(compressor: =GzipCompressor): void {
  let GzipCompressor(=state) = compressor
  kernel.abortCompress(compressor: state)
  return void
}

/// Start a linear streaming RFC 1952 gzip decompressor with a mandatory output bound.
export function startDecompress(maximumOutputBytes: Int): Result<=GzipDecompressor, GzipError> {
  return startDecompressFormat(format: Gzip, maximumOutputBytes: maximumOutputBytes)
}

/// Start a linear streaming decompressor for Gzip, Zlib, or RawDeflate format
/// with a mandatory output bound.
export function startDecompressFormat(
  format: Format,
  maximumOutputBytes: Int,
): Result<=GzipDecompressor, GzipError> {
  return match kernel.startDecompress(
    windowBits: windowBitsFor(format: format),
    maximumOutputBytes: maximumOutputBytes,
  ) {
    Ok(=state) => Ok(GzipDecompressor(state: state)),
    Err(error) => Err(GzipError(message: error.message)),
  }
}

/// Push a chunk into a streaming decompressor. Enforces `maximumOutputBytes` on
/// every inflate step and releases native resources immediately on error.
export function pushDecompress(decompressor: =GzipDecompressor, chunk: Bytes): =DecompressStep {
  let GzipDecompressor(=state) = decompressor
  return match kernel.pushDecompress(decompressor: state, chunk: chunk) {
    KernelDecompressedChunk(=nextState, output) => DecompressedChunk(
      decompressor: GzipDecompressor(state: nextState),
      output: output,
    ),
    KernelDecompressFailed(error) => DecompressFailed(error: GzipError(message: error.message)),
  }
}

/// Verify the compressed stream reached Z_STREAM_END, flush any final bytes,
/// and release the streaming decompressor.
export function finishDecompress(decompressor: =GzipDecompressor): Result<Bytes, GzipError> {
  let GzipDecompressor(=state) = decompressor
  return match kernel.finishDecompress(decompressor: state) {
    Ok(output) => Ok(output),
    Err(error) => Err(GzipError(message: error.message)),
  }
}

/// Abort a streaming decompressor and release all native resources.
export function abortDecompress(decompressor: =GzipDecompressor): void {
  let GzipDecompressor(=state) = decompressor
  kernel.abortDecompress(decompressor: state)
  return void
}
