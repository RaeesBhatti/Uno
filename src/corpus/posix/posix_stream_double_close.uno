// A POSIX stream capability is consumed by close and cannot be closed again.
import "posix:io/fd" as stream
import { type =ReadStream } from "posix:io/fd"

function invalid(streamValue: =ReadStream): Int {
  let first = stream.close(stream: streamValue)
  let second = stream.close(stream: streamValue)
  return first == second ? 0 : 1
}

export function main(): Int {
  return 0
}
