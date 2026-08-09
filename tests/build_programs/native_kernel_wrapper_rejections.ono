import { InvalidInput, SystemError } from "posix:system"
import "posix:clock" as clock
import "posix:stream" as stream

export function main(): Int {
  let streamRejected = match stream.waitTimeout(milliseconds: -1) {
    Err(SystemError(InvalidInput, "stream.waitTimeout", _, _, _)) => true,
    _ => false,
  }
  let clockRejected = match clock.sleepMilliseconds(milliseconds: 86400001) {
    Err(SystemError(InvalidInput, "clock.sleepMilliseconds", _, _, _)) => true,
    _ => false,
  }

  return streamRejected && clockRejected ? 42 : 1
}
