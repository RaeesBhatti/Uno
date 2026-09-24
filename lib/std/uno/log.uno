
// uno:log — logging.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int

export type Logged = | Logged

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

function rawInfo(message: String): Logged {
  return writeAll(
    descriptor: stdoutDescriptor,
    contents: bytes.fromUtf8(of: message + "\n"),
    operation: "log.info",
  )
}

function rawWarn(message: String): Logged {
  return writeAll(
    descriptor: stderrDescriptor,
    contents: bytes.fromUtf8(of: message + "\n"),
    operation: "log.warn",
  )
}

function rawError(message: String): Logged {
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

export function info(message: String): Logged {
  return rawInfo(message)
}
export function warn(message: String): Logged {
  return rawWarn(message)
}
export function error(message: String): Logged {
  return rawError(message)
}

function writeAll(
  descriptor: Descriptor,
  contents: Bytes,
  operation: String,
): Logged {
  let length = bytes.length(of: contents)
  if (length == 0) {
    return Logged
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
      produce writeAll(
        descriptor: descriptor,
        contents: contents,
        operation: operation,
      )
    } else {
      produce panic(
        operation + " failed to write its message with errno " + int.toString(of: code)
      )
    }
  } else if (written <= 0 || written > length) {
    produce panic(operation + " returned an invalid byte count")
  } else if (written == length) {
    produce Logged
  } else {
    produce writeAll(
      descriptor: descriptor,
      contents: bytes.slice(of: contents, from: written, to: length),
      operation: operation,
    )
  }
}
