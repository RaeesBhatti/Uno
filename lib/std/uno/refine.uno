// uno:refine — range checks.

import { type OutOfRange, OutOfRange } from "uno:core"

export function intInRange(of: Int, min: Int, max: Int): Result<Int, OutOfRange> {
  if (of < min) {
    return Err(OutOfRange)
  }

  if (of > max) {
    return Err(OutOfRange)
  }

  return Ok(of)
}

export function uintInRange(of: UInt, min: UInt, max: UInt): Result<UInt, OutOfRange> {
  if (of < min) {
    return Err(OutOfRange)
  }

  if (of > max) {
    return Err(OutOfRange)
  }

  return Ok(of)
}
