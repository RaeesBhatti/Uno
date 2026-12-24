import "posix:io"
import "posix:process"

function stop(reason: String): Never {
  io.eprint(message: reason)
  return process.exit(code: 1)
}

function valueOrStop(value: Option<Int>): Int {
  return match value | Some(found) => found | None => stop(reason: "missing value")
}

export function main(): Int {
  return valueOrStop(value: Some(1))
}
