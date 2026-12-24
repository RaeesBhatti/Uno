// R-NO-DISCARD: printing returns `void`; a write returns a `Result` to handle.
import "posix:io" as io

export function main(): Int {
  io.print(message: "out")
  io.eprint(message: "err")
  match io.write(message: "partial") {
    Ok(_) => void,
    Err(error) => io.eprint(message: error.message),
  }

  return 0
}
