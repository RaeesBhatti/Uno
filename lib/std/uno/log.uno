
// uno:log — logging.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int

// A message that cannot be written does not stop the program. `info` reports the
// failure on standard error; a failure there has nowhere left to be reported.

extern "<unistd.h>" for posix {
  type "int" as Descriptor
  type "size_t" as HostSize(value: Int)
  type "ssize_t" as HostSignedSize(value: Int)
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

function rawInfo(message: String): void {
  return writeAll(
    descriptor: stdoutDescriptor,
    contents: bytes.fromUtf8(of: message + "\n"),
    operation: "log.info",
  )
}

function rawWarn(message: String): void {
  return writeAll(
    descriptor: stderrDescriptor,
    contents: bytes.fromUtf8(of: message + "\n"),
    operation: "log.warn",
  )
}

function rawError(message: String): void {
  return writeAll(
    descriptor: stderrDescriptor,
    contents: bytes.fromUtf8(of: message + "\n"),
    operation: "log.error",
  )
}

extern "./log_shim.mjs" for web implements {
  info as rawInfo
  warn as rawWarn
  error as rawError
}

export function info(message: String): void {
  return rawInfo(message)
}
export function warn(message: String): void {
  return rawWarn(message)
}
export function error(message: String): void {
  return rawError(message)
}

function writeAll(
  descriptor: Descriptor,
  contents: Bytes,
  operation: String,
): void {
  let length = bytes.length(of: contents)
  if (length == 0) {
    return void
  }
  let result = hostWrite(
    descriptor: descriptor,
    contents: *contents,
    length: HostSize(value: length),
  )
  let code = hostErrno
  let written = result.value
  return if (written < 0 && code == errnoInterrupted) {
    produce writeAll(
      descriptor: descriptor,
      contents: contents,
      operation: operation,
    )
  } else if (written <= 0 || written > length) {
    let reason = written < 0 ? "errno " + int.toString(of: code) : "an invalid byte count"
    produce if (descriptor == stderrDescriptor) {
      produce void
    } else {
      produce writeAll(
        descriptor: stderrDescriptor,
        contents: bytes.fromUtf8(of: operation + " failed to write its message with " + reason + "\n"),
        operation: operation,
      )
    }
  } else if (written == length) {
    produce void
  } else {
    produce writeAll(
      descriptor: descriptor,
      contents: bytes.slice(of: contents, from: written, to: length),
      operation: operation,
    )
  }
}
