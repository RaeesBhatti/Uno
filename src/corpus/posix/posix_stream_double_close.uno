// A POSIX stream capability is consumed by close and cannot be closed again.
import "posix:io/fd" as stream
import { type =ReadStream } from "posix:io/fd"

function invalid(streamValue: =ReadStream): Int {
  let _ = stream.close(stream: streamValue)
  let _ = stream.close(stream: streamValue)
  return 0
}

export function main(): Int {
  return 0
}
