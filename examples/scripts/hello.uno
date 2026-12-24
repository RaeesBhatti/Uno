#!/usr/bin/env uno
// POSIX shebang script: typecheck + compile + run.
import "posix:io"
import "posix:env"

export function main(): Int {
  io.print(message: "hello from Uno script")
  return match env.args(unused: 0) {
    Err(error) => {
      io.eprint(message: error.message)
      produce 2
    },
    Ok([_, first, ..._]) => {
      io.print(message: "arg0=" + first)
      produce 0
    },
    Ok(_) => 0,
  }
}
