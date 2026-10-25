// RFC 1952 gzip compression with an explicit, validated level.
import { type Bytes } from "uno:bytes"
import "uno:log" as log
import "posix:gzip_kernel" as kernel

export type GzipLevel = GzipLevel(private value: Int)
export type GzipError = GzipError(message: String)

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
