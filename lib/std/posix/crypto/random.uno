// posix:crypto/random — cryptographically secure host randomness.

import "posix:internal/entropy" as entropy
import { type Bytes } from "uno:bytes"
import "posix:system" as system
import {
  type SystemError,
  SystemError,
  InvalidInput,
  ResourceLimit,
} from "posix:system"

/// Request 0 through 64 MiB from the operating system CSPRNG.
export function bytes(count: Int): Result<Bytes, SystemError> {
  return match entropy.bytes(count: count) {
    Ok(value) => Ok(value),
    Err(InvalidCount) => Err(SystemError(
      kind: InvalidInput,
      operation: "random.bytes",
      subject: None,
      code: None,
      message: "count must be between 0 and 67108864",
    )),
    Err(AllocationFailed) => Err(SystemError(
      kind: ResourceLimit,
      operation: "random.bytes",
      subject: None,
      code: None,
      message: "out of memory allocating entropy buffer",
    )),
    Err(HostFailed(code, message)) => Err(system.fromHostErrno(
      operation: "random.bytes",
      subject: None,
      code: code,
      message: message,
    )),
  }
}
